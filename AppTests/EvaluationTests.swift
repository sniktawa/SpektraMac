import AppKit
import Observation
import OSLog
import SpektraEngine
import SwiftUI
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import SpektraMac

extension PhotoModelTests {
    /// What each action makes SwiftUI evaluate again, and what the engine renders: the menus, the
    /// window's body, its toolbar, the settings panel and the photo strip (#403). Every smoothness
    /// regression so far was one of them evaluated again at each step of a slider or as a photo opened
    /// (#148, #386, #390), and was found by feel.
    ///
    /// The window is the app's ``ContentView`` in a window of the test's own, with its toolbar, and a
    /// model of the test's own, so a run leaves the app's settings and Open Recent as they were. Its
    /// views log each evaluation of their body while ``Evaluations/areLogged``, with SwiftUI's
    /// `_logChanges()`, read back from the process's own log. SwiftUI's instrument names the views too,
    /// but only those made after the recording starts, in a recording of every process on the Mac. The
    /// menus are `Commands`, which can't log: they count as evaluated when a property of the model they
    /// read changes, as SwiftUI's Observation tracks it.
    ///
    /// Where the issue sets no rule, a test holds an action to the most it evaluated in 25 runs when the
    /// test was written, and one more: whether two of the model's changes land in one update of the
    /// window or two depends on timing, which moved each count by one. More is a regression to look
    /// at, fewer a ceiling to lower. What none of them evaluated stays at none.
    ///
    /// It's a suite in ``PhotoModelTests``, so that its tests run one at a time with that suite's, as
    /// its model has an engine of its own on the one GPU too: beside them, a photo there wasn't
    /// decoded within the 50 ms its test gives it (#443).
    @Suite
    final class EvaluationTests {
        private let folder = URL.temporaryDirectory.appending(path: "EvaluationTests-\(UUID().uuidString)")
        private let suite: String
        private let defaults: UserDefaults
        private let model: PhotoModel
        /// The project the window's views and the menus read: an empty one of the test's own.
        private let library: LibraryModel
        private let window: NSWindow

        init() async throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            suite = folder.appending(path: "Settings.plist").path
            defaults = try #require(UserDefaults(suiteName: suite))
            model = PhotoModel(defaults: defaults, addsToRecentPhotos: false)
            library = LibraryModel(photos: model, project: folder.appending(path: "Test.spektraproject"))
            let content = NSHostingView(rootView: ContentView().environment(model).environment(library))
            // The toolbar is the window's, as it is in the app's own window.
            content.sceneBridgingOptions = [.toolbars, .title]
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = content
            window.makeKeyAndOrderFront(nil)
            Evaluations.areLogged = true
            try await until { !model.films.isEmpty }
        }

        isolated deinit {
            Evaluations.areLogged = false
            window.close()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }

        // MARK: A slider

        /// A held slider's step renders one preview, and evaluates none of the menus, the window, the
        /// toolbar or the strip: each of them read the controls once (#148, #386). After the drag's first
        /// step, which shows the window's subtitle going from the screen size to the preview's.
        @Test(.tags(.logic)) func sliderStepEvaluatesNoneButTheSettings() async throws {
            try await open(2)
            model.isAdjusting = true
            let first = model.log.count
            model.controls.printExposure += 0.1
            try await until { messages(since: first).contains(where: isPreview) }
            let step = try await evaluations { model.controls.printExposure += 0.1 } until: { $0.contains(where: isPreview) }
            #expect(!step.menus && step.window == 0 && step.toolbar == 0 && step.strip == 0, "\(step)")
            #expect(step.renders.count(where: isPreview) == 1, "\(step.renders)")
            model.isAdjusting = false
        }

        /// A slider dragged and let go: a preview at most at each step, then the finished render once,
        /// and none of the menus, the toolbar or the strip. The window's subtitle says what shows: the
        /// preview at the first step, then rendering, then the finished render.
        @Test(.tags(.logic)) func sliderDrag() async throws {
            try await open(2)
            let drag = try await evaluations {
                model.isAdjusting = true
                for _ in 0..<5 {
                    let before = model.log.count
                    model.controls.printExposure += 0.1
                    try await until { messages(since: before).contains(where: isPreview) }
                }
                model.isAdjusting = false
            } until: { $0.contains(where: isFinished) && $0.contains(where: isStrips) }
            #expect(!drag.menus && drag.toolbar == 0 && drag.strip == 0, "\(drag)")
            #expect(drag.window <= 5, "\(drag)")
            #expect(drag.renders.count(where: isPreview) <= 5, "\(drag.renders)")
            #expect(drag.renders.count(where: isFinished) == 1, "\(drag.renders)")
        }

        // MARK: Photos

        /// Opening photos, two together, so the strip shows. Its rule, each evaluated once at most,
        /// waits for #390: until then, no more than when the test was written.
        @Test(.tags(.logic)) func openingPhotos() async throws {
            let urls = try [photo(1), photo(2)]
            let opening = try await evaluations { model.open(urls) } until: { $0.contains(where: isStrips) }
            // The strip shows, so a test that finds it unevaluated means something.
            #expect(opening.strip >= 1, "\(opening)")
            #expect(opening.isAtMost((window: 8, toolbar: 0, settings: 4, strip: 3)), "\(opening)")
            #expect(opening.renders.count(where: isPreview) == 1, "\(opening.renders)")
        }

        /// The next of the photos opened together.
        @Test(.tags(.logic)) func nextPhoto() async throws {
            try await open(2)
            let next = try await evaluations { model.step(by: 1) } until: { $0.contains(where: isStrips) }
            #expect(next.isAtMost((window: 7, toolbar: 0, settings: 5, strip: 0)), "\(next)")
        }

        // MARK: The window

        /// Crop mode, and leaving it.
        @Test(.tags(.logic)) func crop() async throws {
            try await open(1)
            let crop = try await evaluations {
                model.beginCropping()
                try await settle()
                model.cancelCropping()
            } until: { _ in !model.isCropping }
            #expect(crop.isAtMost((window: 4, toolbar: 4, settings: 0, strip: 0)), "\(crop)")
        }

        /// Undo of a slider's change: a preview and the finished render, as the change did, and none of
        /// the menus, the toolbar or the strip. The window's subtitle follows the renders.
        @Test(.tags(.logic)) func undo() async throws {
            try await open(2)
            let undoManager = try #require(model.undoManager, "The window has no undo manager")
            let before = model.log.count
            undoManager.beginUndoGrouping()
            model.controls.printExposure += 0.1
            undoManager.endUndoGrouping()
            try await until { messages(since: before).contains(where: isStrips) }
            try await settle()
            let undo = try await evaluations { undoManager.undo() } until: { $0.contains(where: isStrips) }
            #expect(!undo.menus && undo.toolbar == 0 && undo.strip == 0, "\(undo)")
            #expect(undo.isAtMost((window: 4, toolbar: 0, settings: 5, strip: 0)), "\(undo)")
        }

        // MARK: Counting

        /// What an action made SwiftUI evaluate again, and what the engine rendered.
        struct Evaluated: CustomStringConvertible {
            /// Whether a property of the model that the menus read changed.
            var menus = false
            /// Each view's evaluations, by its type's name.
            var views: [String: Int] = [:]
            /// What SwiftUI said changed, for each evaluation.
            var changes: [String] = []
            var renders: [String] = []

            var window: Int { views["ContentView", default: 0] }
            var toolbar: Int { views["ShowPicker", default: 0] + views["MoreButton", default: 0] }
            var settings: Int { views["SettingsPanel", default: 0] }
            var strip: Int { views["PhotoStrip", default: 0] }

            /// Whether the window, the toolbar, the settings panel and the strip were each evaluated
            /// no more than `most` times.
            func isAtMost(_ most: (window: Int, toolbar: Int, settings: Int, strip: Int)) -> Bool {
                window <= most.window && toolbar <= most.toolbar && settings <= most.settings && strip <= most.strip
            }

            var description: String {
                "menus \(menus), window \(window), toolbar \(toolbar), settings \(settings), strip \(strip), "
                    + "renders \(renders): \(changes)"
            }
        }

        /// Runs `action`, waits until the Log's messages since it satisfy `done` and the window has
        /// updated, and counts what was evaluated in the meantime.
        private func evaluations(during action: () async throws -> Void,
                                 until done: ([String]) -> Bool) async throws -> Evaluated {
            try await settle()
            let menus = Mutex(false)
            withObservationTracking {
                evaluate(AppCommands(model: model, library: library))
                evaluate(ViewCommands(model: model))
            } onChange: {
                menus.withLock { $0 = true }
            }
            let start = Date.now
            let logged = model.log.count
            try await action()
            try await until { done(messages(since: logged)) }
            try await settle()

            var evaluated = Evaluated(menus: menus.withLock { $0 }, renders: messages(since: logged))
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: store.position(date: start), matching:
                NSPredicate(format: "subsystem == 'com.apple.SwiftUI' AND category == 'Changed Body Properties'"))
            for case let entry as OSLogEntryLog in entries where entry.date >= start {
                // "ContentView: _model changed."
                let name = String(entry.composedMessage.prefix { $0 != ":" })
                evaluated.views[name, default: 0] += 1
                evaluated.changes.append(entry.composedMessage)
            }
            return evaluated
        }

        /// Evaluates `commands`' body, as SwiftUI does. Through `any Commands`, not inlined: with their
        /// own types, the test target doesn't link, as SwiftUI doesn't export a part of them.
        @inline(never) private func evaluate(_ commands: any Commands) {
            _ = commands.body
        }

        /// Lets SwiftUI update the window for what's changed, and the log catch up.
        private func settle() async throws {
            try await Task.sleep(for: .milliseconds(300))
        }

        // MARK: Helpers

        /// Opens `count` photos, the first showing, once its renders are done.
        private func open(_ count: Int) async throws {
            let urls = try (1...count).map { try photo($0) }
            let before = model.log.count
            model.open(urls)
            try await until { messages(since: before).contains(where: isStrips) }
        }

        /// Photo `number`, of 1200 × 800 in the test's folder: a gradient, a little different for
        /// each, as a photo's edit is kept by its contents.
        private func photo(_ number: Int) throws -> URL {
            let context = try #require(CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let shade = Double(number) / 10
            let colours = [CGColor(srgbRed: 0.05, green: 0.1, blue: 0.4, alpha: 1), CGColor(srgbRed: 0.95, green: 0.7, blue: shade, alpha: 1)]
            let gradient = try #require(CGGradient(colorsSpace: nil, colors: colours as CFArray, locations: nil))
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1200, y: 800), options: [])
            let url = folder.appending(path: "\(number).jpg")
            let record = EditRecord(software: "EvaluationTests", summary: "", keywords: [], controls: Controls())
            try #require(context.makeImage()).write(to: url, as: .jpeg, metadata: nil, record: record)
            return url
        }

        private func messages(since start: Int) -> [String] {
            model.log.dropFirst(start).map(\.message)
        }

        private func isPreview(_ message: String) -> Bool {
            message.hasPrefix("Rendered preview") || message.hasPrefix("Showed the kept screen size")
        }

        /// The render that follows a preview once things are still: the canvas's size, or the whole
        /// photo where the canvas shows it no smaller.
        private func isFinished(_ message: String) -> Bool {
            message.hasPrefix("Rendered screen size") || message.hasPrefix("Rendered full resolution")
        }

        /// The strips are the last of a photo's renders.
        private func isStrips(_ message: String) -> Bool {
            message.contains("thumbnails in")
        }

        /// What the Log said last, when a wait timed out.
        private struct TimedOut: Error {
            let log: [String]
        }

        private func until(timeout: Duration = .seconds(30), _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                guard ContinuousClock.now < deadline else { throw TimedOut(log: model.log.suffix(8).map(\.message)) }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
    }
}
