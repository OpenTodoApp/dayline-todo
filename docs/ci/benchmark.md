# Dayline CI measurement and release checks

The [December baseline](baseline-20261214.csv) covers 12 selected PR runs on several workflow revisions. It excludes cancelled jobs and carried-forward results. First-attempt median execution was 5.4 minutes for Linux, 82.9 for Mac with Watch and snapshots, and 32.5–37.7 for the four iPhone jobs. Only five Mac samples completed. An iPhone job waited 157.9 minutes before starting. Compare queue and execution separately.

## Full coverage on ten public Apple jobs

Use the table below for full-coverage comparisons. [Public PR selections](../workflow.md) can combine simulator builds with Release UI, omit unrelated image comparisons, or test a fixed set of screen methods in both languages on one runner. Small test-only PRs may also omit unrelated compact iPhone groups. Measure those runs separately. Private Full runs retain the combined design, app and Release job plus Watch comparisons.

| Job | Work |
| --- | --- |
| Mac and Watch | SwiftPM, Mac app tests and UI, macOS Design Lab, Watch build, tests and English and German snapshots |
| iOS builds and snapshots | iOS simulator and Design Lab builds, app snapshots in English |
| iOS snapshots (de_DE) | Build the screen tests and compare German snapshots independently |
| iOS design-system snapshots | Build only the design test bundle and its dependencies with two concurrent jobs before booting the pinned iPhone 17, then run the design-system tests |
| iOS Release UI | Build Release and check first launch on a fresh iPhone 17e |
| iPhone (navigation) | Navigation, settings, row actions, status and revoked-project Quick Add |
| iPhone (editing) | Editing, completed tasks, projects, Quick Add, revoked defaults, search, upcoming, date picker, repeats and sign-in flow, then isolated Inbox drag, accent persistence and wide iPhone on the same build |
| iPhone (remaining) | App unit tests and the complement of the other UI filters, including future suites |
| Largest text (iPhone 17e) | All required AX5 cases on a fresh 6.1-inch device with an independent build and result check |
| iPad (Pro and mini) | One UI test build for both devices, one fresh simulator at a time. Mini still runs if Pro fails a test. |

The [manifest](../../scripts/ci/test_manifest.json) assigns each compact suite to one job. The remaining job also picks up new classes. Individual XCTest durations omit build, boot, relaunch and other overhead. A PR changing the manifest must preserve the disjoint partition tests. Public editing and private navigation reuse their compact build on a Pro Max or Duo. The iPad job uses a fresh iPad Pro 13-inch (M5) and a fresh mini on iOS 27.2. The hosted Pro produces two result bundles, one for sidebar interactions and one for accessibility audits. Each device and group must pass its own required cases. Performance measurements remain opt-in.

The public workflow shares five [concurrency groups](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#jobsjob_idconcurrency) across PRs and main runs. Each group runs one job at a time. `queue: max` keeps up to 100 pending jobs per group. Mac and Watch shares with English snapshots, iPad with design, navigation with German or selected bilingual snapshots, editing with standalone Release UI and remaining with largest text. Combined iOS builds and Release UI use an idle navigation or editing queue on small UI test PRs. Otherwise they share with Mac and Watch unless English snapshots already use that queue, in which case they share with editing. Focused Mac and iPhone use the iPad and remaining queues. This limits concurrent Apple jobs in this workflow. Actual runner availability may be lower. Check queue time and end-to-end time for regressions before changing the limit.

Public Full requires both iPad and largest-text results in the PR and main gates. The public workflow sets `DAYLINE_IPAD_JOB=ipad` and `DAYLINE_AX5_JOB=ax5` so the compact job can delegate these checks. Private Full keeps seven groups and reuses the remaining build for the 17e. The extra public build lets AX5 run alongside the compact suites and retry independently. Measure the additional Apple minutes against avoided reruns and time saved on the longest job.

### Rebalancing compact suites

The nine successful private phone jobs from PRs #139–141 give the following medians in seconds. A sample starts at the first partition and ends at the last successful test execution. It includes the additional device on navigation and remaining. It excludes queue, initial setup, build and cleanup.

| Group | Measured | Projected after five moves |
| --- | ---: | ---: |
| Navigation | 1648 | 1738 |
| Editing | 1438 | 1753 |
| Remaining | 2570 | 2165 |

The projected reduction of 405 seconds applies to the longest private phone test phase. The model redistributes work and assumes unchanged device overhead. Confirm it on new runs before claiming a wall-time or cost reduction.

For the next review, save the timestamped job logs from at least three successful private matrices using the same manifest. Each directory needs `navigation.log`, `editing.log` and `remaining.log`. Run `python3 scripts/ci/balance_iphone.py RUN1 RUN2 RUN3` locally. Add `--write` to apply the proposal, review the manifest and run the partition tests. The planner uses medians of compact XCTest durations, moves at most five approved suites and keeps device-specific cases fixed. CI always reads the reviewed manifest. Keep raw logs out of the repository.

Each test bundle reports the number of timed methods, median, p95, maximum and five slowest cases. Percentiles use nearest rank. Xcode 27 reports an average on a method with arguments or multiple executions. The report counts that method once and lists additional runs, mixed outcomes and the slowest repeated execution separately within a bundle. Two locales or two screen sizes are separate observations. A failed or skipped required case still fails verification.

On Apple silicon the CI build wrapper limits a test build for one named iOS simulator to arm64. Even with ONLY_ACTIVE_ARCH enabled, the embedded Watch app can otherwise build both x86_64 and arm64. General platform checks, explicit architectures, local runs and archives keep their original architecture selection.

## How to compare

1. Save the commit, route, Actions URL and attempt. The **CI timing report** shows job creation to start, execution, build, boot, tests, combined build and test, and other time in seconds. Package test steps count as tests. A step that builds and tests contributes only to the combined column. It also sums public Apple runner minutes and identifies the longest Apple job for this attempt. Concurrent jobs contribute their own execution time. These measurements exclude queue time and carried-forward results. Use the billing report for actual charges. Unassigned cancellations count as queue time only. Buckets use whole step durations. Combined steps include their internal setup. The Apple summaries show counts, failed names and slow cases. No Mac UI recording or raw result bundle is published.
2. Collect at least ten representative full executions per design, pairing revisions where practical. Count cancelled runs separately. Compare the median and p90 of queue and end-to-end time, longest Apple execution, total Apple minutes, first-pass success and retry causes. Check the union of executed cases and expected skips against the prior run. Investigate missing or duplicate cases before widening the route.
3. Targets are under 3 minutes for Content, 6 for Quick, 20 for Focused and 55 for the longest Full job with immediately available runners. These are goals. Reject coverage loss and increases in total Apple minutes. The broader suite mapping remains report-only.
4. For a manual full run, enable **Repeat both snapshot languages** to compare the normal static-frame policy with the two-second baseline against the same references. The widget previews, browser hint and selection toolbar can finish after consecutive equal frames. Sheets, calendars and asynchronous screens retain their existing handling. Each render logs its duration. Keep references and tolerances fixed.
5. On the same revision, compare Linux with the manual cache input off, then on twice for cold and warm runs. Only dependency repositories use the cache. Check the restore and save cost as well as the build step. There is no shared DerivedData or cross-runner build download. The measured iPhone build took about four minutes, so a transfer experiment must beat that cost including producer queue time.

A [hosted Linux run](https://github.com/OpenTodoApp/dayline-todo/actions/runs/52712659494/job/163138604363) spent about five seconds fetching dependencies. Keep the cache opt-in until repeated warm restores show a benefit. The local arm64 simulator build produced 440 MiB in `Build/Products`. Streaming a tar archive through `gzip -1` produced 135 MiB in 24 seconds on a busy Mac. This measures compression only. Include upload, download, extraction and waiting for the producer when evaluating shared builds.

Main pushes select Full unless the planner verifies identical full PR coverage or the change qualifies as Content or CI. Exclude those three routes from matrix benchmarks. Each compact phone job has 150 minutes with 80 for the compact test step, 10 for each simulator boot and 35 for wide tests where applicable. The standalone 17e job has 75 minutes with 45 for boot and tests. The public iOS jobs run independently with fail-fast disabled. Design-system and Release each have 55 minutes. Each app snapshot job has 165 minutes, or 210 for repeated comparisons. Revisit limits after ten comparable runs using execution p90 and measuring queue time separately. Exclude Verified nightly runs from benchmarks. Manual Full CI always runs the entire matrix. Release CI checks unsigned archives on the same commit and runs Full unless it verifies complete owner PR coverage for the squash merge. Use `force_full` for fresh release measurements. Measure the release run separately, targeting 60–90 minutes including archives. Record the successful Release CI run and remaining device checks before distribution.

Each public app snapshot job builds once. Xcode enumerates the enabled methods in the built test plan and runs up to 22 per app process on the same simulator. Each group writes a separate result bundle. Its passed method identifiers must match the requested set, and skipped arguments fail the check. A failed group leaves the job red while later groups can still report results. The private snapshot job runs both languages on one build. The manual repeat option runs both policies per language.

## X25519 benchmark

The scheduled Mac and Watch job compiles [the benchmark](../../scripts/ci/x25519/main.swift) with the production Curve25519 source and Swift optimization enabled. Compare the compile time in the log and the three samples in the summary with the same runner’s Debug test. Each sample checks both RFC 7748 vectors. The ordinary package tests still run unchanged on all routes that previously selected them.
