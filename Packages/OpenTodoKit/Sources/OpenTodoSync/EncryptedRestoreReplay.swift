import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Which registers an encrypted account sends again after a server restore (issue #81).
///
/// A changed `generation` queues every stored register again. The encrypted transport sends a
/// request whole or not at all, so one such op it cannot place or write holds back every
/// change of the account. Nobody typed these ops, so those it would refuse are taken out again
/// in the same transaction.
///
/// An entity is replayed whole or not at all: a task sent without its repeat rule would come
/// back as one that never repeats. It is replayed only when
/// - the resolver proves it personal, counting every project as shared that was shared before
///   the restore or is now. A shared register is never replayed: the ledger holds no intent
///   for it, and nothing here may stand in for the user's approval;
/// - the transport writes each of its registers, and the sealed value fits its limit;
/// - none of its queued ops failed for good, which the transport refuses to send past.
///
/// Only the ops the reset itself queued are removed, by ID. Registers, rows and every op that
/// was queued before, with or without a command, stay as they are. The checks on sending are
/// unchanged and decide about each op again.
enum EncryptedRestoreReplay {
    /// `AccountIdentity.encryptionMarker` (OpenTodoRepository).
    static let encryptionMarkerKey = "requires_encrypted_sync"

    /// Call it after the answer's acknowledgements and refusals are settled, so that it judges
    /// the registers and the outbox the next request is planned from.
    ///
    /// - Parameters:
    ///   - reemitted: what ``LocalStoreTransaction/resetForNewGeneration(_:now:)`` returned.
    ///   - known: the shared projects the engine knew before this answer, `nil` when it knew none.
    ///   - directory: the team directory from before this answer replaced it.
    ///   - answered: this answer's `memberships`, `nil` when it lists none.
    ///   - unfiled: what ``UnfiledTasks/proven(in:)`` returned before the reset.
    static func withhold(
        _ reemitted: [PendingOp], known: Set<String>?, directory: [ProjectMembership],
        answered: [SyncResponse.Membership]?, unfiled: Set<String> = [], in tx: any LocalStoreTransaction
    ) throws {
        guard !reemitted.isEmpty, try tx.syncMetadata(encryptionMarkerKey) != nil else { return }
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try Evidence(
            store: StoreScopeEvidence(tx, pending: pending, unfiled: unfiled),
            shared: sharedProjects(known: known, directory: directory, answered: answered))

        // A held op is no verdict: its entity waits as a whole and is sent once it is released.
        let held = Set(try HeldOps.current(in: tx).map(\.id))
        var withheld = Set(pending.filter { $0.status.isFailed && !held.contains($0.id) }.map(\.entity))

        let deviceID = try tx.syncCheckpoint().deviceID
        var planned: [(entity: EntityRef, op: SyncOp)] = []
        for op in reemitted {
            if EncryptedScopeResolver.supportsEntity(op.entity.kind.rawValue),
                let wire = OutboxBatchPlanner.wireOp(op, deviceID: deviceID)
            {
                planned.append((op.entity, wire))
            } else {
                withheld.insert(op.entity)
            }
        }
        // Without a recorded user the resolver proves nothing, and nothing is replayed.
        let resolution = try EncryptedScopeResolver.resolve(
            planned.map { $0.op }, owner: evidence.storeAccountUserID() ?? "", evidence: evidence)
        for (entity, op) in planned where !withheld.contains(entity) {
            if resolution.decision(for: op) != .personal || !isWritten(op) { withheld.insert(entity) }
        }
        try tx.removePendingOps(reemitted.filter { withheld.contains($0.entity) }.map(\.id))
    }

    /// Every project shared before the restore or now. `nil`, which proves no project
    /// personal, when either side is unknown: a listed project without an ID could be any.
    private static func sharedProjects(
        known: Set<String>?, directory: [ProjectMembership], answered: [SyncResponse.Membership]?
    ) -> Set<String>? {
        guard var shared = known, let answered else { return nil }
        shared.formUnion(directory.map(\.projectID.rawValue))
        for entry in answered {
            guard let id = entry.projectId, !id.isEmpty else { return nil }
            shared.insert(id)
        }
        return shared
    }

    /// Whether the transport writes `op` in the personal scope.
    private static func isWritten(_ op: SyncOp) -> Bool {
        #if canImport(CryptoKit)
        do {
            guard let text = try EncryptedExchange.outboundText(op, destination: .personal) else { return true }
            let limit =
                OutboxBatchPlanner.documentFields.contains(op.field)
                ? OutboxBatchPlanner.maximumDocumentValueBytes : OutboxBatchPlanner.maximumValueBytes
            // The planner's allowance for sealing, never less than an envelope takes.
            let bytes = text.utf8.count
            return bytes + bytes / 3 + 100 <= limit
        } catch {
            return false
        }
        #else
        // Nothing can be sealed here, so nothing personal may be queued for sending.
        return false
        #endif
    }

    /// The store's evidence with ``sharedProjects(known:directory:answered:)`` in place of its
    /// memberships, which name one side of the restore only.
    private struct Evidence: ScopeEvidence {
        let store: StoreScopeEvidence
        let shared: Set<String>?

        func storeAccountUserID() throws -> String? { try store.storeAccountUserID() }
        func sharedProjectIDs() -> Set<String>? { shared }
        func confirmedValue(of entity: ScopeEntity, field: String) throws -> JSONValue? {
            try store.confirmedValue(of: entity, field: field)
        }
        func isConfirmed(_ entity: ScopeEntity) throws -> Bool { try store.isConfirmed(entity) }
        func confirmedLinks(of entity: ScopeEntity) throws -> [String: JSONValue]? {
            try store.confirmedLinks(of: entity)
        }
        func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue] {
            try store.queuedValues(of: entity, field: field)
        }
        func isKnownWithoutProject(_ entity: ScopeEntity) throws -> Bool {
            try store.isKnownWithoutProject(entity)
        }
    }
}
