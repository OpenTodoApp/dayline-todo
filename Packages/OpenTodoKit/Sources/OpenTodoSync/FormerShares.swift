import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Tells apart two projects of somebody else that had the same ID before and after a server restore
/// (issue #81).
///
/// A project the backup doesn't have can come back from a former member's device: whoever sends it
/// first owns it, with all its IDs. Shared with this account again, its tasks have the IDs of the ones
/// this account could reach before, but they belong to another account now. A change made outside the
/// app on one of the earlier tasks, which waited meanwhile, must not reach them.
///
/// - While the account has no access to such a project, ``shares`` keeps whose it was and which tasks
///   the device had of it.
/// - When the memberships list it again, that decides. The same owner, or no restore in between: it is
///   the same project. Otherwise its tasks get a mark (``marks``, ``WithheldTasks/mark(of:in:)``) that
///   a change has to bring along. The mark stays for good, because nobody knows how long a change waits.
/// - What waits inside the app, such as an open form or a step of the undo history, has no mark of a
///   task. It remembers which projects had another owner by then (``takeovers``,
///   ``RestoreProtection/Mark``).
///
/// Only a restore makes two projects of one. Without one the server keeps every ID for itself, and a
/// project whose ownership was transferred is still the same.
///
/// The account's own projects are ``RestoredProjects``' matter.
///
/// Kept in `sync_meta` of the account's own store, in the transaction of the answer: the IDs of
/// projects and tasks, and the owner as a short hash. No name, no title, no account ID.
struct FormerShares: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "former_shares"

    /// A project of somebody else that this account has no access to now.
    struct Share: Codable, Hashable, Sendable {
        /// ``owner(_:of:)`` as last listed, `nil` when the memberships didn't say.
        var owner: String?
        /// The tasks the device had of it.
        var tasks: Set<String>
        /// The server was restored since, or this is what the restore took.
        var isRestored: Bool
    }

    /// A project that the memberships listed under another owner after a restore.
    struct Takeover: Codable, Hashable, Sendable {
        /// Empty once the account's own project is back under this ID.
        var project: String
        /// The mark that its earlier tasks' IDs got.
        var mark: String
    }

    private(set) var shares: [String: Share] = [:]
    /// The marks of tasks that have the ID of an earlier one, by that ID.
    private(set) var marks: [String: String] = [:]
    /// Every time a project got another owner, oldest first. It only grows: a change remembers the
    /// ones it knew. `nil` for none.
    private(set) var takeovers: [Takeover]?

    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that does not decode. Going on
    ///   without it would take the next owner's tasks for the earlier ones.
    static func read(_ tx: any LocalStoreTransaction) throws -> FormerShares {
        guard let data = try tx.syncMetadata(key) else { return FormerShares() }
        guard let stored = try? JSONDecoder().decode(FormerShares.self, from: data) else {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
        return stored
    }

    func write(replacing stored: FormerShares, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(self == FormerShares() ? nil : JSONCoding.encode(self), for: Self.key)
    }

    // MARK: - Whose project it is

    /// The owner of `project` as a value that can only be compared.
    static func owner(_ id: String?, of project: String) -> String? {
        id.flatMap { $0.isEmpty ? nil : shortHash([project, $0]) }
    }

    /// Whether `membership` names the owner that `project` had before a restore; `nil` when one of
    /// the two is not known.
    ///
    /// Also `true` when the project is this account's own now: the backup is from before the account
    /// gave it away, and nothing the device has or queued for it reaches somebody else's.
    static func isSameOwner(_ earlier: String?, of project: String, in membership: SyncResponse.Membership) -> Bool? {
        if membership.role == ProjectRole.owner.rawValue { return true }
        guard let earlier, let now = owner(membership.ownerId, of: project) else { return nil }
        return earlier == now
    }

    // MARK: - What the answers say

    /// The server was restored.
    mutating func restart() {
        for project in shares.keys { shares[project]?.isRestored = true }
    }

    /// The access to `project` ended, or the server lists another project under its ID.
    mutating func leave(_ project: String, _ share: Share) {
        shares[project] = share
    }

    /// The memberships list `project`.
    /// - Parameter generation: of the server, for a project whose owner is not known.
    mutating func enter(_ project: String, as membership: SyncResponse.Membership, generation: String?) {
        guard let share = shares.removeValue(forKey: project), share.isRestored,
            Self.isSameOwner(share.owner, of: project, in: membership) != true
        else { return }
        let mark = Self.owner(membership.ownerId, of: project) ?? Self.shortHash([project, "", generation ?? ""])
        for task in share.tasks { marks[task] = mark }
        takeovers = (takeovers ?? []) + [Takeover(project: project, mark: mark)]
    }

    /// The account's own `project` is back (``RestoredProjects``) with `tasks`. Its ID stands for no
    /// other one any more.
    mutating func release(_ project: String, tasks: Set<String>) {
        shares[project] = nil
        for task in tasks { marks[task] = nil }
        for index in takeovers?.indices ?? 0..<0 where takeovers?[index].project == project {
            takeovers?[index].project = ""
        }
    }

    // MARK: - Comparing

    /// Those of `takeovers` that a change made when there were only `known` ones doesn't know: all
    /// of them when `known` is no earlier state of the same record.
    static func unknown(among takeovers: [Takeover]?, to known: [Takeover]?) -> ArraySlice<Takeover> {
        let (takeovers, known) = (takeovers ?? [], known ?? [])
        return takeovers.map(\.mark).starts(with: known.map(\.mark)) ? takeovers.dropFirst(known.count) : takeovers[...]
    }

    /// The projects that got another owner since there were only `known` takeovers, and the IDs of
    /// the tasks the device had had of them.
    func entities(takenOverSince known: [Takeover]?) -> Set<EntityRef> {
        let new = Self.unknown(among: takeovers, to: known)
        guard !new.isEmpty else { return [] }
        let given = Set(new.map(\.mark))
        return Set(new.lazy.filter { !$0.project.isEmpty }.map { EntityRef(kind: .project, id: $0.project) })
            .union(marks.lazy.filter { given.contains($0.value) }.map { EntityRef(kind: .task, id: $0.key) })
    }

    /// FNV-1a, which is the same after a relaunch. It only has to tell a few values apart.
    static func shortHash(_ parts: [String]) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in parts.joined(separator: " ").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return String(hash, radix: 36)
    }
}
