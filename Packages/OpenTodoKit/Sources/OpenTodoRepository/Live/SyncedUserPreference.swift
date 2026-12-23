import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// A string field of the account's `user_prefs` row (``UserPreferences/entity``) that this
/// client also writes: Settings' "Complete subtasks with parent" (issue #148,
/// ``CompleteSubtasksPreference``), "Show tasks assigned to others" (issue #159,
/// ``TodayAssigneesPreference``) and the list of apps whose links may open (issue #120,
/// ``AppLinksPreference``). Each is written as one ordinary op on that row, as the web
/// app does (upstream web/src/lib/userPrefs.ts v1.15.0), and arrives from other devices
/// through sync as a register.
enum SyncedUserPreference {
    /// The field's string value: a change made on this device and not confirmed yet wins
    /// over the stored register, so a switch applies at once, offline too. A refused change
    /// does not count: the server's value stands. `nil` without a value and for a value
    /// that is not a string.
    static func value(of field: String, in store: any LocalStore) async throws -> String? {
        try await store.read { tx in try value(of: field, in: tx) }
    }

    /// The same inside a transaction, for a change that depends on the current value.
    static func value(of field: String, in tx: any LocalStoreTransaction) throws -> String? {
        let unconfirmed = try tx.pendingOps(.entity(UserPreferences.entity), limit: nil)
            .filter { $0.field == field && !$0.status.isRejected }
            .max { $0.sequence < $1.sequence }
        let stored = try unconfirmed?.value ?? tx.fieldRegister(UserPreferences.entity, field: field)?.value
        guard let stored else { return nil }
        return try? JSONDecoder().decode(String.self, from: stored)
    }

    /// The op that writes `value` to `field`.
    static func op(_ field: String, _ value: String) throws -> LocalOp {
        LocalOp(entity: UserPreferences.entity, field: field, value: try JSONEncoder().encode(value))
    }

    /// Queues `op` without a command: it is not undoable, and a final refusal drops it, so the
    /// server's value stands. An earlier change of the same field that was never handed to the
    /// network is replaced rather than sent as well.
    ///
    /// - Throws: ``StructureError/notAllowed`` on an encrypted account, which cannot send
    ///   preferences yet (``EncryptedWriteGuard``). An earlier change then stays as it is.
    static func queue(_ op: LocalOp, now: Date, in tx: any LocalStoreTransaction) throws {
        guard try EncryptedWriteGuard.refusal(of: [op], in: tx) == nil else { throw StructureError.notAllowed }
        let unsent = try tx.pendingOps(.entity(op.entity), limit: nil).filter {
            $0.field == op.field && $0.attempts == 0 && !$0.status.isRejected
        }
        try tx.removePendingOps(unsent.map(\.id))
        try tx.applyLocalChange(LocalChange(ops: [op], now: now))
    }
}

/// The account's `user_prefs.today_assignees` (issue #159), as ``LiveRepository`` reads it
/// for ``Repository/showsOthersTasks()`` and writes it for
/// ``Repository/setShowsOthersTasks(_:)``.
///
/// "The option SHALL be a synced preference of the account, `user_prefs.today_assignees`:
/// `all` turns it on; empty, `mine` and any other value read as off and SHALL not be
/// rewritten. Choosing the item SHALL write one operation locally first: it SHALL work
/// offline, reach the account's other devices with sync and converge by last-writer-wins"
/// (upstream openspec/specs/task-assignment/spec.md v1.15.0). The web app writes `"all"` or
/// `"mine"` (`setOthersTasksShown`, web/src/lib/userPrefs.ts); the server keeps it as a
/// string field of `user_prefs` (internal/sync/ops.go).
enum TodayAssigneesPreference {
    /// The register's field name.
    static let field = "today_assignees"

    /// `true` only for the string `"all"`.
    static func showsOthersTasks(in store: any LocalStore) async throws -> Bool {
        try await SyncedUserPreference.value(of: field, in: store) == "all"
    }

    /// The op that writes the choice: `"all"` shows others' tasks, `"mine"` hides them.
    static func op(shows: Bool) throws -> LocalOp {
        try SyncedUserPreference.op(field, shows ? "all" : "mine")
    }
}
