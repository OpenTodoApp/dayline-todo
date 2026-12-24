import OpenTodoModel
import OpenTodoSync

extension LiveRepository {
    /// Those of `tasks` that a server restore took out of sight in this account
    /// (``RestoreHiddenTasks``, issue #81): what still names them outside the lists has to go. None
    /// when the store can't be read.
    public nonisolated func tasksHiddenByRestore(among tasks: Set<TaskID>) async -> Set<TaskID> {
        guard !tasks.isEmpty else { return [] }
        return (try? await store.read { tx in try RestoreHiddenTasks.among(tasks, in: tx) }) ?? []
    }
}
