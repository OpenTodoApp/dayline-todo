import Foundation
import OpenTodoModel

/// The answer of `GET /api/v1/projects/{id}/members`: the caller's current access to one
/// project (upstream docs/api.md v1.18.0, "Sharing"). For a project that is not shared the
/// server names the caller as its owner and only member. Without access it answers 404
/// `not_found`.
///
/// Read strictly, because it is evidence (issue #81): an answer that lacks one of these keys
/// does not decode. Names and e-mail addresses are never decoded.
public struct ProjectMembersAnswer: Sendable, Hashable, Decodable {
    public struct Member: Sendable, Hashable, Decodable {
        public var userId: String
        public var role: String

        public init(userId: String, role: String) {
            self.userId = userId
            self.role = role
        }
    }

    public var projectId: String
    /// The caller's role.
    public var role: String
    public var ownerId: String
    public var members: [Member]
    /// Groups have access to the project.
    public var hasGrants: Bool

    public init(projectId: String, role: String, ownerId: String, members: [Member], hasGrants: Bool = false) {
        self.projectId = projectId
        self.role = role
        self.ownerId = ownerId
        self.members = members
        self.hasGrants = hasGrants
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectId = try container.decode(String.self, forKey: .projectId)
        role = try container.decode(String.self, forKey: .role)
        ownerId = try container.decode(String.self, forKey: .ownerId)
        members = try container.decode([Member].self, forKey: .members)
        // Left out by the server when there are none.
        hasGrants = try !(container.decodeIfPresent([JSONValue].self, forKey: .grants) ?? []).isEmpty
    }

    private enum CodingKeys: String, CodingKey { case projectId, role, ownerId, members, grants }
}

/// One page of `GET /api/v1/projects/{id}/history`, reduced to the operations that wrote the
/// project's `created_at` (upstream docs/api.md v1.18.0, "Trash and history"). The project's own
/// changes only, not its tasks'. Values, authors and devices are never decoded.
public struct ProjectHistoryPage: Sendable, Hashable, Decodable {
    /// `project`, and the project's ID.
    public var entity: String
    public var id: String
    /// The IDs of the page's `created_at` operations, oldest first.
    public var creationOps: [String]
    /// What to ask the page before this one with (`before`, exclusive); `nil` on the oldest.
    public var before: Int64?

    public init(entity: String = "project", id: String, creationOps: [String], before: Int64? = nil) {
        self.entity = entity
        self.id = id
        self.creationOps = creationOps
        self.before = before
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        entity = try container.decode(String.self, forKey: .entity)
        id = try container.decode(String.self, forKey: .id)
        creationOps = try container.decode([ChangeSet].self, forKey: .changeSets)
            .flatMap(\.changes).filter { $0.field == "created_at" && !$0.opId.isEmpty }.map(\.opId)
        before = try container.decode(Bool.self, forKey: .more) ? container.decode(Int64.self, forKey: .before) : nil
    }

    private struct ChangeSet: Decodable {
        struct Change: Decodable {
            var opId: String
            var field: String
        }

        var changes: [Change]
    }

    private enum CodingKeys: String, CodingKey { case entity, id, changeSets, more, before }
}

extension OpenTodoClient {
    /// `GET /api/v1/projects/{id}/members`. Not repeated by the client: the sync run that asks
    /// goes on without the answer and asks again.
    public func members(of project: ProjectID) async throws -> ProjectMembersAnswer {
        try await send(
            Endpoint(
                method: .get, path: "/api/v1/projects/\(Self.pathSegment(project.rawValue))/members",
                safeToRetry: false, decode: { try Self.json(ProjectMembersAnswer.self, from: $0) }))
    }

    /// `GET /api/v1/projects/{id}/history`: the newest change sets, or those before `before`.
    public func history(of project: ProjectID, before: Int64? = nil) async throws -> ProjectHistoryPage {
        var query = [QueryItem("limit", "200")]
        if let before { query.append(QueryItem("before", String(before))) }
        return try await send(
            Endpoint(
                method: .get, path: "/api/v1/projects/\(Self.pathSegment(project.rawValue))/history", query: query,
                safeToRetry: false, decode: { try Self.json(ProjectHistoryPage.self, from: $0) }))
    }
}
