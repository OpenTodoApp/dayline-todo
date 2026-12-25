import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Keeps shared projects away whose access ended in a server restore (issue #81).
///
/// The first answer that no longer lists such a project removes it (``ExchangeApplier``), but
/// later pages of the pull from zero, and later pulls, can still hold parts of it: after a
/// restore every device sends back what it stored. Only `memberships` proves access. So until
/// an answer lists the project again, whatever an answer brings of it is removed in the
/// transaction that applies that answer: the project, its tasks, sections and notes, and
/// their comments.
///
/// Guarded is every project that leaves `memberships` from the restore until the pull from
/// zero is complete and an answer has listed memberships. Any other one is an ordinary
/// revocation: removed once, as ever, and not remembered here. The account's own projects that
/// are withheld (``RestoredProjects``) are guarded as well, so that no page shows a part of one.
///
/// An op names only its own entity, so a task's title can arrive on another page than its
/// `project_id`. Therefore
/// - the IDs of what went with a project are kept, and later ops for them are dropped;
/// - a new task that names no project yet gets no row before the pull is complete, or a page
///   says where it belongs (``unplaced``).
///
/// Kept in `sync_meta` of the account's own store, in the transaction of the answer, so it
/// survives a restart: IDs only, never a name, a text or another value. It does not depend on
/// the warning (``RestoreAccessLoss``), which the user can dismiss at any time.
struct RestoreAccessGuard: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "restore_access_guard"

    private static let projectField = TaskField.projectID.rawValue
    private static let note: EntityKind = "note"
    /// The note a comment is on, instead of a task.
    private static let noteField = "note_id"
    /// The kinds that name their project in ``projectField``.
    private static let projectContents: Set<EntityKind> = [.task, .section, note]

    /// No answer has listed memberships since the restore.
    private(set) var isUndecided = false
    /// The pull from zero that the restore started is not complete.
    private(set) var isPulling = false
    /// The guarded projects, each with the IDs of its known contents by entity kind.
    private(set) var projects: [String: [String: Set<String>]] = [:]
    /// Tasks without a row because no page named their project yet.
    private(set) var unplaced: Set<String> = []

    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that does not decode. Going
    ///   on without it would let revoked content back in.
    static func read(_ tx: any LocalStoreTransaction) throws -> RestoreAccessGuard {
        guard let data = try tx.syncMetadata(key) else { return RestoreAccessGuard() }
        guard let stored = try? JSONDecoder().decode(RestoreAccessGuard.self, from: data) else {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
        return stored
    }

    func write(replacing stored: RestoreAccessGuard, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(self == RestoreAccessGuard() ? nil : JSONCoding.encode(self), for: Self.key)
    }

    // MARK: - Which projects

    /// The server was restored. Nothing of the answer that says so is applied, its memberships
    /// neither: projects guarded since an earlier restore stay guarded until ``judge(listed:left:)``.
    mutating func restart() {
        isUndecided = true
        isPulling = true
    }

    /// An answer listed the memberships: `listed` projects are accessible, whatever was
    /// guarded before, and those that `left` are not.
    mutating func judge(listed: Set<String>, left: Set<String>) {
        for project in listed { projects[project] = nil }
        if isUndecided || isPulling {
            for project in left where projects[project] == nil { projects[project] = [:] }
        }
        isUndecided = false
    }

    /// Keeps a withheld project out of the store. `contents` are the IDs that left with it.
    mutating func withhold(_ project: String, contents: Set<EntityRef> = []) {
        if projects[project] == nil { projects[project] = [:] }
        remember(contents, of: project)
    }

    /// A withheld project came back.
    mutating func release(_ project: String) {
        projects[project] = nil
    }

    /// Later ops for `contents` are dropped with those of the project, if it is guarded.
    mutating func remember(_ contents: Set<EntityRef>, of project: String) {
        guard projects[project] != nil else { return }
        for entity in contents where entity.kind != .project { keep(entity, in: project) }
    }

    /// The server has no more pages.
    mutating func completePull() {
        isPulling = false
    }

    // MARK: - What goes

    /// What has to be removed with this answer because it belongs to a guarded project, and
    /// remembers its IDs. Call it after ``judge(listed:left:)`` and before anything of the
    /// answer is applied or removed.
    ///
    /// - Parameters:
    ///   - pulled: the answer's ops, and `received` the same ops as the store takes them.
    ///   - left: the projects that left `memberships` with this answer.
    ///   - placements: the answer's winners (``placements(accepted:received:)``).
    mutating func removals(
        pulled: [SyncOp], received: [ReceivedOp], left: Set<String>, placements: [EntityRef: FieldRegister],
        in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        guard !projects.isEmpty else { return [] }
        let touched = Set(received.map(\.entity))
        var removals: Set<EntityRef> = []

        // The tasks that go with a project now, and those a page now shows to be in it.
        var tasks: [String: Set<String>] = [:]
        for project in left where projects[project] != nil {
            let members = try ExchangeApplier.tasks(inProjects: [project], placements: placements, in: tx)
            tasks[project] = Set(members.map(\.id))
        }
        for entity in touched where Self.projectContents.contains(entity.kind) {
            guard let project = try Self.project(of: entity, placements: placements, in: tx),
                let contents = projects[project], contents[entity.kind.rawValue]?.contains(entity.id) != true
            else { continue }
            if entity.kind == .task {
                tasks[project, default: []].insert(entity.id)
                continue
            }
            keep(entity, in: project)
            guard entity.kind == Self.note else { continue }
            for comment in try tx.fieldRegisters(kind: .comment, field: Self.noteField)
            where Self.string(comment.value) == entity.id {
                keep(comment.entity, in: project)
                removals.insert(comment.entity)
            }
        }
        for (project, ids) in tasks {
            var contents = ids.map { EntityRef(kind: .task, id: $0) }
            contents += try ExchangeApplier.comments(ofTasks: ids, pulled: pulled, in: tx)
            for entity in contents { keep(entity, in: project) }
            removals.formUnion(contents)
        }

        // New comments on what is already gone.
        for op in received where op.entity.kind == .comment {
            let kind: EntityKind
            switch op.field {
            case CommentField.taskID.rawValue: kind = .task
            case Self.noteField: kind = Self.note
            default: continue
            }
            guard let id = Self.string(op.value) else { continue }
            let parent = EntityRef(kind: kind, id: id)
            var owners = projects.filter { $0.value[kind.rawValue]?.contains(id) == true }.map(\.key)
            if owners.isEmpty, let project = try Self.project(of: parent, placements: placements, in: tx),
                projects[project] != nil
            {
                owners = [project]
            }
            for project in owners { keep(op.entity, in: project) }
        }

        return removals.union(touched.filter { isGuarded($0) })
    }

    private mutating func keep(_ entity: EntityRef, in project: String) {
        projects[project, default: [:]][entity.kind.rawValue, default: []].insert(entity.id)
    }

    private func isGuarded(_ entity: EntityRef) -> Bool {
        if entity.kind == .project { return projects[entity.id] != nil }
        return projects.values.contains { $0[entity.kind.rawValue]?.contains(entity.id) == true }
    }

    // MARK: - Tasks without a known project

    /// The entities of `touched` to derive rows of, once the answer is applied. While more
    /// pages follow, a new task that names no project is left out: a later page can say that it
    /// belongs to a guarded one. The last page, or the end of the guard, brings it back.
    mutating func placed(
        _ touched: Set<EntityRef>, purged: Set<EntityRef>, hasMore: Bool, in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        for entity in purged where entity.kind == .task { unplaced.remove(entity.id) }
        guard hasMore, !projects.isEmpty else {
            let waiting = unplaced.map { EntityRef(kind: .task, id: $0) }
            unplaced = []
            return touched.union(waiting)
        }
        for entity in touched where entity.kind == .task && !purged.contains(entity) {
            if try Self.isPlaced(entity, in: tx) {
                unplaced.remove(entity.id)
            } else {
                unplaced.insert(entity.id)
            }
        }
        return touched.filter { $0.kind != .task || !unplaced.contains($0.id) }
    }

    /// Whether a page named the task's project (or none, with `null`), or the task was on this
    /// device before.
    private static func isPlaced(_ task: EntityRef, in tx: any LocalStoreTransaction) throws -> Bool {
        if try tx.fieldRegister(task, field: projectField) != nil { return true }
        do {
            return try tx.task(TaskID(task.id)) != nil
        } catch LocalStoreError.corruptValue {
            return true
        }
    }

    // MARK: - Reading ops

    /// The winning `project_id` op of each task, section and note in one answer: among the ops of
    /// this device that it `accepted`, which the server does not echo, and those it brought.
    static func placements(accepted: [PendingOp], received: [ReceivedOp]) -> [EntityRef: FieldRegister] {
        var winners: [EntityRef: FieldRegister] = [:]
        for register in accepted.map(\.register) + received.map(\.register)
        where register.field == projectField && projectContents.contains(register.entity.kind) {
            if let winner = winners[register.entity], !register.wins(over: winner) { continue }
            winners[register.entity] = register
        }
        return winners
    }

    /// The project an entity is in once the answer is applied, by the winner rule: an older op
    /// from the server's history moves nothing.
    static func project(
        of entity: EntityRef, placements: [EntityRef: FieldRegister], in tx: any LocalStoreTransaction
    ) throws -> String? {
        let stored = try tx.fieldRegister(entity, field: projectField)
        guard let answered = placements[entity] else { return stored.flatMap { string($0.value) } }
        if let stored, !answered.wins(over: stored) { return string(stored.value) }
        return string(answered.value)
    }

    static func string(_ value: Data) -> String? {
        try? JSONDecoder().decode(String.self, from: value)
    }
}
