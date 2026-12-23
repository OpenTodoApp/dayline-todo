import OpenTodoModel
import OpenTodoPersistence

extension LiveRepository {
    /// A discard in another window only changes local metadata. It has no outbox op.
    package nonisolated func recoveredNotes(for taskID: TaskID) -> AsyncStream<RecoveredNote?> {
        if let sqlite = store as? SQLiteLocalStore {
            return sqlite.observeRecoveredNote(for: taskID)
        }
        return observeSyncedValue { store in
            try await store.read { try $0.recoveredNote(for: taskID) }
        }
    }

    package func discardRecoveredNote(for taskID: TaskID, id: String) async throws {
        try await store.write { try $0.discardRecoveredNote(for: taskID, id: id) }
    }
}
