import AppKit
import Darwin
import IOKit
import XCTest

/// What each action costs the app, in CPU time and energy, and what it costs left alone (#404).
/// The heat a person feels is the energy the Mac uses, which macOS counts per process.
///
/// Each action is measured with XCTest's `measure(metrics:)`: XCTCPUMetric for the app's CPU time,
/// cycles and instructions, ``EnergyMetric`` for its energy and ``GPUTimeMetric`` for its GPU time,
/// against Xcode's baselines for this Mac, in `SpektraMac.xcodeproj/xcshareddata/xcbaselines`. The
/// energy macOS counts is the CPU's alone: a second of the GPU kept busy read 8 mJ, the 3 ms of CPU
/// that ran it. Each iteration waits a fixed time for the action's renders to finish, so they're in
/// it. The actions are those of the app's evaluation tests (#403). Left alone with a photo open, the
/// app is held to budgets of its own instead: next to nothing, where a baseline's percentage would be
/// of almost nothing.
///
/// The test runner reads the app's use with `proc_pid_rusage`, which its sandbox allows by an
/// exception in `SpektraMacUITests.entitlements`: Xcode signs every macOS UI test runner sandboxed.
extension SpektraMacUITests {
    // MARK: Actions

    /// The exposure strip moved a little: a click and a drag of a few frames, each a step of the
    /// strip, then the screen-size render. To a new place each time: at one it has been at, the app
    /// shows the render it kept instead.
    @MainActor func testCostOfASliderStep() throws {
        try measureCost(before: { showTab(.camera) }) {
            dragExposure(from: 0.5 + 0.03 * Double(step), to: 0.52 + 0.03 * Double(step))
        }
    }

    /// The exposure strip dragged across most of its width and let go, to a new place each time.
    @MainActor func testCostOfASliderDrag() throws {
        try measureCost(before: { showTab(.camera) }) {
            let start = [0.2, 0.8, 0.25, 0.75, 0.3, 0.7][step % 6]
            dragExposure(from: start, to: 1 - start)
        }
    }

    /// Opening a photo, another each time, as Finder's Open With does. The test's runner writes it,
    /// which the app's costs don't count.
    @MainActor func testCostOfOpeningAPhoto() throws {
        try measureCost(settling: 3) {
            open([try writePhoto(named: "Opened \(step + 1).jpg")])
        }
    }

    /// The next of the photos opened together, View › Next Photo: from the menu, as ⌘] is another
    /// key on a keyboard without brackets of its own, such as a Swedish one.
    @MainActor func testCostOfTheNextPhoto() throws {
        try measureCost(photos: 8) {
            chooseFromViewMenu("Next Photo")
        }
    }

    /// Another of the settings' tabs.
    @MainActor func testCostOfASettingsTab() throws {
        try measureCost {
            showTab(step.isMultiple(of: 2) ? .camera : .film)
        }
    }

    /// Crop mode, Image › Crop, and leaving it.
    @MainActor func testCostOfCropMode() throws {
        try measureCost {
            app.typeKey("k", modifierFlags: .command)
            Thread.sleep(forTimeInterval: 1)
            app.typeKey("k", modifierFlags: .command)
        }
    }

    /// Undo of a change to the exposure: the change isn't measured, Edit › Undo is.
    @MainActor func testCostOfUndo() throws {
        try measureCost(manually: true, before: { showTab(.camera) }) {
            dragExposure(from: 0.5 + 0.03 * Double(step), to: 0.52 + 0.03 * Double(step))
            Thread.sleep(forTimeInterval: 2)
            startMeasuring()
            app.typeKey("z", modifierFlags: .command)
        }
    }

    // MARK: Left alone

    /// A photo open and nothing touched for 10 seconds costs next to nothing: within the budgets
    /// below, rather than a baseline, as a percentage of next to nothing is noise. A timer is
    /// caught by its wakeups, even one that does nothing when it fires.
    @MainActor func testCostOfTheAppLeftAlone() throws {
        try launch()
        defer { quit() }
        Thread.sleep(forTimeInterval: 3)
        let process = try XCTUnwrap(launchedProcess(), "the app's process")
        let (before, gpuTimeBefore) = (try usage(of: process), gpuTime(of: process))
        // It has rendered its photo: none at all means it can't be read.
        guard gpuTimeBefore > 0 else { throw GPUTimeError(process: process) }
        Thread.sleep(forTimeInterval: 10)
        let (after, gpuTimeAfter) = (try usage(of: process), gpuTime(of: process))
        let cpu = Double(after.ri_user_time + after.ri_system_time - before.ri_user_time - before.ri_system_time) * timebase / 1e9
        let energy = Double(after.ri_energy_nj - before.ri_energy_nj) / 1e6
        let gpu = Double(gpuTimeAfter - gpuTimeBefore) / 1e9
        XCTAssertLessThan(cpu, idleCPUBudget, "CPU time left alone for 10 s, in seconds")
        XCTAssertLessThan(energy, idleEnergyBudget, "energy left alone for 10 s, in millijoules")
        XCTAssertLessThan(gpu, idleGPUBudget, "GPU time left alone for 10 s, in seconds")
        XCTAssertLessThanOrEqual(after.ri_interrupt_wkups - before.ri_interrupt_wkups, idleWakeupBudget,
                                 "the app's threads woken left alone for 10 s")
    }

    // MARK: Measuring

    /// Launches the app with `photos` open, does what comes `before`, then measures `action`, and
    /// the `settling` seconds after it in which its renders finish, five times. `manually`, the
    /// action starts the measuring itself, after what it doesn't measure. `step` counts the
    /// iterations, for an action that goes somewhere new each time.
    @MainActor private func measureCost(photos: Int = 1, settling: TimeInterval = 2, manually: Bool = false,
                                        before: () -> Void = {}, _ action: () throws -> Void) throws {
        try launch(photos: photos)
        defer { quit() }
        before()
        // The first render, the strips and the thumbnails, before the first iteration.
        Thread.sleep(forTimeInterval: 3)
        let process = try XCTUnwrap(launchedProcess(), "the app's process")
        let options = XCTMeasureOptions()
        if manually {
            options.invocationOptions = [.manuallyStart]
        }
        step = 0
        var failure: Error?
        let metrics: [XCTMetric] = [XCTCPUMetric(application: app), EnergyMetric(process: process), GPUTimeMetric(process: process)]
        measure(metrics: metrics, options: options) {
            do {
                try action()
            } catch {
                failure = error
            }
            Thread.sleep(forTimeInterval: settling)
            step += 1
        }
        if let failure { throw failure }
    }

    /// The iteration under way, from 0.
    @MainActor var step: Int {
        get { Self.step }
        set { Self.step = newValue }
    }

    @MainActor private static var step = 0

    /// Drags the Camera tab's exposure strip from a click at `start` to `end`, parts of its width, as
    /// a person does: the click puts the exposure there. XCUITest's `adjust(toNormalizedSliderPosition:)`
    /// drags again when it lands off its place, which made one step cost twice another.
    @MainActor private func dragExposure(from start: Double, to end: Double) {
        let strip = panel.sliders["Exposure"]
        strip.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
            .click(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.5)))
    }

    /// Opens `photos` in the app under test, as Finder's Open With does.
    @MainActor func open(_ photos: [URL]) {
        let opened = expectation(description: "Opened \(photos.map(\.lastPathComponent))")
        NSWorkspace.shared.open(photos, withApplicationAt: builtApp, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            XCTAssertNil(error)
            opened.fulfill()
        }
        wait(for: [opened], timeout: 30)
    }

    /// The app the tests built, beside their runner.
    private var builtApp: URL {
        Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "SpektraMac.app")
    }

    /// The process of the app under test: of the app the tests built, not an installed copy.
    @MainActor private func launchedProcess() -> pid_t? {
        NSWorkspace.shared.runningApplications
            .first { $0.bundleURL?.standardizedFileURL == builtApp.standardizedFileURL }?.processIdentifier
    }
}

// MARK: The budgets left alone

// What the app may use left alone for 10 seconds with a photo open. In 8 runs on an M1 Pro, it used
// 8–14 ms of CPU, 0.4–0.9 mJ, no GPU time, and its threads were woken 7–13 times (12 in 6 of them).
// The CPU and energy budgets leave room for a run that used 59 ms and 75 mJ: one of 3 with a timer
// planted that fired each second and did nothing, which can't cost that. The timer took the wakeups
// to 20–27 in 6 runs, and their budget is between the two.

/// CPU time, in seconds: 1 % of a core.
private let idleCPUBudget = 0.1
/// Energy, in millijoules: 10 mW on average.
private let idleEnergyBudget = 100.0
/// GPU time, in seconds: less than a preview's render.
private let idleGPUBudget = 0.01
/// Times the app's threads were woken (`ri_interrupt_wkups`), as a timer's firing wakes one.
private let idleWakeupBudget: UInt64 = 17

// MARK: Energy

/// The energy a process has used, as macOS counts it (`proc_pid_rusage`, `ri_energy_nj`), over an
/// iteration of `measure(metrics:)`: XCTest's own metrics have none.
final class EnergyMetric: NSObject, XCTMetric {
    private let process: pid_t
    private var start: UInt64 = 0
    private var end: UInt64 = 0

    init(process: pid_t) {
        self.process = process
    }

    func copy(with zone: NSZone? = nil) -> Any {
        EnergyMetric(process: process)
    }

    func willBeginMeasuring() {
        start = (try? usage(of: process).ri_energy_nj) ?? 0
    }

    func didStopMeasuring() {
        end = (try? usage(of: process).ri_energy_nj) ?? 0
    }

    func reportMeasurements(from startTime: XCTPerformanceMeasurementTimestamp,
                            to endTime: XCTPerformanceMeasurementTimestamp) throws -> [XCTPerformanceMeasurement] {
        guard start > 0, end >= start else { throw UsageError(process: process) }
        return [XCTPerformanceMeasurement(identifier: "nainajnahO.SpektraMac.energy", displayName: "Energy",
                                          doubleValue: Double(end - start) / 1e6, unitSymbol: "mJ", polarity: .prefersSmaller)]
    }
}

// MARK: GPU time

/// The GPU time a process has used over an iteration of `measure(metrics:)`, as the GPU's driver
/// counts it for each process that has it open (the time Activity Monitor's GPU column shows).
final class GPUTimeMetric: NSObject, XCTMetric {
    private let process: pid_t
    private var start: UInt64 = 0
    private var end: UInt64 = 0

    init(process: pid_t) {
        self.process = process
    }

    func copy(with zone: NSZone? = nil) -> Any {
        GPUTimeMetric(process: process)
    }

    func willBeginMeasuring() {
        start = gpuTime(of: process)
    }

    func didStopMeasuring() {
        end = gpuTime(of: process)
    }

    func reportMeasurements(from startTime: XCTPerformanceMeasurementTimestamp,
                            to endTime: XCTPerformanceMeasurementTimestamp) throws -> [XCTPerformanceMeasurement] {
        // The app has rendered its photo before the measuring starts: none at all means it can't be read.
        guard start > 0 else { throw GPUTimeError(process: process) }
        return [XCTPerformanceMeasurement(identifier: "nainajnahO.SpektraMac.gpuTime", displayName: "GPU Time",
                                          doubleValue: Double(end - start) / 1e9, unitSymbol: "s", polarity: .prefersSmaller)]
    }
}

/// The GPU time `process` has used so far, in nanoseconds: the sum of `accumulatedGPUTime` over the
/// GPU's user clients it opened, children of the GPU in the I/O Registry, as `ioreg -c
/// AGXDeviceUserClient` lists them. 0 before it has opened one, or if the registry no longer says:
/// `AppUsage` isn't documented.
func gpuTime(of process: pid_t) -> UInt64 {
    let gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
    guard gpu != IO_OBJECT_NULL else { return 0 }
    defer { IOObjectRelease(gpu) }
    var children: io_iterator_t = 0
    guard IORegistryEntryGetChildIterator(gpu, kIOServicePlane, &children) == KERN_SUCCESS else { return 0 }
    defer { IOObjectRelease(children) }
    var total: UInt64 = 0
    while case let client = IOIteratorNext(children), client != IO_OBJECT_NULL {
        defer { IOObjectRelease(client) }
        let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        guard creator?.hasPrefix("pid \(process),") == true,
              let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [[String: Any]] else { continue }
        total += usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }.reduce(0, +)
    }
    return total
}

/// `process`'s resource use so far: its CPU time, in Mach time units (``timebase``), and its energy.
func usage(of process: pid_t) throws -> rusage_info_v6 {
    var info = rusage_info_v6()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(process, RUSAGE_INFO_V6, $0) }
    }
    guard result == 0 else { throw UsageError(process: process) }
    return info
}

/// Nanoseconds in a Mach time unit, which `rusage_info`'s times are in: 125 / 3 on Apple silicon.
let timebase: Double = {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return Double(info.numer) / Double(info.denom)
}()

struct GPUTimeError: Error, CustomStringConvertible {
    let process: pid_t
    var description: String { "No GPU time of process \(process) in the I/O Registry" }
}

struct UsageError: Error, CustomStringConvertible {
    let process: pid_t
    var description: String { "No resource use of process \(process): \(String(cString: strerror(errno)))" }
}
