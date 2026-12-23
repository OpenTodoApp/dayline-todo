#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// Copies of a move between two shared projects of an encrypted account that can be neither sent
/// nor reviewed (issue #81): the upload got no answer, so the server may have them, and then the
/// account lost the destination or the destination got another owner.
///
/// The encrypted transport sends a request whole or not at all, and a revoked approval never comes
/// back. A review needs the project with the owner the user confirmed. So such copies would hold
/// back every other upload of the account for good. They are left out of each request instead, and
/// stay in the outbox exactly as they are: nothing is dropped, approved again, or taken for sent or
/// unsent.
///
/// **Which copies.** Derived anew for each request, and never stored:
/// - every waiting op of a command is a copy the user approved for one shared project. A move out of
///   the personal scope has the originals' deletions in the same command and is not covered;
/// - each of these approvals was revoked;
/// - the memberships the store applied last don't list the project, or not with that owner.
///
/// Once the project is back with the same owner the copies are planned again. The transport refuses
/// them, and the usual review (``BlockedUploadGroup``) can offer them. A role that no longer allows
/// the change keeps that review all along.
///
/// **What waits with them.** Whatever would be split or would point at something the server may not
/// have:
/// - every other change of the same items, and each command that made one of them, whole;
/// - what refers to a copy, or to an item that is only created by a waiting change: subtasks,
///   reminders and comments, with their commands.
///
/// The account's settings never wait. The manual order of Today can name a copy, but it is the
/// user's own and holds only IDs. If a command could only stay whole by holding the settings back,
/// nothing is left out and the upload pauses as before.
///
/// **A running move** is left alone until it ends (``beginMove(_:)``). It takes copies that never
/// left the device back itself, and the proof for that (``SyncEngine/unpostedAttempts``) is gone
/// once a run completes without them.
package enum RevokedMoveCopies {
    /// The `sync_meta` key: the moves the user was told about, while any of their ops waits.
    static let key = "isolated_move_copies"

    /// The moves running in this process. After a restart none is.
    private static let running = Mutex<Set<CommandID>>([])

    /// Call it before the copies of `command` are queued, and ``endMove(_:)`` when the move is over,
    /// however it ended.
    package static func beginMove(_ command: CommandID) {
        running.withLock { _ = $0.insert(command) }
    }

    package static func endMove(_ command: CommandID) {
        running.withLock { _ = $0.remove(command) }
    }

    /// The items whose ops stay out of the request planned now. The first time a move is among them
    /// the user is told once (``StoppedMoves``), also if they dismiss that or the project comes and
    /// goes.
    static func isolate(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        let (moves, entities) = try current(in: tx)
        try announce(moves, in: tx)
        return entities
    }

    // MARK: - Finding them

    private static func current(
        in tx: any LocalStoreTransaction
    ) throws -> (moves: Set<CommandID>, entities: Set<EntityRef>) {
        let lost = try lostApprovals(in: tx)
        guard !lost.isEmpty else { return ([], []) }
        // A refused op is over. It neither goes out nor holds anything back.
        let pending = try tx.pendingOps(.all, limit: nil).filter { !$0.status.isRejected }
        var byCommand: [CommandID: [PendingOp]] = [:]
        for op in pending {
            if let command = op.commandID { byCommand[command, default: []].append(op) }
        }
        let moves = Set(
            byCommand.filter { _, ops in ops.allSatisfy { lost[$0.id.rawValue]?.matches($0) == true } }.keys
        ).subtracting(running.withLock { $0 })
        guard !moves.isEmpty else { return ([], []) }
        let copies = Set(moves.flatMap { byCommand[$0] ?? [] }.map(\.entity))
        guard let entities = try waiting(with: copies, pending: pending, byCommand: byCommand, in: tx) else {
            return ([], [])
        }
        return (moves, entities)
    }

    /// The revoked approvals of copies whose project is gone or has another owner, by op ID. Empty
    /// for an account that is not encrypted and whenever its records can't be trusted.
    private static func lostApprovals(in tx: any LocalStoreTransaction) throws -> [String: SharedIntent] {
        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            try tx.syncMetadata(BlockedTextDiscardCheck.encryptionMarkerKey)
                == BlockedTextDiscardCheck.encryptionMarkerValue,
            let ledger = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data), ledger.version == 1,
            try tx.syncMetadata(StoreScopeEvidence.accountUserIDKey) == Data(ledger.account.user.utf8)
        else { return [:] }
        let revoked = ledger.intents.filter { _, intent in
            guard intent.revokedAt != nil, intent.entity.kind == EntityKind.task.rawValue,
                case .disclosedPersonal(let consent) = intent.origin
            else { return false }
            return consent.user == ledger.account.user && consent.projectID == intent.projectID
        }
        guard !revoked.isEmpty, let owners = try owners(in: tx) else { return [:] }
        return revoked.filter { _, intent in owners[intent.projectID] != intent.ownerID }
    }

    /// The owner of each shared project by the last applied memberships; `nil` before any were
    /// applied, or when the stored copies of them disagree. A project without a known owner is left
    /// out: a review could not be offered for it either.
    private static func owners(in tx: any LocalStoreTransaction) throws -> [String: String]? {
        let directory = try TeamDirectory.read(tx)
        guard let listed = try SyncMetadata.read(tx).sharedProjects,
            listed == Set(directory.map(\.projectID.rawValue))
        else { return nil }
        var owners: [String: String] = [:]
        for membership in directory { owners[membership.projectID.rawValue] = membership.ownerID?.rawValue }
        return owners
    }

    /// `copies` and everything that has to wait with them, or `nil` when that would include the
    /// account's settings.
    private static func waiting(
        with copies: Set<EntityRef>, pending: [PendingOp], byCommand: [CommandID: [PendingOp]],
        in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef>? {
        let settings = UserPreferences.entity.kind
        let byEntity = Dictionary(grouping: pending, by: \.entity)
        var references: [EntityRef: Set<EntityRef>] = [:]
        for op in pending where op.entity.kind != settings {
            for target in BlockedUploadGroupCheck.entities(namedBy: op) {
                references[target, default: []].insert(op.entity)
            }
        }
        var found: Set<EntityRef> = []
        var expanded: Set<CommandID> = []
        var open = Array(copies)
        while let entity = open.popLast() {
            guard found.insert(entity).inserted else { continue }
            guard entity.kind != settings else { return nil }
            for command in (byEntity[entity] ?? []).compactMap(\.commandID) where expanded.insert(command).inserted {
                open += (byCommand[command] ?? []).map(\.entity)
            }
            // The server has any other item already, so what refers to it can go.
            if try copies.contains(entity) || tx.fieldRegisters(of: entity).isEmpty {
                open += references[entity] ?? []
            }
        }
        return found
    }

    // MARK: - Telling the user

    private static func announce(_ moves: Set<CommandID>, in tx: any LocalStoreTransaction) throws {
        let stored = try tx.syncMetadata(key).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        guard !stored.isEmpty || !moves.isEmpty else { return }
        let known = Set(stored.map { CommandID($0) })
        let kept = try known.filter { try !tx.pendingOps(.command($0), limit: 1).isEmpty }
        if !moves.isSubset(of: known) { try StoppedMoves.record(in: tx) }
        let current = kept.union(moves)
        guard current != known else { return }
        try tx.setSyncMetadata(
            current.isEmpty ? nil : JSONCoding.encode(current.map(\.rawValue).sorted()), for: key)
    }
}
#endif
