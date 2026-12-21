# Test workload on 19 December 2026

These measurements distinguish time inside XCTest cases from time waiting for a runner, building, launching a simulator or installing the app. A new suite still needs to pass on CI. None of the totals below set a pass threshold.

## Distribution

The public [navigation job](https://github.com/OpenTodoApp/dayline-todo/actions/runs/50415838390/job/155618337570) and [editing job](https://github.com/OpenTodoApp/dayline-todo/actions/runs/50443970300/job/155697947792) ran on different revisions. Adding their logged method durations gives a workload estimate. It is not a wall-clock prediction.

| Device or group | Sum of reported case times |
| --- | ---: |
| Compact navigation | 2,190 s |
| Regular-width iPhone | 921 s |
| Editing including isolated drag and accent | 2,004 s |
| iPad Pro | 864 s |
| iPad mini | 1,054 s |

The two tablets now share one additional public build, with a fresh simulator for each run. They no longer extend either public phone job. The regular-width phone keeps the two rotation flows that cannot run on an always-wide tablet. Repeating the seven AX5 cases on a 6.1-inch screen checks a different layout. Neither is a retry.

Moving CompletedTests (397 s) from navigation to editing gives approximately 2,714 s and 2,401 s of case time on those two phone jobs, before accounting for any faster individual tests. Estimated public tablet work is 1,919 s plus build and simulator overhead. The private workflows retain their original device assignments. See [the benchmark protocol](ci/benchmark.md) for comparing queue and execution costs after rollout.

## Accessibility

A disposable iPhone 18 Pro simulator on iOS 27.2 ran Projects and Upcoming in English and German. The same fixture and test selection ran before and after the change to AccessibilityAudit.swift on top of bad56adb. All timings below are sums over four methods.

| Measurement | Before | After |
| --- | ---: | ---: |
| End-to-end test seconds | 205.45 | 104.21 |
| Seconds from audit start to teardown | 124.77 | 48.80 |
| XCTest element lookups by identity | 180 | 62 |
| Lookups retried by XCTest | 30 | 10 |
| Queries to bind all elements by index | 128 | 0 |
| Reported findings | 24 | 24 |
| Findings matched by existing exceptions | 36 | 36 |

A second pass on the new implementation took 99.02 s for those four tests. Across the two matched runs, the counts per category also agreed. A strict run of German Projects failed on five findings as intended. A passing normal run still has reported visual findings. No visual exception, baseline or device selection was added to obtain the speedup.

To repeat, use a single simulator and the same build settings. Run the four methods of OpenTodoUITests/AccessibilityVisualAuditTests named testProjects, testProjectsInGerman, testUpcoming and testUpcomingInGerman. Compare the logs from the same XCTest mode, then set TEST_RUNNER_OPENTODO_ACCESSIBILITY_AUDIT=strict for a separate diagnostic run.

## Common interactions

On one iPhone 18 Pro simulator, run testCompleteAndUndoFromAccessory, testCancelNoteComparisonPreservesBothVersions and testDateTypedIntoTheTitleIsOfferedForWhen together. The first is a control with its original checks. The other two include waits immediately before tapping.

| Sum of three methods | Before | After | Repeat |
| --- | ---: | ---: | ---: |
| Test seconds | 66.69 | 55.28 | 52.90 |
| Timed waits for a first positive existence poll | 13 | 8 | 8 |
| Seconds before those polls | 13.47 | 8.26 | 8.22 |

The control also got faster on the warm simulator. Only the reduction in first polls directly measures the change. The new helper first queries existence immediately and then uses the remaining original timeout if the element is late. Transitions that need settled geometry still wait for it.

## Repetition and timeouts

Use the result summary per device and locale to inspect long methods and mixed results. Check the original and repeated tests separately. Infrastructure interruptions, a timed-out build and a failed assertion need distinct fixes. Automatic cancellation of superseded PR runs is still enabled. The per-method ceiling remains 180 seconds. The accessibility and keyboard checks do not retry an assertion or repeat an action to obtain a pass.
