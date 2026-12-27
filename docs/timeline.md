# Timeline

Issue [#68](https://github.com/OpenTodoApp/dayline-todo/issues/68). Today can be shown on the hours of
the day instead of as a list: tasks with a time and calendar events as blocks, the free time between
them, and the tasks without a time above. The list stays the default and works as before.

## Where it is

- iPhone and iPad: Today › "…" › List or Timeline
- Mac: Today's toolbar › Timeline

The choice stays on the device. While Today is empty, loading or unavailable, both look the same.

## The day

- The hours go from the account's day start to midnight. If a task is due today before the day start,
  they begin at 00:00. A due date can only name a time on today's date, so the hours after midnight are
  not part of the day, even with a later day start.
- **With a time:** every task of Today that is due today at a time, and every timed event of the
  calendars chosen in Settings › Today & Upcoming › Calendar Events. The timeline has no calendar access
  or selection of its own. A time in another zone is shown at the local time.
- **Without a Time:** all other tasks of Today, in the list's order. These are due today all day,
  overdue, or listed for their deadline or start date. All-day events are shown there too.
- A block is as long as the task's duration. Without one it is drawn with 30 minutes, which are never
  saved. A block shorter than 20 minutes is drawn with 20 so that its title can be read.
- Blocks at the same time are side by side.
- **Free time** starts at the next five-minute mark after now and lasts at least 15 minutes. All tasks
  and timed events count as busy, including the ones a filter leaves out. An event that lasts the whole
  day by its times fills it; an all-day event does not.
- The page opens with the full hour before the current one at the top, so that what is going on is in view.
  In the evening the day ends before that hour is at the top, and the page opens at its end. When an
  iPhone or iPad is turned, its window resized, or the header above the hours grows, a page that is
  still at its end goes to the hour again. The user's own place in the day, the passing time, a sync
  and the keyboard don't move it. When the header gets smaller, as after Dismiss, the page keeps its place
  too, but goes back to its end if the window would be empty below the day.

## Changing a task

A move sets the due date to today at the new time. A resize sets the duration. Both keep to quarter
hours. A move also snaps to the start of free time, a resize to the start of what comes next.

| | iPhone and iPad | Mac | VoiceOver |
|---|---|---|---|
| Move | Hold and drag to an hour or into free time | Drag, or ⌥↑ and ⌥↓ | Move Earlier, Move Later |
| Resize | Pull the handle at the lower edge | The same, or ⌥⇧↑ and ⌥⇧↓ | Make Longer, Make Shorter |
| Exact time and duration | Block's menu › Edit Time and Duration… | The same, or ⌥Return | Edit Time and Duration… |
| Put into free time | Tap the free time and choose a task | Click it and choose a task | The same button |
| Remove the time | Block's menu › Remove Time | The same | Remove Time |

Nothing needs a drag: the block's menu, its context menu and VoiceOver's actions have the same items.
The editor also lists today's free times and takes any duration from 1 to 10,080 minutes (seven days).

On the Mac ↑ and ↓ choose a task, Space completes it, Return edits its title and Esc clears the
selection, as in the lists.

Every change is one step in the window's undo ("Time changed" or "Duration changed"). It works offline.
A change that can't be stored is kept for Retry in the window's banner. Two quick steps wait for each
other, so a task moves twice.

### What stays

- A move writes only `due`, and what every new due date writes: it takes a task out of Someday or its
  time sector and moves its relative reminders. A resize writes only `estimate_minutes`. The editor
  writes only what the user changed in it, so another device's change to the other field stays.
- The deadline stays. The block and the editor show it. One exception is the rule for repeating tasks
  that holds everywhere in Dayline: when an **overdue repeating task** gets a time today, its deadline
  and start date move by the same number of days. The editor says so before saving.

### What can't be changed

- Tasks in a view-only project, and due dates this version can't write
- The duration of a repeating task with open occurrences. The server's own apps copy a new estimate to
  those, which Dayline doesn't do, so it refuses the change like a new title.
- Calendar events. A tap opens them in Calendar.

## Projects and workspaces

- Each block shows its project's name and colour, if there is room. VoiceOver always reads the project.
- **Show** filters by one project (without its subprojects) or by No Project. The other tasks with a
  time stay as "Busy" without a title, so free time is still right.
- The timeline shows what the window's Today lists, so it keeps to the current account and workspace.
  Tasks of another workspace are neither shown nor counted as busy. A change is only made to a task
  this Today lists, so an ID dragged in from another window is not enough.
- The filter belongs to the workspace it was chosen in and ends with the window. It is dropped when the
  project is archived or gone.

## Storage and sync

`TaskItem.estimateMinutes` is the server's `estimate_minutes`: a whole number from 1 to 10,080, or
`null` for none ([server contract](server-contract.md)).

- **Store:** migration `v21` adds the column `tasks.estimate_minutes`. It fills it from the values the
  sync engine had already kept and from changes still waiting to be sent, so nothing is downloaded
  again. Rows and other columns are not touched.
- **Sync:** a last-writer-wins field of its own. A change to another field never sends or clears it. A
  new task sends it only when it is set.
- **Malformed values:** a number out of range reads as no duration. A value that is not a whole number
  is skipped and reported in the sync diagnostics. In both cases the task and its other fields are kept
  and the server's value is not overwritten.
- **Out of range here:** a command with such a value is refused before anything is written
  (`UnsupportedWrite.invalidEstimate`).
- A task that is moved to another sharing scope or restored from the Trash keeps its duration.

## Encrypted accounts

`estimate_minutes` is metadata: it is stored readable on the server, as the time and the deadline are.

- In the user's own projects, moves and durations work as on any account.
- In a **shared project of an encrypted account**, setting or removing a duration requires
  confirmation. The prompt shows the duration, or None when removing it. Moving a shared
  series asks about the repeat rule and any resulting changes to the start and deadline.
  A move that would also change open occurrences is [refused](encrypted-shared-intent.md).
- A move is refused when it would have to move a reminder that can't be worked out there, as for every
  due date.

## Limits

- Only today. Upcoming has no timeline.
- Durations are set on the timeline only: not in the task detail, the inspector or Quick Add, which
  leaves "30m" in the title.
- [Plan Today](plan-today.md) still counts every task with the same time.
- The Mac has no menu bar command for the timeline.
- On the iPad's hardware keyboard the steps are only in the menus.
- Search on the Mac shows results as a list.

## Code

- `Packages/OpenTodoKit/Sources/OpenTodoFeatures/DayTimeline`: `DayTimelinePlanner` (pure rules) and
  `DayTimelineModel` (one window's day, filter and changes)
- `App/Shared/DayTimeline`: the views and `Timeline.xcstrings`
- `EstimateRows.swift` and `SQLiteSchema.swift` (`v21`) in OpenTodoPersistence, `TaskField` in
  OpenTodoSync
- Tests: `OpenTodoFeaturesTests/DayTimeline`, `EstimateCommandTests`, `EstimateWireTests`,
  `EstimateStoreTests`, `EstimateSyncTests` and `LiveEstimateTests`. `DayTimelineMenuTests` in
  OpenTodoTests keeps an open menu as it is while the minutes pass. `DayTimelineNoticeTests` and
  `DayTimelineTurnTests` check where the page opens and what it shows after a turn or Dismiss.
