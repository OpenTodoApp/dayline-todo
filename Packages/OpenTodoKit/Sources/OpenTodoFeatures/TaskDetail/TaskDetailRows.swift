import Foundation
import OpenTodoModel

/// The property rows of the iPhone task detail (WP-37, issue #66; docs/ux-concept.md
/// §3.2 "Task detail"), below the title, the notes and the subtasks, in this order:
/// **When**, **Deadline**, **Priority**, **Project** (with **Section** when the project
/// has sections), **Labels**, **Where**, **Reminder**. Every row is edited in place and
/// saves at once (``TaskDetailModel``): Where opens the location editor
/// (``LocationEditorModel``, issue #93), Reminder the task's location reminders
/// (``TaskDetailReminders``).
///
/// Pure: everything comes from the task, what the repository lists next to it, and an
/// injected `today`. The app turns each value into text with the `TaskDetail` String
/// Catalog (App/iOS/TaskDetail/TaskDetail.xcstrings); the keys are listed here
/// (``localizationKeys``) so a Linux test can check that each has English and German text.
public struct TaskDetailRows: Hashable, Sendable {
    /// What the When row says. Tapping it opens the When sheet (WP-37b).
    public var when: TaskDetailWhen
    /// The deadline, `nil` for none.
    public var deadline: TaskDetailDeadline?
    /// 1 (highest) to 3, or 4 (``TaskItem/defaultPriority``) for "No priority".
    public var priority: Int
    /// The project's name, `nil` without a project. A project this client does not know
    /// (yet) has no name either; the row then says "No project" until it arrives.
    public var projectName: String?
    /// Where the Section row is, and what it offers; `nil` hides the row.
    public var section: TaskDetailSection?
    /// The task's labels that exist, in the task's order; unknown and deleted IDs are
    /// left out (``LabelLookup``).
    public var labels: [TaskLabel]
    /// The task's location (issue #93).
    public var location: TaskDetailWhere
    /// The task's reminders as WP-45 defines them.
    public var reminders: TaskDetailReminders

    /// - Parameters:
    ///   - task: The task.
    ///   - projectName: The task's project name, `nil` without one.
    ///   - sections: The sections of the task's project (``Repository/sections(_:)``):
    ///     not deleted, in list order. Pass `[]` while they are unknown.
    ///   - labels: Every label that is not deleted (``Repository/labels()``).
    ///   - places: The saved locations (``Repository/places()``), for linked task
    ///     locations.
    ///   - reminders: The task's reminders (``Repository/reminders(of:)``).
    ///   - today: Today in the user's calendar.
    ///   - calendar: The user's calendar and time zone, for the due date's local day.
    public init(
        task: TaskItem,
        projectName: String?,
        sections: [ProjectSection],
        labels: [TaskLabel],
        places: [Place],
        reminders: [Reminder],
        today: CalendarDay,
        calendar: Calendar
    ) {
        when = TaskDetailWhen(task: task, today: today, calendar: calendar)
        deadline = task.deadline.map { TaskDetailDeadline(day: $0, today: today, isCompleted: task.isCompleted) }
        priority = (1...TaskItem.defaultPriority).contains(task.priority) ? task.priority : TaskItem.defaultPriority
        self.projectName = task.projectID == nil ? nil : projectName
        section = TaskDetailSection(task: task, sections: sections)
        self.labels = LabelLookup(labels).labels(for: task)
        location = TaskDetailWhere(task: task, places: places)
        self.reminders = TaskDetailReminders(task: task, reminders: reminders, places: places)
    }

    /// The priority picker's choices, top to bottom: "Priority 1" … "Priority 3", then
    /// "No Priority" (4, ``TaskItem/defaultPriority``).
    public static let priorityLevels = Array(1...TaskItem.defaultPriority)

    /// The catalog key of a priority level's name: "Priority %lld" (1 to 3, the number
    /// is the argument) or "No Priority".
    public static func priorityKey(_ level: Int) -> String {
        level == TaskItem.defaultPriority ? "No Priority" : "Priority %lld"
    }

    /// Every key of the `TaskDetail` String Catalog that the detail uses.
    public static let localizationKeys: [String] = [
        // Row titles
        "When", "Deadline", "Priority", "Project", "Section", "Labels", "Reminder", "Subtasks",
        // Subtasks
        "Add subtask", "Adds a subtask to the end of the checklist", "Open Task",
        // When
        "No Date", "Someday", "This Evening", "Starts %@", "Opens the When picker",
        // The suggestion for a date typed into the title (issue #350)
        "Set When: %@?", "%@ Set When: %@?", "Dismiss suggestion", "Uses the date in the title. The title stays as it is.",
        // Deadline
        "Today", "Tomorrow", "Yesterday", "Next Week", "No Deadline", "Date", "Cancel",
        "Opens the deadline picker",
        // Priority, project, section, labels
        "Priority %lld", "No Priority", "No project", "No Section", "None", "No labels",
        // Reminders
        "When I arrive", "When I leave", "When I arrive at %@", "When I leave %@", "Within %@", "Armed",
        "Dismissed", "Not armed", "Not armed: the task is done", "Not armed: the task has no location",
        "Not armed: the location has no point on the map", "Other reminders: %lld",
        // Chips and breadcrumb (issue #318)
        "Inbox", "Remove %@", "Adds a date, deadline, repeat rule, priority, label, location or reminder",
        "Adds a date, deadline, repeat rule, priority, label, location, reminder or assignee",
        "Moves the task to another project or section", "%@ · %@",
        // Footer
        "Created %@",
        // Undo: the toast and VoiceOver (iPhone), Edit › Undo and VoiceOver (Mac)
        "Deadline changed", "Labels changed", "Subtask added: %@", "Deadline Change", "Labels Change",
        "Add Subtask",
        // Comments (issue #159): the undo texts; the thread's own texts are the design
        // system's (`CommentThreadText`).
        "Comment added", "Comment deleted", "Add Comment", "Delete Comment",
    ] + LocationEditorText.localizationKeys
}

/// The quick choices of the Deadline sheet, above its calendar: the day each one sets
/// comes from the When planner, so "Next Week" is the same day as in the When sheet.
public enum TaskDetailDeadlineChoice: String, Hashable, Sendable, CaseIterable, Identifiable {
    case today
    case tomorrow
    case nextWeek

    public var id: String { rawValue }

    /// The day the choice sets.
    public func day(in planner: WhenPlanner) -> CalendarDay {
        switch self {
        case .today: planner.today
        case .tomorrow: planner.today.adding(days: 1)
        case .nextWeek: planner.nextWeekDay
        }
    }

    /// The When choice with the same day, for its symbol and its VoiceOver label.
    public var whenChoice: WhenChoice {
        switch self {
        case .today: .today
        case .tomorrow: .tomorrow
        case .nextWeek: .nextWeek
        }
    }

    /// The catalog key of the choice's name.
    public var titleKey: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }
}

/// What the **When** row says: the plan the When sheet changes (WP-37b; see
/// ``WhenChoice`` for the fields each choice writes).
public enum TaskDetailWhen: Hashable, Sendable {
    /// No due date and nothing deferred: "No Date".
    case noDate
    /// Parked (`start: "someday"`): "Someday".
    case someday
    /// Due today in This Evening (`evening`): "This Evening".
    case thisEvening
    /// A due date, said as the task row says it ("Tomorrow, 09:30", "Overdue for 3
    /// days"; ``DuePresentation`` in the design system).
    case due(Due)
    /// No due date, deferred to a later start day: "Starts Fri 13 Mar". A start day
    /// that has come defers nothing, so such a task reads "No Date".
    case starts(CalendarDay)

    public init(task: TaskItem, today: CalendarDay, calendar: Calendar) {
        if task.isSomeday, task.due == nil {
            self = .someday
        } else if let due = task.due {
            self = task.evening && due.local(in: calendar).date == today ? .thisEvening : .due(due)
        } else if task.isDeferred(today: today), let day = task.start?.day {
            self = .starts(day)
        } else {
            self = .noDate
        }
    }
}

/// The **Deadline** row: the day the task must be finished by (WP-27b). The row opens the
/// Deadline sheet (``TaskDetailDeadlineChoice``, a calendar, No Deadline);
/// ``TaskDetailModel/setDeadline(_:)`` saves the choice.
public struct TaskDetailDeadline: Hashable, Sendable {
    public var day: CalendarDay
    /// Today, in the account's days, that ``daysFromToday`` counts from: for the deadline's
    /// words (the design system's `DeadlinePresentation`, one source for row and detail).
    public var today: CalendarDay
    /// Days from today to the deadline: 0 today, 1 tomorrow, negative when it has passed.
    public var daysFromToday: Int
    /// The deadline is before today and the task is still open. Said in words ("Passed"),
    /// colour only adds to it.
    public var isPassed: Bool

    public init(day: CalendarDay, today: CalendarDay, isCompleted: Bool) {
        self.day = day
        self.today = today
        daysFromToday = today.days(until: day)
        isPassed = daysFromToday < 0 && !isCompleted
    }

    /// The catalog key of a relative name ("Today", "Tomorrow", "Yesterday"); `nil` when
    /// the day is shown as a date.
    public var relativeNameKey: String? {
        switch daysFromToday {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        default: nil
        }
    }
}

/// The **Section** row: shown when the task is in a project that has sections, and the
/// task is not a subtask (a subtask follows its parent, so it is not moved on its own).
public struct TaskDetailSection: Hashable, Sendable {
    /// The project's sections, in list order: the picker's choices after "No section".
    public var options: [ProjectSection]
    /// The task's section, `nil` for "No section". A section that is unknown, deleted or
    /// in another project counts as "No section", as in the project's list
    /// (``SectionGrouping``).
    public var current: ProjectSection?

    /// `nil` when the row is hidden: no project, no sections, or a subtask.
    public init?(task: TaskItem, sections: [ProjectSection]) {
        guard let projectID = task.projectID, task.parentID == nil else { return nil }
        let options = sections.filter { $0.projectID == projectID && !$0.isDeleted }.sortedForList()
        guard !options.isEmpty else { return nil }
        self.options = options
        current = options.first { $0.id == task.sectionID }
    }
}

/// The **Reminder** row: the task's location reminders with their state, as WP-45
/// defines it (``Reminder/isArmed(task:places:)``), and how many other reminders it has.
///
/// The row opens the task's location reminders (issue #93): add one at the task's place
/// (``LocationReminderDraft``), change its direction or radius, arm a dismissed one again,
/// remove one. Other kinds are counted, never changed: this client writes location
/// reminders only (owner decision).
public struct TaskDetailReminders: Hashable, Sendable {
    /// `arrive` and `leave` reminders, by creation time.
    public var location: [TaskDetailLocationReminder]
    /// Reminders of every other kind (relative, absolute, deadline, kinds a newer server
    /// adds). This client neither shows their times nor changes them.
    public var otherCount: Int
    /// Whether **When I arrive** and **When I leave** can be added now.
    public var availability: LocationReminderAvailability
    /// The place a new reminder watches: the location's name, else its address; `nil`
    /// without one (the form then says "the task’s location").
    public var placeName: String?

    public init(task: TaskItem, reminders: [Reminder], places: [Place]) {
        let mine = reminders.filter { $0.taskID == task.id && !$0.isDeleted }.sortedForList()
        let placesByID = Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        location = mine.filter(\.isLocationReminder).map {
            TaskDetailLocationReminder($0, task: task, places: placesByID)
        }
        otherCount = mine.count - location.count
        availability = LocationReminderAvailability(task: task, places: placesByID)
        let resolved = task.location?.resolved(with: placesByID)
        placeName = resolved.flatMap { $0.isReadable ? ($0.name ?? $0.address) : nil }
    }

    /// No reminders at all: the row says "None".
    public var isEmpty: Bool { location.isEmpty && otherCount == 0 }
}

/// One location reminder of the Reminder row.
public struct TaskDetailLocationReminder: Identifiable, Hashable, Sendable {
    public enum Direction: Hashable, Sendable {
        /// `arrive`: "When I arrive".
        case arrive
        /// `leave`: "When I leave".
        case leave
    }

    /// Whether a phone watches the reminder now (``Reminder/isArmed(task:places:)``),
    /// and if not, why, in the order the reasons are checked.
    public enum State: Hashable, Sendable {
        case armed
        /// Dismissed on some device ("Dismiss … turns this reminder off on all your
        /// devices", upstream docs/location-reminders.md v1.15.0).
        case dismissed
        /// The task is done (or deleted): its reminders stop.
        case taskDone
        /// The task has no location.
        case noLocation
        /// The location has no point on the map (an address alone, or a value this
        /// client cannot read, such as an encrypted one).
        case noPoint
        /// Not a valid location reminder (a radius outside 100…5000 m, or a time).
        case invalid
    }

    public var id: ReminderID
    public var direction: Direction
    /// `radius_m`, metres; `nil` when the server sent none.
    public var radiusMeters: Int?
    /// The name of the task's location (a linked saved location's current name), or its
    /// address when it has no name; `nil` without a readable location.
    public var placeName: String?
    public var state: State
    /// The reminder as stored, for the commands that change it.
    public var reminder: Reminder

    public init(_ reminder: Reminder, task: TaskItem, places: [PlaceID: Place]) {
        self.reminder = reminder
        id = reminder.id
        direction = reminder.kind == .leave ? .leave : .arrive
        radiusMeters = reminder.radiusMeters
        let location = task.location.map { $0.resolved(with: places) }
        placeName = location.flatMap { $0.isReadable ? ($0.name ?? $0.address) : nil }
        state = Self.state(of: reminder, task: task, location: location, places: places)
    }

    private static func state(
        of reminder: Reminder, task: TaskItem, location: TaskLocation?, places: [PlaceID: Place]
    ) -> State {
        if reminder.isArmed(task: task, places: places) { return .armed }
        if reminder.isDismissed { return .dismissed }
        if task.isCompleted || task.isDeleted { return .taskDone }
        guard let location else { return .noLocation }
        guard location.isReadable, location.coordinate != nil else { return .noPoint }
        return .invalid
    }

    /// Its direction and radius can be changed, and it can be removed: a valid location
    /// reminder (one with a time or a radius outside 100…5000 m is refused,
    /// ``UnsupportedWrite/invalidLocationReminder``).
    public var canEdit: Bool { reminder.isValidLocationReminder }

    /// **Arm Again** is offered: the reminder is dismissed ("**Arm again** in the
    /// reminder's menu turns a dismissed one back on", docs/location-reminders.md).
    public var canArmAgain: Bool { reminder.isDismissed && reminder.isValidLocationReminder }

    /// The catalog key of the reminder's name: with the place's name as the argument
    /// when there is one.
    public var titleKey: String {
        switch (direction, placeName != nil) {
        case (.arrive, false): "When I arrive"
        case (.leave, false): "When I leave"
        case (.arrive, true): "When I arrive at %@"
        case (.leave, true): "When I leave %@"
        }
    }

    /// The catalog key of the state.
    public var stateKey: String {
        switch state {
        case .armed: "Armed"
        case .dismissed: "Dismissed"
        case .taskDone: "Not armed: the task is done"
        case .noLocation: "Not armed: the task has no location"
        case .noPoint: "Not armed: the location has no point on the map"
        case .invalid: "Not armed"
        }
    }
}

/// The **Where** row (issue #93): the task's location as it is shown, a linked saved
/// location's current values while it exists (``TaskLocation/resolved(with:)``).
public enum TaskDetailWhere: Hashable, Sendable {
    /// No location: "None".
    case none
    /// End-to-end encrypted: "Encrypted" ("A device that is locked shows *Encrypted* and no
    /// map", upstream docs/locations-and-places.md v1.15.0).
    case encrypted
    /// A value this client cannot read (a newer server's member): "Encrypted" is wrong, so
    /// the row says the location can't be read here.
    case unreadable
    case location(TaskDetailLocation)

    public init(task: TaskItem, places: [Place]) {
        guard let stored = task.location else {
            self = .none
            return
        }
        let location = stored.resolved(with: places)
        if location.isEncrypted {
            self = .encrypted
        } else if let shown = TaskDetailLocation(location) {
            self = .location(shown)
        } else {
            self = .unreadable
        }
    }

    /// The location's one line, `nil` without a readable one.
    public var title: String? {
        if case let .location(location) = self { return location.title }
        return nil
    }

    /// **Open in Maps** (``MapsLink``): `nil` hides it, without a readable location with a
    /// point on the map or an address.
    public var mapsURL: URL? {
        if case let .location(location) = self { return MapsLink.url(for: location) }
        return nil
    }
}

/// A readable location of the Where row.
public struct TaskDetailLocation: Hashable, Sendable {
    /// Its name, else its address, else its coordinates (``TaskLocation/label``).
    public var title: String
    /// The address under a name; the coordinates under a name or an address without
    /// coordinates in the title; `nil` when the title says it all.
    public var subtitle: String?
    /// The point on the map, if any: location reminders need one.
    public var coordinate: Coordinate?
    /// The stored address, if any: **Open in Maps** uses it for a location without a
    /// point (``MapsLink``).
    public var address: String?
    /// Linked to a saved location that exists ("A task linked to a saved location follows
    /// it").
    public var isSaved: Bool

    init?(_ location: TaskLocation) {
        guard let title = location.label else { return nil }
        self.title = title
        if location.name != nil, let address = location.address {
            subtitle = address
        } else if title != location.coordinate?.typedText {
            subtitle = location.coordinate?.typedText
        } else {
            subtitle = nil
        }
        coordinate = location.coordinate
        address = location.address
        isSaved = location.placeID != nil
    }
}
