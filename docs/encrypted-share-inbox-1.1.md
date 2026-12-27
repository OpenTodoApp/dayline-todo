# Save to Inbox from the share sheet for an encrypted account

Refs [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). The share sheet encrypts the task on the device for the app alone. The app adds it to the Inbox the next time this account is open and unlocked. Copy Text stays as the fallback. Ordinary accounts share as before.

See [tests](#tests) and [remaining device checks](#not-checked).

## What must stay true

- The extension gets no account key, no token and nothing that reads a task. It never sees existing content.
- What is shared reaches the disk only encrypted: no title, note or web address in the App Group folder, the intake's ledger, an index, a log or a preview.
- Only the app can open a share, and only while the same account is verified and unlocked.
- If any of this can't be had, there is no Save. The sheet then shows the text to copy, as before.

## How it works

1. **Address.** After an unlock, the app makes a random Curve25519 key pair for this account and this purpose. It is not derived from the account's data key. The private key goes into the app's Keychain as `CredentialKind.shareInboxKey`. The app reads it back, and only then writes the public key and the account's local ID to `share-inbox.json` in the App Group folder.
2. **Share.** While the folder says the account's content is withheld and an address is there, `shareDestination()` is `.sealedInbox`. Save seals the `ExtensionCommand` with HPKE (RFC 9180: X25519, HKDF-SHA256, ChaCha20-Poly1305) from CryptoKit and writes `sealed/<command ID>.json`. Each share has its own one-time key pair, whose private half is thrown away, so the extension can't read what it saved either.
3. **Wait.** The file stays through a lock, a restart and a switch to another account. More shares can be saved while the account is locked.
4. **Take in.** Once the account is unlocked, `ExtensionCommandIntake` opens its shares in memory, oldest first. Each one is stored in the account's encrypted database, recorded by ID in the ledger and then removed from the folder. The normal encrypted sync sends it.

The envelope is bound to its purpose, its account and its command ID. Changing any of them makes it unreadable. The app also checks the content: it accepts only a new Inbox task, from the share sheet, for this account, under the ID on the envelope. A completion or a reopen is never accepted from there.

### Who can do what

| | Share extension | App |
| --- | --- | --- |
| Public key and local account ID | reads | writes, only while unlocked |
| Private key | no access: it is in the app's Keychain access group | reads it for one pass, then drops it |
| Sealing | through `queueSharedTask` | not used |
| Opening | not reachable: the types are `package`, and the key is missing | only through `SealedShareReader` |

The Keychain item has the same protection as the account's data key: this device only, readable while the device is unlocked, no iCloud sync. No entitlement changed, and no extension is signed for that access group.

### When the address exists

`AccountSession.settleShareInbox()` runs when an account opens or closes, when the encrypted session's status changes, and when the app becomes active.

| Open account | Address | Waiting shares |
| --- | --- | --- |
| Encrypted, unlocked | made or kept | taken in |
| Encrypted, locked, not verified yet or paused | an earlier one of this account stays, none is made | stay sealed |
| Encrypted, blocked | removed | stay sealed |
| Ordinary, or none | removed | stay sealed for their account |
| Signed out | removed, and refused from then on | deleted, with the key |
| Unknown, because the account list can't be read | an earlier one stays, none is made | stay sealed |

An account that signs in while the list can't be read lives in memory only. It gets no key and no address, because the next launch would delete the key as left over.

After a switch away and back, sharing works again after the next unlock. The key is the same, so earlier shares still open.

### When an account turns out to be encrypted

With several servers, the share sheet also offers plain text destinations from `share-destinations.json` ([#60](https://github.com/OpenTodoApp/dayline-todo/issues/60)). An account can have some there when encryption is turned on in the web app. The app learns of it at the next sign-in.

- `AccountSession` then takes the account's destinations and names out of the file in the same step, without waiting for a database to close or open. This works for the open account and for any other, also when a database hangs or can't be opened.
- Without a choice of destinations, as with a single account, the share sheet saves to the account of the Today list in `today.json`. That list goes in the same step (`SharedContainer.withhold(_:)`), and the state names the account as withheld. A publisher of the list that has not stopped yet is refused. A state of another account stays.
- `ShareCapture.refresh()` repeats this at launch, after every change of the accounts and when the app becomes active, so a write that failed or an app that ended in between is made up for. It never waits for a publication that is still running.
- A publication that began earlier compares the accounts again before it writes. It drops a list from before the change.
- A share sheet that was already open looks up its destination again under the folder's lock at Save. It saves nothing, keeps the text and asks for another destination. It never picks one itself. Without a choice it offers the copy.
- The other accounts' destinations stay, and so does a default among them. Shares that already wait are neither changed nor removed.

### Saved before the encryption

Shares and widget actions can wait as plain text when the app learns that the account is encrypted, in `shares/` and `widget-changes/`. What an earlier build left in `queue/` and `completions/` moves there without being taken in ([Returning to 1.0](architecture.md#returning-to-10)). Usually the app has taken them in by then. They are left when it couldn't, for example because the account's database didn't open, a share was too long or its workspace was gone. From then on the app never takes them in by itself. Until 23 December 2026 they also kept the account open: switching and adding a server failed until the user signed out.

- **Switching and adding a server** no longer wait for them (`AccountSession.hasWaitingExtensionSaves`). Each file names its account. No other account's intake takes it in or removes it, and an account that is encrypted is never written to while it is closed. An ordinary account still has to take in its saves first.
- **While the account is unlocked**, its intake lists them (`ExtensionCommandIntake.earlierSaves`) and Settings → Account & Server shows them. Nothing is listed while the account is locked, not verified or paused. A lock or a switch clears the list, also in windows that are open.
- **A share** is offered one at a time, oldest first, with its title and notes to edit. A task from Siri or Shortcuts waits in the same queue, and nothing in the entry tells them apart, so the texts only speak of a waiting task. Its due date is shown below the notes and can't be changed there. *Save to Inbox* stores it in the encrypted database directly from memory (`addEarlierShare`). The edited text is never written back to the shared folder. The view has no Copy Text. If the workspace it was saved to is gone, the user has to pick another Inbox of the same account.
- **Workspace check.** Browsing these entries uses the local workspace list. Each time the user taps *Save to Inbox* for a secondary workspace, Dayline checks with that account's server for up to five seconds. If the workspace is gone, the entry waits for the user to choose another Inbox. Without a reply, the open account can save offline using its local copy. If the server later accepts a task for a deleted workspace, the task appears in the account's default Inbox.
- **A widget action** is never applied. The list shows the task's title, what was tapped and when, and whether the task is open or completed now. The task may have changed on another device since, so the user changes it in the app and then clears the list.
- **A share whose task was already added** can still be offered, for example when the app could not note it at the time, or when the task arrives with the first sync of a new sign-in. *Save to Inbox* then changes nothing in the account, and what happens to the entry depends on the task as it is now:
  - The text was not edited, or the task has the edited text already: only the file goes.
  - The task has another text, or another Inbox was picked: Settings says that the changes weren't saved and that the task itself can be edited (`changesNotSaved`).
  - The task was deleted since: Settings says so, also without an edit (`deletedSince`). It is not restored, and no second task is made.

  In the last two cases the entry and the edited text stay on screen until the user discards them. A lock, a switch or quitting the app drops the edited text, which is held in memory only.
- **Discard…** deletes exactly the entries that were shown, after a question. It changes no task.
- **Why something still waits** is written below the entry: after a refused save in every window, after a refused discard in the window where it was tapped. The window in which the user decided also announces the same text to VoiceOver, once for each attempt. It never contains anything of the share. Nothing is announced after a lock or a switch, or once another share is shown.
- **Sign-out** counts them like before.

Right before a write the app checks again that the account is open and unlocked, that it hasn't signed out, and that the file still holds the entry that was shown. Anything that fails leaves the entry where it is. The task keeps the ID from the share sheet. An entry the account took in before is recognised by the ledger, the task or the command, and then only its file goes, also while it is on screen. It stays if the user edited it, is saving it or has not answered a message about it (`ShareReview.letGo(of:)`). A deleted task stays deleted. An account that has never synced on this device can't rule out a duplicate, so it adds nothing yet.

## When something goes wrong

| Case | Result |
| --- | --- |
| The account changed while the sheet was open | Nothing is saved. The sheet says so and keeps the text. |
| The address was removed while the sheet was open | Nothing is saved. The sheet changes to Copy Text. This is checked again under the folder's lock. |
| The account turned out to be encrypted while the sheet offered it as plain text | Nothing is saved. The sheet keeps the text and offers what is left ([details](#when-an-account-turns-out-to-be-encrypted)). |
| The account turned out not to be encrypted any more | A sheet that promised encryption never queues plain text. It offers the copy. |
| Save is tapped again after an error | Same task ID and command ID, so the file is replaced. A second task can't appear. |
| The write fails | The error is shown, with Copy Text below it. |
| The write is interrupted | Files are written atomically and hold only ciphertext. Leftovers are cleaned up the next time the app publishes the address or an account signs out. |
| The same share arrives twice, or the app ends before the file is removed | The intake checks the ledger, the account's task and its record of the command. A task in the Trash stays deleted even if the command has aged out. After a purge the command record can still prevent a duplicate. If all records are gone, the intake can no longer identify a retry. |
| The account is locked, or another one opens, during the intake | The session is asked before each share. A write that already began finishes, and the rest stays sealed. |
| The database or the ledger can't be written | The file stays and the next pass tries again. |
| The device is locked, so the Keychain can't be read | The address stays, because the key is safe. Nothing is opened until later. |
| Any other Keychain error, or a damaged key | The address goes and the sheet offers the copy. An existing item is never replaced, because it may still open waiting shares. |
| The text is too long | Encrypted values grow, so the limit is 49,111 bytes instead of 65,536 (`SyncValueSize.maximumBytesBeforeEncryption`). The sheet offers Shorten to Fit and Copy Text. |
| The title or note starts with `enc:` | The app's encryption refuses such text, so the sheet offers the copy. |

**Sign-out.** The question counts sealed shares without opening them. On confirmation, the app counts unsent changes and drafts again. If the total grew or became unreadable, it asks again. A question that warned about an unknown number still allows sign-out. The count cannot detect a change that replaces another one, or a background write after the recount.

The app also checks extension saves again under the folder lock. An additional share requires a new question. After confirmation the app retires the account under the same lock, so no later share can land. Its shares, address and key are deleted. 1.0 doesn't know sealed shares. If someone signs an account out there, its sealed shares stay until 1.1 runs again. 1.1 deletes them once the account is no longer on its list.

**Switching accounts.** Nothing an encrypted account has waiting blocks a switch. Only that account can open its sealed shares, and what was [saved before the encryption](#saved-before-the-encryption) waits for its return too. An ordinary account's saves in the plain queue have to be taken in first.

## Limits

- **Visible in the App Group folder:** the account's random local ID, the public key, and the number, times and size of the shares. The size reveals roughly how long the text is.
- **No proof of who sealed a share.** Anyone who can write to the App Group folder has the public key and could add an Inbox task. Such a writer could also replace the address with their own and read later shares, until the app writes its own address back. That takes code running as Dayline or one of its extensions, or other write access to the folder. The path can't read, change or complete existing tasks.
- **One key per sign-in.** It isn't replaced over time. Someone who gets the private key can open shares that are still waiting and any copies of earlier files.
- **A lost key can't be recovered.** Shares sealed to it stay in the folder and are counted at sign-out. After an unlocked intake, Settings → Account & Server shows how many shares could not be opened or added. The count combines `unopened` and `needsEditing` without showing text or identifiers. Locking or switching accounts clears it. Check the Inbox and share missing tasks again from their source. A device that can't read the key at all may not know the count yet.
- **Encryption turned on in the web app:** until the app hears of it, the account counts as an ordinary one here. As soon as the server says so to any request, not only to a sign-in, the account's list, names and destinations leave the folder and the share sheet saves nothing more for it as plain text ([architecture](architecture.md#widgets-and-extensions-wp-51), "Encryption turned on in the web app"). Sealed shares start with the new sign-in. Plain text saved for it before that stays readable in the App Group folder until the user [adds or discards it](#saved-before-the-encryption) or signs out. The app doesn't seal it afterwards. A file written by a build with another schema version can't be shown. It waits for that build or for sign-out.
- **Encryption turned off on the server:** shares that are still sealed are not converted. They stay until sign-out.
- **The app is closed during a switch:** the previous account's address can remain until the next launch. Shares saved then are sealed for that account, and wait for it.
- **Memory** isn't wiped. The text is in the extension while the sheet is open and in the app during the intake.
- **Copy Text** still puts readable text on this device's clipboard.
- **Builds without the Keychain entitlement,** such as local Mac debug builds, may not be able to store the key. They then offer the copy only.

## Tests

| Suite | Covers |
| --- | --- |
| `SealedShareTests` | envelope: round trip, binding to key, account and ID, only new tasks, damaged addresses |
| `SealedShareFolderTests` | folder: no readable text, retry, stale address, failed and interrupted writes, damaged files, counting, sign-out, size limit |
| `ShareModelTests` | sheet: save, retry, account or address changed meanwhile, copy fallback |
| `SealedShareIntakeTests` | intake: order, lock before and during a pass, duplicates with and without the ledger, failed writes, other accounts, lost key |
| `EarlierSavesTests`, `EarlierSavesSessionTests` | Saved before the encryption: nothing goes in by itself, adding and discarding, a lock before and during both, a restart, a switch, another server, a missing workspace, changed files, failed writes, entries taken in before. An edit to a share whose task is already there, was deleted since or is stored at the same moment is never reported as added and never vanishes. The session tests start with an ordinary account and turn on its encryption. |
| `SharedContainerEarlierSavesTests` | folder: looking changes no file, only the very entry is discarded |
| `EncryptedShareInboxTests` | session with real database files: address only after an unlock, restart, server switch, sign-out, Keychain errors. Every file is searched for the shared text. |
| `SignOutRecountTests` | Confirm a question after more changes, unreadable counts, another save or a switch to another account. |
| `LiveDeletedShareTests` | Retry after a ledger failure, deletion, a forgotten command or a purge, with the same IDs in another account. Also when the account was encrypted in between and the user adds the old share, and when its task arrives with the first sync only after the share was offered. |
| `ShareCaptureTests`, `ShareTargetsTests`, `WidgetWithheldTests` | An open or inactive account turns out to be encrypted while its database hangs or fails, at a launch and during a publication. The same for a single account without a choice, with its list still being published. A stale choice or an open sheet saves nothing, and the other account keeps its list and destinations. |
| `ReportedEncryptionTests`, `WithheldAccountsTests` | The encryption is turned on in the web app, and a sync, a token check, an Access login or an unfinished sign-in hears of it: the account's list, names and destinations go at once and stay out through a restart, a switch and late writes. Drafts, the outbox and queued saves stay. |
| `ShareReviewTests` | Show only the count for a sealed share and clear it when the session closes. |
| `SharedDraftSectionTests` (app, iOS) | The section in Settings in real windows, with invented data: whole text at three widths and at the largest text size, two windows, a lock with an open question, the next share, picking an Inbox, the due date of a task from Siri, no text that calls a waiting task shared. Each refusal has its own message in English and German. An edit stays with the message until it is discarded. A refused save is announced once, only in its window, and not after a lock, a lock and unlock or a change to the next share. |
| `EncryptionTests`, `CredentialStoreTests` | the size limit against the real encryption in both formats, and the protection of the new Keychain item |

The Swift package suites above ran on macOS on 23 December 2026. They
covered a restart with sealed files, switching accounts, signing out and a
lock during the check for an existing task. The intake left the share
waiting in that last case. Tests used a substitute for the device Keychain.

### The list in Settings, in the running app

Checked on 23 December 2026 with unsigned builds, invented data and headless simulators with iOS 27.2. No real account and no App Group was used.

- **App tests:** `SharedDraftSectionTests` passed on an iPhone 18 Pro and an 11-inch iPad Pro. All 262 app tests passed on the iPhone. On the iPad one test in `QuickAddTitleLayoutTests` failed at the largest text size in every run, also without the tests of this section. One in `PadWindowAccountTests` failed once while the Mac was busy and passed twice after that. Neither uses this section. The new tests failed when the matching code was taken out: the check before an announcement, the two messages for a share that was added before, and the extra lines at the largest text size.
- **Screens:** a temporary UI test, which is not in the repository, opened Settings → Account & Server with the real intake on a temporary folder and tasks in memory. It read the names of both fields and compared each message below the entry with the text handed to VoiceOver. It covered a refused save, a share whose task was added or deleted meanwhile, a refused and a successful discard, the widget changes, and a lock during a save and during a discard. iPhone in English and German, iPad in English, and both in German at the largest text size.
- **Mac:** the app builds. This version of the section was not opened there.
- **Before the messages for a share that was added before:** an earlier version (local commit `868639ac`, not merged by itself) passed its 5 tests on iPhone and iPad and all 257 app tests on iPhone. It was also looked at in English and German, at the largest text size on iPhone and iPad, and on the Mac in a window that was never on screen.

### Not checked

- The real Keychain, a locked device, the share sheet on iPhone, iPad and Mac, and VoiceOver.
- The translations of the new strings, by native speakers.
- The list of earlier saves in Settings on a device and with VoiceOver itself. The tests show which text is announced and when, not whether VoiceOver speaks it in full, for example while the question closes. A refused discard was only checked with the temporary UI test, because the app tests can't answer the question. A signed build has no simple way to leave such an entry behind, because the app takes the queue in at launch.

## Checking a signed build

Follow the [tester instructions](1.1-distribution.md#draft-tester-instructions) with disposable accounts. Also switch accounts with a share waiting, then unlock the original account. It should receive the task once. Repeat with a second share and start signing out. Confirm the warning counts the pending task, cancel, and check that the task still arrives. Use a fresh test installation to check Copy Text before a key has been provisioned.
