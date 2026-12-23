import Foundation
import OpenTodoModel
import OpenTodoPersistence

extension LocalStructure {
    /// Whether `op` waits and never left this device: it was never planned, or every attempt is
    /// proven to have ended before anything was posted (``SyncEngine/unpostedAttempts``). The
    /// count must match exactly. One attempt more may be on the wire right now.
    static func isUnsent(_ op: PendingOp, unposted: [OpID: Int]) -> Bool {
        op.status == .pending && (op.attempts == 0 || unposted[op.id] == op.attempts)
    }
}

#if canImport(CryptoKit)
extension LocalStructure {
    /// What ``withdrawUnsentCopies(_:writes:copies:unposted:account:in:)`` did.
    package enum CopyWithdrawal: Sendable, Hashable {
        /// Every copy is gone, and none of them ever left this device.
        case complete
        /// Some copies may be on the server. The others could never be sent, and those are gone.
        case remainder
        /// Nothing was changed.
        case kept
    }

    /// Takes back the copies of a move between shared projects that ended early (issue #81), so
    /// that copies nobody received cannot hold back every later upload of the account.
    ///
    /// Either all of them, when none was ever posted, or, once a request was split and part of
    /// the command went out, only the copies that can never follow. The originals are not
    /// touched: `writes` must hold nothing but the copies.
    ///
    /// - Parameter copies: the copy of each original, by the original's ID.
    /// - Throws: ``LocalStoreError/commandNotCancellable(_:)`` when a copy was edited or something
    ///   was attached to it. Roll back then: that work stays queued with the copy.
    package static func withdrawUnsentCopies(
        _ command: CommandID, writes: [FieldWrite], copies: [String: String], unposted: [OpID: Int],
        account: SharedIntentAccount, in tx: any LocalStoreTransaction
    ) throws -> CopyWithdrawal {
        let result: CopyWithdrawal
        if try cancelLocalCopy(command, writes: writes, copies: copies, unposted: unposted, in: tx) {
            result = .complete
        } else if try dropRevokedCopies(
            command, writes: writes, copies: copies, unposted: unposted, account: account, in: tx)
        {
            result = .remainder
        } else {
            return .kept
        }
        try SharedIntentLedger.reconcile(account: account, observation: nil, in: tx)
        return result
    }

    /// Drops the copies of `command` that are still whole here, were never posted and lost their
    /// approval. A revoked approval never comes back, so no later sync could send them.
    ///
    /// A copy the server may have, one with an edit of its own and one that can still be sent
    /// stay. So do all of them when something else waits that belongs to one of them.
    private static func dropRevokedCopies(
        _ command: CommandID, writes: [FieldWrite], copies: [String: String], unposted: [OpID: Int],
        account: SharedIntentAccount, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let revoked = Set(
            try SharedIntentLedger.intents(for: account, in: tx).filter { $0.revokedAt != nil }.map(\.opID))
        guard !revoked.isEmpty else { return false }
        let pending = try tx.pendingOps(.all, limit: nil)
        let queued = Dictionary(grouping: pending, by: \.entity)
        let fields = Dictionary(grouping: writes, by: \.id)
        var dropped: [PendingOp] = []
        for copy in Set(copies.values) {
            let entity = EntityRef.task(TaskID(copy))
            let ops = queued[entity] ?? []
            let isWhole = !ops.isEmpty && ops.count == fields[copy]?.count
            let isUnsendable = ops.allSatisfy { op in
                op.commandID == command && isUnsent(op, unposted: unposted) && revoked.contains(op.id.rawValue)
            }
            guard isWhole, isUnsendable, try tx.fieldRegisters(of: entity).isEmpty else { continue }
            dropped += ops
        }
        let gone = Set(dropped.map(\.entity.id))
        let isReferenced = pending.contains { op in
            guard ["parent_id", "task_id"].contains(op.field),
                !(op.entity.kind == .task && gone.contains(op.entity.id)),
                let target = try? JSONDecoder().decode(String.self, from: op.value)
            else { return false }
            return gone.contains(target)
        }
        guard !dropped.isEmpty, !isReferenced else { return false }
        // Refused, not cancelled: part of the command was sent, so it must never copy again.
        try tx.markOpsRejected(dropped.map { OpRejection(opID: $0.id, reason: "forbidden") })
        try tx.removePendingOps(dropped.map(\.id))
        for id in gone { try tx.removeTask(TaskID(id)) }
        return true
    }
}
#endif
