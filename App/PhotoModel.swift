import AppKit
import CoreTransferable
import CryptoKit
import Foundation
import ImageIO
import Observation
import QuickLookThumbnailing
import SpektraEngine
import UniformTypeIdentifiers
import Vision
import os

@MainActor
@Observable
final class PhotoModel {
    struct LogEntry: Identifiable {
        let id = UUID()
        let time = Date()
        let message: String
    }

    /// The open photo (on the engine's GPU), all of it or framed: its file, size and preview size,
    /// and what the metering marks found in it.
    struct Photo: Identifiable {
        /// The same through a framing: it's the file that opened.
        var id = UUID()
        let url: URL
        var name: String { url.lastPathComponent }
        /// What the file holds, as ``PhotoModel/key(of:)`` gives it: what its edit is kept by.
        let key: String
        let width: Int
        let height: Int
        let previewWidth: Int
        let previewHeight: Int
        let metering: MeteringReadings
        /// The region each mark meters, white with the weight as alpha.
        let meteringOverlays: [MeteringMark: CGImage]
        /// The size it opened at.
        let wholeWidth: Int
        let wholeHeight: Int
        /// How that's turned and cropped, the crop in whole pixels. The photo's own, apart from the
        /// controls: no preset or film's defaults has a framing, and the next photo opens whole
        /// unless it was left framed (``PhotoModel/leftAs``).
        var framing = Framing.whole

        /// All of it, in its own pixels.
        var wholeBounds: CGRect { CGRect(x: 0, y: 0, width: wholeWidth, height: wholeHeight) }
    }
    /// A new photo, or the open one cropped another way, stops the last render, empties the kept
    /// renders and the strips, and renders at once, showing its edit.
    private(set) var photo: Photo? {
        didSet {
            // The last photo's render may have started while the engine opened this one, and waited
            // behind it, holding that photo's size and readings. With its preview in flight, this
            // one's own render would return at once, leaving that one to make the strips (#320).
            stopRendering()
            finishedRenders.removeAllObjects()
            strips = [:]
            stripEdit = nil
            if photo?.id != oldValue?.id {
                wholeOriginal = nil
                horizons = [:]
                horizonsLookedFor = []
            }
            updateOriginal()
            showsOriginal = false
            scheduleRender()
        }
    }
    /// The open photo as macOS shows it, upright and at full size (``loadOriginal(of:)``), cropped
    /// as the photo is: what a click on the canvas shows in place of the edit.
    private(set) var original: CGImage?
    /// All of it: ``original`` is cut from it, and crop mode shows it.
    private(set) var wholeOriginal: CGImage?
    /// The canvas shows ``original`` in place of the edit, and the settings are greyed out.
    var showsOriginal = false
    /// The photo's EXIF, GPS and IPTC records, for saved renderings.
    @ObservationIgnored private var metadata: PhotoMetadata?
    /// The photo's edit: the look and the photo's own exposure. Every change re-renders the preview,
    /// and can be undone (``registerUndo(from:)``), a drag or a menu's choice in one step.
    var edit = Edit() {
        didSet {
            showsFilm = controls.scanFilm
            isSlideFilm = films.first { $0.stock == controls.film }?.type == .positive
            scheduleRender()
            if editBeforeChange == nil && edit != oldValue {
                registerUndo(from: oldValue)
            }
            if edit != oldValue, !isApplyingPhotoControls, let photo {
                onControlsChanged?(photo.url, controls, exposureEV)
                if controls.resetting(.crop, to: oldValue.controls) != controls { applyStoredFrame() }
            }
        }
    }
    /// Told the open photo's new controls at each change, so the library keeps each photo's own.
    @ObservationIgnored var onControlsChanged: ((URL, Controls, Double) -> Void)?
    /// While a photo's own settings, or the app's last ones, are applied: not a change to report.
    @ObservationIgnored private var isApplyingPhotoControls = false
    /// Told the photo just opened, so the library knows when it's one that isn't the project's.
    @ObservationIgnored var onPhotoOpened: ((URL) -> Void)?
    /// Told each finished screen-size render of the open photo, for the library's thumbnails.
    @ObservationIgnored var onFinishedRender: ((URL, CGImage) -> Void)?
    /// The look, which the sidebar and the Print | Film switch set: what a preset, a film's saved
    /// defaults and the last settings hold, and what carries over from one photo to the next.
    var controls: Controls {
        get { edit.controls }
        set { edit.controls = newValue }
    }
    /// The exposure, in stops over the photo as shot: the photo's own, which no look sets.
    var exposureEV: Double {
        get { edit.exposureEV }
        set { edit.exposureEV = newValue }
    }
    /// What the toolbar's Print | Film switch shows, as the controls have it: apart from them, so
    /// the switch isn't laid out again at every step of a slider (setting an observed property to
    /// the value it has notifies no one).
    private(set) var showsFilm = false
    /// A slide is viewed, never printed: every paper is negative-working, so a printed slide
    /// comes out as a negative image.
    private(set) var isSlideFilm = false
    /// The film. Choosing one applies the defaults made for it, if any; otherwise it picks the
    /// paper the film is meant to be printed on and, as Spektrafilm's GUI does, views slides
    /// directly instead of printing them, keeping the other controls.
    var film: String {
        get { controls.film }
        set { controls = controls(choosing: newValue) }
    }
    /// What choosing `film` sets the controls to (``film``).
    func controls(choosing film: String) -> Controls {
        var chosen = savedDefaults(for: film) ?? controls.choosing(film: film, from: films)
        chosen = chosen.resetting(.crop, to: controls)
        return chosen
    }
    var filmName: String { filmName(of: controls) }
    func filmName(of controls: Controls) -> String { films.first { $0.stock == controls.film }?.name ?? controls.film }
    var paperName: String { papers.first { $0.stock == controls.paper }?.name ?? controls.paper }
    var films: [ProfileInfo] { engine?.films ?? [] }
    var papers: [ProfileInfo] { engine?.papers ?? [] }
    /// A black-and-white stock has one layer, so settings between or across a colour stock's
    /// three have nothing to set: the couplers' saturation on such a film, and on such a paper
    /// the tone graph's curve per colour, and the filters that balance a print's colour if the
    /// film is one too.
    var isBlackAndWhiteFilm: Bool { films.first { $0.stock == controls.film }?.channelModel == .blackAndWhite }
    var isBlackAndWhitePaper: Bool { papers.first { $0.stock == controls.paper }?.channelModel == .blackAndWhite }
    /// The times a stock can be developed for, if it has a choice of them, with its standard one
    /// and the one `minutes` asks for (``Engine/developmentTimes(of:asking:)``).
    func developmentTimes(of stock: String, asking minutes: Double?) -> (measured: [Double], standard: Double, developed: Double)? {
        engine?.developmentTimes(of: stock, asking: minutes)
    }
    /// The exposure's range (``Controls/exposureRange(readings:)``).
    var exposureRange: ClosedRange<Double> {
        Controls.exposureRange(readings: photo?.metering)
    }
    /// While the Exposure strip is held: the trackpad then clicks as it passes a mark's dot.
    var isAdjustingExposure = false
    /// The marks of the dot under the pointer, under the Exposure strip: the canvas then tints the
    /// regions they meter.
    var hoveredMarks: [MeteringMark] = []
    /// While a Burn slider is held: the canvas then shows what burns (``burnMask``).
    var isAdjustingBurn = false {
        didSet {
            guard isAdjustingBurn != oldValue else { return }
            if isAdjustingBurn {
                updateBurnMask()
            } else {
                burnMask = nil
            }
        }
    }
    /// Where the burn falls on the preview while a Burn slider is held (``Engine/burnMask(controls:)``).
    private(set) var burnMask: CGImage?
    /// While a slider is held: its next step would cancel the blurs and grain, so they render
    /// once it's let go.
    var isAdjusting = false {
        didSet {
            guard isAdjusting != oldValue else { return }
            if isAdjusting {
                beginChange()
            } else {
                endChange()
                if case .awaitingRelease(let start) = renderState {
                    render(from: start)
                }
            }
        }
    }
    /// Display-sized rendering of the last simulation.
    private(set) var displayImage: CGImage?
    /// The Print tab's tone graph and the controls it was made for, with each preview.
    private(set) var toneGraph: (graph: ToneGraph, controls: Controls)?
    /// The render `displayImage` comes from.
    private(set) var shownMode: RenderMode?
    /// The photo's long side fitted on the canvas, in screen pixels: what renders are reduced to
    /// until the canvas may show more. A new size renders a reduced render on screen again, or one
    /// still rendering at the old size.
    var canvasLongSide = 0 {
        didSet {
            guard canvasLongSide != oldValue else { return }
            switch renderState {
            case .awaitingZoom, .rendering(wholePhoto: false):
                render(from: .resized)
            // Not during the wait after a resize either: it isn't started again, and the render
            // takes the size the canvas has when it ends.
            case .idle, .previewing, .awaitingRelease, .awaitingStillCanvas, .rendering(wholePhoto: true):
                break
            }
        }
    }
    /// Whether the canvas shows the photo larger than it fits: it's zoomed in. Only then does the
    /// whole photo render, if it's larger than the canvas shows it. Until it's on screen, the
    /// zoomed photo is the screen-size render enlarged: about 0.3 s at 12 MP, 0.5–0.9 s at 24 MP
    /// on an M1 Pro.
    var wantsFullResolution = false {
        didSet {
            if wantsFullResolution && renderState == .awaitingZoom {
                render(from: .full)
            }
        }
    }
    private(set) var isLoading = false
    private(set) var openingThumbnail: CGImage?
    /// A render with the blurs and grain is running. Not a preview: at each step of a slider,
    /// "Rendering…" would flicker under the window's title, laying out the toolbar each time. Both
    /// are set from ``renderState``, and only when their own value changes.
    private(set) var isRendering = false
    private(set) var isRenderingFullResolution = false
    /// What saving is doing, while it runs.
    private(set) var savePhase: String?
    private(set) var errorMessage: String?
    /// Something the user asked for that failed (opening, saving, exporting, presets), for the
    /// window's alert, until it's dismissed.
    struct Failure {
        let title: String
        let message: String
    }
    var failure: Failure?
    /// Why there's no engine: Metal is unavailable. The empty canvas says so.
    private(set) var engineFailure: String?
    private(set) var log: [LogEntry] = []
    /// Drives the Open panel (`fileImporter`) for photos opened together without importing them
    /// into the project; File › Open Without Importing… sets it.
    var isImporting = false
    /// Drives the Open Preset panel (`fileImporter`); its menu item sets it.
    var isImportingPreset = false

    /// Made in the background as the app starts, so the window shows at once: about 0.1 s,
    /// 0.5 s on the first launch after a build, as Metal compiles the shaders. The Film and Paper
    /// menus fill, and photos open, once it's here.
    private(set) var engine: Engine?
    /// The GPU time of the engine's own work so far, in seconds, for the Log's graph.
    var gpuSeconds: Double { engine?.gpuTime.seconds ?? 0 }
    /// The engine being made, which opening a photo waits for: one dropped as the app starts opens
    /// once it's here.
    private let makingEngine: Task<Engine, any Error>
    private let logger = Logger(subsystem: "nainajnahO.SpektraMac", category: "model")
    /// Marks how long the app's actions take, as intervals: Instruments shows them under Points of
    /// Interest, and the UI tests time them (#407). Open, from a photo being read to its final
    /// render on screen; Preview, a change to the controls to its preview; Save, the Save panel's
    /// Save to the file written.
    private let signposter = OSSignposter(subsystem: "nainajnahO.SpektraMac", category: .pointsOfInterest)
    /// The photo opening and its Open interval, until its final render is on screen.
    @ObservationIgnored private var opening: (url: URL, interval: OSSignpostIntervalState)?
    /// For the tests alone, nil in the app: called with a photo read and going to the engine to
    /// open, before it's asked to. A test opens the next photo there, at that step whatever the
    /// Mac's speed, rather than after a fixed time (#444).
    @ObservationIgnored var willOpenInEngine: ((URL) -> Void)?
    private var renderTask: Task<Void, Never>?
    /// Finished renders at the canvas's size for the open photo, by the controls they show: going
    /// back to controls shown before (hovering back to a stock, a slider back at a value) shows
    /// them at once, as do the choices a menu renders ahead (``preload(_:)``). Not
    /// full-resolution ones (96 MB at 24 MP). `NSCache` drops the oldest past
    /// 512 MB, and all of them when memory runs low.
    private let finishedRenders: NSCache<RenderKey, CGImage> = {
        let cache = NSCache<RenderKey, CGImage>()
        cache.totalCostLimit = 512 << 20
        return cache
    }()
    private var renderScheduled = false
    private var saveTask: Task<Void, Never>?
    /// Where the settings the app quit with and each film's saved defaults are kept: the app's own
    /// defaults, or a suite of the tests' own.
    private let defaults: UserDefaults
    /// Whether an opened photo goes to ``recentPhotos``: the tests' photos don't.
    private let addsToRecentPhotos: Bool
    /// The file ``leftAs`` is kept in between launches: the app's is ``editsFile``. Nil keeps the
    /// edits only until the model goes, as the tests have them.
    private let editsFile: URL?

    /// Where the app keeps each photo's edit between launches: in its own Application Support
    /// folder, out of sight as its settings are.
    static let editsFile = URL.applicationSupportDirectory.appending(path: "Edits.json")

    init(defaults: UserDefaults = .standard, addsToRecentPhotos: Bool = true, editsFile: URL? = nil) {
        self.defaults = defaults
        self.addsToRecentPhotos = addsToRecentPhotos
        self.editsFile = editsFile
        if let order = defaults.string(forKey: Self.photoOrderKey).flatMap(PhotoOrder.init(rawValue:)) {
            photoOrder = order
        }
        // No value yet until it's first chosen.
        showsThumbnails = defaults.object(forKey: Self.showsThumbnailsKey) as? Bool ?? true
        let making = Task.detached(priority: .userInitiated) { try Engine() }
        makingEngine = making
        // None yet at the first launch.
        if let editsFile, FileManager.default.fileExists(atPath: editsFile.path(percentEncoded: false)) {
            do {
                leftAs = try JSONDecoder().decode([String: LeftAs].self, from: Data(contentsOf: editsFile))
            } catch {
                fail("Ignored the photos' edits kept from before", error)
            }
        }
        Task {
            do {
                engine = try await making.value
            } catch {
                engineFailure = error.localizedDescription
                note("⚠️ Metal is unavailable: \(error.localizedDescription)")
                return
            }
            // The settings the app quit with, else the starting film's saved defaults, as choosing it
            // applies them: the reset buttons go back to them. Once the films are here, to check them
            // against, and so the Print | Film switch knows a slide.
            if let start = lastSettings() ?? savedDefaults(for: controls.film) {
                // Where the app starts, not an edit to undo.
                undoManager?.disableUndoRegistration()
                isApplyingPhotoControls = true
                controls = start
                isApplyingPhotoControls = false
                undoManager?.enableUndoRegistration()
            }
            // On the engine's queue, so the first photo opened doesn't wait for it.
            do {
                try await engine?.loadVision()
            } catch {
                fail("Could not load Vision", error)
            }
        }
    }

    // MARK: Opening

    /// The app's folder, Pictures › SpektraMac: where the Open and Save panels start. Nothing is
    /// copied into it, and photos open from wherever they are. Launched by the UI tests, the app's
    /// temporary folder instead, so that a test's Save can't land in your Pictures.
    static let homeFolder = AppDelegate.isUITesting ? URL.temporaryDirectory
        : URL.picturesDirectory.appending(path: "SpektraMac", directoryHint: .isDirectory)

    /// Makes ``homeFolder`` if it isn't there: the app calls it as it launches.
    func makeHomeFolder() {
        do {
            try FileManager.default.createDirectory(at: Self.homeFolder, withIntermediateDirectories: true)
        } catch {
            fail("Couldn't make the SpektraMac folder in Pictures", error)
        }
    }

    /// The photos opened together, in the order chosen (``photoOrder``): several chosen at once, or
    /// the images in a folder. One for a photo opened alone. With more than one, the strip in the
    /// toolbar shows them (``PhotoStrip``).
    private(set) var photos: [URL] = []
    /// How many times ``photos`` have been set, opened or put in another order: the strip is made
    /// anew for each, at its open photo. A number to tell them by, as comparing the photos
    /// themselves costs the strip 1.7 ms each time it's drawn, for 4,080 (`AnyHashable`, on an
    /// M1 Pro).
    private(set) var photosOpened = 0
    /// The order ``photos`` are in, which View › Sort By chooses (``sortPhotos(by:)``): by when
    /// they were taken until one is chosen. In the app's defaults, for the photos opened after
    /// this launch too.
    private(set) var photoOrder = PhotoOrder.dateTaken
    /// Whether the toolbar shows the thumbnails of ``photos`` (``PhotoStrip``), which View › Show
    /// Thumbnails chooses: shown until it's hidden. In the app's defaults, as the order is: what
    /// the window keeps of its own (`SceneStorage`) is gone once the app quits.
    var showsThumbnails = true {
        didSet { defaults.set(showsThumbnails, forKey: Self.showsThumbnailsKey) }
    }
    private static let showsThumbnailsKey = "showsThumbnails"
    /// The one of ``photos`` asked for last, which the strip marks: open, still opening, or one
    /// that didn't open, with the photo before it still the open one. The arrow keys go on from
    /// it, so past a photo that can't be opened.
    private(set) var selectedPhoto: URL?
    /// The one of ``photos`` whose thumbnail the pointer is on in the strip (``PhotoStrip``): the
    /// window's title names it, in place of the open one. Nil while the pointer is elsewhere.
    var hoveredPhoto: URL?
    /// The photo of each folder that was open last, its name by the folder's path: the folder
    /// opens on it (``open(_:)``). In the app's defaults, as the settings it quit with are. A
    /// folder moved or renamed, or a share back under another path, opens on its first photo.
    private var lastPhotos: [String: String] {
        get { defaults.dictionary(forKey: "lastPhotos") as? [String: String] ?? [:] }
        set { defaults.set(newValue, forKey: "lastPhotos") }
    }
    /// How a photo is left: its edit and its framing.
    struct LeftAs: Codable, Equatable {
        var edit: Edit
        var framing: Framing
    }
    /// How each photo changed while it was open was left, by what its file holds (``Photo/key``):
    /// opening it again restores that, from wherever and under whatever name, after quitting too
    /// (``editsFile``). A photo only looked at has none: it takes the look of the photo left, each
    /// time it opens.
    @ObservationIgnored private var leftAs: [String: LeftAs] = [:]
    /// How the open photo opened: left the same, with nothing kept, it was only looked at.
    @ObservationIgnored private var openedAs: LeftAs?
    /// What was opened with access of its own, kept until the next open: the files chosen, or the
    /// folder, under whose access its photos are read.
    @ObservationIgnored private var accessed: [URL] = []
    /// The photos Finder handed over last, and when (``receive(_:)``).
    @ObservationIgnored private var handedOver: (photos: [URL], at: ContinuousClock.Instant)?
    /// The photos of the newest open are being found (``photos(in:)``). Stepping waits till they
    /// are: a step among the photos about to be replaced would count as the newer open, and drop
    /// theirs.
    private var isFindingPhotos = false
    /// How many opens have started: the newest one's photo is the one that shows (``open(_:)``).
    @ObservationIgnored private var opensStarted = 0
    /// The photos and folders opened lately by name, newest first, for File › Open Recent: AppKit's
    /// list of recent documents, which keeps them between launches, with access to them, and fills
    /// the Dock icon's menu.
    private(set) var recentPhotos = NSDocumentController.shared.recentDocumentURLs

    func clearRecentPhotos() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentPhotos = []
    }

    /// Opens the photo at `url` alone, in place of those open.
    func open(_ url: URL) {
        open([url])
    }

    /// Opens the photos at `urls` together, in place of those open: each a photo, or a folder,
    /// which stands for the images directly in it. The first in the order chosen opens
    /// (``photoOrder``), or of a folder's the one open last (``lastPhotos``), and the others wait
    /// in ``photos`` to be chosen. Where there's none to open, or the one opened alone can't be,
    /// those open stay.
    func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Files and folders from the Open panel and Open Recent are security-scoped; dropped ones
        // and those sent by Finder or the Dock are already accessible. Kept open while the photos
        // are: a folder's are read under its access, having none of their own.
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        opensStarted += 1
        let generation = opensStarted
        isLoading = true
        isFindingPhotos = true
        errorMessage = nil
        Task {
            do {
                let (found, folders) = try await Self.photos(in: urls, by: photoOrder)
                // Opened since: that open has its own access.
                guard generation == opensStarted else {
                    scoped.forEach { $0.stopAccessingSecurityScopedResource() }
                    return
                }
                isFindingPhotos = false
                if found.count > 1 {
                    note("Found \(found.count) photos")
                }
                // What's to open again from Open Recent is what was opened by name: a folder, and
                // of the photos the first, not the photo a folder starts on.
                if addsToRecentPhotos {
                    folders.forEach { NSDocumentController.shared.noteNewRecentDocumentURL($0) }
                    recentPhotos = NSDocumentController.shared.recentDocumentURLs
                }
                // A folder starts on the photo of it that was open last, if it's still there. Not
                // photos opened by name, which start on the first.
                let last = lastPhotos
                let start = found.first {
                    !urls.contains($0) && last[$0.deletingLastPathComponent().path(percentEncoded: false)] == $0.lastPathComponent
                } ?? found[0]
                // Several take the place of those open at once, for the strip to show. One alone
                // does once it has opened: a file that can't be leaves those open as they were.
                if found.count > 1 {
                    replacePhotos(with: found, readUnder: scoped)
                    load(start, notesRecent: urls.contains(start))
                } else {
                    load(start, notesRecent: urls.contains(start), aloneUnder: scoped)
                }
            } catch {
                scoped.forEach { $0.stopAccessingSecurityScopedResource() }
                guard generation == opensStarted else { return }
                isLoading = false
                isFindingPhotos = false
                // A photo still opening was dropped for this open: the strip marks the open one.
                selectedPhoto = photo?.url
                fail("Couldn't open \(urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "the photos")", error, alert: true)
            }
        }
    }

    /// Puts `found` in place of the photos open, read under `access`, which is kept until the
    /// next take their place.
    private func replacePhotos(with found: [URL], readUnder access: [URL]) {
        accessed.forEach { $0.stopAccessingSecurityScopedResource() }
        accessed = access
        photos = found
        photosOpened += 1
    }

    /// A folder with no photo to open.
    private struct NoPhotosError: LocalizedError {
        var errorDescription: String? { "There are no photos directly in it." }
    }

    /// The photos `urls` stand for, in `order`, each once: a file as it's given, and for a folder
    /// the images directly in it, not those in its folders. With them, the folders among `urls`.
    /// Away from the main actor: a folder on a server takes a while to list. Throws
    /// ``NoPhotosError`` for no photos.
    @concurrent nonisolated private static func photos(in urls: [URL], by order: PhotoOrder) async throws -> (photos: [URL], folders: [URL]) {
        var photos: [URL] = []
        var folders: [URL] = []
        for url in urls {
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                photos.append(url)
                continue
            }
            folders.append(url)
            // With the date to sort by, which then comes with the listing.
            let keys = [.contentTypeKey] + (order.dateKey.map { [$0] } ?? [])
            let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
            // A file whose type can't be read isn't one to list as a photo.
            photos += files.filter { (try? $0.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image) == true }
        }
        var seen: Set<URL> = []
        photos = photos.filter { seen.insert($0.standardizedFileURL).inserted }
        guard !photos.isEmpty else { throw NoPhotosError() }
        return (await sorted(photos, by: order), folders)
    }

    /// `photos` in `order`: by name as Finder sorts names, or by a date, the newest first: when
    /// they were taken, or a date of the files'. Those of one date come by name, and so do those
    /// of none, last (a photo may not say when it was taken, and a server may keep no date
    /// added). Away from the main actor: a server takes a while to say the dates.
    @concurrent nonisolated private static func sorted(_ photos: [URL], by order: PhotoOrder) async -> [URL] {
        func isBefore(_ one: URL, _ other: URL) -> Bool {
            one.lastPathComponent.localizedStandardCompare(other.lastPathComponent) == .orderedAscending
        }
        guard order != .name else { return photos.sorted(by: isBefore) }
        // Each photo's date read once, not at every comparison.
        let dated = photos.map { url in
            let date = if let key = order.dateKey {
                (try? url.resourceValues(forKeys: [key]))?.allValues[key] as? Date
            } else {
                dateTaken(of: url)
            }
            return (url: url, date: date ?? .distantPast)
        }
        return dated.sorted { $0.date == $1.date ? isBefore($0.url, $1.url) : $0.date > $1.date }.map(\.url)
    }

    /// How Exif writes a date, "2024:05:01 12:34:56", with no time zone. Read strictly: a camera
    /// whose clock was never set writes "0000:00:00 00:00:00", which is no date.
    nonisolated private static let exifDate = Date.ParseStrategy(
        format: "\(year: .defaultDigits):\(month: .twoDigits):\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
        timeZone: .gmt, isLenient: false)

    /// When the photo at `url` was taken, by its camera's clock: Exif's DateTimeOriginal, with its
    /// fraction of a second, which tells a burst's frames apart. Nil where the photo doesn't say.
    /// ImageIO reads it from the start of the file, not the image: 0.13 ms each for 4,000 small
    /// JPEGs just written, half a second in all, on an M1 Pro. Not timed for a camera's RAW
    /// files, or on a server.
    nonisolated private static func dateTaken(of url: URL) -> Date? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let written = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
              let date = try? Date(written, strategy: exifDate) else { return nil }
        let fraction = (exif[kCGImagePropertyExifSubsecTimeOriginal] as? String).flatMap { Double("0." + $0) } ?? 0
        return date + fraction
    }

    private static let photoOrderKey = "photoOrder"

    /// The order can be chosen: not till the photos just opened are found, which are being put in
    /// the order it was.
    var canSortPhotos: Bool { !isFindingPhotos }

    /// Puts ``photos`` in `order`, those open, with the open one still open, and those opened
    /// from now on.
    func sortPhotos(by order: PhotoOrder) {
        guard canSortPhotos, order != photoOrder else { return }
        photoOrder = order
        defaults.set(order.rawValue, forKey: Self.photoOrderKey)
        let unsorted = photos
        guard unsorted.count > 1 else { return }
        Task {
            let sorted = await Self.sorted(unsorted, by: order)
            // Opened, or sorted again, since: those are in the order chosen last.
            guard photos == unsorted, photoOrder == order else { return }
            photos = sorted
            photosOpened += 1
        }
    }

    /// How long after photos are handed over those handed over next still belong with them
    /// (``receive(_:)``).
    private static let handOverWindow = Duration.milliseconds(500)

    /// Takes the photos Finder's Open With or the Dock icon hands over. Those chosen together
    /// arrive in more than one call, the first of them last (80–230 ms apart on macOS 27.2), so a
    /// call within ``handOverWindow`` of the last opens its photos with that one's, not in place
    /// of them.
    func receive(_ urls: [URL]) {
        let now = ContinuousClock.now
        if let last = handedOver, now - last.at < Self.handOverWindow {
            handedOver = (last.photos + urls, now)
        } else {
            handedOver = (urls, now)
        }
        open(handedOver?.photos ?? urls)
    }

    /// More than one photo is open, to choose between. Not in crop mode, which a photo opening
    /// ends with its crop dropped, nor while one saves, as the engine renders the photo it has,
    /// nor till the photos just opened are found.
    var canChoosePhoto: Bool { photos.count > 1 && !isCropping && savePhase == nil && !isFindingPhotos }

    /// Opens `url`, one of ``photos``, unless it's the one asked for last.
    func choose(_ url: URL) {
        guard canChoosePhoto, url != selectedPhoto else { return }
        go(to: url)
    }

    /// Opens `url`, one of ``photos``. The open photo, gone back to from one that didn't open, is
    /// there already: the strip's mark alone goes back to it.
    private func go(to url: URL) {
        guard url != photo?.url || isLoading else {
            selectedPhoto = url
            errorMessage = nil
            return
        }
        load(url, notesRecent: false)
    }

    /// The photo `offset` after the selected one in ``photos``, to step to: none past its ends,
    /// which don't wrap.
    private func photo(steppedBy offset: Int) -> URL? {
        guard canChoosePhoto, let selectedPhoto, let index = photos.firstIndex(of: selectedPhoto),
              photos.indices.contains(index + offset) else { return nil }
        return photos[index + offset]
    }

    func canStep(by offset: Int) -> Bool { photo(steppedBy: offset) != nil }

    /// Opens the photo `offset` after the selected one in ``photos``. While one opens too: the
    /// newest asked for is the one that shows, so an arrow key can be held down.
    func step(by offset: Int) {
        if let url = photo(steppedBy: offset) {
            go(to: url)
        }
    }

    /// The strip's thumbnails of ``photos``, by file: a thumbnail scrolled back to, or the strip
    /// shown again, has it at once. `NSCache` drops the oldest past 64 MB (about 90 KB each), and
    /// all of them when memory runs low.
    @ObservationIgnored private let thumbnails: NSCache<NSURL, CGImage> = {
        let cache = NSCache<NSURL, CGImage>()
        cache.totalCostLimit = 64 << 20
        return cache
    }()

    /// The strip's thumbnail of `url`, if it's kept.
    func keptThumbnail(of url: URL) -> CGImage? {
        thumbnails.object(forKey: url as NSURL)
    }

    /// The strip's thumbnail of `url`, the photo as macOS shows it, to fit `side` points at
    /// `scale` pixels a point: the kept one, or Quick Look's, as Finder's are, which macOS keeps
    /// between launches (56 ms for a 12 MP JPEG the first time and 1–4 ms after, on an M1 Pro).
    /// Read from the photo itself (``ThumbnailMaker``) where Quick Look has none, which it says
    /// within a few ms, as of an iPhone's photo 836 pixels wide, or where Quick Look's won't do
    /// (``ThumbnailMaker/fits(_:pixels:photo:)``). A camera's RAW file is never Quick Look's: of
    /// an iPhone's DNG, it gave a thumbnail all black and no failure (`QLThumbnailGenerator`,
    /// macOS 27.2). Its thumbnail is the preview the file holds of itself, where that will do,
    /// and else read from the photo too. Nil where neither has one, which the Log says, or once
    /// its thumbnail has scrolled away.
    func thumbnail(of url: URL, side: CGFloat, scale: CGFloat) async -> CGImage? {
        if let kept = keptThumbnail(of: url) {
            return kept
        }
        var image: CGImage?
        let pixels = Int((side * scale).rounded(.up))
        let isRAW = UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true
        if !isRAW {
            image = await Self.quickLookThumbnail(of: url, side: side, scale: scale, pixels: pixels)
            if image == nil, !Task.isCancelled {
                // For Console alone: a folder of such photos would fill the Log.
                logger.notice("Quick Look has no thumbnail of \(url.lastPathComponent, privacy: .public) that will do")
            }
        }
        if image == nil {
            image = await thumbnailMaker.thumbnail(of: url, pixels: pixels, fromItsPreview: isRAW)
        }
        guard let image else {
            if !Task.isCancelled {
                note("⚠️ No thumbnail of \(url.lastPathComponent)")
            }
            return nil
        }
        thumbnails.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Quick Look's thumbnail of `url`, `pixels` on its longer side, or nil where it has none that
    /// will do. A thumbnail scrolled away takes its request back, which the async call alone
    /// doesn't: flung through, a long strip's requests would be made ahead of those in view.
    nonisolated private static func quickLookThumbnail(of url: URL, side: CGFloat, scale: CGFloat, pixels: Int) async -> CGImage? {
        // Shared with the handler below, which another thread calls: taking a request back is
        // for a thread other than the one that made it.
        nonisolated(unsafe) let request = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: side, height: side), scale: scale,
            // The thumbnail alone: asked for any, Quick Look gives the file's icon for a photo
            // it has no thumbnail of.
            representationTypes: .thumbnail)
        let thumbnail = await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil as CGImage? }
            return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        } onCancel: {
            QLThumbnailGenerator.shared.cancel(request)
        }
        // Of a JPEG that holds its camera's preview, Quick Look can give that: of a Canon EOS
        // 250D's, 160 × 120 pixels with black bands above and below, where 180 were asked for
        // (macOS 27.2).
        guard let thumbnail, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              ThumbnailMaker.fits(thumbnail, pixels: pixels, photo: source) else { return nil }
        return thumbnail
    }

    @ObservationIgnored private let thumbnailMaker = ThumbnailMaker()

    /// Makes the thumbnails Quick Look doesn't, away from the main actor and one at a time, which
    /// an actor sees to. A strip's worth of DNG files read at once on Swift's own threads never
    /// finish: with all eight of an M1 Pro's held, each waiting in ImageIO's RAW decoder, none
    /// goes on, and no thumbnail is made after them (macOS 27.2). On eight threads of their own
    /// they do finish, as up to four on Swift's do, and the photo opening and its original are
    /// read beside these.
    actor ThumbnailMaker {
        /// `url` upright, its longer side `pixels`: ImageIO's reading of the photo itself, as for
        /// the original (``PhotoModel/decodeOriginal(contentsOf:)``). 5–30 ms for a JPEG and 55 ms
        /// for a 12 MP DNG on an M1 Pro. Nil for none, or for a thumbnail scrolled away before its
        /// turn.
        ///
        /// `fromItsPreview` takes the preview the file holds of itself instead, where it will do
        /// (``fits(_:pixels:photo:)``), which needs only that part of the file read: for a
        /// camera's RAW files, 25–50 MB each and often on a server (0.14 s each for six RAF files
        /// on one, as measured in #355). ImageIO makes one from the photo where the file holds
        /// none, as an iPhone's DNG, in the 55 ms. Not tried on a camera's RAF, ARW or NEF file:
        /// there was none to try.
        func thumbnail(of url: URL, pixels: Int, fromItsPreview: Bool) -> CGImage? {
            guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            var options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ]
            if fromItsPreview,
               let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               Self.fits(preview, pixels: pixels, photo: source) {
                return preview
            }
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }

        /// Whether `thumbnail` will do for the photo `source` reads, `pixels` on its longer side:
        /// not if it's smaller, as a camera's preview of 160 pixels, or not the photo's shape
        /// within a twentieth, padded with black bands or turned otherwise. Reads the photo's
        /// size, not its image.
        nonisolated static func fits(_ thumbnail: CGImage, pixels: Int, photo source: CGImageSource) -> Bool {
            guard max(thumbnail.width, thumbnail.height) >= pixels,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Double,
                  let height = properties[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return false }
            // Exif's orientations from 5 lie on a side.
            let isOnItsSide = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            let shape = isOnItsSide ? height / width : width / height
            return abs(Double(thumbnail.width) / Double(thumbnail.height) / shape - 1) < 0.05
        }
    }

    /// What the project has of a photo (the library's): the settings it opens with, in place of
    /// those kept by its file (``leftAs``), the thumbnail to show until it renders, and the photos
    /// next to it, to read ahead.
    struct ProjectSettings {
        var controls: Controls?
        var exposure: ProjectExposure = .asShot
        var placeholder: CGImage?
        var onFailure: (() -> Void)?
        var neighbours: [URL] = []
    }

    /// Opens the photo at `url` for the library, alone and with the project's settings for it: its
    /// own `photoControls` and exposure, the library's thumbnail until it renders, and the photos
    /// next to it read ahead. It takes the place of the photos opened together (``photos``).
    func open(_ url: URL, controls photoControls: Controls?, exposure savedExposure: ProjectExposure, placeholder: CGImage? = nil,
              preloading neighbours: [URL] = [], onFailure: (() -> Void)? = nil) {
        load(url, notesRecent: true, aloneUnder: [],
             project: ProjectSettings(controls: photoControls, exposure: savedExposure, placeholder: placeholder, onFailure: onFailure, neighbours: neighbours))
    }

    /// Opens `url`, one of ``photos``, as it was left if it was changed while open before
    /// (``leftAs``), and otherwise whole, as shot, with the look of the photo left. Photos chosen
    /// while others open show in the order chosen: an earlier one still decoding is dropped (a
    /// 16-bit TIFF can take seconds, a JPEG chosen after it a moment), and one the engine is
    /// already opening shows until the later one replaces it. "Opening…" stays until the newest is
    /// done. With `notesRecent`, the photo goes to the top of ``recentPhotos``.
    ///
    /// `aloneUnder` is for a photo opened alone, with the access it's read under: it takes the
    /// place of ``photos`` once it has opened, and leaves them as they were if it can't.
    ///
    /// `project` is for a photo the library opens: it opens with the project's settings, whole and
    /// then framed as they have it, not as it was left.
    private func load(_ url: URL, notesRecent: Bool, aloneUnder access: [URL]? = nil, project: ProjectSettings? = nil) {
        // The open photo's framing is as it was, should this one fail to open.
        cancelCropping()
        selectedPhoto = url
        // Access of its own, if it has any, though it's kept since the photos opened: this open may
        // still be reading after the next has replaced them, and stopped theirs.
        let scoped = url.startAccessingSecurityScopedResource()
        opensStarted += 1
        let generation = opensStarted
        isLoading = true
        errorMessage = nil
        prepareTask?.cancel()
        let previousURL = photo?.url
        openingThumbnail = project?.placeholder ?? keptThumbnail(of: url)
        var neighbours = project?.neighbours ?? []
        if project == nil, access == nil, let index = photos.firstIndex(of: url) {
            neighbours = [index + 1, index - 1].filter(photos.indices.contains).map { photos[$0] }
        }
        // Read before the neighbours are dropped, so stepping back and forth reuses them.
        let decoding = decodedPhotos[url] ?? Self.decoding(url)
        // This photo's too, so stepping back to it doesn't read it again.
        retainDecodes(for: url, neighbours: neighbours)
        decodedPhotos[url] = decoding
        // What its edit is kept by, read beside the decoding.
        let hashing = Task.detached(priority: .userInitiated) { try Self.key(of: url) }
        endOpening()
        opening = (url, signposter.beginInterval("Open", id: signposter.makeSignpostID(),
                                                 "\(url.lastPathComponent, privacy: .public)"))
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            defer {
                if generation == opensStarted {
                    openingThumbnail = nil
                    isLoading = false
                }
            }
            // Kept once the photo has taken the others' place (``replacePhotos(with:readUnder:)``):
            // ended here if it didn't open, or another was asked for first.
            var access = access
            defer { access?.forEach { $0.stopAccessingSecurityScopedResource() } }
            do {
                let engine = try await makingEngine.value
                let (image, metadata) = try await decoding.value
                let key = try await hashing.value
                guard generation == opensStarted else { return }
                // The engine opens the photo once it's done rendering the last one: stop that.
                stopRendering()
                stripTask?.cancel()
                stripTask = nil
                stopPreloading()
                // Framed as it was left, or as it is if it's the open photo, opened again. Nothing
                // frames the open photo while one opens, so it's the same once the engine is done.
                // One the library opens is whole first: its frame is in the project's settings, as
                // parts of the photo, and is worked out once its size is known.
                let framing: Framing = project != nil ? .whole : ((key == photo?.key ? askedFraming : leftAs[key]?.framing) ?? .whole)
                willOpenInEngine?(url)
                let opened: Engine.OpenedPhoto
                do {
                    opened = try await engine.open(image, framed: framing)
                } catch {
                    // The engine keeps the open photo: its renders, stopped above, start again.
                    scheduleRender()
                    throw error
                }
                self.metadata = metadata
                // Every photo opens with nothing to undo: the last photo's changes were its own, and
                // Undo would bring its exposure back with them. The photo left keeps its edit to go
                // back to, as it is now: it may have changed while this one opened.
                undoManager?.removeAllActions()
                undoManager?.disableUndoRegistration()
                // Not changes to tell the library of, nor to frame the photo by: the engine has
                // the next photo now.
                isApplyingPhotoControls = true
                // A menu open across the opening has the photo left showing what its pointer is
                // on: it's left as it was before the menu. A slider held has changed it.
                if let before = editBeforeChange, !isAdjusting {
                    edit = before
                    if let left = photo {
                        onControlsChanged?(left.url, controls, exposureEV)
                    }
                }
                keepEdit()
                if let project {
                    // The project's own settings for it, or the look in use for one not edited yet.
                    edit = Edit(controls: project.controls.flatMap { knowsStocks(of: $0) ? checked($0) : nil } ?? controls.unframed,
                                exposureEV: project.exposure.stops(in: opened.metering))
                } else {
                    // As it was left, or the look of the photo left without its crop.
                    edit = leftAs[key]?.edit ?? Edit(controls: controls.unframed)
                }
                isApplyingPhotoControls = false
                undoManager?.enableUndoRegistration()
                // What's held or open goes on with this photo, and undoes to how it opened: not to
                // the edit of the photo left.
                if editBeforeChange != nil {
                    editBeforeChange = edit
                }
                if project != nil {
                    framingsStarted += 1
                    isCropping = false
                    isLeavingCropMode = false
                }
                askedFraming = framing
                openedAs = LeftAs(edit: edit, framing: framing)
                photo = Photo(url: url, key: key, width: opened.width, height: opened.height,
                              previewWidth: opened.previewWidth, previewHeight: opened.previewHeight,
                              metering: opened.metering, meteringOverlays: opened.meteringOverlays,
                              wholeWidth: opened.wholeWidth, wholeHeight: opened.wholeHeight, framing: framing)
                // Unless others were opened while the engine opened this one: it shows until
                // theirs does, and they stay.
                if let alone = access, generation == opensStarted {
                    replacePhotos(with: [url], readUnder: alone)
                    access = nil
                }
                note("Opened \(url.lastPathComponent) (\(opened.width) × \(opened.height))")
                onPhotoOpened?(url)
                // By the photo's own path, as ``open(_:)`` looks for it.
                lastPhotos[url.deletingLastPathComponent().path(percentEncoded: false)] = url.lastPathComponent
                if addsToRecentPhotos && notesRecent {
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                    recentPhotos = NSDocumentController.shared.recentDocumentURLs
                }
                // Only replace the previous render once the engine has accepted this photo.
                if let project {
                    displayImage = project.placeholder
                    applyStoredFrame()
                }
                if generation == opensStarted {
                    preload(neighbours)
                    if let next = neighbours.first(where: { $0 != previousURL }) ?? neighbours.first,
                       let decode = decodedPhotos[next] {
                        prepareTask = Task(priority: .utility) {
                            guard let (image, _) = try? await decode.value else { return }
                            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                            guard !isAdjusting, !isRendering, savePhase == nil, generation == opensStarted else { return }
                            await engine.prepareNext(image)
                        }
                    }
                }
                loadOriginal(of: url, after: neighbours.first.flatMap { decodedPhotos[$0] })
            } catch {
                guard generation == opensStarted else { return }
                // Read again next time: the drive may be back.
                decodedPhotos[url] = nil
                // The strip's mark stays on it, if it's one of those open: the arrow keys go on
                // from it. A photo opened alone isn't, and the mark goes back to the open one.
                if !photos.contains(url) {
                    selectedPhoto = photo?.url
                }
                endOpening()
                project?.onFailure?()
                fail("Couldn't open “\(url.lastPathComponent)”", error, alert: true)
            }
        }
    }

    @ObservationIgnored private var prepareTask: Task<Void, Never>?

    /// Photos decoded ahead of being opened (``preload(_:)``), and the one being opened.
    @ObservationIgnored private var decodedPhotos: [URL: Task<(CIImage, PhotoMetadata?), Error>] = [:]

    /// Decodes `url` in the background, after `previous` if given: the slow part of opening a large
    /// TIFF from a network drive. At the priority of opening a photo, as each is one the user is
    /// about to step to (a lower one took several times as long).
    private static func decoding(_ url: URL, after previous: Task<(CIImage, PhotoMetadata?), Error>? = nil)
        -> Task<(CIImage, PhotoMetadata?), Error> {
        Task.detached(priority: .userInitiated) {
            _ = try? await previous?.value
            try Task.checkCancellation()
            return (try RGBImage.decode(contentsOf: url), PhotoMetadata(contentsOf: url))
        }
    }

    private func retainDecodes(for open: URL?, neighbours: [URL]) {
        for (url, task) in decodedPhotos where url != open && !neighbours.contains(url) {
            task.cancel()
            decodedPhotos[url] = nil
        }
    }

    /// Starts decoding the photos next to the one just opened, one after the other in the order
    /// given, so stepping to one opens it without reading its file. Keeps only these and the open one.
    private func preload(_ neighbours: [URL]) {
        retainDecodes(for: photo?.url, neighbours: neighbours)
        var previous: Task<(CIImage, PhotoMetadata?), Error>?
        for url in neighbours where decodedPhotos[url] == nil {
            let task = Self.decoding(url, after: previous)
            decodedPhotos[url] = task
            previous = task
        }
    }

    /// What the file at `url` holds, as a number of its own: the SHA-256 of its bytes, in hex as
    /// `shasum -a 256` prints it. The same for the same file wherever it lies and whatever it's
    /// called, and another once anything in it changes. Of the file as it is, not its pixels: no
    /// decoding, and none that an update to macOS could change. 0.03 s for an 11 MB DNG and 0.08 s
    /// for a 150 MB file, on an M1 Pro's own disk.
    nonisolated private static func key(of url: URL) throws -> String {
        try SHA256.hash(data: Data(contentsOf: url, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    /// Keeps how the open photo is left (``leftAs``), unless it's as it opened with nothing kept:
    /// one only looked at. Called as the photo is left, once the next has opened, and as the app
    /// quits, and written to ``editsFile`` then: each photo's as it's left, not all at the quit.
    func keepEdit() {
        guard let photo else { return }
        let left = LeftAs(edit: edit, framing: askedFraming)
        guard left != leftAs[photo.key], leftAs[photo.key] != nil || left != openedAs else { return }
        leftAs[photo.key] = left
        guard let editsFile else { return }
        do {
            try FileManager.default.createDirectory(at: editsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(leftAs).write(to: editsFile, options: .atomic)
        } catch {
            fail("Couldn't keep the edit of \(photo.name)", error)
        }
    }

    /// Reads `url` into ``original`` for the photo just opened, unless another opens meanwhile:
    /// after the photo shows, so it opens no later for it (0.05–0.45 s for 12–24 MP JPEG, HEIC and
    /// DNG files on an M1 Pro).
    private func loadOriginal(of url: URL, after preloading: Task<(CIImage, PhotoMetadata?), Error>? = nil) {
        let id = photo?.id
        // Files from the Open panel are security-scoped, and the opening task stops its access.
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            _ = try? await preloading?.value
            guard photo?.id == id else { return }
            do {
                let image = try await Task.detached(priority: .utility) { try Self.decodeOriginal(contentsOf: url) }.value
                if photo?.id == id {
                    wholeOriginal = image
                    updateOriginal()
                }
            } catch {
                // Another photo's since: its folder's access may have ended under this read, and
                // the failure would show under that photo's name.
                guard photo?.id == id else { return }
                fail("Could not read the original of \(url.lastPathComponent)", error)
            }
        }
    }

    /// `url` as macOS shows it, upright and at full size: ImageIO's decoding, as Preview's, so a
    /// RAW file has its default look rather than the engine's linear development.
    nonisolated static func decodeOriginal(contentsOf url: URL) throws -> CGImage {
        // A thumbnail made from the image with no size limit: ImageIO's way to have it upright.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary)
        else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
        }
        return image
    }

    func importFailed(_ error: Error) {
        fail("Couldn't open the file", error, alert: true)
    }

    /// Frames ``original`` from ``wholeOriginal`` as the photo is framed: away from the main actor, as
    /// it's a render of the photo's size. Meanwhile there's none to show.
    private func updateOriginal() {
        guard let whole = wholeOriginal, let photo, photo.framing != .whole else {
            original = wholeOriginal
            return
        }
        original = nil
        let (id, framing, size) = (photo.id, photo.framing, photo.wholeBounds.size)
        Task {
            let framed = await Task.detached(priority: .userInitiated) { Self.framed(whole, as: framing, of: size) }.value
            guard self.photo?.id == id, self.photo?.framing == framing, wholeOriginal === whole else { return }
            original = framed ?? whole
        }
    }

    /// `image`, all of a photo of `size` in the engine's pixels, framed as `framing` has it: scaled
    /// to `size` first, as a RAW file's size as ImageIO decodes it can differ from Core Image's.
    nonisolated private static func framed(_ image: CGImage, as framing: Framing, of size: CGSize) -> CGImage? {
        let bounds = CGRect(origin: .zero, size: framing.turned(size))
        let region = framing.crop ?? bounds
        let scaled = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(image.width),
                                                                                  y: size.height / CGFloat(image.height)))
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // Core Image measures up.
        return imageContext.createCGImage(framing.applied(to: scaled, size: size),
                                          from: CGRect(x: region.minX, y: bounds.height - region.maxY,
                                                       width: region.width, height: region.height),
                                          format: image.bitsPerComponent > 8 ? .RGBAh : .RGBA8, colorSpace: space)
    }

    /// Frames the original and the last render while the engine frames the photo.
    nonisolated private static let imageContext = CIContext()

    // MARK: Cropping

    /// Crop mode: the canvas shows all of the original, turned as marked, with the part to keep
    /// marked on it (``markedFraming``), and the settings wait. ``endCropping()`` keeps that and
    /// ``cancelCropping()`` leaves the photo as it was.
    ///
    /// The original, not the film: grain is the frame's, so a render of all of the photo, zoomed
    /// into, shows the grain larger than the crop will have it.
    private(set) var isCropping = false
    /// Crop mode is ending with the crop kept, once the engine has it: the frame stays as it was
    /// marked until the cropped photo is there to show in its place.
    private(set) var isLeavingCropMode = false
    /// What crop mode marks: the turns, the straightening and the part to keep, which is never nil
    /// there.
    private(set) var markedFraming = Framing.whole
    /// A straightening tape is being dragged or scrolled: the frame shows a fine grid.
    private(set) var isStraightening = false
    /// The angles that level the horizon Vision found in the open photo, for each quarter turn it
    /// was looked for in (``findHorizon()``).
    private(set) var horizons: [Int: Double] = [:]
    /// The quarter turns of the open photo Vision has looked, or is looking, for the horizon in.
    @ObservationIgnored private var horizonsLookedFor: Set<Int> = []
    /// What was marked before the photo was straightened: each angle is set from it, so the frame
    /// grows back as the photo turns back, however it's turned there. None once the frame is moved
    /// or resized, till the photo's straightened again.
    @ObservationIgnored private var markedBeforeStraightening: Framing?
    /// The frame is where the user put it: moved or resized on the canvas, or the photo's crop as
    /// crop mode began. Until then a shape takes the most of the photo it can.
    @ObservationIgnored private var frameIsSet = false
    /// The part marked to keep while cropping, in the pixels of the photo turned as marked, from the
    /// top left of all of it turned (``cropBounds``): what the canvas's handles move.
    var cropSelection: CGRect {
        get { markedFraming.crop ?? .zero }
        // By the canvas, as the frame is moved or resized: not one held where it is, as at the
        // photo's edge, where a drag still makes it a fraction of a pixel another.
        set {
            let marked = cropSelection
            guard [newValue.minX - marked.minX, newValue.minY - marked.minY, newValue.width - marked.width,
                   newValue.height - marked.height].contains(where: { abs($0) >= 0.1 }) else { return }
            markedFraming.crop = newValue
            frameIsSet = true
            markedBeforeStraightening = nil
        }
    }
    /// All of the photo turned as marked: what the part marked is measured in.
    var cropBounds: CGRect {
        guard let photo else { return .zero }
        return CGRect(origin: .zero, size: markedFraming.turned(photo.wholeBounds.size))
    }
    /// All of the photo turned and straightened as marked: the part marked keeps inside it.
    var straightenedPhoto: StraightenedPhoto {
        StraightenedPhoto(size: cropBounds.size, angle: markedFraming.angle)
    }
    /// The shape the part marked keeps to, and whether 3:2 and 4:5 stand upright rather than lie on
    /// their side.
    private(set) var cropShape = CropShape.asShot
    private(set) var cropShapeIsUpright = false
    /// The width and height typed for Custom, as the frame stands: nil keeps it to any shape.
    private(set) var typedCropRatio: CGSize?
    /// Width over height the part marked keeps to: nil for any.
    var cropRatio: CGFloat? {
        cropShape.ratio(upright: cropShapeIsUpright, typed: typedCropRatio, in: cropBounds.size)
    }
    /// The shape of the crop last kept: crop mode starts at it, for cropping a series of photos
    /// alike, while the app is open. As Shot until one's kept.
    @ObservationIgnored private var keptCropShape = (shape: CropShape.asShot, isUpright: false, typed: CGSize?.none)
    /// The photo's framing as crop mode began: what Cancel goes back to, and Undo once it's kept.
    @ObservationIgnored private var framingBeforeCropping = Framing.whole
    /// The framing last asked of the engine for the open photo, which ``photo`` has once it's made.
    @ObservationIgnored private var askedFraming = Framing.whole
    /// How many framings have been asked of the engine: the newest one's photo is the one that shows.
    @ObservationIgnored private var framingsStarted = 0

    /// Once the original, which crop mode shows, has loaded. Not while a photo opens, which the
    /// engine would crop in place of this one, or one saves.
    var canCrop: Bool { photo != nil && wholeOriginal != nil && engine != nil && !isLoading && savePhase == nil }

    /// In crop mode until the crop is being kept; otherwise as the photo can be framed.
    var canTurn: Bool {
        isCropping ? !isLeavingCropMode : photo != nil && engine != nil && !isLoading && savePhase == nil
    }

    /// Starts crop mode, on all of the original: a cropped photo shows whole, with its crop marked.
    /// It starts at the shape last kept, unless the photo is cropped to another.
    func beginCropping() {
        guard canCrop, !isCropping, let photo else { return }
        isCropping = true
        showsOriginal = false
        endStraightening()
        markedBeforeStraightening = nil
        framingBeforeCropping = photo.framing
        markedFraming = photo.framing
        markedFraming.crop = photo.framing.crop ?? cropBounds
        frameIsSet = photo.framing.crop != nil
        let kept = keptCropShape
        let keptRatio = kept.shape.ratio(upright: kept.isUpright, typed: kept.typed, in: cropBounds.size)
        let isKeptShape = keptRatio.map { abs(cropSelection.width - cropSelection.height * $0) <= 1 } ?? true
        if photo.framing.crop == nil || isKeptShape {
            setCropShape(kept.shape, upright: kept.isUpright, typed: kept.typed)
        } else {
            setCropShape(.custom, upright: false, typed: nil)
        }
        findHorizon()
    }

    /// Keeps the part marked to `shape`, standing as the part marked does. Custom keeps it to any
    /// shape, until a ratio is typed for it.
    func chooseCropShape(_ shape: CropShape) {
        setCropShape(shape, upright: cropSelection.height > cropSelection.width, typed: nil)
    }

    /// Keeps the part marked to `ratio`'s width by its height as typed for Custom, so 9:16 stands
    /// upright: the largest part of that shape in it. For nil, to any shape.
    func typeCropRatio(_ ratio: CGSize?) {
        setCropShape(.custom, upright: false, typed: ratio)
    }

    /// Keeps the part marked to `shape`: the largest part of that shape in what's marked, about the
    /// same middle. Until the frame is where the user put it (``frameIsSet``), the largest in all
    /// of the photo instead, as far as it goes in with the photo straightened as it is.
    private func setCropShape(_ shape: CropShape, upright: Bool, typed: CGSize?) {
        cropShape = shape
        cropShapeIsUpright = upright
        typedCropRatio = typed
        guard let ratio = cropRatio else { return }
        let marked = frameIsSet ? cropSelection : cropBounds
        let width = min(marked.width, marked.height * ratio)
        let shaped = CGRect(x: marked.midX - width / 2, y: marked.midY - width / ratio / 2,
                            width: width, height: width / ratio)
        guard !frameIsSet else {
            markedFraming.crop = shaped
            markedBeforeStraightening = nil
            return
        }
        // Angles are set from this frame now, on the photo unstraightened.
        let unstraightened = Framing(quarterTurns: markedFraming.quarterTurns, crop: shaped)
        markedBeforeStraightening = unstraightened
        straighten(unstraightened, to: markedFraming.angle)
    }

    /// Turns the photo a quarter to the left, or for −1 to the right. In crop mode the part marked
    /// turns with it; otherwise the photo turns at once, one step to undo.
    func turn(left quarters: Int) {
        guard canTurn, let photo else { return }
        if isCropping {
            markedFraming = markedFraming.turned(left: quarters, in: photo.wholeBounds.size)
            markedBeforeStraightening = markedBeforeStraightening?.turned(left: quarters, in: photo.wholeBounds.size)
            if !quarters.isMultiple(of: 2) {
                cropShapeIsUpright.toggle()
                // 16:9 typed is 9:16 turned.
                typedCropRatio = typedCropRatio.map { CGSize(width: $0.height, height: $0.width) }
            }
            findHorizon()
        } else {
            // From the framing asked for last, so turns made faster than the engine all count.
            setFraming(askedFraming.turned(left: quarters, in: photo.wholeBounds.size), from: askedFraming,
                       named: "Rotate")
        }
    }

    /// A drag or scroll of a tape begins: the frame shows a fine grid. It takes over from a turn to
    /// the horizon under way.
    func beginStraightening() {
        guard isCropping else { return }
        horizonTurn?.cancel()
        horizonTurn = nil
        isStraightening = true
    }

    func endStraightening() {
        isStraightening = false
    }

    /// Straightens the photo `angle` degrees to the right, to a tenth, from what was marked before
    /// it was straightened (``markedBeforeStraightening``), or else from what's marked: back at an
    /// angle, the frame is as it was there.
    func straighten(to angle: Double) {
        guard isCropping, !isLeavingCropMode else { return }
        let start = markedBeforeStraightening ?? markedFraming
        markedBeforeStraightening = start
        straighten(start, to: min(max((angle * 10).rounded() / 10, -45), 45))
    }

    /// Marks `start`'s frame with the photo straightened to `angle`: the frame keeps the same part
    /// of the photo in its middle and its shape, made smaller where it would reach past the photo's
    /// edge.
    private func straighten(_ start: Framing, to angle: Double) {
        guard let crop = start.crop else { return }
        let size = cropBounds.size
        let middle = StraightenedPhoto(size: size, angle: angle)
            .straightened(StraightenedPhoto(size: size, angle: start.angle).unstraightened(CGPoint(x: crop.midX, y: crop.midY)))
        markedFraming.angle = angle
        markedFraming.crop = straightenedPhoto.fitted(CGRect(x: middle.x - crop.width / 2, y: middle.y - crop.height / 2,
                                                             width: crop.width, height: crop.height))
    }

    /// The angle, to a tenth, that levels the horizon Vision found in the photo turned as marked: nil
    /// while it looks, or where it found none.
    var horizonAngle: Double? { horizons[markedFraming.quarterTurns] }

    /// Straightens the photo by its horizon (``horizonAngle``), as a click on its dot on the tapes:
    /// turning it there over half a second as a quick drag of a tape would, so the frame, the tapes,
    /// the fine grid and the trackpad's clicks go with it. At once with Reduce Motion. A drag or
    /// scroll of a tape takes over from it.
    func straightenByHorizon() {
        guard isCropping, !isLeavingCropMode, let target = horizonAngle else { return }
        endStraightening()
        let start = markedFraming.angle
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, abs(target - start) >= 0.1 else {
            straighten(to: target)
            return
        }
        beginStraightening()
        horizonTurn = Task {
            let clock = ContinuousClock()
            let began = clock.now
            var done = 0.0
            while done < 1, !Task.isCancelled, isCropping, !isLeavingCropMode {
                done = min(1, (clock.now - began) / .milliseconds(500))
                // Easing in and out.
                straighten(to: start + (target - start) * done * done * (3 - 2 * done))
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled {
                endStraightening()
            }
        }
    }

    /// The turn to the horizon under way (``straightenByHorizon()``).
    @ObservationIgnored private var horizonTurn: Task<Void, Never>?

    /// Has Vision look for the horizon in the original turned as marked, once for each quarter turn
    /// of the open photo, away from the main actor: in crop mode, for its dot on the tapes.
    private func findHorizon() {
        let turns = markedFraming.quarterTurns
        guard isCropping, let whole = wholeOriginal, let photo, !horizonsLookedFor.contains(turns) else { return }
        horizonsLookedFor.insert(turns)
        Task {
            let found: Result<Double?, any Error>
            do {
                found = .success(try await Self.levellingAngle(of: whole, turnedLeft: turns))
            } catch {
                found = .failure(error)
            }
            guard self.photo?.id == photo.id else { return }
            switch found {
            case .success(let angle?):
                horizons[turns] = min(max((angle * 10).rounded() / 10, -45), 45)
            case .success(nil):
                note("Found no horizon in \(photo.name)")
            case .failure(let error):
                horizonsLookedFor.remove(turns)
                fail("Couldn't look for the horizon in “\(photo.name)”", error)
            }
        }
    }

    /// The degrees to the right that level the horizon Vision finds in `image` turned `quarters` to
    /// the left: nil where it finds none, as where it's level already. Vision looks at it 1024
    /// pixels on the long side, away from the main actor.
    @concurrent nonisolated private static func levellingAngle(of image: CGImage, turnedLeft quarters: Int) async throws -> Double? {
        let scale = min(1, 1024 / CGFloat(max(image.width, image.height)))
        // In whole pixels: with a fraction of one at an edge, Vision found no horizon in photos
        // where it finds one otherwise.
        let size = CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        let small = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: size.width / CGFloat(image.width),
                                                                                y: size.height / CGFloat(image.height)))
        let turned = Framing(quarterTurns: quarters).applied(to: small, size: size)
        guard let horizon = try await DetectHorizonRequest().perform(on: turned) else { return nil }
        // Vision's angle turns the photo anticlockwise to level it: a photo turned 2° clockwise
        // reads +2°.
        return -horizon.angle.converted(to: .degrees).value
    }

    /// Something to reset: what's marked isn't all of the photo, unturned.
    var canResetCrop: Bool {
        guard isCropping, !isLeavingCropMode else { return false }
        return framingToKeep != .whole
    }

    /// Marks all of the photo again, unturned and unstraightened, in the shape it was shot in.
    /// Crop mode stays: Done keeps that, or another crop marked from it, and Cancel still leaves
    /// the photo as it was.
    func resetCrop() {
        guard canResetCrop else { return }
        // A turn to the horizon under way would straighten it again.
        horizonTurn?.cancel()
        horizonTurn = nil
        endStraightening()
        markedFraming = .whole
        markedFraming.crop = cropBounds
        frameIsSet = false
        setCropShape(.asShot, upright: false, typed: nil)
        findHorizon()
    }

    /// What's marked differs from the framing as crop mode began: ``endCropping()`` would change it.
    var hasCropChanges: Bool {
        isCropping && framingToKeep != framingBeforeCropping
    }

    /// Ends crop mode, framing the photo as marked, in whole pixels: one step to undo. A crop of a
    /// new shape is the one the next starts at.
    func endCropping() {
        guard isCropping, !isLeavingCropMode else { return }
        if hasCropChanges {
            keptCropShape = (cropShape, cropShapeIsUpright, typedCropRatio)
        }
        setFraming(framingToKeep, from: framingBeforeCropping, named: "Crop")
    }

    /// ``markedFraming`` with the part marked in whole pixels: no crop for all of the photo.
    private var framingToKeep: Framing {
        let bounds = cropBounds
        // The size before the place, so a square stays one.
        let size = CGSize(width: max(1, cropSelection.width.rounded()), height: max(1, cropSelection.height.rounded()))
        var framing = markedFraming
        // Straightened, the photo reaches past where it lies unstraightened, and isn't all kept: in
        // whole pixels inside it, a pixel smaller where rounding would take a corner past its edge.
        // Kept past it, the frame marked in crop mode again would have no room to move.
        guard framing.angle == 0 else {
            let photo = straightenedPhoto
            var (inside, kept) = (size, CGRect.zero)
            for _ in 0..<4 {
                let placed = photo.fitted(CGRect(x: cropSelection.midX - inside.width / 2, y: cropSelection.midY - inside.height / 2,
                                                 width: inside.width, height: inside.height))
                kept = CGRect(origin: CGPoint(x: placed.minX.rounded(), y: placed.minY.rounded()), size: inside)
                if photo.contains(kept) {
                    break
                }
                inside = CGSize(width: max(1, inside.width - 1), height: max(1, inside.height - 1))
            }
            framing.crop = kept
            return framing
        }
        let origin = CGPoint(x: min(max(0, cropSelection.minX.rounded()), bounds.width - size.width),
                             y: min(max(0, cropSelection.minY.rounded()), bounds.height - size.height))
        let kept = CGRect(origin: origin, size: size).intersection(bounds)
        framing.crop = kept == bounds ? nil : kept
        return framing
    }

    /// Ends crop mode with the photo framed as it was before: not once the crop is being kept.
    func cancelCropping() {
        guard isCropping, !isLeavingCropMode else { return }
        isCropping = false
    }

    /// Frames the photo as `framing` has it, which Undo sets back to `previous`: a step named `name`.
    private func setFraming(_ framing: Framing, from previous: Framing, named name: String) {
        if framing != previous, let undoManager {
            undoManager.registerUndo(withTarget: self) { model in
                // Not while a photo opens: the engine would frame that one. The step is spent, and
                // the photo that opens empties Undo. Undone in crop mode, the mode ends: the crop
                // it was marking is gone.
                guard !model.isLoading else { return }
                model.setFraming(previous, from: framing, named: name)
            }
            undoManager.setActionName(name)
        }
        if let photo {
            isApplyingPhotoControls = true
            undoManager?.disableUndoRegistration()
            controls.store(frame: framing, size: photo.wholeBounds.size)
            undoManager?.enableUndoRegistration()
            isApplyingPhotoControls = false
            onControlsChanged?(photo.url, controls, exposureEV)
        }
        applyFraming(framing)
    }

    /// Has the engine frame the photo as `framing` has it, and shows the result: metered again, at
    /// the exposure it had. The newest of several asked for is the one that shows. Crop mode ends
    /// with it.
    private func applyFraming(_ framing: Framing) {
        guard let engine, let photo, framing != askedFraming else {
            isCropping = false
            return
        }
        askedFraming = framing
        framingsStarted += 1
        let generation = framingsStarted
        isLeavingCropMode = isCropping
        // The engine frames once it's done rendering: stop that.
        stopRendering()
        stripTask?.cancel()
        stripTask = nil
        stopPreloading()
        Task {
            do {
                let (opened, time) = try await EngineTime.measure(on: engine) { try $0.frame(framing) }
                // A framing asked for since shows instead.
                guard generation == framingsStarted else { return }
                isCropping = false
                isLeavingCropMode = false
                // As does another photo.
                guard let shown = self.photo, shown.id == photo.id else { return }
                // Until its first render, the canvas shows the last one framed the same way: cut and
                // turned from it where it shows all of that, else nothing.
                displayImage = displayImage.flatMap { Self.cut($0, framed: shown.framing, to: framing,
                                                               of: shown.wholeBounds.size) }
                self.photo = Photo(id: shown.id, url: shown.url, key: shown.key, width: opened.width, height: opened.height,
                                   previewWidth: opened.previewWidth, previewHeight: opened.previewHeight,
                                   metering: opened.metering, meteringOverlays: opened.meteringOverlays,
                                   wholeWidth: shown.wholeWidth, wholeHeight: shown.wholeHeight, framing: framing)
                let what = framing == .whole ? "Showed all of" : framing.crop == nil ? "Turned" : "Cropped"
                note("\(what) \(shown.name) (\(opened.width) × \(opened.height)) \(time.formatted())")
            } catch {
                guard generation == framingsStarted else { return }
                isCropping = false
                isLeavingCropMode = false
                guard self.photo?.id == photo.id else { return }
                // The engine keeps the photo as it was: its renders, stopped above, start again.
                askedFraming = self.photo?.framing ?? .whole
                scheduleRender()
                fail("Couldn't crop “\(photo.name)”", error, alert: true)
            }
        }
    }

    /// `display`, a render of a photo of `size` framed `shown`, cut and turned to show it framed
    /// `framing`: nil where it doesn't show all of that, or it's straightened otherwise.
    nonisolated private static func cut(_ display: CGImage, framed shown: Framing, to framing: Framing,
                                        of size: CGSize) -> CGImage? {
        guard framing.angle == shown.angle else { return nil }
        let quarters = framing.quarterTurns - shown.quarterTurns
        // What's to show, where the render lies.
        let wanted = framing.turned(left: -quarters, in: size)
        let kept = wanted.crop ?? CGRect(origin: .zero, size: wanted.turned(size))
        let rendered = shown.crop ?? CGRect(origin: .zero, size: shown.turned(size))
        guard rendered.contains(kept) else { return nil }
        let scale = CGAffineTransform(scaleX: CGFloat(display.width) / rendered.width,
                                      y: CGFloat(display.height) / rendered.height)
        guard let part = display.cropping(to: kept.offsetBy(dx: -rendered.minX, dy: -rendered.minY)
                                              .applying(scale).integral) else { return nil }
        return quarters.isMultiple(of: 4) ? part : framed(part, as: Framing(quarterTurns: quarters),
                                                          of: CGSize(width: part.width, height: part.height))
    }

    // MARK: Rendering

    /// How long the canvas's size stays still before the photo renders at it: a window being
    /// resized changes it at every frame.
    private static let resizeDelay = Duration.milliseconds(500)

    /// Renders once per main-actor turn, however many settings changed in it.
    private func scheduleRender() {
        guard !renderScheduled else { return }
        renderScheduled = true
        Task { @MainActor in
            renderScheduled = false
            render()
        }
    }

    /// Where a render starts: a change to the controls at the quick preview; a slider let go at the
    /// reduced render, or past it if it let go over a kept one (`kept`); a new canvas size at the
    /// reduced render once it has been still for `resizeDelay`; ``wantsFullResolution`` at the
    /// whole photo.
    private enum RenderStart { case preview, reduced, kept, resized, full }

    /// What the render is doing: one situation at a time.
    private enum RenderState: Equatable {
        /// Nothing renders, and nothing waits to.
        case idle
        /// A preview is rendering: a change meanwhile waits for it to show, then renders.
        case previewing
        /// The preview or a kept render is on screen, and the blurs and grain wait for the slider to
        /// be let go: where the render carries on from then.
        case awaitingRelease(RenderStart)
        /// A new canvas size renders once ``resizeDelay`` has passed.
        case awaitingStillCanvas
        /// A render with the blurs and grain is running: at screen size, or of the whole photo.
        case rendering(wholePhoto: Bool)
        /// The screen-size render is on screen and the controls haven't changed since: the whole
        /// photo waits for a zoom.
        case awaitingZoom
    }

    /// What the render is doing. Not observed, as a preview changes it at each step of a slider: the
    /// views read ``isRendering`` and ``isRenderingFullResolution``, set here only when their own
    /// value changes.
    @ObservationIgnored private var renderState = RenderState.idle {
        didSet {
            var (rendering, wholePhoto) = (false, false)
            if case .rendering(let whole) = renderState {
                (rendering, wholePhoto) = (true, whole)
            }
            if isRendering != rendering {
                isRendering = rendering
            }
            if isRenderingFullResolution != wholePhoto {
                isRenderingFullResolution = wholePhoto
            }
        }
    }

    /// Renders the preview, then with the blurs and grain the preview leaves out, once the slider
    /// is let go if one is held (``isAdjusting``): at the size the canvas shows the photo, and the
    /// whole photo once ``wantsFullResolution``, or at once where the canvas shows it no smaller.
    /// A change cancels it, except a preview, which shows and then renders the newest controls.
    /// Controls with a kept finished render (``finishedRenders``) show it instead, at once.
    private func render(from start: RenderStart = .preview) {
        // A preview in flight shows, then renders the newest controls: cancelling it at each step
        // of a slider would leave none on screen until the slider pauses.
        guard start != .preview || renderState != .previewing else { return }
        stopRendering()
        if start == .preview {
            stripTask?.cancel()
            stripTask = nil
        }
        guard let photo, let engine else {
            displayImage = nil
            return
        }
        renderState = switch start {
        case .preview: .previewing
        // "Rendering…" from here on; the whole photo's says so once it starts.
        case .reduced, .full: .rendering(wholePhoto: false)
        case .resized: .awaitingStillCanvas
        // The kept render is on screen: what follows it is known once the render starts.
        case .kept: .idle
        }
        renderTask = Task {
            var edit = self.edit
            do {
                // Whether a kept finished render is on screen.
                var isFinished = start == .kept
                if start == .preview {
                    repeat {
                        let previewing = signposter.beginInterval("Preview", id: signposter.makeSignpostID())
                        defer { signposter.endInterval("Preview", previewing) }
                        edit = self.edit
                        isFinished = showKept(edit, photo: photo)
                        if !isFinished {
                            try await show(edit, mode: .preview, engine: engine, photo: photo)
                        }
                        // A slider may have moved again while Metal drew this frame.
                        try Task.checkCancellation()
                        if edit == self.edit {
                            let graph = try await engine.toneGraph(controls: edit.controls, exposureEV: edit.exposureEV)
                            try Task.checkCancellation()
                            if edit == self.edit { toneGraph = (graph, edit.controls) }
                        }
                    } while edit != self.edit
                    // A kept render too: what follows it (the whole photo zoomed in, 0.5–0.9 s at
                    // 24 MP, or the strips) would hold up the slider's next preview.
                    if isAdjusting {
                        renderState = .awaitingRelease(isFinished ? .kept : .reduced)
                        return
                    }
                }
                if start == .resized {
                    try await Task.sleep(for: Self.resizeDelay)
                }
                // The canvas's size once things are still.
                let longSide = reducedLongSide(of: photo)
                let reduces = start != .full && longSide < max(photo.width, photo.height)
                if reduces && !isFinished {
                    renderState = .rendering(wholePhoto: false)
                    try await show(edit, mode: .reduced(longSide: longSide), engine: engine, photo: photo)
                }
                if reduces && !wantsFullResolution {
                    renderState = .awaitingZoom
                } else {
                    renderState = .rendering(wholePhoto: true)
                    try await show(edit, mode: .full, engine: engine, photo: photo)
                    renderState = .idle
                }
                endOpening(of: photo.url)
                renderStrips(engine: engine)
            } catch {
                guard !Task.isCancelled else { return }
                endOpening(of: photo.url)
                fail("Could not render", error)
                renderState = .idle
            }
        }
    }

    /// Ends the Open interval: of the photo at `url` only, if given, as the photo left may finish
    /// a render while the next one is read.
    private func endOpening(of url: URL? = nil) {
        guard let opening, url == nil || url == opening.url else { return }
        signposter.endInterval("Open", opening.interval)
        self.opening = nil
    }

    /// Stops the render under way, and what waits on one: a slider's release, a new canvas size's
    /// wait, or zooming in for the whole photo.
    private func stopRendering() {
        renderTask?.cancel()
        renderState = .idle
    }

    /// The long side renders are reduced to: the canvas's (the preview's before it has a size).
    private func reducedLongSide(of photo: Photo) -> Int {
        canvasLongSide > 0 ? canvasLongSide : max(photo.previewWidth, photo.previewHeight)
    }

    /// Puts the kept finished render of `edit` on screen, if there is one.
    private func showKept(_ edit: Edit, photo: Photo) -> Bool {
        let longSide = reducedLongSide(of: photo)
        guard let image = finishedRenders.object(forKey: RenderKey(edit: edit, longSide: longSide)) else {
            return false
        }
        displayImage = image
        shownMode = .reduced(longSide: longSide)
        note("Showed the kept screen size (\(image.width) × \(image.height))")
        return true
    }

    /// Renders the photo and puts it on screen, unless a newer change has made it stale.
    private func show(_ edit: Edit, mode: RenderMode, engine: Engine, photo: Photo) async throws {
        let (display, time) = try await EngineTime.measure(on: engine) {
            try $0.display(controls: edit.controls, exposureEV: edit.exposureEV, mode: mode)
        }
        try Task.checkCancellation()
        displayImage = display
        shownMode = mode
        if mode == .preview && isAdjustingBurn {
            burnMask = try await engine.burnMask(controls: edit.controls, exposureEV: edit.exposureEV)
        }
        if case .reduced(let longSide) = mode {
            finishedRenders.setObject(display, forKey: RenderKey(edit: edit, longSide: longSide),
                                      cost: display.bytesPerRow * display.height)
            onFinishedRender?(photo.url, display)
        }
        let size = mode == .full ? "\(photo.width) × \(photo.height)" : "\(display.width) × \(display.height)"
        let name = switch mode {
        case .preview: "preview"
        case .thumbnail: "thumbnail"
        case .reduced: "screen size"
        case .full, .export: "full resolution"
        }
        note("Rendered \(name) (\(size)) \(time.formatted())")
    }

    /// Shows what burns as a Burn slider is taken hold of, before it moves (the previews it renders
    /// then show it from ``show(_:mode:engine:photo:)``).
    private func updateBurnMask() {
        guard let engine, photo != nil else { return }
        let edit = edit
        Task {
            do {
                let mask = try await engine.burnMask(controls: edit.controls, exposureEV: edit.exposureEV)
                if isAdjustingBurn {
                    burnMask = mask
                }
            } catch {
                fail("Could not show what burns", error)
            }
        }
    }

    /// What a kept render shows: `NSCache` wants an object key.
    private nonisolated final class RenderKey: NSObject {
        let edit: Edit
        let longSide: Int

        init(edit: Edit, longSide: Int) {
            (self.edit, self.longSide) = (edit, longSide)
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? RenderKey else { return false }
            return edit == other.edit && longSide == other.longSide
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(edit)
            hasher.combine(longSide)
            return hasher.finalize()
        }
    }

    // MARK: Thumbnail strips

    /// Each strip (``Controls/Strip``) has this many frames, rendered in preview mode on a small
    /// image of the photo (``RenderMode/thumbnail``). Halation, grain and glare barely show at that
    /// size, so they have none.
    static let framesPerStrip = 5
    /// Each strip's frames, left to right. A strip whose control changes nothing the controls show
    /// (a print setting while the film shows, say) has none.
    private(set) var strips: [Controls.Strip: [CGImage]] = [:]
    /// The edit the strips were made for.
    @ObservationIgnored private var stripEdit: Edit?
    /// Makes the strips for the controls; a change to them stops it (``render(from:)``).
    @ObservationIgnored private var stripTask: Task<Void, Never>?

    /// The range a strip's control spans.
    func range(of strip: Controls.Strip) -> ClosedRange<Double> {
        switch strip {
        case .exposure: exposureRange
        case .couplerSaturation: Controls.range(\.couplerSaturation)
        case .printExposure: Controls.range(\.printExposure)
        }
    }

    /// Renders the strips for the edit, unless they show it or are being made for it. Each frame is
    /// a render of its own, so a change's preview waits on one frame at most; each strip shows once
    /// all its frames are done.
    private func renderStrips(engine: Engine) {
        let edit = edit
        guard edit != stripEdit, stripTask == nil else { return }
        stripTask = Task {
            // The frames' own times and waits, added up: between frames, a change's preview may go first.
            var time = EngineTime()
            var count = 0
            do {
                for strip in Controls.Strip.allCases {
                    guard strip.applies(to: edit.controls, films: films) else {
                        strips[strip] = nil
                        continue
                    }
                    let span = range(of: strip)
                    var frames: [CGImage] = []
                    for frame in 0..<Self.framesPerStrip {
                        // The value at the middle of the frame.
                        let value = span.lowerBound
                            + (Double(frame) + 0.5) / Double(Self.framesPerStrip) * (span.upperBound - span.lowerBound)
                        let framed = edit.setting(strip, to: value)
                        let (image, frameTime) = try await EngineTime.measure(on: engine) {
                            try $0.display(controls: framed.controls, exposureEV: framed.exposureEV, mode: .thumbnail)
                        }
                        frames.append(image)
                        time += frameTime
                        try Task.checkCancellation()
                    }
                    strips[strip] = frames
                    count += frames.count
                }
                stripEdit = edit
                stripTask = nil
                note("Rendered \(count) thumbnails \(time.formatted())")
            } catch {
                guard !Task.isCancelled else { return }
                stripTask = nil
                fail("Could not render the thumbnails", error)
            }
        }
    }

    // MARK: Choices rendered ahead

    /// Renders what a menu offers, while it's open (``preload(_:)``).
    @ObservationIgnored private var preloadTask: Task<Void, Never>?

    /// Renders each of `choices` (what choosing each stock or filter of a menu sets the controls
    /// to, in order) with every effect at the canvas's size into the kept renders, so the menu
    /// shows a choice finished the moment the pointer is on it (``showKept(_:photo:)``). One render
    /// at a time, as the strips are made: a choice the pointer reaches before its turn waits on one
    /// render at most. As many as fill half the kept renders' memory, so they can't push each
    /// other out.
    func preload(_ choices: [Controls]) {
        stopPreloading()
        guard let photo, let engine else { return }
        let longSide = reducedLongSide(of: photo)
        let scale = min(1, Double(longSide) / Double(max(photo.width, photo.height)))
        // At least 1 px a side, as renders are: a canvas narrowed to a sliver fits a panorama 0 px tall.
        let bytes = max(1, Int(Double(photo.width) * scale)) * max(1, Int(Double(photo.height) * scale)) * 4
        // At the photo's exposure, as a choice shows.
        let exposureEV = exposureEV
        let keys = choices.prefix(finishedRenders.totalCostLimit / 2 / bytes)
            .map { RenderKey(edit: Edit(controls: $0, exposureEV: exposureEV), longSide: longSide) }
        preloadTask = Task {
            // The choices' own times and waits, added up: between choices, a preview may go first.
            var time = EngineTime()
            var count = 0
            do {
                for key in keys where finishedRenders.object(forKey: key) == nil {
                    let edit = key.edit
                    let (display, choiceTime) = try await EngineTime.measure(on: engine) {
                        try $0.display(controls: edit.controls, exposureEV: edit.exposureEV, mode: .reduced(longSide: longSide))
                    }
                    try Task.checkCancellation()
                    finishedRenders.setObject(display, forKey: key, cost: display.bytesPerRow * display.height)
                    time += choiceTime
                    count += 1
                }
                if count > 0 {
                    note("Rendered \(count) choices ahead \(time.formatted())")
                }
            } catch {
                guard !Task.isCancelled else { return }
                fail("Could not render the choices ahead", error)
            }
        }
    }

    /// Stops ``preload(_:)``; what it has rendered stays kept.
    func stopPreloading() {
        preloadTask?.cancel()
        preloadTask = nil
    }

    // MARK: Saving and cancelling

    /// Not in crop mode, where the engine has all of the photo, whatever is marked to keep.
    var canSave: Bool { !isLoading && photo != nil && engine != nil && savePhase == nil && !isCropping }
    var canCancel: Bool { savePhase != nil }

    /// Shows `panel` as a sheet on the key window (the photo's, unless the Log is in front), or on
    /// its own if no window is, and gives the place chosen.
    private func destination(from panel: NSSavePanel) async -> URL? {
        let response = if let window = NSApp.keyWindow {
            await panel.beginSheetModal(for: window)
        } else {
            await panel.begin()
        }
        return response == .OK ? panel.url : nil
    }

    /// Renders the photo at full resolution, encoded in Display P3, and writes it where the Save panel says:
    /// 16-bit TIFF or PNG, or JPEG, as its format menu sets the name's extension. The suggested name
    /// has the film in it, so saving can't replace a JPEG original by accident.
    ///
    /// An `NSSavePanel`, not SwiftUI's `fileExporter` as Save Preset and Export LUT use: the exporter
    /// renders as its panel closes, as a `Transferable`'s export, and an export that throws stops the
    /// app. ⌘. cancels the render by throwing, and SwiftUI then raises an exception in
    /// `-[NSFileWrapper setPreferredFilename:]` (from `FileExportOperation.makeFirstFile`), which
    /// aborts the app (macOS 27.2, #291).
    func save() {
        guard let photo, let engine else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg, .tiff, .png]
        panel.showsContentTypes = true
        panel.nameFieldStringValue = "\((photo.name as NSString).deletingPathExtension) – \(filmName).jpg"
        panel.canCreateDirectories = true
        panel.directoryURL = Self.homeFolder
        Task {
            guard let url = await destination(from: panel) else { return }
            let type = UTType(filenameExtension: url.pathExtension) ?? .jpeg
            let (edit, metadata, record) = (edit, metadata, editRecord)
            savePhase = "Rendering \(url.lastPathComponent) at full resolution…"
            saveTask = Task {
                let saving = signposter.beginInterval("Save", id: signposter.makeSignpostID())
                defer { signposter.endInterval("Save", saving); savePhase = nil; saveTask = nil }
                do {
                    let (image, rendering) = try await EngineTime.measure(on: engine) {
                        try $0.export(controls: edit.controls, exposureEV: edit.exposureEV, as: type)
                    }
                    try Task.checkCancellation()
                    savePhase = "Writing \(url.lastPathComponent)…"
                    let writing = ContinuousClock.now
                    try await Task.detached(priority: .userInitiated) {
                        try image.write(to: url, as: type, metadata: metadata, record: record)
                    }.value
                    let time = EngineTime(waited: rendering.waited, took: rendering.took + (.now - writing))
                    note("Saved \(url.lastPathComponent) \(time.formatted([.seconds, .milliseconds]))")
                } catch is CancellationError {
                    note("Cancelled saving \(url.lastPathComponent)")
                } catch {
                    fail("Couldn't save “\(url.lastPathComponent)”", error, alert: true)
                }
            }
        }
    }

    /// A photo for ``exportPhotos(_:to:as:)``: its file, its settings and the name to save it as.
    struct ExportJob {
        let url: URL
        let controls: Controls
        let exposure: ProjectExposure
        let name: String
    }

    /// Renders each job at full resolution and writes it into `folder` as `type`, one at a time on
    /// the engine, which holds one photo: the open photo opens again after. Cancel stops it after
    /// the photo rendering. Returns how many were written.
    func exportPhotos(_ jobs: [ExportJob], to folder: URL, as type: UTType) async -> Int {
        guard let engine, savePhase == nil else { return 0 }
        prepareTask?.cancel()
        let reopen = photo.map { ($0.url, controls, exposureEV) }
        stopRendering()
        stripTask?.cancel()
        stripTask = nil
        stopPreloading()
        var written = 0
        let task = Task {
            let folderScoped = folder.startAccessingSecurityScopedResource()
            defer { if folderScoped { folder.stopAccessingSecurityScopedResource() } }
            let ext = type.preferredFilenameExtension ?? "jpg"
            // Overlap one independent CGImage write with the next render. Drain before
            // choosing another filename and before relinquishing the folder's access.
            var writer: Task<Void, Never>?
            for (index, job) in jobs.enumerated() {
                if Task.isCancelled { break }
                savePhase = "Exporting \(index + 1) of \(jobs.count): \(job.name)…"
                let scoped = job.url.startAccessingSecurityScopedResource()
                defer { if scoped { job.url.stopAccessingSecurityScopedResource() } }
                do {
                    let (image, metadata) = try await Task.detached(priority: .userInitiated) {
                        (try RGBImage.decode(contentsOf: job.url), PhotoMetadata(contentsOf: job.url))
                    }.value
                    let opened = try await engine.open(image)
                    let look = checked(job.controls)
                    let exposureEV = job.exposure.stops(in: opened.metering)
                    let frame = look.frame(for: CGSize(width: opened.width, height: opened.height))
                    if frame != .whole { _ = try await engine.frame(frame) }
                    let rendered = try await engine.export(controls: look, exposureEV: exposureEV, as: type)
                    let record = editRecord(for: job.controls, exposureEV: exposureEV)
                    await writer?.value
                    try Task.checkCancellation()
                    writer = Task {
                        do {
                            let destination = try await Task.detached(priority: .userInitiated) {
                                let destination = Self.unusedURL(in: folder, name: job.name, extension: ext)
                                try rendered.write(to: destination, as: type, metadata: metadata, record: record)
                                return destination
                            }.value
                            written += 1
                            note("Exported \(destination.lastPathComponent)")
                        } catch {
                            fail("Couldn't export “\(job.url.lastPathComponent)”", error)
                        }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    fail("Couldn't export “\(job.url.lastPathComponent)”", error)
                }
            }
            await writer?.value
        }
        saveTask = task
        await task.value
        savePhase = nil
        saveTask = nil
        if let (url, controls, exposure) = reopen {
            // With the settings it had, and the photos opened together left as they are.
            load(url, notesRecent: false, project: ProjectSettings(controls: controls, exposure: ProjectExposure(offset: exposure)))
        }
        return written
    }

    /// `name.ext` in `folder`, or `name 2.ext` and so on if that's taken.
    nonisolated private static func unusedURL(in folder: URL, name: String, extension ext: String) -> URL {
        var candidate = folder.appending(path: "\(name).\(ext)")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            candidate = folder.appending(path: "\(name) \(number).\(ext)")
            number += 1
        }
        return candidate
    }

    /// Stops a save; the GPU stops at its next memory flush.
    func cancel() {
        saveTask?.cancel()
    }

    /// The finished photo, for Share and Copy, while a photo is open and not being cropped.
    var finishedPhoto: FinishedPhoto? {
        guard !isCropping else { return nil }
        return photo.map { FinishedPhoto(model: self, name: ($0.name as NSString).deletingPathExtension) }
    }

    /// The finished photo as a JPEG named `name`, as Save writes one, in a folder of its own in the
    /// temporary folder: what Share and Copy send (``FinishedPhoto``).
    func finishedFile(named name: String) async throws -> URL {
        let engine = try await makingEngine.value
        let (edit, metadata, record) = (edit, metadata, editRecord)
        let (image, rendering) = try await EngineTime.measure(on: engine) {
            try $0.export(controls: edit.controls, exposureEV: edit.exposureEV, as: .jpeg)
        }
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "\(name).jpg")
        let writing = ContinuousClock.now
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try image.write(to: url, as: .jpeg, metadata: metadata, record: record)
        }.value
        let time = EngineTime(waited: rendering.waited, took: rendering.took + (.now - writing))
        note("Rendered \(url.lastPathComponent) to share \(time.formatted([.seconds, .milliseconds]))")
        return url
    }

    /// What a saved photo records of its edit: the film and paper (or the film, scanned), the
    /// exposure as the slider shows it and the adjustments switched on, by their sidebar names.
    var editRecord: EditRecord { editRecord(for: controls, exposureEV: exposureEV) }

    private func editRecord(for controls: Controls, exposureEV: Double) -> EditRecord {
        let filmName = films.first { $0.stock == controls.film }?.name ?? controls.film
        let paperName = papers.first { $0.stock == controls.paper }?.name ?? controls.paper
        func diffusion(_ filter: Parameters.DiffusionFilter.Family, _ strength: Double, on lens: String) -> String {
            "\(filter.name) \(strength.formatted(.number.precision(.fractionLength(0...3)))) on the \(lens)"
        }
        var summary = [controls.scanFilm ? "\(filmName), scanned" : "\(filmName) printed on \(paperName)"]
        let stops = exposureEV.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
        summary.append("\(stops) EV")
        if controls.cameraDiffusion.active {
            summary.append(diffusion(controls.cameraDiffusion.filterFamily, controls.cameraDiffusion.strength, on: "lens"))
        }
        if controls.halation { summary.append("halation") }
        if controls.couplers { summary.append("couplers") }
        if controls.grain { summary.append("grain") }
        if !controls.scanFilm {
            if controls.burn { summary.append("burn") }
            if controls.enlargerDiffusion.active {
                summary.append(diffusion(controls.enlargerDiffusion.filterFamily, controls.enlargerDiffusion.strength,
                                         on: "enlarger"))
            }
            if controls.glare { summary.append("glare") }
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return EditRecord(software: "SpektraMac \(version)", summary: summary.joined(separator: " · "),
                          keywords: (controls.scanFilm ? [filmName] : [filmName, paperName]) + ["SpektraMac"],
                          controls: controls, exposureEV: exposureEV)
    }

    /// The exposure as the slider shows it, signed, to a tenth of a stop.
    private var exposureText: String {
        exposureEV.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
    }

    // MARK: LUTs

    var canExportLUT: Bool { engine != nil }
    /// Spektrafilm's LUT tool's default size: trilinear interpolation between its entries is
    /// within ΔE2000 0.56 of exact (Portra 400 → Portra Endura), a 1 MB file.
    private static let lutSize = 33
    /// macOS declares no type for `.cube` files, so the Export LUT panel gets a dynamic one.
    nonisolated static let cubeType = UTType(filenameExtension: "cube", conformingTo: .text)!

    /// Drives the Export LUT panel (`fileExporter`); ``exportLUT()`` sets it.
    var isExportingLUT = false
    /// What the Export LUT panel writes, made before it opens: an export that throws as a
    /// `fileExporter`'s panel closes stops the app (``save()``).
    private(set) var lutFile: LUTFile?
    /// What the Export LUT panel suggests, and the LUT's title if the file keeps it.
    var lutName: String { controls.scanFilm ? filmName : "\(filmName) – \(paperName)" }

    /// Renders the controls' look as a `.cube` LUT for LightCraft, which applies one to its
    /// display-encoded sRGB, exposed as the exposure slider shows (``Engine/lut(controls:size:)``),
    /// titled ``lutName``, then opens the Export LUT panel to write it.
    func exportLUT() {
        guard let engine else { return }
        let (edit, stops, title) = (edit, exposureText, lutName)
        let comments = [
            "Made with SpektraMac from Spektrafilm by Andrea Volpato (https://github.com/andreavolpato/spektrafilm).",
            "Film and paper data: CC BY-SA 4.0.",
            controls.scanFilm ? "Film: \(filmName), scanned" : "Film: \(filmName), printed on \(paperName)",
            "Exposure: \(stops) EV",
            "Input and output: sRGB, encoded",
        ]
        Task {
            do {
                let lut = try await engine.lut(controls: edit.controls, exposureEV: edit.exposureEV, size: Self.lutSize)
                lutFile = LUTFile(lut: lut, title: title, comments: comments, stops: stops)
                isExportingLUT = true
            } catch {
                fail("Couldn't export the LUT", error, alert: true)
            }
        }
    }

    /// What the Export LUT panel says once it's done. The LUT's title, the name LightCraft shows, is
    /// the file's: the export can't know a name typed in the panel, so a file named otherwise is
    /// written again with its own.
    func lutExported(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            guard let exported = lutFile else { return }
            let title = url.deletingPathExtension().lastPathComponent
            if title != exported.title {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try exported.lut.cube(title: title, comments: exported.comments).write(to: url, options: .atomic)
            }
            note("Exported LUT \(url.lastPathComponent) at \(exported.stops) EV")
        } catch {
            fail("Couldn't export the LUT", error, alert: true)
        }
    }

    // MARK: Presets

    var canUsePresets: Bool { engine != nil }
    /// Drives the Save Preset panel (`fileExporter`); ``savePreset()`` sets it.
    var isSavingPreset = false
    /// What the Save Preset panel writes, made before it opens, as for Export LUT (``lutFile``).
    private(set) var presetFile: PresetFile?

    func savePreset() {
        do {
            presetFile = PresetFile(json: try controls.unframed.preset(), filename: "\(filmName).json")
            isSavingPreset = true
        } catch {
            fail("Couldn't save the preset", error, alert: true)
        }
    }

    /// What the Save Preset panel says once it's done.
    func presetSaved(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let url): note("Saved preset \(url.lastPathComponent)")
        case .failure(let error): fail("Couldn't save the preset", error, alert: true)
        }
    }

    func openPreset(_ url: URL) {
        // Files from the Open panel are security-scoped.
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let preset = try Controls(preset: Data(contentsOf: url))
            guard knowsStocks(of: preset) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [
                    NSLocalizedDescriptionKey: "Unknown film or paper (\(preset.film), \(preset.paper))",
                ])
            }
            actionName = "Open Preset"
            var opened = checked(preset, from: url.lastPathComponent)
            opened = opened.resetting(.crop, to: controls)
            controls = opened
            actionName = nil
            note("Opened preset \(url.lastPathComponent)")
        } catch {
            fail("Couldn't open the preset", error, alert: true)
        }
    }

    /// Whether `controls`' film and paper are among those the app has.
    private func knowsStocks(of controls: Controls) -> Bool {
        films.contains { $0.stock == controls.film } && papers.contains { $0.stock == controls.paper }
    }

    private static let lastSettingsKey = "lastSettings"

    /// Keeps the controls for the next launch, which starts with them (``lastSettings()``): the app
    /// calls it as it quits.
    func storeSettings() {
        do {
            try defaults.set(controls.unframed.preset(), forKey: Self.lastSettingsKey)
        } catch {
            logger.error("Could not keep the settings: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The settings the app last quit with, checked as a preset is; none if their film or paper is
    /// gone.
    private func lastSettings() -> Controls? {
        guard let preset = defaults.data(forKey: Self.lastSettingsKey) else { return nil }
        do {
            let settings = try Controls(preset: preset)
            return knowsStocks(of: settings) ? checked(settings, from: "the last settings") : nil
        } catch {
            fail("Ignored the last settings", error)
            return nil
        }
    }

    /// Makes the current controls what choosing this film applies from now on.
    func makeDefaultForFilm() {
        do {
            try defaults.set(controls.unframed.preset(), forKey: Self.defaultsKey(controls.film))
            note("Made these settings the default for \(filmName)")
        } catch {
            fail("Couldn't make these settings the default for \(filmName)", error, alert: true)
        }
    }

    /// Forgets the film's saved defaults and returns the look, every control of it, to the app's
    /// own. The exposure stays as it is, as when a film is chosen or a preset opened: it's the
    /// photo's (#377). Undo brings the saved defaults back with the controls.
    func restoreFactoryDefaults() {
        setSavedDefaults(nil, for: controls.film)
        actionName = "Restore Factory Defaults"
        var factory = Controls().choosing(film: controls.film, from: films)
        factory = factory.resetting(.crop, to: controls)
        controls = factory
        actionName = nil
        // The defaults' undo, in the same step, has the name even if the controls were already these.
        undoManager?.setActionName("Restore Factory Defaults")
        note("Restored the factory defaults for \(filmName)")
    }

    /// Stores `preset` as `film`'s saved defaults, or forgets them for nil; Undo puts back what was.
    private func setSavedDefaults(_ preset: Data?, for film: String) {
        let key = Self.defaultsKey(film)
        let previous = defaults.data(forKey: key)
        defaults.set(preset, forKey: key)
        undoManager?.registerUndo(withTarget: self) { model in
            model.setSavedDefaults(previous, for: film)
        }
    }

    private static func defaultsKey(_ film: String) -> String { "filmDefaults.\(film)" }

    /// What a photo not edited yet opens with: the film and paper in use, and the rest from the
    /// film's saved defaults or the app's own, rather than the last photo's edit.
    func startingControls() -> Controls {
        var start = defaults.data(forKey: Self.defaultsKey(controls.film))
            .flatMap { try? Controls(preset: $0) } ?? Controls()
        start.film = controls.film
        start.paper = controls.paper
        start.scanFilm = controls.scanFilm
        start = start.unframed
        return checked(start)
    }

    private func savedDefaults(for film: String) -> Controls? {
        guard let preset = defaults.data(forKey: Self.defaultsKey(film)) else { return nil }
        do {
            return checked(try Controls(preset: preset), from: "the saved defaults for \(film)")
        } catch {
            fail("Ignored the saved defaults for \(film)", error)
            return nil
        }
    }

    /// `controls` read from a preset (or a film's saved defaults) made what the app can render
    /// (``Controls/checked(films:)``). Says in the log what it changed, if `source` names the preset.
    private func checked(_ controls: Controls, from source: String? = nil) -> Controls {
        var (checked, changed) = controls.checked(films: films)
        if controls.usesFrameCoordinates { checked = checked.resetting(.crop, to: controls) }
        if let source, !changed.isEmpty {
            note("Changed \(changed.formatted(.list(type: .and))) from \(source) to what SpektraMac can render")
        }
        return checked
    }

    // MARK: Undo

    /// The window's undo manager, which Edit › Undo and Redo use (``ContentView`` sets it). Undo goes
    /// back through the settings whichever photo is open, as they carry over from one to the next.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// The edit as a drag or an open menu found it: what they change undoes in one step once it
    /// ends (``endChange()``).
    @ObservationIgnored private var editBeforeChange: Edit?
    /// The next undo step's name, for a change named by what made it rather than what it changed.
    @ObservationIgnored private var actionName: String?

    /// Holds the changes to the edit a drag or an open menu makes, to undo in one step.
    func beginChange() {
        if editBeforeChange == nil {
            editBeforeChange = edit
        }
    }

    /// Ends what ``beginChange()`` began: if the edit changed, one undo step sets it back.
    func endChange() {
        guard let before = editBeforeChange else { return }
        editBeforeChange = nil
        if edit != before {
            registerUndo(from: before)
        }
    }

    /// Lets Undo set the edit back to `previous`, the look and the exposure whole, named after the
    /// settings group the change was in unless ``actionName`` names it. Undoing sets the edit,
    /// which registers Redo, as named.
    private func registerUndo(from previous: Edit) {
        guard let undoManager else { return }
        let name = actionName ?? Edit.groupName(changedFrom: previous, to: edit)
        undoManager.registerUndo(withTarget: self) { model in
            model.actionName = name
            model.edit = previous
            model.actionName = nil
        }
        undoManager.setActionName(name)
    }

    func restoreWholeFrame() {
        guard let photo else { return }
        setFraming(.whole, from: photo.framing, named: "Reset Crop")
    }

    private func applyStoredFrame() {
        guard let photo else { return }
        applyFraming(controls.frame(for: photo.wholeBounds.size))
    }

    // MARK: Adjustments

    /// The settings' groups (``Controls/Adjustment``), as Photos groups its adjustments.
    typealias Adjustment = Controls.Adjustment

    /// Whether `adjustment`'s controls are what choosing the film applies.
    func isAtDefaults(_ adjustment: Controls.Adjustment) -> Bool {
        edit == edit.resetting(adjustment, to: Edit(controls: resetDefaults(for: controls.film)))
    }

    /// Returns `adjustment`'s controls to what choosing the film applies, and for the Exposure group
    /// the exposure to as shot.
    func reset(_ adjustment: Controls.Adjustment) {
        edit = edit.resetting(adjustment, to: Edit(controls: resetDefaults(for: controls.film)))
    }

    /// What a Reset button returns its controls to: the film's saved defaults, or the app's own.
    /// Saved defaults that can't be read were reported when the film was chosen, so here they're
    /// the app's own.
    private func resetDefaults(for film: String) -> Controls {
        defaults.data(forKey: Self.defaultsKey(film))
            .flatMap { try? Controls(preset: $0) }.map { checked($0) } ?? Controls()
    }

    /// `target` with `groups`' controls from `source`: pasting edits or a preset that keeps only
    /// some groups.
    static func copying(_ groups: Set<Adjustment>, from source: Controls, into target: Controls) -> Controls {
        groups.reduce(target) { $0.resetting($1, to: source) }
    }

    /// Sets the controls to `new` (checked as a preset is), as one undo step named `name`.
    func apply(_ new: Controls, exposure: ProjectExposure? = nil, named name: String) {
        actionName = name
        edit = Edit(controls: checked(new), exposureEV: photo.flatMap { exposure?.stops(in: $0.metering) } ?? exposureEV)
        actionName = nil
    }

    /// `controls` brought within the app's ranges and stocks, as a preset is when opened.
    func checkedControls(_ controls: Controls) -> Controls { checked(controls) }

    // MARK: Helpers

    /// The most entries ``log`` keeps: each step of a slider adds one, and the Log window lays them
    /// all out at each. Console keeps every message (``logger``).
    private static let logLimit = 1000

    private func note(_ message: String) {
        log.append(LogEntry(message: message))
        if log.count > Self.logLimit {
            log.removeFirst(log.count - Self.logLimit)
        }
        logger.notice("\(message, privacy: .public)")
    }

    /// Shows `error` under the window's title and logs it; for something the user asked for, also
    /// in an alert (`alert`), titled with `context`.
    private func fail(_ context: String, _ error: Error, alert: Bool = false) {
        errorMessage = "\(context): \(error.localizedDescription)"
        note("⚠️ \(errorMessage ?? context)")
        if alert {
            failure = Failure(title: "\(context).", message: error.localizedDescription)
        }
    }
}

/// The orders the photos opened together can be in (``PhotoModel/photoOrder``): by name, by when
/// they were taken, or by a date of the file's, under Finder's names for those in its View ›
/// Sort By. By a date, the newest first.
nonisolated enum PhotoOrder: String, CaseIterable {
    case name = "Name"
    case dateTaken = "Date Taken"
    case dateAdded = "Date Added"
    case dateModified = "Date Modified"
    case dateCreated = "Date Created"

    /// The date of a file it sorts by: none for the name, or for when the photo was taken, which
    /// the photo says, not the file.
    var dateKey: URLResourceKey? {
        switch self {
        case .name, .dateTaken: nil
        case .dateAdded: .addedToDirectoryDateKey
        case .dateModified: .contentModificationDateKey
        case .dateCreated: .creationDateKey
        }
    }
}

/// A LUT as Export LUT writes it, titled `title` (``PhotoModel/exportLUT()``).
nonisolated struct LUTFile: Transferable {
    let lut: LUT
    let title: String
    let comments: [String]
    /// The exposure it carries, as the slider shows it, for the Log.
    let stops: String
    /// What the Export LUT panel says above its name field. Here, with the exposure the LUT was
    /// made at, so the window's body, which shows the panel, reads no control for it (#386).
    var message: String {
        "The LUT carries this exposure (\(stops) EV) and every setting a LUT can hold. Grain, halation, glare, the burn, highlight boost and the sharper edges of the couplers' Edge contrast depend on neighbouring pixels or the whole photo, so they're left out."
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: PhotoModel.cubeType) { $0.lut.cube(title: $0.title, comments: $0.comments) }
    }
}

/// The controls as Save Preset writes them (``Controls/preset()``).
nonisolated struct PresetFile: Transferable {
    let json: Data
    /// What the Save Preset panel suggests as the file's name: the film's as the preset was made,
    /// kept here for the window's body, as ``LUTFile/message`` is (#386).
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { $0.json }
    }
}

/// How long work on the engine waited for it, and took once the engine started on it. The engine
/// does one thing at a time, so a preview asked for while a photo opens waits until it's open: timed
/// from the asking, a 100 ms preview read as a 4-second one (#298).
struct EngineTime {
    var waited = Duration.zero
    var took = Duration.zero

    /// Runs `work` on `engine` and times it: from when the engine starts on it, and, apart, the wait
    /// before that. The engine's API needn't change for it: `run(_:on:)` is isolated to the engine,
    /// so it reads the clock as the engine starts on the work.
    static func measure<T: Sendable>(on engine: Engine, _ work: @Sendable (isolated Engine) throws -> T)
        async throws -> (T, EngineTime) {
        let asked = ContinuousClock.now
        let (value, started, finished) = try await run(work, on: engine)
        return (value, EngineTime(waited: started - asked, took: finished - started))
    }

    /// `work` on `engine`, with when it started and finished there.
    private static func run<T: Sendable>(_ work: @Sendable (isolated Engine) throws -> T,
                                         on engine: isolated Engine)
        throws -> (T, started: ContinuousClock.Instant, finished: ContinuousClock.Instant) {
        let started = ContinuousClock.now
        let value = try work(engine)
        return (value, started, .now)
    }

    static func += (total: inout EngineTime, time: EngineTime) {
        total.waited += time.waited
        total.took += time.took
    }

    /// "in 98 ms", then ", after waiting 3 911 ms" if it waited a millisecond or more, in `units`.
    func formatted(_ units: Set<Duration.UnitsFormatStyle.Unit> = [.milliseconds]) -> String {
        let style = Duration.UnitsFormatStyle.units(allowed: units)
        let wait = waited >= .milliseconds(1) ? ", after waiting \(waited.formatted(style))" : ""
        return "in \(took.formatted(style))\(wait)"
    }
}

/// The finished photo as Share and Copy send it: a JPEG at full resolution, as Save
/// writes one, rendered only when what receives it asks (``PhotoModel/finishedFile(named:)``).
nonisolated struct FinishedPhoto: Transferable {
    let model: PhotoModel
    /// The file's name, without its extension: the photo's.
    let name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .jpeg) { photo in
            SentTransferredFile(try await photo.model.finishedFile(named: photo.name))
        }
        .suggestedFileName { "\($0.name).jpg" }
    }
}
