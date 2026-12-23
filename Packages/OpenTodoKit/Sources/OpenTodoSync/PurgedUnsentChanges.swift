import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Tasks deleted together with changes that were not sent yet (issue #299): the server
/// purged them, or their shared project left the account's `memberships`.
///
/// Upstream says to delete them ("a device purges a project (and its tasks) that it knew
/// as shared and that is no longer listed", docs/sync.md v1.15.0, "Sharing scopes";
/// "Purge"), so the app does, changes included. What is kept is only how many such tasks
/// there were since the user last dismissed the notice, in `sync_meta` beside the
/// cursor, written in the same transaction as the purge: no title, no value. The app
/// shows a one-time notice while the count is above zero.
package enum PurgedUnsentChanges {
    /// The `sync_meta` key.
    static let key = "purged_unsent_tasks"

    /// How many tasks with unsent changes were purged since the last ``dismiss(in:)``.
    package static func count(_ tx: any LocalStoreTransaction) throws -> Int {
        guard let data = try tx.syncMetadata(key) else { return 0 }
        return max(0, (try? JSONDecoder().decode(Int.self, from: data)) ?? 0)
    }

    /// Clears the count: the user has seen the notice.
    package static func dismiss(in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(nil, for: key)
    }

    /// Adds the tasks among `purged` whose outbox still holds user input when the answer
    /// that purges them arrives: ops of a command (ops re-emitted after a server restore
    /// are not the user's) of the task itself or of one of its stored reminders (their ops
    /// count as the task's, issue #22), pending, sent, failed or refused. Ops sent in this
    /// very exchange count too: the server may acknowledge them, but they reached a task
    /// it purges, so the user's change is gone all the same.
    ///
    /// Not so for a new task, such as a copy of a move between shared projects (issue #81), that
    /// the answer accepts into the project it removes. Nothing of it was confirmed before, so it
    /// has no edits that came too late: what the answer acknowledged is what was created, and it
    /// arrived. Whatever of it the answer did not accept still counts.
    ///
    /// Call it before the answer is applied.
    /// - Parameters:
    ///   - members: the purged tasks that go because their project does.
    ///   - accepted: the ops the answer acknowledged.
    /// - Returns: how many tasks were added.
    @discardableResult
    static func record(
        purged: [EntityRef], members: [EntityRef], accepted: [PendingOp], in tx: any LocalStoreTransaction
    ) throws -> Int {
        let tasks = Set(purged.filter { $0.kind == .task }.map { TaskID($0.id) })
        guard !tasks.isEmpty else { return 0 }
        let placed = Set(accepted.filter { $0.field == TaskField.projectID.rawValue }.map(\.entity))
        let copies = Set(
            try members.filter { try placed.contains($0) && tx.fieldRegisters(of: $0).isEmpty }.map { TaskID($0.id) })
        let arrived = Set(accepted.map(\.id))
        var withChanges = Set<TaskID>()
        for op in try tx.pendingOps(.all, limit: nil)
        where op.commandID != nil {
            var owner: TaskID?
            switch op.entity.kind {
            case .task: owner = TaskID(op.entity.id)
            case .reminder: owner = try tx.reminder(ReminderID(op.entity.id))?.taskID
            default: owner = nil
            }
            guard let owner, tasks.contains(owner) else { continue }
            if copies.contains(owner), arrived.contains(op.id) { continue }
            withChanges.insert(owner)
        }
        guard !withChanges.isEmpty else { return 0 }
        let total = try count(tx) + withChanges.count
        try tx.setSyncMetadata(JSONCoding.encode(total), for: key)
        return withChanges.count
    }
}
