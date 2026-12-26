# What an encrypted account leaves on the device, checked for 1.1

Refs [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). This covers logs, exports, search, shared caches and leftover draft files of an encrypted account after an unlock, a switch to another account and a sign-out.

The review also covers the app’s inputs to scene storage and the window list. The system’s own copies and backups need a device check.

## Fixed

| Before | Now |
| --- | --- |
| Builds before #123 kept the Quick Add and Quick Entry drafts outside any account. An encrypted account left them there, and the next ordinary account that opened in the same run took them over and offered the text as its own draft. | They go to the first account that opens, encrypted or not. An encrypted account doesn't show them, and its sign-out deletes them. The iPhone's old Watch ledger follows the same rule. |
| Profile pictures cached before an account was encrypted stayed in `Avatars` until sign-out, although an encrypted session keeps its pictures in memory and never reads the folder. | The folder goes once the sealed database has opened. If it doesn't open, nothing is touched. |
| List rows remember the previews of up to 1,024 notes for the whole process. Decrypted notes stayed in memory after a switch or a sign-out. They could not appear in another account, because the note's own text is the key. | The app empties this cache whenever an account closes or opens. |

The first case needs an upgrade from a very early TestFlight build whose draft was never picked up by a later one.

## Scene storage and account changes

- **Search.** The previous scene encoder left the last query readable in the stored bytes. In a restricted session, the iPhone and iPad now keep the query in memory only. They ignore any older stored query on restore, then rewrite the scene without that query. The same owner keeps the routes. A different owner cannot restore the object IDs.
- **Window titles.** A restricted iPad task window uses the generic task title. A restricted Mac window uses a generic project title in the title bar and omits the count subtitle. The project still has its name inside the app. A closing window cannot adopt the next account’s policy.
- **Favorites.** Reauthentication used to publish the old account list while closing the ordinary database. A test with a failed encrypted open found the pinned project’s name still in the JSON file. The session now publishes the new encryption flag before the close callback reconciles the file.

## Checked with sentinels

`EncryptedAccountPrivacyTests` uses an encrypted and an ordinary account with the same user ID on two invented servers, real SQLite files, a scripted network and an in-memory credential store. Every text is unique to its test. The tests read back every file under the app's data directory, names included, and look for the text as UTF-8 and UTF-16. The ordinary account's own texts are found by the same scan, so an empty result means something.

| Surface | Result |
| --- | --- |
| Files while unlocked | No title, note, project name, Quick Add draft, Quick Entry draft or comment is readable. |
| Files after a switch and after a sign-out | None is readable. After the sign-out, the account's folder, credentials and ID are gone. The other account keeps its data. |
| Search | The unlocked account finds its title and note. The other account's search and the combined search don't. |
| Requests | The task was sent, with its text only as `enc:v1:` ciphertext. |
| Favorites | A project of the encrypted account can't be pinned, and its name isn't written. |
| Text from before encryption | The converted database holds none of it in plain text. Old draft files, with the copies set aside as `draft.earlier.json` and `drafts.unreadable-….json`, are not offered in either account and go at sign-out. |
| Copy Diagnostics | Holds no content, server address, token, recovery key, account ID or user name, even when the server repeats the content in its error. |

## Checked by reading or by existing tests

- **Logs:** the app has one `Logger`, for the date repair. It writes counts and fixed codes (`StoredDateRepairLogTests`). No other code prints or logs content.
- **Exports on the Mac:** Copy, Print and Services check `MacContentExport` (`MacContentExportPrivacyTests`). Drags carry IDs only.
- **Siri, Shortcuts and Mac Quick Entry** check the open account, repository and unlock before allowing a change. Saved shortcuts and the task picker used to configure them receive no protected task titles. When Complete Task runs, its on-screen question can show titles while both the device and account are unlocked. It returns only the chosen identifier. Spotlight never indexes the protected text (`SiriEncryptedSessionTests`, `QuickEntryEncryptedSessionTests`, `IntegrationPrivacyRoutingTests`).
- **Apple Watch.** While Dayline is unlocked on the iPhone, the foreground Watch app can request tasks over a live connection. It keeps replies in memory for up to 60 seconds. The iPhone screen can be locked. The phone stores selected project IDs in the account folder until sign-out. The Watch shows the first three eligible projects in the current workspace. It reads names from the unlocked account for each reply. No protected task goes to a complication or a persistent Watch snapshot. See [Watch lists](watch-lists.md#encrypted-accounts).
- **Widgets and Share.** The Today widget can display a count during an unlocked session. Only the local account ID, count and end of day go into the shared file. The [Share extension](encrypted-share-inbox-1.1.md) saves new Inbox tasks using a separate public key. The local account ID, public key, envelope IDs, times, approximate sizes and number waiting are visible in the App Group. Only the app has the private key in the device-only Keychain. The task waits for a verified unlock of that account. Signing out deletes pending shares and the key. If saving is unavailable, Copy Text puts readable text on the device clipboard (`WidgetWithheldCountTests`, `SharedTodayWithholdTests`, `ShareModelTests`).
- **Notifications:** an unlocked encrypted account has reminders, team notifications and the number on the app icon. The system stores random IDs, the reminder's time and the kind of notification, never a title, note, project, due date, member's name or place ([Encrypted accounts](reminder-actions-1.1.md#encrypted-accounts), `EncryptedReminderTests`).
- **Network cache:** requests use an ephemeral session, so no answer is cached on disk.
- **Help, privacy and roadmap.** Bundled Help describes the installed version in all 16 languages. The public roadmap and privacy page distinguish 1.0 from 1.1. The English and German policy explains the local copy of an offline edit that loses to a new note document. Check the published copy before distribution.

## When the encryption is turned on in the web app

An account that was signed in to without encryption can get it later, in the web app. From the moment its server says so to this device until a new sign-in settles it, Dayline hands nothing of the account's content to the system or another device by itself. The account itself stays an ordinary one for that long: its database, drafts, outbox, queued saves and credentials are not touched, and nothing is sent.

**Handed over by Dayline, or taken out by the user.** This is about what Dayline hands over without being asked: Spotlight's index, the pickers and answers of Siri and Shortcuts, the Watch, notifications, widgets and the share sheet's destinations. All of that stops with the report. What the user does in Dayline's own windows is not part of it and goes on as for an ordinary account: Copy, Print and Services, Quick Entry, every setting, and the picture in the app switcher.

| Surface | Between the report and the new sign-in |
| --- | --- |
| Spotlight | The index is emptied, also of a title that is just being written. At a launch this doesn't wait for the database. |
| Siri and Shortcuts | Pickers and saved shortcuts get no task, project, workspace or account name. **Add Task** works as before and answers "Task added." A Default for New Tasks in this account still counts. While another account is open, this one gets no new task. **Complete Task** is refused, because its question would show titles. The refusal says only that Dayline can't open the tasks right now. **Reopen** and Undo of an earlier completion still work and name nothing. |
| Apple Watch | Gets the withheld state instead of Today. It keeps the changes made there, and the iPhone takes them in once after the new sign-in. |
| Notifications | Pending and delivered ones that name something are removed. Reminders and snoozes of the open account stay due, without titles. Location reminders are off. While another account is open, the [rules for accounts that are not open](reminder-actions-1.1.md) apply, and an account that can still be used counts as locked. |
| Quick actions on the app icon | No count. |
| Widgets, share sheet | See [architecture](architecture.md#widgets-and-extensions-wp-51), "Encryption turned on in the web app". |

A sign-in that is told `false` brings everything back. One that confirms the encryption goes on with the rules for encrypted accounts. When the sign-in isn't told, it stays as it is until the server's first explicit answer. A restart without a network or another account in between changes nothing. The other account keeps all of its own.

**A rule of its own.** `AccountSession.integrationPrivacy` and `notificationPrivacy` say `reported` then. `contentExposure` stays `.allowed`: it also decides that drafts are kept in memory only, whether the outbox may be opened for another account and how the database is opened. `AppIntegrationPrivacy` hands the rules to every integration before the app goes on with a change of the accounts. Dayline's own windows and the shared folder use the policy without the report (`IntegrationPrivacy.ignoringReport`).

**While an intent is running.** The report can come at any time, so Complete Task asks once more after it has read the task, right before the first write (`QuickAddIntentBridge.allowsCompletion(in:)`). If the report is there by then, nothing is written, and the answer is the same for an open, a completed and a missing task. A completion that was already being written is finished, and its answer has no title. Add Task's answer checks the report when it is given, also after a switch to another account, and a question with several pages does not go on to one that names the account. Other writes keep their rule: `allowsWrites` stays `true` for a reported account, because what is added waits with its other unsent changes.

What this does not reach:

- **What the system has already shown or stored:** a banner on the screen, an answer Siri has given, a name that a saved shortcut or a widget's settings keep. The Watch shows its last Today until the withheld state reaches it, and its unsent changes stay in its file.
- **The time before the report.** While the app isn't running, nothing learns of the change.
- **A database that is still opening.** If Dayline ended right after the report was stored, the next launch empties Spotlight at once. The Watch follows when the database is open, the notifications when it is open or can't be opened.
- **What the user takes out of Dayline's own windows** with Copy, Print or Services, and the system's picture of the window in the app switcher (see above).
- **A return to 1.0**, which doesn't know the report ([Returning to 1.0](architecture.md#returning-to-10)).

| Tests | Cover |
| --- | --- |
| `IntegrationPrivacyTests`, `IntegrationPrivacyRoutingTests`, `NotificationPrivacyTests`, `IntentAccountNameTests` | What each rule allows, and for which account |
| `ReportedEncryptionIntegrationsTests` | The session with real database files: the report, a restart without a network, A to B and back, each answer to the new sign-in, a sign-out, Add Task's Inbox, reminders and snoozes, the Watch's changes. Drafts, outbox and queued saves stay |
| `AppIntegrationPrivacyTests` (app) | The app's own wiring with stand-ins for every system service: who is told and in which order, late writes to Spotlight, a picker that is still reading |
| `SiriPrivacyTests`, `SiriEncryptedSessionTests`, `SiriCaptureDefaultTests`, `MacContentExportPrivacyTests` (app) | Siri's answers and refusals, also when the report comes while Complete Task reads or before Add Task answers, Quick Entry and the Mac's exports |

The calls in `AppAccounts.connect()` and `AppReminders` have no test here, because both use the real notification center.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'EncryptedAccountPrivacyTests|NotesPreviewCacheTests|AccountRoutingTests|EncryptedAccountSessionLifecycleTests'
```

The initial isolated checks below used modules and tests compiled directly with `swiftc` against copies of already built packages with the same sources, for macOS in Debug.

- With the three fixes, all 12 tests passed, three times in a row. With only the three fixes taken out, three tests failed with 17 issues: 14 for the old drafts, two for the pictures and one for the previews.
- The sign-in, workspace and settings suites and `IntegrationPrivacyRoutingTests` passed: 767 tests in three runs, less the two loopback suites that need a real server and were skipped.
- The Mac app's sources typecheck, and `scripts/ci/lint.sh` reports no rule findings.

See the [verification log](1.1-verification.md) for combined runs. The calls in `AppAccounts` that hand over the old files and empty the preview cache have no test of their own, because its live mode uses the real Keychain and Application Support.

## Still open

- **Copy buttons in the windows:** copying a note draft or a refused change is the user's own action and stays possible in an encrypted account. Other apps can read the clipboard.
- **Memory:** emptying a cache doesn't overwrite the freed memory. A window that is still closing can remember a preview again until the next account opens. The toolbar keeps its last four account pictures.
- **[Shares and widget actions saved before encryption](encrypted-share-inbox-1.1.md#saved-before-the-encryption)** can remain in plain text in the App Group. Once Dayline confirms that the account is encrypted, these entries no longer prevent switching or adding a server. They stay with the original account for review when it is unlocked. Signing out of that account removes any remaining entries.
- **On a device:** the real Keychain, file protection, backups, the app switcher's picture and an upgrade from 1.0 with an account that is encrypted later.
