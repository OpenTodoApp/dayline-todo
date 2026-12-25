import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    public nonisolated func withheldKeys(of id: TaskID) async throws -> Set<String> {
        try await store.read { tx in try WithheldTasks.keys(of: id, in: tx) }
    }

    // MARK: - Changes from outside the app

    public nonisolated func namesakes() -> AsyncStream<[TaskID: TaskNamesake]> {
        // Rows without a mark are shown all the same. A change to one is checked when it is written.
        observeSyncedValue(default: [:]) { store in try await store.read { try WithheldTasks.namesakes(in: $0) } }
    }

    public nonisolated func isAnother(_ shown: ShownTask) async throws -> Bool {
        try await store.read { tx in try !WithheldTasks.isShown(shown, writing: shown.id, in: tx) }
    }

    public func perform(
        _ command: Command, for shown: ShownTask, ifUnchangedSince revision: CompletionRevision?
    ) async throws -> Bool {
        do {
            _ = try await perform(command, expected: revision, retrying: UndoProtection(command, for: shown))
            return true
        } catch is UndoProtection.Refusal {
            throw CommandError.taskNotFound(command.taskID)
        } catch {
            guard error is CommandError || error is CompletionSuperseded else { throw error }
            // The command can also fail because it does not fit the task that has the ID now.
            if try await isAnother(shown) { throw CommandError.taskNotFound(command.taskID) }
            guard error is CompletionSuperseded else { throw error }
            return false
        }
    }
}
