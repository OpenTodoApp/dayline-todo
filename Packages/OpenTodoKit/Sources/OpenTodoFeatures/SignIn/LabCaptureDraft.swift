// Labs only (docs/labs-access.md): no Release build contains this file's code.
#if DEBUG
import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Sample-only: the one unsaved task of the Labs capture form. It names where the task was
/// meant to go, and keeps naming it after that destination has gone.
public struct LabCaptureDraft: Codable, Equatable, Sendable {
    public var title: String
    /// The exact workspace of one sample server; `nil` until one is chosen.
    public var destination: WorkspaceRef?
    /// The project chosen in `destination`; `nil` for its Inbox.
    public var project: ProjectRef?

    public init(title: String = "", destination: WorkspaceRef? = nil, project: ProjectRef? = nil) {
        self.title = title
        self.destination = destination
        self.project = project
    }

    private enum CodingKeys: String, CodingKey {
        case title, destination, project
    }

    /// Absent keys are an error: a draft that lost its project must not read as an Inbox draft.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        for key in [CodingKeys.destination, .project] where !container.contains(key) {
            throw DecodingError.keyNotFound(
                key, .init(codingPath: container.codingPath, debugDescription: "Missing even as null."))
        }
        title = try container.decode(String.self, forKey: .title)
        destination = try container.decodeIfPresent(WorkspaceRef.self, forKey: .destination)
        project = try container.decodeIfPresent(ProjectRef.self, forKey: .project)
    }

    /// Writes `null` for no destination and no project.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(destination, forKey: .destination)
        try container.encode(project, forKey: .project)
    }

    /// Sample-only: whether the draft can be saved exactly where it says.
    /// - Parameters:
    ///   - sources: the workspaces available now.
    ///   - project: the draft's project as found now in the destination; `nil` when the
    ///     draft has none or it was not found. A draft whose project is gone can't be saved.
    public func canSave(sources: [WorkspaceRef], project: ProjectRef?) -> Bool {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let destination, Self.isSample(destination.owner), sources.contains(destination),
            project == self.project
        else { return false }
        return project.map { $0.owner == destination.owner } ?? true
    }

    /// Whether every owner the draft names is a sample server.
    fileprivate var namesOnlySamples: Bool {
        [destination?.owner, project?.owner].allSatisfy { $0.map(Self.isSample) ?? true }
    }

    /// The accounts of `AccountCoordinator.samples()`, by exact ID.
    private static func isSample(_ owner: RouteOwner) -> Bool {
        guard case let .account(id) = owner else { return false }
        return id.rawValue == "labs-sample-Alpha" || id.rawValue == "labs-sample-Beta"
    }
}

/// Sample-only: keeps the single ``LabCaptureDraft`` in `UserDefaults` on this device, under
/// a key of its own. A draft naming anything but the sample servers is neither written nor
/// returned, so no real account's ID is stored here.
@MainActor
public struct LabCaptureDraftStore {
    static let key = "OpenTodoLabCaptureDraft"
    private static let currentVersion = 1

    private struct Stored: Codable {
        var version: Int
        var draft: LabCaptureDraft
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The kept draft, as it was saved, even if its destination is gone. `nil` when there is
    /// none, or it can't be read whole or names another owner; it is never repaired.
    public func load() -> LabCaptureDraft? {
        guard let data = defaults.data(forKey: Self.key),
            let stored = try? JSONDecoder().decode(Stored.self, from: data),
            stored.version == Self.currentVersion, stored.draft.namesOnlySamples
        else { return nil }
        return stored.draft
    }

    /// Replaces the kept draft. A draft naming any other owner is ignored, and the one kept
    /// before stays.
    public func save(_ draft: LabCaptureDraft) {
        guard draft.namesOnlySamples,
            let data = try? JSONEncoder().encode(Stored(version: Self.currentVersion, draft: draft))
        else { return }
        defaults.set(data, forKey: Self.key)
    }

    public func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}
#endif
