#!/usr/bin/env bash
# Compare one public locale or both private locales against the checked-in references.
set -euo pipefail
export TEST_RUNNER_TZ=Europe/Berlin
export TEST_RUNNER_SNAPSHOT_ARTIFACTS="$GITHUB_WORKSPACE/$RESULTS/snapshot-artifacts"
mkdir -p "$TEST_RUNNER_SNAPSHOT_ARTIFACTS"
# Start the clock before waiting for SpringBoard and forward cancellation to the runner.
exec python3 scripts/ci/screen_snapshots.py --boot
