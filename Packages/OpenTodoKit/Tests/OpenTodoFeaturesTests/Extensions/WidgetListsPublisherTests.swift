import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

// Issue #128: what the app hands the widgets that are set to the Inbox or a project, when it asks
// WidgetKit to draw them again, and where a tap on one leads. Synthetic data.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)
private let account = SharedAccount(id: "account-1")

private func task(
    _ id: String, project: ProjectID? = nil, section: SectionID? = nil, due: CalendarDay? = nil,
    workspace: WorkspaceID? = nil, assignee: String? = nil, position: Double = 0
) -> TaskItem {
    var task = TaskItem(
        id: TaskID(id), title: "Synthetic \(id)", due: due.map { Due.allDay($0) }, projectID: project,
        sectionID: section, createdAt: now, position: position)
    task.workspaceID = workspace
    task.assigneeID = assignee.map { .init($0) }
    return task
}

private let twoWorkspaces = [
    Workspace(id: "home", name: "Personal", isDefault: true), Workspace(id: "work", name: "Synthetic Work"),
]

private func widgetRepository(workspaces: [Workspace] = twoWorkspaces) -> FixtureRepository {
    let hasWork = workspaces.contains { $0.id == "work" }
    return FixtureRepository(
        projects: [
            Project(id: "garden", name: "Garden", position: 1),
            Project(id: "beds", name: "Beds", position: 1, parentID: "garden"),
            Project(id: "old", name: "Old", position: 2, isArchived: true),
            Project(id: "in-old", name: "In old", position: 1, parentID: "old"),
            Project(id: "orphan", name: "Orphan", position: 3, parentID: "not-here"),
            Project(id: "secret", name: "enc:v1:synthetic", position: 4),
        ] + (hasWork ? [Project(id: "w1", name: "Garden", position: 5, workspaceID: "work")] : []),
        tasks: [
            task("in-1", due: today.adding(days: 5), position: 1), task("in-2", position: 2),
            task("in-others", assignee: "someone", position: 3),
            task("g-none", project: "garden", position: 9),
            task("g-late", project: "garden", section: "spring", due: today.adding(days: -2), position: 1),
            task("g-others", project: "garden", assignee: "someone", position: 10),
            task("b-1", project: "beds"), task("o-1", project: "old"),
        ] + (hasWork ? [task("work-in", workspace: "work"), task("w-1", project: "w1")] : []),
        sections: [ProjectSection(id: "spring", name: "Spring", projectID: "garden", position: 1)],
        calendar: calendar, now: { now }, workspaces: workspaces, team: Team(me: "me"))
}

/// What a server restore had kept aside: the account's own project `project`.
private func restoreMark(keepingAside project: String) throws -> RestoreMark {
    let json = """
        {"value": {"generation": "second", "guarded": [], "withheld": {"\(project)": ["kept-\(project)"]}}}
        """
    return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
}

private func read(_ repository: any Repository, shown: Set<WidgetListPlace> = []) async -> SharedWidgetLists? {
    await WidgetListsReader.read(
        repository, account: account, shown: shown, dayStartMinutes: nil, calendar: calendar, now: { now },
        workspaceName: \.name)
}

@Suite("Widget lists: read from the account (issue #128)", .timeLimit(.minutes(1)))
struct WidgetListsReaderTests {
    @Test("The Inbox and the projects of each workspace, as the app lists them")
    func workspaces() async throws {
        let lists = try #require(await read(widgetRepository()))
        #expect(lists.account == account)
        #expect(lists.day == today)
        #expect(lists.workspaces.map(\.name) == ["Personal", "Synthetic Work"])
        // Without archived projects and those below one, encrypted names and a project whose place is unknown.
        #expect(
            lists.lists.map(\.place) == [
                .inbox(nil), .project("garden", namesake: nil), .project("beds", namesake: nil),
                .inbox("work"), .project("w1", namesake: nil),
            ])
        #expect(lists.lists.map(\.workspace) == ["home", "home", "home", "work", "work"])
        #expect(lists.lists.map(\.name) == [nil, "Garden", "Beds", nil, "Garden"])
        #expect(lists.lists.map(\.parentName) == [nil, nil, "Garden", nil, nil])
        #expect(
            lists.lists.map { $0.items.map(\.id.rawValue) } == [
                ["in-1", "in-2"], ["g-none", "g-late"], ["b-1"], ["work-in"], ["w-1"],
            ], "Without what is assigned to others, and in the order of each screen")
        #expect(lists.lists.map(\.openCount) == [2, 2, 1, 1, 1])
        #expect(!String(decoding: try ExtensionCoder.encode(lists), as: UTF8.self).contains("enc:v1:"))
    }

    @Test("One workspace or none: one Inbox, no names of workspaces", arguments: [0, 1])
    func single(count: Int) async throws {
        let lists = try #require(await read(widgetRepository(workspaces: Array(twoWorkspaces.prefix(count)))))
        #expect(lists.workspaces.isEmpty)
        #expect(
            lists.lists.map(\.place) == [
                .inbox(nil), .project("garden", namesake: nil), .project("beds", namesake: nil),
            ])
        #expect(lists.lists.allSatisfy { $0.workspace == nil })
    }

    @Test("A long list has a limit and says how many there are; one a widget shows has more rows than the others")
    func rowLimit() async throws {
        let projects = (0..<150).map { Project(id: ProjectID("p\($0)"), name: "Project \($0)", position: Double($0)) }
        let repository = FixtureRepository(
            projects: projects,
            tasks: (0..<40).flatMap { index in
                [
                    task("a\(index)", project: "p0", position: Double(index)),
                    task("b\(index)", project: "p1", position: Double(index)),
                ]
            }, calendar: calendar, now: { now })
        let lists = try #require(await read(repository, shown: [.project("p1", namesake: nil)]))
        let (first, second) = (
            lists.list(.project("p0", namesake: nil)), lists.list(.project("p1", namesake: nil))
        )
        #expect(first?.items.count == SharedWidgetLists.rowCount(forEachOf: 151))
        #expect((first?.items.count ?? 0) < SharedWidgetLists.maximumRowCount)
        #expect(second?.items.count == SharedWidgetLists.maximumRowCount)
        #expect(first?.openCount == 40)
        #expect(second?.openCount == 40)
        #expect(second?.items.first?.id == "b0")
    }

    @Test("Another owner's project that took an ID after a restore is another list")
    func restored() async throws {
        let mark = try restoreMark(keepingAside: "garden")
        let repository = FailingWritesRepository(base: widgetRepository(), restoreMark: mark) { _ in false }
        let lists = try #require(await read(repository))
        let namesake = try #require(mark.namesake(of: "garden"))
        #expect(lists.list(.project("garden", namesake: nil)) == nil, "The widget's own project is gone")
        #expect(lists.list(.project("garden", namesake: namesake)) != nil)
        #expect(lists.list(.project("beds", namesake: nil)) != nil)

        #expect(await WidgetListTarget.resolve(.project("garden", namesake: nil), in: repository) == .gone)
        #expect(
            await WidgetListTarget.resolve(.project("garden", namesake: namesake), in: repository)
                == .project("garden", workspace: "home"))
    }
}

@Suite("Widget lists: where a tap leads (issue #128)", .timeLimit(.minutes(1)))
struct WidgetListTargetTests {
    @Test("Each list opens where it is now, also from a window of another workspace")
    func places() async {
        let repository = widgetRepository()
        let scoped = WorkspaceScopedRepository(
            base: repository,
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "home"])))
        for repository in [repository, scoped] as [any Repository] {
            #expect(await WidgetListTarget.resolve(.inbox(nil), in: repository) == .workspace("home"))
            #expect(await WidgetListTarget.resolve(.inbox("work"), in: repository) == .workspace("work"))
            #expect(
                await WidgetListTarget.resolve(.project("w1", namesake: nil), in: repository)
                    == .project("w1", workspace: "work"))
        }
        let single = widgetRepository(workspaces: [])
        #expect(await WidgetListTarget.resolve(.inbox(nil), in: single) == .inbox)
        #expect(
            await WidgetListTarget.resolve(.project("garden", namesake: nil), in: single)
                == .project("garden", workspace: nil))
    }

    @Test("Archived, deleted, with an encrypted name or in a workspace the account left: nothing else instead")
    func gone() async {
        let repository = widgetRepository()
        for id in ["old", "in-old", "orphan", "secret", "never"] as [ProjectID] {
            #expect(await WidgetListTarget.resolve(.project(id, namesake: nil), in: repository) == .gone, "\(id)")
        }
        await repository.setArchived(true, of: "garden")
        #expect(await WidgetListTarget.resolve(.project("beds", namesake: nil), in: repository) == .gone)
        #expect(await WidgetListTarget.resolve(.inbox("left"), in: repository) == .gone)
        await repository.setWorkspaces([twoWorkspaces[0]])
        #expect(await WidgetListTarget.resolve(.inbox("work"), in: repository) == .gone)
        #expect(await WidgetListTarget.resolve(.project("w1", namesake: nil), in: repository) == .gone)
    }
}

@Suite("Widget lists: publishing (issue #128)", .timeLimit(.minutes(1)))
struct WidgetListsPublisherTests {
    /// A publisher that waits for nothing, in a folder that shows `account`'s Today.
    private struct Setup {
        let container: SharedContainer
        let repository = widgetRepository()
        /// What the widgets on the device are set to.
        let shown: Box<Set<WidgetListID>?>
        let reloads = Box(0)
        let publisher: WidgetListsPublisher

        init(shown: Set<WidgetListID>? = [], showsToday: Bool = true) throws {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("WidgetListsPublisherTests-\(UUID().uuidString)", isDirectory: true)
            container = SharedContainer(url: url)
            self.shown = Box(shown)
            publisher = WidgetListsPublisher(
                container: container, account: account, repository: repository, calendar: calendar,
                timing: .init(interval: 0, idleInterval: 0), now: { now },
                shown: { [shown = self.shown] in shown.value },
                onChange: { [reloads] in reloads.change { $0 += 1 } })
            if showsToday { try container.writeState(Self.today()) }
        }

        static func today(of owner: SharedAccount = account) -> SharedTodayState {
            SharedTodayState(account: owner, today: TodaySnapshot(generatedAt: now, items: []))
        }

        func cleanUp() { try? FileManager.default.removeItem(at: container.url) }
    }

    private final class Box<Value: Sendable>: Sendable {
        private let content: Mutex<Value>
        init(_ value: Value) { content = Mutex(value) }
        var value: Value { content.withLock { $0 } }
        func change(_ body: (inout Value) -> Void) { content.withLock { body(&$0) } }
    }

    private static func list(_ place: WidgetListPlace, of owner: SharedAccount = account) -> WidgetListID {
        WidgetListID(account: owner.id, place: place)
    }

    private static let garden = list(.project("garden", namesake: nil))

    private static func complete(_ id: TaskID, in repository: FixtureRepository) async throws {
        _ = try await repository.perform(.complete(id: .generate(), taskID: id, completedAt: now))
    }

    @Test("Without a widget set to a list the lists are kept, and no widget is drawn again")
    func nobodyShowsOne() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        await setup.publisher.publishNow()
        #expect(setup.container.shownWidgetLists()?.lists.count == 5)
        try await Self.complete("g-late", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(
            setup.container.shownWidgetLists()?.list(Self.garden.place)?.items.map(\.id) == ["g-none"])
        #expect(setup.reloads.value == 0)
    }

    @Test("Only a change of a list that a widget shows draws the widgets again")
    func reloads() async throws {
        let setup = try Setup(shown: [Self.garden])
        defer { setup.cleanUp() }
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 1, "Its first tasks")
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 1, "Nothing changed")
        try await Self.complete("in-1", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 1, "Another list")
        try await Self.complete("g-late", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 2)
        await setup.repository.setArchived(true, of: "garden")
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 3, "It has to say that the project is gone")

        // The same project ID in another account's widget is another list.
        setup.shown.change { $0 = [Self.list(.inbox(nil), of: SharedAccount(id: "account-2"))] }
        try await Self.complete("in-2", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 3)
        // When the widgets' settings can't be read, one of them may show it.
        setup.shown.change { $0 = nil }
        try await Self.complete("b-1", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 4)
    }

    @Test("The lists wait until the folder shows this account's Today, and are written then")
    func waitsForToday() async throws {
        let setup = try Setup(shown: [Self.garden], showsToday: false)
        defer { setup.cleanUp() }
        await setup.publisher.publishNow()
        #expect(setup.container.widgetListsRead() == .missing)
        try setup.container.writeState(Setup.today(of: SharedAccount(id: "account-2")))
        await setup.publisher.todayWritten()
        #expect(setup.container.widgetListsRead() == .missing)
        #expect(setup.reloads.value == 0)

        try setup.container.writeState(Setup.today())
        await setup.publisher.todayWritten()
        #expect(setup.container.shownWidgetLists()?.list(Self.garden.place) != nil)
        #expect(setup.reloads.value == 1)
    }

    @Test("A withheld account's lists are never written, and a stopped publisher writes nothing more")
    func withheld() async throws {
        let setup = try Setup(shown: [Self.garden])
        defer { setup.cleanUp() }
        await setup.publisher.publishNow()
        try setup.container.withhold(account.id)
        #expect(setup.container.widgetListsRead() == .missing)
        await setup.publisher.publishNow()
        await setup.publisher.todayWritten()
        #expect(setup.container.widgetListsRead() == .missing)

        try setup.container.writeState(.signedOut)
        try setup.container.writeState(Setup.today())
        await setup.publisher.stop()
        await setup.publisher.publishNow()
        await setup.publisher.todayWritten()
        #expect(setup.container.widgetListsRead() == .missing)
    }

    @Test("A restore mark alone retires the widget's project and reloads the widget")
    @MainActor
    func followsRestoreMark() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let projects = try await setup.repository.currentProjects()
        let current = Box(ListedProjects(projects: projects, mark: RestoreMark()))
        let observers = Box([UUID: AsyncStream<ListedProjects>.Continuation]())
        var repository = FailingWritesRepository(base: setup.repository) { _ in false }
        repository.projectListings = {
            AsyncStream { continuation in
                let id = UUID()
                continuation.onTermination = { _ in observers.change { $0[id] = nil } }
                observers.change { $0[id] = continuation }
                continuation.yield(current.value)
            }
        }
        let reloads = Box(0)
        let publisher = WidgetListsPublisher(
            container: setup.container, account: account, repository: repository, calendar: calendar,
            timing: .init(interval: 0, idleInterval: 0), now: { now },
            shown: { [Self.garden] }, onChange: { reloads.change { $0 += 1 } })
        let run = Task { await publisher.run() }
        defer { run.cancel() }
        try #require(
            await eventually {
                setup.container.shownWidgetLists()?.list(Self.garden.place) != nil && !observers.value.isEmpty
            })
        let mark = try restoreMark(keepingAside: "garden")
        let namesake = try #require(mark.namesake(of: "garden"))
        let previous = reloads.value
        current.change { $0.mark = mark }
        for observer in observers.value.values { observer.yield(current.value) }
        #expect(
            await eventually {
                guard let lists = setup.container.shownWidgetLists() else { return false }
                return lists.list(Self.garden.place) == nil
                    && lists.list(.project("garden", namesake: namesake)) != nil && reloads.value > previous
            })
        await publisher.stop()
    }

    @Test("While it runs it follows tasks, projects, workspaces and who a task is assigned to")
    func follows() async throws {
        let setup = try Setup(shown: [Self.garden])
        defer { setup.cleanUp() }
        let run = Task { await setup.publisher.run() }
        defer { run.cancel() }
        func waitFor(_ condition: (SharedWidgetLists) -> Bool) async throws {
            while setup.container.shownWidgetLists().map(condition) != true {
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        try await waitFor { $0.lists.count == 5 }
        try await Self.complete("g-late", in: setup.repository)
        try await waitFor { $0.list(Self.garden.place)?.openCount == 1 }
        try await setup.repository.setShowsOthersTasks(true)
        try await waitFor { $0.list(Self.garden.place)?.openCount == 2 }
        await setup.repository.setWorkspaces([twoWorkspaces[0]])
        try await waitFor { $0.workspaces.isEmpty }
        await setup.repository.setArchived(true, of: "garden")
        try await waitFor { $0.list(Self.garden.place) == nil }
        await setup.publisher.stop()
    }
}
