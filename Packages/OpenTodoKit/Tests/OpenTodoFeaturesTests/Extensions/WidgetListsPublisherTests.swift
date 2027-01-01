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
            task("in-1", position: 1), task("in-2", position: 2),
            // A date takes a task out of the Inbox.
            task("in-dated", due: today.adding(days: 5), position: 3),
            task("in-others", assignee: "someone", position: 4),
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

extension WidgetListsPublisher {
    /// Asks for `count` writes and, right behind them, for the flush of an app that leaves the screen.
    /// Tasks that an actor starts on itself begin in this order. `returned` is called as soon as the
    /// flush is over, before anything else runs on the actor.
    fileprivate func flush(behind count: Int, returned: @escaping @Sendable () -> Void) -> Task<Void, Never> {
        for _ in 0..<count { Task { await self.publishNow() } }
        return Task {
            await self.publishPending()
            returned()
        }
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

        init(
            shown: Set<WidgetListID>? = [], showsToday: Bool = true,
            timing: WidgetListsPublisher.Timing = .init(interval: 0, idleInterval: 0)
        ) throws {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("WidgetListsPublisherTests-\(UUID().uuidString)", isDirectory: true)
            container = SharedContainer(url: url)
            self.shown = Box(shown)
            publisher = WidgetListsPublisher(
                container: container, account: account, repository: repository, calendar: calendar,
                timing: timing, now: { now },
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

    /// The projects as a repository lists them, with a mark that a restore can change alone.
    private struct Listings {
        private let current: Box<ListedProjects>
        private let observers = Box([UUID: AsyncStream<ListedProjects>.Continuation]())

        init(_ projects: [Project]) { current = Box(ListedProjects(projects: projects, mark: RestoreMark())) }

        var isObserved: Bool { !observers.value.isEmpty }

        func stream() -> AsyncStream<ListedProjects> {
            AsyncStream { continuation in
                let id = UUID()
                continuation.onTermination = { [observers] _ in observers.change { $0[id] = nil } }
                observers.change { $0[id] = continuation }
                continuation.yield(current.value)
            }
        }

        func restore(_ mark: RestoreMark) {
            current.change { $0.mark = mark }
            for observer in observers.value.values { observer.yield(current.value) }
        }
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
        // When the widgets' settings can't be read, one of them may show it. "Beds" went with "Garden".
        setup.shown.change { $0 = nil }
        try await Self.complete("w-1", in: setup.repository)
        await setup.publisher.publishNow()
        #expect(setup.reloads.value == 4)
    }

    @Test("Leaving the screen writes the lists when Today just became available")
    func flushAfterToday() async throws {
        let setup = try Setup(shown: [Self.garden], showsToday: false)
        defer { setup.cleanUp() }
        await setup.publisher.publishNow()
        #expect(setup.container.widgetListsRead() == .missing)
        try setup.container.writeState(Setup.today())
        // The separate notification that Today was written has not run yet.
        await setup.publisher.publishPending()
        #expect(setup.container.shownWidgetLists()?.list(Self.garden.place) != nil)
        await setup.publisher.todayWritten()
        #expect(setup.reloads.value == 1)
    }

    @Test("Leaving the screen waits for the write that is reading and for one queued behind it", arguments: [1, 2])
    func flushWaitsForWrites(count: Int) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let listed = ListedProjects(projects: try await setup.repository.currentProjects(), mark: RestoreMark())
        // Each write is held at its own gate when it reads the projects.
        let gates = (0..<count).map { _ in WriteGate() }
        let writes = Box(0)
        var repository = FailingWritesRepository(base: setup.repository) { _ in false }
        repository.projectListings = {
            let gate = gates[min(writes.value, count) - 1]
            return AsyncStream(unfolding: {
                await gate.pass()
                return listed
            })
        }
        let publisher = WidgetListsPublisher(
            container: setup.container, account: account, repository: repository, calendar: calendar, now: { now },
            shown: {
                // Asked for once per write, before it reads the repository.
                writes.change { $0 += 1 }
                return [Self.garden]
            },
            onChange: {})
        let hasReturned = Box(false)
        let flush = await publisher.flush(behind: count) { hasReturned.change { $0 = true } }
        for (index, gate) in gates.enumerated() {
            await gate.reached()
            #expect(!hasReturned.value, "Write \(index + 1) of \(count) is still reading")
            if index == count - 1 { try await Self.complete("g-late", in: setup.repository) }
            await gate.open()
        }
        await flush.value
        #expect(writes.value == count)
        #expect(
            setup.container.shownWidgetLists()?.list(Self.garden.place)?.items.map(\.id) == ["g-none"],
            "What the last write read is in the folder")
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

    @Test(
        "A temporary read failure leaves a retry pending even when Today never changes",
        arguments: ["today.json", "withheld-accounts.json", "retired-accounts.json"])
    func transientReadFailure(file: String) async throws {
        let clock = ManualSleeper()
        let setup = try Setup(
            shown: [Self.garden], timing: .init(sleep: { try await clock.clock.sleep(.seconds($0)) }))
        defer { setup.cleanUp() }
        let manager = FileManager.default
        let path = setup.container.url.appendingPathComponent(file)
        let saved = try? Data(contentsOf: path)
        if saved != nil { try manager.removeItem(at: path) }
        try manager.createDirectory(at: path, withIntermediateDirectories: false)
        await setup.publisher.publishNow()
        try #require(await eventually { clock.pending == [.seconds(2)] })
        await setup.publisher.publishPending()
        try #require(await eventually { clock.pending == [.seconds(60)] })
        #expect(setup.container.widgetListsRead() == .missing)
        #expect(setup.reloads.value == 0)
        try manager.removeItem(at: path)
        try saved?.write(to: path)
        await setup.publisher.publishPending()
        #expect(setup.container.shownWidgetLists()?.list(Self.garden.place) != nil)
        #expect(setup.reloads.value == 1)
        await setup.publisher.stop()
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
        let listings = Listings(try await setup.repository.currentProjects())
        var repository = FailingWritesRepository(base: setup.repository) { _ in false }
        repository.projectListings = { listings.stream() }
        let reloads = Box(0)
        let publisher = WidgetListsPublisher(
            container: setup.container, account: account, repository: repository, calendar: calendar,
            timing: .init(interval: 0, idleInterval: 0), now: { now },
            shown: { [Self.garden] }, onChange: { reloads.change { $0 += 1 } })
        let run = Task { await publisher.run() }
        defer { run.cancel() }
        try #require(
            await eventually {
                setup.container.shownWidgetLists()?.list(Self.garden.place) != nil && listings.isObserved
            })
        let mark = try restoreMark(keepingAside: "garden")
        let namesake = try #require(mark.namesake(of: "garden"))
        let previous = reloads.value
        listings.restore(mark)
        #expect(
            await eventually {
                guard let lists = setup.container.shownWidgetLists() else { return false }
                return lists.list(Self.garden.place) == nil
                    && lists.list(.project("garden", namesake: namesake)) != nil && reloads.value > previous
            })
        await publisher.stop()
    }

    /// Files of the shared folder with a title or a name of ``widgetRepository(workspaces:)``.
    private static func namingFiles(in container: SharedContainer) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: container.url.path)).filter { file in
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            let text = String(decoding: data, as: UTF8.self)
            return text.contains("Synthetic") || text.contains("Garden")
        }
    }

    @Test("A restore during the first write is observed even when only another account has a widget")
    @MainActor
    func restoreDuringFirstWrite() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let listings = Listings(try await setup.repository.currentProjects())
        var repository = FailingWritesRepository(base: setup.repository) { _ in false }
        repository.projectListings = { listings.stream() }
        let mark = try restoreMark(keepingAside: "garden")
        let foreign = Self.list(Self.garden.place, of: SharedAccount(id: "account-2"))
        let clock = ManualSleeper()
        let calls = Box(0)
        let publisher = WidgetListsPublisher(
            container: setup.container, account: account, repository: repository, calendar: calendar,
            timing: .init(sleep: { try await clock.clock.sleep(.seconds($0)) }), now: { now },
            shown: {
                calls.change { $0 += 1 }
                return calls.value == 1 ? [Self.garden] : [foreign]
            },
            onChange: {
                // A restore after the reader's last check must reach an existing observer.
                #expect(listings.isObserved)
                listings.restore(mark)
            })
        let run = Task { await publisher.run() }
        defer { run.cancel() }
        try #require(await eventually { !clock.pending.isEmpty })
        #expect(clock.pending == [.seconds(60)])
        await publisher.publishPending()
        let namesake = try #require(mark.namesake(of: "garden"))
        #expect(setup.container.shownWidgetLists()?.list(.project("garden", namesake: namesake)) != nil)
        #expect(calls.value == 3)
        await publisher.stop()
    }

    // Issue #81: the app stops the publisher only after the report, so one write can still come. The
    // session's side of the report is in `ReportedEncryptionTests`.
    @Test(
        "The write that a restore mark alone set off brings nothing back once the account is reported as encrypted",
        arguments: [false, true])
    @MainActor
    func restoreMarkBeforeReport(isReading: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let container = setup.container
        let listings = Listings(try await setup.repository.currentProjects())
        var repository = FailingWritesRepository(base: setup.repository) { _ in false }
        repository.projectListings = { listings.stream() }
        let mark = try restoreMark(keepingAside: "garden")
        let namesake = try #require(mark.namesake(of: "garden"))
        let restored = Self.list(.project("garden", namesake: namesake))
        // No waiting time ends by itself: a write that was set off is made by `publishPending()`, which
        // does nothing without one and returns once it is over.
        let afterMark = ManualSleeper()
        let (attempts, reloads, reportsWhileReading) = (Box(0), Box(0), Box(false))
        let publisher = WidgetListsPublisher(
            container: container, account: account, repository: repository, calendar: calendar,
            timing: .init(interval: 0, idleInterval: 0, sleep: { try await afterMark.clock.sleep(.seconds($0)) }),
            now: {
                // Asked for once per attempt, when it has read the projects with their mark.
                attempts.change { $0 += 1 }
                if reportsWhileReading.value { _ = try? container.withhold(account.id, untilSignIn: true) }
                return now
            },
            shown: { [Self.garden, restored] }, onChange: { reloads.change { $0 += 1 } })
        let run = Task { await publisher.run() }
        defer { run.cancel() }

        try #require(await eventually { listings.isObserved && reloads.value == 1 })
        #expect(afterMark.pending.isEmpty)
        await publisher.publishPending()
        #expect(attempts.value == 1, "The initial stream values do not schedule another write")
        try #require(WidgetListChoice.known(Self.garden, in: container)?.title == .project("Garden"))
        try #require(try Self.namingFiles(in: container) == ["widget-lists.json"])
        let (earlierAttempts, earlierReloads) = (attempts.value, reloads.value)

        listings.restore(mark)
        try #require(await eventually { !afterMark.pending.isEmpty }, "Write scheduled after the restore mark changed")
        await publisher.todayWritten()
        #expect(attempts.value == earlierAttempts, "The write waits for its turn, and none was refused so far")

        func expectNothing(_ moment: Comment) throws {
            #expect(try Self.namingFiles(in: container).isEmpty, moment)
            for folder in [container, SharedContainer(url: container.url)] {
                #expect(folder.widgetListsRead() == .missing, moment)
                #expect(WidgetListChoice.groups(in: folder).isEmpty, moment)
                for list in [Self.garden, restored] {
                    #expect(WidgetListChoice.known(list, in: folder) == nil, moment)
                    let drawn = WidgetTodayTimeline.read(list: list, from: folder, now: now, calendar: calendar)
                    #expect(
                        drawn.entries.map(\.content) == [
                            WidgetTodayContent(status: .withheld, source: .list(list, .project(nil)))
                        ], moment)
                }
            }
            #expect(reloads.value == earlierReloads, moment)
        }

        if isReading {
            reportsWhileReading.change { $0 = true }
        } else {
            try container.withhold(account.id, untilSignIn: true)
            try expectNothing("Before the late write")
        }
        await publisher.publishPending()
        reportsWhileReading.change { $0 = false }
        try #require(container.isWithheldUntilSignIn(account.id))
        #expect(attempts.value == earlierAttempts + 1, "The late write was made")
        try expectNothing("After the late write")
        // Tries again only when the folder refused the write before.
        await publisher.todayWritten()
        #expect(attempts.value == earlierAttempts + 2, "It got as far as the folder")
        try expectNothing("After one more")

        // Nothing but the report kept these lists out: a sign-in without encryption lets the same
        // publisher write them.
        try container.readmit(account.id)
        try container.writeState(Setup.today())
        await publisher.todayWritten()
        #expect(attempts.value == earlierAttempts + 3)
        #expect(WidgetListChoice.known(restored, in: container)?.title == .project("Garden"))
        #expect(WidgetListChoice.known(Self.garden, in: container) == nil)
        #expect(try Self.namingFiles(in: container) == ["widget-lists.json"])
        #expect(reloads.value == earlierReloads + 1)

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
