# Dayline 1.1 runtime and interface checks

Baseline `f54c11500`, 30 December 2026. All task data was synthetic. Tests used an M1 Max. Multiple build and simulator jobs were active on this host. Compare paired runs of the same benchmark. The Simulator launch timings below describe one loaded machine, and cannot predict hardware launch times.

## Launch and input

On a disposable iPhone SE (third generation) simulator with iOS 27.2, the Debug app used the 2,750-task fixture, 250 per list. The means of five XCTest samples were 2.310 s from app initialization to first list (relative SD 24.6%), 6.037 s to a responsive launch (2.0%), 157 ms from Quick Add to editor focus once the keyboard was warm (10.4%), and 2.580 s from a swipe through deceleration (0.27%). The last measure includes the system's scroll physics. Simulator supplied no hitch metric. These are starting points only. Reproduce with `TEST_RUNNER_OPENTODO_PERFORMANCE=1` and the iOS `PerformanceTests` methods `testLaunchToToday`, `testOpenQuickAdd` and `testScrollToday`. Real old hardware, background suspension, battery and scroll hitches remain unmeasured.

The first French parse previously initialized all 13 additional vocabularies. Initializing only the selected vocabulary saved 13.12 ms in French (29.97 to 16.85 ms) and 12.75 ms in Japanese (29.54 to 16.79 ms). These are medians from 40 fresh optimized processes per language per version, with old and new processes interleaved. English and German already skipped that initialization. Later reads were under 0.1 ms in all four languages. For a local sample run `DAYLINE_QUICK_ADD_BENCH=fr swift test --package-path Packages/OpenTodoKit --filter QuickAddLanguageTests/firstRead` in a fresh test process. SwiftPM defaults to Debug.

## Scale and memory

The standalone optimized list benchmark used the shipping model sources with stand-ins for dependencies, and three children per fourth root. It measured CPU work in list preparation, without SwiftUI diffing or actual screen drawing. With 10,000 rows, rebuilding Today after one changed item took 62–69 ms, Upcoming 51–60 ms. In the 60-snapshot Today stress test, about 56 MB remained allocated while populated, falling to zero for the measured allocations after emptying the list. Process footprint plateaued at 114 MB. This test showed no sustained growth.

### Inbox

On the phone, building the row IDs, building the visible outline, preparing drag targets and preparing selection previously traversed the same tree repeatedly. The window now reuses the rows and their tasks until the Inbox or tree changes. Mac navigation and display use this outline too.

| Input with subtasks | Before | With shared outline |
| --- | ---: | ---: |
| 1,000 roots, unchanged | 9.872 ms | 0.017 ms |
| 1,000 roots, one edited | 9.656 ms | 3.161 ms |
| 10,000 roots, unchanged | 119.048 ms | 0.166 ms |
| 10,000 roots, one edited | 124.217 ms | 37.510 ms |

These are median process CPU times for the exact sequence of model reads, 41 samples at 1,000 roots and 15 at 10,000, branches collapsed. The first screen implementation still copied the tasks for dragging. Reusing the existing array here brought 10,000 unchanged rows from 1.52 ms in that prototype to 0.166 ms in the new run. One window retains about 1.3 MB at 1,000 roots and 12 MB at 10,000. A fresh outline agreed on 9,600 randomized reads. Reproduce the invalidation checks with `DAYLINE_LARGE_ACCOUNT=1 swift test --package-path Packages/OpenTodoKit --filter InboxOutlineTests`.

### Mac project rows

For 40 rows at the top of a 10,000-task project with one heading, filtering the heading and checking both movement directions took 291 ms of CPU time. The cached order took 5.6 ms to prepare and 0.04 ms to look up all 40 rows. At 1,000 tasks the corresponding times were 27 ms, 0.5 ms and 0.04 ms. Permission checks remain live. Closed tasks still use the full move plan. See `HeadingOrderTests`. The timing excludes SwiftUI layout and drawing.

### Spotlight

SQLite used to walk tasks in ID order, even when nearly all were completed. The query now scans the existing open-task index and sorts the results into the original order. In 13 paired SQLCipher runs at 50,000 tasks with 9,911 open, median CPU fell from 88.6 to 30.8 ms and scan steps from 49,999 to 9,910. At 30,000 with 617 open, CPU fell from 39.2 to 1.9 ms. At 1,000 with 947 open, CPU rose from 0.93 to 1.32 ms. These are SQL times before Swift decoding. The 12,000-task encrypted fixture with 3,950 open fell from 66.2 to 28.7 ms. Use `DAYLINE_SPOTLIGHT_TIMING=1 swift test --package-path Packages/OpenTodoKit --filter SpotlightQueryTests`.

## Network and failure behavior

The release harness used URLSession, SQLite and a loopback HTTP server. The first run with 50,000 operations and an added 50 ms per request took 15.2 s. A queue of 5,000 new tasks (60,000 operations) took 28.0 s at that delay. At 200 ms per request, 1,000 tasks took 12.5–13.5 s. This includes the account check before each exchange. Retain the check because a server can have changed its encryption state. A stalled request delayed the next attempt to 30.3 s despite a manual refresh or path change after 2 s. Transport resets, a stalled connection, and a device with no network are different cases.

A connection reset looked like a disconnected device even when the network path stayed up. Sync now uses its bounded timeout backoff specifically for dropped connections. The visible status and the account checks remain unchanged.

| Edit to confirmation, median | Trials per version | Before | After |
| --- | ---: | ---: | ---: |
| Reset with ordinary polling | 5 | 28.6 s | 1.1 s |
| Reset with surviving live stream | 3 | 298.9 s | 1.2 s |
| Reset with 1.5 s delay per request | 3 | 25.9 s | 8.7 s |
| Same delay with surviving live stream | 3 | 298.4 s | 8.5 s |
| Three consecutive lost uploads | 3 | 88.7 s | 6.2 s |
| Lost reply after server applied edit | 3 | 28.8 s | 1.2 s |

In the lost-reply case the server recognized all 12 operation IDs and applied each exactly once. A persistent reset costs up to five extra scheduled attempts. Over 100 s the server saw 17 requests instead of 2 with live updates, and 27 instead of 12 with ordinary polling. URLSession can send a dropped GET three times. A connection refused for three seconds still took 28.5 s in one trial per build. HTTP/2 could drop the live stream as well. The trial used loopback HTTP, with no TLS, device suspension or encrypted sync account. See `DroppedConnectionTests`.

## Interface

The SE visual audits reported 10 possible issues on Quick Add, 8 on task detail and 5 on Today. These tests run in reporting mode. The Inbox audit recorded no unexpected issues. The reported counts include contrast and potential clipping at larger Dynamic Type sizes. They need visual confirmation before classification.

Priority and Deadline both used an outline flag in Quick Add when priority was unset. Saved deadlines used a checkered flag. Quick Add now uses the saved-row symbol and exposes the same VoiceOver clear action as on the other chips. Keep Liquid Glass on the sheet, bars and primary actions. The task content and chips need predictable contrast.

The regular-width footer was 8 pt out of alignment in existing screenshots. The Watch remove-date glyph measured 14 pt at the default size. A glyph cannot establish the hit rectangle. Check the actual target and scroll behavior on a small watch before changing it.

### Changes checked on Apple platforms

- Six functional tests passed with the integrated interface changes on the iPhone SE simulator. A screenshot with the keyboard open showed an outline flag for priority and a checkered flag for the deadline. The separate Inbox scroll test averaged 2.583 s across five samples (relative SD 0.42%) after a first interrupted run that stalled waiting for idle. Today and Inbox are different screens. No frame-rate change can be inferred from these gestures.
- The Mac View menu now lists all nine fixed destinations, up from four, with Assigned to Me present when relevant. Projects has the same ⌘5 shortcut as iPad. In an offscreen Mac window, ⌘F, “milk”, Return, ↓, Space used to type a space in the field. It now completes the highlighted task, also with a slow store. Without matches the user can keep typing. The command tests passed in 15 cases. The three new UI tests were type-checked only. Real menu interaction needs a Mac UI run. Down Arrow still does not select a row in Filters & Labels, Reporting or Trash.
- On iPhone 17 simulator references (iOS 27.0), comment placeholder contrast went from 1.78 to 21 in light mode and 2.30 to 21 in dark mode. The server address went from 1.76 to 21 and 2.56 to 17. The shared-project header symbol went from 1.74 to 6.45 and 2.24 to 10.63. All ratios are relative to 1. The affected 19 screen tests passed in English and German, along with 385 design-system tests. The new references include minor system rendering differences in the toolbar at AX5. Check the place and repeat editors separately.
- The design review found no measured reason to add more glass to content. Follow Apple's [materials](https://developer.apple.com/design/human-interface-guidelines/materials) and [typography](https://developer.apple.com/design/human-interface-guidelines/typography) guidance. The iPad footer, Watch target, editable deadline flow and remaining Mac commands are follow-ups. No overall UX multiplier was measured.

## Background work

With 30 projects and 1,000 open tasks the widget publisher ran 366 SQL statements for one invisible edit, and no WidgetKit reload. At 150 projects and 5,000 open tasks the cost was about 1,560 statements and 61–71 ms CPU. The 10 s idle sample with widget, Watch and Spotlight observers open ran zero statements. These are publisher costs with synthetic sinks. No device energy measurement was taken.

At startup the publisher read twice (782 statements, 370 for one publish). There is a correctness trap here. The first read finishes before observers subscribe. Discarding every observer's first value could lose a change between those two points. Reproduce that race before changing publication. The 60 s delay already coalesces updates without a list widget.

## Additional checks

- The opt-in large-account Swift tests on the branch after the vocabulary change (`489c9d9a4`) passed all three tests. In Debug the offline flush sent 10,000 operations in 20 uploads, taking 14.0 s on the busy host. The history test seeded 35,000 completed tasks. Use `DAYLINE_LARGE_ACCOUNT=1 swift test --package-path Packages/OpenTodoKit --filter LargeAccountPerformanceTests`.
- The baseline simulator inspection was limited to the small phone layout. For on-device comparison capture the same account on a physical older phone in Release with Instruments, including scroll hitch duration and SwiftUI view updates. Keep the hardware, thermal state, fixture, software keyboard and text size fixed across runs.

## Integration record

- Quick Add vocabulary loading landed in `489c9d9a4`. Inbox reuse spans `bb9f4dbe5` and `0912f7149`. Mac heading order is in `c9318a510`, Spotlight in `19b3c0f01` and connection recovery in `be1abf63e` with Linux imports in `886a5fb8f`.
- Mac navigation landed in `8ad5ca8db`, prompt and symbol contrast in `ac522c6f5` and the distinct deadline chip in `e3fff38f4`.
- After integrating [iPhone push](push-relay.md), 498 package tests passed across 69 suites selected by `Reminder|BackgroundRefresh|DroppedConnection|HelpGuide`. The Mac target passed a type check of 272 source files. Three final iPhone SE simulator UI tests passed for the deadline and priority chips, initial notification settings and the explanation before location permission.
