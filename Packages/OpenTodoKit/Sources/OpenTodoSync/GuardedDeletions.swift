#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// One planned upload. An error before handoff proves that even a request marked as
/// attempted in the outbox did not leave the device. Never infer that from a timeout.
package final class SyncSubmission: Sendable {
    private let started = Mutex(false)
    private let check: (@Sendable () async throws -> Void)?
    package let guardedDeletion: Bool

    /// - Parameter check: what has to be stored before the request leaves, `nil` for nothing.
    init(guardedDeletion: Bool, check: (@Sendable () async throws -> Void)?) {
        self.guardedDeletion = guardedDeletion
        self.check = check
    }

    var wasSubmitted: Bool { started.withLock { $0 } }

    /// The last session check failed inside the body validator, before the client could send.
    package func stoppedBeforeSending() { started.withLock { $0 = false } }

    package func submit() async throws {
        try Task.checkCancellation()
        try await check?()
        started.withLock { $0 = true }
    }
}

/// Encrypted sessions can still refuse a planned request before the network call.
/// Give them the last check, after verifying the account, permissions and encoded size.
package protocol SubmissionCheckingTransport: MembershipAwareTransport {
    func exchange(
        _ request: SyncRequest, observation: MembershipObservation?, session: UUID,
        submission: SyncSubmission?
    ) async throws -> SyncResponse
}

/// Deletions that are sent only while what they delete is still what was checked when they were
/// queued (issue #81): the originals of a move between two shared projects of an encrypted
/// account, and the copies when it is undone.
///
/// The move checks everything before it queues them. They can wait after that, for example while
/// the app is suspended or closed, and a later pull can bring an edit, a subtask or a comment
/// that the copies don't have. So the deletions of one command are recorded here as a unit
/// (`sync_meta`, in the transaction that queues them) with a digest of what they delete:
/// - every confirmed or queued field of the tasks, with its clock, `deleted_at` included;
/// - every live subtask that isn't deleted with them;
/// - their comments, the user's own reminders and time entries.
///
/// **Order.** A waiting unit is left out of every request, so the next one pulls. Once a pull is
/// complete the unit is compared. An unchanged unit goes in the next request, alone and at most
/// ``checkLifetime`` later, after it was compared once more. A run that stops in between checks
/// again.
///
/// **Cancelling.** When anything differs, the server was restored, the tasks that take their place
/// are gone, or the approval to delete no longer holds, all deletions of the unit leave the outbox
/// and the tasks show their current state again. What others changed stays, and so does every
/// other queued change.
///
/// **Only what was never submitted.** A pull never returns this device's own ops, so a deletion
/// that may have reached the server is never cancelled: this device would not learn that it was
/// stored. Attempts don't tell the two apart, because the engine counts one before the encrypted
/// transport has checked the request. After a lost answer the same IDs can be retried only
/// after another pull and comparison. A stale uncertain request loses approval and remains
/// queued for review. It can neither erase a new edit nor silently reverse a confirmed deletion.
package enum GuardedDeletions {
    /// The `sync_meta` key.
    static let key = "guarded_deletions"
    /// How long after a complete pull a unit may be sent without another one.
    static let checkLifetime: TimeInterval = 60

    package enum Failure: Error, Equatable {
        /// The command's ops are not all unsent task deletions with an approval.
        case notDeletions
    }

    enum Phase: Codable, Hashable, Sendable {
        /// Not compared since it was queued, or since the last page of an unfinished pull.
        case waiting
        /// Unchanged after a complete pull at this time (Unix milliseconds).
        case checked(at: Int64)
        /// Handed to the client for submission. Its outcome is not known yet.
        case submitted
    }

    struct Unit: Codable, Hashable, Sendable {
        var command: CommandID
        /// In outbox order.
        var ops: [OpID]
        /// The tasks that take the place of the deleted ones.
        var kept: [TaskID]
        /// ``GuardedDeletions/digest(of:in:)``, never a value itself.
        var digest: String
        var phase = Phase.waiting
        /// A previous submission has no answer. A refusal of a retry cannot disprove it.
        var uncertain: Bool?
        var keptProject: ProjectID?
        var keptOwner: String?

        /// The ops that still wait for a verdict of the server.
        func queued(in tx: any LocalStoreTransaction) throws -> [PendingOp] {
            try ops.compactMap { try tx.pendingOp($0) }.filter { !$0.status.isRejected }
        }

        /// Whether all of `queued` can be sent now.
        func isSendable(_ queued: [PendingOp]) -> Bool {
            queued.count == ops.count && queued.allSatisfy(\.status.isSendable)
        }
    }

    // MARK: - Recording

    /// Guards the deletions queued as `command`. Call it in the transaction that queued and
    /// approved them, once everything else about them was checked.
    ///
    /// - Parameter kept: the tasks that hold the content afterwards.
    package static func record(
        _ command: CommandID, keeping kept: [TaskID], in tx: any LocalStoreTransaction
    ) throws {
        let ops = try tx.pendingOps(.command(command), limit: nil)
        guard !ops.isEmpty, ops.count <= OutboxBatchPlanner.serverMaximumOps, Set(ops.map(\.entity)).count == ops.count,
            ops.allSatisfy({
                $0.entity.kind == .task && $0.field == TaskField.deletedAt.rawValue && $0.attempts == 0
                    && $0.status.isSendable && SharedIntentLedger.isTombstone($0.value)
            }), try areApproved(ops, in: tx)
        else { throw Failure.notDeletions }
        guard let first = kept.first, let project = try tx.task(first)?.projectID,
            let owner = try TeamDirectory.read(tx).first(where: { $0.projectID == project })?.ownerID?.rawValue,
            !owner.isEmpty
        else { throw Failure.notDeletions }
        let unit = Unit(
            command: command, ops: ops.map(\.id), kept: kept, digest: try digest(of: ops, in: tx),
            keptProject: project, keptOwner: owner)
        try write(try read(tx).filter { $0.command != command } + [unit], in: tx)
    }

    // MARK: - Planning

    /// The unit to send in the request planned now, and the tasks whose ops stay out of it.
    /// An earlier run may have stopped just after its pull. Start with a new one in that case.
    ///
    /// - Parameters:
    ///   - pullOnly: the engine plans such a request only right after the transport refused the
    ///     last one before it submitted anything.
    ///   - closed: entities no request may touch (``ExchangePlan/closedEntities(in:)``). A unit
    ///     with one of them waits whole.
    static func plan(
        in tx: any LocalStoreTransaction, now: Date, pullOnly: Bool, pulled: Bool, excluding closed: Set<EntityRef>
    ) throws -> (ready: [PendingOp], waiting: Set<EntityRef>) {
        let units = try read(tx)
        guard !units.isEmpty else { return ([], []) }
        let held = Set(try HeldOps.current(in: tx).map(\.id))
        var ready: [PendingOp] = []
        var waiting: Set<EntityRef> = []
        var left: [Unit] = []
        for var unit in units {
            let queued = try unit.queued(in: tx)
            guard !queued.isEmpty else { continue }
            if unit.phase == .submitted {
                // Ops that failed without being held were refused with their whole request.
                let wasRefused = queued.allSatisfy { $0.status.isFailed && !held.contains($0.id) }
                if !pullOnly && !wasRefused { unit.uncertain = true }
                unit.phase = .waiting
            }
            let approved = try areApproved(queued, in: tx)
            if unit.uncertain == true, !approved, try allRevoked(queued, in: tx) {
                // Revocation is permanent. A transferred project is isolated and announced
                // by RevokedMoveCopies. Otherwise let the ordinary group review see the ops.
                continue
            }
            guard queued.count == unit.ops.count, approved else {
                try cancel(unit, queued: queued, at: now, in: tx)
                continue
            }
            if pulled, !pullOnly, ready.isEmpty, isFresh(unit.phase, now: now), unit.isSendable(queued),
                closed.isDisjoint(with: queued.map(\.entity))
            {
                guard try isUnchanged(unit, queued: queued, in: tx) else {
                    try cancel(unit, queued: queued, at: now, in: tx)
                    continue
                }
                // Keep the entire tree together, even with a smaller soft batch size.
                ready = queued
            } else {
                waiting.formUnion(queued.map(\.entity))
            }
            left.append(unit)
        }
        if left != units { try write(left, in: tx) }
        return (ready, waiting)
    }

    /// Keep a planned batch cancellable through the account and membership checks. Once
    /// handed to the client, only its reply can establish that the server stored nothing.
    static func submit(_ sent: [PendingOp], at now: Date, in tx: any LocalStoreTransaction) throws {
        var units = try read(tx)
        guard let index = units.firstIndex(where: { $0.ops == sent.map(\.id) }),
            isFresh(units[index].phase, now: now)
        else { throw SyncPreflightError.refreshMemberships }
        let unit = units[index]
        let queued = try unit.queued(in: tx)
        guard unit.isSendable(queued), try areApproved(queued, in: tx),
            try isUnchanged(unit, queued: queued, in: tx)
        else { throw SyncPreflightError.refreshMemberships }
        units[index].phase = .submitted
        try write(units, in: tx)
    }

    /// Only when the latest handoff was stopped before the POST or explicitly refused.
    /// Keep the uncertainty of any earlier attempt.
    static func notDelivered(_ sent: [PendingOp], in tx: any LocalStoreTransaction) throws {
        var units = try read(tx)
        guard !units.isEmpty else { return }
        let ids = sent.map(\.id)
        guard let index = units.firstIndex(where: { $0.phase == .submitted && $0.ops == ids }) else { return }
        let queued = try units[index].queued(in: tx)
        guard queued.count == sent.count, zip(queued, sent).allSatisfy({ $0.attempts == $1.attempts + 1 })
        else { return }
        units[index].phase = .waiting
        try write(units, in: tx)
    }

    /// Only for a size check or an explicit refusal of the entire request. A partial reply,
    /// timeout or lost answer cannot prove that none of the deletions reached the server.
    static func refused(_ sent: [PendingOp], at now: Date, in tx: any LocalStoreTransaction) throws {
        var units = try read(tx)
        let ids = sent.map(\.id)
        guard let index = units.firstIndex(where: { $0.ops == ids }) else { throw Failure.notDeletions }
        let unit = units.remove(at: index)
        let queued = try unit.queued(in: tx)
        guard queued.map(\.id) == ids else { throw Failure.notDeletions }
        try cancel(unit, queued: queued, at: now, in: tx)
        try write(units, in: tx)
    }

    /// Whether a unit can go in the next request, and the tasks whose ops still wait.
    ///
    /// - Parameter closed: as for ``plan(in:now:pullOnly:pulled:excluding:)``.
    static func state(
        in tx: any LocalStoreTransaction, excluding closed: Set<EntityRef>
    ) throws -> (isReady: Bool, waiting: Set<EntityRef>) {
        var isReady = false
        var waiting: Set<EntityRef> = []
        for unit in try read(tx) where unit.phase != .submitted {
            let queued = try unit.queued(in: tx)
            if case .checked = unit.phase, unit.isSendable(queued), closed.isDisjoint(with: queued.map(\.entity)) {
                isReady = true
            }
            waiting.formUnion(queued.map(\.entity))
        }
        return (isReady, waiting)
    }

    // MARK: - Answers

    /// A purge removes pending ops too. Withdraw the whole unsent deletion before the
    /// purge so it cannot silently erase the last evidence that the move was stopped.
    static func beforePurge(_ purged: Set<EntityRef>, at now: Date, in tx: any LocalStoreTransaction) throws {
        guard !purged.isEmpty else { return }
        let units = try read(tx)
        var left: [Unit] = []
        for unit in units {
            let queued = try unit.queued(in: tx)
            if unit.phase != .submitted, queued.contains(where: { purged.contains($0.entity) }) {
                try cancel(unit, queued: queued, at: now, in: tx)
            } else {
                left.append(unit)
            }
        }
        if left != units { try write(left, in: tx) }
    }

    /// Takes in one applied answer: call it once its ops, purges and refusals are stored and the
    /// touched rows are derived.
    ///
    /// - Parameters:
    ///   - sent: the ops of the request it answers.
    ///   - complete: `true` when the pull reached the end of the server's log.
    ///   - restored: the server was restored from a backup, which may lack the kept tasks.
    static func settle(
        sent: [PendingOp], complete: Bool, restored: Bool = false, at date: Date, in tx: any LocalStoreTransaction
    ) throws {
        let units = try read(tx)
        guard !units.isEmpty else { return }
        let answered = Set(sent.map(\.id))
        var left: [Unit] = []
        for var unit in units {
            let queued = try unit.queued(in: tx)
            guard !queued.isEmpty else { continue }
            if unit.phase == .submitted {
                guard unit.ops.contains(where: { answered.contains($0) }) else {
                    left.append(unit)
                    continue
                }
                // Once the server settled one of them, the others finish what it began.
                guard queued.count == unit.ops.count else { continue }
                // An answer that settled none (a rate limit, a skewed clock) stored none.
                unit.phase = .waiting
            }
            if restored {
                try cancel(unit, queued: queued, at: date, in: tx)
                continue
            }
            if complete {
                guard try isUnchanged(unit, queued: queued, in: tx) else {
                    try cancel(unit, queued: queued, at: date, in: tx)
                    continue
                }
                unit.phase = .checked(at: JSONCoding.milliseconds(date))
            } else {
                unit.phase = .waiting
            }
            left.append(unit)
        }
        if left != units { try write(left, in: tx) }
    }

    // MARK: - Checks

    private static func isFresh(_ phase: Phase, now: Date) -> Bool {
        guard case let .checked(at) = phase else { return false }
        return (0...Int64(checkLifetime * 1_000)).contains(JSONCoding.milliseconds(now) - at)
    }

    private static func isUnchanged(
        _ unit: Unit, queued: [PendingOp], in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard queued.count == unit.ops.count, let project = unit.keptProject, let owner = unit.keptOwner,
            try tx.projectDeletedAt(project) == nil, try tx.project(project)?.isArchived == false,
            try TeamDirectory.read(tx).first(where: { $0.projectID == project })?.ownerID?.rawValue == owner
        else { return false }
        for id in unit.kept {
            guard let task = try tx.task(id), task.projectID == project, !task.isDeleted else { return false }
        }
        return try digest(of: queued, in: tx) == unit.digest
    }

    /// Whether every op still has the approval it was queued with. The ledger never renews one,
    /// so without it the transport would refuse the op, and everything sent with it, for good.
    private static func areApproved(_ ops: [PendingOp], in tx: any LocalStoreTransaction) throws -> Bool {
        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            let ledger = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data)
        else { return false }
        return ops.allSatisfy { op in
            guard let intent = ledger.intents[op.id.rawValue] else { return false }
            return intent.revokedAt == nil && intent.matches(op)
        }
    }

    private static func allRevoked(_ ops: [PendingOp], in tx: any LocalStoreTransaction) throws -> Bool {
        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            let ledger = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data), ledger.version == 1
        else { return false }
        return ops.allSatisfy { op in
            guard let intent = ledger.intents[op.id.rawValue] else { return false }
            return intent.revokedAt != nil && intent.matches(op)
        }
    }

    /// The fields that attach something to a task.
    private static let links: [(kind: EntityKind, field: String)] = [
        (.task, TaskField.parentID.rawValue), (.comment, CommentField.taskID.rawValue),
        (.reminder, ReminderField.taskID.rawValue), ("time_entry", "task_id"),
    ]

    /// The server writes these when a reminder fires. They say nothing about the task.
    private static let deliveryFields: Set<String> = [
        ReminderField.deliveredAt.rawValue, ReminderField.dismissedAt.rawValue,
    ]

    /// The state of the tasks `deletions` delete and of everything attached to them, as if
    /// `deletions` were not queued. A queued change counts like a confirmed one with the same
    /// clock, so an acknowledgement changes nothing.
    private static func digest(of deletions: [PendingOp], in tx: any LocalStoreTransaction) throws -> String {
        let own = Set(deletions.map(\.id))
        let tasks = Set(deletions.map(\.entity.id))
        let others = try tx.pendingOps(.all, limit: nil).filter { !own.contains($0.id) }
        let pending = Dictionary(grouping: others, by: \.entity)
        func winners(_ entity: EntityRef) throws -> [String: FieldRegister] {
            RowMaterializer.winners(registers: try tx.fieldRegisters(of: entity), pending: pending[entity] ?? [])
        }
        func isAttached(_ value: Data) -> Bool {
            guard let id = try? JSONDecoder().decode(String.self, from: value) else { return false }
            return tasks.contains(id)
        }

        var states: [EntityRef: [String: FieldRegister]] = [:]
        for deletion in deletions { states[deletion.entity] = try winners(deletion.entity) }
        for (kind, field) in links {
            var linked = Set(
                try tx.fieldRegisters(kind: kind, field: field).filter { isAttached($0.value) }.map(\.entity))
            for op in others where op.entity.kind == kind && op.field == field && isAttached(op.value) {
                linked.insert(op.entity)
            }
            for entity in linked where states[entity] == nil {
                let state = try winners(entity)
                guard let link = state[field], isAttached(link.value) else { continue }
                // A subtask that was in the Trash before stays there.
                if kind == .task, let deletion = state[TaskField.deletedAt.rawValue],
                    SharedIntentLedger.isTombstone(deletion.value)
                {
                    continue
                }
                states[entity] = state
            }
        }

        var lines: [[String]] = []
        for (entity, state) in states.sorted(by: { $0.key < $1.key }) {
            for (field, register) in state.sorted(by: { $0.key < $1.key }) {
                if entity.kind == .reminder, deliveryFields.contains(field) { continue }
                lines.append([
                    entity.kind.rawValue, entity.id, field, String(register.ts), register.device,
                    SharedIntent.digest(register.value),
                ])
            }
        }
        return SharedIntent.digest(JSONCoding.encode(lines))
    }

    // MARK: - Cancelling

    /// Takes `queued` out of the outbox again and derives the tasks' rows without them. Their
    /// approvals go with the next reconciliation of the ledger.
    private static func cancel(
        _ unit: Unit, queued: [PendingOp], at now: Date, in tx: any LocalStoreTransaction
    ) throws {
        if unit.uncertain == true {
            // Dropping these ops could hide a server-side deletion. Retrying them could
            // erase someone else's later edit. Leave the verdict to the group review.
            try SharedIntentLedger.withdrawApproval(for: queued, at: now, in: tx)
            try StoppedMoves.record(in: tx)
            return
        }
        try tx.removePendingOps(queued.map(\.id))
        try tx.cancelIfEmpty([unit.command])
        let tasks = Set(queued.map(\.entity))
        // A task that was never deleted can lack a confirmed `deleted_at`.
        let defaults = Dictionary(uniqueKeysWithValues: tasks.map { ($0, Set([TaskField.deletedAt.rawValue])) })
        _ = try ExchangeApplier.materialize(tasks, purged: [], refusedFields: defaults, in: tx)
        try StoppedMoves.record(in: tx)
    }

    // MARK: - Storage

    /// An unreadable record must never turn a protected deletion into an ordinary upload.
    static func read(_ tx: any LocalStoreTransaction) throws -> [Unit] {
        guard let data = try tx.syncMetadata(key) else { return [] }
        return try JSONDecoder().decode([Unit].self, from: data)
    }

    private static func write(_ units: [Unit], in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(units.isEmpty ? nil : JSONCoding.encode(units), for: key)
    }
}
#endif
