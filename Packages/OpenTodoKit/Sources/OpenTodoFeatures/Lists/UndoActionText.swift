import Foundation
import OpenTodoModel

/// What the iPhone says about an ``UndoAction`` while Undo is offered ("Completed: Buy
/// milk", "Completed 3 tasks", "Deadline changed"): the key in the app's String Catalog, the catalog's table
/// and the value for the key's placeholder.
///
/// The app shows it in the bottom accessory and, on a pushed task detail, as the
/// navigation subtitle next to the toolbar's Undo (issue #178), and announces it to
/// VoiceOver (App/iOS/StatusViews.swift). The app writes the keys as literals, so Xcode
/// keeps them in the catalog; they are the same keys as here, and `UndoActionTextTests`
/// (Linux) checks each one's English and German text.
public struct UndoActionText: Hashable, Sendable {
    /// The value that fills the key's placeholder.
    public enum Argument: Hashable, Sendable {
        /// A task or project name, for `%@`.
        case text(String)
        /// A number, for `%lld`.
        case number(Int)
        /// A day, for `%@`, as the When picker shows it ("Tue 8 Dec").
        case day(CalendarDay)
        /// A repeating task's completed occurrence (issue #410): the title for `%1$@`, the
        /// occurrence's day for `%2$@` and, when there is one, the next day for `%3$@`.
        case occurrence(RepeatCompletion)
    }

    /// The catalog key, such as `"Completed: %@"`.
    public let key: String
    /// The String Catalog's table: `nil` for the app's `Localizable` catalog
    /// (App/Shared/Localizable.xcstrings), `"TaskDetail"` for the task detail's
    /// (App/iOS/TaskDetail/TaskDetail.xcstrings), `"TaskTrees"` for the task trees'
    /// (App/Shared/TaskTrees/TaskTrees.xcstrings), `"Selection"` for several selected
    /// tasks at once (App/Shared/Selection/Selection.xcstrings, issue #194), `"Teams"` for
    /// an assignee change (App/Shared/Teams/Teams.xcstrings, issue #159), `"Repeat"` for
    /// repeat rules (App/Shared/Repeat/Repeat.xcstrings, issue #312), `"Ordering"` for a
    /// task dragged or moved within its list (App/Shared/Ordering/Ordering.xcstrings,
    /// issue #336), `"Ramble"` for tasks saved from a note (App/Shared/Ramble/Ramble.xcstrings,
    /// issue #11), and "Timeline" for time or duration changes (issue #68).
    public let table: String?
    /// The value for the key's placeholder; `nil` when the key has none.
    public let argument: Argument?

    public init(_ action: UndoAction) {
        switch action {
        case let .completed(title): self.init("Completed: %@", .text(title))
        case let .completedOccurrence(completion):
            self.init(
                completion.next == nil ? Self.lastOccurrenceKey : Self.nextOccurrenceKey, .occurrence(completion),
                table: Self.repeatTable)
        case let .reopened(title): self.init("Marked as not done: %@", .text(title))
        case let .skipped(title): self.init("Skipped: %@", .text(title))
        case .retitled: self.init("Title changed")
        case .notesChanged: self.init("Notes changed")
        case .dueChanged: self.init("Due date changed")
        case let .moved(projectName?): self.init("Moved to %@", .text(projectName))
        case .moved(nil): self.init("Removed from project")
        case .reordered: self.init("Order changed", table: Self.orderingTable)
        case .priorityChanged(TaskItem.defaultPriority): self.init("Priority removed")
        case let .priorityChanged(priority): self.init("Priority set to %lld", .number(priority))
        case .timeChanged: self.init("Time changed", table: Self.timelineTable)
        case .durationChanged: self.init("Duration changed", table: Self.timelineTable)
        case .deadlineChanged: self.init("Deadline changed", table: Self.taskDetailTable)
        case .labelsChanged: self.init("Labels changed", table: Self.taskDetailTable)
        case .repeatChanged: self.init("Repeat changed", table: Self.repeatTable)
        case .repeatStopped: self.init("Repeat stopped", table: Self.repeatTable)
        case let .subtaskAdded(title): self.init("Subtask added: %@", .text(title), table: Self.taskDetailTable)
        case let .tasksAdded(title): self.init("Added: %@", .text(title), table: Self.rambleTable)
        case let .deleted(title): self.init("Deleted: %@", .text(title), table: Self.taskTreesTable)
        case let .scheduled(choice): self.init(scheduled: choice)
        case .locationChanged: self.init("Location changed", table: Self.taskDetailTable)
        case .locationRemoved: self.init("Location removed", table: Self.taskDetailTable)
        case .reminderAdded: self.init("Reminder added", table: Self.taskDetailTable)
        case .reminderChanged: self.init("Reminder changed", table: Self.taskDetailTable)
        case .reminderArmedAgain: self.init("Reminder armed again", table: Self.taskDetailTable)
        case .reminderRemoved: self.init("Reminder removed", table: Self.taskDetailTable)
        case .commentAdded: self.init("Comment added", table: Self.taskDetailTable)
        case .commentDeleted: self.init("Comment deleted", table: Self.taskDetailTable)
        // The Mac's multi-selection (issue #194); the count is at least 2.
        case let .completedTasks(count): self.init("Completed %lld tasks", .number(count), table: Self.selectionTable)
        case let .reopenedTasks(count):
            self.init("Marked %lld tasks as not done", .number(count), table: Self.selectionTable)
        case let .deletedTasks(count): self.init("Deleted %lld tasks", .number(count), table: Self.selectionTable)
        case let .structure(change): self.init(Self.key(for: change), .text(change.name), table: Self.structureTable)
        case let .projectArchived(name): self.init("Project archived: %@", .text(name), table: Self.structureTable)
        case let .projectRestored(name): self.init("Project restored: %@", .text(name), table: Self.structureTable)
        case .assigneeChanged: self.init("Assignee changed", table: Self.teamsTable)
        }
    }

    /// The structure table's key for a change (issue #320), such as `"Project added: %@"`.
    public static func key(for change: StructureUndo) -> String {
        let kind =
            switch change.kind {
            case .project: "Project"
            case .section: "Section"
            case .label: "Label"
            }
        return "\(kind) \(change.change.rawValue): %@"
    }

    /// A repeating task's occurrence completed, with the next one (issue #410). The app
    /// looks both keys up at run time (`UndoActionText.localized`), so the Repeat catalog
    /// keeps them as manual entries.
    public static let nextOccurrenceKey = "Completed: %1$@ (%2$@). Next: %3$@"
    /// A repeating task's last occurrence completed: the series is done.
    public static let lastOccurrenceKey = "Completed: %1$@ (%2$@). That was the last one."

    /// The When picker's texts (App/Shared/When/WhenText.swift `undoText`).
    private init(scheduled choice: WhenChoice) {
        switch choice {
        case .today: self.init("Moved to Today", table: Self.whenTable)
        case .thisEvening: self.init("Moved to This Evening", table: Self.whenTable)
        case .tomorrow: self.init("Moved to Tomorrow", table: Self.whenTable)
        case .weekend: self.init("Moved to the Weekend", table: Self.whenTable)
        case .nextWeek: self.init("Moved to Next Week", table: Self.whenTable)
        case .someday: self.init("Moved to Someday", table: Self.whenTable)
        case let .date(day): self.init("Moved to %@", .day(day), table: Self.whenTable)
        case .noDate: self.init("Due date removed", table: Self.whenTable)
        }
    }

    private init(_ key: String, _ argument: Argument? = nil, table: String? = nil) {
        self.key = key
        self.table = table
        self.argument = argument
    }

    /// The text in one language: `format` is the key's value in that language's
    /// catalog entry, `locale` formats a number or a day.
    public func filling(_ format: String, locale: Locale) -> String {
        switch argument {
        case nil:
            format
        case let .text(text):
            // Replaced rather than formatted: Foundation on Linux has no `%@` for a Swift
            // string, and a name with a "%" in it stays as typed.
            format.replacingOccurrences(of: "%@", with: text)
        case let .number(number):
            String(format: format, locale: locale, arguments: [number])
        case let .day(day):
            format.replacingOccurrences(
                of: "%@", with: WhenPlanner(now: Date(), calendar: .current).shortDate(day, locale: locale))
        case let .occurrence(completion):
            Self.filling(format, with: completion, locale: locale)
        }
    }

    /// The days first and the title last, so a title is never searched for a placeholder.
    private static func filling(_ format: String, with completion: RepeatCompletion, locale: Locale) -> String {
        let planner = WhenPlanner(now: Date(), calendar: .current)
        var text = format.replacingOccurrences(of: "%2$@", with: planner.shortDate(completion.date, locale: locale))
        if let next = completion.next {
            text = text.replacingOccurrences(of: "%3$@", with: planner.shortDate(next, locale: locale))
        }
        return text.replacingOccurrences(of: "%1$@", with: completion.title)
    }

    /// The task detail's table (``table``).
    public static let taskDetailTable = "TaskDetail"
    /// The task trees' table (``table``), which has the text for a deleted task.
    public static let taskTreesTable = "TaskTrees"
    /// The When picker's table (``table``), for a task moved to another day.
    public static let whenTable = "When"
    /// The multi-selection's table (``table``, ``SelectionStrings``), for several tasks
    /// completed, reopened or deleted at once (issue #194).
    public static let selectionTable = SelectionStrings.table
    /// The structure table (``table``, App/Shared/Structure/Structure.xcstrings): projects,
    /// sections and labels added, changed, deleted or moved (issue #320).
    public static let structureTable = "Structure"

    /// The teams' table (``TeamStrings``), for an assignee change (issue #159).
    public static let teamsTable = TeamStrings.table

    /// The Repeat row's table (``table``, ``RepeatStrings``), for a repeat rule set or
    /// stopped (issue #312).
    public static let repeatTable = RepeatStrings.table
    /// The ordering table (``table``, ``OrderingStrings``), for a task moved within its
    /// list (issue #336).
    public static let orderingTable = OrderingStrings.table
    /// Ramble's table (``table``, App/Shared/Ramble/Ramble.xcstrings), for tasks saved from a
    /// note (issue #11).
    public static let rambleTable = "Ramble"

    /// The timeline's table (``table``, ``DayTimelineStrings``), for a task given another
    /// time or estimate there (issue #68).
    public static let timelineTable = DayTimelineStrings.table
}

extension UndoAction {
    /// This action with each task title it names passed through `shown`: the app passes
    /// the rule that never shows an end-to-end encrypted title
    /// (`TaskTitlePresentation.text` in OpenTodoDesignSystem) before it makes a text.
    public func showingTitles(_ shown: (String) -> String) -> UndoAction {
        switch self {
        case let .completed(title): .completed(title: shown(title))
        case let .reopened(title): .reopened(title: shown(title))
        case let .skipped(title): .skipped(title: shown(title))
        case let .subtaskAdded(title): .subtaskAdded(title: shown(title))
        case let .tasksAdded(title): .tasksAdded(title: shown(title))
        case let .deleted(title): .deleted(title: shown(title))
        default: self
        }
    }

    /// This action with each name of a project, a section or a label it names passed through
    /// `shown`: the app passes the rule that never shows an end-to-end encrypted name
    /// (`StructureNamePresentation.text` in OpenTodoDesignSystem, issue #32) before it makes
    /// a text.
    ///
    /// ``moved(projectName:)`` may name a heading as "Project › Section"; each part is passed
    /// on its own, the first as a project's name and the rest as a section's. An encrypted
    /// value never contains " › ", so a part is never cut out of one, and a readable name
    /// with " › " in it comes back unchanged.
    public func showingNames(_ shown: (StructureUndo.Kind, String) -> String) -> UndoAction {
        switch self {
        case let .moved(name?):
            let parts = name.components(separatedBy: Self.headingSeparator)
            let shownParts = parts.enumerated().map { shown($0.offset == 0 ? .project : .section, $0.element) }
            return .moved(projectName: shownParts.joined(separator: Self.headingSeparator))
        case let .structure(change):
            return .structure(StructureUndo(change.kind, change.change, name: shown(change.kind, change.name)))
        case let .projectArchived(name): return .projectArchived(name: shown(.project, name))
        case let .projectRestored(name): return .projectRestored(name: shown(.project, name))
        default: return self
        }
    }

    /// Between a project's and a section's name in ``moved(projectName:)``.
    public static let headingSeparator = " › "
}
