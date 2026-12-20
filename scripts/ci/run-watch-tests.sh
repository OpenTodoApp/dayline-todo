#!/usr/bin/env bash
# Keep the raw Xcode launch error visible when the Watch test host cannot start.
set -euo pipefail
destination="$(scripts/ci/ios-simulator-destination.py --platform watchOS --per-runner "$RUNNER_NAME")"
device="${destination##*id=}"
trap 'xcrun simctl shutdown "$device" 2>/dev/null || true' EXIT
xcrun simctl bootstatus "$device" -b
xcodebuild -project OpenTodo.xcodeproj test \
    -scheme OpenTodoWatch -destination "$destination" -parallel-testing-enabled NO \
    -collect-test-diagnostics never -jobs 2 COMPILER_INDEX_STORE_ENABLE=NO \
    -derivedDataPath "$DERIVED_DATA" -resultBundlePath "$RESULTS/test-watchos.xcresult"
