import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The account's shared projects as the last sync exchange listed them (issue #159): the
/// caller's role, the owner and each member's ID, name, role and picture version (issue
/// #397), kept in `sync_meta` beside the cursor so that roles and assignees show offline.
///
/// "Every exchange returns the caller's `memberships`" (upstream docs/sync.md v1.15.0,
/// "Sharing scopes"); membership "lives outside the op log (`project_members`) and changes
/// only through the REST routes". A response with the key replaces the stored list; one
/// without it keeps it. Member e-mail addresses are never decoded
/// (``SyncResponse/Membership/Member``), so they are never stored here or anywhere else.
package enum TeamDirectory {
    /// The `sync_meta` key.
    static let key = "memberships"

    /// The stored memberships; empty before the first exchange that listed them, and for a
    /// value that does not decode.
    package static func read(_ tx: any LocalStoreTransaction) throws -> [ProjectMembership] {
        decode(try tx.syncMetadata(key))
    }

    /// The memberships in a stored value.
    static func decode(_ data: Data?) -> [ProjectMembership] {
        data.flatMap { try? JSONDecoder().decode([ProjectMembership].self, from: $0) } ?? []
    }

    /// Replaces the stored memberships with an answer's `memberships`.
    static func store(_ entries: [SyncResponse.Membership], in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(JSONCoding.encode(memberships(entries)), for: key)
    }

    /// An answer's `memberships` as they are stored. Entries without a project ID are left out,
    /// and so are members without an account ID; a project listed twice keeps its first entry; a
    /// member without a name keeps an empty one.
    static func memberships(_ entries: [SyncResponse.Membership]) -> [ProjectMembership] {
        var seen: Set<String> = []
        return entries.compactMap { entry -> ProjectMembership? in
            guard let id = entry.projectId, !id.isEmpty, seen.insert(id).inserted else { return nil }
            let members = (entry.members ?? []).compactMap { member -> ProjectMember? in
                guard let userID = member.userId, !userID.isEmpty else { return nil }
                let role = member.role.map { ProjectRole($0) }
                // A picture's version is positive; anything else reads as no picture.
                let avatarVersion = member.avatarVersion.flatMap { $0 > 0 ? $0 : nil }
                return ProjectMember(
                    id: UserID(userID), name: member.name ?? "", role: role, avatarVersion: avatarVersion)
            }
            return ProjectMembership(
                projectID: ProjectID(id), role: entry.role.map { ProjectRole($0) },
                ownerID: entry.ownerId.flatMap { $0.isEmpty ? nil : UserID($0) }, members: members)
        }
    }
}
