#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Asks before a direct change to a shared task of an encrypted session is queued: a new
    /// task in a shared project, an update of its title, notes, priority or due date, or
    /// its completion (issue #81). Any other command, or one with unsupported content,
    /// returns `nil`: it has no approval, so writing it is refused (``EncryptedWriteGuard``).
    ///
    /// A command carries no evidence of where its editor opened. Never infer consent from
    /// the task's current project alone. In particular, a draft may predate a share.
    func confirmSharedTextEdit(_ command: Command, now: Date) async throws -> SharedTextApproval? {
        guard let gate = disclosureGate, SharedTextApproval.isCandidate(command) else { return nil }
        let calendar = calendar
        let request = try await store.read { tx -> SharedDisclosureRequest? in
            guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil else { return nil }
            let current = try WriteSafety.current(command.taskID, in: tx)
            let project: ProjectID?
            if case let .create(_, task) = command {
                guard current == nil else { return nil }
                project = task.projectID
            } else {
                project = current?.projectID
            }
            guard let project, try TeamDirectory.read(tx).contains(where: { $0.projectID == project }) else {
                return nil
            }
            // The write path performs the command as resolved against the stored task.
            let resolved = command.resolved(current: current)
            guard SharedTextApproval.isSupported(resolved, previous: current) else { return nil }
            let updated = try resolved.apply(to: current, at: now)
            if CommandOps.fields(of: resolved).contains(.due) {
                // Nobody is asked about a new date that is then refused: its reminders would
                // have to move with it, and an encrypted account cannot send them.
                let reminders = try WriteSafety.reminderOps(
                    forDueOf: updated.id, due: updated.due, calendar: calendar, in: tx)
                try EncryptedWriteGuard.check(resolved, ops: reminders, in: tx)
            }
            return try SharedTextApproval.request(resolved, previous: current, updated: updated, gate: gate, in: tx)
        }
        guard let request else { return nil }
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        return SharedTextApproval(gate: gate, confirmed: request)
    }
}

/// Short-lived approval only for the exact fields and values shown, of one task in one
/// shared project. Other commands, moves, copies, relationships and undo never inherit
/// it. The sync engine independently checks current access.
struct SharedTextApproval: Sendable {
    let gate: SharedDisclosureGate
    let confirmed: SharedDisclosureRequest

    /// Fields a new shared task may write. Each must carry the task's own value or the
    /// schema default checked in ``isSupported(_:previous:)``.
    private static let creationFields: Set<TaskField> = [
        .title, .description, .due, .priority, .labels, .projectID, .sectionID, .parentID, .position, .createdAt,
        .completedAt, .deletedAt, .workspaceID, .assigneeID,
    ]
    /// Fields an update may write: the edited ones and those a due date resolves with
    /// (``Command/bringingBackFromSomeday(current:)``, ``Command/clearingSector(current:)``).
    private static let updateFields: Set<TaskField> = [.title, .description, .priority, .due, .start, .sector]

    /// Whether `command` is of a kind that may ask at all.
    static func isCandidate(_ command: Command) -> Bool {
        switch command {
        case .create, .update, .complete, .uncomplete: true
        default: false
        }
    }

    /// Whether `command`, resolved against `previous`, is a direct change this approval can
    /// cover. Anything else stays unrecorded.
    static func isSupported(_ command: Command, previous: TaskItem?) -> Bool {
        switch command {
        case let .create(_, task):
            return previous == nil && task.parentID == nil && task.labelIDs.isEmpty && task.assigneeID == nil
                && task.location == nil && task.completedAt == nil && task.deletedAt == nil && !task.isRecurring
                && !task.isOccurrence && CommandOps.fields(of: command).allSatisfy(creationFields.contains)
        case let .complete(_, _, _, occurrence):
            guard let previous, occurrence == nil else { return false }
            return !previous.isRecurring && !previous.isOccurrence && previous.completedAt == nil
        case .uncomplete:
            guard let previous else { return false }
            return !previous.isRecurring && !previous.isOccurrence && previous.completedAt != nil
        case let .update(_, _, changes):
            guard let previous,
                changes
                    == TaskChanges(
                        title: changes.title, notes: changes.notes, due: changes.due, priority: changes.priority,
                        start: changes.start, sector: changes.sector),
                changes.title != nil || changes.notes != nil || changes.priority != nil || changes.due != nil
            else { return false }
            if changes.due != nil, previous.isRecurring || previous.isOccurrence { return false }
            // Start and sector only move with the due date, between Someday and none.
            if let start = changes.start {
                guard changes.due != nil, start.old == nil || start.old == .someday,
                    start.new == nil || start.new == .someday
                else { return false }
            }
            if changes.sector != nil, changes.due == nil { return false }
            return CommandOps.fields(of: command).allSatisfy(updateFields.contains)
        default:
            return false
        }
    }

    static func request(
        _ command: Command, previous: TaskItem?, updated: TaskItem, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest {
        let id = command.taskID
        guard isSupported(command, previous: previous), updated.id == id,
            let project = updated.projectID, previous == nil || previous?.projectID == project,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID, !owner.rawValue.isEmpty,
            let name = try tx.project(project)?.name, !name.isEmpty,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8)
        else { throw SharedDisclosureError.changed }
        let operation: SharedDisclosureRequest.Operation
        switch command {
        case .create:
            if let section = updated.sectionID {
                guard let row = try tx.section(section), row.deletedAt == nil, row.projectID == project else {
                    throw SharedDisclosureError.changed
                }
            }
            operation = .createSharedTask(notes: updated.notes)
        case let .update(_, _, changes):
            // The editor's old values must still be the stored ones.
            guard let previous else { throw SharedDisclosureError.changed }
            if let title = changes.title, !previous.title.utf8.elementsEqual(title.old.utf8) {
                throw SharedDisclosureError.changed
            }
            if let notes = changes.notes, JSONCoding.encode(notes.old) != JSONCoding.encode(previous.notes) {
                throw SharedDisclosureError.changed
            }
            if let priority = changes.priority, priority.old != previous.priority {
                throw SharedDisclosureError.changed
            }
            if let due = changes.due, JSONCoding.encode(due.old) != JSONCoding.encode(previous.due) {
                throw SharedDisclosureError.changed
            }
            if let start = changes.start, start.old != previous.start { throw SharedDisclosureError.changed }
            if let sector = changes.sector, sector.old != previous.sector { throw SharedDisclosureError.changed }
            operation = .editTaskText(notes: changes.notes?.new)
        case .complete, .uncomplete:
            operation = .editTaskText(notes: nil)
        default:
            throw SharedDisclosureError.changed
        }
        let fields = CommandOps.fields(of: command)
        guard !fields.isEmpty, Set(fields).count == fields.count else { throw SharedDisclosureError.changed }
        var writes = fields.map { field in
            FieldWrite(
                .task, id.rawValue, field.rawValue, .json(field.value(of: updated)),
                previous: previous.map { .json(field.value(of: $0)) })
        }
        // A completion also clears the server's attribution. Only the exact null
        // companion emitted by CommandOps is covered by this approval.
        if command.kind == .complete || command.kind == .uncomplete {
            writes.append(
                FieldWrite(.task, id.rawValue, "completed_by", .json(JSONCoding.encode(String?.none)), previous: nil))
        }
        return SharedDisclosureRequest(
            operation: operation, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: command.id, taskID: id, sourceProjectID: project, destinationProjectID: project,
            ownerID: owner.rawValue, title: updated.title, taskCount: 1, destinationName: name,
            contentRevision: writes)
    }

    /// The caller is still in the transaction that changed the row and enqueued its ops.
    /// Any disagreement rolls back both. Never authorize older operations for this task.
    func record(
        _ command: Command, previous: TaskItem?, updated: TaskItem, queued: [PendingOp], at date: Date,
        in tx: any LocalStoreTransaction
    ) throws {
        // A date change can also move a personal reminder. It belongs in the
        // transaction and the upload, never in the consent for the shared task.
        let queued = queued.filter { $0.entity.kind != .reminder }
        guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            command.id == confirmed.commandID,
            try Self.request(command, previous: previous, updated: updated, gate: gate, in: tx) == confirmed,
            queued.count == confirmed.contentRevision.count
        else { throw SharedDisclosureError.changed }
        var writes = Dictionary(confirmed.contentRevision.map { ($0.field, $0) }, uniquingKeysWith: { a, _ in a })
        guard writes.count == queued.count else { throw SharedDisclosureError.changed }
        for op in queued {
            guard op.commandID == command.id, op.entity == .task(confirmed.taskID),
                let write = writes.removeValue(forKey: op.field), write.value == .json(op.value)
            else { throw SharedDisclosureError.changed }
        }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            queued.map(\.id), in: confirmed.destinationProjectID.rawValue, origin: .shared,
            account: account, at: date, tx: tx)
    }
}

/// The one inverse an attempted confirmed shared creation, or a confirmed restore of it, may
/// queue without a new prompt (issue #81): a deletion timestamp on the same task, for the
/// same user, in the same shared project with the same owner. It discloses no content.
/// Restoring the task (a redo) is never covered here: every restore needs a fresh
/// confirmation (``SharedCreationRedo``).
enum SharedCreationUndo {
    /// Whether `original` and `inverse` are the creation and its deletion this covers.
    static func covers(_ original: Command, inverse: Command) -> Bool {
        guard case let .create(_, created) = original, case let .delete(_, deleted) = inverse else { return false }
        return created.id == deleted.id && inverse.taskID == original.taskID
    }

    /// Checks before the deletion is planned, in the transaction that writes it: the task
    /// still stands, unchanged in every modelled field, in the confirmed project and owner, and
    /// the store still belongs to the confirmed user. Only ops of `chain` (the creation and its
    /// deletions and restores, ``LiveRepository/LogEntry/creationChain``) or of `original`
    /// may wait for the task. Taking back a restore (`restores`) also needs an unambiguous
    /// state (``SharedCreationRedo/isUnambiguous(_:user:in:)``).
    static func check(
        _ original: Command, chain: Set<CommandID> = [], restores: Bool = false,
        destination: (project: ProjectID, owner: String), gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws {
        let allowed = chain.union([original.id])
        guard case let .create(_, created) = original,
            try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8),
            let current = try WriteSafety.current(original.taskID, in: tx),
            !current.isDeleted, current.parentID == nil,
            current.projectID == destination.project, created.projectID == destination.project,
            current.serverFacts == created.serverFacts,
            TaskField.allCases.allSatisfy({ $0.value(of: current) == $0.value(of: created) }),
            try tx.pendingOps(.entity(.task(created.id)), limit: nil).allSatisfy({
                $0.commandID.map(allowed.contains) ?? false
            }),
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == destination.project }),
            membership.ownerID?.rawValue == destination.owner,
            try !restores || SharedCreationRedo.isUnambiguous(created.id, user: gate.user, in: tx)
        else { throw SharedDisclosureError.changed }
    }

    /// Records the queued deletion in the ledger after checking it is exactly one
    /// `deleted_at` op of the task; anything else rolls the whole undo back.
    static func record(
        _ inverse: Command, queued: [PendingOp], destination: (project: ProjectID, owner: String),
        gate: SharedDisclosureGate, at date: Date, in tx: any LocalStoreTransaction
    ) throws {
        guard queued.count == 1, let op = queued.first, op.commandID == inverse.id,
            op.entity == .task(inverse.taskID), op.field == TaskField.deletedAt.rawValue,
            let timestamp = try? JSONDecoder().decode(Int64.self, from: op.value), timestamp > 0,
            CommandOps.fields(of: inverse) == [.deletedAt]
        else { throw SharedDisclosureError.changed }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            [op.id], in: destination.project.rawValue, origin: .shared, account: account, at: date, tx: tx)
    }
}
#endif
