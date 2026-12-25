import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// What happens to the projects this device knew as shared when the server was restored from a
/// backup and no longer lists them (issue #81).
///
/// - A project of somebody else: the account's access ended. The first answer that lists the
///   memberships without it removes it (``ExchangeApplier``). Until then nothing of it is sent:
///   the server puts an unknown item into the account of whoever sends it first. Listed under
///   another owner than before, it is another project with the same ID: what the device has of the
///   earlier one goes all the same (``FormerShares``).
/// - A project this account owned is **withheld**: with everything in it and every waiting change
///   it leaves the lists, the outbox and every other reading of the store, in the transaction that
///   finds it missing, and is kept aside (``WithheldProjects``). Nothing of it is sent or deleted.
///   It comes back only with the last page of a pull, so that the whole log was seen, and only
///   - when it is proven to be the account's own personal project (``ProjectOwnership``), or
///   - when the memberships list it as shared again with this account as its owner.
///
/// **Nothing the server says ends that** (owner decision). A purge marker for the project or a
/// part of it deletes nothing that is kept aside, and one that comes before it is decided whose
/// the project is sets it aside first. A listing under another owner, or with another role, is no
/// proof either: it is a project of its own that has the same ID. The server's content of it is
/// shown like any shared project, and nothing the account had or queued for its own goes there.
/// After either of them only another restore can bring the project back.
///
/// If the device **cannot tell** whose project it was (``Former/unknown``), it is withheld as well,
/// because the copy on this device may be the owner's only one. Nothing confirms it then: neither
/// a proof nor a listing brings it back.
///
/// A project that came back as personal must not be published by a later restore either: if a
/// backup from after the first sharing lists it again, it is withheld too, and the listing
/// alone never brings it back.
///
/// Kept in `sync_meta` of the account's own store, in the transaction of the answer, so it
/// survives a restart, further pulls and further restores: IDs only. It does not depend on the
/// notice (``RestoreAccessLoss``), which the user can dismiss at any time.
struct RestoredProjects: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "restored_projects"

    /// That this account owned a project before the restore, or may have (``unknown``).
    struct Former: Codable, Hashable, Sendable {
        /// The account's own ID, as the memberships named the owner; empty for ``unknown``.
        var owner: String
        /// ``ProjectAnchors`` of the generation it was last known under; empty for none.
        var anchors: Set<String>

        /// The device cannot tell whose project it was: the team directory was damaged, had no entry
        /// for it, or contradicts itself. The project is kept like one of the account's own, because
        /// removing it could delete the only copy. But nothing confirms it: no listing and no proof
        /// brings it back.
        static let unknown = Former(owner: "", anchors: [])
        var isKnown: Bool { !owner.isEmpty }

        /// Whether an entry of the memberships names this account as the project's owner still.
        func isOwner(in membership: SyncResponse.Membership?) -> Bool {
            isKnown && membership?.role == ProjectRole.owner.rawValue && membership?.ownerId == owner
        }
    }

    struct Undecided: Codable, Hashable, Sendable {
        /// `nil` for a project of somebody else only.
        var former: Former?
        /// It was the account's personal project before this restore.
        var isPersonal = false
        /// Whose it was, for a project of somebody else (``FormerShares/owner(_:of:)``); `nil` when
        /// the memberships didn't say.
        var owner: String?

        /// Whether the server lists somebody else's `project` under the owner it had.
        func isSame(_ project: String, as membership: SyncResponse.Membership?) -> Bool {
            membership.flatMap { FormerShares.isSameOwner(owner, of: project, in: $0) } == true
        }
    }

    struct Withheld: Codable, Hashable, Sendable {
        var former: Former
        var isPersonal: Bool
        /// The keys of what is kept aside (``WithheldProjects``), oldest first.
        var parts: [String] = []
        /// How many changes of the user it holds that were never confirmed.
        var changes = 0
        /// Since the last restore the server deleted the project for good, or listed it as somebody
        /// else's. What it has under this ID until the next one is another project. `nil` for no.
        var isReplaced: Bool?
    }

    /// Missing in the restored server's memberships, or these were not listed yet. Nothing of
    /// them is sent.
    private(set) var undecided: [String: Undecided] = [:]
    private(set) var withheld: [String: Withheld] = [:]
    /// Proven to be the account's own after a restore, and not shared since.
    private(set) var personal: [String: Former] = [:]

    /// What an answer decided.
    struct Decision: Hashable, Sendable {
        /// To keep aside.
        var withhold: Set<String> = []
        /// Withheld ones, now or before, that the server lists from this answer on, but as another
        /// project (``Withheld/isReplaced``). What the store has for them so far is the account's
        /// own and goes aside; what the server has is shown.
        var separate: Set<String> = []
        /// To bring back.
        var release: Set<String> = []
        /// Projects of somebody else to remove.
        var lost: Set<String> = []
        /// Those that the server lists, but under another owner than before the restore. What the
        /// store has of the earlier ones goes, and the listed ones are pulled from the start.
        var replaced: Set<String> = []
        /// Shared ones that the server lists with this account as the owner, as before the restore,
        /// and that have anchors: these stay good until the history is read again
        /// (``ProjectAnchors/earlier``).
        var confirmed: [String: Former] = [:]
    }

    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that does not decode. Going on
    ///   without it could send what belongs to nobody known, or forget what is kept aside.
    static func read(_ tx: any LocalStoreTransaction) throws -> RestoredProjects {
        guard let data = try tx.syncMetadata(key) else { return RestoredProjects() }
        guard let stored = try? JSONDecoder().decode(RestoredProjects.self, from: data) else {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
        return stored
    }

    func write(replacing stored: RestoredProjects, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(self == RestoredProjects() ? nil : JSONCoding.encode(self), for: Self.key)
    }

    // MARK: - What it means for other parts

    /// Whether the account has projects that are shared, or were before a restore. Their content
    /// must not reach a restored server before the restore is known here. Not asked for an account
    /// that encrypts: it checks its access before every upload of shared content anyway.
    static func needsGenerationFirst(_ metadata: SyncMetadata, in tx: any LocalStoreTransaction) throws -> Bool {
        guard try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) == nil else { return false }
        guard metadata.sharedProjects?.isEmpty != false else { return true }
        return try read(tx) != RestoredProjects()
    }

    /// The projects into which nothing may be sent. A withheld one that is listed under another
    /// owner is an ordinary shared project now.
    func unsendable(listed: Set<String>) -> Set<String> {
        Set(undecided.keys).union(withheld.filter { $0.value.isPersonal || !listed.contains($0.key) }.keys)
    }

    /// Undecided projects this account owned, or may have.
    var awaitingConfirmation: Set<String> { Set(undecided.filter { $0.value.former != nil }.keys) }

    /// Undecided projects of somebody else.
    var awaitingRemoval: Set<String> { Set(undecided.filter { $0.value.former == nil }.keys) }

    /// Withheld projects that stay out of sight even though the server lists them.
    var hiddenWhileListed: Set<String> { Set(withheld.filter(\.value.isPersonal).keys) }

    /// The withheld projects to look for a proof for, unless the server lists them.
    func unproven(listed: Set<String>) -> [String: Former] {
        withheld.filter { project, entry in
            entry.former.isKnown && !listed.contains(project) && entry.isReplaced != true
        }.mapValues(\.former)
    }

    // MARK: - Deciding

    /// The server was restored.
    ///
    /// - Parameters:
    ///   - known: the shared projects the engine knew before this answer, `nil` when it knew none.
    ///   - directory: the team directory from before this answer replaced it.
    ///   - anchors: those kept under the generation that just ended.
    ///   - account: the account's ID if the store records it.
    ///   - memberships: this answer's, `nil` when it lists none.
    /// - Returns: never a project to remove: that waits for the next answer.
    mutating func restart(
        known: Set<String>?, directory: [ProjectMembership], anchors: ProjectAnchors?, account: String?,
        memberships: [SyncResponse.Membership]?
    ) -> Decision {
        for project in known ?? [] where undecided[project] == nil {
            let entry = directory.first { $0.projectID.rawValue == project }
            var former = Self.former(entry, account: account)
            if let known = former, known.isKnown {
                former?.anchors = anchors?.creations(of: project, owner: known.owner) ?? []
            }
            let owner = former == nil ? FormerShares.owner(entry?.ownerID?.rawValue, of: project) : nil
            undecided[project] = Undecided(former: former, owner: owner)
        }
        for (project, former) in personal where undecided[project] == nil {
            undecided[project] = Undecided(former: former, isPersonal: true)
        }
        // The backup can be from before a deletion or another owner.
        for project in Array(withheld.keys) { withheld[project]?.isReplaced = nil }
        guard let memberships else { return Decision() }
        let listed = Self.entries(memberships)
        let others = undecided.filter { $0.value.former == nil }
        var decision = decide(listed)
        // Only one that still has its owner is decided now. Nothing of the others is sent before.
        for (project, entry) in others where !entry.isSame(project, as: listed[project]) {
            undecided[project] = entry
        }
        decision.lost = []
        decision.replaced = []
        return decision
    }

    /// Whose project it was by its `entry` in the old directory: `nil` for somebody else's, but only
    /// if the entry says so. A project taken for somebody else's is deleted.
    private static func former(_ entry: ProjectMembership?, account: String?) -> Former? {
        guard let entry else { return .unknown }
        let owner = entry.ownerID.flatMap { $0.rawValue.isEmpty ? nil : $0.rawValue }
        switch entry.role {
        case ProjectRole.owner?:
            guard let owner else { return .unknown }
            // The recorded account decides whose role it was.
            return account == nil || account == owner ? Former(owner: owner, anchors: []) : nil
        case ProjectRole.admin?, ProjectRole.editor?, ProjectRole.viewer?:
            // The owner has no other role: then one of the two is wrong.
            return owner != nil && owner == account ? .unknown : nil
        default:
            guard let owner, let account, owner != account else { return .unknown }
            return nil
        }
    }

    /// An answer that is not the first one after a restore lists the memberships.
    ///
    /// Call it after ``didPurge(_:)`` for the same answer.
    ///
    /// - Parameters:
    ///   - known: the projects listed before this answer.
    ///   - proven: the projects proven personal since the pull it belongs to began.
    ///   - isComplete: it is the last page. Only then no purge marker can follow, and what was
    ///     confirmed may come back.
    mutating func settle(
        _ memberships: [SyncResponse.Membership], known: Set<String>, proven: Set<String>, isComplete: Bool
    ) -> Decision {
        let listed = Self.entries(memberships)
        var decision = decide(listed)
        for (project, entry) in withheld {
            let membership = listed[project]
            let isOwn = entry.isReplaced != true && entry.former.isOwner(in: membership)
            if membership != nil, !entry.isPersonal, !isOwn {
                withheld[project]?.isReplaced = true
                if decision.withhold.contains(project) || !known.contains(project) {
                    decision.separate.insert(project)
                }
                continue
            }
            guard isComplete, entry.former.isKnown, entry.isReplaced != true, !decision.withhold.contains(project),
                membership == nil ? proven.contains(project) : !entry.isPersonal
            else { continue }
            decision.release.insert(project)
            if membership != nil, !entry.former.anchors.isEmpty { decision.confirmed[project] = entry.former }
        }
        // Shared by the account's own decision: no restore came between.
        for project in listed.keys { personal[project] = nil }
        return decision
    }

    private mutating func decide(_ listed: [String: SyncResponse.Membership]) -> Decision {
        var decision = Decision()
        for (project, entry) in undecided {
            guard let former = entry.former else {
                if let membership = listed[project] {
                    // Without both owners nobody can tell, and nothing is removed for that.
                    let isSame = FormerShares.isSameOwner(entry.owner, of: project, in: membership)
                    if isSame == false { decision.replaced.insert(project) }
                } else {
                    decision.lost.insert(project)
                }
                continue
            }
            // Listed as a member's, or under another owner, a shared one is not confirmed.
            let isConfirmed = entry.isPersonal ? listed[project] == nil : former.isOwner(in: listed[project])
            if !isConfirmed {
                decision.withhold.insert(project)
            } else if !entry.isPersonal, !former.anchors.isEmpty {
                decision.confirmed[project] = former
            }
        }
        withhold(decision.withhold)
        undecided = [:]
        return decision
    }

    /// Undecided projects this account owned, or may have, are withheld from now on.
    mutating func withhold(_ projects: Set<String>) {
        for project in projects {
            guard let entry = undecided[project], let former = entry.former else { continue }
            undecided[project] = nil
            personal[project] = nil
            var next = withheld[project] ?? Withheld(former: former, isPersonal: false)
            if !next.former.isKnown || !former.isKnown {
                // Its parts come back together or not at all.
                next.former = .unknown
            } else if next.former.owner == former.owner {
                next.former.anchors.formUnion(former.anchors)
            } else {
                next.former = former
            }
            next.isPersonal = next.isPersonal || entry.isPersonal
            withheld[project] = next
        }
    }

    static func entries(_ memberships: [SyncResponse.Membership]) -> [String: SyncResponse.Membership] {
        Dictionary(
            memberships.compactMap { entry in entry.projectId.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first })
    }

    // MARK: - What was done

    mutating func didKeepAside(_ project: String, part: String?, changes: Int) {
        guard let part else { return }
        withheld[project]?.parts.append(part)
        withheld[project]?.changes += changes
    }

    /// - Parameter isListed: the project came back as a shared one, otherwise as personal.
    mutating func didRelease(_ project: String, isListed: Bool) {
        guard let entry = withheld.removeValue(forKey: project), !isListed else { return }
        personal[project] = entry.former
    }

    /// The server deleted `projects` for good. That ends nothing for a withheld one: it stays
    /// aside, and does not come back before another restore, or a deleted project would. Call it
    /// after ``withhold(_:)`` for those the marker found undecided.
    mutating func didPurge(_ projects: Set<String>) {
        for project in projects {
            undecided[project] = nil
            personal[project] = nil
            withheld[project]?.isReplaced = true
        }
    }
}
