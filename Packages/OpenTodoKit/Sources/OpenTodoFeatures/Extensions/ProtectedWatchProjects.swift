import Foundation
import OpenTodoModel

/// The projects of an encrypted account that the user turned on for the Watch (issue #81), in the
/// order they were turned on.
///
/// ``ServerFavorites`` keeps nothing of an encrypted account: a favorite there has its project's
/// name and colour, outside the account's folder. This is for the Watch alone and holds project
/// IDs only, in the account's own folder, which its sign-out deletes
/// (``AccountDataFolder/watchProjects``). Every name comes from the account's repository, while the
/// account is unlocked. Callers ask that first; this type knows nothing of it.
public struct ProtectedWatchProjects: Sendable {
    private let store: any ServerFavoritesStore

    public init(store: any ServerFavoritesStore) {
        self.store = store
    }

    /// The choice kept in `folder`; without a folder there is none, and none is kept.
    public init(folder: AccountDataFolder?) {
        self.init(store: ServerFavoritesFile(fileURL: folder?.watchProjects))
    }

    /// The chosen projects as stored now; none when they cannot be read. Some may be gone,
    /// archived or in another workspace: ``WatchListsFeed`` leaves those out.
    public var chosen: [ProjectID] { (try? load()) ?? [] }

    /// Adds `project` at the end, or removes it. Returns the projects stored then. Changes nothing
    /// while the stored ones cannot be read.
    @discardableResult
    public func set(_ project: ProjectID, isOn: Bool) -> [ProjectID] {
        guard let stored = try? load() else { return [] }
        var projects = stored.filter { $0 != project }
        if isOn { projects.append(project) }
        guard projects != stored, let data = try? JSONEncoder().encode(projects.map(\.rawValue)),
            (try? store.save(data)) != nil
        else { return stored }
        return projects
    }

    /// Damaged data reads as no project: they can be chosen again.
    private func load() throws -> [ProjectID] {
        guard let data = try store.load() else { return [] }
        return ((try? JSONDecoder().decode([String].self, from: data)) ?? []).map { ProjectID($0) }
    }
}
