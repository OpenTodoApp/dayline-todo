import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// How Today shows its tasks. Kept on this device; the list is the default.
public enum TodayLayout: String, CaseIterable, Hashable, Sendable {
    case list
    case timeline

    /// The `UserDefaults` key.
    public static let key = "OpenTodoTodayLayout"
}

/// The timeline's texts (App/Shared/DayTimeline/Timeline.xcstrings).
public enum DayTimelineStrings {
    /// The String Catalog's table.
    public static let table = "Timeline"
}

/// What the timeline's editor holds for one task until the user saves it.
public struct DayTimelineDraft: Identifiable, Hashable, Sendable {
    /// The lengths offered in the editor, in minutes. Any other can be typed.
    public static let minuteChoices = [15, 30, 45, 60, 90, 120, 180, 240]

    public let task: TaskItem
    private let originalStart: Date?
    /// Due today at ``start``.
    public var hasTime: Bool
    public var start: Date
    /// The estimate; `nil` for none.
    public var minutes: Int?

    public var id: TaskID { task.id }

    init(task: TaskItem, start: Date?, suggested: Date) {
        self.task = task
        originalStart = start
        hasTime = start != nil
        self.start = start ?? suggested
        minutes = task.estimateMinutes
    }

    /// Only the fields that differ from the task as it was opened, so a change another
    /// device made to the other one in the meantime stays.
    public var edit: DayTimelineEdit {
        var edit = DayTimelineEdit()
        if hasTime {
            if start != originalStart { edit.start = .at(start) }
        } else if originalStart != nil {
            edit.start = .untimed
        }
        if minutes != task.estimateMinutes { edit.length = .minutes(minutes) }
        return edit
    }

    /// Takes minutes as typed, in the digits of any script. An empty field is no duration;
    /// anything but a whole number becomes 0, which can't be saved.
    public mutating func typeMinutes(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            minutes = nil
            return
        }
        var value = 0
        for character in text {
            guard let digit = character.wholeNumberValue, (0...9).contains(digit) else {
                minutes = 0
                return
            }
            // Already out of range: more digits would only overflow.
            if value <= TaskItem.estimateRange.upperBound { value = value * 10 + digit }
        }
        minutes = value
    }

    /// Saving would write something the server takes.
    public var canSave: Bool {
        edit != DayTimelineEdit() && (minutes == nil || TaskItem.validEstimate(minutes) != nil)
    }
}

/// Today's timeline (issue #68, docs/timeline.md) in one window.
///
/// It shows what the window already has, Today's list and ``CalendarEventsModel``, so it is
/// limited to the window's account and workspace and works offline. Every change is one
/// command through the window's ``UndoCoordinator``: one undo step, and a change that can't
/// be stored is kept for Retry in the window's banner.
@Observable
@MainActor
public final class DayTimelineModel {
    /// One quarter hour, for the keyboard, the menus and VoiceOver.
    public enum Step: Hashable, Sendable {
        case earlier
        case later
        case shorter
        case longer
    }

    private struct ChosenFilter: Hashable {
        var scope: WorkspaceID?
        var filter: DayTimelineFilter
    }

    private var chosen: ChosenFilter?
    @ObservationIgnored private let lists: TaskLists
    @ObservationIgnored private let calendarEvents: CalendarEventsModel?
    @ObservationIgnored private let calendars: CalendarProvider
    /// The change being written. The next one waits for it: two quick steps move a task twice.
    @ObservationIgnored private var lastChange: Task<Bool, Never>?

    public init(lists: TaskLists, calendarEvents: CalendarEventsModel?, calendars: CalendarProvider = .system) {
        self.lists = lists
        self.calendarEvents = calendarEvents
        self.calendars = calendars
    }

    // MARK: - The day

    /// The day at `now`. Read in a view, it follows the lists, the calendars and the filter.
    public func timeline(at now: Date) -> DayTimeline? {
        let planner = planner(at: now)
        return planner.timeline(tasks: lists.today.tasks, events: events(on: planner.today), filter: filter)
    }

    /// The day right now, for the editor.
    public var currentDay: DayTimeline? { timeline(at: lists.now()) }

    /// The tasks named in the timeline. A choice counts only in the workspace it was made in,
    /// and only while its project is there; otherwise it is every task.
    public var filter: DayTimelineFilter {
        get {
            guard let chosen, chosen.scope == lists.workspaces.scopeID else { return .all }
            if case let .project(id) = chosen.filter, lists.projects.project(id)?.isArchived != false { return .all }
            return chosen.filter
        }
        set { chosen = ChosenFilter(scope: lists.workspaces.scopeID, filter: newValue) }
    }

    /// The projects to choose from: those with a task in `timeline`, and the chosen one, in
    /// the sidebar's order.
    public func filterProjects(in timeline: DayTimeline) -> [Project] {
        let filter = filter
        return lists.projects.rows.map(\.project).filter {
            timeline.projectIDs.contains($0.id) || filter == .project($0.id)
        }
    }

    /// The name and colour shown with a task.
    public func project(of task: TaskItem) -> Project? {
        task.projectID.flatMap(lists.projects.project)
    }

    // MARK: - What can be changed

    /// Whether `task` can get another time: open, writable for the user, and with a due date
    /// this version of the app can write.
    public func canReschedule(_ task: TaskItem) -> Bool {
        let planner = planner(at: lists.now())
        guard lists.canMove(task) else { return false }
        // Any time will do: whether the due date can be written doesn't depend on it.
        let command = planner.command(for: DayTimelineEdit(start: .at(planner.now)), of: task)
        return command.flatMap { task.unsupportedWrite(for: $0) } == nil
    }

    /// Whether `task` can get another length. An encrypted session has no approval for
    /// estimates in a shared project yet, so it refuses them there (docs/timeline.md).
    public func canResize(_ task: TaskItem, isEncryptedSession: Bool) -> Bool {
        lists.canMove(task) && !(isEncryptedSession && lists.team.team.isShared(task.projectID))
    }

    /// The editor's first values for `task`: its time today, or the start of the next free time.
    public func draft(for task: TaskItem, startingAt suggestion: Date? = nil) -> DayTimelineDraft {
        let now = lists.now()
        let planner = planner(at: now)
        let day = timeline(at: now)
        let free = suggestion ?? day?.gaps.first?.lowerBound ?? day.map { planner.start(near: now, in: $0) } ?? now
        return DayTimelineDraft(task: task, start: planner.time(of: task)?.lowerBound, suggested: free)
    }

    /// Whether saving `draft` leaves the deadline alone. Only a repeating series that comes
    /// to today from another day takes its deadline along, as wherever its date is changed
    /// (``Command/movingSeriesDates(current:)``).
    public func keepsDeadline(_ draft: DayTimelineDraft) -> Bool {
        guard case let .update(_, _, changes)? = planner(at: lists.now()).command(for: draft.edit, of: draft.task)
        else { return true }
        return changes.deadline == nil
    }

    // MARK: - Changes

    /// Where a task let go at `instant` would start (``DayTimelinePlanner/start(near:in:)``).
    public func start(near instant: Date, in day: DayTimeline) -> Date {
        planner(at: lists.now()).start(near: instant, in: day)
    }

    /// The estimate of a task that starts at `start` and is pulled to end at `end`
    /// (``DayTimelinePlanner/minutes(from:to:in:)``).
    public func minutes(from start: Date, to end: Date, in day: DayTimeline) -> Int {
        planner(at: lists.now()).minutes(from: start, to: end, in: day)
    }

    @discardableResult
    public func apply(_ edit: DayTimelineEdit, to id: TaskID) async -> Bool {
        await change(id) { _, _, _ in edit }
    }

    /// Moves or resizes the task by one quarter hour, counted from the task as stored then.
    @discardableResult
    public func step(_ id: TaskID, _ step: Step) async -> Bool {
        await change(id) { task, planner, day in Self.edit(for: step, of: task, planner, day) }
    }

    /// Whether ``step(_:_:)`` would change `task`, one of `day`.
    public func canStep(_ task: TaskItem, _ step: Step, in day: DayTimeline) -> Bool {
        Self.edit(for: step, of: task, planner(at: lists.now()), day) != nil
    }

    /// Writes what the user saved in the editor.
    @discardableResult
    public func save(_ draft: DayTimelineDraft) async -> Bool {
        guard draft.canSave else { return false }
        return await apply(draft.edit, to: draft.task.id)
    }

    private static func edit(
        for step: Step, of task: TaskItem, _ planner: DayTimelinePlanner, _ day: DayTimeline
    ) -> DayTimelineEdit? {
        guard let start = planner.time(of: task)?.lowerBound else { return nil }
        switch step {
        case .earlier, .later:
            return planner.start(steppedFrom: start, later: step == .later, in: day.window)
                .map { DayTimelineEdit(start: .at($0)) }
        case .shorter, .longer:
            return DayTimelinePlanner.minutes(steppedFrom: task.estimateMinutes, longer: step == .longer)
                .map { DayTimelineEdit(length: .minutes($0)) }
        }
    }

    /// Performs what `makeEdit` returns on the task as stored now, after the change before it.
    ///
    /// Only a task this window's Today lists: a single task can be read whatever its
    /// workspace, so an ID alone (a drag from another window) must not be enough.
    /// - Returns: `false` when nothing was written.
    private func change(
        _ id: TaskID,
        _ makeEdit: @escaping @MainActor (TaskItem, DayTimelinePlanner, DayTimeline) -> DayTimelineEdit?
    ) async -> Bool {
        let previous = lastChange
        let change = Task { [self] in
            _ = await previous?.value
            guard lists.today.tasks.contains(where: { $0.id == id }), let task = await lists.storedTask(id),
                lists.canMove(task)
            else { return false }
            let now = lists.now()
            let planner = planner(at: now)
            guard let day = timeline(at: now), let edit = makeEdit(task, planner, day),
                let command = planner.command(for: edit, of: task)
            else { return false }
            return await lists.undo.perform(command, action: edit.start == .keep ? .durationChanged : .timeChanged)
        }
        lastChange = change
        return await change.value
    }

    // MARK: - Private

    private func planner(at now: Date) -> DayTimelinePlanner {
        DayTimelinePlanner(
            now: now, calendar: calendars.current, dayStart: DayStart(minutes: lists.repository.dayStartMinutes))
    }

    private func events(on day: CalendarDay) -> [CalendarEventOccurrence] {
        guard let calendarEvents, calendarEvents.status.showsEvents else { return [] }
        return calendarEvents.occurrences(on: day)
    }
}
