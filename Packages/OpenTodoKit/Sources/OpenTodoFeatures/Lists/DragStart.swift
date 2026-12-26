import Foundation
import OpenTodoModel
import OpenTodoRepository

/// The moment a drag began (issue #81). While the user holds a task, a server restore can put another
/// owner's project under the ID of the one below it, with the same name. What the window shows at the drop
/// doesn't tell that the user set out for the earlier one, so a drag remembers when it began
/// (``TaskLists/dropping(since:_:)``).
///
/// Dragged data can leave the app: on the Mac, every app under the pointer can read it. So it has only a
/// random ID. What was known of a restore at that moment names projects that are kept aside. It stays in
/// this process, for all its windows.
public struct DragStart: Hashable, Codable, Sendable {
    private var id = UUID()

    /// What was known of a restore when the drag began whose drop runs now, and what the window under it
    /// knows. Empty outside a drop.
    @TaskLocal static var marks: [RestoreMark] = []

    @MainActor private static var latest = DragStarts()

    /// Now, in a window that knows `mark`.
    @MainActor
    static func now(knowing mark: RestoreMark) -> DragStart { latest.now(knowing: mark) }

    /// What was known of a restore then.
    @MainActor var mark: RestoreMark { Self.latest.mark(of: self) }
}

/// The latest drags, with what was known of a restore when they began.
struct DragStarts {
    /// Far more than the user can hold at once.
    static let limit = 32
    /// Newest last.
    private var known: [(start: DragStart, mark: RestoreMark)] = []

    mutating func now(knowing mark: RestoreMark) -> DragStart {
        if let latest = known.last, latest.mark == mark { return latest.start }
        let start = DragStart()
        known.append((start, mark))
        if known.count > Self.limit { known.removeFirst() }
        return start
    }

    /// One that isn't known here is older than every restore.
    func mark(of start: DragStart) -> RestoreMark { known.last { $0.start == start }?.mark ?? RestoreMark() }
}

extension TaskLists {
    /// Now, for a drag that begins in this window.
    public var dragStart: DragStart { .now(knowing: projects.mark) }

    /// Runs `drop`, the drop of a drag that began at `starts`, as one that the user chose now
    /// (``UndoCoordinator/asChosenNow(_:)``). All drops go through here.
    ///
    /// Nothing is dropped into a project, on one of its headings or between its rows when another owner has
    /// it since the drag began, and a dragged task of such a project counts as gone. Nobody is asked or
    /// told, as for a menu from before the restore. Other places take the drag as ever, and so does the
    /// next owner's project once the user begins another one.
    /// - Parameter starts: One for each dragged item: on the iPad others can join a drag. The earliest counts.
    @discardableResult
    public func dropping<R: Sendable>(since starts: [DragStart], _ drop: () async -> R) async -> R {
        // The drag can come from a window that had heard of a restore before this one.
        let marks = starts.map { $0.mark } + [projects.mark]
        return await undo.asChosenNow {
            await DragStart.$marks.withValue(marks) { await drop() }
        }
    }

    /// Those of `projects` that another owner has since the drag began whose drop runs now, as stored now:
    /// the window may not have heard of it yet. All of them when that can't be read.
    func replacedSinceDrag(_ projects: Set<ProjectID>) async -> Set<ProjectID> {
        let marks = DragStart.marks
        guard !marks.isEmpty, !projects.isEmpty else { return [] }
        guard let now = try? await repository.restoreMark() else { return projects }
        return projects.filter { project in marks.contains { now.keepsAside(project, chosenAt: $0) } }
    }
}
