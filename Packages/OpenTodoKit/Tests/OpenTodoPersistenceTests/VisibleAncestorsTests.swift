import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// Issue #61: the parents a combined list does not hold are read together, whatever their
/// number. Invented data only.
@Suite("Visible ancestors: one observation for any number of tasks")
struct VisibleAncestorsTests {
    private static let now = Fixtures.referenceDate

    private static func task(
        _ id: String, parent: String? = nil, project: ProjectID? = nil, workspace: WorkspaceID? = nil,
        completed: Bool = false, deleted: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: "Synthetic \(id)", completedAt: completed ? now : nil,
            deletedAt: deleted ? now : nil, projectID: project, parentID: parent.map { TaskID($0) },
            workspaceID: workspace, createdAt: now)
    }

    private static func makeStore(_ tasks: [TaskItem]) async throws -> (SQLiteLocalStore, DatabaseQueue) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
        return (store, queue)
    }

    @Test("A commit reads each level once, however many tasks are observed", arguments: [1, 1_000])
    func statementsPerCommit(count: Int) async throws {
        let parents = (0..<count).map { Self.task("parent-\($0)", parent: "root") }
        let (store, queue) = try await Self.makeStore([Self.task("root")] + parents)
        let ancestors = Received(store.observeVisibleAncestors(from: Set(parents.map(\.id))))
        #expect(await ancestors.received { $0.count == count + 1 })

        let reads = Mutex(0)
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event,
                    statement.sql.contains("t.id IN (SELECT value FROM json_each(")
                else { return }
                reads.withLock { $0 += 1 }
            }
        }
        try await store.write { try $0.upsertTask(Self.task("root", workspace: "ws-work")) }
        // Every observation of the commit has run once the writer is free again.
        try await queue.writeWithoutTransaction { db in db.trace(options: []) }

        #expect(reads.withLock { $0 } == 2, "The parents, then the root")
        #expect(await ancestors.received { ($0["root"] ?? nil)?.workspaceID == "ws-work" })
    }

    @Test("A missing or hidden task reads as none; a damaged one is reported and has no entry")
    func states() async throws {
        let (store, queue) = try await Self.makeStore([
            Self.task("done", completed: true), Self.task("deleted", deleted: true),
            Self.task("hidden", project: "gone"), Self.task("damaged", parent: "above"), Self.task("above"),
        ])
        try await store.write { tx in
            try tx.upsertProject(Project(id: "gone", name: "Synthetic"))
            try tx.setProjectDeletedAt("gone", Self.now)
        }
        // JSON, as the column's trigger needs, but no list of label IDs.
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'damaged'")
        }

        let ancestors = Received(
            store.observeVisibleAncestors(from: ["done", "deleted", "hidden", "missing", "damaged"]))
        #expect(await ancestors.received { Set($0.keys) == ["done", "deleted", "hidden", "missing"] })
        let first = try #require(ancestors.values.first)
        #expect(first.compactMapValues { $0 }.keys.map(\.rawValue) == ["done"])
        #expect(await value(from: store.observeDataHealth()) { $0.unreadableTaskCount == 1 } != nil)

        // A sync writes the task whole again: it and its parent are read.
        try await store.write { try $0.upsertTask(Self.task("damaged", parent: "above")) }
        #expect(
            await ancestors.received {
                let read = $0.compactMapValues { $0 }
                return Set(read.keys) == ["done", "damaged", "above"]
            })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
    }

    @Test("A chain is followed for 64 levels and a cycle once")
    func depth() async throws {
        let chain = (0..<70).map { Self.task("level-\($0)", parent: "level-\($0 + 1)") }
        let (store, _) = try await Self.makeStore(
            chain + [Self.task("a", parent: "b"), Self.task("b", parent: "a")])
        let deep = try #require(await value(from: store.observeVisibleAncestors(from: ["level-0"])))
        #expect(Set(deep.keys) == Set(chain.prefix(64).map(\.id)))
        let cycle = try #require(await value(from: store.observeVisibleAncestors(from: ["a"])))
        #expect(Set(cycle.keys) == ["a", "b"])
    }
}
