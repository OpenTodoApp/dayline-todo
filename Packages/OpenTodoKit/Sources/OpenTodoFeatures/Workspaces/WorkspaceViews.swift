import Foundation
import OpenTodoModel

/// A task list source includes its server even for installations with no workspace directory.
public typealias WorkspaceRef = Routed<WorkspaceID?>

/// Local choices for combined lists. Project pins, visibility and ordering have no effect here.
public struct WorkspaceViews: Codable, Hashable, Sendable {
    public struct Saved: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        public let name: String
        public let sources: Set<WorkspaceRef>
    }

    public enum Selection: Codable, Hashable, Sendable {
        case current, all
        case saved(UUID)
    }

    public private(set) var saved: [Saved] = []
    public private(set) var selection: Selection = .current
    public var captureDefault: WorkspaceRef?

    public init() {}

    /// No source may match a view file that could not be opened.
    static var unavailable: Self {
        var views = Self()
        views.selection = .saved(UUID())
        return views
    }

    public var selectedView: Saved? {
        guard case let .saved(id) = selection else { return nil }
        return saved.first { $0.id == id }
    }

    public mutating func select(_ choice: Selection) {
        if case let .saved(id) = choice, !saved.contains(where: { $0.id == id }) { return }
        selection = choice
    }

    /// Ignore stale editors. A removed view can't be recreated by saving an old sheet.
    public mutating func save(id: UUID? = nil, name: String, sources: Set<WorkspaceRef>) {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !sources.isEmpty else { return }
        let view = Saved(id: id ?? UUID(), name: title, sources: sources)
        if let id {
            guard let index = saved.firstIndex(where: { $0.id == id }) else { return }
            saved[index] = view
        } else {
            saved.append(view)
        }
        selection = .saved(view.id)
    }

    public mutating func remove(_ id: UUID) {
        saved.removeAll { $0.id == id }
        if selection == .saved(id) { selection = .current }
    }

    /// Keep an empty named list empty after removing its last account.
    public mutating func forget(_ owner: RouteOwner) {
        if captureDefault?.owner == owner { captureDefault = nil }
        saved = saved.map { view in
            Saved(id: view.id, name: view.name, sources: view.sources.filter { $0.owner != owner })
        }
    }

    /// Only seed a new Inbox draft. A partial selection is still ambiguous if
    /// another source is missing. Existing drafts and project targets take priority.
    public func initialInbox(in visible: [WorkspaceRef], partial: Bool) -> WorkspaceRef? {
        if !partial, visible.count == 1 { return visible.first }
        guard let captureDefault, visible.contains(captureDefault) else { return nil }
        return captureDefault
    }

    /// Preserve display order and take a source only once. Never resolve a vanished
    /// saved selection by substituting the current or default workspace.
    public func resolve(available: [WorkspaceRef], current: Set<WorkspaceRef>) -> [WorkspaceRef] {
        var seen = Set<WorkspaceRef>()
        let members = selectedView?.sources
        return available.filter { source in
            guard seen.insert(source).inserted else { return false }
            switch selection {
            case .all: return true
            case .current: return current.contains(source)
            case .saved: return members?.contains(source) == true
            }
        }
    }
}
