#if os(macOS)
import OpenTodoFeatures
import OpenTodoModel

/// The task a Mac window is opening for something outside its lists: a tapped reminder, a
/// Spotlight result, a widget's link, the notification bell. Which list shows a task is only
/// known once it was read, and the window can have moved on by then (issue #54):
///
/// - Another request, or a list the user chose, came later. The latest wins.
/// - Another account is open. Its content uses the same window and the same stored sidebar
///   selection, where the previous account's task has no place, even if its ID exists there.
@MainActor
final class MacTaskOpening {
    private var reading: Task<Void, Never>?

    /// Reads a task and shows it, unless something else was opened meanwhile.
    /// - Parameters:
    ///   - isCurrent: Whether the window still shows the account `read` reads from.
    ///   - show: Gets `nil` for a task this account doesn't have (any more).
    func open(
        reading read: @escaping @MainActor () async -> TaskItem?, isCurrent: @escaping @MainActor () -> Bool,
        show: @escaping @MainActor (TaskItem?) -> Void
    ) {
        cancel()
        reading = Task { [weak self] in
            let task = await read()
            guard !Task.isCancelled else { return }
            self?.reading = nil
            guard isCurrent() else { return }
            show(task)
        }
    }

    /// Something else was opened, or the window's content is gone.
    func cancel() {
        reading?.cancel()
        reading = nil
    }
}
#endif
