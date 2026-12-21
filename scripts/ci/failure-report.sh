#!/usr/bin/env bash
# Only fixture PNGs and test summaries. Never export the Mac desktop or raw bundles.
set -euo pipefail
out="$RUNNER_TEMP/dayline-failures"
mkdir -p "$out"
if [[ ! -s "$RUNNER_TEMP/dayline-summary.md" ]]; then
    python3 scripts/ci/report_timings.py results
fi
if [[ -s "$RUNNER_TEMP/dayline-summary.md" ]]; then
    cp "$RUNNER_TEMP/dayline-summary.md" "$out/summary.md"
else
    echo "No completed test results. See the failed build or setup step in Actions." > "$out/summary.md"
fi
if [[ -s "$RUNNER_TEMP/dayline-health.txt" ]]; then
    printf '\n### Hosted runner samples\n\n' >> "$out/summary.md"
    sed 's/^/    /' "$RUNNER_TEMP/dayline-health.txt" >> "$out/summary.md"
fi
# On disposable hosted Macs, distinguish the AppKit exception from a
# constraint-related stack frame. Only counts may leave the machine.
if [[ ${RUNNER_ENVIRONMENT:-} == github-hosted && -d "$RESULTS/test-macos-unit.xcresult" ]]; then
    reports=0
    exceptions=0
    frames=0
    for report in "$HOME"/Library/Logs/DiagnosticReports/Dayline-*.ips; do
        [[ -f "$report" && ! -L "$report" && "$report" -nt "$0" ]] || continue
        reports=$((reports + 1))
        if grep -Fqi 'more Update Constraints in Window passes' "$report" 2>/dev/null; then
            exceptions=$((exceptions + 1))
        fi
        if grep -Eqi 'NSWindow[^"]*updateConstraints' "$report" 2>/dev/null; then
            frames=$((frames + 1))
        fi
    done
    printf '\nDayline crash reports: %d, excess constraint passes: %d, NSWindow constraint frames: %d\n' \
        "$reports" "$exceptions" "$frames" | tee -a "$out/summary.md"
fi
# SnapshotTesting writes rendered fixtures here, separate from desktop UI captures.
if [[ -d "$RESULTS/snapshot-artifacts" ]]; then
    mkdir -p "$out/snapshots"
    find "$RESULTS/snapshot-artifacts" -type f -name '*.png' -exec cp {} "$out/snapshots/" \;
fi
if [[ "$PHONE" == true ]]; then
    for bundle in "$RESULTS"/{test-*,focused}.xcresult; do
        [[ -d "$bundle" ]] || continue
        folder="$out/$(basename "$bundle" .xcresult)"
        xcrun xcresulttool export attachments --only-failures --filter '*.png' \
            --path "$bundle" --output-path "$folder" || echo "::warning::Incomplete test attachments"
    done
    find "$out" -type f ! -name '*.png' ! -name summary.md -delete
fi
