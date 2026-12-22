# Reminder actions in 1.1

Refs [#44](https://github.com/OpenTodoApp/dayline-todo/issues/44). This covers the buttons of time reminders on iPhone, iPad and Mac. Location reminders keep Done and Dismiss.

## Buttons

| Notification | Buttons, in order |
| --- | --- |
| Task that can be completed | Complete, Snooze 1 Hour, Snooze 10 Min, Tomorrow Morning, Open |
| The same, and it can move to tomorrow | Complete, Snooze 1 Hour, Move to Tomorrow, Snooze 10 Min, Tomorrow Morning, Open |
| Task that can't be completed here | Snooze 1 Hour, Snooze 10 Min, Tomorrow Morning, Open |

Where the system has room for only two buttons it shows the first two. The app can't choose a different pair for the compact view.

## Three things that sound alike

| | Changes | Where | Unlock | Confirmation |
| --- | --- | --- | --- | --- |
| Snooze 10 Min, Snooze 1 Hour | When this notification shows again | This device | No | No |
| Tomorrow Morning | The same, at 09:00 on the next calendar day | This device | No | No |
| Move to Tomorrow | The task's due date | Every device, after sync | Yes | Yes, in the app |

Tomorrow Morning uses the calendar day. Move to Tomorrow uses the account's day: with a day start of 04:00, at 02:00 on Wednesday it still counts as Tuesday, and the task moves to Wednesday.

## Snoozes and switching accounts

Only the open account's notifications are scheduled. When you switch to another account that stays signed in on this device, the app removes the pending snoozes of the account that closes and remembers them: the task and reminder IDs, the reminder's time and the snoozed time, without the title or project. While the account is closed, its snoozes don't show.

When the account opens again, a snooze is scheduled at its original time if that time is still ahead and the reminder still belongs to the same open task and fires at the same time. The title, project and buttons are read again from the account's data. A snooze that no longer fits is dropped without a notification.

### After a restart

Remembered snoozes survive a restart of the app. They are in `Notifications/held-snoozes.json` in the account's own data folder, next to its database: readable only after the first unlock on iPhone and iPad, not part of backups, and never sent to the server. The file is written before the notifications are removed and deleted once the snoozes are scheduled again. A damaged file counts as empty.

A pending snooze of the open account goes the same way: a launch removes all reminder notifications, so it is remembered first and scheduled again after the check above.

| Event | Remembered snoozes |
| --- | --- |
| The snoozed time passes | Dropped at the next launch, switch, background refresh or return to the app |
| Reminders are turned off in Dayline | All accounts' are deleted, also those not opened since the restart |
| Notifications are turned off in the system Settings | Kept until their time passes, scheduled again if allowed before |
| The account signs out | Its file is deleted at once, then its data folder |
| The account becomes encrypted | Deleted. Accounts that open encrypted schedule no notifications and never get a file |
| The account list can't be read at launch | Left as they are |

Fixture data has no account folder, so nothing is written for it.

## When Move to Tomorrow is offered

All of these must hold:

- The task is open, does not repeat and is not an occurrence of a repeating task.
- It is due today or earlier. A later due date would move closer.
- The user may write in its project.
- The reminder is relative to the due date, so it moves along and fires again tomorrow. Fixed-time and deadline reminders would stay where they are, so they don't offer it.
- A due time in another time zone uses a zone this device knows.

The buttons are chosen when the notification is scheduled, so the rules are checked again when the button is used.

## From the button to the change

1. The device unlocks and the app opens. Nothing has been written.
2. The app checks that the account that scheduled the notification is open and that the reminder still fires at the notification's time. If the move no longer fits, the task opens instead.
3. The window in front asks, with the task's title and the new due date. The question waits while Settings, Quick Add or another tracked sheet is open. The title appears only inside the app, never on the button.
4. On confirmation the app reads the task again. If its due date, title, project, reminder or the account's tomorrow has changed, nothing is written and the app says so.
5. The change goes through the same command as Tomorrow in the When picker. It keeps the time and time zone, works offline and has the usual Undo.
6. The task's delivered reminders and pending snoozes are removed. Undo restores the due date but not those notifications.

Each question can be confirmed once. Locking an encrypted account, signing out or switching accounts drops it.

## Time Sensitive notifications

Dayline does not mark reminders as Time Sensitive, and this change adds no entitlement or interruption level. Reminders follow the user's Focus and notification summary. Turning it on needs its own decision: which reminders qualify, a setting that is off by default, and the entitlement in the project.

## Known gaps

- **Watch.** The Watch mirrors the iPhone's buttons. Move to Tomorrow opens an app, so watchOS may hand it to the Watch app, which ignores it: nothing is written and nothing is shown. Hiding the button or opening the task there needs a change to the Watch app.
- **Cancel.** The system removes a notification when one of its buttons is used, so Cancel does not bring it back. The task keeps its due date.
- **Concurrent edits.** The write transaction checks the reviewed schedule, task state and relative reminder again. A conflicting sync leaves the newer data intact, including on Retry.
- **Untracked sheets.** The question may be delayed or not appear if the app opens under a sheet that doesn't report itself to the window.

## Check on devices

Automated tests use invented tasks and a fake notification center. These need real hardware:

- iPhone: which buttons the banner, the Lock Screen and the expanded notification show, in English, German and Arabic.
- iPhone: Move to Tomorrow from a locked device, with the app closed and with it running.
- iPad: the question with two windows open, and with a task in its own window.
- Mac: the question with no window open and with the app hidden.
- Apple Watch: Complete, a snooze and Move to Tomorrow on a mirrored notification.
- VoiceOver, and the largest text size with a long title.
