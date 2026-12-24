import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Both are read in one transaction, so neither can be older than the other. A change of the
    /// records alone counts too: another owner's project can have the same values.
    public nonisolated func listedProjects() -> AsyncStream<ListedProjects> {
        let changes = store.observeProjects()
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            for await _ in changes { signal.yield() }
            signal.finish()
        }
        signal.onTermination = { _ in forwarding.cancel() }
        return observeSyncedValue(also: signals) { store in
            try await store.read { tx in
                let projects = try tx.liveProjects().sortedForList()
                do {
                    return ListedProjects(projects: projects, mark: RestoreMark(try RestoreProtection.mark(in: tx)))
                } catch LocalStoreError.corruptValue {
                    // As in ``restoreMark()``. Nothing can be written into a project then.
                    return ListedProjects(projects: projects, mark: RestoreMark())
                }
            }
        }
    }
}
