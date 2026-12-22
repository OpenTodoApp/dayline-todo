import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Assigned to me (issue #159): the open tasks assigned to the user, from every project of
/// the chosen workspace and the Inbox, next to Today and Upcoming (owner decision Q3).
///
/// Ordered as upstream's list: by due date (all-day before timed on the same day, tasks
/// without a due date last), then priority, then list order (upstream
/// web/src/lib/listGroups.ts v1.15.0, `assigned`: `compareDueThenPriority`).
@Observable
@MainActor
public final class AssignedModel {
    /// The latest tasks, in list order.
    public private(set) var tasks: [TaskItem] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendars: CalendarProvider
    private var calendar: Calendar { calendars.current }

    public init(
        repository: any Repository, undo: UndoCoordinator, status: StatusModel, projects: ProjectsModel,
        calendar: Calendar? = nil, calendars: CalendarProvider = .system
    ) {
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.calendars = calendar.map { .fixed($0) } ?? calendars
    }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// Observes the tasks until the calling task is cancelled, and orders them again in
    /// another time zone.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeTasks() }
            group.addTask { await self.observeCalendar() }
        }
    }

    private func observeCalendar() async {
        for await _ in calendars.changes() { tasks = Self.ordered(tasks, calendar: calendar) }
    }

    private func observeTasks() async {
        for await tasks in repository.assignedRows() {
            self.tasks = Self.ordered(tasks, calendar: calendar)
            hasLoaded = true
        }
    }

    /// Completes the task (or reopens it) and offers Undo. The completion haptic plays
    /// once the completion is stored, as in every other list (issues #36, #410).
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }

    /// The project name a row shows.
    public func projectName(for task: TaskItem) -> String? {
        projects.name(for: task.projectID)
    }

    /// By due date and time, then priority, then `(position, id)`.
    static func ordered(_ tasks: [TaskItem], calendar: Calendar) -> [TaskItem] {
        let keyed = tasks.map { task in
            let local = task.due?.local(in: calendar)
            let key = SortKey(date: local?.date, time: local?.time, priority: task.priority, task: task)
            return (key: key, task: task)
        }
        return keyed.sorted { $0.key < $1.key }.map(\.task)
    }

    private struct SortKey: Comparable {
        var date: CalendarDay?
        var time: WallTime?
        var priority: Int
        var task: TaskItem

        static func == (a: SortKey, b: SortKey) -> Bool { a.task.id == b.task.id }

        static func < (a: SortKey, b: SortKey) -> Bool {
            if a.date != b.date {
                guard let x = a.date else { return false }
                guard let y = b.date else { return true }
                return x < y
            }
            if a.time != b.time {
                // All-day (no time) first.
                guard let y = b.time else { return false }
                guard let x = a.time else { return true }
                return x < y
            }
            if a.priority != b.priority { return a.priority < b.priority }
            return (a.task.position, a.task.id) < (b.task.position, b.task.id)
        }
    }
}
