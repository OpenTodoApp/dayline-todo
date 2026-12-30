import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoPersistence

// The widgets' lists read every project at once (`LiveRepository.groupedRowsSnapshot`). They have to be
// the lists that reading each project's screen gives. Synthetic data.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)

private func task(
    _ id: String, _ project: ProjectID?, section: SectionID? = nil, below parent: TaskID? = nil,
    completed: Bool = false, deleted: Bool = false, assignee: String? = nil, position: Double = 0
) -> TaskItem {
    var task = TaskItem(
        id: TaskID(id), title: "Synthetic \(id)", completedAt: completed ? now : nil, deletedAt: deleted ? now : nil,
        projectID: project, sectionID: section, parentID: parent, createdAt: now, position: position)
    task.assigneeID = assignee.map { .init($0) }
    return task
}

private struct Offline: HTTPTransport {
    struct Failure: Error {}
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw Failure() }
}

/// The statements that read the tasks of projects.
private final class ProjectReads: Sendable {
    struct Count: Equatable {
        /// Of any number of projects.
        var together = 0
        /// Of one project.
        var single = 0
    }

    private let count = Mutex(Count())
    var value: Count { count.withLock { $0 } }

    func follow(_ queue: DatabaseQueue) async throws {
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.sql
                self.count.withLock { count in
                    if sql.contains("tasks t ON t.project_id = ids.value") { count.together += 1 }
                    if sql.contains("t.project_id = ?") { count.single += 1 }
                }
            }
        }
    }
}

private struct Account {
    let store: any LocalStore
    let repository: LiveRepository

    init(
        _ store: any LocalStore, projects: [Project], sections: [ProjectSection] = [], tasks: [TaskItem],
        workspaces: [Workspace] = []
    ) async throws {
        self.store = store
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        repository = LiveRepository(
            store: store, client: OpenTodoClient(server: server, transport: Offline(), auth: NoAuth()),
            clock: LiveRepositoryClock(now: { now }, sleep: { try await Task.sleep(for: .seconds($0)) }),
            calendar: calendar, options: .init(autoSync: false), dayChanges: .never, userID: "me")
        let directory = try JSONEncoder().encode(workspaces)
        try await store.write { tx in
            for project in projects { try tx.upsertProject(project) }
            for section in sections { try tx.upsertSection(section) }
            for task in tasks { try tx.upsertTask(task) }
            if !workspaces.isEmpty { try tx.setSyncMetadata(directory, for: "workspaces") }
        }
    }

    func lists(shown: Set<WidgetListPlace> = []) async -> SharedWidgetLists? {
        await WidgetListsReader.read(
            repository, account: SharedAccount(id: "account-1"), shown: shown, dayStartMinutes: nil,
            calendar: calendar, now: { now }, workspaceName: \.name)
    }

    /// The tasks of a project as its screen lists them.
    func screen(_ id: ProjectID) async -> [TaskItem]? {
        for await groups in repository.groupedProjectRows(id) { return groups.flatMap(\.tasks) }
        return nil
    }
}

private func ids(_ lists: SharedWidgetLists?, _ project: ProjectID) -> [TaskID]? {
    lists?.list(.project(project, namesake: nil))?.items.map(\.id)
}

@Suite("Widget lists: every project in one read", .timeLimit(.minutes(1)))
struct WidgetListsBatchTests {
    @Test("Any number of projects costs one read of their tasks, and nothing is observed after it", arguments: [1, 60])
    func oneRead(count: Int) async throws {
        let queue = try DatabaseQueue()
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            projects: (0..<count).map { Project(id: ProjectID("p\($0)"), name: "Project \($0)", position: Double($0)) },
            tasks: (0..<count).map { task("t\($0)", ProjectID("p\($0)")) })
        let reads = ProjectReads()
        try await reads.follow(queue)

        let lists = try #require(await account.lists())
        #expect(lists.lists.count == count + 1)
        #expect(lists.lists.dropFirst().map { $0.items.map(\.id.rawValue) } == (0..<count).map { ["t\($0)"] })
        #expect(reads.value == .init(together: 1))

        let added = task("later", "p0")
        try await account.store.write { try $0.upsertTask(added) }
        #expect(reads.value == .init(together: 1))
    }

    @Test("Order, sections, parents, workspaces and what is hidden: as when each project is read on its own")
    func rules() async throws {
        let projects = [
            Project(id: "garden", name: "Garden", position: 2),
            Project(id: "beds", name: "Beds", position: 1, parentID: "garden"),
            Project(id: "empty", name: "Empty", position: 1),
            Project(id: "old", name: "Old", position: 3, isArchived: true),
            Project(id: "in-old", name: "In old", position: 1, parentID: "old"),
            Project(id: "secret", name: "enc:v1:synthetic", position: 4),
            Project(id: "orphan", name: "Orphan", position: 5, parentID: "missing"),
            Project(id: "client", name: "Client", position: 6, workspaceID: "work"),
        ]
        let sections = [
            ProjectSection(id: "summer", name: "Summer", projectID: "garden", position: 2),
            ProjectSection(id: "spring", name: "Spring", projectID: "garden", position: 1),
            ProjectSection(id: "gone", name: "Gone", projectID: "garden", position: 0, deletedAt: now),
            ProjectSection(id: "elsewhere", name: "Elsewhere", projectID: "beds", position: 0),
        ]
        let tasks = [
            task("summer-1", "garden", section: "summer", position: 1),
            task("spring-2", "garden", section: "spring", position: 5),
            // At the same position by ID.
            task("spring-1b", "garden", section: "spring", position: 4),
            task("spring-1a", "garden", section: "spring", position: 4),
            // Under "No section": without one, and with one that is deleted, unknown or another project's.
            task("none", "garden", position: 9), task("in-gone", "garden", section: "gone", position: 8),
            task("in-unknown", "garden", section: "unknown", position: 7),
            task("in-elsewhere", "garden", section: "elsewhere", position: 6),
            task("done", "garden", completed: true), task("deleted", "garden", deleted: true),
            task("mine", "garden", assignee: "me", position: 10),
            task("others", "garden", assignee: "someone", position: 0),
            // Below a completed task, also in another project and through an open one.
            task("kept", "garden", below: "done"), task("kept-below", "beds", below: "kept"),
            task("open-below", "beds", below: "none", position: 2), task("bed", "beds", position: 1),
            task("archived", "old"), task("archived-below", "in-old"), task("hidden", "secret"),
            task("lost", "orphan"), task("call", "client"), task("inbox", nil), task("below-call", nil, below: "call"),
        ]
        let workspaces = [
            Workspace(id: "home", name: "Personal", isDefault: true), Workspace(id: "work", name: "Synthetic Work"),
        ]
        func account(_ store: any LocalStore) async throws -> Account {
            try await Account(store, projects: projects, sections: sections, tasks: tasks, workspaces: workspaces)
        }
        let shown: Set<WidgetListPlace> = [.project("beds", namesake: nil)]
        let together = try #require(await account(SQLiteLocalStore.inMemory()).lists(shown: shown))
        // This store has no read of several projects.
        let single = try #require(await account(InMemoryLocalStore()).lists(shown: shown))
        #expect(together == single)

        #expect(
            together.lists.map(\.place) == [
                .inbox(nil), .project("empty", namesake: nil), .project("garden", namesake: nil),
                .project("beds", namesake: nil), .inbox("work"), .project("client", namesake: nil),
            ])
        #expect(
            ids(together, "garden") == [
                "in-elsewhere", "in-unknown", "in-gone", "none", "mine",
                "spring-1a", "spring-1b", "spring-2", "summer-1",
            ])
        #expect(ids(together, "beds") == ["bed", "open-below"])
        #expect(ids(together, "empty") == [])
        #expect(together.list(.inbox(nil))?.items.map(\.id) == ["inbox"])
        #expect(together.list(.inbox("work"))?.items.map(\.id) == ["below-call"], "Where the task above it is")
    }

    @Test("At most 500 lists: five rows each, 24 for one a widget shows, and the number of all")
    func limits() async throws {
        let projects = (0..<502).map { Project(id: ProjectID("p\($0)"), name: "Project \($0)", position: Double($0)) }
        let account = try await Account(
            SQLiteLocalStore.inMemory(), projects: projects,
            tasks: (0..<30).flatMap { index in
                ["p0", "p1"].map { task("\($0)-\(index)", ProjectID($0), position: Double(index)) }
            })
        let lists = try #require(await account.lists(shown: [.project("p1", namesake: nil)]))
        #expect(lists.lists.count == SharedWidgetLists.maximumListCount)
        #expect(lists.lists.last?.place == .project("p498", namesake: nil), "With the Inbox")
        #expect(ids(lists, "p0") == (0..<SharedWidgetLists.minimumRowCount).map { TaskID("p0-\($0)") })
        #expect(ids(lists, "p1") == (0..<SharedWidgetLists.maximumRowCount).map { TaskID("p1-\($0)") })
        #expect(lists.lists.dropFirst().prefix(3).map(\.openCount) == [30, 30, 0])
    }

    @Test("A task that can't be decoded is missing only itself, in the rows and in the number")
    func damagedTask() async throws {
        let queue = try DatabaseQueue()
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            projects: [Project(id: "a", name: "A", position: 1), Project(id: "b", name: "B", position: 2)],
            tasks: [task("a-1", "a"), task("bad", "a"), task("a-2", "a"), task("b-1", "b")])
        try await queue.write { try $0.execute(sql: "UPDATE tasks SET deadline = 'never' WHERE id = 'bad'") }
        let lists = try #require(await account.lists())
        #expect(ids(lists, "a") == ["a-1", "a-2"])
        #expect(ids(lists, "a") == (await account.screen("a"))?.map(\.id))
        #expect(lists.lists.map(\.openCount) == [0, 2, 1])
    }

    @Test("When the read of all projects fails, each is read on its own and waited for, as on its screen")
    func failedRead() async throws {
        let queue = try DatabaseQueue()
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            projects: [Project(id: "a", name: "A", position: 1), Project(id: "b", name: "B", position: 2)],
            tasks: [task("a-1", "a")])
        _ = try await account.repository.perform(.create(id: .generate(), task: task("b-1", "b")))
        func setStatus(_ status: String) async throws {
            try await queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
                try db.execute(sql: "UPDATE pending_ops SET status = ?", arguments: [status])
                try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
            }
        }
        try await setStatus("unknown")
        let reads = ProjectReads()
        try await reads.follow(queue)

        let reading = Task { await account.lists() }
        // "a" was read, and "b" can't be.
        while reads.value.single < 2 { try await Task.sleep(for: .milliseconds(2)) }
        #expect(reads.value.together == 1)
        try await setStatus("pending")
        let lists = try #require(await reading.value)
        #expect(ids(lists, "a") == ["a-1"])
        #expect(ids(lists, "b") == ["b-1"])
    }
}
