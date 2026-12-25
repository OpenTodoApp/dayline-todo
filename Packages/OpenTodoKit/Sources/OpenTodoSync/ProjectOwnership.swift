import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Reads who has access to a project now, and the operations of its history.
/// ``OpenTodoClient`` is the real one.
public protocol ProjectOwnershipSource: Sendable {
    func members(of project: ProjectID) async throws -> ProjectMembersAnswer
    func history(of project: ProjectID, before: Int64?) async throws -> ProjectHistoryPage
}

extension OpenTodoClient: ProjectOwnershipSource {}

/// The IDs of the operations that created the account's own shared projects, read while they
/// are shared (issue #81). After a server restore they tell a project the backup holds from one
/// that a client created again: a client sends its fields again under new operation IDs.
///
/// Kept in `sync_meta` for the generation they were read under, and only once an exchange after
/// the read named that same generation. Read then they could come from a server that was already
/// restored, and prove nothing.
///
/// A second restore can come before they are read again under the first one's generation. So those
/// of a project that the restored server lists as this account's own are carried over
/// (``earlier``). They still name the operation that created the project, and whoever uses them
/// has to find it in the history of the server at that time (``ProjectOwnership``). They are given
/// up for good as soon as an answer names another owner or role, or deletes the project.
struct ProjectAnchors: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "project_anchors"
    /// How many projects one run reads the history of.
    static let projectsPerRun = 20

    var generation: String
    /// The `created_at` operations by project ID. After an earlier restore there can be several.
    var operations: [String: Set<String>] = [:]
    /// Those from before the last restore, until ``operations`` has the project; `nil` for none.
    var earlier: [String: RestoredProjects.Former]?

    /// What created `project`, as far as it is known while `owner` owns it. What was read under
    /// this generation counts alone, also when it was nothing.
    func creations(of project: String, owner: String) -> Set<String> {
        if let read = operations[project] { return read }
        guard let former = earlier?[project], former.owner == owner else { return [] }
        return former.anchors
    }

    /// `nil` for none, and for a value that does not decode: they are read from the server again.
    static func read(_ tx: any LocalStoreTransaction) throws -> ProjectAnchors? {
        guard let data = try tx.syncMetadata(key) else { return nil }
        return try? JSONDecoder().decode(ProjectAnchors.self, from: data)
    }

    /// The generation the store is at and the account's own shared projects without an anchor for
    /// it. `nil` when there are none, and for an account that encrypts: nothing of it is adopted.
    static func missing(in tx: any LocalStoreTransaction) throws -> (generation: String, projects: [ProjectID])? {
        guard try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) == nil,
            let generation = try tx.syncCheckpoint().generation
        else { return nil }
        let stored = try read(tx).flatMap { $0.generation == generation ? $0 : nil }
        let projects = try owned(in: tx).filter { stored?.operations[$0] == nil }.sorted().map { ProjectID($0) }
        return projects.isEmpty ? nil : (generation, projects)
    }

    /// Adds what was read before the exchange whose answer is applied. Call it after that answer's
    /// memberships are stored, and only when it named ``generation``.
    func store(in tx: any LocalStoreTransaction) throws {
        var next =
            try Self.read(tx).flatMap { $0.generation == generation ? $0 : nil }
            ?? ProjectAnchors(generation: generation)
        next.operations.merge(operations) { _, new in new }
        let owned = try Self.owned(in: tx)
        next.operations = next.operations.filter { owned.contains($0.key) }
        next.keepEarlier { project, _ in owned.contains(project) }
        try tx.setSyncMetadata(JSONCoding.encode(next), for: Self.key)
    }

    /// The server was restored: only those of `confirmed` projects
    /// (``RestoredProjects/Decision/confirmed``) go on under `generation`.
    static func restart(
        _ generation: String, confirmed: [String: RestoredProjects.Former], in tx: any LocalStoreTransaction
    ) throws {
        let next = ProjectAnchors(generation: generation, earlier: confirmed)
        try tx.setSyncMetadata(confirmed.isEmpty ? nil : JSONCoding.encode(next), for: key)
    }

    /// Every other answer: adds those of the projects it confirms, and gives up the ``earlier`` ones
    /// of each project that it deletes, or lists without the same owner.
    ///
    /// - Parameter purged: the projects it has a purge marker for, and no others: what goes with an
    ///   answer can also be another project's copy under the ID of a confirmed one.
    static func review(
        _ memberships: [SyncResponse.Membership]?, purged: Set<String>,
        confirmed: [String: RestoredProjects.Former], in tx: any LocalStoreTransaction
    ) throws {
        let stored = try read(tx)
        guard stored?.earlier != nil || !confirmed.isEmpty, let generation = try tx.syncCheckpoint().generation
        else { return }
        var next = stored.flatMap { $0.generation == generation ? $0 : nil } ?? ProjectAnchors(generation: generation)
        next.earlier = (next.earlier ?? [:]).merging(confirmed) { _, new in new }
        let listed = memberships.map(RestoredProjects.entries)
        next.keepEarlier { project, former in
            !purged.contains(project) && (listed.map { former.isOwner(in: $0[project]) } ?? true)
        }
        guard next != stored else { return }
        let isEmpty = next.operations.isEmpty && next.earlier == nil
        try tx.setSyncMetadata(isEmpty ? nil : JSONCoding.encode(next), for: key)
    }

    /// Drops the other ``earlier`` ones, and those of projects that ``operations`` has by now.
    private mutating func keepEarlier(_ isKept: (String, RestoredProjects.Former) -> Bool) {
        let kept = (earlier ?? [:]).filter { operations[$0.key] == nil && isKept($0.key, $0.value) }
        earlier = kept.isEmpty ? nil : kept
    }

    /// The shared projects the last answer named this account the owner of.
    private static func owned(in tx: any LocalStoreTransaction) throws -> Set<String> {
        Set(try TeamDirectory.read(tx).filter { $0.role == .owner && $0.ownerID != nil }.map(\.projectID.rawValue))
    }
}

/// Projects whose restored personal copy is proven to be this account's (``ProjectOwnership``),
/// for the pull that goes on now, and only for answers that name the same generation.
struct ProvenProjects: Hashable, Sendable {
    var generation: String
    var projects: Set<String>
}

/// Whether a project that is no longer listed as shared after a server restore is still the
/// account's own, as a personal project of the backup (issue #81).
///
/// No single fact proves it. The members route alone does not: any client that sends an unknown
/// project again becomes its owner. Needed are all of these, and nothing is sent for them:
/// 1. the restored server lists the memberships, and the project is not among them, in the answer
///    before these requests or the one after them (``RestoredProjects/settle(_:proven:)``);
/// 2. `GET /projects/{id}/members` names this account as owner and only member;
/// 3. the project's history holds an operation that created it, remembered from before the
///    restore (``ProjectAnchors``);
/// 4. the last memberships before the restore named this account as the owner;
/// 5. the generation is the same before and after these requests;
/// 6. the pull that follows them is complete and held no purge marker for the project.
///
/// 1 and 4 to 6 are checked in the store, in the transactions that apply the next answers.
enum ProjectOwnership {
    /// The history of one project never needs this many pages of 200 change sets.
    static let maximumPages = 50

    /// - Throws: what the requests throw, except the refusal of a project the account cannot see.
    static func isProven(
        _ project: ProjectID, _ former: RestoredProjects.Former, source: any ProjectOwnershipSource
    ) async throws -> Bool {
        guard !former.owner.isEmpty, !former.anchors.isEmpty else { return false }
        let answer: ProjectMembersAnswer
        do {
            answer = try await source.members(of: project)
        } catch let refusal as OpenTodoRefusal where refusal.statusCode == 404 && refusal.code == .notFound {
            return false
        }
        let owner = ProjectRole.owner.rawValue
        guard answer.projectId == project.rawValue, answer.role == owner, answer.ownerId == former.owner,
            answer.members == [.init(userId: former.owner, role: owner)], !answer.hasGrants
        else { return false }
        return try await !creationOps(of: project, until: former.anchors, source: source)
            .isDisjoint(with: former.anchors)
    }

    /// The operations that wrote the project's `created_at`, from the newest page back to the
    /// oldest, or until one of `wanted` is found.
    ///
    /// - Throws: `AppError.contract` for a page of something else, a page that doesn't lead further
    ///   back, and a history without an end.
    static func creationOps(
        of project: ProjectID, until wanted: Set<String> = [], source: any ProjectOwnershipSource
    ) async throws -> Set<String> {
        var found: Set<String> = []
        var before: Int64?
        for _ in 0..<maximumPages {
            let page = try await source.history(of: project, before: before)
            guard page.entity == EntityKind.project.rawValue, page.id == project.rawValue else {
                throw AppError.contract()
            }
            found.formUnion(page.creationOps)
            guard let next = page.before, found.isDisjoint(with: wanted) else { return found }
            guard next > 0, next < before ?? .max else { throw AppError.contract() }
            before = next
        }
        throw AppError.contract()
    }
}
