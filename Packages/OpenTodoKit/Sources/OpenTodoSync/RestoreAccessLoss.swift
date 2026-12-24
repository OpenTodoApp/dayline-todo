import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The notice about shared projects that a restored server no longer lists (issue #81; owner
/// decisions: the app warns about it, and says when the ownership is not confirmed).
///
/// Two things are told apart, and one notice can stand for both:
/// - projects of somebody else that this device **removed**, because the account's access ended;
/// - projects this account owned that are **withheld** (``RestoredProjects``): kept on this device
///   without being shown, sent or deleted, until the server confirms the ownership.
///
/// A removal is the ordinary one of a project that left `memberships` (``ExchangeApplier``) and
/// does not wait for anything here. Only the reason is worked out:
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
/// with it. Neither what keeps the projects away (``RestoreAccessGuard``) nor what protects the
/// withheld ones (``RestoredProjects``) depends on them, so dismissing the notice changes neither.
package enum RestoreAccessLoss {
    /// The `sync_meta` key.
    static let key = "restore_access_loss"

    struct Record: Codable, Hashable, Sendable {
        /// Shared before a restore and not listed since; still on this device.
        var awaited: [String] = []
        /// Removed after a restore and not listed again since the user last dismissed the warning.
        var removed: [String] = []
        /// Withheld since the user last dismissed the notice, and not brought back since. `nil` for
        /// none, as versions without it wrote.
        var withheld: [String]?
        /// The notice's identity while ``removed`` or ``withheld`` is not empty.
        var notice: UUID?
    }

    /// The warning to show, `nil` for none.
    package static func notice(_ tx: any LocalStoreTransaction) throws -> RestoreAccessNotice? {
        let record = try read(tx)
        return record.notice.map { id in
            RestoreAccessNotice(
                id: id, hasUnconfirmedOwnership: record.withheld != nil, hasRemovedProjects: !record.removed.isEmpty)
        }
    }

    /// How many changes exist only on this device in withheld projects (``RestoredProjects``); at
    /// least one for each of them, because the server may not have what they hold. Dismissing the
    /// notice does not change it.
    package static func withheldChangeCount(_ tx: any LocalStoreTransaction) throws -> Int {
        try RestoredProjects.read(tx).withheld.values.reduce(0) { $0 + max(1, $1.changes) }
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
    ///   - known: the shared projects of others the engine knew before this answer.
    ///   - withheld: the account's own, kept aside with this answer.
    ///   - answered: this answer's `memberships`, `nil` when it lists none.
    static func expect(
        known: Set<String>, withheld: Set<String>, answered: [SyncResponse.Membership]?,
        in tx: any LocalStoreTransaction
    ) throws {
        let record = try read(tx)
        var next = record
        // Replaces what an earlier restore left open: `known` stays the same until an answer
        // is judged, so nothing is lost by it.
        next.awaited = try known.subtracting(projectIDs(in: answered)).sorted().filter { id in
            // Nothing of it arrived yet: nothing can be removed.
            guard try tx.project(ProjectID(id)) == nil else { return true }
            return try !tx.fieldRegisters(of: .project(ProjectID(id))).isEmpty
        }
        next.add(withheld: withheld)
        try replace(record, with: next, in: tx)
    }

    /// Call it for every other answer, once its purges and rows are applied.
    ///
    /// - Parameters:
    ///   - withheld: the account's own projects kept aside with this answer.
    ///   - released: those brought back with it.
    static func settle(
        _ response: SyncResponse, withheld: Set<String> = [], released: Set<String> = [],
        in tx: any LocalStoreTransaction
    ) throws {
        let record = try read(tx)
        guard record != Record() || !withheld.isEmpty else { return }
        var next = record
        // A purge marker says that the project was deleted, not that access to it ended.
        let deleted = Set(response.purged.filter { $0.entity == EntityKind.project.rawValue }.map(\.entityId))
        next.awaited.removeAll { deleted.contains($0) }
        // A withheld one is kept all the same, and so is the word about it.
        next.remove(withheld: released)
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
        next.add(withheld: withheld)
        if next.removed.isEmpty, next.withheld == nil { next.notice = nil }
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

extension RestoreAccessLoss.Record {
    fileprivate mutating func add(withheld projects: Set<String>) {
        let new = projects.subtracting(withheld ?? [])
        guard !new.isEmpty else { return }
        withheld = ((withheld ?? []) + new).sorted()
        notice = UUID()
    }

    fileprivate mutating func remove(withheld projects: Set<String>) {
        withheld?.removeAll { projects.contains($0) }
        if withheld?.isEmpty == true { withheld = nil }
    }
}
