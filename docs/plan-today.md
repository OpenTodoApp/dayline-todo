# Plan Today

Issue [#45](https://github.com/OpenTodoApp/dayline-todo/issues/45). A small preview: it shows the free
time left today, the workload and up to three tasks to do next, and sets a time for **one** of them
after the user confirms.

It uses fixed rules on the device. There is no model request, so the plan is the same with, without or
with an unavailable Apple Intelligence.

## Where it is

- iPhone and iPad: Today › "…" › Plan Today…
- Mac: Today's toolbar › Plan Today…

It is not offered while Today is empty.

## Free time

The events come from the calendars the user chose in Settings › Today & Upcoming › Calendar Events
(`CalendarEventsModel`). Plan Today has no calendar access or selection of its own.

- The user sets the hours (09:00 to 18:00 at first; 00:00 as the end is midnight), the time per task
  (30 minutes at first) and whether all-day events are busy time (off at first, because birthdays and
  holidays are all-day events too). The switch only shows on days with all-day events. These settings
  stay on the device.
- Free time is what the hours leave from five minutes from now on, between the events and the tasks set
  for a time later today. Overlapping events count once.
- The suggested time is the first gap that holds a task, on a five-minute mark.
- Days follow the device's time zone and the account's day start. The hours stay on today's date.

Without calendar access, with calendar events off, or with no calendar chosen, it shows the workload
and the order of the tasks only, and offers the matching step to turn the calendars on. No free time is
guessed, and nothing can be scheduled.

## Suggestions

The suggestions are alternatives for the same next free time; the user picks one. Each shows its reason.
The order:

1. The deadline has passed or is today.
2. Overdue.
3. The rest of today.

In each group the higher priority goes first, then the older date, then the list's order.

These tasks are counted under Not Suggested instead:

- set for a time later today (they are busy time already)
- kept for This Evening
- repeating, because a new time would change the series
- in a view-only project, or with a date this client can't write

## Scheduling

Picking a task asks first. After Schedule, the app reads the calendars and the stored task again. If
everything still fits, the sheet closes and one command goes through the window's `UndoCoordinator` into
the account's repository, as with the When picker. It works offline, and one Undo takes it back.

Nothing is written, and the sheet says why, when:

- the task moved to another parent, workspace or project, changed its scheduling details or title,
  was completed or deleted, or can no longer be changed
- the task's ID belongs to another owner's task since a server restore ([below](#after-a-server-restore))
- the time has passed or was taken, calendar access is gone, or the day or time zone changed
- the stored task can't be read

Closing the sheet during the check cancels it. A change that can't be stored is kept for Retry in the
window's banner, like any other change.

### In an encrypted account

Shared projects aren't encrypted, so an encrypted account asks before it changes a task in one, the
account's own or somebody else's ([direct changes](encrypted-shared-intent.md#integration)). A time from
Plan Today gets the same question once the sheet has closed. It names the task, the project and the date
and time.

- **What it covers**: the new date with its time, and what a time clears on the task (Someday, the time
  sector, This Evening). A change that carries a plan's review and anything else is refused without
  asking.
- **What was reviewed** (`ScheduleReview`) is compared before the question and again in the transaction
  that writes. A task, project or owner that changed in between, also through a restore, writes and sends
  nothing.
- **Cancel** writes nothing and shows no error. Locking the account, signing out or switching accounts
  closes the question as if it was cancelled.
- **Retry and Undo** ask again. Undo of a time that was not sent yet is the exception: it is dropped on
  the device.

Tasks that aren't shared are scheduled without this question. For shared projects in an encrypted
account, [notifications](reminder-actions-1.1.md#before-and-after-the-unlock) omit Move to Tomorrow.
A request from an older notification identifies the reminder. It cannot use the approval for a time
picked in Plan Today.

### After a server restore

The sheet and its question can stay open while the server is restored (issue
[#81](https://github.com/OpenTodoApp/dayline-todo/issues/81)). Another owner's project can have the same
IDs then, with a task that looks the same. The earlier one was the account's own and is
[kept aside](shared-project-restore-warning.md#kept-aside), or it was
[somebody else's](shared-project-restore-warning.md#when-somebody-elses-project-has-another-owner).

- **The question** remembers which of the two tasks it was about (`ShownTask`). The other owner's task has
  a [mark](shared-project-restore-warning.md#changes-made-there-that-were-still-waiting), as on the Watch,
  in widgets and in notifications.
- **After Schedule**, the check compares this too. If the ID belongs to the other task now, the sheet says
  that the task has changed.
- **In the transaction that writes**, the repository compares it again (`ScheduleReview.shown`), because a
  restore can come after the check. The sheet is closed by then, so the window's banner says that the task
  changed in the meantime.
- **In an encrypted account** the restore can also come while the app asks about the shared project. The
  answer then counts for neither task.
- **A refusal** writes and sends nothing and offers no Undo. Retry of a time that couldn't be stored
  doesn't set it for the other task either, whichever of the two it was meant for.

A time picked after the restore is set for the task that has the ID then, also offline. A question from
before the restore still counts once the server confirms the account's own project.

## Privacy

`TodayPlanBusyTime` is all the planner gets from the calendars: the start and end of timed events, and
the number of all-day events. Titles, places, guests, calendar names and identifiers don't get past it.
Nothing about the events is sent, stored or logged. The one thing that syncs is the due time of the
task the user scheduled.

## Limits of the preview

- Every task counts with the same time. The durations set on the [timeline](timeline.md) are not used
  here yet.
- Only the start time is saved, not a duration, and no calendar event is made.
- Events marked as free, tentative or declined still block time: `CalendarEvent` doesn't carry that.
- The hours can't run past midnight.
- The free time is checked before the question about a shared project, not after it. The question shows the
  date and time, but an answer given late can set a time that has passed or was taken meanwhile. The same
  goes for Retry.
- The change is named like other moves to today in the undo banner.
- While the account's own project is kept aside, a question about the other owner's task is also
  refused after a further restore, even if the task is still the same. It has to be picked again.
- For somebody else's project the [limits](shared-project-restore-warning.md#limits) of that record apply.

## Code

- `Packages/OpenTodoKit/Sources/OpenTodoFeatures/TodayPlan`: `TodayPlanner` (pure rules) and
  `TodayPlanModel` (reading, checking, scheduling)
- `App/Shared/TodayPlan`: the sheet and `PlanToday.xcstrings`
- `Packages/OpenTodoKit/Tests/OpenTodoFeaturesTests/TodayPlan`: `TodayPlannerTests` and
  `TodayPlanModelTests`
- `Packages/OpenTodoKit/Tests/OpenTodoRepositoryTests/Live/LiveRestoreTodayPlanTests.swift`: a restore
  while the question is open, after the check and before the write, with a simulated server. A question
  about a task of somebody else's project was also tried on [disposable
  servers](1.1-verification.md#open-forms-and-open-tasks-in-the-combined-version-24-december-2026), the
  other cases were not. Nothing was tested in the running app or on a device. The cases of an encrypted
  account ran with the simulated server only.
- `Packages/OpenTodoKit/Tests/OpenTodoRepositoryTests/Live/LiveSharedPlannedTimeApprovalTests.swift`: what
  an encrypted account is asked about, and what is refused, without a restore
