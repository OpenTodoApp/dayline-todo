import Foundation
import OpenTodoModel

/// Each label's open tasks counted from its own list, one observation per label.
///
/// For a repository that has no count of its own, and for lists that are filtered after they are
/// read. ``LiveRepository`` counts all labels with one query instead (``Repository/labelCounts()``).
package enum LabelRowCounts {
    /// The counts of `labels`, again after every change. Ends with `labels`.
    /// - Parameter rows: The open tasks of a label, as its screen lists them.
    package static func stream(
        of labels: AsyncStream<[TaskLabel]>, rows: @escaping @Sendable (LabelID) -> AsyncStream<[TaskItem]>
    ) -> AsyncStream<[LabelID: Int]> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [LabelID: Int].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let counter = LabelRowCounter(continuation)
            for await labels in labels {
                await counter.follow(Set(labels.map(\.id)), rows: rows)
            }
            await counter.stop()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

private actor LabelRowCounter {
    private let continuation: AsyncStream<[LabelID: Int]>.Continuation
    private var counts: [LabelID: Int] = [:]
    private var observers: [LabelID: Task<Void, Never>] = [:]

    init(_ continuation: AsyncStream<[LabelID: Int]>.Continuation) {
        self.continuation = continuation
    }

    func follow(_ labels: Set<LabelID>, rows: @Sendable (LabelID) -> AsyncStream<[TaskItem]>) {
        for (id, observer) in observers where !labels.contains(id) {
            observer.cancel()
            observers[id] = nil
            counts[id] = nil
        }
        for id in labels where observers[id] == nil {
            let source = rows(id)
            observers[id] = Task { [weak self] in
                for await tasks in source { await self?.count(tasks.count, of: id) }
            }
        }
        // A label that is gone is not counted any more. Without labels there is nothing to wait for.
        if labels.isEmpty || !counts.isEmpty { continuation.yield(counts) }
    }

    /// Runs in the observer's task: one that was cancelled meanwhile counts for no label any more.
    private func count(_ count: Int, of id: LabelID) {
        guard !Task.isCancelled, counts[id] != count else { return }
        counts[id] = count
        continuation.yield(counts)
    }

    func stop() {
        for observer in observers.values { observer.cancel() }
        observers = [:]
        continuation.finish()
    }
}
