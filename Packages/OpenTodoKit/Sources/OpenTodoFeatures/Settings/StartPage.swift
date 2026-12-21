import Foundation
import OpenTodoModel

/// A device preference for new windows only. Store IDs, never project or account names.
/// A project must still be active in the window's scoped directory before it can open.
public enum StartPage {
    public static func key(for owner: RouteOwner) -> String {
        "startPage." + owner.storageValue
    }

    public static func choice(for owner: RouteOwner, defaults: UserDefaults = .standard) -> SidebarItem {
        defaults.string(forKey: key(for: owner)).flatMap(SidebarItem.init(rawValue:)) ?? .today
    }

    public static func available(_ item: SidebarItem, in rows: [ProjectRow]) -> SidebarItem {
        guard case let .project(id) = item else { return item }
        return rows.contains { $0.id == id && !$0.project.isArchived } ? item : .today
    }

    /// Seed the same stack for compact tabs and the regular-width sidebar. Record the
    /// workspace first so its initial observation won't discard the new project route.
    public static func navigation(to item: SidebarItem, workspace: WorkspaceID? = nil) -> NavigationState {
        let destination: WideSidebarItem = switch item {
        case .today: .today
        case .inbox: .inbox
        case .upcoming: .upcoming
        case .assigned: .assigned
        case .projects: .projects
        case .filters: .filters
        case .reporting: .reporting
        case .completed: .completed
        case .trash: .trash
        case let .project(id): .project(id)
        }
        return NavigationState().entering(workspace).selectingWideSidebarItem(destination)
    }
}
