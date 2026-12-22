# What an encrypted account leaves on the device, checked for 1.1

Refs [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). This covers logs, exports, search, shared caches and leftover draft files of an encrypted account after an unlock, a switch to another account and a sign-out. Cryptography, the guards, `AccountSession`, `AccountManager`, Quick Add and iPhone navigation were not changed.

One problem is still open and needs a change in iPhone navigation: **the last search of an encrypted account is saved in plain text** (see "Still open").

## Fixed

| Before | Now |
| --- | --- |
| Builds before #123 kept the Quick Add and Quick Entry drafts outside any account. An encrypted account left them there, and the next ordinary account that opened in the same run took them over and offered the text as its own draft. | They go to the first account that opens, encrypted or not. An encrypted account doesn't show them, and its sign-out deletes them. The iPhone's old Watch ledger follows the same rule. |
| Profile pictures cached before an account was encrypted stayed in `Avatars` until sign-out, although an encrypted session keeps its pictures in memory and never reads the folder. | The folder goes once the sealed database has opened. If it doesn't open, nothing is touched. |
| List rows remember the previews of up to 1,024 notes for the whole process. Decrypted notes stayed in memory after a switch or a sign-out. They could not appear in another account, because the note's own text is the key. | The app empties this cache whenever an account closes or opens. |

The first case needs an upgrade from a very early TestFlight build whose draft was never picked up by a later one.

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
- **Spotlight, widgets, Siri, the Watch and notifications:** an encrypted account stays withheld for the whole session, also after the unlock (`IntegrationPrivacyRoutingTests`, `SiriPrivacyTests`).
- **Network cache:** requests use an ephemeral session, so no answer is cached on disk.
- **Help, the privacy page and the roadmap:** the roadmap and the 1.1 section of Help match what was seen. The privacy page says that drafts are kept on the device so nothing is lost if the app quits. That isn't true for an encrypted account, whose drafts are in memory only.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'EncryptedAccountPrivacyTests|NotesPreviewCacheTests'
```

No Xcode or SwiftPM build was run for this change. The changed modules and tests were compiled directly with `swiftc` against copies of already built packages with the same sources, for macOS in Debug.

- With the three fixes, all 12 tests passed, three times in a row. With only the three fixes taken out, three tests failed with 17 issues: 14 for the old drafts, two for the pictures and one for the previews.
- The sign-in, workspace and settings suites and `IntegrationPrivacyRoutingTests` passed: 767 tests in three runs, less the two loopback suites that need a real server and were skipped.
- The Mac app's sources typecheck, and `scripts/ci/lint.sh` reports no rule findings.

The package run, the app tests and an iOS build are still needed. The calls in `AppAccounts` that hand over the old files and empty the preview cache have no test of their own, because its live mode uses the real Keychain and Application Support.

## Still open

- **Last search on iPhone and iPad:** `PhoneRootView` puts the search text into scene storage (`phone.navigation`), also for an encrypted account. `NavigationState.encoded(for:)` was run with a sentinel, and the text was in the stored bytes. The same account gets it back after a relaunch, another account doesn't, and a sign-out clears it. The fix is to leave `searchQuery` empty in both places that write `storedNavigation` when the session is restricted. The file scan above doesn't cover scene storage, which belongs to the system.
- **Window titles:** an iPad task window uses the task's title as its scene title, and the Mac uses the project's name. Whether the system stores them wasn't checked.
- **Pinned projects when encryption is turned on:** the names of projects pinned earlier are hidden at once. If the encrypted database then doesn't open, they can stay in `server-favorites.json` until the next launch. This was found by reading `AccountSession.adopt`, not by a test.
- **Copy buttons in the windows:** copying a note draft or a refused change is the user's own action and stays possible in an encrypted account. Other apps can read the clipboard.
- **Memory:** emptying a cache doesn't overwrite the freed memory. A window that is still closing can remember a preview again until the next account opens. The toolbar keeps its last four account pictures.
- **Saves from Share or a widget made before encryption** stay in the App Group until sign-out, and they block switching, as before.
- **On a device:** the real Keychain, file protection, backups, the app switcher's picture and an upgrade from 1.0 with an account that is encrypted later.
