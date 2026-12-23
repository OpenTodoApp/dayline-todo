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
- the time has passed or was taken, calendar access is gone, or the day or time zone changed
- the stored task can't be read

Closing the sheet during the check cancels it. A change that can't be stored is kept for Retry in the
window's banner, like any other change.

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
- The change is named like other moves to today in the undo banner.

## Code

- `Packages/OpenTodoKit/Sources/OpenTodoFeatures/TodayPlan`: `TodayPlanner` (pure rules) and
  `TodayPlanModel` (reading, checking, scheduling)
- `App/Shared/TodayPlan`: the sheet and `PlanToday.xcstrings`
- `Packages/OpenTodoKit/Tests/OpenTodoFeaturesTests/TodayPlan`: `TodayPlannerTests` and
  `TodayPlanModelTests`
