import Foundation
import OpenTodoModel

/// A list in the sidebar of the Mac window (docs/design.md, "Platform layouts";
/// docs/ux-concept.md §3.3): Inbox, Today, Upcoming, Assigned to me, the project overview,
/// a project, or Completed. Search is the toolbar's search field, not a sidebar item.
public enum SidebarItem: Hashable, Sendable {
    case inbox
    case today
    case upcoming
    /// The overview of every project, the root of the sidebar's projects.
    case projects
    case filters
    case reporting
    case project(ProjectID)
    /// Every completed task, newest first, by day (issue #89).
    case completed
    case trash
    /// The open tasks assigned to the user (issue #159).
    case assigned

    /// A stable string for scene storage. The values are those the Mac stored before
    /// Upcoming moved here, so a restored window opens the same list.
    public var rawValue: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .upcoming: "upcoming"
        case .filters: "filters"
        case .reporting: "reporting"
        case .projects: "projects"
        case let .project(id): "project:\(id.rawValue)"
        case .completed: "completed"
        case .trash: "trash"
        case .assigned: "assigned"
        }
    }

    /// The item stored as ``rawValue``; `nil` for anything else.
    public init?(rawValue: String) {
        switch rawValue {
        case "inbox":
            self = .inbox
        case "today":
            self = .today
        case "upcoming":
            self = .upcoming
        case "filters": self = .filters
        case "reporting": self = .reporting
        case "projects":
            self = .projects
        case "completed":
            self = .completed
        case "trash":
            self = .trash
        case "assigned":
            self = .assigned
        default:
            let prefix = "project:"
            guard rawValue.hasPrefix(prefix), rawValue.count > prefix.count else { return nil }
            self = .project(ProjectID(String(rawValue.dropFirst(prefix.count))))
        }
    }

    /// The list this item shows, for its scroll position.
    public var listKey: ListKey {
        switch self {
        case .inbox: .inbox
        case .today: .today
        case .upcoming: .upcoming
        case .filters: .filters
        case .reporting: .reporting
        case .projects: .projects
        case let .project(id): .project(id)
        case .completed: .completed
        case .trash: .trash
        case .assigned: .assigned
        }
    }

    /// Where a task captured while this item is selected lands: the selected
    /// project, otherwise the Inbox (`nil`). docs/design.md, "Capture", Mac.
    public var captureProjectID: ProjectID? {
        if case let .project(id) = self { return id }
        return nil
    }
}

/// Keeps the keyboard flow going in a list: when the selected task leaves it (for
/// example after completing it with Space), the selection moves to a neighbour, so
/// the next key press acts on the next task.
public enum TaskSelection {
    /// The task to select instead of `id` once it leaves `rows`: the one below it, or
    /// the one above when it is the last. `nil` when it is the only row or not in
    /// `rows`.
    public static func neighbour(of id: TaskID, in rows: [TaskID]) -> TaskID? {
        guard let index = rows.firstIndex(of: id) else { return nil }
        if rows.indices.contains(index + 1) { return rows[index + 1] }
        if index > 0 { return rows[index - 1] }
        return nil
    }
}

/// Hides a column (the Mac inspector, then the sidebar) when the window becomes
/// narrower than `threshold`, and shows it again when the window is wide enough,
/// unless the user changed it in between. Only crossing the threshold acts, so a
/// column the user shows in a narrow window stays.
public struct ColumnAutoHide: Hashable, Sendable {
    public let threshold: Double
    private var isNarrow: Bool?
    private var didHide = false

    public init(threshold: Double) {
        self.threshold = threshold
    }

    /// The column's new visibility for `width`, or `nil` to leave it as it is.
    public mutating func update(width: Double, isVisible: Bool) -> Bool? {
        let narrow = width < threshold
        guard narrow != isNarrow else { return nil }
        isNarrow = narrow
        if narrow {
            guard isVisible else { return nil }
            didHide = true
            return false
        }
        guard didHide else { return nil }
        didHide = false
        return true
    }

    /// The user showed the column: it is no longer managed until the next narrowing.
    public mutating func columnShown() {
        didHide = false
    }
}

/// Whether the Mac inspector has room beside the sidebar and the task list.
///
/// When the window is narrower than the open columns need, SwiftUI's split view asks AppKit
/// for one more Update Constraints pass after another, until AppKit gives up and ends the
/// app ("more Update Constraints in Window passes than there are views in the window").
/// That happened while resizing the window, at launch in a narrow restored window, and
/// sooner with a widened sidebar or inspector. So the inspector shows only while the list
/// keeps at least ``listMinimum`` beside it.
public struct InspectorRoom: Hashable, Sendable {
    /// The narrowest the list gets beside the inspector. The split view fails at about
    /// 250 points; the rest is a margin for a resize step and the layout's lag.
    public static let listMinimum: Double = 300

    /// The window's width; `nil` until the window has been measured, as at launch.
    public var windowWidth: Double?
    /// The sidebar's width as the user left it.
    public var sidebarWidth: Double
    /// The inspector's width as the user left it, also while it is closed.
    public var inspectorWidth: Double

    public init(windowWidth: Double? = nil, sidebarWidth: Double = 248, inspectorWidth: Double = 320) {
        self.windowWidth = windowWidth
        self.sidebarWidth = sidebarWidth
        self.inspectorWidth = inspectorWidth
    }

    /// Whether the inspector fits beside the list, with the sidebar shown or not.
    public func fits(sidebarShown: Bool) -> Bool {
        guard let windowWidth else { return false }
        let sidebar = sidebarShown ? sidebarWidth : 0
        return windowWidth >= sidebar + inspectorWidth + Self.listMinimum
    }
}
