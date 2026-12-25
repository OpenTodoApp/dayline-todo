import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// What a task's detail lists under Subtasks (``SubtaskChecklist``, issue #136), in every
/// ``LocalStore``: of a completed task everything below it, because no list shows the open ones.
/// Synthetic data only.
@Suite("LocalStore: the subtasks a task's detail lists")
struct SubtaskChecklistStoreTests {
    private static let now = Fixtures.referenceDate

    private static func task(
        _ id: TaskID, in project: ProjectID? = "home", below parent: TaskID? = nil, at position: Double = 1,
        completed: Bool = false, deleted: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic \(id)", completedAt: completed ? now : nil, deletedAt: deleted ? now : nil,
            projectID: project, parentID: parent, createdAt: now, position: position)
    }

    /// `root` (Home, completed) with a tree over three projects and the Inbox. `gone` is a deleted
    /// project, `removed` a deleted task: what is below them is in the lists.
    private static let tree = [
        task("root", completed: true),
        task("second", below: "root", at: 2),
        task("second-unfiled", in: nil, below: "second"),
        task("second-deep", in: "work", below: "second-unfiled"),
        task("first", in: "work", below: "root", at: 1),
        task("first-home", below: "first"),
        task("done", below: "root", at: 3, completed: true),
        task("done-open", below: "done"),
        task("removed", below: "root", at: 4, deleted: true),
        task("removed-child", below: "removed"),
        task("trashed", in: "gone", below: "root", at: 5),
        task("trashed-child", below: "trashed"),
        task("elsewhere"),
    ]

    private static func store(_ kind: StoreKind, _ tasks: [TaskItem] = tree) async throws -> any LocalStore {
        let store = try kind.make()
        try await store.write { tx in
            for id: ProjectID in ["home", "work", "old", "gone"] {
                try tx.upsertProject(Project(id: id, name: "Synthetic", isArchived: id == "old"))
            }
            for task in tasks { try tx.upsertTask(task) }
            try tx.setProjectDeletedAt("gone", now)
        }
        return store
    }

    private static func change(
        _ id: TaskID, in store: any LocalStore, _ edit: @escaping @Sendable (inout TaskItem) -> Void
    ) async throws {
        try await store.write { tx in
            var task = try #require(try tx.task(id))
            edit(&task)
            try tx.upsertTask(task)
        }
    }

    /// Each row as "depth id", with a `+` for the way to a task that no list shows.
    private static func lines(_ rows: [SubtaskChecklist.Row]) -> [String] {
        rows.map { "\($0.depth) \($0.id)\($0.isKept ? " +" : "")" }
    }

    private static func checklist(_ id: TaskID, of store: any LocalStore) async throws -> [String] {
        lines(try #require(await value(from: store.observeSubtaskChecklist(of: id))))
    }

    @Test("A completed task lists all that is below it, in any project, each level in list order",
          arguments: StoreKind.allCases)
    func completed(kind: StoreKind) async throws {
        let store = try await Self.store(kind)
        #expect(
            try await Self.checklist("root", of: store) == [
                "0 first +", "1 first-home +", "0 second +", "1 second-unfiled +", "2 second-deep +", "0 done",
                "1 done-open +",
            ])
        #expect(try await store.subtasksSnapshot(of: "root").map(\.id) == ["second", "done"], "What it takes along")
        let home = Set(try await store.projectSnapshot("home").map(\.id))
        #expect(home == ["removed-child", "trashed-child", "elsewhere"])
    }

    @Test("An open task below a completed one lists what is below it the same way", arguments: StoreKind.allCases)
    func below(kind: StoreKind) async throws {
        let store = try await Self.store(kind)
        #expect(try await Self.checklist("second", of: store) == ["0 second-unfiled +", "1 second-deep +"])
        #expect(try await Self.checklist("first", of: store) == ["0 first-home +"])
        #expect(try await Self.checklist("second-deep", of: store) == [])
    }

    @Test("Any other task lists its subtasks in its project, and one that is gone none", arguments: StoreKind.allCases)
    func listed(kind: StoreKind) async throws {
        let store = try await Self.store(kind)
        for id: TaskID in ["elsewhere", "removed", "trashed", "missing"] {
            #expect(try await Self.checklist(id, of: store) == [], "\(id)")
        }
        try await Self.change("root", in: store) { $0.completedAt = nil }
        #expect(try await Self.checklist("root", of: store) == ["0 second", "0 done"])
        #expect(try await Self.checklist("second", of: store) == [], "Its subtask is in the Inbox now")
        #expect(try await Self.checklist("done", of: store) == ["0 done-open +"], "This one is still completed")
    }

    @Test("An open detail follows completing, reopening, moving, deleting and a project in the trash",
          arguments: StoreKind.allCases)
    func follows(kind: StoreKind) async throws {
        let now = Self.now
        let store = try await Self.store(
            kind,
            [
                Self.task("root"), Self.task("a", below: "root"), Self.task("a-work", in: "work", below: "a"),
                Self.task("b", in: "work", below: "root", at: 2),
            ])
        let rows = Received(store.observeSubtaskChecklist(of: "root"))
        func shows(_ expected: [String]) async -> Bool { await rows.latest { Self.lines($0) == expected } }
        #expect(await shows(["0 a"]))
        try await Self.change("root", in: store) { $0.completedAt = now }
        #expect(await shows(["0 a +", "1 a-work +", "0 b +"]))
        try await Self.change("a-work", in: store) { $0.completedAt = now }
        #expect(await shows(["0 a +", "1 a-work", "0 b +"]))
        try await Self.change("b", in: store) { $0.projectID = nil }
        try await Self.change("b", in: store) { $0.position = 0 }
        #expect(await shows(["0 b +", "0 a +", "1 a-work"]))
        try await store.write { try $0.setProjectDeletedAt("work", now) }
        #expect(await shows(["0 b +", "0 a +"]))
        try await store.write { try $0.setProjectDeletedAt("work", nil) }
        #expect(await shows(["0 b +", "0 a +", "1 a-work"]))
        // A purge, as a server sends it when the account loses access: gone at once.
        try await store.applyServerChanges(ServerChanges(purged: [.task("a")], cursor: 1))
        #expect(await shows(["0 b +"]))
        try await Self.change("root", in: store) { $0.completedAt = nil }
        #expect(await shows([]), "The Inbox has it")
        try await Self.change("root", in: store) { $0.deletedAt = now }
        #expect(await shows([]))
    }

    @Test("A cycle is listed once", arguments: StoreKind.allCases)
    func cycles(kind: StoreKind) async throws {
        let store = try await Self.store(
            kind,
            [
                Self.task("a", below: "c", completed: true), Self.task("b", in: "work", below: "a"),
                Self.task("c", in: nil, below: "b"), Self.task("c-child", below: "c"),
                Self.task("self", below: "self", completed: true),
            ])
        #expect(try await Self.checklist("a", of: store) == ["0 b +", "1 c +", "2 c-child +"])
        #expect(try await Self.checklist("b", of: store) == ["0 c +", "1 a", "1 c-child +"])
        #expect(try await Self.checklist("self", of: store) == [])
        #expect(try await store.inboxSnapshot().isEmpty)
        try await Self.change("a", in: store) { $0.completedAt = nil }
        #expect(try await store.inboxSnapshot().map(\.id) == ["c"], "An open ring is no completed parent")
    }

    @Test("What a completed task above keeps out of the lists is in its detail, on any tree",
          arguments: StoreKind.allCases)
    func randomTrees(kind: StoreKind) async throws {
        var random = Trees(state: 1_360)
        let projects: [ProjectID?] = ["home", "home", "work", "old", "gone", nil]
        var stored: [TaskID: TaskItem] = [:]
        for index in 0..<240 {
            let tree = index / 12
            func oneIn(_ count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
            let task = Self.task(
                TaskID("t\(index)"), in: projects[Int.random(in: 0..<projects.count, using: &random)],
                below: oneIn(6) ? nil : TaskID("t\(tree * 12 + Int.random(in: 0..<13, using: &random))"),
                at: Double(index % 5), completed: oneIn(4), deleted: oneIn(8))
            stored[task.id] = task
        }
        let store = try await Self.store(kind, Array(stored.values))
        func isThere(_ task: TaskItem) -> Bool { !task.isDeleted && task.projectID != "gone" }
        /// The tasks above `task` as far as they are there, once around a cycle.
        func above(_ task: TaskItem) -> [TaskID] {
            var chain: [TaskID] = []
            var next = task.parentID
            while let id = next, id != task.id, !chain.contains(id), let parent = stored[id], isThere(parent) {
                chain.append(id)
                next = parent.parentID
            }
            return chain
        }
        let there = stored.values.filter(isThere)
        var listed = Set(try await store.inboxSnapshot().map(\.id))
        for id: ProjectID in ["home", "work", "old"] { listed.formUnion(try await store.projectSnapshot(id).map(\.id)) }

        var found: Set<TaskID> = []
        for task in there where task.isCompleted {
            let rows = try #require(await value(from: store.observeSubtaskChecklist(of: task.id)))
            #expect(rows.count == Set(rows.map(\.id)).count, "\(task.id)")
            #expect(Set(rows.map(\.id)) == Set(there.filter { above($0).contains(task.id) }.map(\.id)), "\(task.id)")
            #expect(rows.allSatisfy { $0.isKept == !$0.task.isCompleted }, "\(task.id)")
            found.formUnion(rows.filter(\.isKept).map(\.id))
        }
        #expect(found.count > 20 && listed.count > 20, "\(found.count) and \(listed.count)")
        #expect(found.isDisjoint(with: listed))
        #expect(found.union(listed) == Set(there.filter { !$0.isCompleted }.map(\.id)), "None is lost")
    }

    @Test("SQLite: what is below a task that cannot be read is shown without it")
    func damagedRow() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let tasks = [
            Self.task("root", completed: true), Self.task("bad", below: "root"),
            Self.task("bad-child", below: "bad", at: 2), Self.task("good", below: "root", at: 3),
        ]
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
        #expect(try await Self.checklist("root", of: store) == ["0 bad +", "1 bad-child +", "0 good +"])
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'bad'")
        }
        let rows = Received(store.observeSubtaskChecklist(of: "root"))
        #expect(await rows.latest { Self.lines($0) == ["0 good +", "0 bad-child +"] })
        #expect(await value(from: store.observeDataHealth()) { $0 != .healthy }?.unreadableTaskCount == 1)
        withExtendedLifetime(rows) {}
    }

    @Test("SQLite: the rows below come through the parent index")
    func usesIndex() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in for task in Self.tree { try tx.upsertTask(task) } }
        let plans = try await queue.write { db in
            var statements: [String] = []
            db.trace { if case let .statement(statement) = $0 { statements.append(statement.expandedSQL) } }
            _ = try SQLiteQueries.subtaskChecklist(db, of: "root")
            db.trace(options: [])
            return try statements.filter { $0.contains("below") }.flatMap { sql in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN \(sql)").map { $0["detail"] as String }
            }
        }
        #expect(!plans.isEmpty)
        #expect(plans.contains { $0.contains("tasks_by_parent") }, "\(plans)")
        #expect(!plans.contains { $0.hasPrefix("SCAN t") && !$0.contains("USING") }, "\(plans)")
    }
}

/// SplitMix64: the same trees in every run.
private struct Trees: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
