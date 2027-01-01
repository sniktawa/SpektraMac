import XCTest

/// How long each action takes in the app, against Xcode's baselines for this Mac (#407): launching,
/// opening a photo to its final render, a step of a slider to its preview, the next photo, and
/// saving.
///
/// The app marks each action with a signpost interval (`PhotoModel`'s `signposter`), which
/// `XCTOSSignpostMetric` times from inside the app, without the test's clicks and waits. Around it,
/// `XCTClockMetric` times the action as the test sees it, from its click or key until the window
/// says it's done, and `XCTMemoryMetric` reads the app's memory. `XCTApplicationLaunchMetric` times
/// launching. The photos opened and saved are 24 MP, as a camera's are. A step of a slider renders
/// the preview, which is the same size for any photo, so it's timed on the tests' small one.
extension SpektraMacUITests {
    /// Launching the app with no photo to open, to its first frame.
    @MainActor func testTimeOfLaunching() throws {
        try launch()
        defer { quit() }
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            app.launch()
        }
    }

    /// Opening a photo as Finder's Open With does, another each time, to its final render.
    @MainActor func testTimeOfOpeningAPhoto() throws {
        try launch()
        defer { quit() }
        var photo: URL?
        try measureTime(of: "Open", prepare: { photo = try writePhoto(named: "Opened \(step + 1).jpg", width: 6000, height: 4000) }) {
            guard let photo else { return }
            open([photo])
            waitTillDone(showing: photo.lastPathComponent)
        }
    }

    /// A click on the exposure strip, at a new place each time, to its preview. The measuring goes
    /// on to the final render, which the clock's time takes in.
    @MainActor func testTimeOfASliderStep() throws {
        try launch()
        defer { quit() }
        showTab(.camera)
        waitTillDone()
        let strip = panel.sliders["Exposure"]
        try measureTime(of: "Preview") {
            strip.coordinate(withNormalizedOffset: CGVector(dx: 0.4 + 0.04 * Double(step), dy: 0.5)).click()
            waitTillDone()
        }
    }

    /// The next of the photos opened together, View › Next Photo, to its final render.
    @MainActor func testTimeOfTheNextPhoto() throws {
        try launch()
        defer { quit() }
        open(try (1...8).map { try writePhoto(named: "Photo \($0).jpg", width: 6000, height: 4000) })
        waitTillDone(showing: "Photo 1.jpg")
        try measureTime(of: "Open") {
            chooseFromViewMenu("Next Photo")
            waitTillDone(showing: "Photo \(step + 2).jpg")
        }
    }

    /// Saving the photo, as a new file each time, from the Save panel's Save to the file written.
    @MainActor func testTimeOfSaving() throws {
        try launch()
        defer { quit() }
        open([try writePhoto(named: "Saved.jpg", width: 6000, height: 4000)])
        waitTillDone(showing: "Saved.jpg")
        var saved: [URL] = []
        try measureTime(of: "Save", prepare: { saved.append(fillSavePanel(name: "Saved \(step + 1).jpg")) }) {
            app.typeKey(.return, modifierFlags: [])
            waitTillDone(showing: "Saved.jpg")
        }
        for file in saved {
            XCTAssert(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)), "\(file.lastPathComponent) saved")
        }
    }

    // MARK: Timing

    /// Times `action` five times, by `signpost`'s interval in the app and by the clock, with the
    /// app's memory. `prepare` runs before each, unmeasured, and the strips and thumbnails then have
    /// a second to render after it, unmeasured too.
    @MainActor private func measureTime(of signpost: String, prepare: () throws -> Void = {}, _ action: () -> Void) throws {
        let options = XCTMeasureOptions()
        options.invocationOptions = [.manuallyStart, .manuallyStop]
        let metrics: [XCTMetric] = [
            XCTOSSignpostMetric(subsystem: "nainajnahO.SpektraMac", category: "PointsOfInterest", name: signpost),
            XCTClockMetric(),
            XCTMemoryMetric(application: app),
        ]
        step = 0
        var failure: Error?
        measure(metrics: metrics, options: options) {
            do {
                try prepare()
            } catch {
                failure = error
            }
            startMeasuring()
            action()
            stopMeasuring()
            Thread.sleep(forTimeInterval: 1)
            step += 1
        }
        if let failure { throw failure }
    }

    /// Waits till the main window shows the photo `name`, if given, and its subtitle has said what
    /// the canvas shows for half a second, rather than what the app is doing. Until a preview
    /// shows, the subtitle still says what the canvas showed before it: a render about to start
    /// says so in less.
    @MainActor private func waitTillDone(showing name: String? = nil) {
        let window = app.windows["main"]
        let deadline = Date.now + 60
        var done: (title: String, since: Date)?
        while Date.now < deadline {
            let title = window.title
            if (name.map(title.hasPrefix) ?? true) && (title.contains("Screen size") || title.contains("Full resolution")) {
                if let done, done.title == title {
                    if Date.now.timeIntervalSince(done.since) >= 0.5 { return }
                } else {
                    done = (title, .now)
                }
            } else {
                done = nil
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("The window still says “\(window.title)” after 60 s")
    }

    /// Opens File › Save…'s panel and fills it in to save `name` in the test's folder, short of
    /// pressing Save. Go to Folder, given a file's path, opens its folder and puts its name in: the
    /// panel's own fields take seconds to find.
    @MainActor private func fillSavePanel(name: String) -> URL {
        app.typeKey("s", modifierFlags: .command)
        XCTAssert(app.sheets.firstMatch.waitForExistence(timeout: 10), "the Save panel")
        app.typeKey("g", modifierFlags: [.command, .shift])
        let file = folder.appending(path: name)
        app.typeText(file.path(percentEncoded: false) + "\n")
        return file
    }
}
