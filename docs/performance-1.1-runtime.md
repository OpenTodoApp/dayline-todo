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

The regular-width footer was 8 pt out of alignment in existing screenshots. The Watch remove-date glyph measured 14 pt at the default size. A glyph cannot establish the hit rectangle. The second pass below measures the interactive area and checks scrolling on a small watch.

### Changes checked on Apple platforms

- Six functional tests passed with the integrated interface changes on the iPhone SE simulator. A screenshot with the keyboard open showed an outline flag for priority and a checkered flag for the deadline. The separate Inbox scroll test averaged 2.583 s across five samples (relative SD 0.42%) after a first interrupted run that stalled waiting for idle. Today and Inbox are different screens. No frame-rate change can be inferred from these gestures.
- The Mac View menu now lists all nine fixed destinations, up from four, with Assigned to Me present when relevant. Projects has the same ⌘5 shortcut as iPad. In an offscreen Mac window, ⌘F, “milk”, Return, ↓, Space used to type a space in the field. It now completes the highlighted task, also with a slow store. Without matches the user can keep typing. The command tests passed in 15 cases. The three new UI tests were type-checked only. Real menu interaction needs a Mac UI run. Down Arrow still does not select a row in Filters & Labels, Reporting or Trash.
- On iPhone 17 simulator references (iOS 27.0), comment placeholder contrast went from 1.78 to 21 in light mode and 2.30 to 21 in dark mode. The server address went from 1.76 to 21 and 2.56 to 17. The shared-project header symbol went from 1.74 to 6.45 and 2.24 to 10.63. All ratios are relative to 1. The affected 19 screen tests passed in English and German, along with 385 design-system tests. The new references include minor system rendering differences in the toolbar at AX5. See the second pass for the location and repeat editors.
- The design review found no measured reason to add more glass to content. Follow Apple's [materials](https://developer.apple.com/design/human-interface-guidelines/materials) and [typography](https://developer.apple.com/design/human-interface-guidelines/typography) guidance. The next pass investigated the iPad footer, Watch target and deadline editor. Timeline, Plan Today, Show tasks assigned to others, Move All to Today and Reschedule All still lack dedicated Mac menu commands. No overall UX multiplier was measured.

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

## Second pass on fd18713cb

### Day timeline and row text

The optimized timeline probe ran both planners in the same process. It measured median CPU time. The planner converts a task's time once and sorts indices instead of copying whole blocks during the sort. It agreed with the original on 20,000 random days in nine time zones, including clock changes and skipped days.

| Input | Before | After |
| --- | ---: | ---: |
| 20 timed tasks | 0.20 ms | 0.06 ms |
| 100 tasks, one third timed | 0.51 ms | 0.13 ms |
| 100 timed tasks | 1.38 ms | 0.28 ms |
| 100 timed tasks, other time zone | 1.54 ms | 0.44 ms |
| 10,000 timed tasks | 174 ms | 35 ms |
| 10,000 tasks at the same time | 192 ms | 92 ms |

The row presentation now derives both Voice Control names from one split. The completion circle looks up the tint directly. Previously it also formatted two unused strings for a priority. With roughly 45 ASCII characters, the fastest of 11 rounds of 1,000 titles per build took 15.2 to 6.0 µs per plain row and 47.5 to 21.4 µs for priority 1. A German plain row went from 19.4 to 7.2 µs and a Japanese one from 9.3 to 3.8 µs. A second timing pass was incomplete. These are isolated CPU costs. The fastest round is a lower bound under load.

The Voice Control names agreed on 600,000 randomized titles. In a separate set deliberately seeded with loose combining marks, 10,063 of 600,000 short names changed. When a mark follows a line break, the short name now follows the word boundaries of the original title. The full spoken title was unchanged.

### Editing a deadline

On the third-generation SE simulator running iOS 27.2, tapping the recognised deadline in “Report by jan 21” used to leave the editor as it was. The new test failed at the missing Tomorrow button. The same tap now opens the task detail date picker. Choosing Tomorrow keeps the plan on Today and leaves “Report” in the title field, with the keyboard back. Tapping the × still keeps the original words. The change only applies to an existing deadline. See `QuickAddTests.testChangeDeadlineWithoutLeavingQuickAdd` and `QuickAddRecognitionTests`.

The light-mode SE capture with the keyboard up showed approximate ratios of 13.0, 11.2, 11.7 and 12.4 to 1 for the text of Today, Priority, Repeat and Ramble. This compares the tenth darkest sRGB pixel with the median background in each text area, excluding the icon. It does not settle the earlier audit warnings for other backgrounds, symbols, transition frames or larger type.

### Inbox actions

The outline cache above saves repeated tree walks. A different cost remained in computing whether VoiceOver should offer Move Up and Move Down. A SwiftUI list of simplified text rows ran 76 full move plans per layout pass, including after a single edit. The Inbox now prepares its manual order once on the first read after a change. Like the Mac project list, it consults current permissions on each row and computes the full plan when actually moving a task.

| Median CPU time for one edit in a Mac SwiftUI harness | 1,000 tasks | 10,000 tasks |
| --- | ---: | ---: |
| Phone call site, before | 41 ms | 260 ms |
| Phone call site, after | 14 ms | 30 ms |
| Mac call site, before | 46 ms | 249 ms |
| Mac call site, after | 14 ms | 32 ms |

For 40 rows at 10,000 tasks, the eligibility checks alone went from 191–266 ms to 0.03–0.05 ms plus 4.7 ms to prepare a changed order. At 1,000 tasks, preparation cost 0.56 ms. The quick answers agreed with the original plans in 80,028 randomized comparisons. Both call sites were timed on the Mac, with simplified dependencies. The figures cannot predict device scrolling. Do not add these savings to the earlier outline timing.

### Manual project order on iPhone and iPad

The same simplified SwiftUI list on a Mac exercised the phone's project row code. Around 38 visible rows planned 76 moves per pass. Sharing the plan alone made a five-section project with 10,000 tasks slower in an intermediate trial (about 320 to 600 ms). Each row still held a task array, so SwiftUI could compare thousands of tasks per row. Rows now share an immutable order object, retained for each unchanged heading. The code still checks permissions per row. It builds the full move plan on demand. A task in a deleted section still moves with the other tasks under No Section on iPhone and iPad.

| Manual order, one edit to layout | Edit location | Median CPU before | Median CPU after |
| --- | --- | ---: | ---: |
| 100 tasks | Near end | 23 ms | 10 ms |
| 1,000 tasks | Near end | 147 ms | 16 ms |
| 1,000 tasks, five sections | Near end | 43 ms | 15 ms |
| 10,000 tasks | Top | 256 ms | 43 ms |
| 10,000 tasks | Near end | 1,360 ms | 58 ms |
| 10,000 tasks, five sections | Top | 325 ms | 49 ms |
| 10,000 tasks, five sections | Near end | 347 ms | 47 ms |

These are measurements of plain text rows on a busy Mac. Position matters because an array comparison can exit at the first difference. There were zero speculative move plans after the change. Preparing a 10,000-task order took about 6 ms. Looking up destinations for Move To still took about 10 ms per 40 rows at that size.

A separate check found that retaining unchanged orders scanned the layout once per cached section. The cache refresh now visits each section once, looking up its old order by ID. An optimized Swift microbenchmark used UUID strings, one row per section, all sections cached and the last row removed. In 15 alternating rounds the median CPU cost at 1,000 sections fell from 3.03 ms to 0.21 ms, and at 500 from 0.75 ms to 0.10 ms. At 50 both took about 0.011 ms. At five it rose from 0.40 to 0.83 microseconds. The retained dictionaries were equal in all four cases. This isolates the comparison loop using simplified rows. The table above predates this follow-up.

### Mac toolbar

Offscreen MacShell captures of Today without a shared project showed one 117 pt glass group. The system spacer now separates Timeline and Plan Today (78 pt together) from the inspector (36 pt) by 8 pt. The same separation was visible at 600 pt. At 480 pt these controls still go into the overflow menu. The shared-project case was already separated. The capture forced an active window and loaded the sidebar and bell symbols from the app SVGs on both versions.

### iPad sidebar

The regular-width sidebar footer had two 12 pt insets. Completed, Trash and Help now use the same 16 pt insets as the list. In the landscape snapshot the icons moved from x = 29.5 to 37.5 pt and the titles from 61.5 to 69.5 pt, aligned with the rows above. The selected background moved from 12–276 to 16–272 pt. Compact layouts and accessibility sizes keep the icon bar.

The isolated comparison passed 70 regular-width cases across English and German both before and after the change. Of those references, 28 changed. The new references also capture small pre-existing differences in the Labels count and the Today text within the snapshot tolerance. The selected footer and largest standard text size were checked separately with temporary tests. Footer row spacing remains 46 pt versus 44 pt for list rows.

### Legibility and Watch taps

Two more empty fields, location search and custom repeat, now use the same readable prompt style as the rest of the app. In paired light-mode captures on the SE simulator, the prompt text in each field went from approximately 1.72:1 to 21:1 using the pixel method above. These estimates concern the glyphs inside the selected text areas only.

The Watch date removal button keeps its visible glyph, with a larger interactive frame. In a German 40 mm Simulator harness using the production capture view, the default frame grew from 14.5 to 44 pt on each side. Tapping around it found a usable area of roughly 21 × 21 pt before and 49 × 51 pt after. At AX3 the frame grew from 20 to 44 pt without a layout change. At the default size the Add button moved down 6 pt. Taps along its upper edge still activated Add on both sizes tested (40 and 46 mm). At AX3 the full German Add label was readable after scrolling. The harness counted actions and did not verify the resulting task. No physical Watch or VoiceOver session was involved.

### Cross-checks

The broader Debug run on `6b8c3996d` with `DAYLINE_LARGE_ACCOUNT=1` passed 720 tests across nine test bundles. Two opt-in timing tests were skipped and then passed separately. The Dutch Quick Add probe took 15.51 ms on first use and 0.117 ms on subsequent reads (median), with no Dutch baseline in this run.

The package's Spotlight probe compared both queries on the same fixtures, alternating order across 21 rounds. Times are median process CPU in milliseconds. This is a separate dataset from the SQLCipher comparison above. The last column also reads the Swift values and has no before measurement.

| Tasks | Open | All-task scan | Open index | Open index with decoding |
| ---: | ---: | ---: | ---: | ---: |
| 1,000 | 40% | 0.54 | 0.50 | 0.96 |
| 1,000 | 95% | 0.94 | 1.11 | 2.44 |
| 12,000 | 33% | 6.24 | 5.06 | 9.10 |
| 12,000 | 90% | 11.81 | 14.15 | 28.76 |
| 50,000 | 20% | 72.27 | 18.29 | 28.82 |
| 30,000 | 2% | 31.55 | 1.18 | 1.81 |

The open index consistently helps with a long history. Both comparisons also show a cost for sorting when almost all tasks are open. At 12,000 tasks and 90% open, the extra CPU in this run was 2.34 ms. No account-size heuristic was added.

On the SE simulator the deadline flow passed along with separate tests for the two flag symbols, largest text, a German project hint at largest text size, German accessibility labels and the compact sheet with the keyboard open. Three further tests passed for the Inbox menu, undo, and dragging. The Mac app type check covered 272 files.

An additional temporary version of the deadline flow ran at the largest accessibility text size on the SE with the keyboard open. After scrolling the draft to the deadline, the test opened the picker, selected Tomorrow and verified the new deadline, unchanged due day, clean title and return of the keyboard. At this size the full date can require scrolling again after the keyboard returns.

The project scroll test on the same SE simulator averaged 2.570 s before the project row changes (relative standard deviation 0.270%) and 2.580 s afterwards (0.744%), five samples each. The 10 ms difference is smaller than the standard deviation of the second run. The metric measures dragging and deceleration. It gives no evidence of a scrolling speedup or a change in missed frames.

The integrated SE test build passed all seven selected tests. They covered moving and undoing in Inbox, Upcoming and a project, the available actions after undo on the first row, opening the section menu, switching to priority order, section counts and the scroll measurement. The project move test also passed before the optimization. Its purpose is to protect behavior during the change.

After the project order changes, 188 focused package tests passed across 21 suites with `DAYLINE_LARGE_ACCOUNT=1`. This selection overlaps the earlier run and should not be added to it. The Mac app type check passed for 272 files. The final lint reported no rule findings and 2,444 advisory line-layout findings across the repository. The seven SE tests predate the separate iPad footer integration. No full Apple matrix or physical-device performance run was made in this pass.
