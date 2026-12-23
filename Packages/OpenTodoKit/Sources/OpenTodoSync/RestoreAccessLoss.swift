import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Shared projects this device removed because a server restore ended the account's access
/// to them (issue #81; owner decision: the app warns about it).
///
/// The removal itself is the ordinary one of a project that left `memberships`
/// (``ExchangeApplier``) and does not wait for anything here. Only the reason is worked out:
/// - The answer that names the new generation does not remove anything yet. The shared
///   projects it does not list are kept as *awaited* (all of them when it lists no
///   memberships), also over a restart, until an answer of the pull from zero lists the
///   memberships.
/// - That answer decides. An awaited project it doesn't list either was lost in the restore.
///   Every other one that leaves, then or later, is an ordinary revocation: no warning.
///
/// Kept in `sync_meta` of the account's own store, in the transaction that removes the
/// projects: their IDs, never a name or anything they held. The IDs keep one loss from being
/// reported twice and withdraw the warning when an answer lists the projects again. They go
/// with it. What keeps the projects away does not depend on them (``RestoreAccessGuard``).
package enum RestoreAccessLoss {
    /// The `sync_meta` key.
    static let key = "restore_access_loss"

    struct Record: Codable, Hashable, Sendable {
        /// Shared before a restore and not listed since; still on this device.
        var awaited: [String] = []
        /// Removed after a restore and not listed again since the user last dismissed the warning.
        var removed: [String] = []
        /// The warning's identity while ``removed`` is not empty.
        var notice: UUID?
    }

    /// The warning to show, `nil` for none.
    package static func notice(_ tx: any LocalStoreTransaction) throws -> RestoreAccessNotice? {
        try read(tx).notice.map(RestoreAccessNotice.init(id:))
    }

    /// The user has seen warning `id`. One that came after it stays, and so does a restore
    /// whose pull is still to come.
    package static func dismiss(_ id: RestoreAccessNotice.ID, in tx: any LocalStoreTransaction) throws {
        let record = try read(tx)
        guard record.notice == id else { return }
        try replace(record, with: Record(awaited: record.awaited), in: tx)
    }

    /// Call it for the answer that names a new generation, before anything is removed.
    ///
    /// - Parameters:
    ///   - known: the shared projects the engine knew before this answer, `nil` when it knew none.
    ///   - answered: this answer's `memberships`, `nil` when it lists none.
    static func expect(
        known: Set<String>?, answered: [SyncResponse.Membership]?, in tx: any LocalStoreTransaction
    ) throws {
        let record = try read(tx)
        var next = record
        // Replaces what an earlier restore left open: `known` stays the same until an answer
        // is judged, so nothing is lost by it.
        next.awaited = try (known ?? []).subtracting(projectIDs(in: answered)).sorted().filter { id in
            // Nothing of it arrived yet: nothing can be removed.
            guard try tx.project(ProjectID(id)) == nil else { return true }
            return try !tx.fieldRegisters(of: .project(ProjectID(id))).isEmpty
        }
        try replace(record, with: next, in: tx)
    }

    /// Call it for every other answer, once its purges and rows are applied.
    static func settle(_ response: SyncResponse, in tx: any LocalStoreTransaction) throws {
        let record = try read(tx)
        guard record != Record() else { return }
        var next = record
        // A purge marker says that the project was deleted, not that access to it ended.
        let deleted = Set(response.purged.filter { $0.entity == EntityKind.project.rawValue }.map(\.entityId))
        next.awaited.removeAll { deleted.contains($0) }
        if response.memberships != nil {
            let listed = projectIDs(in: response.memberships)
            let lost = Set(next.awaited).subtracting(listed).subtracting(next.removed)
            next.awaited = []
            if !lost.isEmpty {
                next.removed = (next.removed + lost).sorted()
                next.notice = UUID()
            }
            // Only this proves access. What a later page holds of a project does not.
            next.removed.removeAll { listed.contains($0) }
        }
        if next.removed.isEmpty { next.notice = nil }
        try replace(record, with: next, in: tx)
    }

    private static func projectIDs(in memberships: [SyncResponse.Membership]?) -> Set<String> {
        Set((memberships ?? []).compactMap(\.projectId))
    }

    private static func read(_ tx: any LocalStoreTransaction) throws -> Record {
        guard let data = try tx.syncMetadata(key) else { return Record() }
        return (try? JSONDecoder().decode(Record.self, from: data)) ?? Record()
    }

    private static func replace(_ record: Record, with next: Record, in tx: any LocalStoreTransaction) throws {
        guard next != record else { return }
        try tx.setSyncMetadata(next == Record() ? nil : JSONCoding.encode(next), for: key)
    }
}
