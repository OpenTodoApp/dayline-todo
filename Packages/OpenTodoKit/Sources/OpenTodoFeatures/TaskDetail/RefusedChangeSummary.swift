import Foundation
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync

/// What "Keep Server's Version" shows (issue #299): the fields of a task and of its
/// reminders that the server refused for good, each with the value the user wanted, in
/// the task detail's order (title, notes, When, Deadline, Priority, Project, Section,
/// Labels, Where, then the planning fields, completion, deletion, the place in a list,
/// and the reminders).
///
/// The task and its reminders already show the server's values; these are the user's,
/// which stay on this device until the user keeps the server's version
/// (``Repository/discardRejectedChanges(of:)``) or edits the field again. A refused new
/// task is one item, "New task", with its title. Pure, from a ``RejectedChange`` and what
/// the detail already shows; `RefusedChangePresentation` (OpenTodoDesignSystem) puts each
/// item into words.
public struct RefusedChangeSummary: Hashable, Sendable {
    public var taskID: TaskID
    /// The server's reason code of the latest refusal (`forbidden`, `invalid`, …).
    public var reason: String
    /// What the user wanted, field by field. Empty when nothing could be listed.
    public var items: [RefusedChangeItem]

    public init(taskID: TaskID, reason: String, items: [RefusedChangeItem]) {
        self.taskID = taskID
        self.reason = reason
        self.items = items
    }

    /// - Parameters:
    ///   - change: The refused change (``Repository/rejectedChange(of:)``).
    ///   - projects: The projects, for the name of the project the user chose.
    ///   - sections: The sections the detail knows, for the name of the section chosen.
    ///   - labels: Every label that is not deleted.
    ///   - places: The saved locations, for a location linked to one.
    ///   - today: Today in the user's calendar (``TaskDetailModel/today(in:)``).
    ///   - calendar: The user's calendar and time zone.
    public init(
        _ change: RejectedChange,
        projects: [Project] = [],
        sections: [ProjectSection] = [],
        labels: [TaskLabel] = [],
        places: [Place] = [],
        today: CalendarDay,
        calendar: Calendar
    ) {
        let task = Self.taskItems(
            change, projects: projects, sections: sections, labels: labels, places: places, today: today,
            calendar: calendar)
        let reminders = change.attemptedReminders.map { reminder in
            RefusedChangeItem(
                field: .reminder, value: Self.reminderValue(reminder, fields: change.refusedReminderFields[reminder.id]))
        }
        self.init(taskID: change.taskID, reason: change.reason, items: task + reminders)
    }

    // MARK: - Task fields

    private static func taskItems(
        _ change: RejectedChange, projects: [Project], sections: [ProjectSection], labels: [TaskLabel],
        places: [Place], today: CalendarDay, calendar: Calendar
    ) -> [RefusedChangeItem] {
        let fields = Set(change.fields.compactMap(TaskField.init(rawValue:)))
        let task = change.attempted
        if fields.contains(.createdAt) {
            return [RefusedChangeItem(field: .newTask, value: .text(task.title))]
        }
        var items: [RefusedChangeItem] = []
        func add(_ field: RefusedChangeItem.Field, when changed: Set<TaskField>, _ value: () -> RefusedChangeItem.Value) {
            guard !fields.isDisjoint(with: changed) else { return }
            items.append(RefusedChangeItem(field: field, value: value()))
        }
        add(.title, when: [.title]) { .text(task.title) }
        add(.notes, when: [.description]) { task.notes.map { .text($0) } ?? .none }
        add(.when, when: [.due, .start, .evening]) { whenValue(task, today: today, calendar: calendar) }
        // Issue #68: its own row, so a refused time and duration both show. Removing a
        // duration says "Changed", because "None" here would read as no date.
        add(.when, when: [.estimateMinutes]) { task.estimateMinutes.map { .minutes($0) } ?? .changed }
        add(.deadline, when: [.deadline]) { task.deadline.map { .day($0) } ?? .none }
        add(.priority, when: [.priority]) {
            .priority((1...TaskItem.defaultPriority).contains(task.priority) ? task.priority : TaskItem.defaultPriority)
        }
        add(.project, when: [.projectID]) {
            guard let id = task.projectID else { return .none }
            return projects.first { $0.id == id }.map { .text($0.name) } ?? .changed
        }
        add(.section, when: [.sectionID]) {
            guard let id = task.sectionID else { return .none }
            return sections.first { $0.id == id && !$0.isDeleted }.map { .text($0.name) } ?? .changed
        }
        add(.labels, when: [.labels]) {
            let names = LabelLookup(labels).labels(for: task).map(\.name)
            if names.isEmpty { return task.labelIDs.isEmpty ? .none : .changed }
            return .text(names.joined(separator: ", "))
        }
        add(.location, when: [.location]) {
            let shown = TaskDetailWhere(task: task, places: places)
            if case .none = shown { return .none }
            return shown.title.map { .text($0) } ?? .changed
        }
        add(.partOfDay, when: [.dayPart]) {
            switch task.dayPart {
            case .morning?: .morning
            case .afternoon?: .afternoon
            case nil: .none
            }
        }
        add(.sector, when: [.sector]) { task.sector.map { .text($0.wireValue) } ?? .none }
        add(.completion, when: [.completedAt]) { .completed(task.completedAt != nil) }
        add(.deletion, when: [.deletedAt]) { .deleted(task.deletedAt != nil) }
        add(.placement, when: [.position, .parentID, .workspaceID]) { .changed }
        return items
    }

    /// What the When row would say for the user's plan.
    private static func whenValue(_ task: TaskItem, today: CalendarDay, calendar: Calendar) -> RefusedChangeItem.Value {
        switch TaskDetailWhen(task: task, today: today, calendar: calendar) {
        case .noDate: .noDate
        case .someday: .someday
        case .thisEvening: .thisEvening
        case let .due(due): .due(due)
        case let .starts(day): .starts(day)
        }
    }

    // MARK: - Reminders

    /// What the user wanted of one reminder, from its refused fields (wire names, upstream
    /// docs/sync.md v1.15.0, "Schema (v1)", `reminder`).
    private static func reminderValue(_ reminder: Reminder, fields: [String]?) -> RefusedChangeItem.Value {
        let fields = Set(fields ?? [])
        if fields.contains("deleted_at"), reminder.isDeleted {
            return .reminderRemoved
        }
        if reminder.isLocationReminder, !fields.isDisjoint(with: ["kind", "radius_m", "created_at", "deleted_at"]) {
            return .locationReminder(arrive: reminder.kind == .arrive, radiusMeters: reminder.radiusMeters)
        }
        if fields.contains("fire_at") {
            return reminder.fireAt.map { .reminderTime($0) } ?? .none
        }
        if fields.contains("dismissed_at") {
            return .reminderDismissed(reminder.isDismissed)
        }
        return .changed
    }
}
