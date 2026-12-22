# Account lifecycle for 1.1: late answers, refused sign-ins, the last account

Refs [#56](https://github.com/OpenTodoApp/dayline-todo/issues/56). This covers ordinary accounts: what happens when an answer arrives after the account it was asked for got a new token, was kept, or was removed. Encryption, the Watch and Quick Add were not changed.

The first 15 tests ran against the previous client and reported 17 issues. A separate test reproduced a stalled upload after a successful Access login. It uses the same profile guard as the ordinary client.

## Fixed

| Before | Now |
| --- | --- |
| The sign-in prompt closed after a successful Access login, but the client still refused the pending sync. | The client invalidates earlier profile checks after login. A new profile check must pass before the pending change is sent. |
| A request was still on its way with the old token when the user signed in again. Its rejection marked the account as signed out and paused sync, right after the sign-in. The same happened with an old Access login. | A rejection counts only for the credential the account uses now. A request that is safe to repeat is sent again with the new one. |
| An Access login was being checked while the account got a new token. A late rejection marked the new token as rejected. If the account was removed while the login was open, its token could still be sent before it was deleted. | The answer counts only while the account is stored and uses that token. A removed account sends nothing. |
| A launch check that accepted an old token could clear the rejection of a newer one. | It leaves the newer rejection alone. |
| An account stored without a user ID asked whether a sign-in replaces it. If it learned its ID while the question was open and the sign-in was its own, confirming kept the account but retired it for the extensions for good. | It gets the new token, keeps everything and is not retired. |

## Covered by tests

- **Refused or cancelled sign-in, answered late:** the server belongs to another account, the sign-in was closed during the check, the question was cancelled, or the Access login was closed. Both servers use the same user, task and command IDs. A stays open with its credentials, unsent changes, three kinds of drafts, widget save and folder. B keeps its own. The next launch finds the same.
- **Last account removed:** no credentials, folders, list entries or queued saves are left, and both IDs are retired. The same user's next sign-in gets a new ID and starts empty. A late sync answer or Access login changes nothing for it.
- **Real rejections still count:** a new token that is turned down as well asks for a sign-in and keeps the change.

## Tests

```sh
swift test --package-path Packages/OpenTodoKit --filter 'LateAccountAnswerTests|KeptAccountTests|LastAccountRemovalTests'
```

The tests use invented accounts, an in-memory credential store, temporary SQLite files and a scripted network. All 16 lifecycle tests passed with the fixes, including an Access retry that sent the pending edit and emptied the original account’s queue. The wider sign-in and combined-list run reported 315 tests, including one opt-in server case skipped by default.

## Still open

- **A rejection just before the new sign-in:** if sync has already recorded it but the app has not shown it yet, it can still mark the renewed account. Signing in once more clears it.
- **Profile check before a sync:** when that request is the late one, the status can say "timed out" until the next run, which follows at once.
- **Live updates:** a stream opened with the old token waits for its normal retry.
- **On a device:** the real Keychain, a signed build, and adding, reconnecting and removing servers with VoiceOver and the keyboard.
