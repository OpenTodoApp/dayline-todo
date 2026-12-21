#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Redoes an attempted confirmed shared creation after ``SharedCreationUndo`` took it back
    /// with a deletion (issue #81, encrypted Debug sessions only).
    ///
    /// The task comes back only after a fresh, explicit confirmation of exactly the content
    /// that would be sent again (``SharedDisclosureRequest/Operation/createSharedTask(notes:)``
    /// with the task's title and notes, destination and owner). The deletion is never
    /// cancelled, even while it is unsent: the restore is always a new, recorded command.
    /// The request is built from the stored task before the prompt and rebuilt in the
    /// transaction that writes the restore; any difference, another account, owner or
    /// project, other pending commands of the task, reminders, comments or any op beyond the
    /// task's own fields rolls the whole redo back. Its own undo is refused
    /// (``SharedDisclosureError/inverseUnsupported``).
    func redoSharedCreation(_ commandID: CommandID, entry: LogEntry, original: (creation: CommandID, deletedAt: Data))
        async throws -> CommandID
    {
        guard let gate = disclosureGate, let destination = entry.textDestination,
            case let .delete(_, created) = entry.command
        else { throw SharedDisclosureError.inverseUnsupported }
        let redo = entry.command.inverse.withID(.generate())
        guard case .create = redo, redo.taskID == created.id else { throw SharedDisclosureError.inverseUnsupported }
        let binding = SharedCreationRedo(
            redo: redo, created: created, creation: original.creation, deletion: commandID,
            deletedAt: original.deletedAt, destination: destination, gate: gate)
        let calendar = calendar
        log[commandID]?.isUndone = true
        do {
            let readAt = clock.now()
            let asked = try await store.read { tx in
                try binding.request(now: readAt, calendar: calendar, in: tx).request
            }
            guard await gate.presenter.confirm(asked) else { throw SharedDisclosureError.declined }
            try Task.checkCancellation()
            let now = clock.now()
            try await store.write { tx in
                let planned = try binding.request(now: now, calendar: calendar, in: tx)
                guard planned.request == asked else { throw SharedDisclosureError.changed }
                let queued = try tx.applyLocalChange(
                    LocalChange(commandID: redo.id, tasks: [planned.updated], ops: planned.ops, now: now))
                try binding.record(queued, confirmed: asked, at: now, in: tx)
                try WriteSafety.refreshReminderRows(touchedBy: planned.ops, except: nil, in: tx)
            }
        } catch {
            log[commandID]?.isUndone = false
            throw error
        }
        log[redo.id] = LogEntry(command: redo, textDestination: destination, refusesUndo: true)
        await syncEngine.trigger(.localChange)
        return redo.id
    }
}

/// Everything a redo of an attempted confirmed shared creation is bound to: the restore it
/// performs, the task as it was confirmed at its creation, the commands that created and
/// deleted it, the confirmed destination and owner, and the account (issue #81).
struct SharedCreationRedo: Sendable {
    let redo: Command
    let created: TaskItem
    let creation: CommandID
    let deletion: CommandID
    let deletedAt: Data
    let destination: (project: ProjectID, owner: String)
    let gate: SharedDisclosureGate

    /// The request to confirm, with the restored row and the ops that send it, built
    /// against the store as it stands in `tx`. Throws ``SharedDisclosureError/changed``
    /// unless the task is still the deleted, unchanged creation in the confirmed shared
    /// project, owner and account, with nothing else queued or attached.
    func request(now: Date, calendar: Calendar, in tx: any LocalStoreTransaction) throws -> (
        request: SharedDisclosureRequest, updated: TaskItem, ops: [LocalOp]
    ) {
        let id = created.id
        let project = destination.project
        guard case .create = redo, redo.taskID == id,
            try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8),
            let current = try WriteSafety.current(id, in: tx),
            current.isDeleted, current.parentID == nil, TaskField.deletedAt.value(of: current) == deletedAt,
            current.projectID == project, created.projectID == project, created.parentID == nil,
            current.serverFacts == created.serverFacts,
            TaskField.allCases.allSatisfy({ $0 == .deletedAt || $0.value(of: current) == $0.value(of: created) }),
            try tx.pendingOps(.entity(.task(id)), limit: nil).allSatisfy({
                $0.commandID == creation || $0.commandID == deletion
            }),
            try tx.reminders(ofTask: id).isEmpty, try tx.comments(ofTask: id).isEmpty,
            try tx.projectDeletedAt(project) == nil,
            let row = try tx.project(project), !row.isArchived, !row.name.isEmpty,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty, owner == destination.owner
        else { throw SharedDisclosureError.changed }
        if let section = current.sectionID {
            guard let placed = try tx.section(section), placed.deletedAt == nil, placed.projectID == project else {
                throw SharedDisclosureError.changed
            }
        }
        let plan = try LiveRepository.plan(redo, now: now, calendar: calendar, carry: .restore([]), in: tx)
        // Only the task's own fields, at most those its confirmed creation wrote.
        let allowed = Set(CommandOps.fields(of: .create(id: creation, task: created)).map(\.rawValue))
        guard plan.updated.id == id, !plan.updated.isDeleted, plan.reminders.isEmpty, plan.comments.isEmpty,
            plan.records.isEmpty, plan.carried.isEmpty, !plan.ops.isEmpty,
            plan.ops.allSatisfy({ $0.entity == .task(id) && allowed.contains($0.field) }),
            Set(plan.ops.map(\.field)).count == plan.ops.count,
            TaskField.allCases.allSatisfy({ $0 == .deletedAt || $0.value(of: plan.updated) == $0.value(of: created) })
        else { throw SharedDisclosureError.changed }
        let writes = plan.ops.map { op in
            FieldWrite(
                .task, id.rawValue, op.field, .json(op.value),
                previous: TaskField(rawValue: op.field).map { .json($0.value(of: current)) })
        }
        let request = SharedDisclosureRequest(
            operation: .createSharedTask(notes: plan.updated.notes), accountID: gate.accountID, server: gate.server,
            user: gate.user, commandID: redo.id, taskID: id, sourceProjectID: project, destinationProjectID: project,
            ownerID: owner, title: plan.updated.title, taskCount: 1, destinationName: row.name,
            contentRevision: writes)
        return (request, plan.updated, plan.ops)
    }

    /// Records the queued restore in the ledger after checking it is exactly the confirmed
    /// writes of the redo command; anything else rolls the whole redo back.
    func record(
        _ queued: [PendingOp], confirmed: SharedDisclosureRequest, at date: Date, in tx: any LocalStoreTransaction
    ) throws {
        guard confirmed.commandID == redo.id, queued.count == confirmed.contentRevision.count else {
            throw SharedDisclosureError.changed
        }
        var writes = Dictionary(confirmed.contentRevision.map { ($0.field, $0) }, uniquingKeysWith: { a, _ in a })
        guard writes.count == queued.count else { throw SharedDisclosureError.changed }
        for op in queued {
            guard op.commandID == redo.id, op.entity == .task(created.id),
                let write = writes.removeValue(forKey: op.field), write.value == .json(op.value)
            else { throw SharedDisclosureError.changed }
        }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            queued.map(\.id), in: destination.project.rawValue, origin: .shared, account: account, at: date, tx: tx)
    }
}
#endif
