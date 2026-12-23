# Isolation audit for 1.1

Refs [#49](https://github.com/OpenTodoApp/dayline-todo/issues/49). This covers every place where the app, the Watch app and `OpenTodoKit` tell the compiler that something is safe to share: `@unchecked Sendable`, `nonisolated(unsafe)` and `MainActor.assumeIsolated`. Vendored code is not part of it. The extensions have no such place. The fixes below cover calendar access, avatars, interrupted subtask entry, the Watch notification delegate and the in-memory onboarding store.

The app and `OpenTodoKit` build in the Swift 6 language mode, so the compiler checks everything else. It can't check the boundaries below, or what a cancelled task leaves behind. Line links are as of `d89cad6b`.

## Calendar

| Boundary | Why it is safe |
| --- | --- |
| `EventKitCalendarSource` (actor) | `EKEventStore`, `EKCalendar` and `EKEvent` never leave the actor. They become `DeviceCalendar` and `CalendarEvent` values in the same turn. The store is made on the first read or question. Reading the access, following changes, cancelled reads and empty requests make none. |
| `requestAccess()` continuation | The system calls back once. The callback only resumes the continuation and takes nothing from EventKit along. The question can't be cancelled once it is on screen. |
| `changes()`, `nonisolated(unsafe)` observer token | The token is opaque, never read, and only handed back to the thread-safe `NotificationCenter` that made it. |
| `CalendarProvider.Observer`, `@unchecked Sendable` | The same, for time zone changes. |
| `UserDefaultsCalendarEventsPreferencesStore`, `@unchecked Sendable` | Two constants. `UserDefaults` is thread-safe but not marked `Sendable` on every platform. Only the main actor's model loads and saves. |
| `CalendarEventsModel` (main actor) | One read runs at a time, in a task the model owns. It is replaced and cancelled on the main actor, and a cancelled read changes nothing. |

## Profile pictures

| Boundary | Why it is safe |
| --- | --- |
| `AvatarPicture` (`Sendable`) | Holds one `CGImage`, which is immutable and which the SDK marks `Sendable`. Dayline adds no unchecked annotation. |
| `AvatarDecoder`, detached task | Takes `Data` and a size, returns an `AvatarPicture`. Each decode has its own image source. Cancelling the caller cancels the decode. ImageIO can't stop halfway, so a decode that has begun ends and its result is dropped. |
| `AvatarStore` (actor) | Owns the files, the memory cache and the running downloads. Views that ask for the same picture share one download, which goes on when one of them goes away. The actor can be entered again while a download runs, so its state is checked again afterwards. |
| `AvatarImageCache`, `TeamModel`, `SnapshotAvatarVisibility` | Main actor only. |

## Fixed

| Before | Now |
| --- | --- |
| Closing Settings or changing lists while the calendars were read stored the cancelled read's empty answer. The events disappeared until the calendars changed or the app became active again. | The read belongs to the model. The view that asked can go away. |
| A caller whose read was replaced returned before the newer read ended. Plan Today could check a time against old events. | It waits for the latest read. |
| Turning Show Calendar Events on and straight off again could still bring up the system's question. | The setting is checked again before the question. |
| A calendar change right after launch could be missed, because the observer was added by a task that had not started yet. | The observer is there before `changes()` returns. |
| A late download could replace or delete a newer picture, or bring back one that was removed or whose user had left. | A late result is kept only while that version is still wanted. |
| A download that ended after sign-out could create the account's folder again with a picture in it. The next launch removed it. | Only `Avatars` is ever created, and only in a folder that exists. |
| Closing the window before the memberships were read could delete every cached picture of other people. | A cancelled pass deletes nothing. |
| Closing Settings while it asked for the own picture's version counted as asked. Later syncs could wait up to six hours. | A cancelled request doesn't count. A failed one still does. |

A failed membership read keeps the last value for display. Only a successful read permits pruning. `LiveAvatarTests.unavailableDirectory` checks a database closed before the first read against an open database with no members.

## Capture

No data race was found.

| Boundary | Why it is safe |
| --- | --- |
| `QuickEntryController`, `ActivationTracker`, `QuickEntryMenuBarItem`: `assumeIsolated` in observers | The observers use the main queue. |
| `ShortcutRecorderMonitor`: `assumeIsolated` without a queue | AppKit posts key window changes and key events on the main thread. A post from another thread would stop the app, not race. |
| `carbonHotKeyHandler`: unretained pointer and `assumeIsolated` | Carbon delivers hot keys on the main thread. The registrar must live as long as the app, because the handler is never removed. Today the shared controller holds it. |
| `QuickAddUndoTarget`: `assumeIsolated` | `UndoManager` runs the step on the main thread. |
| `UserDefaultsQuickEntryShortcutStore`, `@unchecked Sendable` | As the calendar preferences above. |
| `ShareModel`: item provider continuations | The provider calls back once, on its own queue, with a value. The handlers are `@Sendable`. Cancel closes the sheet without waiting for them. |
| `ExtensionCommandIntake`: waiting continuations | They belong to the actor, and every way out of a pass resumes them. |

`QuickAddModel.waitUntilReady()` follows a replacement draft check and rechecks after each write. `QuickAddDestinationRetryTests.replacedCheck` reproduced the earlier return with two held reads. The test now sees an empty field for the next text from Services.

## Notifications and the badge

No data race was found. The types below hold constants only. They are unchecked because the SDK doesn't mark `UNUserNotificationCenter` as `Sendable`. Its headers don't promise thread safety either, so that part is an assumption. The annotations can go once the SDK marks the class.

| Boundary | Why it is safe |
| --- | --- |
| [`UserNotificationReminderCenter`](../App/Shared/Notifications/UserNotificationReminderCenter.swift#L15) | The center and a `@Sendable` clock. Reading the pending requests and then removing some is not one step. [`ReminderCoordinator`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Reminders/ReminderCoordinator.swift#L161) runs its passes one after another, which keeps them in order. |
| [`UserNotificationFollowUpPoster`](../App/Shared/Notifications/UserNotificationReminderCenter.swift#L217), [`UserNotificationLocationPoster`](../App/Shared/Notifications/CoreLocationReminders.swift#L224) | The center only. |
| [`UserNotificationTeamPoster`](../App/Shared/Notifications/UserNotificationTeamPoster.swift#L17) | The center and a `@MainActor` closure, read once per batch. `TeamNotificationCoordinator` checks the account again after it waited. |
| [`SystemAppBadge`](../App/Shared/Notifications/AppBadgeSystem.swift#L17) | The center only. The Mac's Dock tile is set on the main actor. |
| [`BackgroundRefreshTask`](../App/Shared/Notifications/BackgroundRefreshTask.swift#L84), `nonisolated(unsafe)` `BGTask` | iOS hands it over on the main queue, and a main actor task completes it. Expiring goes through the `Mutex` in `BackgroundRefreshRun`, so a run finishes once. |

## Apple Watch

| Boundary | Why it is safe |
| --- | --- |
| [`PhoneWatchConnectivity`](../App/iOS/WatchLink/PhoneWatchLink.swift#L252), `@unchecked Sendable` | `WCSession` is a constant, and both mutable values are behind a `Mutex`. Dictionaries are decoded on the delegate's queue, and only `Sendable` envelopes go on to the main actor. That `WCSession` can be called from any thread is an assumption, as for notifications. |
| `PhoneWatchConnectivity.sessionStatus()` | Reads several properties, so it can mix two states. It only feeds Settings and is read again after each change. |

Each Watch message gets its own main actor task. Swift doesn't promise that these run in the order the messages arrived, so nothing may depend on that order.

## Sounds and undo

| Boundary | Why it is safe |
| --- | --- |
| [`SystemTaskSoundOutput`](../App/Shared/Feedback/TaskSounds.swift#L71), `@unchecked Sendable` | Its players are used only on the serial queue of `TaskSounds`. That is a convention: nothing stops a call from elsewhere. |
| [`MacUndoMenu.observers`](../App/macOS/MacUndo.swift#L120), `nonisolated(unsafe)` | Written once in the main actor's `init` and read in `deinit`, when no other reference is left. |

## Stored preferences

Each of these holds a `UserDefaults` and constants. The SDK documents `UserDefaults` as thread-safe. Single reads and writes are safe; reading and then writing is not one step.

| Boundary | Note |
| --- | --- |
| [`UserDefaultsReminderPreferencesStore`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Reminders/ReminderSettings.swift#L40) | The first load also writes. Only the main actor's settings model loads. |
| [`UserDefaultsLocationReminderPreferencesStore`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Reminders/LocationReminderSettings.swift#L75), [`UserDefaultsAppBadgePreferencesStore`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Reminders/AppBadge.swift#L79), [`UserDefaultsWorkspaceChoiceStore`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Workspaces/WorkspaceSelection.swift#L16), [`UserDefaultsOnboardingStorage`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Onboarding/OnboardingModel.swift#L13) | Nothing else to keep in order. |
| [Team notification store](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/TeamNotifications/TeamNotificationSettings.swift#L23) | Keeps one account's log. Saves happen on the main actor after the account was checked again. |

## Sign-in keys

| Boundary | Why it is safe |
| --- | --- |
| [`ContentKeyLedger.Lease`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/ContentKeyLedger.swift#L34), `@unchecked Sendable` | Unchecked only for `owner`, which is compared by identity and never used. |
| [`ContentKeyLedger.WeakOwner`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/ContentKeyLedger.swift#L49), `@unchecked Sendable` | A weak reference, compared by identity inside the ledger's `Mutex`. |

The identity holds only for a store that is a class. `CredentialStore` doesn't require one: a struct would be a new object each time a session opens, and an older session would stay valid. Both stores in the app are classes. `CredentialStore: AnyObject` would make this a rule and let `owner` be checked.

## Callbacks on the main thread

`assumeIsolated` stops the app when it is wrong. It can't race.

| Boundary | Why it is the main thread |
| --- | --- |
| [`MacUndoMenu`](../App/macOS/MacUndo.swift#L155), [`OpenTodoApp`](../App/Shared/OpenTodoApp.swift#L63), [`AppAccounts`](../App/Shared/SignIn/AppAccounts.swift#L286), [`AppBackgroundSync`](../App/Shared/Sync/AppBackgroundSync.swift#L64), [`AppQuickActions`](../App/iOS/QuickActions/AppQuickActions.swift#L55) | The observers use the main queue. |
| [`NetworkPathObserver`](../App/Shared/Sync/NetworkPathObserver.swift#L15), [`BackgroundRefreshTask`](../App/Shared/Notifications/BackgroundRefreshTask.swift#L69) | Started or registered with the main queue. |
| [`AppTaskEdits`](../App/Shared/Sync/AppTaskEdits.swift#L113) | A timer on the main run loop. |
| [`NativeUndoRegistrar`](../App/Shared/NativeUndoRegistrar.swift#L93) | `UndoManager` runs the step where undo was asked for, which is the main thread. |
| [`WebAuthenticationBrowser`](../App/Shared/SignIn/WebAuthenticationBrowser.swift#L86) | The SDK puts this protocol on the main actor. |
| [`AppBackgroundSync`](../App/Shared/Sync/AppBackgroundSync.swift#L94), expiration | UIKit calls the handler on the main thread. |

[`AppExtensionLink`](../App/Shared/Extensions/AppExtensionLink.swift#L326) gives the Darwin notification center an unretained pointer. The callback never uses it and starts a main actor task instead.

## Editors

| What must hold | What holds it |
| --- | --- |
| Another account gets new editors, also for a task with the same ID | [`AccountWindow`](../App/Shared/OpenTodoApp.swift#L160) gives its content the repository's identity. The [Mac inspector](../App/macOS/MacInspector.swift#L43) and [`TaskDetailContinuity`](../App/iOS/Pad/TaskDetailContinuity.swift) know only the task's ID and rely on that. |
| Typed text is saved in the account it was typed in | A detail keeps its own repository. `AccountSession` saves the open details before it closes the account. Closed drafts take nothing more. |
| A detail that is gone follows no later change | The view's task runs `TaskDetailModel.run()`, and cancelling it ends the streams. |
| Caret and selection stay with their text when another device changes it | `TitleSelection` for titles on every platform and for notes on the Mac, and [`TaskDetailNotesField`](../App/iOS/TaskDetail/TaskDetailNotesField.swift) for [notes on iPhone and iPad](#notes-on-iphone-and-ipad). |

## Account switches and callback isolation

The first run of `TaskDetailAccountSwitchTests.subtaskTypedAtTheSwitch` reproduced a duplicate. Leaving an editor after the account closed added the unfinished subtask, while its draft was still on disk. [TaskDetailModel](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/TaskDetailModel.swift) now checks the draft store inside the serial edit queue. The test requires no addition on departure, the original text on return, one user-confirmed addition and an empty field after reopening.

[WatchReminderDelegate](../Watch/Model/WatchReminderRouting.swift) now handles notification taps on the main actor, as the iPhone does after TF-2. The foreground presentation callback uses only the identifier and answers synchronously. A Watch crash was never reproduced. [InMemoryOnboardingStorage](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/Onboarding/OnboardingModel.swift) protects both flags with a mutex. Neither class needs unchecked sendability.

## Notes on iPhone and iPad

The notes were a plain `TextField`, and nothing moved the caret when another device changed the note. [`TaskDetailNotesField`](../App/iOS/TaskDetail/TaskDetailNotesField.swift) is still SwiftUI's field, now with a selection binding. The field gets the new note and the moved selection in one step, so it never gets a selection past the end of a note that became shorter. The [simulator tests](1.1-verification.md#editor-and-calendar-isolation) reproduced a jump to the end of Arabic and Chinese notes. The field now gives SwiftUI the same UTF-16 representation for the displayed note and its replacement.

| When another device changes the note | What happens |
| --- | --- |
| The field has the keyboard and no unsaved text | It shows the new note. The caret or selection stays with its words, on whole characters. A line inserted right above a selected one is not selected, so typing doesn't replace it. |
| Text is being composed | Composed text counts as unsaved text. The composition goes on. |
| There is unsaved text | Text and caret stay. `TaskDetailModel` keeps both notes until the user chooses. |
| A key is pressed before the new note is on screen | The key press is dropped. It was an edit of the old note and would have replaced the new one. |

## Cancelled edits

If typing or composition is undone back to the original draft, leaving the field adopts the remote version. This applies to notes and titles, including a failed title save. A deliberate change made during a pending save remains an edit. `TaskDetailNoteDraftTests`, `TaskEditDraftTests` and `TaskDetailAccountSwitchTests` exercise these paths. `TitleSelection` also keeps a word or line inserted immediately before a selection out of the selected range.

## Open

The serial queue used by `SystemTaskSoundOutput` and the use of classes for `CredentialStore` are still conventions.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'CalendarEventsModelTests|AvatarStoreTests|LiveAvatarTests|TeamAvatarModelTests|TodayPlanModelTests'
```

In the app's test target, on iOS and macOS: `OpenTodoTests/CalendarAndAvatarIsolationTests` and `OpenTodoTests/AvatarImageCacheTests`. No test reads a real calendar or asks for access.

For sign-in keys and editors:

```sh
swift test --package-path Packages/OpenTodoKit --filter 'ContentKeyLedgerTests|TaskDetailAccountSwitchTests'
```

- `ContentKeyLedgerTests`: many sessions of one account at the same time, and older ones that end late.
- `TaskDetailAccountSwitchTests`: typed text across a switch to an account with the same task ID, a cancelled detail, and exactly one addition from the restored subtask draft.
- `OpenTodoTests/MacInspectorIdentityTests` (macOS): the real inspector during changes elsewhere, and when another task, another account or nothing takes its place. The test gives its window the repository's identity as `AccountWindow` does; it doesn't open an `AccountWindow`.
- `OpenTodoTests/TaskDetailContinuityIdentityTests` (iOS): which model and field a new layout goes on with.
- `OpenTodoTests/TaskDetailNotesCaretTests` (iOS): where the notes' selection goes, the field in a window, and the detail's screen while a revision arrives with no unsaved text, with unsaved text and during a composition. They compose with `setMarkedText`, not with a real keyboard.

Earlier tests cover the caret (`TaskDetailTitleSelectionTests`, `MacInspectorInsertionTests`), closed drafts (`TaskEditDraftTests`), closed windows (`MacWindowTeardownTests`) and iPad windows of another account (`PadWindowAccountTests`).

## Still to check in Instruments and on a device

- **Launch, calendar events off:** no `EKEventStore` and no connection to the calendar service (Time Profiler, System Trace).
- **Large calendars:** EventKit reads are synchronous and hold one thread of Swift's pool. Check how long the actor is busy while switching between Today and Upcoming (Swift Concurrency).
- **Shared project with many people:** first scroll with cold pictures. Look for hitches and for many decodes at once.
- **Typing and switching lists:** SwiftUI updates caused by `CalendarEventsModel` and `TeamModel`.
- **Access:** allow, refuse and withdraw it in the system Settings, on an iPhone and a Mac.
- **Editors:** switch accounts and close a window while typing, on an iPhone, an iPad and a Mac. On iPhone and iPad, change a note on another device while its field has the keyboard, also in the middle of a Japanese or Chinese composition, and look at the caret.
- **Watch:** tap a reminder and its buttons, with the Watch app closed and open.
- **Data races:** run the app's and the package's tests once with Thread Sanitizer.
