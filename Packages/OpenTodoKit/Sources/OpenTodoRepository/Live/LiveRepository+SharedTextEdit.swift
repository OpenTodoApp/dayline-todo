#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// An update carries no evidence of where its editor opened. Never infer consent from
    /// the task's current project alone. In particular, a draft may predate a share.
    func confirmSharedTextEdit(_ command: Command, now: Date) async throws -> SharedTextApproval? {
        guard let gate = disclosureGate, case .update(_, _, let changes) = command,
            changes.title != nil || changes.notes != nil,
            changes == TaskChanges(title: changes.title, notes: changes.notes)
        else { return nil }
        let request = try await store.read { tx -> SharedDisclosureRequest? in
            guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
                let task = try WriteSafety.current(command.taskID, in: tx),
                let project = task.projectID,
                try TeamDirectory.read(tx).contains(where: { $0.projectID == project })
            else { return nil }
            let updated = try command.apply(to: task, at: now)
            return try SharedTextApproval.request(command, previous: task, updated: updated, gate: gate, in: tx)
        }
        guard let request else { return nil }
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        return SharedTextApproval(gate: gate, confirmed: request)
    }
}

/// Short-lived approval only for the exact text fields shown. Other command types, mixed
/// edits and undo never inherit it. The sync engine independently checks current access.
struct SharedTextApproval: Sendable {
    let gate: SharedDisclosureGate
    let confirmed: SharedDisclosureRequest

    static func request(
        _ command: Command, previous: TaskItem, updated: TaskItem, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest {
        guard case .update(_, let id, let changes) = command,
            let project = previous.projectID, updated.projectID == project,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID, !owner.rawValue.isEmpty,
            let name = try tx.project(project)?.name, !name.isEmpty,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8)
        else { throw SharedDisclosureError.changed }
        if let title = changes.title, !previous.title.utf8.elementsEqual(title.old.utf8) {
            throw SharedDisclosureError.changed
        }
        if let notes = changes.notes, JSONCoding.encode(notes.old) != JSONCoding.encode(previous.notes) {
            throw SharedDisclosureError.changed
        }
        let fields = CommandOps.fields(of: command)
        guard !fields.isEmpty, fields.allSatisfy({ $0 == .title || $0 == .description }) else {
            throw SharedDisclosureError.changed
        }
        let writes = fields.map {
            FieldWrite(
                .task, id.rawValue, $0.rawValue, .json($0.value(of: updated)), previous: .json($0.value(of: previous)))
        }
        return SharedDisclosureRequest(
            operation: .editTaskText(notes: changes.notes?.new), accountID: gate.accountID, server: gate.server,
            user: gate.user, commandID: command.id, taskID: id, sourceProjectID: project,
            destinationProjectID: project, ownerID: owner.rawValue, title: updated.title, taskCount: 1,
            destinationName: name, contentRevision: writes)
    }

    /// The caller is still in the transaction that changed the row and enqueued its ops.
    /// Any disagreement rolls back both. Never authorize older operations for this task.
    func record(
        _ command: Command, previous: TaskItem?, updated: TaskItem, queued: [PendingOp], at date: Date,
        in tx: any LocalStoreTransaction
    ) throws {
        guard let previous, try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try Self.request(command, previous: previous, updated: updated, gate: gate, in: tx) == confirmed,
            queued.count == confirmed.contentRevision.count
        else { throw SharedDisclosureError.changed }
        for (op, write) in zip(queued, confirmed.contentRevision) {
            guard op.commandID == command.id, op.entity == .task(confirmed.taskID),
                op.field == write.field, write.value == .json(op.value)
            else { throw SharedDisclosureError.changed }
        }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            queued.map(\.id), in: confirmed.destinationProjectID.rawValue, origin: .shared,
            account: account, at: date, tx: tx)
    }
}
#endif
