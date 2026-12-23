import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Note edits of this device that lose to a note's new document (issues #81 and #49).
///
/// Another app that opens a task's note turns it into a mergeable document: it writes
/// `notes_doc` and the document's text as `description`, with a new clock, also when only
/// the title was changed there. A `description` edited here before that is acknowledged and
/// then loses to this text by the winner rule. Nothing about that changes: the register, the
/// row and the server keep the winner, and nothing is sent again. Only the user's text is
/// kept, as the task's ``RecoveredNote``.
///
/// The document may arrive on a later page than the acknowledgement, or may have been pulled
/// while the edit was held. So an acknowledged edit waits here (`sync_meta`, written in the
/// transaction of the answer) until the pull is complete, and is then judged by the stored
/// registers alone. While a newer edit of the same note is still queued it waits on: that
/// edit takes its place once acknowledged, or is gone after an undo.
///
/// The client refuses to edit a note it knows to be a document, so an edit judged lost was
/// made without knowing of the document. Another value that beats an edit of a plain note is
/// an ordinary concurrent edit and stays with the winner rule.
enum ConcurrentNoteEdits {
    /// The `sync_meta` key.
    static let key = "concurrent_note_edits"
    private static let field = TaskField.description.rawValue

    /// The newest acknowledged note edit of one task.
    struct Edit: Codable, Hashable, Sendable {
        /// The op's ID, which becomes the ``RecoveredNote/id``.
        var id: OpID
        var task: TaskID
        /// `nil` once judged: kept only so that an older edit still in the outbox (sent by a
        /// later Retry) is not taken for the user's last text.
        var text: String?
        var ts: Int64
        var device: String

        init(_ op: PendingOp) {
            id = op.id
            task = TaskID(op.entity.id)
            text = ConcurrentNoteEdits.text(op.value)
            ts = op.ts
            device = op.device
        }

        var entity: EntityRef { .task(task) }

        /// The edit's clock, for the winner rule.
        var clock: FieldRegister {
            FieldRegister(entity: entity, field: ConcurrentNoteEdits.field, value: Data(), ts: ts, device: device)
        }
    }

    /// The edits waiting from earlier answers and the note edits among `acknowledged`, the
    /// newest per task. Call before the acknowledged ops leave the outbox. Only ops of a
    /// command count: ops re-emitted after a server restore are not the user's.
    static func collect(
        _ acknowledged: [OpID], sent: [OpID: PendingOp], in tx: any LocalStoreTransaction
    ) throws -> [Edit] {
        var edits = try read(tx)
        var indices: [TaskID: Int] = [:]
        for (index, edit) in edits.enumerated() { indices[edit.task] = index }
        for id in acknowledged {
            guard let planned = sent[id], planned.entity.kind == .task, planned.field == field,
                let op = try tx.pendingOp(id), op.commandID != nil
            else { continue }
            let edit = Edit(op)
            if let index = indices[edit.task] {
                if edit.clock.wins(over: edits[index].clock) { edits[index] = edit }
            } else {
                indices[edit.task] = edits.count
                edits.append(edit)
            }
        }
        return edits
    }

    /// Judges `edits` once the answer is applied and its refusals are settled, and stores
    /// those that still wait.
    /// - Parameters:
    ///   - purged: entities that just left the account; their edits go with them.
    ///   - complete: `true` when the pull reached the end of the server's log.
    static func settle(
        _ edits: [Edit], purged: Set<EntityRef>, complete: Bool, in tx: any LocalStoreTransaction
    ) throws {
        guard !edits.isEmpty else { return }
        var waiting: [Edit] = []
        for var edit in edits where !purged.contains(edit.entity) {
            guard complete else {
                waiting.append(edit)
                continue
            }
            let queued = try tx.pendingOps(.entity(edit.entity), limit: nil).filter {
                $0.field == field && $0.commandID != nil && !$0.status.isRejected
            }
            if let text = edit.text {
                if try !isLost(edit, text: text, in: tx) {
                    edit.text = nil
                } else if !queued.contains(where: { $0.register.wins(over: edit.clock) }) {
                    try tx.saveRecoveredNote(RecoveredNote(id: edit.id.rawValue, text: text), for: edit.task)
                    edit.text = nil
                }
            }
            if edit.text != nil || queued.contains(where: { edit.clock.wins(over: $0.register) }) {
                waiting.append(edit)
            }
        }
        if try waiting != read(tx) {
            try tx.setSyncMetadata(waiting.isEmpty ? nil : JSONCoding.encode(waiting), for: key)
        }
    }

    /// `true` when the note is a document now and another device's text took the edit's place.
    private static func isLost(_ edit: Edit, text: String, in tx: any LocalStoreTransaction) throws -> Bool {
        guard let winner = try tx.fieldRegister(edit.entity, field: field), winner.wins(over: edit.clock),
            // A newer value of this device is the user's own.
            winner.device != edit.device,
            let document = try tx.fieldRegister(edit.entity, field: TaskFactField.notesDoc.rawValue),
            TaskServerFacts(values: [.notesDoc: document.value]).hasNoteDocument
        else { return false }
        // The text a task was created with reached every device together with the task, so
        // whatever replaced it was written by someone who had it.
        if let created = try tx.fieldRegister(edit.entity, field: TaskField.createdAt.rawValue),
            created.ts == edit.ts, created.device == edit.device
        {
            return false
        }
        let mine = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let theirs = self.text(winner.value).trimmingCharacters(in: .whitespacesAndNewlines)
        return !mine.isEmpty && mine != theirs
    }

    private static func text(_ value: Data) -> String {
        (try? JSONDecoder().decode(String.self, from: value)) ?? ""
    }

    /// A list that does not decode counts as empty, so it never stops a sync.
    private static func read(_ tx: any LocalStoreTransaction) throws -> [Edit] {
        guard let data = try tx.syncMetadata(key) else { return [] }
        return (try? JSONDecoder().decode([Edit].self, from: data)) ?? []
    }
}
