#!/usr/bin/env bash
# Runs SpektraMac's tests and fails unless every one of them ran and passed: tools/test.sh [--slow].
#
# Runs the SpektraMac scheme's test plans, which hold each run's settings (CONTRIBUTING.md, Test plans):
# Fast, the engine's tests and the app's logic tests under Metal's validation, or with --slow, Slow, the UI
# tests, which take over the screen for about twenty-nine and a half minutes, then Sanitizers, the engine's
# and the app's tests under Address and Undefined Behavior Sanitizer, ThreadSanitizer, the app's under
# Thread Sanitizer, and Coverage, the engine's and the app's tests with code coverage, which has to stay
# over its floor. Fails when a test fails, when a test or one of its arguments was cancelled or skipped, or
# when a target of a plan ran no test: Xcode calls a run passed with tests skipped, as the parity tests are
# without their reference data, and says TEST SUCCEEDED when a filter matches nothing. Fails too when the
# app crashed during the run. Prints what failed and what didn't run; the full log and the result bundles
# stay in the folder it names.
#
# Then it runs the plan's tests that the branch adds or changes again, each in a run of its own, until one
# fails, so that a test that fails one run in five doesn't merge on a lucky run (#401). A test plan repeats
# every test or none, so the script picks them: a test is changed when a line the branch changes since it left
# origin/main is in its function, or the nearest function above the line is the test.
#
# The plans run in Release, as the engine's parity tests take about six times as long unoptimized. A plan
# can't choose a build configuration, and Release isn't built for the tests' @testable imports, so both are
# set here. The scheme's Test action stays on Debug, so that Product › Test builds in Xcode.
#
# The app it builds has a bundle id of its own, nainajnahO.Tests.SpektraMac, so that quitting the installed
# app, by hand or to install a new build, doesn't quit the copy the tests run (#401), and the copy's
# settings and kept edits stay in a container of their own. It ends in SpektraMac, as XCTHitchMetric
# names itself for the id's last part and measures only a process of that name: as nainajnahO.SpektraMac.Tests,
# the hitch tests read no late frame at all, and passed whatever the app did (#409).
#
# golden/ isn't in the repository, so a worktree has none: unless SPEKTRA_GOLDEN is set, the parity
# tests read the main checkout's.
#
# xcodebuild test registers the SpektraMac.app it builds, and the UI tests' runner, with Launch
# Services, and Spotlight finds them, so they show beside the installed app. The script unregisters
# and deletes them; the next run makes them again from what's built.
#
# The result goes to GitHub as the gate/fast or gate/slow status of the commit it tested, which main's
# rules require before a merge (#401): only when nothing is uncommitted, before the run and after it, and
# the commit is on GitHub. Two runs at once, as agents in two worktrees make, would share the GPU and
# run two copies of the app, so one waits for the other.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
logs=$(mktemp -d)
# When the run began: the crash reports written since are of its tests (below).
touch "$logs/began"
status=0

# The plans a run runs; how often a changed test runs; and how long each xcodebuild may take, build
# included, before it's stopped: a run can hang before its first test, where a plan's time limits don't
# reach, as every run did while Automation Mode asked for a password, and would hold the lock and leave the
# status pending. A UI test takes up to a minute, so the Slow plan's changed tests run 5 times rather than
# 20. The Sanitizers, ThreadSanitizer and Coverage plans run the logic tests again, and with the Slow plan,
# as they take several minutes more (#402). They're plans of their own, as a sanitizer build that also
# counts coverage runs the tests about three times as slowly, and the engine's tests under Thread Sanitizer
# take over ten minutes.
case "${1:-}" in
    --slow) plans="Slow Sanitizers ThreadSanitizer Coverage" context=gate/slow repetitions=5 limit=2400 ;;
    "") plans=Fast context=gate/fast repetitions=20 limit=1200 ;;
    *) echo "usage: tools/test.sh [--slow]"; exit 2 ;;
esac

git_directory=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)
# In the repository's .git, which every worktree shares.
exec 9> "$git_directory/spektra-test.lock"
if ! lockf -s -t 0 9; then
    echo "Waiting for another tools/test.sh run to finish"
    lockf 9
fi
# What the tests run is given 9>&- below, so nothing they leave running, such as Xcode's build
# service, keeps the lock after the script ends.

# Whether the repository is as it was when the run began: nothing uncommitted, and the same commit.
unchanged() {
    [[ -z $(git -C "$repo" status --porcelain) && $(git -C "$repo" rev-parse HEAD) == "$commit" ]]
}
post_status() {
    (cd "$repo" && gh api "repos/{owner}/{repo}/statuses/$commit" -f context="$context" \
        -f state="$1" -f description="${2:0:140}" --silent)
}
commit=$(git -C "$repo" rev-parse HEAD)
if [[ -n $(git -C "$repo" status --porcelain) ]]; then
    no_status="there are uncommitted changes"
elif ! (cd "$repo" && gh api "repos/{owner}/{repo}/commits/$commit" --silent 2> /dev/null); then
    no_status="${commit:0:7} isn't on GitHub: push it, then run this again"
else
    no_status=""
    post_status pending "Running tools/test.sh" || no_status="posting to GitHub failed"
fi

# xcodebuild hands the tests each TEST_RUNNER_ variable without its prefix.
export TEST_RUNNER_SPEKTRA_GOLDEN=${SPEKTRA_GOLDEN:-$(dirname "$git_directory")/golden}

# Runs xcodebuild's `action` on the plan, into the result bundle `name`, stopping it after the time limit.
# Sets `xcodebuild_passed` for that run alone: once set for a failed run, it said each plan after it failed.
run() {
    local action=$1 name=$2 code=0
    shift 2
    xcodebuild_passed=true
    timeout -s INT -k 60 "$limit" xcodebuild "$action" -project "$repo/SpektraMac.xcodeproj" -scheme SpektraMac -testPlan "$plan" \
        -destination 'platform=macOS' -configuration Release ENABLE_TESTABILITY=YES SPEKTRA_BUNDLE_ID_GROUP=.Tests \
        -resultBundlePath "$logs/$name.xcresult" "$@" > "$logs/$name.log" 2>&1 9>&- || code=$?
    if (( code == 124 )); then
        echo "xcodebuild didn't finish within $((limit / 60)) minutes: stopped it"
        status=1
    fi
    (( code == 0 )) || xcodebuild_passed=false
}

# Reads the result bundle `name`: prints what failed and what didn't run, and fails the run on either.
# Sets `tests` to the bundle's tests.
check() {
    local name=$1 summary failures not_run
    # The result bundle, not the text log, which can cut a Swift Testing line short at the end of a run.
    summary=$(xcrun xcresulttool get test-results summary --path "$logs/$name.xcresult" 2> /dev/null || echo '{}')
    tests=$(xcrun xcresulttool get test-results tests --path "$logs/$name.xcresult" 2> /dev/null || echo '{}')
    failures=$(jq -r '.testFailures[]? | "✘ \(.testIdentifierString): \(.failureText)"' <<< "$summary")
    # A test whose arguments were cancelled only in part shows as passed: its arguments say which didn't run.
    not_run=$(jq -r '.. | objects | select(.nodeType? == "Test Case") | . as $test
        | if .result == "Passed" then
            .children[]? | select(.nodeType == "Arguments" and .result != "Passed") | "➜ \($test.nodeIdentifier) \(.name): \(.result)"
        elif .result != "Failed" then "➜ \(.nodeIdentifier): \(.result)"
        else empty end' <<< "$tests")
    if [[ -n $failures ]]; then
        echo "Tests failed:"
        echo "$failures"
        status=1
    elif ! $xcodebuild_passed; then
        echo "xcodebuild failed:"
        grep ': error: ' "$logs/$name.log" | sort -u || tail -20 "$logs/$name.log"
        status=1
    fi
    if [[ -n $not_run ]]; then
        echo "Tests that didn't run:"
        echo "$not_run"
        status=1
    fi
}

# Runs the plan's tests that the branch adds or changes again, until one fails.
run_changed_again() {
    local base functions changed_tests test number repeated
    # The functions the branch's changed lines are in, in the test folders: the nearest `func` above each
    # line, or above where lines were removed.
    if base=$(git -C "$repo" merge-base origin/main HEAD 2> /dev/null); then
        functions=$(git -C "$repo" diff -U0 "$base" -- Engine/Tests AppTests UITests | awk -v root="$repo" '
            /^\+\+\+ / { file = substr($0, 7); next }
            /^@@ / {
                split(substr($3, 2), range, ",")
                last = range[1] + (range[2] == "" ? 1 : range[2]) - 1
                for (line = range[1]; line <= last || line == range[1]; line++) changed[file, line] = 1
                files[file] = 1
            }
            END {
                for (file in files) {
                    number = 0
                    name = ""
                    while ((getline text < (root "/" file)) > 0) {
                        number++
                        if (match(text, /(^|[ \t])func [A-Za-z_][A-Za-z0-9_]*/)) {
                            name = substr(text, RSTART, RLENGTH)
                            sub(/.*func /, "", name)
                        }
                        if ((file, number) in changed && name != "") print name
                    }
                    close(root "/" file)
                }
            }' | sort -u)
        # Those that are tests of the plan, as xcodebuild names them: target/suite/test().
        changed_tests=$(jq -r --arg functions "$functions" '($functions | split("\n")) as $functions
            | .testNodes[]?.children[]? | .name as $target | .. | objects | select(.nodeType? == "Test Case")
            | select((.name | sub("\\(.*"; "")) as $name | any($functions[]; . == $name)) | "\($target)/\(.nodeIdentifier)"' <<< "$tests" | sort -u)
        if [[ -n $changed_tests ]]; then
            echo "The tests the branch adds or changes, up to $repetitions times each until one fails:"
            echo "$changed_tests"
            # Each in a run of its own, under the time limit: in one run, the 5 repetitions of #406's tests, about
            # 11½ minutes a pass, would be stopped at 40 minutes, where each passes in under 15.
            repeated=0 number=0
            # From descriptor 3, as xcodebuild may read the loop's standard input.
            while read -r test <&3 && (( status == 0 )); do
                number=$((number + 1))
                run test-without-building "Repeated-$number" "-only-testing:$test" -run-tests-until-failure \
                    -test-iterations "$repetitions"
                check "Repeated-$number"
                # A filter that matches nothing runs nothing, and xcodebuild calls that a success.
                if (( $(jq '[.. | objects | select(.nodeType? == "Test Case")] | length' <<< "$tests") == 0 )); then
                    echo "$test didn't run again"
                    status=1
                fi
                repeated=$((repeated + 1))
            done 3<<< "$changed_tests"
            ran+=", $repeated changed up to ${repetitions}×"
        fi
    fi
}

# The least line coverage, in percent, of the engine's and the app's code, as the Coverage plan measures it:
# a percent under what each had when the floor was set, rounded down, so that new code comes with tests
# (#402). The percent leaves room for the lines a run reaches or not by timing, as a render cancelled or not
# (the app's coverage moved 0.03 % between two runs). Raise a floor as coverage grows; lowering one is the
# maintainer's call, as for a tolerance (#399).
#
# The engine's is read from its own files, wherever the report lists them: Xcode builds it as a framework
# of its own in one build, listed as SpektraEngine, and links it into its tests and the app in another, with
# its files under SpektraEngineTests. Its lines read the same either way.
coverage_floors="SpektraEngine:95 SpektraMac.app:43"
check_coverage() {
    local report floor target least percent coverage=""
    report=$(xcrun xccov view --report --json "$logs/Coverage.xcresult" 2> /dev/null || echo '{}')
    for floor in $coverage_floors; do
        target=${floor%:*} least=${floor#*:}
        if [[ $target == SpektraEngine ]]; then
            # Each file once, as the target that ran most of it read it.
            percent=$(jq -r '[.targets[]?.files[] | select(.path | contains("/Engine/Sources/"))]
                | group_by(.path) | map(max_by(.coveredLines)) | select(length > 0)
                | (map(.coveredLines) | add) * 1000 / (map(.executableLines) | add) | floor / 10' <<< "$report")
        else
            percent=$(jq -r --arg target "$target" '.targets[]? | select(.name == $target) | .lineCoverage * 1000 | floor / 10' <<< "$report")
        fi
        if [[ -z $percent ]]; then
            echo "No coverage of $target"
            status=1
            continue
        fi
        if jq -en --argjson percent "$percent" --argjson least "$least" '$percent < $least' > /dev/null; then
            echo "$target's coverage is $percent %, under its floor of $least %"
            status=1
        fi
        coverage+="${coverage:+, }$target $percent %"
    done
    echo "Coverage: $coverage"
    ran+=", coverage: $coverage"
}

ran=""
for plan in $plans; do
    echo "The $plan plan's tests"
    # The Coverage plan's app is built without the sandbox: sandboxed, it writes its coverage into its
    # container, which macOS doesn't let xcodebuild read. The other plans test it sandboxed.
    if [[ $plan == Coverage ]]; then
        run test "$plan" ENABLE_APP_SANDBOX=NO
    else
        run test "$plan"
    fi
    check "$plan"
    targets=$(jq -r '.testTargets[] | select(.enabled != false) | .target.name' "$repo/$plan.xctestplan")
    for target in $targets; do
        count=$(jq --arg target "$target" \
            '[.. | objects | select((.nodeType? // "" | endswith("test bundle")) and .name == $target)
            | .. | objects | select(.nodeType? == "Test Case")] | length' <<< "$tests")
        if (( count == 0 )); then
            echo "No test in $target ran"
            status=1
        fi
        ran+="${ran:+, }$count in $target"
    done
    if [[ $plan == Coverage ]]; then
        check_coverage
    elif [[ $plan == Fast || $plan == Slow ]] && (( status == 0 )); then
        run_changed_again
    fi
done

# A crash of the app the tests ran fails the run, even one its test missed, as when it crashed after its test
# ended (#408). macOS writes a report of it in ~/Library/Logs/DiagnosticReports, which this only reads. The tests'
# copy has a bundle id of its own, so a crash of the installed app meanwhile doesn't count.
crashes=$(find ~/Library/Logs/DiagnosticReports -maxdepth 1 -name 'SpektraMac*.ips' -newer "$logs/began" 2> /dev/null \
    | while read -r report; do
        if head -1 "$report" | jq -e '.bundleID == "nainajnahO.Tests.SpektraMac"' > /dev/null 2>&1; then
            echo "$report"
        fi
    done)
if [[ -n $crashes ]]; then
    echo "The app crashed during the run, as these reports say:"
    echo "$crashes"
    status=1
fi

products=$(xcodebuild -project "$repo/SpektraMac.xcodeproj" -scheme SpektraMac -configuration Release -showBuildSettings 2> /dev/null 9>&- \
    | awk -F ' = ' '$1 ~ /^ *BUILT_PRODUCTS_DIR$/ && !found { print $2; found = 1 }' || true)
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for app in "$products/SpektraMac.app" "$products/SpektraMacUITests-Runner.app"; do
    if [[ -d $app ]]; then
        # Fails, with -10814, for a copy that isn't registered: nothing to undo then.
        "$lsregister" -u "$app" 2> /dev/null || true
        rm -rf "$app"
    fi
done

echo "Logs: $logs"
if (( status == 0 )); then
    echo "Every test ran and passed: $ran"
fi
# Posting leaves the run's result as it is, even when it fails.
if [[ -n $no_status ]]; then
    echo "No $context status on GitHub: $no_status"
elif ! unchanged; then
    post_status error "The repository changed during the run: run tools/test.sh again" || true
    echo "No $context status on GitHub: the repository changed during the run"
elif (( status == 0 )); then
    if post_status success "Every test ran and passed: $ran"; then
        echo "$context: success on ${commit:0:7}"
    else
        echo "Posting $context to GitHub failed"
    fi
else
    if post_status failure "Tests failed or didn't run: see tools/test.sh's output"; then
        echo "$context: failure on ${commit:0:7}"
    else
        echo "Posting $context to GitHub failed"
    fi
fi
exit $status
