import Foundation
import GRDB
import Observation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// A project's open count and progress in the sidebar of the Mac and the iPad and in the Projects
/// list. All of them read ``TaskLists/counts``, one query for every project. The Mac used to
/// observe every project's tasks as well, only to count them. Synthetic data only.
@Suite("The projects' counts in the sidebar", .timeLimit(.minutes(5)))
@MainActor
struct LiveSidebarCountsTests {
    private static let created = Fixtures.referenceDate

    /// What a project's row shows: the badge, and the share the ring and VoiceOver tell.
    private struct Figures: Equatable, CustomStringConvertible {
        var open: Int
        var progress: Double?

        init(open: Int, progress: Double?) { (self.open, self.progress) = (open, progress) }
        init(open: Int, done: Int) {
            self.init(open: open, progress: open + done == 0 ? 0 : Double(done) / Double(open + done))
        }

        var description: String { "\(open) open, \(progress.map { "\($0)" } ?? "–")" }
    }

    /// One window, as each shell has it.
    @MainActor
    private final class Window {
        let lists: TaskLists
        private let run: Task<Void, Never>

        init(_ repository: any Repository) {
            let lists = TaskLists(
                repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
                calendar: Fixtures.referenceCalendar)
            self.lists = lists
            run = Task { await lists.run() }
        }

        /// The rows of the sidebar, the archived ones included.
        var shown: [ProjectID: Figures] {
            let counts = lists.counts.counts
            return Dictionary(
                uniqueKeysWithValues: (lists.projects.rows + lists.projects.archivedRows).map {
                    ($0.id, Figures(open: counts.count(for: $0.id), progress: counts.progress(for: $0.id)))
                })
        }

        func task(_ id: TaskID, in store: any LocalStore) async throws -> TaskItem {
            try #require(try await store.task(id))
        }

        func close() async {
            run.cancel()
            await run.value
        }
    }

    // MARK: - The account

    private static func task(
        _ id: TaskID, in project: ProjectID?, parent: TaskID? = nil, start: StartValue? = nil, done: Bool = false,
        deleted: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic \(id.rawValue)", start: start, completedAt: done ? created : nil,
            deletedAt: deleted ? created : nil, projectID: project, parentID: parent, createdAt: created)
    }

    /// Home, the default workspace: `home` with the sub-project `shelf`, and the archived `attic`.
    /// Work: `office`. A project without tasks, a task of an unknown project and one in the Inbox.
    private static func account(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        let projects: [(id: String, fields: [String: JSONValue])] = [
            ("home", [:]), ("shelf", ["parent_id": .string("home")]), ("attic", ["archived": .bool(true)]),
            ("empty", [:]), ("office", ["workspace_id": .string("work")]),
        ]
        for (position, project) in projects.enumerated() {
            h.server.write("project", project.id, "name", .string("Synthetic \(project.id)"), ts: 1)
            h.server.write("project", project.id, "position", .number(Double(position)), ts: 1)
            for (field, value) in project.fields { h.server.write("project", project.id, field, value, ts: 1) }
        }
        for task in [
            task("paint", in: "home"), task("prime", in: "home", parent: "paint"),
            task("later", in: "home", start: .someday), task("swept", in: "home", done: true),
            task("gone", in: "home", deleted: true), task("wood", in: "shelf"),
            task("box", in: "attic"), task("trunk", in: "attic", done: true),
            task("report", in: "office"), task("slides", in: "office", done: true),
            task("lost", in: "unknown"), task("milk", in: nil),
        ] { h.server.seed(task) }
        await h.repository.refresh()
        // The fake server lists no workspaces, so the directory is stored as an exchange would.
        let directory = try JSONEncoder().encode([
            Workspace(id: "everyday", name: "Everyday", isDefault: true), Workspace(id: "work", name: "Work"),
        ])
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        return h
    }

    private static let start: [ProjectID: Figures] = [
        "home": Figures(open: 3, done: 1), "shelf": Figures(open: 1, done: 0), "attic": Figures(open: 1, done: 1),
        "empty": Figures(open: 0, done: 0),
    ]

    /// The rows show `figures`, and each count is the number of tasks the project's own list has.
    private func expect(
        _ figures: [ProjectID: Figures], in window: Window, of store: any LocalStore, _ step: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(await waitFor { window.shown == figures }, step, sourceLocation: sourceLocation)
        for (project, figure) in figures {
            let listed = try await store.projectSnapshot(project)
            #expect(listed.count == figure.open, "\(step): \(project)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Tests

    @Test("Count and progress follow every change of a task or a project", arguments: StoreKind.allCases)
    func followsChanges(_ kind: StoreKind) async throws {
        let h = try await Self.account(kind)
        let window = Window(
            WorkspaceScopedRepository(
                base: h.repository,
                selection: WorkspaceSelection(account: "one", store: InMemoryWorkspaceChoiceStore())))
        let (lists, store) = (window.lists, h.store)
        var figures = Self.start
        try await expect(figures, in: window, of: store, "Someday and subtasks count, a sub-project's tasks don't")

        // With its subtask, in one step.
        #expect(await lists.undo.complete(try window.task("paint", in: store), at: Self.created))
        figures["home"] = Figures(open: 1, done: 3)
        try await expect(figures, in: window, of: store, "completed")
        await lists.undo.undo()
        figures["home"] = Self.start["home"]
        try await expect(figures, in: window, of: store, "reopened by Undo")

        #expect(await lists.drop([try window.task("milk", in: store)], on: lists.projects.shown("home")))
        figures["home"] = Figures(open: 4, done: 1)
        try await expect(figures, in: window, of: store, "dropped on the project's row")
        #expect(await lists.move(try window.task("later", in: store), to: lists.projects.shown("shelf")))
        figures["home"] = Figures(open: 3, done: 1)
        figures["shelf"] = Figures(open: 2, done: 0)
        try await expect(figures, in: window, of: store, "moved into the sub-project")

        #expect(await lists.delete(try window.task("paint", in: store)))
        figures["home"] = Figures(open: 1, done: 1)
        try await expect(figures, in: window, of: store, "deleted with its subtask")
        await lists.undo.undo()
        figures["home"] = Figures(open: 3, done: 1)
        try await expect(figures, in: window, of: store, "deletion undone")

        // Archiving moves the row to its own section, with the same figures.
        let shelf = try #require(lists.projects.project("shelf"))
        #expect(await lists.structure.archiveProject(shelf) == nil)
        #expect(await waitFor { lists.projects.archivedIDs == ["attic", "shelf"] })
        try await expect(figures, in: window, of: store, "archived")
        #expect(await lists.structure.restoreProject(try #require(lists.projects.project("attic"))) == nil)
        #expect(await waitFor { lists.projects.archivedIDs == ["shelf"] })
        try await expect(figures, in: window, of: store, "brought back from the archive")

        // Another device.
        h.server.seed(Self.task("nails", in: "empty"))
        h.server.seed(Self.task("hammer", in: "empty", done: true))
        await h.repository.refresh()
        figures["empty"] = Figures(open: 1, done: 1)
        try await expect(figures, in: window, of: store, "synced")

        #expect(await lists.structure.deleteProject(try #require(lists.projects.project("home"))) == nil)
        #expect(await waitFor { window.shown["home"] == nil })
        #expect(await waitFor { lists.counts.counts.count(for: "home") == 0 }, "Its tasks are gone with it")
        await window.close()
    }

    @Test("A window shows the figures of its own workspace, and follows a switch", arguments: StoreKind.allCases)
    func workspaces(_ kind: StoreKind) async throws {
        let h = try await Self.account(kind)
        let choices = InMemoryWorkspaceChoiceStore(["one": "everyday", "two": "work"])
        let one = WorkspaceSelection(account: "one", store: choices)
        let first = Window(WorkspaceScopedRepository(base: h.repository, selection: one))
        let two = WorkspaceSelection(account: "two", store: choices)
        let second = Window(WorkspaceScopedRepository(base: h.repository, selection: two))
        let office: [ProjectID: Figures] = ["office": Figures(open: 1, done: 1)]
        try await expect(Self.start, in: first, of: h.store, "the default workspace")
        try await expect(office, in: second, of: h.store, "the other one")
        #expect(first.lists.counts.counts.count(for: "office") == 0)
        #expect(second.lists.counts.counts.count(for: "home") == 0)

        one.choose("work")
        try await expect(office, in: first, of: h.store, "switched")
        #expect(await first.lists.undo.complete(try first.task("report", in: h.store), at: Self.created))
        for window in [first, second] {
            try await expect(["office": Figures(open: 0, done: 2)], in: window, of: h.store, "completed in one window")
        }
        one.choose("everyday")
        try await expect(Self.start, in: first, of: h.store, "switched back")
        await first.close()
        await second.close()
    }

    @Test("Two accounts with the same project IDs each show their own figures")
    func accounts() async throws {
        let (home, club) = (try await Self.account(.sqlite), try await Self.account(.sqlite))
        let windows = [Window(home.repository), Window(club.repository)]
        // Without a choice of workspaces every project is listed.
        let all = Self.start.merging(["office": Figures(open: 1, done: 1)]) { first, _ in first }
        for (window, account) in zip(windows, [home, club]) {
            try await expect(all, in: window, of: account.store, "before")
        }
        #expect(await windows[0].lists.undo.complete(try windows[0].task("wood", in: home.store), at: Self.created))
        var changed = all
        changed["shelf"] = Figures(open: 0, done: 1)
        try await expect(changed, in: windows[0], of: home.store, "the account with the change")
        try await expect(all, in: windows[1], of: club.store, "the other one")
        for window in windows { await window.close() }
    }

    /// Issue #81: a server restore keeps the account's own project aside, and another owner's can
    /// have its ID. The row counts what is in the project now, never what was there before.
    @Test("After a server restore a project counts its own tasks only", arguments: StoreKind.allCases)
    func restore(_ kind: StoreKind) async throws {
        typealias Account = LiveRestoreOpenDetailTests
        let h = try await Account.makeAccount(kind)
        let window = Window(h.repository)
        let garden = Figures(open: 0, done: 0)
        try await expect(["reno": Figures(open: 3, done: 0), "garden": garden], in: window, of: h.store, "before")
        #expect(await window.lists.undo.complete(try window.task("prime", in: h.store), at: Self.created))
        try await expect(["reno": Figures(open: 2, done: 1), "garden": garden], in: window, of: h.store, "completed")
        await window.lists.undo.undo()
        try await expect(["reno": Figures(open: 3, done: 0), "garden": garden], in: window, of: h.store, "undone")

        try await Account.restoreServer(h, .nothing)
        #expect(await waitFor { window.shown["reno"] == nil })
        #expect(await waitFor { window.lists.counts.counts.count(for: "reno") == 0 }, "Kept aside with its tasks")

        // Another owner's project under the ID, with one task more, and one of them done.
        h.server.update { $0.memberships = [Account.membership(owner: "u-other")] }
        Account.writeReno(h, title: "Their paint", notes: "Their notes")
        for task in [Self.task("theirs", in: "reno"), Self.task("ready", in: "reno", done: true)] {
            h.server.seed(task, ts: 2)
        }
        try await Account.settle(h)
        #expect(await waitFor { window.shown["reno"] == Figures(open: 4, done: 1) })
        #expect(try await h.store.projectSnapshot("reno").count == 4)

        // A backup that has the account's own project again.
        try await Account.bringBack(h)
        #expect(await waitFor { window.shown["reno"] == Figures(open: 3, done: 0) })
        #expect(try await h.store.projectSnapshot("reno").count == 3)
        await window.close()
    }

    /// A task whose stored values can't be read is still open, so it counts, as in the progress
    /// beside it and on iPhone and iPad. Its project's list leaves it out and says so. A sync that
    /// writes the row again makes the two agree (``LiveStoredDateRepairTests``).
    @Test("A damaged task still counts, its project's list says that it is missing, and a repair makes both agree")
    func damagedTask() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let tasks = [
            Self.task("good", in: "home"), Self.task("bad", in: "home"), Self.task("done", in: "home", done: true),
            Self.task("wood", in: "shelf"),
        ]
        try await store.write { tx in
            for id: ProjectID in ["home", "shelf"] { try tx.upsertProject(Project(id: id, name: "Synthetic")) }
            for task in tasks { try tx.upsertTask(task) }
        }
        let window = Window(try await repository(on: store))
        let figures = ["home": Figures(open: 2, done: 1), "shelf": Figures(open: 1, done: 0)] as [ProjectID: Figures]
        #expect(await waitFor { window.shown == figures })

        // JSON, as the column's trigger needs, but no list of label IDs.
        try await queue.write { try $0.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'bad'") }
        // The next edit proves that the counts have been read again.
        #expect(await window.lists.undo.complete(try window.task("wood", in: store), at: Self.created))
        #expect(await waitFor { window.shown["shelf"] == Figures(open: 0, done: 1) })
        #expect(window.shown["home"] == figures["home"], "The count and the ring agree")

        let screen = window.lists.projectSectionsModel("home", calendar: Fixtures.referenceCalendar)
        let run = Task { await screen.run() }
        #expect(await waitFor { screen.tasks.map(\.id) == ["good"] })
        #expect(await waitFor { window.lists.status.localDataNotice == .unreadable(taskCount: 1) })
        #expect(window.shown["home"] == figures["home"])

        let repaired = tasks[1]
        try await store.write { try $0.upsertTask(repaired) }
        #expect(await waitFor { Set(screen.tasks.map(\.id)) == ["good", "bad"] })
        #expect(await waitFor { window.lists.status.localDataNotice == nil })
        #expect(await waitFor { window.shown["home"]?.open == screen.tasks.count })
        run.cancel()
        await run.value
        await window.close()
    }

    /// Reading every open task of every project after each change took half of the work after an
    /// edit on the Mac.
    @Test("No project's tasks are read for its row, however many projects there are", arguments: [3, 30])
    func readsNoProject(_ count: Int) async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let projects = (0..<count).map { ProjectID("project-\($0)") }
        let tasks = projects.flatMap { id in
            [
                Self.task(TaskID("open-\(id.rawValue)"), in: id),
                Self.task(TaskID("done-\(id.rawValue)"), in: id, done: true),
            ]
        }
        try await store.write { tx in
            for id in projects { try tx.upsertProject(Project(id: id, name: "Synthetic")) }
            for task in tasks { try tx.upsertTask(task) }
        }
        // Every run of a project list's query and of the counts', on the queue's one connection.
        let runs = Mutex((lists: 0, counts: 0))
        try await queue.write { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.sql
                if sql.contains("t.project_id = ? AND t.completed_at IS NULL") { runs.withLock { $0.lists += 1 } }
                if sql.contains("GROUP BY t.project_id"), sql.contains("t.completed_at IS NULL") {
                    runs.withLock { $0.counts += 1 }
                }
            }
        }
        let window = Window(try await repository(on: store))
        let half = Figures(open: 1, done: 1)
        #expect(await waitFor { window.shown.count == count && window.shown.values.allSatisfy { $0 == half } })

        // On a queue the observed queries run before the write returns.
        runs.withLock { $0.counts = 0 }
        #expect(await window.lists.undo.complete(try window.task("open-project-0", in: store), at: Self.created))
        #expect(await waitFor { window.shown[projects[0]] == Figures(open: 0, done: 2) })
        #expect(runs.withLock { $0.counts } == 1, "One query for all of them")
        #expect(runs.withLock { $0.lists } == 0)

        // The trace does see such a query: the project's own screen runs it.
        #expect(await firstValue(from: window.lists.repository.projectRows(projects[1]))?.count == 1)
        #expect(runs.withLock { $0.lists } == 1)
        await window.close()
    }

    // MARK: - Support

    private func repository(on store: any LocalStore) async throws -> LiveRepository {
        let h = try await Harness()
        return LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
    }

    /// `true` once `predicate` holds: checked now and after each change of the models it reads.
    /// `false` only when the test is cancelled, by the suite's time limit if the change never comes.
    private func waitFor(_ predicate: @escaping @MainActor () -> Bool) async -> Bool {
        for await _ in Observations({ @MainActor in predicate() }) where predicate() { return true }
        return false
    }
}
