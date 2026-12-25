import Foundation
import OpenTodoPersistence

/// What a server restore keeps out of reach (issue #81), for everything that writes or sends from
/// something other than the store: a change remembered in this process can name items that have
/// left it. Read it in the transaction that writes.
package enum RestoreProtection {
    /// The projects that are guarded now (``RestoreAccessGuard``), and everything known to belong
    /// to one: the account's own projects without a confirmed owner, with what was kept aside of
    /// them, and projects of others whose access ended in the restore.
    ///
    /// The guard decides, so a project is in here exactly as long as nothing of it is let into the
    /// store. Once an answer lists it again, or it is back, it and its items are not. An item that
    /// another guarded project names as well stays in.
    ///
    /// Nothing may be sent, shown or deleted of these. An item whose access ended can still be
    /// missing here: reminders are the account's own, whatever they are on.
    package static func protectedEntities(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        entities(of: try RestoreAccessGuard.read(tx))
    }

    private static func entities(of access: RestoreAccessGuard) -> Set<EntityRef> {
        var entities: Set<EntityRef> = []
        for (project, contents) in access.projects {
            entities.insert(EntityRef(kind: .project, id: project))
            for (kind, ids) in contents {
                for id in ids { entities.insert(EntityRef(kind: EntityKind(rawValue: kind), id: id)) }
            }
        }
        return entities
    }

    /// The projects of which nobody knows yet whether the restored server still gives access to
    /// them (``RestoredProjects``). They are in the store, but nothing of them may be sent.
    package static func undecidedProjects(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        Set(try RestoredProjects.read(tx).undecided.keys.map { EntityRef(kind: .project, id: $0) })
    }

    /// What has no known place since a restore, and everything that hangs on it by now
    /// (``UnplacedItems``). A later answer can add to it.
    package static func unplacedEntities(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        try UnplacedItems.read(tx).hidden(in: tx)
    }

    // MARK: - Changes from before a restore

    /// What was kept away when a change was made. A change remembers it, so that its undo can tell
    /// a project from another one that has the same ID by now.
    package struct Mark: Hashable, Codable, Sendable {
        fileprivate var generation: String?
        /// The guarded projects.
        fileprivate var guarded: Set<String> = []
        /// The withheld projects, each with the keys of what is kept aside of it.
        fileprivate var withheld: [String: [String]] = [:]
        /// The projects of somebody else that had got another owner (``FormerShares/takeovers``).
        /// `nil` for none, and in a mark that an earlier version stored.
        fileprivate var takeovers: [FormerShares.Takeover]?

        /// Of a change from an unknown time: every project kept aside, or under another owner since a
        /// restore, counts as the one it was made in.
        package init() {}

        /// Whether a restore has taken projects away, or given them another owner, as far as is still recorded.
        package var hasLostProjects: Bool {
            !guarded.isEmpty || !withheld.isEmpty || takeovers?.isEmpty == false
        }

        /// Whether a restore took `project` away and nobody's has the ID yet.
        package func isGone(_ project: String) -> Bool { guarded.contains(project) }

        /// Whether the project that had the ID `project` at `earlier` is kept aside at this mark, or
        /// has another owner. The rule of ``protectedEntities(since:in:)`` for one project, without
        /// the store.
        package func keepsAside(_ project: String, since earlier: Mark) -> Bool {
            let new = FormerShares.unknown(among: takeovers, to: earlier.takeovers)
            if new.contains(where: { $0.project == project }) { return true }
            guard let parts = withheld[project] else { return false }
            return earlier.generation != generation || earlier.withheld[project] != parts
        }

        /// Which project has the ID `project` now, for a choice that is kept outside the store: `nil`
        /// while it stands for the only one it ever did. Otherwise it changes whenever
        /// ``keepsAside(_:since:)`` would refuse a choice made before, and is `nil` again once the
        /// account's own project is back. Opaque and without content, like ``TaskNamesake/mark``.
        package func namesake(of project: String) -> String? {
            let kept = withheld[project].map { [generation ?? ""] + $0 }
            let owner = takeovers?.last { $0.project == project }?.mark
            guard kept != nil || owner != nil else { return nil }
            return FormerShares.shortHash([project] + (kept ?? []) + ["", owner ?? ""])
        }
    }

    package static func mark(in tx: any LocalStoreTransaction) throws -> Mark {
        var mark = Mark()
        mark.generation = try tx.syncCheckpoint().generation
        mark.guarded = Set(try RestoreAccessGuard.read(tx).projects.keys)
        mark.withheld = try RestoredProjects.read(tx).withheld.mapValues(\.parts)
        mark.takeovers = try FormerShares.read(tx).takeovers
        return mark
    }

    /// ``protectedEntities(in:)``, and what a change made at `mark` must not reach beyond that.
    ///
    /// A withheld project's ID can be listed under another owner. The guard lets that project in,
    /// and it is an ordinary shared one for every change made since. But an older change is about
    /// the account's own, which is still kept aside: that ID, and every ID kept aside with it,
    /// stays out of its reach, although the store has items under them again. So does a project of
    /// somebody else that has another owner since `mark` (``FormerShares``), of which nothing is kept
    /// aside.
    ///
    /// The same goes for what has no known place since a restore (``UnplacedItems``): it can belong to
    /// any of these projects.
    ///
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` when it cannot be read what was kept aside.
    package static func protectedEntities(
        since mark: Mark, in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        let access = try RestoreAccessGuard.read(tx)
        var entities = entities(of: access).union(try unplacedEntities(in: tx))
        entities.formUnion(try FormerShares.read(tx).entities(takenOverSince: mark.takeovers))
        let generation = try tx.syncCheckpoint().generation
        for (project, entry) in try RestoredProjects.read(tx).withheld
        where mark.generation != generation || mark.withheld[project] != entry.parts {
            entities.insert(EntityRef(kind: .project, id: project))
            // The guard has the same IDs while it holds the project.
            guard access.projects[project] == nil else { continue }
            for key in entry.parts {
                guard let data = try tx.syncMetadata(key),
                    let part = try? JSONDecoder().decode(KeptIDs.self, from: data)
                else { throw LocalStoreError.corruptValue("sync_meta.\(key)") }
                entities.formUnion(part.entities)
            }
        }
        return entities
    }

    /// ``protectedEntities(since:in:)`` for a change that was never stored and is tried again. An ID
    /// that something has been kept aside under counts whatever has it now, until that is back. Another
    /// owner's project keeps the ID for good, so there `mark`, the time of the change, decides.
    package static func protectedEntities(
        retrying mark: Mark, in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        var unknown = Mark()
        unknown.takeovers = mark.takeovers
        return try protectedEntities(since: unknown, in: tx)
    }

    /// The IDs in one part of a withheld project (``WithheldProjects``), and nothing else of it.
    /// Its waiting changes are left out: some are about items that stayed in the store.
    private struct KeptIDs: Decodable {
        struct Register: Decodable { var entity: EntityRef }
        struct Row: Decodable { var id: String }

        var registers: [Register]
        var sections: [Row]
        var tasks: [Row]
        var comments: [Row]

        var entities: Set<EntityRef> {
            var entities = Set(registers.map(\.entity))
            for (kind, rows) in [(EntityKind.section, sections), (.task, tasks), (.comment, comments)] {
                for row in rows { entities.insert(EntityRef(kind: kind, id: row.id)) }
            }
            return entities
        }
    }
}
