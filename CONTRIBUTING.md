# Contributing to SpektraMac

Thanks for helping. SpektraMac has one maintainer, [@nainajnahO](https://github.com/nainajnahO), so most of this is
about making a change easy to review. Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md).

## Before you start

- **A bug, something you'd like, or an accessibility barrier?**
  [Open an issue](https://github.com/nainajnahO/SpektraMac/issues/new/choose) and pick its form, which asks for what's
  needed.
- **A security problem?** Don't open an issue: report it privately, as [SECURITY.md](SECURITY.md) says.
- **Small fixes**, such as a crash, a typo or a wrong label, can go straight to a pull request.
- **Anything bigger**, such as a new control, a change to the simulation or a reworked view, starts with an issue, so
  we can agree on it before you spend time on it. To take on an open issue, say so in it.

## Native first

SpektraMac is meant to be a Mac app through and through: built on what Apple's frameworks already do, and looking and
behaving like the apps Apple makes. This is often called platform-native development, and it applies to the engine and
the interface alike.

- **Reach for the framework before writing your own.** When Apple's frameworks have a ready-made way to do a step, use
  it, for image processing, decoding and analysis as much as for layout and controls. Code written by hand to do the
  same job is usually weaker by design: Apple's version is tuned for the Mac's GPU and hardware, tested across far more
  uses than this app's, and improved with each macOS at no cost here. Write your own only when no framework does the
  job, and say why in a comment.
- **Port the model, not the code.** The engine follows Spektrafilm's physics, not its Python line by line (an
  idiomatic port rather than a literal one). A framework that does a step a little differently is still the better
  choice when the difference is measured and stays small, and when it's faster or more accurate in its own right.
  Matching the original exactly isn't the goal in itself. [docs/porting.md](docs/porting.md) shows each place the
  engine does this, measured.
- **Look and behave like a Mac app.** Follow Apple's
  [Human Interface Guidelines](https://developer.apple.com/design/human-interface-guidelines/), and use the system's
  own controls, materials, windows, menus and shortcuts, so the app looks current on each macOS without work of its
  own. When in doubt, do it the way Apple's own apps do. A custom control is for when the system has none, and should
  then look and work like a system one, accessibility included.

## Build and test

Build and run the app as in the README's [Build from source](README.md#build-from-source): macOS 27 or newer,
Xcode 27, and your own signing team or **Sign to Run Locally**.

The tests run from five test plans of the shared SpektraMac scheme:

- **Fast**, [`Fast.xctestplan`](Fast.xctestplan), for every pull request: the engine's tests, in `Engine/Tests/`, and
  the app's logic tests and its pictures, in `AppTests/`, under Metal's validation. About a minute and a half once
  built.
- **Slow**, [`Slow.xctestplan`](Slow.xctestplan), for when you can leave the Mac alone: the UI tests, in `UITests/`.
  About twenty-nine and a half minutes, and they take over the screen.
- **Sanitizers**, [`Sanitizers.xctestplan`](Sanitizers.xctestplan), with the Slow plan: the engine's and the app's
  tests again, all but the pictures, under Address and Undefined Behavior Sanitizer (see [Runtime checks](#runtime-checks)). About three
  minutes.
- **ThreadSanitizer**, [`ThreadSanitizer.xctestplan`](ThreadSanitizer.xctestplan), with the Slow plan: the app's
  tests again, all but the pictures, under Thread Sanitizer. A few minutes.
- **Coverage**, [`Coverage.xctestplan`](Coverage.xctestplan), with the Slow plan: the same tests again, measuring how
  much of the code they run (see [Code coverage](#code-coverage)). About four and a half minutes.

The gate, which every pull request passes before it merges, runs the Fast plan:

```sh
tools/test.sh
```

To run the Slow plan the same way, and the Sanitizers, ThreadSanitizer and Coverage plans after it:

```sh
tools/test.sh --slow
```

Xcode calls a run passed with tests cancelled or skipped, as the parity tests are without their reference data (a test
with arguments shows as passed even when some of its cases didn't run), and says it succeeded when a filter matches
nothing. The script reads the run's result bundle and fails on a test that failed, on a test or one of its arguments
that was cancelled or skipped, and on a target of the plan that ran no test, naming them. In a worktree, which has no
`golden/`, it reads the main checkout's. It prints only what failed and what didn't run, keeps the full log and the
result bundle in the folder it names, and deletes the app the run built, so that copy doesn't show in Spotlight or
Finder's Open With.

Then it runs the plan's tests that the branch adds or changes again, until one fails: 20 times each in the Fast plan, 5
in the Slow, whose UI tests take up to a few minutes each. So a test that fails one run in five doesn't merge on a lucky
run. Each test repeats in a run of its own, so the time limit below holds for each test's repetitions, not for all of
them together.
A test counts as changed when a line the branch changes since it left `origin/main` is in its function: the nearest
`func` above the line. A change to a helper alone repeats no test.

A run that hasn't finished within 20 minutes, or 40 for the Slow plan, build included, is stopped and fails: a run can
hang before its first test starts, where the plans' time limits don't reach, as every run did while Automation Mode
still asked for a password.

The app it builds has a bundle id of its own, `nainajnahO.Tests.SpektraMac`, with its own settings and kept edits. So
quitting the installed SpektraMac, by hand or to install a new build, leaves the copy the tests are running alone. The id
ends in `SpektraMac` because `XCTHitchMetric` measures only a process named as the id's last part.

It runs the plan in Release, where the engine's tests take about 30 seconds on an M1 Pro instead of six minutes. A test
plan can't choose a build configuration, and Release isn't built for the tests' `@testable import`, so the script sets
both, and the test copy's bundle id. Without its checks, the Fast plan alone is:

```sh
xcodebuild test -project SpektraMac.xcodeproj -scheme SpektraMac -testPlan Fast -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES SPEKTRA_BUNDLE_ID_GROUP=.Tests
```

Product › Test in Xcode runs the Fast plan in Debug, as the scheme's Test action builds Debug, so there the engine's
tests take the six minutes. They also run on their own, without the app (`-enable-testing` keeps the `@testable import`
they rely on):

```sh
swift test -c release -Xswiftc -enable-testing --package-path Engine
```

Run on a commit that's on GitHub, with nothing uncommitted, the gate records its result there as the commit's
`gate/fast` status, which main's rules require before a pull request merges: commit, push, then run it. The Slow plan
records `gate/slow` the same way. If anything is uncommitted, or the repository changes while it runs, it says so and
records no result. Two runs at once, as agents in two worktrees make, take turns: they'd share the GPU and run two
copies of the app.

### The Slow plan at night

[`tools/night.sh`](tools/night.sh) runs the Slow plan on the latest commit of each of the maintainer's open pull
requests, one after another, so each gets its `gate/slow`: in one worktree, `.git/spektra-night`, checked out at each
commit in turn, so the builds share one DerivedData folder. It leaves out a commit that
already has one, and pull requests from anyone else, or from a fork: those would run code nobody has read, with nobody
at the Mac. Started by launchd rather than from a terminal, it doesn't start if the Mac was used in the last 10 minutes,
as launchd runs a job it missed while the Mac slept as soon as it wakes.

[`tools/night.plist`](tools/night.plist) is a LaunchAgent that starts it at 3:00 each night, in the maintainer's
session, which the UI tests need. To install it, from the main checkout:

```sh
sed "s|/path/to/SpektraMac|$PWD|g" tools/night.plist > ~/Library/LaunchAgents/nainajnahO.SpektraMac.night.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/nainajnahO.SpektraMac.night.plist
```

The Mac has to be awake, logged in and unlocked at 3:00, with Automation Mode needing no password: for instance
`sudo pmset repeat wakeorpoweron MTWRFSU 02:55:00`, and the screen not locking on wake. It writes what it does to
`.git/spektra-night.log`. `launchctl kickstart gui/$(id -u)/nainajnahO.SpektraMac.night` starts it at once, and
`launchctl bootout gui/$(id -u)/nainajnahO.SpektraMac.night` removes it.

### Test plans and tags

Each plan holds its run's settings, rather than the script: environment variables, code coverage, time limits,
repetitions, sanitizers.

- **Fast** sets `SPEKTRA_GOLDEN_REQUIRED`, with which a parity test missing its data fails instead of being skipped. It
  gathers no code coverage, which makes the engine's tests about three times as slow, and fails a test that runs longer
  than two minutes.
  It runs under Metal's API and shader validation (`MTL_DEBUG_LAYER`, `MTL_SHADER_VALIDATION`), and stops at a shader's
  first fault (`MTL_SHADER_VALIDATION_ABORT_ON_FAULT`), which fails the run.
- **Slow** gathers no code coverage either, and fails a test that runs longer than five minutes.
- **Sanitizers** runs its tests under Address and Undefined Behavior Sanitizer, which share a build, and
  **ThreadSanitizer** under Thread Sanitizer, which can't share one with Address. Neither gathers code coverage, which
  would make them about three times as slow, and each fails a test that runs longer than ten minutes. Thread
  Sanitizer runs the app's tests alone, which drive the engine as the app does: the engine's own tests take over ten
  minutes under it. To run them, `swift test --sanitize=thread` in `Engine/`.
- **Coverage** gathers the code coverage of every target, and fails a test that runs longer than ten minutes. It
  can't list the engine and the app: the engine is linked into the app and into its own tests, and once the app's
  coverage is read, the engine's is left out of the report. `tools/test.sh` builds its app without the App Sandbox:
  sandboxed, the app writes its coverage into its container, which macOS doesn't let `xcodebuild` read.

None repeats a test: the script repeats the tests a branch changes (above).

Each Swift Testing test names its kind with a tag, declared in its target's `Tags.swift`:

- `parity`: reads Spektrafilm's reference data in `golden/`, so it can't run without it; and `portReport`, which reads
  what `tools/port_report.py` hands it instead.
- `logic`: the rest of the engine's tests, and the app's: what the code works out from what it's given.
- `picture`: compares how one of the app's views looks with the picture approved for it (see [Pictures](#pictures)).

A new test takes its kind's tag. The UI tests use XCTest, which has no tags, and the Slow plan runs their whole target.

A plan picks tests by tag for each of its targets, with `selectedTags` or `skippedTags`. Without `golden/`, for
instance, you can run the Fast plan without the parity tests by giving the engine's target this, in a change you don't
commit:

```json
{
  "skippedTags" : {
    "tags" : [ "parity" ]
  },
  "target" : {
    "containerPath" : "container:Engine",
    "identifier" : "SpektraEngineTests",
    "name" : "SpektraEngineTests"
  }
}
```

With more than one tag, a test is picked only if it has them all; add `"mode" : "or"` beside `"tags"` to pick a test
with any of them.

### App tests

The app's tests run `PhotoModel` in the app with the real engine, in about 40 seconds once built: what the Log says
rendered, what's set and what Undo is called. Each test keeps its settings in its own temporary folder and leaves its
photos out of File › Open Recent, so a run leaves yours as they were. The app's window opens while they run. What they
can't see, such as what's on screen or how a drag feels, a pull request still says you tried in the app.

A test that needs the app at a step waits for that step, not for a fixed time, which a busy Mac or a sanitizer stretches
(#444). For a photo read and not yet opened, `PhotoModel.willOpenInEngine`, nil in the app, is called as the photo goes
to the engine. To fix the order of the engine's work, `PhotoModelTests` holds the engine, which does one thing at a
time, until what the test needs is in its queue.

`EvaluationTests` count what an action makes SwiftUI evaluate again: the menus, the window's body, its toolbar, the
settings panel and the photo strip, in the app's `ContentView` in a window of the test's own. Those views log each
evaluation of their body with SwiftUI's `_logChanges()` while `Evaluations.areLogged` is on, which the tests read back
from the process's log; the menus count as evaluated when a property of the model they read changes. A held slider's
step evaluates none of them (#386). Each other action is held to what it evaluated when its test was written: a
failure names each evaluation and what SwiftUI says changed it. A view of its own that the tests should count logs
the same way, with `let _ = Evaluations.areLogged ? Self._logChanges() : ()` at the top of its body. They're a suite
in `PhotoModelTests`, so that the two take turns rather than open photos side by side (#443).

### Pictures

A change can look wrong without failing a test, so the app's tests also draw each of its views, in light and in dark
mode, and compare each picture, pixel for pixel, with the one approved for it in `AppTests/Approved`
([`AppTests/PictureTests.swift`](AppTests/PictureTests.swift)): the window with no photo, with a photo, and in crop
mode; the settings panel on each tab; the strip with three photos; and the Log window. They take about 25 seconds. A
point's change of padding fails them, and so does a change to the simulation that shows in their photos, which are
generated gradients.

Each view is drawn off-screen, on its own, with its appearance set on it, so the pictures are the same whatever your
Mac's appearance or the time of day. That has its limits:

- The window is drawn as a window in the background draws: its Liquid Glass, which the window server draws, shows as
  plain shapes. Drawn as a whole window, the glass came out black, and SwiftUI's `ImageRenderer` drew the settings
  blank, as it leaves out what AppKit draws.
- The window shows the Film tab, as which tab shows is kept for a window's scene and the drawn view has none. The other
  tabs are pictured as the settings panel alone.
- The Log window is pictured with no messages, as each message has the time it was written.
- The pictures are approved as the Fast plan draws them, under Metal's validation, which draws the photo a level or
  two of 255 differently in a few dozen pixels. So the Fast plan alone runs them: the other plans skip the `picture`
  tag.
- The pictures are of the Mac they were approved on: another Mac or macOS version may draw some text or the photo a
  pixel differently, and another region writes its numbers otherwise (the approved ones have a decimal comma), as
  another accent colour draws the checkboxes and the chosen thumbnail. Then look at the differences and approve the
  new pictures.

A picture matches only if every pixel's every channel does: drawing the same commit gives the same pixels run after
run, so a tolerance would only hide changes. When one differs, the test fails naming it and how many pixels differ, and
attaches the approved picture, the new one, and their difference, what differs in red over the approved picture faded,
to the run's result bundle, which `tools/test.sh` keeps in the folder it names. Xcode shows them in the test report
(`open <that folder>/Fast.xcresult`). A view with no approved picture yet fails the same way, with its new picture.

They're a suite in `PhotoModelTests`, like `EvaluationTests`, so that they take turns with the model's tests rather
than open photos beside them (#444).

Once you've looked at them, and they look as they should, approve the new pictures and commit them with the change:

```sh
tools/approve-pictures.py <the folder tools/test.sh printed>/Fast.xcresult
```

It copies each new picture into `AppTests/Approved`, in place of the one there. The approved pictures are guarded like
the tests (see [Merging](#merging)): a pull request that changes one waits for the maintainer, who looks at the pictures
rather than the code.

### UI tests

The Slow plan runs the UI tests, in `UITests/`. They drive the app as a person does, through its accessibility tree:
whether a control is greyed out, what a menu item says, how a Reset arrow looks enabled and disabled, and Xcode's
accessibility audit (`performAccessibilityAudit()`) of the main window with each settings tab showing, with the
exposure off a mark, and of the Log window, in light and in dark mode. Any audit finding fails the test.

They also press every control. `testPressingEveryItemOfTheFirstMenus` and `testPressingEveryItemOfTheOtherMenus` walk
the menu bar, with three photos open, and `testPressingEveryButton` the main window's buttons, switches, segments,
pop-ups and disclosure triangles, with a photo open and in crop mode, and the items of a menu a button opens, such as
More's. They find the controls by walking, not from a list, so a control you add is pressed without a change to the
tests. Each press must leave the app running and answering, show no error, and change what the app shows: its windows as
accessibility sees them, how the main window looks, or the pasteboard. One that changes nothing is pressed again after
the next that changes something, as a switch's side already chosen changes nothing until the other is, and fails if it
still changes nothing. After each press the walk closes what it opened and puts the app back as it began: in crop mode
or not, the settings and the strip showing.

The tests leave alone a few of macOS's menu items, for what they'd do outside the app, such as Services and Hide Others,
and SpektraMac Help, which opens the browser; and they let a few change nothing there is to see, such as Bring All to
Front. Each is listed in the test with its reason. Each walk attaches the list of what it pressed to its result.
XCUITest can't read a menu item's shortcut, so `testMenuShortcuts` lists them: add a new shortcut there.
`testWhatTheControlsDo` checks what the walk can only see as a change: Show Original, Redo, Make Default, Restore
Factory Defaults, Rotate Left and Quit.

They take over the screen for about twenty-nine and a half minutes, eleven and a half of them pressing every control, so
run them when you can leave the Mac alone. macOS lets a test drive an app only in Automation Mode, and by default turning it on
asks for an administrator's password each time. Once, in Terminal, run this and enter your password, and after that
the tests run unattended:

```sh
automationmodetool enable-automationmode-without-authentication
```

They launch the app as it's installed for you, but with `-UITesting YES`: it starts from the film's defaults, in
settings of its own that it empties at each launch, with its windows at their default size, and leaves the photo each
test opens (as Finder's Open With does) out of File › Open Recent. So the tests don't depend on how you last left the
app, and a run leaves your settings and Open Recent as they were. The audit sets the app's appearance itself
(`-UITestAppearance light` or `dark`), so it checks both whatever your Mac's is. Each test starts with the main window
alone, not the windows the app had open, and what's kept per window, such as which settings tab shows, may change.

They also open the files a person may give the app, written by the test (#408): a photo of 16000 × 12000, one of
100 MP rendered with the lens's diffusion filter on, a 16-bit TIFF, a greyscale photo, a photo of one pixel, a JPEG cut
off halfway, a file named .jpg that isn't an image, a photo deleted while the app opens it, and a folder of 300 photos,
chosen in File › Open…. Each must open, or the app must say why it can't, without crashing or hanging, and the files
must be as they were after. To add one, add a test that writes it and calls `expectOpensOrSaysWhy`.

`tools/test.sh` fails a run in which the tests' copy of the app crashed, even where a test missed it: it looks for a
crash report of it (bundle id `nainajnahO.Tests.SpektraMac`) in `~/Library/Logs/DiagnosticReports` written since the
run began.

### What each action costs

`UITests/CostTests.swift`, in the Slow plan, measures what each action costs the app: a step and a drag of the
exposure strip, opening a photo, the next photo, a settings tab, crop mode and leaving it, and undo. Each runs five
times under XCTest's `measure(metrics:)`, for the app's CPU time, cycles and instructions (`XCTCPUMetric`), its
energy as macOS counts it per process (`proc_pid_rusage`, `ri_energy_nj`: the CPU's alone), and its GPU time as the
GPU's driver counts it per process (what Activity Monitor's GPU column shows). Xcode holds each to its baseline, in
`SpektraMac.xcodeproj/xcshareddata/xcbaselines`, for the maintainer's MacBook Pro (M1 Pro): an average over the
baseline by more than its limit fails the test, and so do five iterations spread more than theirs. On another Mac
there's no baseline, and the tests only report.

| Metric | Most over the baseline | Most spread |
|---|---|---|
| Instructions | 10 % | 20 % |
| Cycles | 15 % | 20 % |
| CPU time | 30 % | 20 % |
| Energy | 25 % | 25 % |
| GPU time | 30 % | 35 % |

Instructions and cycles vary least, 1 to 2 % between runs, and instructions catch the most: a second preview render at
each step of a slider added 17 % to the step's instructions, 19 % to its energy, 26 % to its GPU time and 10 % to its
CPU time. CPU time and energy depend on the clock speed macOS runs the app at, which depends on what the Mac did just
before: right after the Fast plan, the same work took up to 20 % more CPU time, and 10 to 20 % less energy, than on
the Mac rested, with the same instructions and cycles. A drag of the strip renders a preview each time the last one is
done while the pointer moves, so how many depends on timing: its instructions are held to 20 % over their baseline, as
they read up to 11 % over it in five runs. An action whose GPU time is under 10 ms renders nothing, and has no GPU
baseline.

Left alone for 10 seconds with a photo open, the app is held to budgets instead, on any Mac: 0.1 s of CPU, 100 mJ,
10 ms of GPU, and 17 wakeups of its threads, which a timer firing each second goes over even when it does nothing.

After a change that makes an action cost more on purpose, record new baselines and commit them with it: let the Mac
idle for 10 minutes, run `tools/test.sh --slow`, then `tools/record-baselines.py` with the `Slow.log` in the Logs
folder it printed. It records the baselines of each test in the log and keeps the other tests', so to record one
test's, give it that test's lines: `grep testCostOfUndo Slow.log > Undo.log`. Xcode's Set Baseline records a run of
the scheme's Debug build, unoptimized, not the Release build the gate runs. On your own Mac, record your own the same
way to compare, and don't commit them. The baselines and the idle budgets are guarded like tolerances (Merging).

### How long each action takes

`UITests/TimingTests.swift`, in the Slow plan, times the app's actions: launching it, opening a 24 MP photo to its
final render, a step of the exposure strip to its preview, the next of eight 24 MP photos, and saving a 24 MP photo.
The app marks each with an `OSSignposter` interval (`PhotoModel`'s `signposter`), which Instruments shows under Points
of Interest: Open, from a photo being read to its final render on screen; Preview, from a change to the controls to
its preview; Save, from the Save panel's Save to the file written. Each test measures its action five times under
`measure(metrics:)`, against baselines kept and recorded with the cost tests' (What each action costs):

- the interval, from inside the app (`XCTOSSignpostMetric`), or launching to the first frame
  (`XCTApplicationLaunchMetric`);
- the action as the test sees it (`XCTClockMetric`), from its click or key until the window's subtitle has said what
  the canvas shows for half a second;
- the app's memory (`XCTMemoryMetric`), at its peak and after the action.

| Metric | Most over the baseline | Most spread |
|---|---|---|
| Launching | 10 % | 10 % |
| Open | 35 % | 40 % |
| Preview | 40 % | 30 % |
| Save | 20 % | 25 % |
| Clock time | 15 % | 15 % |
| Memory, at its peak and after | 10 % | 10 % |

The intervals vary most: in four runs, a step's preview by up to 25 % between runs and 18 % between iterations, and
opening a photo by 22 % and 35 %. The preview is the one a small slowdown shows in: about 30 ms, it failed with a
20 ms wait planted in it. The clock time carries XCUITest's own clicks and waits, and catches a change of a few tenths
of a second. Saving's clock time has no baseline, as it's mostly the Save panel closing, which XCUITest took 2 to 8 s
over. Neither has how much more memory the app holds after an action than before it, which is next to nothing after a
step and what the memory after the action says.

Launched by the UI tests, the app's Open and Save panels start in its temporary folder, not Pictures › SpektraMac, and
the save test saves in its own folder, which it removes after.

`tools/benchmark.sh` (Changing the simulation) stays for the engine. It times what these tests don't, run by hand in a
few minutes: renders at the README's sizes, and saves of 50 and 100 MP photos, with and without a diffusion filter,
with each save's peak memory in a process of its own.

### Animations without a hitch

The UI tests' Animations section, in the Slow plan, measures the app's late frames over its animations with
`XCTHitchMetric`, five times each, against baselines kept and recorded with the cost tests' (What each action costs):

- the strip gliding to the photo clicked once the pointer leaves it, a thumbnail further along each time, which must end
  with that photo in the middle;
- the thumbnails growing under the pointer and shrinking as it leaves, which must end as they were;
- a settings group closing and opening, its Options opening and closing, and the Development row's times showing and
  hiding;
- in crop mode, Crop growing to say Done as the photo turns, the Drag picker going to Move Photo and back, and the
  canvas going to the frame an edge was let go of.

Xcode holds the frames' time late, at most twice its baseline; their number and their time per second say the same in
other units. Not none: each of XCUITest's clicks and moves of the pointer makes a hitch or two of its own, 33–42 ms over
three with nothing animating, and hitches come in whole frames, so the spread isn't held either. In six runs, the
strip's glide averaged 22 to 35 ms; a 50 ms wait planted on the main thread during it took it to 80 ms, and failed. Crop
mode is late by about a second over its four steps (#430), which its baseline holds where it is. When a test fails,
record what it does in Instruments' Animation Hitches template to see which frames were late and why.

The strip's glide as a photo opens, by View › Next Photo, has no test: #390's freeze in it would fail one.

### Runtime checks

The tests check what the engine computes, not how it reaches memory: a read past the end of a value, a data race
between threads or a shader reading outside a buffer can work on one Mac and fail on another. The gate runs them
under Xcode's runtime checks, and any report fails it:

- **Metal's API and shader validation**, in the Fast plan, on every pull request. A misuse of Metal's API stops the
  test process, as does a shader's read or write outside its buffer or texture. Under validation, Core Image prints
  `Error creating PSO for the uber shader: ci_ubershader_r4` about 140 times: that's Core Image's own shader, not the
  engine's, and expected; it doesn't stop the run.
- **Address, Undefined Behavior and Thread Sanitizer**, in the Sanitizers and ThreadSanitizer plans, with the Slow. A sanitizer's report stops
  the test process. Undefined Behavior Sanitizer checks C code, of which the app and the engine have none, so it adds
  next to nothing; it shares Address Sanitizer's build, so it costs nothing either.

### Code coverage

The Coverage plan measures how much of the engine's code and the app's the tests run, and
`tools/test.sh --slow` fails when either is under its floor, set in the script: a percent under what each had
when the floor was set, rounded down, so new code comes with tests, and a line a run reaches or not by timing
doesn't fail it. Raise a floor as coverage grows. Lowering one is the maintainer's
call, as loosening a tolerance is. The engine's is read from the files in `Engine/Sources`: one build lists them
under a `SpektraEngine` target, another under `SpektraEngineTests`, as Xcode links the engine as a framework or
into each binary. To see each file's coverage, from the result bundle the script names:

```sh
xcrun xccov view --report --files-for-target SpektraMac.app <logs>/Coverage.xcresult
```

### Reference data

The parity tests compare every stage against dumps from the original Python Spektrafilm, at commit `3bb2c2d`, in
`golden/<case>/`: one float32 `.npy` per pipeline tap, the film's spectral lookup table and the parameters used.
The dumps (about 580 MB) aren't in the repository; make them with that Spektrafilm, installed as the README's
[Faithful to Spektrafilm](README.md#faithful-to-spektrafilm) says:

```sh
~/.local/share/uv/tools/spektrafilm/bin/python tools/golden.py
```

Without `golden/`, `swift test` skips those tests and the Fast plan fails them (see [Test plans and
tags](#test-plans-and-tags) to leave them out). `golden/manifest.json` (committed) names the commit and holds a checksum of
every file, so `git diff` shows whether a regeneration changed anything. `tools/export_tables.py` exported the engine's
bundled data in `Engine/Sources/SpektraEngine/Resources/` the same way. The top of each script says what it writes.

The black-and-white stocks aren't in that commit. Their bundled data and their reference cases are from Spektrafilm's
`dev` branch at `6cd00c8` ([docs/porting.md](docs/porting.md#black-and-white-film)), which
[uv](https://docs.astral.sh/uv/) installs for this one script, leaving the other install alone:

```sh
uv run tools/black_and_white.py
```

Run it after the other two: `export_tables.py` writes the neutral print filters without the black-and-white stocks'
entries, and the script reads `golden.py`'s Portra 400 cases. Its manifest is `golden/manifest-bw.json`.

So unless you've made `golden/`, the parity tests won't run for you. Say so in the pull request, and the maintainer
runs them.

Each parity check prints one line, `parity | test | case | check | measured | tolerance | headroom`, the headroom being
how many times worse the measurement can get before the test fails (`expectParity` in `Compare.swift`; the QA
oracle adds its p99 and mean). To see how close each is to failing, tightest first:

```sh
swift test -c release -Xswiftc -enable-testing --package-path Engine 2>&1 | grep '^parity' | sort -t'|' -k7,7g
```

To see how far SpektraMac is from another Spektrafilm commit, a branch such as `dev` or a newer `main`, run
`tools/check-upstream.sh <ref>`. It needs [uv](https://docs.astral.sh/uv/) and leaves your own install alone: it makes
the bundled data and the reference data from that commit in a temporary folder, diffs the data against
`Resources/` (`parameters.json` lists every parameter and its default), runs the tests against that reference data
and prints each parity check's worst case against its tolerance. The black-and-white stocks stay as bundled, and
their parity tests are skipped.

Every Monday, a workflow ([`upstream.yml`](.github/workflows/upstream.yml), `tools/upstream-moved.sh`) checks whether
Spektrafilm's `main` has moved past that commit, and if it has, opens or updates one issue, "Upstream Spektrafilm has
moved", listing the new commits and flagging those that touch the profiles, the parameter schema or the model.

## Changing the simulation

The engine ports Spektrafilm at commit `3bb2c2d` stage by stage, with the black-and-white stocks of `6cd00c8`, and
the parity tests hold it to both. A change to a
ported stage should still match, or differ only by what the tests measure and allow (see [Native first](#native-first)):
say by how much in the pull request. If it changes a step's speed or result, regenerate
[docs/porting.md](docs/porting.md)'s table and images with `tools/port_report.py`, and say why in its text if the step
now works differently. Anything meant to render differently from Spektrafilm starts with an issue.

When a change shows in renders, run `tools/looks.sh` (under a minute; it needs `cwebp`: `brew install webp`). It
makes the film looks the README and the user guide show from NASA's Artemis II photo, saved as the app saves them with
each film's defaults. Commit the images it changes, and the pull request shows old and new side by side.

Before a pull request that touches the engine's speed or memory, run `tools/benchmark.sh` on an idle Mac (about five
minutes). It times the README's renders and the saves of a 50 and a 100 MP photo, with and without a diffusion filter,
and fails, naming the row, when a time is more than 15 % slower or a peak more than 10 % higher than
`tools/benchmark-baseline.tsv`. Put its table in the pull request. The committed baseline is the maintainer's MacBook
Pro (M1 Pro, 16 GB): on another Mac, record your own on `main` first with `tools/benchmark.sh --update`, and don't
commit it. A change that makes renders faster or leaner on purpose records the new baseline in the same pull request.

## Code

- Keep a change to what its issue asks: no abstractions, files or options for later.
- No dead code: no commented-out code, unused imports or unreachable branches.
- The app and the engine build in Swift 6 language mode. Keep them free of warnings.
- Comments say why, and match the code around them.

## Pull requests

- One issue per branch, cut from the latest `main`.
- Fill in the description's template: the issue it closes, what changed and why, the tests you ran, and what's not
  yet tried on the Mac.
- Pull requests are squash-merged, so the title becomes the commit on `main`.

### Merging

Only the maintainer merges, and only the maintainer's own agents, working from the maintainer's account, can be let
merge without the maintainer reading the code. Pull requests from anyone else are read and merged by the maintainer,
whatever their tests say.

An agent's pull request can merge on its tests, without its code being read, as long as it doesn't change them. The
files that decide whether the tests pass, the tests themselves, their baselines, the reference data's manifests,
`tools/` and the project's shared settings, are listed in [`tools/guarded-paths`](tools/guarded-paths). A pull request
that changes one of them is the maintainer's to merge.

For agents, `tools/merge-guard.py` refuses such a merge. It runs as a Claude Code hook in the maintainer's own
settings, outside the repository, so a pull request can't change it, and Claude can't turn it off. Before each Bash
command, it reads the command, and if that command merges one of SpektraMac's pull requests that changes a guarded file,
it refuses, naming the files, and the agent tells the maintainer, who merges it on GitHub or in their own terminal,
where the hook doesn't run. It refuses rather than asking in a permission prompt, which is easily clicked through
without reading. It reads the list, and runs itself, from `origin/main`, so a pull request's change to either doesn't
apply to that pull request. It also refuses auto-merge, which stays armed after later pushes, `--admin`, merging through
`gh api`, and changes to the repository's settings or rules on GitHub. Merge with a plain `gh pr merge <number>`: the
hook reads only the command, not a script it runs.

To set it up, add this to `~/.claude/settings.json`, with your checkout's path in place of `/path/to/SpektraMac`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash|mcp__ccd_pr__set_auto_merge",
        "hooks": [
          {
            "type": "command",
            "command": "/usr/bin/python3 -I -c \"$(git -C /path/to/SpektraMac show origin/main:tools/merge-guard.py 2> /dev/null)\" /path/to/SpektraMac",
            "timeout": 60
          }
        ]
      }
    ]
  }
}
```

If `origin/main` has no `tools/merge-guard.py`, the hook does nothing, so check that it's live. In the checkout,
this should print a refusal of #387, which changed `AppTests/`:

```sh
echo '{"tool_name": "Bash", "tool_input": {"command": "gh pr merge 387"}}' | /usr/bin/python3 -I -c "$(git show origin/main:tools/merge-guard.py)" .
```

After changing the guard or the list, `tools/merge-guard-cases.py` checks the guard's answer to each kind of command
against past pull requests.

## Licence

SpektraMac is a derivative of Spektrafilm and is licensed under the GNU GPL v3 (see [LICENSE](LICENSE)). Under
GitHub's [terms of service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#6-contributions-under-repository-license),
what you contribute is licensed the same way. The film and paper profile data come from Spektrafilm under CC BY-SA
4.0. Credit anything you bring in from elsewhere.
