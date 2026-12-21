#!/usr/bin/env bash
# Compare one public locale or both private locales against the checked-in references.
set -euo pipefail
export TEST_RUNNER_TZ=Europe/Berlin
export TEST_RUNNER_SNAPSHOT_ARTIFACTS="$GITHUB_WORKSPACE/$RESULTS/snapshot-artifacts"
mkdir -p "$TEST_RUNNER_SNAPSHOT_ARTIFACTS"
# Wait for SpringBoard before launching the test host, including on a fresh runner.
xcrun simctl bootstatus "${DESTINATION##*id=}" -b
trap 'xcrun simctl shutdown "${DESTINATION##*id=}" 2>/dev/null || true' EXIT
python3 scripts/ci/screen_snapshots.py
