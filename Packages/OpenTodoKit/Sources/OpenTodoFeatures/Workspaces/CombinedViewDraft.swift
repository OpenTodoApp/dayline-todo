import Foundation
import OpenTodoModel

/// The saved view editor's own copy of a view (issue #58). Refreshing the list behind the
/// editor never changes it.
public struct CombinedViewDraft: Identifiable, Sendable {
    public let id = UUID()
    /// The view being edited; `nil` for a new one.
    public let original: WorkspaceViews.Saved?
    public var name: String
    public var sources: Set<WorkspaceRef>

    public init(_ view: WorkspaceViews.Saved?) {
        original = view
        name = view?.name ?? ""
        sources = view?.sources ?? []
    }

    /// Whether closing the editor would lose something: it must not be swiped away then.
    public var isEdited: Bool {
        name != (original?.name ?? "") || sources != (original?.sources ?? [])
    }

    /// The store keeps only sources on `servers`, and no view without a name or a source.
    public func canSave(on servers: [StoredAccount]) -> Bool {
        let owners = Set(servers.map { RouteOwner.account($0.id) })
        return !title.isEmpty && sources.contains { owners.contains($0.owner) }
    }

    /// Saves and selects the view. `false` when the store did not take it: its file can't be
    /// read, the view was removed in another window or every source is gone. Keep the editor
    /// open then, the text is nowhere else.
    @MainActor
    public func save(in store: ServerViewStore) -> Bool {
        let existing = Set(store.views.saved.map(\.id))
        store.save(id: original?.id, name: name, sources: sources)
        guard store.isAvailable, let view = store.views.selectedView else { return false }
        let isTarget = original.map { $0.id == view.id } ?? !existing.contains(view.id)
        return isTarget && view.name == title && !view.sources.isEmpty && view.sources.isSubset(of: sources)
    }

    /// The chosen workspaces of `owner` that `result` does not list. They stay in the editor,
    /// so that no source is saved unseen; one of the original view also stays after it is
    /// switched off.
    public func missing(from result: CombinedServer, of owner: RouteOwner) -> [WorkspaceRef] {
        sources.union(original?.sources ?? []).filter { $0.owner == owner }
            .subtracting(result.sources.map(\.id))
            .sorted { ($0.value?.rawValue ?? "") < ($1.value?.rawValue ?? "") }
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}
