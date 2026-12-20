# Dayline CI measurement and release checks

The [December baseline](baseline-20261214.csv) covers 12 selected PR runs on several workflow revisions. It excludes cancelled jobs and carried-forward results. First-attempt median execution was 5.4 minutes for Linux, 82.9 for Mac with Watch and snapshots, and 32.5–37.7 for the four iPhone jobs. Only five Mac samples completed. An iPhone job waited 157.9 minutes before starting. Compare queue and execution separately.

## Full coverage on nine public Apple jobs

Use the table below for full-coverage comparisons. [Public PR selections](../workflow.md) can combine simulator builds with Release UI, omit unrelated image comparisons, or test a fixed set of screen methods in both languages on one runner. Measure those runs separately. Private Full runs retain the combined design, app and Release job plus Watch comparisons.

| Job | Work |
| --- | --- |
| Mac and Watch | SwiftPM, Mac app tests and UI, macOS Design Lab, Watch build, tests and English and German snapshots |
| iOS builds and snapshots | iOS simulator and Design Lab builds, app snapshots in English |
| iOS snapshots (de_DE) | Build the screen tests and compare German snapshots independently |
| iOS design-system snapshots | Build only the design test bundle and its dependencies with two concurrent jobs before booting the pinned iPhone 17, then run the design-system tests |
| iOS Release UI | Build Release and check first launch on a fresh iPhone 17e |
| iPhone (navigation) | Navigation, settings, row actions and status, then wide iPhone |
| iPhone (editing) | Editing, completed tasks, projects, Quick Add, repeats and sign-in flow, then isolated Inbox drag and accent persistence runs on the same build |
| iPhone (remaining) | App unit tests and the complement of the other UI filters, including future suites, then the largest text size cases on a fresh iPhone 17e |
| iPad (Pro and mini) | One UI test build for both devices, one fresh simulator at a time. Mini still runs if Pro fails a test. |

The [manifest](../../scripts/ci/test_manifest.json) is based on the [first attempt of PR 62](https://github.com/OpenTodoApp/dayline-todo/actions/runs/49243894847/attempts/1). Individual XCTest durations omit build, boot, relaunch and other overhead. A PR changing the manifest must preserve the disjoint partition tests. The navigation job reuses the compact build on a Pro Max or Duo. The iPad job uses a fresh iPad Pro 13-inch (M5) and a fresh mini on iOS 27.2. The hosted Pro produces two result bundles, one for sidebar interactions and one for accessibility audits. Each device and group must pass its own required cases. Performance measurements remain opt-in.

Public Full requires the iPad result in the PR and main gates. The public phone job delegates tablet coverage only when the workflow sets `DAYLINE_IPAD_JOB=ipad`. The private controller supports a dedicated iPad job and the older combined phone/tablet paths. Its shared job definitions remain pinned. A public split costs one additional build. Measure wall time and billed minutes separately.

Each test bundle reports the number of timed methods, median, p95, maximum and five slowest cases. Percentiles use nearest rank. Xcode 27 reports an average on a method with arguments or multiple executions. The report counts that method once and lists additional runs, mixed outcomes and the slowest repeated execution separately within a bundle. Two locales or two screen sizes are separate observations. A failed or skipped required case still fails verification.

On Apple silicon the CI build wrapper limits a test build for one named iOS simulator to arm64. Even with ONLY_ACTIVE_ARCH enabled, the embedded Watch app can otherwise build both x86_64 and arm64. General platform checks, explicit architectures, local runs and archives keep their original architecture selection.

## How to compare

1. Save the commit, route, Actions URL and attempt. The **CI timing report** shows job creation to start, execution, build, boot, test and other time in seconds. Each attempt omits carried-forward results. Unassigned cancellations count as queue time only. Buckets use whole step durations. Combined steps include their internal setup. The Apple summaries show counts, failed names and slow cases. No Mac UI recording or raw result bundle is published.
2. Collect at least ten representative full executions per design, pairing revisions where practical. Count cancelled runs separately. Compare the median and p90 of queue and end-to-end time, longest Apple execution, total Apple minutes, first-pass success and retry causes. Check the union of executed cases and expected skips against the prior run. Investigate missing or duplicate cases before widening the route.
3. Targets are under 3 minutes for Content, 6 for Quick, 20 for Focused and 55 for the longest Full job with immediately available runners. These are goals. Reject coverage loss and increases in total Apple minutes. The broader suite mapping remains report-only.
4. For a manual full run, enable **Repeat both snapshot languages** to compare the normal static-frame policy with the two-second baseline against the same references. The widget previews, browser hint and selection toolbar can finish after consecutive equal frames. Sheets, calendars and asynchronous screens retain their existing handling. Each render logs its duration. Keep references and tolerances fixed.
5. On the same revision, compare Linux with the manual cache input off, then on twice for cold and warm runs. Only dependency repositories use the cache. Check the restore and save cost as well as the build step. There is no shared DerivedData or cross-runner build download. The measured iPhone build took about four minutes, so a transfer experiment must beat that cost including producer queue time.

Main pushes select Full unless the planner verifies identical full PR coverage or the change qualifies as Content or CI. Exclude those three routes from matrix benchmarks. The iPhone budget is 110 minutes, including the iPad mini and 6.1-inch iPhone runs. The public iOS jobs run independently with fail-fast disabled. Design-system and Release each have 55 minutes. Each app snapshot job has 165 minutes, or 210 for repeated comparisons. Revisit limits after ten comparable runs using execution p90 and measuring queue time separately. Nightly and manual Full CI runs always select Full. Release CI repeats Full and checks unsigned archives on the same commit. Measure the release run separately, targeting 60–90 minutes including archives. Record the successful Release CI run and remaining device checks before distribution.

Each public app snapshot job builds once. Xcode enumerates the enabled methods in the built test plan and runs up to 22 per app process on the same simulator. Each group writes a separate result bundle. Its passed method identifiers must match the requested set, and skipped arguments fail the check. A failed group leaves the job red while later groups can still report results. The private snapshot job runs both languages on one build. The manual repeat option runs both policies per language.

## X25519 benchmark

The scheduled Mac and Watch job compiles [the benchmark](../../scripts/ci/x25519/main.swift) with the production Curve25519 source and Swift optimization enabled. Compare the compile time in the log and the three samples in the summary with the same runner’s Debug test. Each sample checks both RFC 7748 vectors. The ordinary package tests still run unchanged on all routes that previously selected them.
