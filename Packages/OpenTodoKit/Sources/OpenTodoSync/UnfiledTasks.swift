import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The tasks of an encrypted account of which the server's whole log names no project (issue #81).
///
/// OpenTodo 1.25.1 logs no `project_id` for a task made over REST with only a title, nor for a note
/// turned into a task. Such a task is in the Inbox, and nothing here ever says so. The same gap is
/// there while the page that names the project is still missing, and then the task can belong to a
/// shared project. So a missing `project_id` counts as "no project" only when all of this holds:
///
/// - this device read the log of the server's current generation without a gap, from its start to
///   the stored cursor, and the last answer said that nothing follows (``isComplete``);
/// - the task's creation came in it (``arrived``);
/// - this device never sent a project for the task that the server did not confirm or refuse
///   (``moved``): the server doesn't send a device its own changes back, so no pull shows them;
/// - the task has no place that a restore left open (``proven(in:)``).
///
/// `SyncMetadata.firstCopyComplete` says none of this: it stays `true` during a later pull of
/// several pages. The record names the exact place in the log it belongs to instead. A page stored
/// by a version that doesn't know the record moves that place on, so the record no longer counts.
/// Then the log is read from its start once more, if the store has such a task at all.
///
/// Nothing is written for the task or sent about it: ``EncryptedScopeResolver`` asks, and every
/// other relationship still decides before this does. Kept in `sync_meta` of the account's own
/// store, in the transaction of the answer: IDs only.
struct UnfiledTasks: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "unfiled_tasks"

    /// A place in the server's log. Catch-up pages move only `backfillAck` on.
    struct Position: Codable, Hashable, Sendable {
        var generation: String?
        var cursor: Int64
        var backfillAck: Int64

        var isStart: Bool { cursor == 0 && backfillAck == 0 }

        static func start(of generation: String?) -> Position {
            Position(generation: generation, cursor: 0, backfillAck: 0)
        }

        /// Where the store is now.
        static func current(in tx: any LocalStoreTransaction) throws -> Position {
            let checkpoint = try tx.syncCheckpoint()
            return Position(
                generation: checkpoint.generation, cursor: checkpoint.cursor,
                backfillAck: try SyncMetadata.read(tx).backfillAck)
        }
    }

    /// How far the log was read, `nil` when that is not known.
    private(set) var position: Position?
    /// Nothing followed the last answer.
    private(set) var isComplete = false
    /// The tasks whose creation the log brought, without those that have a project by now.
    private(set) var arrived: Set<String> = []
    /// The IDs of the ops this device sent a project of a task with, by task, until the server
    /// confirms one or refuses all.
    private(set) var moved: [String: Set<String>] = [:]

    /// A record that does not decode proves nothing, and the next complete pull makes a new one.
    static func read(_ tx: any LocalStoreTransaction) throws -> UnfiledTasks {
        guard let data = try tx.syncMetadata(key) else { return UnfiledTasks() }
        return (try? JSONDecoder().decode(UnfiledTasks.self, from: data)) ?? UnfiledTasks()
    }

    private func write(replacing stored: UnfiledTasks, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(JSONCoding.encode(self), for: Self.key)
    }

    private static func isKept(in tx: any LocalStoreTransaction) throws -> Bool {
        try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) != nil
    }

    // MARK: - The proof

    /// The tasks that are in no project unless a register says otherwise.
    static func proven(in tx: any LocalStoreTransaction) throws -> Set<String> {
        let record = try read(tx)
        guard record.isComplete, let position = record.position, position.generation != nil,
            try position == .current(in: tx)
        else { return [] }
        let tasks = record.arrived.subtracting(record.moved.keys)
        guard !tasks.isEmpty else { return [] }
        let open = try RestoreProtection.unplacedEntities(in: tx).union(RestoreProtection.protectedEntities(in: tx))
        return tasks.subtracting(open.filter { $0.kind == .task }.map(\.id))
    }

    // MARK: - Pulls

    /// Notes what an answer brought. Call it once the answer is applied, with its cursor stored.
    ///
    /// - Parameters:
    ///   - before: where the store was before the answer, and where its request asked from
    ///     (``ExchangePlan/position``). So it leaves no gap.
    ///   - isRestart: the pull starts over after this answer anyway.
    /// - Returns: `true` when the log has to be read from its start, so that it can tell about a task.
    static func note(
        _ received: [ReceivedOp], of response: SyncResponse, refused: [PendingOp], purged: Set<EntityRef>,
        from before: Position, isRestart: Bool, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard try isKept(in: tx) else { return false }
        let stored = try read(tx)
        var record = stored
        let after = try Position.current(in: tx)
        let isJoined =
            after.generation != nil && (before.generation == nil || before.generation == after.generation)
        let continues = isJoined && record.position == before
        if !continues { record.arrived = [] }

        let tasks = received.filter { $0.entity.kind == .task }
        record.arrived.formUnion(tasks.filter { $0.field == TaskField.createdAt.rawValue }.map(\.entity.id))
        record.arrived.subtract(purged.filter { $0.kind == .task }.map(\.id))
        let touched = Set(tasks.map(\.entity.id)).intersection(record.arrived).union(record.moved.keys)
        for id in touched where try hasProject(id, in: tx) {
            record.arrived.remove(id)
            record.moved[id] = nil
        }
        for op in refused where record.moved[op.entity.id]?.remove(op.id.rawValue) != nil {
            if record.moved[op.entity.id]?.isEmpty == true { record.moved[op.entity.id] = nil }
        }

        var needsStart = false
        if isRestart {
            (record.position, record.isComplete) = (after, false)
        } else if continues || isJoined && before.isStart {
            (record.position, record.isComplete) = (after, !response.hasMore && response.cursor >= before.cursor)
        } else if response.hasMore || after.generation == nil {
            // The rest of a pull that began without a record.
            (record.position, record.isComplete) = (nil, false)
        } else {
            needsStart = try hasUnfiledTask(besides: record.moved, in: tx)
            (record.position, record.isComplete) = (needsStart ? .start(of: after.generation) : after, !needsStart)
        }
        try record.write(replacing: stored, in: tx)
        return needsStart
    }

    /// The server was restored and its log starts over. What was proven stays known: the backup is an
    /// earlier state of the same log, and what was added since comes with the pull.
    static func restart(keeping proven: Set<String>, in tx: any LocalStoreTransaction) throws {
        guard try isKept(in: tx) else { return }
        let stored = try read(tx)
        var record = stored
        record.arrived = proven
        (record.position, record.isComplete) = (try .current(in: tx), false)
        try record.write(replacing: stored, in: tx)
    }

    /// Remembers the tasks without a project that `ops` give one, before the request leaves. The
    /// answer can get lost and the change can be dropped here later, but the server may have it.
    static func noteMoves(_ ops: [PendingOp], in tx: any LocalStoreTransaction) throws {
        let moves = ops.filter { $0.entity.kind == .task && $0.field == TaskField.projectID.rawValue }
        guard !moves.isEmpty, try isKept(in: tx) else { return }
        let stored = try read(tx)
        var record = stored
        for op in moves {
            // A task made here gets its project together with its creation, which no pull brings either.
            let fields = Set(try tx.fieldRegisters(of: op.entity).map(\.field))
            guard !fields.isEmpty, !fields.contains(op.field) else { continue }
            record.moved[op.entity.id, default: []].insert(op.id.rawValue)
        }
        try record.write(replacing: stored, in: tx)
    }

    // MARK: - The store

    private static func hasProject(_ id: String, in tx: any LocalStoreTransaction) throws -> Bool {
        try tx.fieldRegister(.task(TaskID(id)), field: TaskField.projectID.rawValue) != nil
    }

    /// Whether the server confirmed a task to this store that has no `project_id`.
    private static func hasUnfiledTask(
        besides moved: [String: Set<String>], in tx: any LocalStoreTransaction
    ) throws -> Bool {
        var known = Set(moved.keys)
        var tasks: Set<String> = []
        for register in try tx.fieldRegisters() where register.entity.kind == .task {
            tasks.insert(register.entity.id)
            if register.field == TaskField.projectID.rawValue { known.insert(register.entity.id) }
        }
        return !tasks.isSubset(of: known)
    }
}
