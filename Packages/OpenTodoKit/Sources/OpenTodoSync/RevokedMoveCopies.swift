#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// Changes of a move between two shared projects of an encrypted account that can be neither sent
/// nor reviewed (issue #81): the upload got no answer, so the server may have them, and then the
/// account lost the project they are for or that project got another owner. These are the copies in
/// the destination, and the steps recorded with ``recordStep(_:in:)``: the originals' deletion, and
/// for an undo the originals' restoration and the copies' deletion.
///
/// The encrypted transport sends a request whole or not at all, and a revoked approval never comes
/// back. A review needs the project with the owner the user confirmed. So such changes would hold
/// back every other upload of the account for good. They are left out of each request instead, and
/// stay in the outbox exactly as they are: nothing is dropped, approved again, or taken for sent or
/// unsent.
///
/// **Which changes.** Derived anew for each request, and never stored:
/// - every waiting op of a command is a copy the user approved for one shared project, or every one
///   belongs to the step recorded for that command. A move out of the personal scope has the
///   originals' deletions in the same command and is not covered;
/// - each of these approvals was revoked;
/// - the memberships the store applied last don't list the project, or not with that owner.
///
/// A step is recorded because its ops don't show what they are: any deletion or restoration of a
/// shared task looks the same. Without a record they are never left out.
///
/// Once the project is back with the same owner the changes are planned again. The transport refuses
/// them, and the usual review (``BlockedUploadGroup``) can offer them. A role that no longer allows
/// the change keeps that review all along.
///
/// A deletion that was never submitted is not left out either: ``GuardedDeletions`` takes it back.
///
/// **What waits with them.** Whatever would be split or would point at something the server may not
/// have:
/// - every other change of the same items, and each command that made one of them, whole;
/// - what refers to a copy, or to an item that is only created by a waiting change: subtasks,
///   reminders and comments, with their commands. The server has the tasks of a recorded step, so
///   what refers to those can go.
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
    /// The `sync_meta` key: the recorded steps, while any of their ops waits.
    static let stepsKey = "shared_move_steps"

    package enum Failure: Error, Equatable {
        /// The command's ops are not all unsent, approved deletions, or all restorations, of tasks
        /// of one shared project.
        case notMoveStep
    }

    /// One deletion or restoration of a move, queued as a command of its own.
    private struct Step: Codable, Equatable {
        var command: CommandID
        /// An op added to the command later is no part of the step.
        var ops: [OpID]
    }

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

    // MARK: - Recording steps

    /// Records that `command` deletes or restores the tasks of a move between two shared projects.
    /// Call it in the transaction that queued and approved its ops. The record goes by itself once
    /// none of them waits any more.
    package static func recordStep(_ command: CommandID, in tx: any LocalStoreTransaction) throws {
        let ops = try tx.pendingOps(.command(command), limit: nil)
        guard !ops.isEmpty, let data = try tx.syncMetadata(SharedIntentLedger.key),
            let ledger = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data)
        else { throw Failure.notMoveStep }
        let approvals = ops.compactMap { ledger.intents[$0.id.rawValue] }
        guard approvals.count == ops.count, Set(approvals.map(\.projectID)).count == 1,
            Set(approvals.map(\.origin)).count == 1, zip(ops, approvals).allSatisfy({ isStep($0, approvedBy: $1) })
        else { throw Failure.notMoveStep }
        let others = try recordedSteps(tx).filter { $0.command != command }
        try write(others + [Step(command: command, ops: ops.map(\.id))], in: tx)
    }

    private static func isStep(_ op: PendingOp, approvedBy intent: SharedIntent) -> Bool {
        guard op.entity.kind == .task, op.field == TaskField.deletedAt.rawValue, op.attempts == 0,
            op.status.isSendable, intent.revokedAt == nil, intent.matches(op)
        else { return false }
        switch intent.origin {
        case .removedFromShared: return SharedIntentLedger.isTombstone(op.value)
        case .shared: return !SharedIntentLedger.isTombstone(op.value)
        case .disclosedPersonal: return false
        }
    }

    /// The command of each recorded op. Forgets the steps of which nothing waits any more: the
    /// server settled them, or they were taken back, discarded or purged.
    private static func waitingSteps(in tx: any LocalStoreTransaction) throws -> [OpID: CommandID] {
        let recorded = try recordedSteps(tx)
        guard !recorded.isEmpty else { return [:] }
        let waiting = try recorded.filter { step in
            try step.ops.contains { id in
                guard let op = try tx.pendingOp(id) else { return false }
                return op.commandID == step.command && !op.status.isRejected
            }
        }
        if waiting != recorded { try write(waiting, in: tx) }
        var commands: [OpID: CommandID] = [:]
        for step in waiting {
            for id in step.ops { commands[id] = step.command }
        }
        return commands
    }

    /// An unreadable record counts as none: nothing is left out for it, and the sync goes on.
    private static func recordedSteps(_ tx: any LocalStoreTransaction) throws -> [Step] {
        guard let data = try tx.syncMetadata(stepsKey) else { return [] }
        return (try? JSONDecoder().decode([Step].self, from: data)) ?? []
    }

    private static func write(_ steps: [Step], in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(steps.isEmpty ? nil : JSONCoding.encode(steps), for: stepsKey)
    }

    // MARK: - Planning

    /// The items whose ops stay out of the request planned now. The first time a move is among them
    /// the user is told once (``StoppedMoves``), also if they dismiss that or the project comes and
    /// goes.
    static func isolate(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        let (moves, entities) = try current(steps: waitingSteps(in: tx), in: tx)
        try announce(moves, in: tx)
        return entities
    }

    // MARK: - Finding them

    /// - Parameter steps: the command of each recorded op.
    private static func current(
        steps: [OpID: CommandID], in tx: any LocalStoreTransaction
    ) throws -> (moves: Set<CommandID>, entities: Set<EntityRef>) {
        let lost = try lostApprovals(steps: steps, in: tx)
        guard !lost.isEmpty else { return ([], []) }
        // A refused op is over. It neither goes out nor holds anything back.
        let pending = try tx.pendingOps(.all, limit: nil).filter { !$0.status.isRejected }
        var byCommand: [CommandID: [PendingOp]] = [:]
        for op in pending {
            if let command = op.commandID { byCommand[command, default: []].append(op) }
        }
        // Deletions that were never submitted are taken back, with their own notice.
        let unsent = Set(
            try GuardedDeletions.read(tx).filter { $0.phase != .submitted && $0.uncertain != true }.map(\.command))
        let moves = Set(
            byCommand.filter { command, ops in
                ops.allSatisfy { op in
                    lost[op.id.rawValue]?.matches(op) == true && steps[op.id, default: command] == command
                }
            }.keys
        ).subtracting(running.withLock { $0 }).subtracting(unsent)
        guard !moves.isEmpty else { return ([], []) }
        let ops = moves.flatMap { byCommand[$0] ?? [] }
        let copies = Set(ops.filter { steps[$0.id] == nil }.map(\.entity))
        guard
            let entities = try waiting(
                with: Set(ops.map(\.entity)), copies: copies, pending: pending, byCommand: byCommand, in: tx)
        else { return ([], []) }
        return (moves, entities)
    }

    /// The revoked approvals of copies and recorded steps whose project is gone or has another
    /// owner, by op ID. Empty for an account that is not encrypted and whenever its records can't be
    /// trusted.
    private static func lostApprovals(
        steps: [OpID: CommandID], in tx: any LocalStoreTransaction
    ) throws -> [String: SharedIntent] {
        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            try tx.syncMetadata(BlockedTextDiscardCheck.encryptionMarkerKey)
                == BlockedTextDiscardCheck.encryptionMarkerValue,
            let ledger = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data), ledger.version == 1,
            try tx.syncMetadata(StoreScopeEvidence.accountUserIDKey) == Data(ledger.account.user.utf8)
        else { return [:] }
        let revoked = ledger.intents.filter { id, intent in
            guard intent.revokedAt != nil, intent.entity.kind == EntityKind.task.rawValue else { return false }
            switch intent.origin {
            case .disclosedPersonal(let consent):
                return consent.user == ledger.account.user && consent.projectID == intent.projectID
            case .removedFromShared, .shared:
                return steps[OpID(id)] != nil
            }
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

    /// `items` and everything that has to wait with them, or `nil` when that would include the
    /// account's settings.
    ///
    /// - Parameter copies: those of `items` the server may not have.
    private static func waiting(
        with items: Set<EntityRef>, copies: Set<EntityRef>, pending: [PendingOp],
        byCommand: [CommandID: [PendingOp]], in tx: any LocalStoreTransaction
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
        var open = Array(items)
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
