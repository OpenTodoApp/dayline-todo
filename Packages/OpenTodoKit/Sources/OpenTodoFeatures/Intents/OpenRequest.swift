import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel

/// A place in the app that something outside it asks to show: Open Today and Open Inbox
/// (Siri, Shortcuts), a task picked in Spotlight (WP-50), or Upcoming (the Home Screen
/// quick action and the Mac's Dock menu, WP-24).
public enum OpenRequest: Hashable, Sendable {
    case today
    case inbox
    case upcoming
    case task(TaskID)
    /// The Inbox of a workspace or a project, from a widget that is set to it (issue #128). Where it is
    /// now, and whether it still is the one the widget means, says ``WidgetListTarget``.
    case list(WidgetListPlace)
}

/// Requests to open a place, waiting for a window to take them. Only the latest counts,
/// and only one window takes it (``take(for:)``).
///
/// A task is only unique within its owner (issue #54), so a request for one names the
/// owner it was made for and only a window of that owner opens it (``take(for:)``).
public struct PendingOpenRequests: Hashable, Sendable {
    /// Increases with every request; windows observe it.
    public private(set) var count = 0
    private var pending: OpenRequest?
    private var owner: RouteOwner?

    public init() {}

    /// - Parameter owner: Whose task a ``OpenRequest/task(_:)`` names, or whose list a
    ///   ``OpenRequest/list(_:)``. Today and the Inbox need none: every owner has them.
    public mutating func request(_ request: OpenRequest, owner: RouteOwner? = nil) {
        pending = request
        self.owner = owner
        count += 1
    }

    /// The request waiting, for a window of `window`; it is gone afterwards. A task or a list of
    /// another owner, or of none (nothing says whose it is), is dropped and `nil` returned:
    /// it is never looked up in this owner's data, where another task can have its ID.
    public mutating func take(for window: RouteOwner) -> OpenRequest? {
        defer { (pending, owner) = (nil, nil) }
        guard let pending else { return nil }
        switch pending {
        case .task, .list: return owner == window ? pending : nil
        case .today, .inbox, .upcoming: return pending
        }
    }
}

extension NavigationState {
    /// The iPhone's navigation after `request`: Today, the Inbox or Upcoming at the top of
    /// its tab; a task's detail pushed onto the selected tab (Search's results stay behind
    /// it), once.
    public func opening(_ request: OpenRequest) -> NavigationState {
        var state = self
        switch request {
        case .today:
            state.selection = .today
            state.setPath([], for: .today)
        case .inbox:
            state.selection = .inbox
            state.setPath([], for: .inbox)
        case .upcoming:
            state.selection = .upcoming
            state.setPath([], for: .upcoming)
        case let .task(id):
            let path = state.path(for: state.selection)
            if path.last != .task(id) {
                state.setPath(path + [.task(id)], for: state.selection)
            }
        case .list:
            // Not a place yet: the window looks up where it is first (``WidgetListTarget``).
            break
        }
        return state
    }
}

extension SidebarItem {
    /// The Mac sidebar list that shows `task`: its project; else the Inbox; else Today
    /// when Today lists it (due, deadline or start today or earlier); else Upcoming.
    public static func home(of task: TaskItem, now: Date, calendar: Calendar) -> SidebarItem {
        if let projectID = task.projectID { return .project(projectID) }
        if task.isInInbox { return .inbox }
        if TodayBucketing.todayGroup(for: task, now: now, calendar: calendar) != nil { return .today }
        return .upcoming
    }

    /// Whether the Mac window shows the inspector next to this list. The Trash and the
    /// project overview list no task to inspect, so a task opened there would stay
    /// invisible.
    public var hasInspector: Bool {
        switch self {
        case .trash, .projects: false
        case .inbox, .today, .upcoming, .filters, .reporting, .project, .completed, .assigned: true
        }
    }

    /// The list the Mac window shows to open a task from outside it: a reminder, the
    /// notification bell, Spotlight. Whatever list is selected, the inspector is beside the
    /// result (``hasInspector``).
    ///
    /// - Parameters:
    ///   - task: The stored task; `nil` when this device has none (deleted, not shared any
    ///     more). The inspector then says that it isn't available.
    ///   - selected: The list the window shows now.
    public static func destination(
        opening task: TaskItem?, from selected: SidebarItem?, now: Date, calendar: Calendar
    ) -> SidebarItem {
        if let task { return home(of: task, now: now, calendar: calendar) }
        guard let selected, selected.hasInspector else { return .today }
        return selected
    }
}
