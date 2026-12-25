import Foundation
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

// Issue #128: open subtasks of a completed task in the widgets. Which of them a list shows is decided
// in the app's own queries and nowhere else (issues #136 and #408), so these tests name no rule of
// their own: after every change the widgets have the rows of the app's screens and the numbers of its
// badges. They hold whatever that rule is. Synthetic data.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)
private let account = SharedAccount(id: "account-1")
private let garden = WidgetListPlace.project("garden", namesake: nil)

@Suite(
    "Widgets: open subtasks of a completed task are where the app has them (issues #128 and #136)",
    .timeLimit(.minutes(1)))
struct WidgetCompletedParentTests {
    enum Store: String, CaseIterable, Sendable {
        case fixture, sqlite
    }

    private struct Offline: HTTPTransport {
        struct Failure: Error {}
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw Failure() }
    }

    /// Three levels in a project, the last one due today, and three below a task that is not in the
    /// Inbox itself, because it is planned. One Inbox task is below a task of the project.
    private static let tasks: [TaskItem] = {
        func task(
            _ id: String, below parent: TaskID? = nil, project: ProjectID? = nil, due: CalendarDay? = nil,
            position: Double
        ) -> TaskItem {
            TaskItem(
                id: TaskID(id), title: "Synthetic \(id)", due: due.map { Due.allDay($0) }, projectID: project,
                parentID: parent, createdAt: now, position: position)
        }
        return [
            task("root", project: "garden", position: 1),
            task("middle", below: "root", project: "garden", position: 2),
            task("leaf", below: "middle", project: "garden", due: today, position: 3),
            task("other", project: "garden", due: today, position: 4),
            task("planned", due: today.adding(days: 3), position: 5),
            task("inbox-middle", below: "planned", position: 6),
            task("inbox-leaf", below: "inbox-middle", position: 7),
            task("elsewhere", below: "middle", position: 8),
        ]
    }()

    private static func repository(_ store: Store, keepsOpenSubtasks: Bool) async throws -> any Repository {
        let projects = [Project(id: "garden", name: "Garden", position: 1)]
        let repository: any Repository
        switch store {
        case .fixture:
            repository = FixtureRepository(projects: projects, tasks: tasks, calendar: calendar, now: { now })
        case .sqlite:
            let database = try SQLiteLocalStore.inMemory()
            try await database.applyServerChanges(ServerChanges(tasks: tasks, projects: projects, cursor: 1))
            let url = try #require(URL(string: "https://example.invalid"))
            let server = try #require(ServerConfiguration(baseURL: url))
            repository = LiveRepository(
                store: database, client: OpenTodoClient(server: server, transport: Offline(), auth: NoAuth()),
                clock: LiveRepositoryClock(now: { now }, sleep: { try await Task.sleep(for: .seconds($0)) }),
                calendar: calendar, options: .init(autoSync: false))
        }
        try await repository.setKeepsOpenSubtasks(keepsOpenSubtasks)
        return repository
    }

    private static func first<Value: Sendable>(_ values: AsyncStream<Value>) async -> Value? {
        for await value in values { return value }
        return nil
    }

    /// Only this task, as another app or the server does it: its subtasks stay as they are.
    private static func setCompleted(_ isCompleted: Bool, _ id: TaskID, in repository: any Repository) async throws {
        let task = try #require(try await repository.currentTask(id))
        guard isCompleted else {
            try await repository.perform(try #require(Command.uncomplete(task)))
            return
        }
        try await repository.perform(Command.complete(task, at: now))
    }

    @Test(
        "At any depth, completed and open again, whatever the setting: the app's rows and the app's numbers",
        arguments: Store.allCases, [true, false])
    func followsTheApp(store: Store, keepsOpenSubtasks: Bool) async throws {
        let repository = try await Self.repository(store, keepsOpenSubtasks: keepsOpenSubtasks)

        func check(_ step: Comment) async throws -> [SharedWidgetLists.List] {
            let lists = try #require(
                await WidgetListsReader.read(
                    repository, account: account, shown: [], dayStartMinutes: nil, calendar: calendar, now: { now },
                    workspaceName: \.name), step)
            let badges = try #require(await Self.first(repository.sidebarCounts()), step)

            let inbox = try #require(lists.list(.inbox(nil)), step)
            #expect(inbox.items.map(\.id) == (await Self.first(repository.inboxRows()))?.map(\.id), step)
            #expect(inbox.openCount == badges.inbox, step)

            let project = try #require(lists.list(garden), step)
            let screen = await Self.first(repository.groupedProjectRows("garden"))
            #expect(project.items.map(\.id) == screen?.flatMap(\.tasks).map(\.id), step)
            #expect(project.openCount == badges.projects["garden"] ?? 0, step)

            // Today's widget looks a week ahead, so it reads another query than Today's screen.
            let ahead = try #require(await SharedTodayFeed.current(of: repository), step)
            let widget = ahead.buckets(now: now, calendar: calendar)
            #expect(widget.all.map(\.id) == (await Self.first(repository.todayRows()))?.all.map(\.id), step)
            #expect(widget.count == badges.today, step)
            return lists.lists
        }

        let before = try await check("Everything is open")
        #expect(before.map(\.openCount) == [3, 4])
        let steps: [(TaskID, Bool)] = [
            ("root", true), ("middle", true),
            // The other one above "leaf" is still completed.
            ("root", false), ("middle", false),
            ("planned", true), ("inbox-middle", true), ("planned", false), ("inbox-middle", false),
        ]
        for (id, isCompleted) in steps {
            try await Self.setCompleted(isCompleted, id, in: repository)
            _ = try await check("\(id) \(isCompleted ? "completed" : "open again")")
        }
        #expect(try await check("Everything is open again") == before)
    }

    @Test(
        "A completed task that is in no widget itself has the lists read and written again, and so has its return",
        arguments: Store.allCases)
    func followsAnUnlistedParent(store: Store) async throws {
        let repository = try await Self.repository(store, keepsOpenSubtasks: true)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetCompletedParentTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let container = SharedContainer(url: folder)
        try container.writeState(
            SharedTodayState(account: account, today: TodaySnapshot(generatedAt: now, items: [])))
        // The publisher asks for the time once in every reading.
        let readings = Readings()
        let publisher = WidgetListsPublisher(
            container: container, account: account, repository: repository, calendar: calendar,
            timing: .init(interval: 0, idleInterval: 0),
            now: {
                readings.add()
                return now
            },
            shown: { [WidgetListID(account: account.id, place: .inbox(nil))] }, onChange: {})
        let run = Task { await publisher.run() }
        defer { run.cancel() }

        func waitForInbox(after count: Int) async throws {
            while true {
                let listed = await Self.first(repository.inboxRows())?.map(\.id)
                let written = container.shownWidgetLists()?.list(.inbox(nil))?.items.map(\.id)
                if readings.count > count, listed == written { return }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        try await waitForInbox(after: 0)
        for isCompleted in [true, false] {
            let count = readings.count
            try await Self.setCompleted(isCompleted, "planned", in: repository)
            try await waitForInbox(after: count)
        }
        #expect(
            container.shownWidgetLists()?.list(.inbox(nil))?.items.map(\.id)
                == ["inbox-middle", "inbox-leaf", "elsewhere"])
        await publisher.stop()
    }

    private final class Readings: Sendable {
        private let value = Mutex(0)
        var count: Int { value.withLock { $0 } }
        func add() { value.withLock { $0 += 1 } }
    }
}
