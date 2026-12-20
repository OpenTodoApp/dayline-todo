#!/usr/bin/env bash
# Keep the package's real sources, lockfile, resources and snapshot paths.
set -euo pipefail
cd "$(dirname "$0")/../../Packages/OpenTodoKit"
destination="$(../../scripts/ci/ios-simulator-destination.py --name 'iPhone 17' --os 27.0 --per-runner "$RUNNER_NAME")"
mkdir -p "$TEST_RUNNER_SNAPSHOT_ARTIFACTS"

# -only-testing filters execution, but the aggregate scheme still builds every
# package test target. Give Xcode just the design test bundle as its build root.
scheme=DaylineDesignCI-$$
file=".swiftpm/xcode/xcshareddata/xcschemes/$scheme.xcscheme"
mkdir -p "$(dirname "$file")"
(set -C; : > "$file")
trap 'rm -f "$file"' EXIT
cat > "$file" <<'SCHEME'
<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
    <BuildActionEntries/>
  </BuildAction>
  <TestAction buildConfiguration="Debug"
      selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv="YES">
    <Testables>
      <TestableReference skipped="NO" parallelizable="NO">
        <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="OpenTodoDesignSystemTests"
            BuildableName="OpenTodoDesignSystemTests.xctest" BlueprintName="OpenTodoDesignSystemTests"
            ReferencedContainer="container:"/>
      </TestableReference>
    </Testables>
  </TestAction>
</Scheme>
SCHEME

run_xcode() {
    if command -v xcbeautify >/dev/null 2>&1; then
        xcodebuild "$@" 2>&1 | xcbeautify --renderer github-actions
    else
        xcodebuild "$@"
    fi
}

args=(-scheme "$scheme" -destination "$destination" -disableAutomaticPackageResolution
      -derivedDataPath "$GITHUB_WORKSPACE/build/DerivedData-package")
run_xcode build-for-testing "${args[@]}" -jobs 2 COMPILER_INDEX_STORE_ENABLE=NO
xcrun simctl bootstatus "${destination##*id=}" -b
trap 'rm -f "$file"; xcrun simctl shutdown "${destination##*id=}" 2>/dev/null || true' EXIT
run_xcode test-without-building "${args[@]}" -parallel-testing-enabled NO \
    -testLanguage en -testRegion en_US -collect-test-diagnostics never \
    -resultBundlePath "$RESULT_BUNDLE"

report="${RESULT_BUNDLE%.xcresult}.json"
xcrun xcresulttool get test-results tests --path "$RESULT_BUNDLE" > "$report"
python3 ../../scripts/ci/apple_plan.py "$report" 'OpenTodoDesignSystemTests/Component snapshots'
