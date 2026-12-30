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

At startup the publisher used to read twice. It now subscribes before the first read and consumes the initial values of the project, workspace and filter streams before reading the lists. Changes during that read stay buffered. The task, section and day signals have no initial value. Moving a section alone must update the widget even if no task or project changed.

The startup change alone reduced SQL statements in the first seven seconds without edits from 792 to 420 at 30 projects and from 3,189 to 1,626 at 150. A separate simulated exit before the 60 s idle delay saved a read of 370 and 1,567 statements respectively. These are single samples with the original project reader. With a real pending change, leaving the foreground still flushes the lists and now also flushes Today.

### Reading the projects together

The SQLite reader now gets the selected projects' tasks, sync states and sections in one read transaction. The per-project reader remains the fallback. In alternating, optimized runs on synthetic accounts, the two readers produced the following medians over 20 reads each. The figures include the other queries for the lists, exclude file publication and do not measure WidgetKit.

| Projects | Open tasks | SQL statements before → after | CPU before → after |
|---:|---:|---:|---:|
| 30 | 1,000 | 362 → 68 | 11.8 → 5.0 ms |
| 150 | 5,000 | 1,562 → 68 | 45.8 → 17.9 ms |
| 400 | 2,000 | 4,011 → 68 | 105.7 → 15.6 ms |
| 500 | 20,000 | 5,057 → 68 | 195.8 → 63.1 ms |

This removes per-project query overhead. Decoding still scales with open tasks, including those outside the widget preview. The launch and read experiments overlap and their savings cannot be added.

With both changes together, one seven-second startup probe per account counted 126, 127 and 130 statements for 30, 150 and 400 projects. An immediate exit with no edits ran zero statements in all three cases. After a note edit outside the row preview, exiting still flushed the pending work. This check used the integrated Debug modules at `617b5911f`, so compare statement counts only.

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

## Third pass on b597646e5

The launch and batch measurements above cover two parts of the list widget refresh. The following comparisons use synthetic tasks and accounts. They exercise the app and widget code on the Mac. They do not measure WidgetKit scheduling, energy use or a physical phone.

| Scenario | Before | With the change |
|---|---|---|
| Moving a section locally or by sync, with no task or project change | All four combinations of source and store still showed the old order after 5 s | All four showed the new order |
| Check, undo and check again across equal timestamps or clock corrections, including controls | 18 of 32 sequences ended in the wrong state | 0 of 32 |
| An evening task overdue only by its deadline reaches its planned day | 9 differences across the Watch, complication and widget probes | 0 differences |
| Terminate during a write, then sign out | 17 temporary files with titles remained | All 15 temporary files in the second run were removed |

A widget timeline now orders each group by date and time after the account day turns. In 76,000 comparisons over 11 time zones, remaining differences from a fresh snapshot were ties. The file does not carry the app's position for breaking ties. A snapshot from an older app may also lack the evening flag of an overdue task. When Today's content stays the same across the day boundary, the next publication still refreshes the date.

A stream cancelled by the system while live updates were active previously stayed marked connected without reconnecting. The synthetic cancellation now returns to the 30-second poll and reconnects after one second. Reconnecting clears the stream cursor so a restored server can resume from lower values. An extreme Retry-After value that used to crash the process is capped at five minutes for this stream.

### When the widget folder cannot be read

In three separate probes a directory temporarily replaced the Today file, the record of withheld accounts or the record of retired accounts. Before the change the publisher waited indefinitely for a new Today write, even when the file had become readable again. In all three cases it now keeps the lists private while the read fails and publishes once the file is restored. The probe flushed the pending request directly. For a visible list the first two requested delays were 2 and 2 seconds in the initial fix, then 2 and 60 seconds with the slower retry for persistent errors. An unreadable retirement record also leaves queued commands alone.

### Task entry and navigation

Confirming the day Quick Add recognized now makes that day a manual choice. A late server answer cannot replace it. A picker callback during a save leaves the draft alone, while typing can still start a new draft. On the iPhone 17 simulator the test picked Tomorrow, removed the deadline, typed a new one and checked that the keyboard stayed available without reopening the picker.

The Mac Filters & Labels page now supports selecting a row with the arrow keys, opening it with Return and going back to the same selection. An offscreen MacShell probe using fixture data kept keyboard focus during 120 of 120 transitions between the page and its task list. Entering a page from the View menu is a separate focus transition.

With a single deferred focus change, the window could ask for a new list before it existed, or take the keyboard back from a search field. The first retry prototype passed 36 list changes but still lost two of four immediate Find commands. The integrated version checks the window's first responder and cancels outstanding requests when the user moves to a field. In a separate offscreen MacShell probe using fixture data, the results were as follows.

| Keyboard destination | Previous | With per-window handover |
|---|---:|---:|
| List after a View command | 11 of 12 | 20 of 20 |
| Search with immediate ⌘F | 5 of 15 | 15 of 15 |
| Direct click in Search after a View command | Unmeasured | 60 of 60 |
| Search after closing the inspector | 1 of 8 | 4 of 4 |
| List after opening Quick Add and pressing Escape | 6 of 8 | 6 of 6 |

The samples are small and the Mac was busy. The probe did not exercise a notification opening a task, the notification bell or returning from Customize Sidebar. A click on empty sidebar space or the already-selected row may leave no focus change to observe.

### Controls and legibility

In the German light appearance at default text size, removing the duplicate labels in the location reminder form made all five distances visible without scrolling. The location reminder menu and the section editor actions now reserve at least 44 by 44 pt on iOS. The first version grew each section row to 74 pt. Reducing the vertical insets at standard text sizes brought the row back to 52 pt. Both versions opened Rename at x = 289 and the Delete confirmation at x = 297 in a temporary 402 pt wide iPhone 17 simulator test. The accessibility-size layout keeps the original insets.

The iPhone 17 simulator on iOS 27.0 passed 74 screen comparisons per language in German and English. The final density change passed all six section variants separately, including the unchanged largest text cases. The seven UI flows included the temporary tap probe, project sections, a location reminder, sign-in after sign-out, the Completed footer and two deadline flows. The probe and the section count test also passed with the compact spacing. A separate 37 app tests passed in ten suites.

The full Debug package run on `830c2bf57` covered 11 bundles, 889 suites and 7,685 tests including 18 skips. The skipped tests require separately enabled timings, upstream vectors, disposable servers or a real keychain. This run preceded the final widget queue, publication, deadline and evening changes.

After those changes the three affected package targets ran again against the integrated sources. Watch Bridge, Extension Bridge and Features reported 4,298 tests in 499 suites, with 4,295 passing and three server tests skipped. This count overlaps the earlier run. The Mac app type check covered 272 source files.

The full Mac app test target passed 484 tests on `617b5911f`, including the five cases that failed in the smaller test harness on both revisions.

### Widget typography and layout costs

A medium widget at accessibility text sizes could show just the heading and count. The first open task now fits on the large-text test screen. In a small widget, a second line for a title must never displace another task. An expired list no longer reports zero tasks when the count is unknown. A separate 160 × 60 pt Lock Screen probe at accessibility size 2 measured 113 pt for the old content and 28.7 pt for the compact date fallback. The fallback keeps the data age visible when a task and heading cannot fit. These are measurements of the views with test data, outside the system's widget host.

Extra layout candidates cost CPU. In a standalone small-widget scene the first design iteration took 16.0 ms instead of 6.0 ms at default size and 43.9 ms instead of 12.7 ms at the largest accessibility size. After that measurement, the current Today header was moved out of the repeated layouts and the small widget stopped trying two-line titles above accessibility size 2.

A separate iPhone 17 simulator probe used 24 tasks and counted drawn rows. It measured median process CPU over 15 draws after three warm-ups. In German, the first iteration took 23.2 ms at the standard size and 40.9 ms at the largest size. With the changes the corresponding samples ranged from 16.7 to 18.4 ms and from 12.5 to 25.1 ms. The small widget kept three rows at the standard size and only the header at the largest. Load varied. These two experiments use different scenes, so there is no final speedup claim against the original small widget.

The full-colour widget uses Iris even if the app uses another accent. Screen and layout tests do not establish the appearance of a tinted Home Screen, privacy redaction or behaviour on physical hardware.

Before the accessibility follow-up, the iPhone 17 simulator’s English and German widget suites each passed all 15 tests, including 17 image comparisons per language. The nine text size and row spacing cases together took 367 seconds in English and 380 seconds in German. The local run did not use the CI timeout flags. The large text Lock Screen check uses a fixed frame. It verifies the measured height, with a separate rendered comparison for the date.

### Mac integration

A first full run with the new list handover passed 500 of 501 tests. One filter test timed out waiting for a table. Its helper did not identify which table, and the standalone page still assigned focus once at startup. The test now uses the app's window handover at entry and ends it when it sees the first focused table, before pressing any keys. Return and Back then issue their own requests. Failure reports now include the calling line. The final implementation also withdraws an outstanding request when AppKit reports a move to a text field before SwiftUI acts.

The next full run passed all 503 tests. Repeating the three filter tests eight times then exposed one lost keyboard on Return. Sharing the window's retry logic alone still missed four changes in the following run. In a separate trace, AppKit already had the keyboard in the table while SwiftUI reported no focus on 2 of 136 changes. Both failed. The other 134 succeeded.

Filters now check the window's actual table when SwiftUI has no focus value and keep the window's bounded handover through a page change. A named sidebar destination and an active text editor take precedence. A new test covers these cases. With tracing removed, the three keyboard tests passed 8 and then 24 iterations, including 544 page changes in total. The tests used real SwiftUI views in offscreen windows with synthetic data.

Another full run passed 503 of 504 tests. Clicking a field during a list change sometimes left the window itself with the keyboard. In a separate set of 64 simulated clicks, three missed. In a trace, a redundant request could clear focus despite the field having accepted the click. A pending SwiftUI write could also reach the list after the field took the keyboard.

The window now withdraws only requests that actually changed the focus binding. If a pending request still reaches the list, the field can regain focus only within 300 ms, in the same key window, with the same event timestamp, table and request generation, and without an intervening sheet. This check is triggered by a focus change and does not poll. In two runs of the offscreen window test, all 64 and then all 128 simulated clicks kept the field focused. This is a timing sample, and the test uses AppKit first-responder changes while the window stays offscreen.

Both focus suites passed twice with the final code, covering 25 tests. The new regression test uses a hosted SwiftUI list. The original empty AppKit table in the test did not accept first-responder status, so the test now verifies that the field and the table actually receive the keyboard before checking recovery. A second case verifies that a newer request wins.

The final Mac app run on the sources of `4018dc803` passed 506 tests in 90 suites with zero skips. The log still contains 114 SwiftUI diagnostics about multiple ReceiverData updates per frame and 36 AppKit constraint warnings involving the toolbar title. The earlier run on `617b5911f` logged 120 and 36 respectively. The tests did not establish a visible failure from these warnings. The repository lint finished with zero rule findings and 2,443 advisory line-layout findings.

### Accessibility follow-up

At the largest text size, an encrypted small widget can fall back to a lock and the count. A medium widget can show a shorter localized date when the full timestamp would disappear. Large widgets omit the additional-task footer when privacy bars and accessibility text would overlap. The new English and German simulator checks compare renders with two different dates and verify that changing hidden counts or the undisplayed completion state does not change a redacted image.

Verify the tinted and redacted widgets on a physical Home Screen. The simulator checks do not establish device behaviour or CI timing.
