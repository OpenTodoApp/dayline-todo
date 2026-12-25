import Foundation
import OpenTodoModel

/// The text of a note edit made on this device that lost to the note's new document
/// (issues #81 and #49): another app turned the note into a mergeable document while the
/// edit waited here, and wrote the document's text over it. The server keeps its value.
/// The text stays in this account's store until the user discards it, to be copied.
public struct RecoveredNote: Equatable, Sendable {
    package static let keyPrefix = "recovered_note."

    /// Names this text, for ``LocalStoreTransaction/discardRecoveredNote(for:id:)``.
    public let id: String
    /// The note as the user left it on this device, Markdown.
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// The recovered texts of one task, kept under one `sync_meta` key per task as a JSON list,
/// newest last (no migration). Never an op: nothing here is sent.
private struct RecoveredNoteList: Codable {
    struct Entry: Codable {
        var id: String
        var text: String
    }

    var entries: [Entry] = []

    static func key(_ taskID: TaskID) -> String { RecoveredNote.keyPrefix + taskID.rawValue }

    /// A list that does not decode counts as empty, so it never stops a sync.
    static func read(_ taskID: TaskID, in tx: any LocalStoreTransaction) throws -> RecoveredNoteList {
        guard let data = try tx.syncMetadata(key(taskID)) else { return RecoveredNoteList() }
        return (try? JSONDecoder().decode(RecoveredNoteList.self, from: data)) ?? RecoveredNoteList()
    }

    func write(_ taskID: TaskID, in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(entries.isEmpty ? nil : JSONEncoder().encode(self), for: Self.key(taskID))
    }
}

extension LocalStoreTransaction {
    /// The newest recovered text of the task's note, or `nil`. A task in the Trash shows
    /// none. Restoring the same ID reveals it again. A new copy has its own ID.
    /// ``purge(_:)`` removes the text with the original task.
    public func recoveredNote(for taskID: TaskID) throws -> RecoveredNote? {
        guard let newest = try RecoveredNoteList.read(taskID, in: self).entries.last,
            let task = try self.task(taskID), !task.isDeleted
        else { return nil }
        return RecoveredNote(id: newest.id, text: newest.text)
    }

    /// Discards the recovered text `id`. Any other text of the task stays, so a view that
    /// still shows an earlier one never removes a newer one; an older text that was not
    /// discarded is the next ``recoveredNote(for:)``.
    public func discardRecoveredNote(for taskID: TaskID, id: String) throws {
        var list = try RecoveredNoteList.read(taskID, in: self)
        guard list.entries.contains(where: { $0.id == id }) else { return }
        list.entries.removeAll { $0.id == id }
        try list.write(taskID, in: self)
    }

    /// Keeps `note` for the task; the same ID is kept once.
    package func saveRecoveredNote(_ note: RecoveredNote, for taskID: TaskID) throws {
        var list = try RecoveredNoteList.read(taskID, in: self)
        guard !list.entries.contains(where: { $0.id == note.id }) else { return }
        list.entries.append(.init(id: note.id, text: note.text))
        try list.write(taskID, in: self)
    }

    /// Removes every recovered text of a task that left the account.
    func removeRecoveredNotes(for taskID: TaskID) throws {
        try setSyncMetadata(nil, for: RecoveredNoteList.key(taskID))
    }
}
