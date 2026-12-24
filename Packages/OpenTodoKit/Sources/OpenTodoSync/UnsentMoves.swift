#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// The queued moves of tasks that were planned for a request but never handed to the network
/// (issue #81).
///
/// A project can become shared while a private task waits to be moved into it. The move can then
/// never be sent, and it holds back every other upload. The user can discard it
/// (``BlockedUploadGroup``), but only when the server cannot have it: a server never sends a device
/// its own changes back, so nothing would show that the task is in the shared project after all.
///
/// `PendingOp.attempts` doesn't tell. It rises when a request is planned, before the transport reads
/// the profile and checks the permissions, and a paused upload is planned again on every sync. So
/// the moves of the first plan are noted here in the same transaction, and taken off the list in a
/// transaction of their own right before the request leaves (``SyncSubmission/submit()``). Only then
/// does ``UnfiledTasks`` take them for sent as well. A move that was planned but isn't listed may
/// have been sent. So may one with more attempts than the list counted: another version planned it.
///
/// Only transports that say when a request leaves can prove this (``SubmissionCheckingTransport``).
/// Kept in `sync_meta` of the account's own store: IDs and counts only.
struct UnsentMoves: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "unsent_moves"

    /// The attempts of each move, none of which left the device.
    private var attempts: [String: Int] = [:]

    /// Whether `op` says where a task lives. Only these decide on its sharing scope.
    static func isMove(_ op: PendingOp) -> Bool {
        op.entity.kind == .task
            && (op.field == TaskField.projectID.rawValue || op.field == TaskField.parentID.rawValue)
    }

    /// Whether no request with `op` ever left this device.
    func contains(_ op: PendingOp) -> Bool { op.attempts == 0 || attempts[op.id.rawValue] == op.attempts }

    /// A record that does not decode proves nothing.
    static func read(_ tx: any LocalStoreTransaction) throws -> UnsentMoves {
        guard let data = try tx.syncMetadata(key) else { return UnsentMoves() }
        return (try? JSONDecoder().decode(UnsentMoves.self, from: data)) ?? UnsentMoves()
    }

    private func write(replacing stored: UnsentMoves, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(attempts.isEmpty ? nil : JSONCoding.encode(self), for: Self.key)
    }

    /// Notes the moves of `batch`, which holds the counts from before planning raised them.
    ///
    /// - Parameter isSubmitted: the transport calls ``SyncSubmission/submit()`` before a request leaves.
    /// - Returns: the moves of `batch` on the list. ``submit(_:in:)`` has to run before they leave.
    static func plan(
        _ batch: [PendingOp], isSubmitted: Bool, in tx: any LocalStoreTransaction
    ) throws -> Set<OpID> {
        let moves = batch.filter(isMove)
        guard !moves.isEmpty else { return [] }
        let stored = try read(tx)
        var record = stored
        let ids = Set(moves.map(\.id.rawValue))
        // Those that left the outbox in another way.
        record.attempts = try record.attempts.filter { try ids.contains($0.key) || tx.pendingOp(OpID($0.key)) != nil }
        for op in moves {
            record.attempts[op.id.rawValue] = isSubmitted && stored.contains(op) ? op.attempts + 1 : nil
        }
        try record.write(replacing: stored, in: tx)
        return Set(moves.map(\.id).filter { record.attempts[$0.rawValue] != nil })
    }

    /// `ops` are about to leave. From here on the server may have them.
    ///
    /// - Throws: ``SyncPreflightError/withdrawn`` when a move left the outbox after it was planned: the
    ///   user discarded it in another session on the same store. The review promised that nothing of it
    ///   is sent, so the request has to be planned again without it.
    static func submit(_ ops: [PendingOp], in tx: any LocalStoreTransaction) throws {
        guard try ops.filter(isMove).allSatisfy({ try tx.pendingOp($0.id) != nil }) else {
            throw SyncPreflightError.withdrawn
        }
        let stored = try read(tx)
        var record = stored
        for op in ops { record.attempts[op.id.rawValue] = nil }
        try record.write(replacing: stored, in: tx)
        try UnfiledTasks.noteMoves(ops, in: tx)
    }
}
#endif
