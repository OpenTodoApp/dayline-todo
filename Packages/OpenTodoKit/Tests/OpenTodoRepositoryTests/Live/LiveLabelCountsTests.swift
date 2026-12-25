import Foundation
import GRDB
import Observation
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
@testable import OpenTodoRepository
import Synchronization
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")
private let family = Workspace(id: "ws-family", name: "Family")
private let now = Fixtures.referenceDate

private func task(
    _ id: TaskID, _ labels: [LabelID], project: ProjectID? = nil, parent: TaskID? = nil,
    in workspace: WorkspaceID? = nil,
    completed: Bool = false
) -> TaskItem {
    TaskItem(
        id: id, title: "Synthetic", labelIDs: labels, completedAt: completed ? now : nil, projectID: project,
        parentID: parent, workspaceID: workspace, createdAt: now)
}

/// Labels and tasks of two workspaces. "home" is in the default one because it names none, "lost" because
/// it names one the account is not in.
private enum Account {
    static let projects = [
        Project(id: "garden", name: "Synthetic garden", position: 1),
        Project(id: "website", name: "Synthetic website", position: 2, workspaceID: work.id),
        Project(id: "launch", name: "Synthetic launch", position: 3, parentID: "website"),
        Project(id: "old", name: "Synthetic archive", position: 4, workspaceID: work.id, isArchived: true),
    ]
    static let labels = [
        TaskLabel(id: "home", name: "home", position: 1),
        TaskLabel(id: "lost", name: "lost", position: 2, workspaceID: "ws-elsewhere"),
        TaskLabel(id: "client", name: "client", position: 3, workspaceID: work.id),
        TaskLabel(id: "empty", name: "empty", position: 4, workspaceID: work.id),
    ]
    static let tasks = [
        task("inbox", ["home", "client"]),
        task("in-work", ["home", "client", "client"], in: work.id),
        task("garden-1", ["home"], project: "garden", in: work.id),
        task("website-1", ["client"], project: "website"),
        task("launch-1", ["client", "lost"], project: "launch"),
        // Where their parent is, which no label lists: directly, and through one more.
        task("parent", [], in: work.id),
        task("child", ["client", "home"], parent: "parent"),
        task("middle", [], parent: "parent"),
        task("grandchild", ["client"], project: "not-received", parent: "middle"),
        task("orphan", ["client"], parent: "missing"),
        task("done", ["client", "home"], project: "website", completed: true),
        task("archived", ["client"], project: "old"),
    ]
    /// Every task of the account.
    static let all: [LabelID: Int] = ["home": 4, "lost": 1, "client": 7, "empty": 0]
    static let inPersonal: [LabelID: Int] = ["home": 2, "lost": 0]
    static let inWork: [LabelID: Int] = ["client": 5, "empty": 0]

    static func fixture(_ workspaces: [Workspace]) -> FixtureRepository {
        FixtureRepository(
            projects: projects, tasks: tasks, labels: labels, calendar: Fixtures.referenceCalendar, now: { now },
            workspaces: workspaces)
    }

    static func live(_ kind: StoreKind, _ workspaces: [Workspace]) async throws -> Harness {
        let h = try await Harness(kind, tasks: tasks, projects: projects, labels: labels)
        let directory = try JSONEncoder().encode(workspaces)
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        return h
    }
}

private func window(_ base: any Repository, _ choice: Workspace? = nil) -> (
    WorkspaceScopedRepository, WorkspaceSelection
) {
    let choices = InMemoryWorkspaceChoiceStore(choice.map { ["one": $0.id] } ?? [:])
    let selection = WorkspaceSelection(account: "one", store: choices)
    return (WorkspaceScopedRepository(base: base, selection: selection), selection)
}

/// The lengths of the lists behind the labels of `repository`, as a window opens them.
private func listLengths(_ repository: any Repository) async -> [LabelID: Int] {
    var lengths: [LabelID: Int] = [:]
    for label in await firstValue(from: repository.labels()) ?? [] {
        lengths[label.id] = await firstValue(from: repository.labelRows(label.id))?.count
    }
    return lengths
}

/// Counts the statements that contain a text.
private final class StatementCount: Sendable {
    private let statements = Mutex<[String]>([])

    func start(on queue: DatabaseQueue) async throws {
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                if case let .statement(statement) = event { self.statements.withLock { $0.append(statement.sql) } }
            }
        }
    }

    func count(of text: String) -> Int {
        statements.withLock { $0.count(where: { $0.contains(text) }) }
    }

    func clear() {
        statements.withLock { $0 = [] }
    }
}

/// The one query for the counts of all labels, and the one that reads a label's list.
private let countQuery = "GROUP BY m.label_id"
private let listQuery = "m.label_id = ?"

/// One stream for the counts of all labels: the live query, the count from the lists, and which of them
/// a window with workspaces uses. Invented data only.
@Suite("Label counts: repository, workspaces and the Projects screen", .timeLimit(.minutes(1)))
struct LiveLabelCountsTests {
    // MARK: Account

    @Test(
        "The live query and the count from the lists agree, also after commands and their undo",
        arguments: StoreKind.allCases)
    func parity(kind: StoreKind) async throws {
        let h = try await Account.live(kind, [])
        let fixture = Account.fixture([])
        #expect(await firstValue(from: h.repository.labelCounts()) == Account.all, "Complete at once")
        #expect(await firstValue(from: fixture.labelCounts()) { $0 == Account.all } != nil)
        #expect(await listLengths(h.repository) == Account.all)

        let counts = h.repository.labelCounts()
        let completion = try await h.repository.perform(.complete(id: "c1", taskID: "website-1", completedAt: now))
        #expect(await firstValue(from: counts) { $0["client"] == 6 }?["home"] == 4)
        try await h.repository.undo(completion)
        #expect(await firstValue(from: counts) { $0 == Account.all } != nil)
        let created = task("new", ["empty", "home"])
        _ = try await h.repository.perform(.create(id: "c2", task: created))
        #expect(await firstValue(from: counts) { $0["empty"] == 1 && $0["home"] == 5 } != nil)
        #expect(await listLengths(h.repository) == ["home": 5, "lost": 1, "client": 7, "empty": 1])
    }

    @Test(
        "A completed parent's open subtasks are in no count and no list, in each workspace and with any setting",
        arguments: StoreKind.allCases, [false, true])
    func completedParent(kind: StoreKind, keeps: Bool) async throws {
        let h = try await Account.live(kind, [personal, work])
        let fixture = Account.fixture([personal, work])
        let (scoped, _) = window(h.repository, work)
        let completion = Command.complete(id: "c1", taskID: "parent", completedAt: now)
        try await h.repository.setKeepsOpenSubtasks(keeps)
        await fixture.setKeepsOpenSubtasks(keeps)
        _ = try await h.repository.perform(completion)
        _ = try await fixture.perform(completion)

        // "child" and "grandchild", although that one is in a project of its own.
        let all: [LabelID: Int] = ["home": 3, "lost": 1, "client": 5, "empty": 0]
        let inWork: [LabelID: Int] = ["client": 3, "empty": 0]
        #expect(await firstValue(from: h.repository.labelCounts()) { $0 == all } != nil)
        #expect(await firstValue(from: fixture.labelCounts()) { $0 == all } != nil)
        #expect(await firstValue(from: scoped.labelCounts()) { $0 == inWork } != nil)
        #expect(await listLengths(h.repository) == all)
        #expect(await listLengths(fixture) == all)
        #expect(await listLengths(scoped) == inWork)

        try await h.repository.undo("c1")
        #expect(await firstValue(from: h.repository.labelCounts()) { $0 == Account.all } != nil)
        #expect(await listLengths(scoped) == Account.inWork)
        withExtendedLifetime(scoped) {}
    }

    @Test("Two windows share the counts: a commit runs one query, whatever the number of labels")
    func shared() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in
            for index in 0..<40 { try tx.upsertLabel(TaskLabel(id: LabelID("l\(index)"), name: "Synthetic")) }
            try tx.upsertTask(task("first", ["l1"]))
        }
        let repository = try await live(store)
        let first = repository.labelCounts()
        let second = repository.labelCounts()
        #expect(await firstValue(from: first)?["l1"] == 1)
        #expect(await firstValue(from: second)?.count == 40)
        try await queue.barrierWriteWithoutTransaction { _ in }

        let statements = StatementCount()
        try await statements.start(on: queue)
        try await store.write { try $0.upsertTask(task("second", ["l1", "l2"])) }
        #expect(await firstValue(from: first) { $0["l1"] == 2 && $0["l2"] == 1 } != nil)
        #expect(await firstValue(from: second) { $0["l1"] == 2 && $0["l2"] == 1 } != nil)
        #expect(statements.count(of: countQuery) == 1)
        #expect(statements.count(of: listQuery) == 0)
    }

    // MARK: From the lists

    @Test("Counted from the lists, a label is missing until its list arrives, and gone with the label")
    func fromLists() async {
        let (labels, labelsInput) = AsyncStream.makeStream(of: [TaskLabel].self)
        let sources = Mutex<[LabelID: AsyncStream<[TaskItem]>.Continuation]>([:])
        let ended = Mutex<Set<LabelID>>([])
        var counts = LabelRowCounts.stream(of: labels) { id in
            let (rows, input) = AsyncStream.makeStream(of: [TaskItem].self)
            input.onTermination = { _ in ended.withLock { _ = $0.insert(id) } }
            sources.withLock { $0[id] = input }
            return rows
        }.makeAsyncIterator()
        func send(_ tasks: [TaskItem], to id: LabelID) { sources.withLock { _ = $0[id]?.yield(tasks) } }

        labelsInput.yield([])
        #expect(await counts.next() == [:], "No labels: complete")
        labelsInput.yield(["a", "b"].map { TaskLabel(id: $0, name: "Synthetic") })
        while sources.withLock({ $0.count }) < 2 { await Task.yield() }
        send([task("t", ["a"])], to: "a")
        #expect(await counts.next() == ["a": 1], "Not yet known is not 0")
        send([], to: "b")
        #expect(await counts.next() == ["a": 1, "b": 0])
        send([task("t", ["a"]), task("u", ["a"])], to: "a")
        #expect(await counts.next() == ["a": 2, "b": 0])
        labelsInput.yield([TaskLabel(id: "b", name: "Synthetic")])
        #expect(await counts.next() == ["b": 0])
        while !ended.withLock({ $0.contains("a") }) { await Task.yield() }
        labelsInput.finish()
        #expect(await counts.next() == nil)
        while !ended.withLock({ $0.contains("b") }) { await Task.yield() }
    }

    // MARK: Workspaces

    @Test(
        "Without a second workspace a window gets the account's own counts",
        arguments: [[], [personal]], StoreKind.allCases)
    func unfiltered(workspaces: [Workspace], kind: StoreKind) async throws {
        let h = try await Account.live(kind, workspaces)
        let (scoped, _) = window(h.repository, work)
        #expect(await firstValue(from: scoped.labelCounts()) == Account.all)
        #expect(await listLengths(scoped) == Account.all)
        withExtendedLifetime(scoped) {}
    }

    @Test(
        "With two workspaces each window counts its workspace's lists, and follows its choice and the tasks",
        arguments: StoreKind.allCases)
    func partitioned(kind: StoreKind) async throws {
        let h = try await Account.live(kind, [personal, work])
        let (first, choice) = window(h.repository)
        let (second, _) = window(h.repository, work)
        let (one, two) = (first.labelCounts(), second.labelCounts())
        #expect(await firstValue(from: one) { $0 == Account.inPersonal } != nil)
        #expect(await firstValue(from: two) { $0 == Account.inWork } != nil)
        #expect(await listLengths(first) == Account.inPersonal)
        #expect(await listLengths(second) == Account.inWork)

        // The parent's task and the project it is in decide, not the label.
        try await h.store.write { tx in
            try tx.upsertTask(task("orphan", ["client"], parent: "in-work"))
            try tx.upsertTask(task("garden-1", ["home", "client"], project: "launch"))
        }
        #expect(await firstValue(from: one) { $0 == ["home": 1, "lost": 0] } != nil)
        #expect(await firstValue(from: two) { $0 == ["client": 7, "empty": 0] } != nil)
        #expect(await listLengths(first) == ["home": 1, "lost": 0])
        #expect(await listLengths(second) == ["client": 7, "empty": 0])

        choice.choose(work.id)
        #expect(await firstValue(from: one) { $0 == ["client": 7, "empty": 0] } != nil)
        withExtendedLifetime((first, second)) {}
    }

    @Test("Joining and leaving a second workspace moves between the counts, and never back to the old ones")
    func joinedAndLeft() async {
        let base = Account.fixture([personal])
        let (scoped, _) = window(base, work)
        let counts = scoped.labelCounts()
        #expect(await firstValue(from: counts) { $0 == Account.all } != nil)
        for _ in 0..<5 {
            await base.setWorkspaces([personal, work])
            #expect(await firstValue(from: counts) { $0 == Account.inWork } != nil)
            #expect(await listLengths(scoped) == Account.inWork)
            // Work's label and tasks name a workspace the account is no longer in: the default's now.
            await base.setWorkspaces([personal, family])
            #expect(await firstValue(from: counts) { $0 == Account.all } != nil)
            #expect(await listLengths(scoped) == Account.all)
            await base.setWorkspaces([personal])
            #expect(await firstValue(from: counts) { $0 == Account.all } != nil)
        }
        withExtendedLifetime(scoped) {}
    }

    @Test("An open count does not keep a window's repository alive, and ends with it", arguments: [1, 2])
    func lifetime(workspaces: Int) async {
        var scoped: WorkspaceScopedRepository? = window(Account.fixture(Array([personal, work].prefix(workspaces)))).0
        weak let released = scoped
        let counts = scoped?.labelCounts()
        #expect(await firstValue(from: counts!) != nil)
        scoped = nil
        #expect(released == nil)
        for await _ in counts! {}
    }

    // MARK: The Projects screen

    @Test("The Projects screen opens one query for its labels, and no list of theirs")
    @MainActor
    func screen() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in
            for project in Account.projects { try tx.upsertProject(project) }
            for label in Account.labels { try tx.upsertLabel(label) }
            for task in Account.tasks { try tx.upsertTask(task) }
        }
        let statements = StatementCount()
        try await statements.start(on: queue)
        let (scoped, _) = window(try await live(store))
        let lists = TaskLists(repository: scoped)
        let model = lists.projectsOverviewModel()
        let run = Task { await lists.run() }
        let screen = Task { await model.run() }
        #expect(await waitFor { model.hasLoadedEverything })
        #expect(model.labels.map(\.id) == ["home", "lost", "client", "empty"])
        #expect(model.labels.map { model.labelCount(for: $0.id) } == [4, 1, 7, 0])
        #expect(statements.count(of: listQuery) == 0)

        try await store.write { tx in
            try tx.upsertLabel(TaskLabel(id: "client", name: "client", deletedAt: now))
            try tx.upsertLabel(TaskLabel(id: "late", name: "late", position: 9))
            try tx.upsertTask(task("new", ["late"]))
        }
        #expect(await waitFor { model.labels.map(\.id) == ["home", "lost", "empty", "late"] })
        #expect(await waitFor { model.labelCount(for: "late") == 1 && model.labelCount(for: "client") == nil })
        #expect(model.hasLoadedEverything)
        #expect(statements.count(of: listQuery) == 0)

        // Closed, it soon reads nothing more: the suite's time limit ends this otherwise.
        screen.cancel()
        await screen.value
        run.cancel()
        await run.value
        repeat {
            statements.clear()
            try await store.write { try $0.upsertTask(task("later", ["late"])) }
            try await queue.barrierWriteWithoutTransaction { _ in }
        } while statements.count(of: countQuery) > 0 && !Task.isCancelled
        #expect(statements.count(of: countQuery) == 0)
    }

    @Test("The Projects screen of another account shows that account's counts for the same label IDs")
    @MainActor
    func otherAccount() async throws {
        let first = try await Account.live(.sqlite, [])
        let second = try await Harness(.sqlite, tasks: [task("only", ["home"])], labels: Account.labels)
        let models = [first, second].map { h in
            TaskLists(repository: window(h.repository).0).projectsOverviewModel()
        }
        let runs = models.map { model in Task { await model.run() } }
        defer { for run in runs { run.cancel() } }
        #expect(await waitFor { models.allSatisfy { $0.labelCount(for: "empty") != nil } })
        #expect(models.map { $0.labelCount(for: "home") } == [4, 1])
        #expect(models.map { $0.labelCount(for: "client") } == [7, 0])
        try await second.store.write { try $0.upsertTask(task("inbox", ["client"])) }
        #expect(await waitFor { models[1].labelCount(for: "client") == 1 })
        #expect(models[0].labelCount(for: "client") == 7)
    }

    // MARK: Support

    private func live(_ store: any LocalStore) async throws -> LiveRepository {
        let h = try await Harness()
        return LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
    }

    /// `true` once `predicate` holds. Without a deadline of its own, like `LiveListObservationTests`.
    @MainActor
    private func waitFor(_ predicate: @escaping @MainActor () -> Bool) async -> Bool {
        for await _ in Observations({ @MainActor in predicate() }) where predicate() { return true }
        return false
    }
}
