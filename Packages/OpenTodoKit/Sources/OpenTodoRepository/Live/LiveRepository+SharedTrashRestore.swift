#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Restores a task of a shared project from the Trash of an encrypted session, with the
    /// subtasks that were deleted with it, after asking (issue #81).
    ///
    /// The restore writes to the shared project, so the user confirms it like any other
    /// direct change there. The request is built before the prompt and again in the write
    /// transaction, and any difference writes nothing.
    ///
    /// - Returns: `false`, with nothing asked or written, for a restore this approval doesn't
    ///   cover (``SharedTrashRestore/plan(in:)``). ``restore(_:)`` then goes on as before: a
    ///   personal task and a personal copy in the Inbox need no approval, and
    ///   ``EncryptedWriteGuard`` refuses every other write to a shared project.
    /// - Throws: `CancellationError` when the user declines, which is no failure to report.
    ///   ``TrashRestoreError/unavailable`` when anything changed while they were asked.
    func restoreSharedTask(_ id: TaskID) async throws -> Bool {
        guard let gate = disclosureGate else { return false }
        let restore = SharedTrashRestore(taskID: id, commandID: .generate(), accountID: userID, gate: gate)
        guard let asked = try await store.read({ tx in try restore.plan(in: tx)?.request }) else { return false }
        guard await gate.presenter.confirm(asked) else { throw CancellationError() }
        try Task.checkCancellation()
        let now = clock.now()
        try await store.write { tx in
            guard let planned = try restore.plan(in: tx), planned.request == asked else {
                throw TrashRestoreError.unavailable
            }
            try LocalStructure.apply(planned.ops, commandID: restore.commandID, now: now, in: tx)
            try restore.record(confirmed: asked, at: now, in: tx)
        }
        await syncEngine.trigger(.localChange)
        return true
    }
}

/// One restore of a shared task from the Trash (issue #81): what the user is asked, the ops
/// that send it, and their record in ``SharedIntentLedger``.
///
/// ``TrashContents`` decides what comes back, for every account alike. Here only a restore in
/// place is covered: each task gets its `deleted_at` cleared and stays where it is. The one
/// exception is a subtask whose parent stays in the Trash, which goes to the top level of its
/// project; the sheet says so.
struct SharedTrashRestore: Sendable {
    let taskID: TaskID
    /// The command the ops are queued as, fixed before the user is asked.
    let commandID: CommandID
    let accountID: UserID?
    let gate: SharedDisclosureGate

    private static let deletedAt = TaskField.deletedAt.rawValue
    private static let parentID = TaskField.parentID.rawValue
    private static let null = Data("null".utf8)

    /// The request and its ops as the store stands in `tx`, or `nil` when this approval
    /// doesn't cover the restore:
    /// - the task is not in the Trash, or not of a shared project of the proven account whose
    ///   owner and name are known, or the user's role may not restore it;
    /// - it would come back as a personal copy, or its project is archived;
    /// - a task that comes back is an occurrence, is encrypted, has a rule nobody can read, or
    ///   is not wholly in that project (``SharedTextApproval/hasSharedParents(_:in:allowingDeleted:tx:)``);
    /// - a change of one of them failed or was refused, so that the server may hold another
    ///   state than the one shown;
    /// - anything but what the type's notes name would be written.
    func plan(in tx: any LocalStoreTransaction) throws -> (request: SharedDisclosureRequest, ops: [LocalOp])? {
        let contents = try TrashContents.read(in: tx)
        guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8),
            let root = try WriteSafety.current(taskID, in: tx), root.isDeleted, let project = root.projectID,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty,
            let name = try tx.project(project)?.name, !name.isEmpty, !EncryptedValue.isEncrypted(name),
            contents.canRestoreTask(root), !contents.restoresCopy(root), !TrashContents.isUndoneOccurrence(root)
        else { return nil }

        let ops = try contents.restoreTask(taskID, accountID: accountID, in: tx)
        var rows: [TaskID: TaskItem] = [:]
        // The task itself first, then its subtasks, each once.
        var restored: [TaskItem] = []
        var writes: [FieldWrite] = []
        for op in ops {
            let id = TaskID(op.entity.id)
            guard op.entity.kind == .task, op.value == Self.null,
                op.field == Self.deletedAt || (op.field == Self.parentID && id == taskID)
            else { return nil }
            if op.field == Self.deletedAt {
                guard rows[id] == nil, let row = try coveredRow(id, in: project, tx: tx) else { return nil }
                rows[id] = row
                restored.append(row)
            }
            guard let row = rows[id] else { return nil }
            writes.append(
                FieldWrite(
                    .task, id.rawValue, op.field, .json(op.value),
                    previous: SharedTextApproval.value(of: op.field, in: row).map(FieldValue.json)))
        }
        guard restored.first?.id == taskID,
            try EncryptedWriteGuard.refusal(of: ops, approved: Set(ops.map(\.entity)), in: tx) == nil
        else { return nil }

        var names = SharedDisclosureRequest.Names()
        if let parent = root.parentID, !ops.contains(where: { $0.field == Self.parentID }) {
            names.parent = try tx.task(parent)?.title
        }
        let request = SharedDisclosureRequest(
            operation: .createSharedTask(notes: root.notes), accountID: gate.accountID, server: gate.server,
            user: gate.user, commandID: commandID, taskID: taskID, sourceProjectID: project,
            destinationProjectID: project, ownerID: owner, title: root.title, taskCount: restored.count,
            destinationName: name, contentRevision: writes, names: names, keptRule: root.serverFacts.recurrence,
            contents: restored.map { .init($0) })
        return (request, ops)
    }

    /// The deleted task `id` when it may come back to `project` with this approval.
    private func coveredRow(_ id: TaskID, in project: ProjectID, tx: any LocalStoreTransaction) throws -> TaskItem? {
        guard let row = try WriteSafety.current(id, in: tx), row.isDeleted, row.projectID == project,
            SharedTextApproval.canShowWhole(row),
            try !row.isRecurring || WriteSafety.hasReadableRule(id, rule: row.serverFacts.recurrence, in: tx),
            try SharedTextApproval.hasSharedParents(row, in: project, allowingDeleted: true, tx: tx),
            try SharedTextApproval.canComeBack(row, to: project, in: tx)
        else { return nil }
        return row
    }

    /// Records the queued ops after checking that they are exactly the confirmed writes;
    /// anything else rolls the whole restore back.
    func record(confirmed: SharedDisclosureRequest, at date: Date, in tx: any LocalStoreTransaction) throws {
        let queued = try tx.pendingOps(.command(commandID), limit: nil)
        let writes = confirmed.contentRevision
        guard confirmed.commandID == commandID, !writes.isEmpty, queued.count == writes.count,
            zip(queued, writes).allSatisfy({ op, write in
                op.entity == .task(TaskID(write.id)) && op.field == write.field && write.value == .json(op.value)
            })
        else { throw TrashRestoreError.unavailable }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            queued.map(\.id), in: confirmed.destinationProjectID.rawValue, origin: .shared, account: account,
            at: date, tx: tx)
    }
}
#endif
