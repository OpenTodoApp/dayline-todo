#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge

/// The Watch's lists next to Today (issue #97, docs/watch-lists.md): ``WatchListsFeed`` with this
/// device's workspace choice and favorite projects, both only read here.
@MainActor
enum PhoneWatchLists {
    static func source(of repository: any Repository, accountKey: String) -> AsyncStream<WatchListSource> {
        let contents = WatchListsFeed.updates(
            of: repository, workspace: chosenWorkspaces(of: accountKey), favorites: favorites(of: accountKey))
        let (stream, continuation) = AsyncStream.makeStream(
            of: WatchListSource.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await content in contents { continuation.yield(WatchListSource(content)) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The workspace this device shows for the account, now and after every change.
    private static func chosenWorkspaces(of accountKey: String) -> AsyncStream<WorkspaceID?> {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkspaceID?.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let store = UserDefaultsWorkspaceChoiceStore()
            var chosen = store.chosenWorkspace(for: accountKey)
            continuation.yield(chosen)
            for await _ in NotificationCenter.default.notifications(named: UserDefaults.didChangeNotification).map({
                _ in
            }) {
                let current = store.chosenWorkspace(for: accountKey)
                guard current != chosen else { continue }
                chosen = current
                continuation.yield(current)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The account's favorite projects in their order, now and after every change. None for an
    /// account that may not have any (``ServerFavorites/allowsFavorites(_:)``) and for sample data.
    private static func favorites(of accountKey: String) -> AsyncStream<[ProjectID]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [ProjectID].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await projects in Observations({ @MainActor in favoriteProjects(of: accountKey) }) {
                continuation.yield(projects)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private static func favoriteProjects(of accountKey: String) -> [ProjectID] {
        // Read first, so a change is noticed whatever the account list says now.
        let favorites = ServerFavorites.shared
        _ = favorites.isAvailable
        guard let directory = try? LiveAccounts.defaultDirectory(),
            let account = try? LiveAccounts.registry(in: directory).load().accounts
                .first(where: { String(describing: $0.id) == accountKey })
        else { return [] }
        return favorites.rows(for: [account]).map(\.ref.value)
    }
}

extension WatchListSource {
    fileprivate init(_ content: WatchListsFeed.Content) {
        self.init(
            workspace: content.workspace.map { workspace in
                WatchLists.Workspace(
                    id: workspace.id,
                    // As the workspace switcher names it (`WorkspaceText`).
                    name: workspace.usesTranslatedDefaultName
                        ? String(localized: "Personal", table: "Workspaces") : workspace.name,
                    isDefault: workspace.isDefault)
            },
            inbox: content.inbox, upcoming: content.upcoming,
            projects: content.projects.map { Project(id: $0.project.id, name: $0.project.name, tasks: $0.tasks) })
    }
}
#endif
