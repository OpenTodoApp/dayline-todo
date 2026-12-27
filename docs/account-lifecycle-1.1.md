# Account lifecycle for 1.1: late answers, refused sign-ins, the last account

Refs [#56](https://github.com/OpenTodoApp/dayline-todo/issues/56). This covers ordinary accounts: what happens when an answer arrives after the account it was asked for got a new token, was kept, or was removed. Encryption, the Watch and Quick Add were not changed.

The first 15 tests ran against the previous client and reported 17 issues. A separate test reproduced a stalled upload after a successful Access login. It uses the same profile guard as the ordinary client.

## Fixed

| Before | Now |
| --- | --- |
| The sign-in prompt closed after a successful Access login, but the client still refused the pending sync. | The client invalidates earlier profile checks after login. A new profile check must pass before the pending change is sent. |
| A request was still on its way with the old token when the user signed in again. Its rejection marked the account as signed out and paused sync, right after the sign-in. The same happened with an old Access login. | A rejection counts only for the credential the account uses now. A request that is safe to repeat is sent again with the new one. |
| Sync was still storing such a rejection when the user signed in again, or had stored it and the app hadn't heard of it yet. The app then marked the renewed account and paused sync. The same happened with a new Access login and with a launch check that accepted the token. | The app first lets the syncs from before the sign-in end. It then sends the failed changes again and follows the sync status anew, so only an error with the new credential counts, even when it is the same error. |
| An Access login was being checked while the account got a new token. A late rejection marked the new token as rejected. If the account was removed while the login was open, its token could still be sent before it was deleted. | The answer counts only while the account is stored and uses that token. A removed account sends nothing. |
| A launch check that accepted an old token could clear the rejection of a newer one. | It leaves the newer rejection alone. |
| An account stored without a user ID asked whether a sign-in replaces it. If it learned its ID while the question was open and the sign-in was its own, confirming kept the account but retired it for the extensions for good. | It gets the new token, keeps everything and is not retired. |

## Covered by tests

- **Refused or cancelled sign-in, answered late:** the server belongs to another account, the sign-in was closed during the check, the question was cancelled, or the Access login was closed. Both servers use the same user, task and command IDs. A stays open with its credentials, unsent changes, three kinds of drafts, widget save and folder. B keeps its own. The next launch finds the same.
- **Last account removed:** no credentials, folders, list entries or queued saves are left, and both IDs are retired. The same user's next sign-in gets a new ID and starts empty. A late sync answer or Access login changes nothing for it.
- **Real rejections still count:** a new token that is turned down as well asks for a sign-in and keeps the change.
- **Rejections reported after the sign-in:** the account stays active with a new token, after a second sign-in during the first one's retry, with a new Access login and after an accepted launch check. The same holds for a locked encrypted account. Each of these also runs with a server that turns down the new credential, which asks for a sign-in. An account that was closed or signed out in the meantime is left alone, and what else a sync learns about the account is recorded while it runs.

## Interrupted sign-out

Refs [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). Confirming a sign-out, or replacing the account with another one, first retires the account for the extensions (`SharedContainer.retire`). That can't be undone. Only then is the sign-out written to the account list. If the app ended in between, or the list couldn't be written, the next launch opened the account again with Share and the widgets refused for good.

The confirmation is now written to the account list before the account is retired (`AccountList.confirmedSignOuts`). If that write fails, nothing is retired and the account stays signed in. A launch compares the confirmation with the retirement record before it shows any account:

| Confirmed | Retirement record | What the launch does |
| --- | --- | --- |
| yes | retired | Finishes the sign-out. The account is never opened. Nothing could be saved for it since. |
| yes | not retired | Keeps the account and everything in it, and drops the confirmation. |
| yes | can't be read now | Treats the account list as unavailable: nothing is shown, written or deleted. It looks again when the app becomes active, or with Retry. |
| yes | damaged, or no shared folder | Keeps the account, but opens it only once the confirmation is off the disk. A later launch can't act on it. |
| no | retired | Keeps the account and changes nothing. Builds before #56 also left this for accounts that were kept, so it doesn't prove a sign-out. |

Whenever the account is kept, the notice "You're still signed in" warns that widgets and sharing may be unavailable. Retry asks the sign-out question again with a fresh count. If the account is already closed and cleanup failed, “Sign-out isn't finished” offers to retry cleanup. A retirement is never taken back, and an account ID in the retirement record alone never deletes an account or its data. In the App Group folder, what a retired account has waiting goes once a readable account list no longer names it, for example after a sign-out on 1.0 ([Returning to 1.0](architecture.md#returning-to-10)).

A confirmation is not written for an account that is already retired, or while the retirement record can't be read. The old retirement would look like proof of the new confirmation.

An account list with a confirmation has `version` 3. Older builds can't read it and leave everything alone, instead of opening the account. It goes back to the previous format as soon as the sign-out is recorded.

Only version 3 may contain the confirmation fields. It must specify
whether the previous list was a multi-account list, name at least one
account to sign out and name only accounts present in the list. A list
with several accounts cannot declare itself single. The decoder rejects
inconsistent records before recovery can remove an account.
`MultiAccountStorageTests.malformedConfirmation` exercises both older
formats, two missing fields and a conflicting account count.

### Limits

- **No shared folder** (unsigned builds): there is no confirmation. If the list can't be written, the notice offers Retry while the app runs. A launch before that lists the account again, without its credentials.
- **The retirement record never becomes readable:** together with a confirmation, all accounts on the device stay unavailable, not only the one being signed out.
- **After Cancel:** the notice stays until the next launch if the account was confirmed but not retired, and for good if it was retired.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'InterruptedSignOutTests|MultiAccountStorageTests|SharedContainerSignOutTests'
swift test --package-path Packages/OpenTodoKit --filter 'LateAccountAnswerTests|KeptAccountTests|LastAccountRemovalTests|RenewedAccountRejectionTests'
```

The tests use invented accounts, an in-memory credential store, temporary SQLite files and a scripted network. All 16 lifecycle tests passed with the fixes, including an Access retry that sent the pending edit and emptied the original account’s queue. The wider sign-in and combined-list run reported 315 tests, including one opt-in server case skipped by default. The interrupted sign-out tests and `RenewedAccountRejectionTests` came later and are not part of these numbers.

## Still open

- **A new credential that is turned down right away:** if a sync was already waiting when the user signed in again, its rejection is left to the retry that follows it. If that retry gets no answer, for example because the connection was lost in between, the app asks for a sign-in with the next sync instead.
- **Profile check before a sync:** when that request is the late one, the status can say "timed out" until the next run, which follows at once.
- **Live updates:** a stream opened with the old token waits for its normal retry.
- **On a device:** the real Keychain, a signed build, and adding, reconnecting and removing servers with VoiceOver and the keyboard.
