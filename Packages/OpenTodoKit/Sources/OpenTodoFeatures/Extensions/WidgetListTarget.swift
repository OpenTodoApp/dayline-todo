import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// Where a widget's list is in the open account now, for a tap on the widget (issue #128). The widget
/// can be older than an archive, a revoked share, a move to another workspace or a server restore, so
/// nothing but the list itself is taken from it.
public enum WidgetListTarget: Hashable, Sendable {
    /// The Inbox of an account with one workspace or none.
    case inbox
    /// The Inbox of a workspace. The window still checks that the account is in it.
    case workspace(WorkspaceID)
    case project(ProjectID, workspace: WorkspaceID?)
    /// There is no such list any more: nothing else may be opened in its place.
    case gone

    /// - Parameter repository: the account's own repository, or one scoped to a workspace: every
    ///   workspace is looked at.
    /// - Returns: `nil` when the account's data can't be read (any more).
    public static func resolve(_ place: WidgetListPlace, in repository: any Repository) async -> WidgetListTarget? {
        let repository = repository.unscoped
        guard let workspaces = await first(of: repository.workspaces()),
            let listed = await first(of: repository.listedProjects())
        else { return nil }
        switch place {
        case .inbox(nil):
            guard workspaces.count > 1 else { return .inbox }
            return workspaces.first(where: \.isDefault).map { .workspace($0.id) } ?? .gone
        case let .inbox(workspace?):
            // With one workspace left, its Inbox is that one's, and never the one the widget means.
            return workspaces.count > 1 && workspaces.contains { $0.id == workspace } ? .workspace(workspace) : .gone
        case let .project(project, namesake):
            guard listed.mark.namesake(of: project) == namesake,
                let destination = ServerFavorites.destination(
                    project, projects: Dictionary(grouping: listed.projects, by: \.id), workspaces: workspaces),
                !destination.archived
            else { return .gone }
            return .project(project, workspace: destination.workspace)
        }
    }

    private static func first<Value: Sendable>(of values: AsyncStream<Value>) async -> Value? {
        for await value in values { return value }
        return nil
    }
}
