#!/usr/bin/env python3
"""Records the baselines of the UI tests that measure, the cost tests (UITests/CostTests.swift), the timing tests
(UITests/TimingTests.swift) and the hitch tests (UITests/SpektraMacUITests.swift, Animations), for this Mac, from a
run of the Slow plan: those of each test in the log, in place of its own, keeping the other tests'.
tools/record-baselines.py <the Logs folder tools/test.sh --slow printed>/Slow.log

Xcode keeps a performance test's baselines per Mac, in SpektraMac.xcodeproj/xcshareddata/xcbaselines, and sets
them from a run in its editor. That run is the scheme's Debug build, unoptimized, not the Release build the gate
runs, so this writes them from the gate's own log instead: each measurement's average, with the limits below.
"""
import plistlib
import re
import subprocess
import sys
import uuid
from pathlib import Path

# Each metric's most regression over its baseline, and most relative standard deviation over a test's five
# iterations, in percent: Xcode fails the test past either. Above what each varied by between runs and between
# iterations, and under what a second preview render at each step of a slider added (CONTRIBUTING.md, What each
# action costs). Xcode names the CPU and memory metrics for the app's bundle id, which is the gate's copy's,
# nainajnahO.Tests.SpektraMac: run from Xcode, the tests' app has none of these baselines (#432).
LIMITS = {
    "com.apple.dt.XCTMetric_CPU-nainajnahO.Tests.SpektraMac.instructions_retired": (10, 20),
    "com.apple.dt.XCTMetric_CPU-nainajnahO.Tests.SpektraMac.cycles": (15, 20),
    "com.apple.dt.XCTMetric_CPU-nainajnahO.Tests.SpektraMac.time": (30, 20),
    "nainajnahO.SpektraMac.energy": (25, 25),
    "nainajnahO.SpektraMac.gpuTime": (30, 35),
}
# A drag renders a preview each time the last one is done while the pointer moves, so how many depends on timing:
# its instructions read up to 11 % over its baseline in five runs, where the step's held within 1 %.
LIMITS_OF_A_DRAG = {"com.apple.dt.XCTMetric_CPU-nainajnahO.Tests.SpektraMac.instructions_retired": (20, 20)}
# The timing tests' metrics, above what each varied by in four runs, between runs and between a test's iterations
# (CONTRIBUTING.md, How long each action takes). The app's intervals vary most: a step's preview by up to 25 %
# between runs and 18 % within one, and opening a photo by 22 % and 35 %, with one slow iteration.
LIMITS.update({
    "com.apple.dt.XCTMetric_ApplicationLaunch-ApplicationLaunch.duration": (10, 10),
    "com.apple.dt.XCTMetric_OSSignpost-Open.duration": (35, 40),
    "com.apple.dt.XCTMetric_OSSignpost-Preview.duration": (40, 30),
    "com.apple.dt.XCTMetric_OSSignpost-Save.duration": (20, 25),
    "com.apple.dt.XCTMetric_Clock.time.monotonic": (15, 15),
    "com.apple.dt.XCTMetric_Memory-nainajnahO.Tests.SpektraMac.physical_peak": (10, 10),
    "com.apple.dt.XCTMetric_Memory-nainajnahO.Tests.SpektraMac.physical_absolute": (10, 10),
})
# The hitch tests' time the app's frames were late by, over an animation and the test's clicks around it. Each of
# XCUITest's clicks and moves of the pointer makes a hitch or two of its own, and they come in whole frames of 8 ms:
# in six runs, the strip's glide averaged 22 to 35 ms, and its iterations spread by up to 59 %. Held at twice its
# baseline: a 50 ms wait on the main thread during the glide took it to 80 ms. The spread isn't held.
LIMITS["com.apple.dt.XCTMetric_Hitch-SpektraMac.total.duration"] = (100, 100)
# How much more memory the app holds after an action than before it: next to nothing after a step of a slider,
# where a percentage of it is noise, and what the memory after the action, held above, says too.
UNHELD = {"com.apple.dt.XCTMetric_Memory-nainajnahO.Tests.SpektraMac.physical"}
# The hitches' number and their time per second of the test: their time, held above, in other units.
UNHELD |= {"com.apple.dt.XCTMetric_Hitch-SpektraMac.number", "com.apple.dt.XCTMetric_Hitch-SpektraMac.time.ratio"}
# Saving's clock time is mostly the Save panel closing, which XCUITest took from 2 to 8 s over: not the app's.
UNHELD_IN = {"testTimeOfSaving": {"com.apple.dt.XCTMetric_Clock.time.monotonic"}}
# Under 10 ms, an action's GPU time isn't a render: there's nothing to hold, and its spread is most of it.
LEAST_GPU_TIME = 0.01
TARGET = "5E0000000000000000000065"  # SpektraMacUITests

MEASURED = re.compile(r"-\[SpektraMacUITests\.(\w+) (\w+)\]' measured \[[^]]+\] average: (-?[0-9.]+),"
                      r".*performanceMetricID:([^,]+),")


def sysctl(name):
    return subprocess.run(["sysctl", "-n", name], capture_output=True, text=True, check=True).stdout.strip()


if len(sys.argv) != 2:
    sys.exit("usage: tools/record-baselines.py <the Logs folder tools/test.sh --slow printed>/Slow.log")
classes = {}
with open(sys.argv[1], encoding="utf-8", errors="replace") as log:
    for line in log:
        if not (match := MEASURED.search(line)):
            continue
        name, test, average, metric = match.groups()
        if metric in UNHELD | UNHELD_IN.get(test, set()):
            continue
        if metric.endswith(".gpuTime") and float(average) < LEAST_GPU_TIME:
            continue
        regression, deviation = (LIMITS_OF_A_DRAG if test == "testCostOfASliderDrag" else {}).get(metric, LIMITS[metric])
        classes.setdefault(name, {}).setdefault(f"{test}()", {})[metric] = {
            "baselineAverage": float(average),
            "baselineIntegrationDisplayName": "Local Baseline",
            "maxPercentRegression": float(regression),
            "maxPercentRelativeStandardDeviation": float(deviation),
        }
if not classes:
    sys.exit(f"No measurements in {sys.argv[1]}")

# The Mac as Xcode describes it: a baseline applies on a Mac described the same. Apple silicon has no clock
# speeds to give.
model, cpu = sysctl("hw.model"), sysctl("machdep.cpu.brand_string")
packages = int(sysctl("hw.packages"))
destination = str(uuid.uuid5(uuid.NAMESPACE_URL, f"{model} {cpu}")).upper()
info = {"runDestinationsByUUID": {destination: {
    "localComputer": {
        "busSpeedInMHz": 0,
        "cpuCount": packages,
        "cpuKind": cpu,
        "cpuSpeedInMHz": 0,
        "logicalCPUCoresPerPackage": int(sysctl("hw.logicalcpu")) // packages,
        "modelCode": model,
        "physicalCPUCoresPerPackage": int(sysctl("hw.physicalcpu")) // packages,
        "platformIdentifier": "com.apple.platform.macosx",
    },
    "targetArchitecture": "arm64",
}}}
folder = Path(__file__).resolve().parent.parent / "SpektraMac.xcodeproj/xcshareddata/xcbaselines" / f"{TARGET}.xcbaseline"
folder.mkdir(parents=True, exist_ok=True)
baselines = folder / f"{destination}.plist"
kept = plistlib.loads(baselines.read_bytes())["classNames"] if baselines.exists() else {}
for name, tests in classes.items():
    kept.setdefault(name, {}).update(tests)
# This Mac's alone, as before: the repository keeps one Mac's baselines.
for old in folder.glob("*.plist"):
    old.unlink()
with open(folder / "Info.plist", "wb") as file:
    plistlib.dump(info, file)
with open(baselines, "wb") as file:
    plistlib.dump({"classNames": kept}, file)
tests = sum(len(tests) for tests in classes.values())
measurements = sum(len(metrics) for tests in classes.values() for metrics in tests.values())
print(f"{measurements} baselines of {tests} tests for {model} ({cpu}), in {folder}")
