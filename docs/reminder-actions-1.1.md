# Reminder actions in 1.1

Refs [#44](https://github.com/OpenTodoApp/dayline-todo/issues/44) and the reminder part of [#60](https://github.com/OpenTodoApp/dayline-todo/issues/60). This covers the buttons of time reminders on iPhone, iPad and Mac. Location reminders keep Done and Dismiss.

## Buttons

| Notification | Buttons, in order |
| --- | --- |
| Task that can be completed | Complete, Snooze 1 Hour, Snooze 10 Min, Tomorrow Morning, Open |
| The same, and it can move to tomorrow | Complete, Snooze 1 Hour, Move to Tomorrow, Snooze 10 Min, Tomorrow Morning, Open |
| Task that can't be completed here | Snooze 1 Hour, Snooze 10 Min, Tomorrow Morning, Open |

A snoozed notification has the buttons that fit the time it shows again, not the time it was snoozed. A task due tomorrow gets Move to Tomorrow once tomorrow has come.

Where the system has room for only two buttons it shows the first two. The app can't choose a different pair for the compact view.

## Three things that sound alike

| | Changes | Where | Unlock | Confirmation |
| --- | --- | --- | --- | --- |
| Snooze 10 Min, Snooze 1 Hour | When this notification shows again | This device | No | No |
| Tomorrow Morning | The same, at 09:00 on the next calendar day | This device | No | No |
| Move to Tomorrow | The task's due date | Every device, after sync | Yes | Yes, in the app |

Tomorrow Morning uses the calendar day. Move to Tomorrow uses the account's day: with a day start of 04:00, at 02:00 on Wednesday it still counts as Tuesday, and the task moves to Wednesday.

## When a snooze is still right

A snooze repeats one firing of one reminder. It stays while all of these hold:

- The reminder still belongs to the same task and still fires at the time it was snoozed from.
- The task is open, and the reminder is neither dismissed nor deleted.
- The reminder belongs to an account still connected on this device.

One rule covers pending snoozes and those remembered for a closed account. Before 1.1 a pending snooze only checked that its task was open. A task moved to another day then reminded twice: from the old snooze and at its new time.

| Change | Effect on a pending snooze |
| --- | --- |
| Task completed or deleted, or its detail opened on this device | Removed |
| Reminder dismissed, deleted or moved, here or on another device | Removed at the next sync the app takes in |
| Repeating task went on to its next occurrence | Removed. The next occurrence has its own reminder |
| Title, project, due date shown, or the right to edit changed | Written again with the new text and buttons, at the same time |
| Time Sensitive turned on or off | Written again, at the same time |
| Task can't be read on this device | Kept as it is. Its state is unknown, so the user's choice counts |

The snooze buttons follow the same rule. If the reminder was moved, dismissed or deleted since its notification appeared, no snooze is scheduled. Dismissing a reminder leaves the occurrence open. Complete still works from a delivered notification if the repeating task and the firing time still match.

The time counts from the button, not from the moment the app has read the task. Snoozing at 23:59 with Tomorrow Morning means the next morning, even if the account opens or the task is read after midnight. If that takes longer than the snooze itself, the notification shows at once.

There is one snooze per reminder. If the system delivers a button again, also after a restart, the later one replaces the earlier.

A snooze whose time has come is not written again, because the system would show it twice.

## Notification identifiers across accounts

When a mirrored notification or a location alert includes a reminder ID in its payload, it must match the one in its identifier. A time or location identifier ends with the firing time. The preceding ID can itself contain dots. A snooze identifier ends with the reminder ID.

Two servers can issue the same task and reminder IDs. For system notifications
the app adds `a1/<account>.` after the prefix for the notification kind.
The account is the Base64 encoding of a local account ID. The identifier
contains neither the server address nor the task title. This applies to
time and place reminders, snoozes, follow-ups and team notifications.
Read marks in the app stay in the individual account with their old keys.

Before updating the pending queue, Dayline looks for reminders and snoozes
from 1.0 with a known owner. It adds each under its new identifier with
the same time, content and buttons, then removes the original. If the
new one is already there, only the original needs removal. A request
about to fire or one the system refuses to add can stay under its old
identifier. The scheduler uses the old identifier to replace or remove
that request until it can be renamed. It verifies the owner before doing
so. Downgrading can lose the snoozes with new identifiers.

Already delivered notifications keep their old identifiers. The account in a new identifier must agree with the owner in the notification, including on the Watch. For follow-ups and team notifications, the task ID in the identifier must also match the one in the payload. This includes follow-ups mirrored to the Watch and older identifiers without an account prefix. A response for an account that has been removed cannot act on another account’s task.

## Snoozes and switching accounts

### Connected accounts

Timed reminders and snoozes from all connected accounts share one device budget. Switching the account shown in the window does not change the owner of a pending reminder. The icon count, shared-task alerts and location monitoring still follow the open account.

- **Open** and **Move to Tomorrow** go through the ordinary account switch first. If unsaved work prevents the switch, the app cannot open the task or move it. An encrypted account must be unlocked before its task can appear.
- **Complete** and the snooze buttons run for the notification’s owner without changing the open window. Equal task IDs on two servers are independent.
- Signing out removes that account’s notifications. An inactive encrypted account stays locked.
- A button can start the app, or arrive while another account opens, closes or signs out. It then waits until its own account can be used, at most ten seconds in all. After the wait Dayline checks again that the account is still signed in and which one is open. A button of an account that isn’t signed in doesn’t wait. One whose time is up never acts later.
- If an account can’t be used, or not within those ten seconds, nothing of it is read, written or sent:

| Account that is not open | Its scheduled notifications | Complete | Snooze |
| --- | --- | --- | --- |
| Cloudflare Access session ended | Stay. The session comes and goes | A follow-up says that the account can’t be used right now | Comes back without a title |
| Token rejected | Removed. The profile may be another one now | Nothing happens | Nothing happens |
| Never said whether it is encrypted, or its database can’t be opened | Stay | The same follow-up | Comes back without a title |
| Encrypted, or [reported as encrypted](account-data-privacy-1.1.md#when-the-encryption-is-turned-on-in-the-web-app) with a token that still works | Only those that name nothing stay | The follow-up for a locked account | Comes back without a title |

If the open account’s database can’t be opened at launch, the other accounts are still planned. The open account’s own notifications stay as they are until its database opens.

### How other accounts refresh

With reminders enabled and system permission granted, Dayline refreshes other eligible accounts when the app becomes active and during the five-minute poll. Without reminders it contacts only those with changes that wait to be sent, for example a task from Siri or the share sheet. On Mac it also refreshes on wake. On iPhone and iPad the system decides when to grant background time. There is no guarantee of a refresh before an alert fires. An offline device can still show a reminder for a task changed elsewhere.

An inactive ordinary account uses its own database, credentials and sync engine. Its profile must still identify the same user and allow ordinary sync before an exchange. An exchange may also send that account’s queued edits. Account changes close these connections before opening the new foreground repository. A button’s change that was already accepted is stored first. Sync requests are cancelled, not waited for. **Complete** on a repeating task is the exception: the server completes the occurrence, so a switch or sign-out waits for its answer or until the request times out, 30 seconds without data. Planning from local data alone requires no request. No background job opens an encrypted account’s data or retrieves its unlock key.

### After a restart

Remembered snoozes survive a restart of the app. They are in `Notifications/held-snoozes.json` in the account's own data folder, next to its database: readable only after the first unlock on iPhone and iPad, not part of backups, and never sent to the server. The file is written before the notifications are removed and deleted once the snoozes are scheduled again. A damaged file counts as empty.

| Event | Remembered snoozes |
| --- | --- |
| The snoozed time passes | Dropped at the next launch, switch, background refresh or return to the app |
| Reminders are turned off in Dayline | All accounts' are deleted, also those not opened since the restart |
| Notifications are turned off in the system Settings | Kept until their time passes, scheduled again if allowed before |
| The account signs out | Its file is deleted at once, then its data folder |
| The account becomes encrypted | Deleted. An encrypted account never gets a file, see [Encrypted accounts](#encrypted-accounts) |
| The account list can't be read at launch | Left as they are |

Fixture data has no account folder, so nothing is written for it.

## When Move to Tomorrow is offered

All of these must hold:

- The task is open, does not repeat and is not an occurrence of a repeating task.
- It is due today or earlier. A later due date would move closer.
- The user may write in its project.
- The reminder is relative to the due date, so it moves along. Fixed-time and deadline reminders would stay where they are, so they don't offer it.
- The reminder's distance to the due date is known on this device. Without it the change would be refused after the confirmation.
- The reminder's new time is still ahead. See [Before the day start](#before-the-day-start).
- A due time in another time zone uses a zone this device knows.

The buttons are chosen when the notification is scheduled, so the rules are checked again when the button is used.

### Before the day start

Before the account's day start, tomorrow is the calendar's today. With a day start of 04:00, a task due at 01:30 and moved at 02:00 would be due at 01:30 the same night. That is half an hour ago, so it would never remind again. The button is not offered then. The same goes for a reminder set so long before the due time that its new time has passed too, for example two days before.

## Time zones

- **Snoozes** are fixed moments, like the server's reminder times. Tomorrow Morning means 09:00 in the zone the device is in when you tap it. After a flight it shows at the same moment, not at 09:00 local time. The due time in its text is written again for the new zone.
- **Move to Tomorrow** keeps the task's own time and zone. Whether the task is due today or earlier is judged by the day it falls on here. A zone change between the button and the confirmation can change tomorrow. The question then writes nothing and says so.

## From the button to the change

1. The device unlocks and the app opens. Nothing has been written.
2. The app checks that the account that scheduled the notification is open and that the reminder still fires at the notification's time. If the move no longer fits, the task opens instead. Dismissing this firing on another device stops the move once that change syncs, even if the question is open. Dismissing an earlier firing does not affect a later one.
3. The window in front asks, with the task's title and the new due date. The question waits while Settings, Quick Add or another tracked sheet is open. The title appears only inside the app, never on the button.
4. On confirmation the app reads the task again. If its due date, title, project, reminder or the account's tomorrow has changed, nothing is written and the app says so.
5. The change goes through the same command as Tomorrow in the When picker. It keeps the time and time zone, works offline and has the usual Undo.
6. The task's delivered reminders and pending snoozes are removed. Undo restores the due date but not those notifications.

Each question can be confirmed once. Locking an encrypted account, signing out or switching accounts drops it.

## Encrypted accounts

An unlocked encrypted account has reminders, snoozes, team notifications and the number on the app icon ([#81](https://github.com/OpenTodoApp/dayline-todo/issues/81)). The system stores every notification and shows it on the Lock Screen, so these hold nothing of the task, whatever **Show task titles** says:

| Notification | Shows | Stored with it |
| --- | --- | --- |
| Reminder and snooze | "Dayline reminder" and the reminder's own time | Task, reminder and account ID, the time and the buttons. No title, project or due date |
| Team notification | "New comment" and "A shared task", for example. No member's name | Task and account ID and the kind of change |
| Follow-up after Complete | "Couldn't complete the task" and why | Task and account ID and the reason |

The IDs are random. `NotificationPrivacy` decides what is allowed, `ProtectedReminders` takes the content out.

### Before and after the unlock

A key counts only for the run of the app that unlocked with it. Every start, also one in the background that nobody sees, therefore begins locked.

| State | Notifications | App icon | Buttons |
| --- | --- | --- | --- |
| The server hasn't answered yet | Those that name nothing stay, nothing new is scheduled | Keeps its number | Wait for the answer, at most ten seconds |
| Not unlocked since the start | The same | No number | Nothing of the account is read or written, see below |
| Unlocked, also while a change waits for review | Scheduled and removed as for any account | Today's count | All that can finish without a question |
| Opened without encryption, and [reported as encrypted](account-data-privacy-1.1.md#when-the-encryption-is-turned-on-in-the-web-app) since | As unlocked. Pending snoozes come back without their titles | Today's count | As unlocked |
| The key stopped working, or the server's answer blocks the account | All removed, snoozes too | No number | Nothing happens |
| Another account opens | Only content-free reminders and snoozes may stay | The next account’s | As while locked |
| Signed out | All removed, snoozes too | No count for this account | Nothing happens |

So a reminder set yesterday still arrives after iOS has restarted the app overnight. Until the unlock, Dayline can't tell whether its task was completed on another device. Such a reminder can be out of date for up to seven days, the time Dayline schedules ahead. The first plan after the unlock removes it.

Content-free snoozes may stay pending through a restart or account switch. The next unlock checks them against the task and reminder again.

### Buttons

Before the unlock:

- **Open**, a tap and **Move to Tomorrow** open the app. The task shows once the account is unlocked, but not in another account or after a sign-out.
- **Complete** writes nothing and says so in a follow-up. Tapping that shows the task after the unlock.
- The snoozes schedule the same notification again.

After the unlock, a button is offered only if it can finish what it says:

- A task in a shared project, or below one, offers only the snoozes and **Open**. Neither **Complete** nor **Move to Tomorrow** appears. To set a time on a shared task, use [Plan Today](plan-today.md#in-an-encrypted-account) and confirm the change in the app.
- A repeating task has no **Complete** while the encrypted sync can't complete an occurrence.
- **Move to Tomorrow** is missing while the encrypted sync can't send a changed reminder.

For personal tasks, the available buttons depend on what the sync supports at that moment. The rules are checked again when the button is used. A subtask in a shared project stays open when its parent is completed.

### Location reminders

They stay off. The system would keep the coordinates of each place in its own storage, readable without the key.

### Tests

```
swift test --package-path Packages/OpenTodoKit --filter 'NotificationPrivacy|ProtectedReminders|EncryptedReminder|EncryptedAccountSession'
```

## Badge and Today when the day starts

The number on the app icon counts Today, Overdue included, in every workspace of the open account. Today in a window counts the chosen workspace. Both change at the account's day start, which can be later than midnight: with 04:00, Thursday's tasks don't count yet at 03:59 on Thursday.

A repeating task counts once. Left open, it is overdue after the day start, and its next occurrence isn't added. Completed at 03:59, it leaves the count and comes back at 04:00 with the next occurrence.

| Case | Test |
| --- | --- |
| Badge at 02:30 with a day start of midnight and 04:00, and after a change or Undo | `AppBadgeTests` |
| Badge across workspaces after Move to Tomorrow | `ReminderMoveTests/countsAcrossWorkspaces` |
| Today when the day changes, and when a 04:30 day start arrives by sync | `LiveTodayGroupsTests`, `LiveDayStartTests` |
| How long the timer waits, also on the night the clocks change | `LiveStatusTests` |
| Badge and Today in two workspaces while the day starts at midnight and at 04:00, with a daily task completed just before and one left open | `LiveBadgeDayBoundaryTests/dayStart` |
| Badge after a day start the app slept through, one second before and at the first instant | `LiveBadgeDayBoundaryTests/missedDayStart` |

`LiveBadgeDayBoundaryTests` uses SQLite, the fake server, invented tasks and the app's own day timer on a clock the test moves. Both cases passed for midnight and 04:00. The [verification log](1.1-verification.md#snooze-during-a-switch) records the package run.

```
swift test --package-path Packages/OpenTodoKit --filter 'LiveBadgeDayBoundaryTests|AppBadgeTests|LiveTodayGroupsTests|LiveDayStartTests'
```

Not covered by these tests:

- **The number on the icon.** The tests end at the count given to the system. The iPhone's icon and the Mac's Dock tile need a device.
- **An iPhone app that isn't running.** Nothing wakes it at the day start. The icon keeps yesterday's number until iOS grants a background refresh or the app opens.
- **An earlier day start, synced during the night.** From reading the code, the timer still waits for the old time once. If 04:00 becomes midnight at 23:00, the counts change at the first sync after midnight instead of at midnight.
- **Badge and workspaces on the night the clocks change.** Only the timer and the day rule are tested for it.

## Time Sensitive notifications

**Settings › Notifications › Time Sensitive Notifications** is off by default on every device, also after an update. It isn't synced, and it can only be changed while Reminders is on.

A Time Sensitive notification can break through a Focus and skips the scheduled summary, unless the user turns that off for the app. It fits only when the reminder is about a moment the user chose and is of little use later. With the setting on:

| Notification | Time Sensitive |
| --- | --- |
| Reminder at a fixed time, or relative to a due time | Yes |
| Snooze 10 Min or Snooze 1 Hour of such a reminder | Yes |
| Reminder relative to a due date without a time, or to a deadline, which count as 09:00 | No. The hour is Dayline's, not the user's |
| Tomorrow Morning | No. It puts the task off without an exact time |
| Overdue tasks, the badge, team notifications, follow-ups | No. They can wait for the user |
| Location reminders | No. Arriving or leaving passes quickly, but a place can be passed several times a day |

Priority alone is no reason: a P1 task due today isn't tied to a moment. With the setting off, every reminder follows the user's Focus and notification summary, as before.

The web app's own snooze writes a new time into the reminder. Dayline can't tell it from a time the user set, so such a reminder qualifies by its kind.

### When something changes

| Change | Effect |
| --- | --- |
| Setting turned on or off | Pending reminders and snoozes it applies to are written again at the same time. Delivered ones stay as they are |
| Setting changed between a notification and its snooze button | The snooze follows the setting as it is now |
| Due time removed or added, with the reminder still at the same time | Written again with the level that fits |
| Notifications turned off in the system Settings | Nothing is written. The next return to the app after they are allowed brings the schedule in line |
| Time Sensitive turned off for Dayline in the system Settings | The schedule stays. The system applies its own switch when a notification shows, so nothing has to run after a change there. Dayline's settings say that it is off |
| Account closed, or the app restarted | The snooze button is remembered with the snooze. The setting is read when the snooze returns |
| Account locked or task data unavailable | With notification permission, turning off Time Sensitive removes that level from pending reminders and snoozes. Turning off task titles hides the task and project. The scheduled times and buttons stay the same. Turning either option back on requires a successful read. |

Dayline can change only pending requests it can identify. It leaves delivered notifications and those already due alone to avoid a second alert. If permission is denied or a replacement fails, an older request can remain until a successful replan. Encrypted accounts always omit task titles.

A snooze from a build before this change doesn't say which button was used. It keeps its time and isn't Time Sensitive.

### Entitlement

Time Sensitive needs `com.apple.developer.usernotifications.time-sensitive`. Without it the system treats the notifications like any other.

| Build | File | Has it |
| --- | --- | --- |
| iPhone and iPad | `App/OpenTodo-iOS.entitlements` | Yes |
| Mac, Release | `App/OpenTodo-Mac.entitlements` | Yes |
| Any, with Keychain sharing in `Local.xcconfig` | `App/OpenTodo-KeychainSharing.entitlements` | Yes |
| Mac, Debug | `App/OpenTodo.entitlements` | No |

`Config/Base.xcconfig` picks the file. The entitlement needs a provisioning profile. macOS doesn't launch an app that has it and is signed without a team, as the Mac UI tests are, so Mac Debug builds go without. The App ID needs the Time Sensitive Notifications capability before the next signed build.

### Tests

```
swift test --package-path Packages/OpenTodoKit --filter 'ReminderTimeSensitive|ReminderSnooze|ReminderCoordinatorTests|ReminderSchedulerTests|ReminderStringsTests'
```

`ReminderInterruptionLevelTests` in the app's unit tests checks the level the system gets. Whether a notification breaks through a Focus needs a [device](#check-on-devices).

## Known gaps

- **Watch.** The Watch mirrors the iPhone's buttons. Move to Tomorrow opens an app, so watchOS may hand it to the Watch app, which ignores it: nothing is written and nothing is shown. Hiding the button or opening the task there needs a change to the Watch app.
- **Outdated notifications.** Snoozing one whose reminder was moved, dismissed or deleted does nothing and doesn't say so. A follow-up needs new text in all languages.
- **Quitting right after the button.** If the app ends before a snooze is scheduled or remembered, it is lost.
- **Buttons after a changed setting.** A new day start or project role reaches notifications that are already scheduled only at the next replan. The rules are checked again when the button is used, so nothing wrong is written.
- **Notification Center after a launch.** Every launch removes the reminders already delivered, also those of the same account and when a button started the app. They stay under the bell. 1.1 does not change this.
- **Cancel.** The system removes a notification when one of its buttons is used, so Cancel does not bring it back. The task keeps its due date.
- **Concurrent edits.** The write transaction checks the reviewed schedule, task state and relative reminder again. A conflicting sync leaves the newer data intact, including on Retry.
- **Untracked sheets.** The question may be delayed or not appear if the app opens under a sheet that doesn't report itself to the window.

## Check on devices

Automated tests use invented tasks and a fake notification center. These need real hardware:

- iPhone: which buttons the banner, the Lock Screen and the expanded notification show, in English, German and Arabic.
- iPhone: Move to Tomorrow from a locked device, with the app closed and with it running.
- iPhone and Mac, with a Focus on that allows Time Sensitive notifications: a reminder at a fixed time, its 10-minute snooze, a reminder of a task without a time and Tomorrow Morning, with the setting on and off.
- iPhone, with the scheduled summary on: the same reminders.
- iPhone and Mac: Time Sensitive turned off for Dayline in the system Settings, then the text under the switch in Dayline.
- iPad: the question with two windows open, and with a task in its own window.
- Mac: the question with no window open and with the app hidden.
- Apple Watch: Complete, a snooze and Move to Tomorrow on a mirrored notification.
- VoiceOver, and the largest text size with a long title.
