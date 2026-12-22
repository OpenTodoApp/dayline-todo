# Isolation audit for 1.1: calendar, avatars and capture

Refs [#49](https://github.com/OpenTodoApp/dayline-todo/issues/49). This covers the places where Dayline tells the compiler that something is safe to share, for calendar events, profile pictures and capture. Capture was only read, not changed. Reminders, the Watch link, sounds and sign-in are not part of this audit.

The app and `OpenTodoKit` build in the Swift 6 language mode, so the compiler checks everything else. It can't check the boundaries below, or what a cancelled task leaves behind.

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

## Capture (read only)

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

Open for the owner of capture: `QuickAddModel.waitUntilReady()` waits for the check of the stored draft that runs when it is called. If another check replaces it, the wait ends early, and text from Services could join a draft that was already saved. The save compares the stored task again, so no text is lost, but its title could contain the earlier task's.

A failed membership read keeps the last value for display. Only a successful read permits pruning. `LiveAvatarTests.unavailableDirectory` checks a database closed before the first read against an open database with no members.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'CalendarEventsModelTests|AvatarStoreTests|LiveAvatarTests|TeamAvatarModelTests|TodayPlanModelTests'
```

In the app's test target, on iOS and macOS: `OpenTodoTests/CalendarAndAvatarIsolationTests` and `OpenTodoTests/AvatarImageCacheTests`. No test reads a real calendar or asks for access.

## Still to check in Instruments and on a device

- **Launch, calendar events off:** no `EKEventStore` and no connection to the calendar service (Time Profiler, System Trace).
- **Large calendars:** EventKit reads are synchronous and hold one thread of Swift's pool. Check how long the actor is busy while switching between Today and Upcoming (Swift Concurrency).
- **Shared project with many people:** first scroll with cold pictures. Look for hitches and for many decodes at once.
- **Typing and switching lists:** SwiftUI updates caused by `CalendarEventsModel` and `TeamModel`.
- **Access:** allow, refuse and withdraw it in the system Settings, on an iPhone and a Mac.
- **Editors:** identity, caret and selection after remote changes, account switches and window closure, as #49 asks. Not covered here.
