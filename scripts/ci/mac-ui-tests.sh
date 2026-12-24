#!/usr/bin/env bash
# The macOS UI tests (issue #105): the OpenTodoUITests classes inside `#if os(macOS)` blocks,
# run on this Mac's real screen with an ad-hoc signed app (no team, no certificate). The macOS
# CI job runs them, and so can anyone by hand on a Mac. docs/workflow.md, "macOS UI tests".
#
# Usage (from anywhere; `classes` also works on Linux):
#   scripts/ci/mac-ui-tests.sh classes        the Mac test classes, one `OpenTodoUITests/<Class>` per line
#   scripts/ci/mac-ui-tests.sh build          build-for-testing for this Mac, signed ad hoc
#   scripts/ci/mac-ui-tests.sh test           host-wide screen lock, checks, test-without-building
#   scripts/ci/mac-ui-tests.sh summary        totals and every test with its result and time
#   scripts/ci/mac-ui-tests.sh report         writes the report folder (test results and the log
#                                             as text) and deletes the result bundle
#
# Environment (all optional):
#   DERIVED_DATA          DerivedData folder (default build/DerivedData, as in CI)
#   REPORT_DIR            folder `report` writes (default: RESULT_BUNDLE's name with "-report"
#                         in place of ".xcresult"); `test` writes xcodebuild's log into it
#   RESULT_BUNDLE         result bundle of `test`, read by `summary`
#                         (default build/results/test-macos-ui.xcresult, replaced by each run;
#                         a bundle given here must not exist yet: xcodebuild won't overwrite it)
#   ONLY_TESTING          space-separated test identifiers to run instead of all Mac classes,
#                         e.g. "OpenTodoUITests/MacShellUITests/testSearchWithCommandF"
#   TEST_TIME_ALLOWANCE   seconds per test before it fails with a timeout (default 180)
#   LOCK_DIR              the host-wide lock (default /tmp/dayline-macos-ui-tests.lock)
#   LOCK_WAIT_SECONDS     how long `test` waits for the lock before it fails (default 1500)
#   LOCK_STALE_SECONDS    a lock older than this is stale even if its process lives (default 5400)
#
# The screen lock: two self-hosted runners share this Mac and its one screen, and a UI test
# takes over keyboard and mouse. Only one Mac UI test run may drive the screen at a time, so
# `test` holds a lock for the whole xcodebuild run: `mkdir` of LOCK_DIR, which is atomic. The
# path is fixed and outside the runners' own folders (each runner has its own RUNNER_TEMP), so
# both runners and a run by hand see the same lock. Released on exit, including cancellation
# (SIGINT, SIGTERM); a lock whose process is gone, or that is older than LOCK_STALE_SECONDS, is
# taken over.
#
# No pictures of the screen leave the Mac (issue #217's follow-up): these tests run on the
# owner's real desktop, where other apps are visible. The scheme OpenTodoMacUI has Xcode's
# automatic screen capture off, the tests attach no screenshot on a Mac (UIWait.swift), and CI
# uploads only what `report` writes, never the result bundle itself, which `report` deletes.
set -euo pipefail

cd "$(dirname "$0")/../.."

DERIVED_DATA="${DERIVED_DATA:-build/DerivedData}"
DEFAULT_RESULT_BUNDLE="build/results/test-macos-ui.xcresult"
RESULT_BUNDLE="${RESULT_BUNDLE:-$DEFAULT_RESULT_BUNDLE}"
REPORT_DIR="${REPORT_DIR:-${RESULT_BUNDLE%.xcresult}-report}"
SCHEME="OpenTodoMacUI"
TEST_TIME_ALLOWANCE="${TEST_TIME_ALLOWANCE:-180}"
LOCK_DIR="${LOCK_DIR:-/tmp/dayline-macos-ui-tests.lock}"
LOCK_WAIT_SECONDS="${LOCK_WAIT_SECONDS:-1500}"
LOCK_STALE_SECONDS="${LOCK_STALE_SECONDS:-5400}"

# What XCUITest on macOS needs without a team: an ad-hoc signature ("Sign to Run Locally").
# Unsigned (CODE_SIGNING_ALLOWED=NO) the test runner app can't be launched.
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

in_ci() { [[ "${GITHUB_ACTIONS:-}" == "true" ]]; }

# Prints a warning, as a GitHub annotation in CI.
warning() {
    if in_ci; then
        echo "::warning title=$1::${2//$'\n'/%0A}"
    else
        printf 'warning: %s\n%s\n' "$1" "$2" >&2
    fi
}

# Prints an error, as a GitHub annotation in CI.
error() {
    local title="$1" message="$2"
    if in_ci; then
        # Annotations are one line; %0A is a line break in them.
        echo "::error title=${title}::${message//$'\n'/%0A}"
    else
        printf 'error: %s\n%s\n' "$title" "$message" >&2
    fi
}

# The XCTestCase subclasses declared inside a top-level `#if os(macOS)` block of
# Tests/OpenTodoUITests. A new Mac UI test class is picked up when it sits in such a block.
mac_classes() {
    awk '
        /^#if / { depth++; mac[depth] = ($0 ~ /^#if os\(macOS\)[[:space:]]*$/) || (depth > 1 && mac[depth - 1]); next }
        /^#endif/ { depth--; next }
        depth > 0 && mac[depth] && match($0, /^(@[A-Za-z]+ )*(final )?class [A-Za-z0-9_]+: XCTestCase/) {
            line = substr($0, RSTART, RLENGTH)
            sub(/: XCTestCase$/, "", line)
            sub(/.*class /, "", line)
            print "OpenTodoUITests/" line
        }
    ' Tests/OpenTodoUITests/*.swift | sort
}

destination() { echo "platform=macOS,arch=$(uname -m)"; }

build() {
    # xcodebuild's own log is kept until the build is over: xcbeautify drops lines it does not
    # know, and a failed signing or validation step then fails the build without a word.
    local log status=0
    log="$(mktemp -t macos-ui-build)"
    local args=(build-for-testing
        -project OpenTodo.xcodeproj -scheme "$SCHEME" -destination "$(destination)"
        -derivedDataPath "$DERIVED_DATA"
        "${SIGNING[@]}")
    if command -v xcbeautify >/dev/null 2>&1; then
        local renderer="terminal"
        if in_ci; then renderer="github-actions"; fi
        xcodebuild "${args[@]}" 2>&1 | tee "$log" | xcbeautify --renderer "$renderer" || status=$?
    else
        xcodebuild "${args[@]}" 2>&1 | tee "$log" || status=$?
    fi
    if [[ "$status" -ne 0 ]]; then
        echo "The build failed (exit $status). Error lines of xcodebuild's own log:"
        grep -nE -A4 'error:|failed with a nonzero exit code|BUILD FAILED|The following build commands failed' "$log" \
            | tail -n 80 || echo "(none found; the last lines follow)"
        tail -n 25 "$log"
    fi
    rm -f "$log"
    if [[ "$status" -ne 0 ]]; then return "$status"; fi
    python3 scripts/release/check_sqlcipher.py "$DERIVED_DATA/Build/Products/Debug/Dayline.app" macos
}

lock_info() { cat "$LOCK_DIR/owner" 2>/dev/null || echo "unknown holder"; }

release_lock() {
    # Only our own lock: after a takeover the directory may belong to someone else.
    if [[ "$(cat "$LOCK_DIR/pid" 2>/dev/null || true)" == "$$" ]]; then
        rm -rf "$LOCK_DIR"
        echo "Released the macOS UI test lock."
    fi
}

acquire_lock() {
    local start now pid since age reason
    start="$(date +%s)"
    while ! mkdir "$LOCK_DIR" 2>/dev/null; do
        now="$(date +%s)"
        pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
        since="$(cat "$LOCK_DIR/since" 2>/dev/null || true)"
        if [[ -z "$since" ]]; then
            # Just created and not written yet, or left half-written: judge by the folder's age.
            since="$(stat -f %m "$LOCK_DIR" 2>/dev/null || echo "$now")"
        fi
        age=$((now - since))
        reason=""
        if [[ -n "$pid" ]] && ! ps -p "$pid" >/dev/null 2>&1; then
            reason="its process $pid has ended"
        elif [[ -z "$pid" && "$age" -gt 60 ]]; then
            reason="it names no process and is ${age} s old"
        elif [[ "$age" -gt "$LOCK_STALE_SECONDS" ]]; then
            reason="it is ${age} s old (limit ${LOCK_STALE_SECONDS} s)"
        fi
        if [[ -n "$reason" ]]; then
            # Move it away rather than delete it in place, and only if it is still the lock we
            # judged: another waiter may have taken it over a moment ago.
            if [[ "$(cat "$LOCK_DIR/pid" 2>/dev/null || true)" == "$pid" ]] \
                && mv "$LOCK_DIR" "$LOCK_DIR.stale.$$" 2>/dev/null; then
                echo "Took over a stale macOS UI test lock ($(cat "$LOCK_DIR.stale.$$/owner" 2>/dev/null || echo "unknown holder")): $reason."
                rm -rf "$LOCK_DIR.stale.$$"
            fi
            continue
        fi
        if ((now - start >= LOCK_WAIT_SECONDS)); then
            error "macOS UI tests: screen lock not free" \
                "Waited ${LOCK_WAIT_SECONDS} s for the lock $LOCK_DIR, held by: $(lock_info). Only one Mac UI test run may drive the screen at a time (docs/workflow.md, macOS UI tests). If no run is going on, delete $LOCK_DIR on the Mac."
            exit 1
        fi
        if (((now - start) % 60 < 10)); then
            echo "Waiting for the macOS UI test lock, held by: $(lock_info) ($((now - start)) s so far)."
        fi
        sleep 10
    done
    trap release_lock EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    echo "$$" >"$LOCK_DIR/pid"
    date +%s >"$LOCK_DIR/since"
    if in_ci; then
        echo "runner ${RUNNER_NAME:-?}, run ${GITHUB_RUN_ID:-?} attempt ${GITHUB_RUN_ATTEMPT:-?} (${GITHUB_REPOSITORY:-}), since $(date -u +%H:%M:%SZ)" >"$LOCK_DIR/owner"
    else
        echo "$(whoami) by hand in $PWD, process $$, since $(date -u +%H:%M:%SZ)" >"$LOCK_DIR/owner"
    fi
    echo "Holding the macOS UI test lock $LOCK_DIR."
}

# What has to be true on the Mac before XCUITest can drive it. Each check fails only on a
# positive finding; the output of every tool is printed either way.
preflight() {
    # Wake the display if it slept (a declared user activity, as a key press would be).
    caffeinate -u -t 2 || true

    local locked=no automation devtools
    if ioreg -n Root -d1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then locked=yes; fi
    automation="$(automationmodetool 2>&1 || true)"
    devtools="$(DevToolsSecurity -status 2>&1 || true)"
    echo "::group::Mac state for UI tests"
    echo "Screen locked: $locked"
    echo "automationmodetool: $automation"
    echo "DevToolsSecurity -status: $devtools"
    echo "::endgroup::"

    # Every finding is reported before the step fails, so the owner sees all steps at once.
    local blocked=0
    if [[ "$locked" == yes ]]; then
        error "macOS UI tests: the screen is locked" \
            "The Mac's screen is locked, so UI tests can't use it. Unlock it (or turn off System Settings › Lock Screen › Require password after screen saver begins or display is turned off) and run the job again."
        blocked=1
    fi
    if grep -qi 'requires user authentication\|does require user authentication' <<<"$automation"; then
        error "macOS UI tests: Automation Mode needs a password" \
            "XCUITest switches on macOS Automation Mode, and this Mac asks for an administrator password to do that, which a runner can't type. Owner step, once, in Terminal on the Mac: sudo automationmodetool enable-automationmode-without-authentication"
        blocked=1
    fi
    if grep -qi 'disabled' <<<"$devtools"; then
        # Not an error by itself: only if macOS then asks for a password does the run fail.
        warning "macOS UI tests: Developer Tools access is off" \
            "If macOS asks for a password to let the test runner control the app, the owner step is, once, in Terminal on the Mac: sudo DevToolsSecurity -enable"
    fi
    if [[ "$blocked" -ne 0 ]]; then
        exit 1
    fi
}

# After a failed run: name the macOS permission or state that stopped it, from xcodebuild's log.
diagnose() {
    local log="$1" lines
    lines="$(grep -iE 'automation ?mode' "$log" | head -5 || true)"
    if [[ -n "$lines" ]]; then
        error "macOS UI tests: Automation Mode" \
            "xcodebuild could not switch on Automation Mode:
$lines
Owner step, once, in Terminal on the Mac: sudo automationmodetool enable-automationmode-without-authentication"
        return
    fi
    lines="$(grep -iE 'not authori[sz]ed|assistive access|accessibility (access|permission)|kAXErrorAPIDisabled|kTCC' "$log" | head -5 || true)"
    if [[ -n "$lines" ]]; then
        error "macOS UI tests: a privacy permission is missing" \
            "macOS refused a permission the UI tests need:
$lines
Owner step: System Settings › Privacy & Security › Accessibility, turn on the switch for the app named above (the test runner OpenTodoUITests-Runner, Xcode Helper or xcodebuild's parent process), then run the job again. If the log names Automation instead, the switch is under System Settings › Privacy & Security › Automation."
        return
    fi
    # Not "Could not find any displays containing rect": the test runner logs that in runs
    # whose tests all pass.
    lines="$(grep -iE 'not foreground|does not allow background interaction' "$log" | head -5 || true)"
    if [[ -n "$lines" ]]; then
        error "macOS UI tests: the app could not come to the front" \
            "$lines
Usually the screen was locked or asleep, or another app or a person was using the Mac; see the Mac state at the start of this step. A missing main window is issue #160 (bare launch flags go last)."
    fi
}

run_tests() {
    if [[ "$(uname)" != "Darwin" ]]; then
        echo "The macOS UI tests run only on a Mac." >&2
        exit 1
    fi
    local only=()
    if [[ -n "${ONLY_TESTING:-}" ]]; then
        read -r -a only <<<"$ONLY_TESTING"
    else
        while IFS= read -r class; do only+=("$class"); done < <(mac_classes)
    fi
    if [[ ${#only[@]} -eq 0 ]]; then
        echo "No macOS UI test classes found in Tests/OpenTodoUITests." >&2
        exit 1
    fi
    if [[ "$RESULT_BUNDLE" == "$DEFAULT_RESULT_BUNDLE" ]]; then
        rm -rf "$RESULT_BUNDLE" "$REPORT_DIR"
    elif [[ -e "$RESULT_BUNDLE" ]]; then
        echo "$RESULT_BUNDLE exists already; xcodebuild won't overwrite it. Move it away or set RESULT_BUNDLE." >&2
        exit 1
    fi
    mkdir -p "$(dirname "$RESULT_BUNDLE")" "$REPORT_DIR"
    echo "Tests: ${only[*]}"

    acquire_lock
    preflight

    local args=(test-without-building
        -project OpenTodo.xcodeproj -scheme "$SCHEME" -destination "$(destination)"
        -test-timeouts-enabled YES
        -default-test-execution-time-allowance "$TEST_TIME_ALLOWANCE"
        -maximum-test-execution-time-allowance "$TEST_TIME_ALLOWANCE"
        -collect-test-diagnostics never
        -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$RESULT_BUNDLE")
    for test in "${only[@]}"; do args+=("-only-testing:$test"); done

    local log="$REPORT_DIR/xcodebuild.log" status=0
    # Unbuffered, so every line has its real time stamp in the CI log; caffeinate keeps the
    # display and the Mac awake while the tests run.
    NSUnbufferedIO=YES caffeinate -di xcodebuild "${args[@]}" 2>&1 | tee "$log" || status=$?
    if [[ "$status" -ne 0 ]]; then
        diagnose "$log"
    else
        # The full selection also contains opt-in performance tests. Require the
        # bundle flows explicitly without turning their unrelated skips into failures.
        local required=(OpenTodoUITests/MacFocusTests OpenTodoUITests/MacProjectSectionCaptureUITests OpenTodoUITests/MacLabSidebarUITests OpenTodoUITests/MacNotificationBellUITests
                        OpenTodoUITests/MacProjectOverviewUITests OpenTodoUITests/MacHelpUITests
                        OpenTodoUITests/MacKeyboardCaptureUITests OpenTodoUITests/MacAppLinkUITests
                        OpenTodoUITests/MacWindowAccountUITests)
        if [[ -n "${ONLY_TESTING:-}" ]]; then required=("${only[@]}"); fi
        xcrun xcresulttool get test-results tests --path "$RESULT_BUNDLE" |
            python3 scripts/ci/apple_plan.py /dev/stdin "${required[@]}" || status=$?
    fi
    return "$status"
}

summary() {
    if [[ ! -d "$RESULT_BUNDLE" ]]; then
        echo "No result bundle at $RESULT_BUNDLE (the tests did not run)."
        return 0
    fi
    mkdir -p "$REPORT_DIR"
    xcrun xcresulttool get test-results summary --path "$RESULT_BUNDLE" >"$REPORT_DIR/summary.json"
    xcrun xcresulttool get test-results tests --path "$RESULT_BUNDLE" | python3 -c '
import json, sys

summary = json.load(open(sys.argv[1]))
print("macOS UI tests: {} passed, {} failed, {} skipped".format(
    summary.get("passedTests"), summary.get("failedTests"), summary.get("skippedTests")))

def seconds(node):
    if "durationInSeconds" in node:
        return float(node["durationInSeconds"])
    try:
        return float(node.get("duration", "").removesuffix("s"))
    except ValueError:
        return None

def walk(node, suite):
    kind = node.get("nodeType")
    if kind == "Test Case":
        took = seconds(node)
        took = "{:6.1f} s".format(took) if took is not None else node.get("duration", "?").rjust(8)
        print("  {:<8} {}  {}/{}".format(node.get("result", "?"), took, suite, node.get("name")))
        for child in node.get("children", []):
            if child.get("nodeType") == "Failure Message":
                print("           " + child.get("name", ""))
        return
    for child in node.get("children", []):
        walk(child, node.get("name") if kind == "Test Suite" else suite)

for node in json.load(sys.stdin).get("testNodes", []):
    walk(node, "")
' "$REPORT_DIR/summary.json"
}

# What may leave the Mac after a run: text only. The report folder gets the totals
# (summary.json), every test with its result, time and failure messages (tests.json) and
# xcodebuild's log (written by `test`). Then the result bundle is deleted, also when a file
# could not be written: it can hold pictures of the whole desktop, so it is never uploaded.
report() {
    if [[ ! -d "$RESULT_BUNDLE" ]]; then
        echo "No result bundle at $RESULT_BUNDLE (the tests did not run)."
        return 0
    fi
    mkdir -p "$REPORT_DIR"
    local status=0
    xcrun xcresulttool get test-results summary --path "$RESULT_BUNDLE" >"$REPORT_DIR/summary.json" || status=$?
    xcrun xcresulttool get test-results tests --path "$RESULT_BUNDLE" >"$REPORT_DIR/tests.json" || status=$?
    rm -rf "$RESULT_BUNDLE"
    # Text only, whatever a later change writes into the folder.
    find "$REPORT_DIR" -type f ! -name '*.json' ! -name '*.log' -delete
    echo "Wrote $REPORT_DIR (summary.json, tests.json, xcodebuild.log) and deleted $RESULT_BUNDLE."
    return "$status"
}

case "${1:-}" in
classes) mac_classes ;;
build) build ;;
test) run_tests ;;
summary) summary ;;
report) report ;;
*)
    sed -n '2,/^set -euo/p' "$0" | sed '$d'
    exit 2
    ;;
esac
