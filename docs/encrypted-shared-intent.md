# Shared projects in encrypted accounts

Part of [issue 81](https://github.com/OpenTodoApp/dayline-todo/issues/81). Shared projects are never encrypted, so a shared change from an encrypted account is sent in plaintext. Before that happens, the app has to show that the user meant this exact change for this exact project. It also has to confirm that the account can still reach that project. The development transport checks the ledger on each attempt. Only the confirmed operations below record intent in the opt-in Debug session. Other shared edits remain blocked.

The code lives in `OpenTodoSync/EncryptedSharedIntent.swift` and builds on the resolver in `EncryptedScope.swift`. The tests are in `OpenTodoSyncTests/EncryptedSharedIntentTests.swift`.

## How it works

- **Intent ledger.** `SharedIntentLedger` keeps one record per outbox operation in the account's own store (`sync_meta` under the key `encrypted_shared_intents`). Each record stores the operation ID, the entity, the field, the clock, the device and a SHA-256 digest of the raw value. It also stores the local account, the server, the server user, the target project, that project's owner as the cached memberships named it, the origin of the content and when it was recorded. Values themselves are never copied into the ledger.
- **Recording.** `record(_:in:origin:account:at:tx:)` writes all records or none. It requires that:
  - the store is bound to the account's server user, and the ledger is readable and belongs to the same account;
  - every operation is queued once and resolves to the shared target project and no other project;
  - the cached memberships name the project's owner.
- **Origins.** `.shared` is for content written directly in the project. It is accepted only at the moment of editing: the operation has never been attempted and was queued less than 60 seconds ago. It is also refused when another operation in the same command is personal or unresolved, as in a copy followed by deletion of the personal original. Personal content needs `.disclosedPersonal(DisclosureConsent)`. The consent must come from the same user, for the same project, no later than the recording, and must not name one of the recorded entities as its source. Recording the same intent twice has no effect. A different intent under an existing operation ID is refused.
- **Authorizing.** `EncryptedOutbox.authorizeShared(_:user:observation:now:)` repeats the checks of `resolve(_:user:)` (checkpoint, account, exact pending operations, held operations) in the same read transaction. It then calls `SharedIntentLedger.authorize`. The request is authorized only if the resolver resolved every operation. Each shared operation also needs:
  - a record for the same account that still matches the queued operation exactly;
  - a record that is not revoked;
  - an entity that resolves to the intended project alone;
  - valid consent, if the content is personal;
  - a `MembershipObservation` from this account's user that is at most 5 minutes old, not from the future, not older than the record, and identical to the memberships the store applied (the project list, and each project's role and owner);
  - the project listed in that observation with the same owner and a role (viewers may only send comments).
  An operation that has a record but now resolves as personal is refused as `scopeChanged`. Any refusal makes `exchangeScope(for:)` return `.unresolved` for every operation, so `EncryptedExchange.sending` sends nothing.
- **Reconciling.** `reconcile(account:observation:in:)` deletes records for operations that are no longer queued or no longer match. It deletes everything when the account differs or the ledger cannot be read. It permanently revokes records whose project a newer observation no longer lists, or lists with a different owner. A later invitation does not restore them. The ledger key is removed once it is empty.

## Integration

1. **Edit time.** The opt-in account repository asks before copying a personal task into a shared project. The sheet identifies the task, destination and subtree size. Only an explicit answer for this presentation can authorize the move. The repository rebuilds the typed write plan with fixed IDs and timestamps and compares it in the write transaction, including destination name, owner and account. A mismatch or failed ledger write cancels the transaction. Only copy operations receive disclosure records.

   **Undo and redo.** When every operation is still pending with zero attempts and the copy has no dependent edits, undo removes the copy, its queued operations and its approvals in the same transaction. The original is restored from the remaining local and server values. Redo builds a fresh copy from the current original and asks again. A dependent edit blocks local removal until resolved. If sync has already claimed the move, the copy may reach the server. Undo then uses the original consent only to trash the same copies under the same owner. Redo asks again and rechecks the originals and copies before restoring them.

   **Text edits.** A title or notes edit in a shared task requires its own confirmation. The repository checks the previous text, proposed fields, account, owner, project and queued values before recording approval. An unsent edit can be cancelled locally. An inverse that would send text requires new confirmation for that text and the same destination. A refusal leaves the edit available for another undo attempt.

   **Remaining work.** Every write path that queues a change to a shared project must call `SharedIntentLedger.record` in the same write transaction, after all of the command's operations are inserted. This covers the repository commands, Quick Add, Apple integrations, extensions and background work. Use `.shared` only when the user is editing inside the shared project. Copying or moving personal content needs a consent the user gave for that project. When no consent can be obtained, leave the operations unrecorded: they stay blocked.
2. **Memberships.** The engine keeps the observation inside one sync run. It is bound to the session that opened that run and becomes usable only after the final page commits. A lock, sign-out or new unlock invalidates the session. A changed server generation clears the ledger. The transaction that applies each answer also reconciles records for this account.
3. **Sending.** The development transport calls `authorizeShared` before sending. With a recorded intent but stale memberships the engine can pull without sending operations, then replan from the updated store. Missing permissions cannot trigger an endless refresh loop. An unknown role blocks disclosure. Viewers may only comment. Editors cannot change the project itself.
4. **UI.** The Debug session reports unconfirmed scope, unsupported edits, invalid content and oversized values without including any task data. A reply that fails verification covers the account and leaves the cursor and outbox untouched. Sync counts a submitted request even if its reply fails verification. Operations refused before submission do not count as sent. Retry is available. Recovery by discarding a change or moving it back remains open.

## Remaining limitations

- Nothing can detect personal text that the user pastes into a shared task by hand. The ledger only knows what the write path declares. Copies made by the app are recognised only if they are in the same command.
- A move with `project_id` across a sharing boundary is never recorded, even with consent. The resolver blocks it as `crossesScopes`. Upstream moves content across sharing as a copy plus a deletion.
- A shared subproject under a shared parent reaches two projects and is refused as `ambiguousProject`. So is a task that moves between two shared projects while queued.
- Freshness relies on the device clock and on an observation taken in the current session. The store does not record when it applied memberships.
- Membership changes (members joining or leaving) do not invalidate records. An owner change or disappearance revokes the record. A role change is checked on each attempt.
- The ledger is one JSON value. Every recording, authorization and reconciliation reads the whole ledger and the whole outbox. This is acceptable for the staged path. Measure it before large queues use it.
- Records are lost if `sync_meta` is cleared (for example by a re-copy from cursor 0). Their operations then stay blocked until the user confirms them again.
- The SQLite tests include simulated responses and a disposable OpenTodo server with an owner, an editor and revoked access. Test interrupted moves and conflicts in the interactive web client before release.
