import AppKit
import Foundation
import SpektraEngine
import Testing
import UniformTypeIdentifiers
@testable import SpektraMac

/// `PhotoModel` with the real engine, in the app: what renders (``PhotoModel/log``), what's set
/// (``PhotoModel/controls``) and what Undo says. Each test's model keeps its settings in a suite of
/// the test's own and leaves its photos out of the recent documents, so a test run leaves the app's
/// settings and File › Open Recent as they were. One test at a time: each model has an engine of
/// its own on the one GPU.
@Suite(.serialized)
final class PhotoModelTests {
    @Test func failedLibraryOpenRestoresSelection() async throws {
        let model = try await makeModel()
        let library = LibraryModel(photos: model, project: folder.appending(path: "Test.spektraproject"))
        let first = try photo(named: "1.jpg", width: 300, height: 200)
        let broken = folder.appending(path: "2.jpg")
        try Data("broken".utf8).write(to: broken)
        await library.importPhotos([first, broken], edit: true)
        try await until { !model.isLoading }
        let original = try #require(library.currentID)
        let bad = try #require(library.items.first { $0.name == "2.jpg" })
        library.selection = [bad.id]
        library.edit(bad)
        #expect(!library.canApplyPreset && !library.canCopyEdits)
        try await until { !model.isLoading }
        #expect(model.failure != nil && model.photo?.url == first)
        #expect(library.currentID == original && library.primarySelection == original)
        #expect(library.selection == [original])
    }

    /// The test's photos, presets and settings, removed after.
    private let folder = URL.temporaryDirectory.appending(path: "PhotoModelTests-\(UUID().uuidString)")
    /// The test's settings: a suite named by a path is kept there, in the test's folder, not with
    /// the app's preferences, where an emptied suite would leave its file behind.
    private let suite: String
    private let defaults: UserDefaults

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = folder.appending(path: "Settings.plist").path
        defaults = try #require(UserDefaults(suiteName: suite))
    }

    isolated deinit {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A held slider

    /// While a slider is held, a change renders only the preview; once it's let go, the screen-size
    /// render and the strips follow.
    @Test func heldSliderRendersOnlyPreviewsUntilLetGo() async throws {
        let model = try await openedModel()
        let start = model.log.count
        model.isAdjusting = true
        for value in [1.1, 1.2, 1.3] {
            let before = model.log.count
            model.controls.printExposure = value
            try await until { messages(of: model, since: before).contains { $0.hasPrefix("Rendered preview") } }
        }
        // Held a while longer: nothing else renders.
        try await Task.sleep(for: .seconds(1))
        let held = messages(of: model, since: start)
        #expect(held.allSatisfy(isPreview), "\(held)")

        let released = model.log.count
        model.isAdjusting = false
        try await until {
            let after = messages(of: model, since: released)
            return after.contains { $0.hasPrefix("Rendered screen size") } && after.contains { $0.contains("thumbnails in") }
        }
    }

    /// Zoomed in, a slider held and dragged back over a value already shown shows its kept render
    /// and stops there; once it's let go, the whole photo renders, but not the screen size again
    /// (#289).
    @Test func heldSliderBackOverAKeptRenderZoomedIn() async throws {
        let model = try await openedModel()
        model.wantsFullResolution = true
        try await until { model.log.contains { $0.message.hasPrefix("Rendered full resolution") } }
        let shown = model.controls

        let start = model.log.count
        model.isAdjusting = true
        model.controls.printExposure = 1.2
        try await until { messages(of: model, since: start).contains { $0.hasPrefix("Rendered preview") } }
        let back = model.log.count
        model.controls = shown
        try await until { messages(of: model, since: back).contains { $0.hasPrefix("Showed the kept screen size") } }
        try await Task.sleep(for: .seconds(1))
        let held = messages(of: model, since: start)
        #expect(held.allSatisfy(isPreview), "\(held)")

        let released = model.log.count
        model.isAdjusting = false
        try await until { messages(of: model, since: released).contains { $0.hasPrefix("Rendered full resolution") } }
        let after = messages(of: model, since: released)
        #expect(!after.contains { $0.hasPrefix("Rendered screen size") }, "\(after)")
    }

    /// Zoomed out, the same: the kept render stops there while the slider is held, and once it's
    /// let go, the strips follow without the screen size again (#289).
    @Test func heldSliderBackOverAKeptRenderZoomedOut() async throws {
        let model = try await openedModel()
        let kept = model.controls
        // Other controls, with their own strips: those of the kept render are no longer shown.
        let changed = model.log.count
        model.controls.printExposure = 1.2
        try await until { messages(of: model, since: changed).contains { $0.contains("thumbnails in") } }

        let start = model.log.count
        model.isAdjusting = true
        model.controls = kept
        try await until { messages(of: model, since: start).contains { $0.hasPrefix("Showed the kept screen size") } }
        try await Task.sleep(for: .seconds(1))
        let held = messages(of: model, since: start)
        #expect(held.allSatisfy(isPreview), "\(held)")

        let released = model.log.count
        model.isAdjusting = false
        try await until { messages(of: model, since: released).contains { $0.contains("thumbnails in") } }
        let after = messages(of: model, since: released)
        #expect(!after.contains { $0.hasPrefix("Rendered screen size") || $0.hasPrefix("Rendered full resolution") }, "\(after)")
    }

    // MARK: Reset

    /// Reset returns an adjustment to the film's saved defaults, and ``PhotoModel/isAtDefaults(_:)``
    /// follows (#284).
    @Test func resetReturnsToTheFilmsSavedDefaults() async throws {
        let model = try await makeModel()
        model.controls.grainSize = 0.5
        model.makeDefaultForFilm()
        #expect(model.isAtDefaults(.grain))

        model.controls.grainSize = 1.2
        #expect(!model.isAtDefaults(.grain))
        model.reset(.grain)
        #expect(model.controls.grainSize == 0.5)
        #expect(model.isAtDefaults(.grain))
    }

    // MARK: Presets

    /// A preset's numbers out of range open brought within them, and the Log says which (#284).
    @Test func presetOutOfRangeOpensClamped() async throws {
        let model = try await makeModel()
        var preset = Controls()
        preset.printContrast = 9
        preset.grainSize = 0
        let url = try write(preset, named: "Out of range.json")
        model.openPreset(url)
        #expect(model.failure == nil)
        #expect(model.controls.printContrast == Controls.range(\.printContrast).upperBound)
        #expect(model.controls.grainSize == Controls.range(\.grainSize).lowerBound)
        // As the app lists them, in this Mac's language.
        let changed = ["printContrast", "grainSize"].formatted(.list(type: .and))
        #expect(model.log.contains {
            $0.message == "Changed \(changed) from Out of range.json to what SpektraMac can render"
        })
    }

    /// A preset naming a film the app doesn't have is refused, with an alert, and changes nothing
    /// (#284).
    @Test func presetWithAnUnknownFilmIsRefused() async throws {
        let model = try await makeModel()
        var preset = Controls()
        preset.film = "kodak_unknown_100"
        let url = try write(preset, named: "Unknown film.json")
        let before = model.controls
        model.openPreset(url)
        #expect(model.failure?.title == "Couldn't open the preset.")
        #expect(model.controls == before)
    }

    // MARK: Exposure

    /// The exposure is the photo's: a film's saved defaults, a preset and Restore Factory Defaults
    /// (#377) leave it as it is, and every photo opens at its exposure as shot, with nothing to
    /// undo, so Undo can't bring the last photo's exposure back (#360).
    @Test func exposureIsThePhotos() async throws {
        let model = try await openedModel()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        let film = model.controls.film
        event(undoManager) {
            model.exposureEV = 1.5
            model.controls.grainSize = 0.5
        }
        model.makeDefaultForFilm()
        event(undoManager) { model.film = "kodak_gold_200" }
        event(undoManager) { model.film = film }
        #expect(model.exposureEV == 1.5 && model.controls.grainSize == 0.5)
        var preset = Controls()
        preset.grainSize = 0.8
        let url = try write(preset, named: "Grain.json")
        event(undoManager) { model.openPreset(url) }
        #expect(model.exposureEV == 1.5 && model.controls.grainSize == 0.8)
        event(undoManager) { model.restoreFactoryDefaults() }
        #expect(model.exposureEV == 1.5 && model.controls.grainSize == Controls().grainSize)

        model.open(try photo(named: "Second.jpg", width: 300, height: 200))
        try await until { model.photo?.name == "Second.jpg" }
        #expect(model.exposureEV == 0)
        #expect(!undoManager.canUndo && !undoManager.canRedo)
    }

    /// Settings saved while the exposure was a control have an `exposureEV` key (#377). The last
    /// settings, a film's saved defaults and a preset written then still open, to the same look,
    /// and leave the exposure the photo's.
    @Test func settingsSavedWithAnExposureStillOpen() async throws {
        /// `controls` as a preset was written then: with the exposure, here off 0 to show it's ignored.
        func saved(_ controls: Controls) throws -> Data {
            var preset = try #require(JSONSerialization.jsonObject(with: controls.preset()) as? [String: Any])
            preset["exposureEV"] = 2.5
            return try JSONSerialization.data(withJSONObject: preset)
        }
        var last = Controls()
        last.printContrast = 1.4
        defaults.set(try saved(last), forKey: "lastSettings")
        let model = try await makeModel()
        #expect(model.controls == last)

        model.exposureEV = 1.5
        var gold = model.controls.choosing(film: "kodak_gold_200", from: model.films)
        gold.grainSize = 0.5
        defaults.set(try saved(gold), forKey: "filmDefaults.kodak_gold_200")
        model.film = "kodak_gold_200"
        #expect(model.controls == gold && model.exposureEV == 1.5)

        var preset = Controls()
        preset.grainSize = 0.8
        let url = folder.appending(path: "Saved with an exposure.json")
        try saved(preset).write(to: url)
        model.openPreset(url)
        #expect(model.failure == nil)
        #expect(model.controls == preset && model.exposureEV == 1.5)
    }

    // MARK: Undo

    /// A slider's drag undoes in one step, named after its settings group; Open Preset and Restore
    /// Factory Defaults undo under their own names.
    @Test func undoStepsAndTheirNames() async throws {
        let model = try await makeModel()
        let undoManager = UndoManager()
        // Each step below is an event of its own, its changes in an undo group of their own, as a
        // window's undo manager groups them after each event in the app.
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        let start = model.controls

        event(undoManager) { model.isAdjusting = true }
        for value in stride(from: 1.05, through: 1.5, by: 0.05) {
            event(undoManager) { model.controls.printExposure = value }
        }
        event(undoManager) { model.isAdjusting = false }
        #expect(undoManager.undoActionName == "Enlarger")

        var preset = Controls()
        preset.printContrast = 1.4
        let url = try write(preset, named: "Contrast.json")
        event(undoManager) { model.openPreset(url) }
        #expect(undoManager.undoActionName == "Open Preset")

        event(undoManager) { model.restoreFactoryDefaults() }
        #expect(undoManager.undoActionName == "Restore Factory Defaults")

        undoManager.undo()
        #expect(model.controls.printContrast == 1.4)
        undoManager.undo()
        #expect(model.controls.printExposure == 1.5)
        undoManager.undo()
        #expect(model.controls == start)
        #expect(undoManager.redoActionName == "Enlarger")
    }

    // MARK: The edit record

    /// What a saved photo records of its edit: the film printed on the paper, or scanned, the
    /// exposure and the adjustments switched on. The exposure is also recorded as it is, beside
    /// the controls.
    @Test func editRecordSummary() async throws {
        let model = try await makeModel()
        model.exposureEV = 0.5
        #expect(model.editRecord.exposureEV == 0.5)
        model.controls.burn = true
        model.controls.cameraDiffusion.active = true
        // Numbers as the app writes them, in this Mac's format.
        let stops = 0.5.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
        let lens = "Black Pro-Mist \(0.5.formatted(.number.precision(.fractionLength(0...3)))) on the lens"
        #expect(model.editRecord.summary == "\(model.filmName) printed on \(model.paperName) · \(stops) EV · "
            + "\(lens) · halation · couplers · grain · burn · glare")
        #expect(model.editRecord.keywords == [model.filmName, model.paperName, "SpektraMac"])

        // Scanned, the print's own adjustments are left out.
        model.controls.scanFilm = true
        #expect(model.editRecord.summary == "\(model.filmName), scanned · \(stops) EV · \(lens) · halation · couplers · grain")
        #expect(model.editRecord.keywords == [model.filmName, "SpektraMac"])
    }

    // MARK: Saving

    /// Export LUT renders the LUT before its panel opens, and a file named otherwise than suggested
    /// is titled with its own name (#291).
    @Test func exportedLUTIsTitledWithItsFilesName() async throws {
        let model = try await makeModel()
        model.exportLUT()
        try await until { model.isExportingLUT }
        let lut = try #require(model.lutFile)
        #expect(lut.title == model.lutName)
        let url = folder.appending(path: "Renamed.cube")
        try lut.lut.cube(title: lut.title, comments: lut.comments).write(to: url)
        model.lutExported(.success(url))
        #expect(try String(contentsOf: url, encoding: .utf8).contains("TITLE \"Renamed\"\n"))
        #expect(model.log.last?.message == "Exported LUT Renamed.cube at \(lut.stops) EV")
    }

    /// The export panels say what their file was made with, not what the controls are by then: the
    /// Export LUT panel the exposure the LUT carries, the Save Preset panel the film's name. So the
    /// window's body, which shows them, reads no control (#386).
    @Test func exportPanelsSayWhatTheirFileWasMadeWith() async throws {
        let model = try await makeModel()
        model.exportLUT()
        try await until { model.isExportingLUT }
        let lut = try #require(model.lutFile)
        #expect(lut.message.hasPrefix("The LUT carries this exposure (\(lut.stops) EV) "))

        let film = model.filmName
        model.savePreset()
        model.film = "kodak_gold_200"
        #expect(model.filmName != film)
        #expect(model.presetFile?.filename == "\(film).json")
    }

    // MARK: Opening

    /// A photo opened while another is still opening is the one that shows (#192), and neither goes
    /// to the recent documents.
    @Test func photoOpenedSecondShows() async throws {
        let model = try await makeModel()
        let recent = NSDocumentController.shared.recentDocumentURLs
        let first = try photo(named: "First.jpg", width: 3000, height: 2000)
        let second = try photo(named: "Second.jpg", width: 300, height: 200)
        model.open(first)
        model.open(second)
        #expect(model.isLoading)
        try await until { !model.isLoading }
        #expect(model.photo?.name == "Second.jpg")
        // The first, dropped, doesn't show later either.
        try await Task.sleep(for: .seconds(1))
        #expect(model.photo?.name == "Second.jpg")
        #expect(model.recentPhotos == recent)
        #expect(NSDocumentController.shared.recentDocumentURLs == recent)
    }

    /// A photo opened while the engine is opening it, and another chosen straight after: the first
    /// one's preview waits while the engine opens the second. Stopped once the second shows (#320),
    /// it still runs on the engine, as asked, and the second one's preview waits behind it: the Log
    /// gives that wait apart from the preview's own time (#298).
    @Test func previewAskedForDuringAnOpenSaysItWaited() async throws {
        let model = try await makeModel()
        let first = try photo(named: "First.jpg", width: 6000, height: 4000)
        let second = try photo(named: "Second.jpg", width: 6000, height: 4000)
        // The second is opened as the first goes to the engine, and the engine starts on the first
        // only once the second is read too: so it opens the second straight after, before the
        // first's preview is asked for, however fast or busy the Mac.
        let held = await hold(try #require(model.engine))
        defer { held.signal() }
        model.willOpenInEngine = { [weak model] url in
            if url == first { model?.open(second) } else { held.signal() }
        }
        model.open(first)
        try await until { !model.isLoading && model.log.contains { $0.message.hasPrefix("Rendered preview") } }
        let messages = model.log.map(\.message)
        #expect(messages.contains { $0.hasPrefix("Opened First.jpg") }, "\(messages)")
        let preview = try #require(messages.first { $0.hasPrefix("Rendered preview") })
        #expect(preview.contains(", after waiting "), "\(messages)")
    }

    /// Two photos opened quickly, as above: the first one's render, waiting behind the second
    /// one's open, stops once the second shows, and the second renders as itself, its whole photo
    /// at its own size and its strips those it gets opened alone (#320).
    @Test func secondOfTwoQuickOpensRendersAsItself() async throws {
        let model = try await makeModel()
        model.canvasLongSide = 400
        model.wantsFullResolution = true
        let first = try photo(named: "First.jpg", width: 6000, height: 4000)
        // Lighter, so its readings, and so its Exposure strip, differ from the first's.
        let second = try photo(named: "Second.jpg", width: 1200, height: 800,
                               colours: [CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)])
        model.open(second)
        try await until { model.log.contains { $0.message.contains("thumbnails in") } }
        let alone = model.strips

        let start = model.log.count
        model.open(first)
        try await Task.sleep(for: .milliseconds(50))
        model.open(second)
        try await until { !model.isLoading && messages(of: model, since: start).contains { $0.contains("thumbnails in") } }
        let opened = messages(of: model, since: start)
        let full = opened.filter { $0.hasPrefix("Rendered full resolution") }
        #expect(!full.isEmpty && full.allSatisfy { $0.hasPrefix("Rendered full resolution (1200 × 800)") }, "\(opened)")
        for strip in Controls.Strip.allCases {
            #expect(model.strips[strip]?.map(pixels) == alone[strip]?.map(pixels), "\(strip)")
        }
    }

    // MARK: Black-and-white film

    /// Choosing Double-X prints it on the black-and-white print film, each at its standard
    /// development with its times to choose from, and its strips leave out the saturation, which
    /// is between a colour film's layers (#350).
    @Test func doubleXPrintsOnItsPrintFilmWithDevelopmentTimes() async throws {
        let model = try await openedModel()
        #expect(!model.isBlackAndWhiteFilm && model.strips[.couplerSaturation] != nil)
        #expect(model.developmentTimes(of: model.controls.film, asking: nil) == nil)

        let start = model.log.count
        model.film = "kodak_doublex"
        #expect(model.controls.paper == "kodak_2302")
        #expect(model.isBlackAndWhiteFilm && model.isBlackAndWhitePaper)
        let film = try #require(model.developmentTimes(of: "kodak_doublex", asking: model.controls.filmDevelopmentTime))
        #expect(film.measured == [4, 5, 6.5, 9, 12] && film.standard == 6.5 && film.developed == 6.5)
        let paper = try #require(model.developmentTimes(of: "kodak_2302", asking: model.controls.paperDevelopmentTime))
        #expect(paper.measured == [2, 3.5, 5, 7, 9] && paper.standard == 5 && paper.developed == 5)
        try await until { messages(of: model, since: start).contains { $0.contains("thumbnails in") } }
        #expect(model.strips[.couplerSaturation] == nil && model.strips[.printExposure] != nil)

        // Another film starts from its own standard development.
        model.controls.filmDevelopmentTime = 9
        #expect(model.developmentTimes(of: "kodak_doublex", asking: model.controls.filmDevelopmentTime)?.developed == 9)
        model.film = "kodak_trix"
        #expect(model.controls.filmDevelopmentTime == nil && model.isSlideFilm)
    }

    @Test func legacyProjectEditsSurviveOpeningAndBatchExport() async throws {
        let model = try await makeModel()
        let url = try photo(named: "Old project.jpg", width: 600, height: 400)
        let data = Data(#"{"rotation":1,"cropWidth":0.5,"exposureMark":1,"exposureOffsetEV":0.7,"vignette":true}"#.utf8)
        let item = LibraryItem(bookmark: Data(), name: url.lastPathComponent, path: url.path,
                               importDate: Date(), controlsPreset: data)
        let look = try Controls(preset: data)
        model.open(url, controls: look, exposure: item.savedExposure)
        try await until { model.photo?.width == 200 && !model.isLoading }
        #expect(model.photo?.height == 600)
        #expect(model.controls.vignette)
        let stops = model.exposureEV
        let job = PhotoModel.ExportJob(url: url, controls: look, exposure: item.savedExposure, name: "Batch")
        #expect(await model.exportPhotos([job], to: folder, as: .png) == 1)
        let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: "Batch.png") as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 200 && image.height == 600)
        try await until { !model.isLoading && model.photo?.width == 200 }
        #expect(model.exposureEV == stops)
    }

    // MARK: Turning and straightening

    /// Outside crop mode, Rotate turns the photo at once, one step to undo (#354).
    @Test func rotateTurnsAtOnceAndUndoes() async throws {
        let model = try await openedModel()
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        model.undoManager = undoManager
        let start = model.log.count
        event(undoManager) { model.turn(left: 1) }
        #expect(undoManager.undoActionName == "Rotate")
        try await until { messages(of: model, since: start).contains { $0.hasPrefix("Turned") } }
        #expect(model.photo?.framing == Framing(quarterTurns: 1))
        #expect(model.photo?.width == 800 && model.photo?.height == 1200)

        let undone = model.log.count
        undoManager.undo()
        try await until { messages(of: model, since: undone).contains { $0.hasPrefix("Showed all of") } }
        #expect(model.photo?.framing == .whole)
        #expect(model.photo?.width == 1200 && model.photo?.height == 800)
    }

    /// Straightened, the crop kept is in whole pixels inside the photo, so crop mode again starts
    /// with the frame as it was kept, free to move, and nothing to keep (#354).
    @Test func straightenedCropIsKeptInsideThePhoto() async throws {
        let model = try await openedModel()
        model.beginCropping()
        model.straighten(to: 7.34)
        #expect(model.markedFraming.angle == 7.3)
        let start = model.log.count
        model.endCropping()
        try await until { messages(of: model, since: start).contains { $0.hasPrefix("Cropped") } }
        let framing = try #require(model.photo?.framing)
        let crop = try #require(framing.crop)
        #expect(framing.angle == 7.3)
        #expect(crop == crop.integral)
        #expect(StraightenedPhoto(size: CGSize(width: 1200, height: 800), angle: 7.3).contains(crop))
        #expect(model.photo?.width == Int(crop.width) && model.photo?.height == Int(crop.height))

        model.beginCropping()
        #expect(model.markedFraming == framing)
        #expect(!model.hasCropChanges)
        model.cancelCropping()
    }

    /// Crop mode starts at As Shot. A ratio typed for Custom marks the largest part of that shape,
    /// turns with the photo, and is where crop mode starts once it's kept (#354).
    @Test func typedRatioTurnsAndIsKept() async throws {
        let model = try await openedModel()
        model.beginCropping()
        #expect(model.cropShape == .asShot)
        model.typeCropRatio(CGSize(width: 16, height: 9))
        #expect(model.cropShape == .custom)
        #expect(model.cropSelection.width == 1200 && abs(model.cropSelection.height - 675) < 0.001)

        model.turn(left: 1)
        #expect(model.typedCropRatio == CGSize(width: 9, height: 16))
        let start = model.log.count
        model.endCropping()
        try await until { messages(of: model, since: start).contains { $0.hasPrefix("Cropped") } }
        #expect(model.photo?.width == 675 && model.photo?.height == 1200)

        model.beginCropping()
        #expect(model.cropShape == .custom)
        #expect(model.typedCropRatio == CGSize(width: 9, height: 16))
        model.cancelCropping()
    }

    /// Until the frame is moved or resized, a shape takes the most of the photo it can, whatever
    /// shape the frame had, and the frame is as it was before the photo was straightened once the
    /// photo's back at that angle, however it gets there. A frame put somewhere stays as it is
    /// (#354).
    @Test func shapeFillsAnUnmovedFrameWhichComesBackUnstraightened() async throws {
        let model = try await openedModel()
        func isMarked(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Bool {
            let marked = model.cropSelection
            return abs(marked.minX - x) < 0.001 && abs(marked.minY - y) < 0.001
                && abs(marked.width - width) < 0.001 && abs(marked.height - height) < 0.001
        }
        model.beginCropping()
        model.chooseCropShape(.square)
        #expect(isMarked(200, 0, 800, 800))
        model.chooseCropShape(.threeTwo)
        #expect(isMarked(0, 0, 1200, 800))
        // A drag the photo's edge holds isn't a move, though it makes the frame a hair another.
        model.cropSelection = model.cropSelection.offsetBy(dx: 0, dy: 0.05)

        // Straightened and back in two steps, as a typed angle or a double-click does it.
        model.chooseCropShape(.square)
        model.straighten(to: 5)
        #expect(model.cropSelection.width < 800)
        model.straighten(to: 0)
        #expect(isMarked(200, 0, 800, 800))

        // Turned a quarter meanwhile, the frame comes back turned.
        model.straighten(to: 5)
        model.turn(left: 1)
        model.straighten(to: 0)
        #expect(isMarked(0, 200, 800, 800))

        // A shape chosen with the photo straightened is the most of the photo once it isn't.
        model.straighten(to: 5)
        model.chooseCropShape(.threeTwo)
        #expect(model.cropSelection.width < 800)
        model.straighten(to: 0)
        #expect(isMarked(0, 1200 / 2 - 800 / 1.5 / 2, 800, 800 / 1.5))

        // A frame put somewhere is no larger unstraightened, and a shape stays inside it.
        model.straighten(to: 5)
        model.cropSelection = CGRect(x: 300, y: 500, width: 200, height: 200)
        model.straighten(to: 0)
        #expect(isMarked(300, 500, 200, 200))
        model.chooseCropShape(.fourFive)
        #expect(abs(model.cropSelection.width - 200) < 0.001 && abs(model.cropSelection.height - 160) < 0.001)

        // Crop mode again starts afresh.
        model.cancelCropping()
        model.beginCropping()
        #expect(isMarked(0, 0, 1200, 800))
        model.chooseCropShape(.square)
        #expect(isMarked(200, 0, 800, 800))
        model.cancelCropping()
    }

    // MARK: Timing the engine's work

    /// Work queued behind other work on the engine is timed from when the engine starts on it, and
    /// its wait apart (#298).
    @Test func engineTimeKeepsTheWaitApart() async throws {
        let engine = try Engine()
        // Holds the engine for half a second, as opening a large photo does.
        let busy = Task { try await EngineTime.measure(on: engine) { _ in Thread.sleep(forTimeInterval: 0.5) } }
        try await Task.sleep(for: .milliseconds(100))
        let (_, time) = try await EngineTime.measure(on: engine) { _ in }
        _ = try await busy.value
        #expect(time.waited > .milliseconds(300), "\(time)")
        #expect(time.took < .milliseconds(50), "\(time)")
        #expect(time.formatted().contains(", after waiting "))
        // A wait under a millisecond, as when the engine is free, isn't mentioned.
        #expect(EngineTime(waited: .microseconds(100), took: .milliseconds(98)).formatted()
                == "in \(Duration.milliseconds(98).formatted(.units(allowed: [.milliseconds])))")
    }

    // MARK: Helpers

    /// A model as the app makes one, once its engine is there, with the tests' settings.
    private func makeModel() async throws -> PhotoModel {
        let model = PhotoModel(defaults: defaults, addsToRecentPhotos: false)
        try await until { !model.films.isEmpty }
        return model
    }

    /// A model with a photo open on a canvas smaller than it, once the photo's renders are done:
    /// the preview, the screen-size render and the strips.
    private func openedModel() async throws -> PhotoModel {
        let model = try await makeModel()
        model.canvasLongSide = 400
        model.open(try photo(named: "Photo.jpg", width: 1200, height: 800))
        try await until { model.log.contains { $0.message.contains("thumbnails in") } }
        #expect(model.log.contains { $0.message.hasPrefix("Rendered screen size (400 × ") })
        return model
    }

    /// A photo of `width` × `height` as a JPEG in the tests' folder, written as Save writes one: a
    /// gradient between `colours`, from dark blue to light orange unless they're given, with every
    /// tone between.
    private func photo(named name: String, width: Int, height: Int,
                       colours: [CGColor] = [CGColor(srgbRed: 0.05, green: 0.1, blue: 0.4, alpha: 1),
                                             CGColor(srgbRed: 0.95, green: 0.7, blue: 0.2, alpha: 1)]) throws -> URL {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let gradient = try #require(CGGradient(colorsSpace: nil, colors: colours as CFArray, locations: nil))
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        let url = folder.appending(path: name)
        let record = EditRecord(software: "PhotoModelTests", summary: "", keywords: [], controls: Controls())
        try #require(context.makeImage()).write(to: url, as: .jpeg, metadata: nil, record: record)
        return url
    }

    /// `controls` as a preset file in the tests' folder.
    private func write(_ controls: Controls, named name: String) throws -> URL {
        let url = folder.appending(path: name)
        try controls.preset().write(to: url)
        return url
    }

    /// The Log's messages from entry `start` on.
    private func messages(of model: PhotoModel, since start: Int) -> [String] {
        model.log.dropFirst(start).map(\.message)
    }

    /// `image`'s pixels, to compare renders by.
    private func pixels(_ image: CGImage) -> Data? {
        image.dataProvider?.data as Data?
    }

    /// What a held slider may render: the preview, or a kept render shown in its place.
    private func isPreview(_ message: String) -> Bool {
        message.hasPrefix("Rendered preview") || message.hasPrefix("Showed the kept screen size")
    }

    /// Makes `step`'s changes one undo group, as an event's are in the app.
    private func event(_ undoManager: UndoManager, _ step: () -> Void) {
        undoManager.beginUndoGrouping()
        step()
        undoManager.endUndoGrouping()
    }

    /// How many times as long the tests wait for the app: 10 under Thread Sanitizer, where the app
    /// and the engine run 5–10× slower (#322), else 1. Its runtime is loaded only into a build made
    /// with it.
    private static let slowdown = dlsym(dlopen(nil, RTLD_NOW), "__tsan_init") == nil ? 1 : 10

    /// Holds `engine` until the semaphore returned is signalled: from when this returns, the engine
    /// starts on nothing else, as it does one thing at a time. Signal it once the work the test
    /// needs in its queue is there (#444).
    private func hold(_ engine: Engine) async -> DispatchSemaphore {
        let released = DispatchSemaphore(value: 0)
        await withCheckedContinuation { holding in
            Task.detached { await Self.wait(on: engine, until: released, saying: holding) }
        }
        return released
    }

    /// Says through `holding` that it holds `engine`, then holds it until `released` is signalled.
    private static func wait(on engine: isolated Engine, until released: DispatchSemaphore,
                             saying holding: CheckedContinuation<Void, Never>) {
        holding.resume()
        released.wait()
    }

    private struct TimedOut: Error {}

    /// Waits until `condition` holds, letting the model's tasks run: at most `timeout`, ``slowdown``
    /// times over.
    private func until(timeout: Duration = .seconds(30), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout * Self.slowdown
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
