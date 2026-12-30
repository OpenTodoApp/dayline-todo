import Foundation
import OpenTodoModel

/// The completion control's name and symbol. Pure, so it is tested on Linux.
///
/// A skipped occurrence record (``TaskItem/isSkippedOccurrence``, issue #417) is not a
/// completion: its state reads "Skipped", its symbol is not the checkmark, and its action
/// is "Undo Skip", which reopens the occurrence like any reopen.
public struct CompletionPresentation: Hashable, Sendable {
    /// The action name: "Complete" for an open task, "Mark as not done" for a done one,
    /// "Undo Skip" for a skipped occurrence.
    public var actionName: String
    /// The state in words for VoiceOver ("Completed", "Skipped"), `nil` for an open task.
    public var statusText: String?
    /// SF Symbol name: an empty circle, a filled checkmark circle when done, or a skip
    /// mark in a circle when skipped.
    public var symbolName: String
    /// The task is a skipped occurrence record: the control is neutral, not the accent
    /// colour of a completion.
    public var isSkipped: Bool
    /// The circle's colour while the task is open: red for priority 1, orange for
    /// priority 2, otherwise `nil` (neutral). Always `nil` when done: a done circle is
    /// the accent colour whatever the priority, so a done priority 1 task doesn't read
    /// as an error in Completed and Search (design review L-8).
    public var tint: PriorityPresentation.Tint?

    /// - Parameters:
    ///   - isCompleted: The task has `completed_at`.
    ///   - isSkipped: It is a skipped occurrence record; counts only with `isCompleted`.
    public init(
        isCompleted: Bool, isSkipped: Bool = false, priority: Int = TaskItem.defaultPriority,
        locale: Locale = .current
    ) {
        let text = Localizer(locale: locale)
        let skipped = isCompleted && isSkipped
        self.isSkipped = skipped
        if skipped {
            actionName = text(.undoSkip)
            statusText = text(.skipped)
            symbolName = Self.skippedSymbolName
        } else {
            actionName = isCompleted ? text(.markAsNotDone) : text(.complete)
            statusText = isCompleted ? text(.completed) : nil
            symbolName = isCompleted ? "checkmark.circle.fill" : "circle"
        }
        tint = isCompleted ? nil : PriorityPresentation.Tint(priority: priority)
    }

    /// The control of `task`: open, done or skipped.
    public init(task: TaskItem, locale: Locale = .current) {
        self.init(
            isCompleted: task.isCompleted, isSkipped: task.isSkippedOccurrence, priority: task.priority,
            locale: locale)
    }

    /// The symbol of a skipped occurrence's control: Skip's own symbol, in the circle.
    public static let skippedSymbolName = "forward.end.circle"
    /// The symbol beside the word "Skipped" in a row, as on the Skip action.
    public static let skippedStatusSymbolName = "forward.end"
}

/// The empty states every list must handle (docs/design.md "States every screen
/// must handle").
public enum EmptyStateKind: String, Hashable, Sendable, CaseIterable {
    /// Today has nothing due: "Nothing planned for today".
    case today
    /// The Inbox is empty: "Inbox zero".
    case inbox
}

/// Text and symbol of an empty state. Pure, so it is tested on Linux.
public struct EmptyStatePresentation: Hashable, Sendable {
    public var title: String
    public var message: String
    public var symbolName: String
    /// The title of the add action ("Add task").
    public var actionTitle: String

    public init(_ kind: EmptyStateKind, locale: Locale = .current) {
        let text = Localizer(locale: locale)
        switch kind {
        case .today:
            title = text(.emptyTodayTitle)
            message = text(.emptyTodayMessage)
            symbolName = "sun.max"
        case .inbox:
            title = text(.inboxZeroTitle)
            message = text(.inboxZeroMessage)
            symbolName = "tray"
        }
        actionTitle = text(.addTask)
    }
}

/// Texts of ``QuickAddField``. Pure, so it is tested on Linux.
public struct QuickAddPresentation: Hashable, Sendable {
    /// The placeholder of the text field ("New task").
    public var placeholder: String
    /// The name of the add button ("Add task").
    public var addActionName: String

    public init(locale: Locale = .current) {
        let text = Localizer(locale: locale)
        placeholder = text(.newTaskPlaceholder)
        addActionName = text(.addTask)
    }
}
