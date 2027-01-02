#!/usr/bin/env bash
# Run a partition on the existing build. The private wide shard also checks a fresh native iPad.
# The full matrix's other devices are fresh simulators as well: the largest text size on a
# 6.1-inch iPhone (largest-text), the regular-width suites on an iPad mini (small-ipad) and
# the Release build (release), which is built here because there is no Release build to reuse.
set -euo pipefail
# The generated private workflow pins the shared phone job byte-for-byte.
# Only the public phone shard delegates device checks to required sibling jobs.
if [[ ${DAYLINE_AX5_JOB:-} == ax5 && ${GITHUB_JOB:-} == iphone && $GROUP == largest-text ]]; then
    echo "The separate iPhone 17e job requires all largest-text cases."
    exit 0
fi
combined=true
if [[ ${DAYLINE_IPAD_JOB:-} == ipad && ${GITHUB_JOB:-} == iphone ]]; then
    combined=false
    if [[ $GROUP == small-ipad ]]; then
        echo "The separate iPad job runs the mini and checks its results."
        exit 0
    fi
fi
scheme=(-scheme OpenTodo)
# Runs the selection on $2 and checks the coverage that the label $1 requires there.
run_partition() {
    local label="$1" destination="$2" expected filters selection required
    selection="$(python3 scripts/ci/partition.py "$label" filters)"
    read -r -a filters <<< "$selection"
    required="$(python3 scripts/ci/partition.py "$label" required)"
    [[ -n "$required" ]] || { echo "No required cases for $label" >&2; exit 1; }
    read -r -a expected <<< "$required"
    bundle="$RESULTS/test-$label.xcresult"
    echo "Testing $label on $destination"
    local -a runner=(xcodebuild)
    if [[ $label == ipad || $label == ipad-sidebar || $label == small-ipad ]]; then
        # The dedicated iPad runner handles XCTest input directly. The host
        # HID client acknowledges events there without moving the selection.
        if [[ ${RUNNER_NAME:-} == dayline-mini ]]; then
            echo "Using XCTest keyboard input on the dedicated iPad runner"
        else
            runner=(bash scripts/ci/ipad-keyboard.sh "${destination##*id=}" xcodebuild)
        fi
    fi
    local -a test=(-project OpenTodo.xcodeproj test-without-building "${scheme[@]}" -derivedDataPath "$DERIVED_DATA")
    # Avoid loading the project and SwiftPM graph again for UI-only partitions.
    # Preserve scheme settings for performance, unit and Release tests.
    local -a plans=("$DERIVED_DATA"/Build/Products/"${scheme[1]}"_iphonesimulator*.xctestrun)
    if [[ $label != release && $label != navigation && $label != remaining &&
          -f "$RESULTS/ui-build-start" && ${#plans[@]} == 1 && -f ${plans[0]} &&
          ${plans[0]} -nt "$RESULTS/ui-build-start" ]]; then
        test=(test-without-building -xctestrun "${plans[0]}")
    fi
    "${runner[@]}" "${test[@]}" -destination "$destination" \
        -parallel-testing-enabled NO "${filters[@]}" \
        -test-timeouts-enabled YES -collect-test-diagnostics never \
        -default-test-execution-time-allowance 180 -maximum-test-execution-time-allowance 180 \
        -resultBundlePath "$bundle" || {
        code=$?
        if [[ $code != 65 || ${GITHUB_EVENT_NAME:-} != pull_request || ! $GROUP =~ ^(drag|accent)$ ]]; then
            exit "$code"
        fi
        # Defer only a completed single-method failure to the explicit assertion step.
        xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$label.json"
        python3 scripts/ci/private_result.py classify "$GROUP" "$RESULTS/$label.json"
        echo "failed=true" >> "$GITHUB_OUTPUT"
        exit 0
    }
    xcrun xcresulttool get test-results tests --path "$bundle" > "$RESULTS/$label.json"
    python3 scripts/ci/apple_plan.py "$RESULTS/$label.json" "${expected[@]}" | tee -a "$GITHUB_STEP_SUMMARY"
}
# A new simulator of the device type $1 on iOS 27.2, booted, and deleted when the script
# ends. Public and private jobs share this entry point: a fresh device never inherits a
# window size or state from an earlier install. The job's own simulator is shut down
# first, so only one runs.
fresh_device() {
    if [[ -n ${DESTINATION:-} ]]; then xcrun simctl shutdown "${DESTINATION##*id=}" || true; fi
    device=$(xcrun simctl create "Dayline $1 ${RUNNER_NAME:-local} $$" \
        "com.apple.CoreSimulator.SimDeviceType.$1" com.apple.CoreSimulator.SimRuntime.iOS-27-2)
    trap 'xcrun simctl delete "$device"' EXIT
    # The Release build only needs a destination. Avoid competing with simulator startup.
    if [[ $GROUP != release ]]; then xcrun simctl bootstatus "$device" -b; fi
}

case $GROUP in
    largest-text)
        if [[ ${DAYLINE_AX5_JOB:-} == ax5 && ${GITHUB_JOB:-} == ax5 ]]; then
            scheme=(-scheme OpenTodoReleaseUI -configuration Debug)
        fi
        fresh_device iPhone-17e
        run_partition "$GROUP" "platform=iOS Simulator,id=$device"
        ;;
    ipad)
        fresh_device iPad-Pro-13-inch-M5-12GB
        if [[ ${DAYLINE_IPAD_JOB:-} == ipad && ${GITHUB_JOB:-} == ipad && ${RUNNER_NAME:-} != dayline-mini ]]; then
            # The first UI query after the four accessibility audits has hung
            # on hosted Pro runs. Keep keyboard input and audits in separate
            # XCTest processes, with independent coverage checks on this device.
            run_partition ipad-sidebar "platform=iOS Simulator,id=$device"
            run_partition ipad-audits "platform=iOS Simulator,id=$device"
        else
            run_partition ipad "platform=iOS Simulator,id=$device"
        fi
        ;;
    small-ipad)
        fresh_device iPad-mini-A17-Pro
        run_partition "$GROUP" "platform=iOS Simulator,id=$device"
        ;;
    release)
        fresh_device iPhone-17e
        # The app and its UI tests in Release, without the unit tests (project.yml).
        scheme=(-scheme OpenTodoReleaseUI)
        scripts/ci/xcodebuild.sh build-for-testing "${scheme[@]}" \
            -destination "platform=iOS Simulator,id=$device" ONLY_ACTIVE_ARCH=YES \
            -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$RESULTS/build-for-testing-release.xcresult"
        xcrun simctl bootstatus "$device" -b
        run_partition "$GROUP" "platform=iOS Simulator,id=$device"
        ;;
    *)
        run_partition "$GROUP" "$DESTINATION"
        if [[ $GROUP == wide && $combined == true ]]; then
            fresh_device iPad-Pro-13-inch-M5-12GB
            run_partition ipad "platform=iOS Simulator,id=$device"
        fi
        ;;
esac
