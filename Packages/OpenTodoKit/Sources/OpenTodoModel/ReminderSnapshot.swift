import Foundation

/// The account's local scheduling data. Only open tasks with live reminders, their
/// project ancestry and linked saved places are needed.
public struct ReminderSnapshot: Hashable, Sendable {
    public var tasks: [TaskItem]
    public var reminders: [Reminder]
    public var projects: [Project]
    public var places: [Place]
    /// ``TaskNamesake/mark`` of those of ``tasks`` that have the ID of an earlier one (issue #81).
    /// A notification carries it, so its buttons never change another task.
    public var namesakes: [TaskID: String]

    public init(
        tasks: [TaskItem] = [], reminders: [Reminder] = [], projects: [Project] = [], places: [Place] = [],
        namesakes: [TaskID: String] = [:]
    ) {
        self.tasks = tasks
        self.reminders = reminders
        self.projects = projects
        self.places = places
        self.namesakes = namesakes
    }

    /// Each dependency is looked up once, including missing rows. Walk ancestry from
    /// the candidates so the cost depends on reminders and their references.
    package static func collect(
        _ reminders: some Sequence<Reminder>,
        task: (TaskID) throws -> TaskItem?,
        project: (ProjectID) throws -> Project?,
        place: (PlaceID) throws -> Place?
    ) rethrows -> ReminderSnapshot {
        var tasks: [TaskID: TaskItem?] = [:]
        var eligible: [TaskID: TaskItem?] = [:]
        var projects: [ProjectID: Project?] = [:]
        var places: [PlaceID: Place?] = [:]
        var candidates: [Reminder] = []

        func readTask(_ id: TaskID) throws -> TaskItem? {
            if let cached = tasks[id] { return cached }
            let row = try task(id)
            tasks[id] = .some(row)
            return row
        }

        for reminder in reminders where reminder.isSchedulingCandidate {
            let id = reminder.taskID
            if eligible[id] == nil {
                var open: TaskItem?
                if let row = try readTask(id), !row.isCompleted, !row.isDeleted {
                    open = row
                    var next = row.projectID
                    while let projectID = next, projects[projectID] == nil {
                        let parent = try project(projectID)
                        projects[projectID] = .some(parent)
                        next = parent?.parentID
                    }
                }
                eligible[id] = .some(open)
            }
            guard let task = eligible[id] ?? nil else { continue }
            if reminder.kind?.isLocation == true, let placeID = task.location?.placeID, places[placeID] == nil {
                places[placeID] = .some(try place(placeID))
            }
            candidates.append(reminder)
        }
        return ReminderSnapshot(
            tasks: eligible.values.compactMap { $0 }.sorted { $0.id < $1.id },
            reminders: candidates.sorted { $0.id < $1.id },
            projects: projects.values.compactMap { $0 }.sorted { $0.id < $1.id },
            places: places.values.compactMap { $0 }.sorted { $0.id < $1.id })
    }
}

extension Reminder {
    /// A time candidate can enter the scheduling window later. Keep the date test in
    /// the scheduler so a clock change can replan the same committed data.
    fileprivate var isSchedulingCandidate: Bool {
        guard !isDeleted, let kind else { return false }
        switch kind {
        case .relative, .absolute, .deadline:
            guard let fireAt else { return false }
            return dismissedAt.map { $0 < fireAt } ?? true
        case .arrive, .leave:
            return !isDismissed && isValidLocationReminder
        case .other:
            return false
        }
    }
}
