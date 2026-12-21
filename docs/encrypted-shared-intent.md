# Shared projects in encrypted accounts

Part of [issue 81](https://github.com/OpenTodoApp/dayline-todo/issues/81). Shared projects are never encrypted, so a shared change from an encrypted account is sent in plaintext. Before that happens, the app has to show that the user meant this exact change for this exact project. It also has to confirm that the account can still reach that project. Nothing described here is wired up yet. Ordinary accounts, the sync engine and the repository behave as before. The staged `EncryptedAccountTransport` still refuses any request that is not fully personal.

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

## Integration (parent work, not done here)

1. **Edit time.** Every write path that queues a change to a shared project must call `SharedIntentLedger.record` in the same write transaction, after all of the command's operations are inserted. This covers the repository commands, Quick Add, Apple integrations, extensions and background work. Use `.shared` only when the user is editing inside the shared project. Copying or moving personal content needs a consent the user gave for that project. When no consent can be obtained, leave the operations unrecorded: they stay blocked.
2. **Memberships.** In `EncryptedAccountTransport.exchange`, keep a `MembershipObservation(user:memberships:observedAt:)` taken from the previous successful answer for the same account. Do this only when `memberships` is not `nil`. Keep the observation in the transport's memory and discard it on lock, close and generation change. Never build one from the store. Call `reconcile` in the write transaction that applies the answer, with that answer's observation, and again without an observation when the account opens.
3. **Sending.** Replace the transport's "all personal" check with `authorizeShared` and pass `exchangeScope(for:)` to `EncryptedExchange.sending`. Send nothing unless `isAuthorized` is true. A first attempt without a fresh observation is refused. Send a pull without operations first (or plan only personal operations), then retry with the new observation.
4. **UI.** Show `refusals` (reason codes only) as blocked transfers. Offer the user a choice to confirm disclosure, discard the change or move it back.

## Remaining limitations

- Nothing can detect personal text that the user pastes into a shared task by hand. The ledger only knows what the write path declares. Copies made by the app are recognised only if they are in the same command.
- A move with `project_id` across a sharing boundary is never recorded, even with consent. The resolver blocks it as `crossesScopes`. Upstream moves content across sharing as a copy plus a deletion.
- A shared subproject under a shared parent reaches two projects and is refused as `ambiguousProject`. So is a task that moves between two shared projects while queued.
- Freshness relies on the device clock and on an observation taken in the current session. The store does not record when it applied memberships.
- Membership changes (members joining or leaving) do not invalidate records. A change of owner or role does, and so does the project disappearing from memberships.
- The ledger is one JSON value. Every recording, authorization and reconciliation reads the whole ledger and the whole outbox. This is acceptable for the staged path. Measure it before large queues use it.
- Records are lost if `sync_meta` is cleared (for example by a re-copy from cursor 0). Their operations then stay blocked until the user confirms them again.
- Only tests against the in-memory store and the existing resolver suite cover this so far. Test against SQLite, a second web client, revoked access and interrupted moves before enabling it.
