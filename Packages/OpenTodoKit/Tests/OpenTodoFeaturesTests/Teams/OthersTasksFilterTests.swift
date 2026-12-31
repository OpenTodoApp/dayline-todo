import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let measureHallway = TaskID("fixture-en-measure-hallway")
private let orderPaint = TaskID("fixture-en-order-paint")
private let getQuotes = TaskID("fixture-en-get-quotes")
private let pickTiles = TaskID("fixture-en-pick-tiles")

/// The team sample: "Measure the hallway" (due today) is Alex's, "Get quotes" Sam's,
/// "Order paint" (due today) the user's, "Pick the tiles" nobody's.
private func makeTeamRepository(reminders: [Reminder] = []) -> FixtureRepository {
    let sample = Fixtures.teamSample(.english)
    return FixtureRepository(
        projects: sample.data.projects, tasks: sample.data.tasks, sections: sample.data.sections,
        labels: sample.data.labels, reminders: reminders, calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate }, team: sample.team)
}

/// Wait for the matching emission. The suite bounds each test, including stalled feeds,
/// without racing individual reads against a timer on a busy runner.
private func value<Element: Sendable>(
    of stream: AsyncStream<Element>, where predicate: @Sendable (Element) -> Bool
) async -> Element? {
    for await element in stream where predicate(element) { return element }
    return nil
}

/// The week ahead as each place outside the lists gets it: the Watch (`PhoneWatchLink`) and
/// the widgets (`AppExtensionLink`).
enum AheadFeed: String, CaseIterable, CustomTestStringConvertible {
    case watch
    case widgets

    func updates(of repository: any Repository) -> AsyncStream<TodayAhead> {
        switch self {
        case .watch: OthersTasksFilter.todayAhead(of: repository)
        case .widgets: SharedTodayFeed.updates(of: repository)
        }
    }

    var testDescription: String { rawValue }
}

/// Issue #334: the Watch, the Today widget, Spotlight and the reminder notifications leave
/// out the tasks assigned to someone else where the lists do (until "Show tasks assigned to
/// others").
@Suite("Others' tasks outside the lists (issue #334)", .timeLimit(.minutes(1)))
struct OthersTasksFilterTests {
    @Test("The rule: others' tasks hidden while the switch is off; nothing without a known account")
    func rule() {
        let me: UserID = "u-me"
        let now = Fixtures.referenceDate
        let theirs = TaskItem(id: "theirs", title: "Theirs", assigneeID: "u-alex", createdAt: now)
        let mine = TaskItem(id: "mine", title: "Mine", assigneeID: me, createdAt: now)
        let open = TaskItem(id: "open", title: "Open", createdAt: now)
        let off = OthersTasksFilter(team: Team(me: me), showsOthersTasks: false)
        #expect(off.hides(theirs) && !off.hides(mine) && !off.hides(open))
        #expect(off.visible([theirs, mine, open]).map(\.id) == ["mine", "open"])
        #expect(off.visible(TodayBuckets(overdue: [theirs], today: [mine])) == TodayBuckets(today: [mine]))
        #expect(!OthersTasksFilter(team: Team(me: me), showsOthersTasks: true).hides(theirs))
        #expect(!OthersTasksFilter(team: Team(me: nil), showsOthersTasks: false).hides(theirs))
        #expect(!OthersTasksFilter.none.hides(theirs))
        let summary = { (task: TaskItem) in TaskSummary(task, projectNames: [:])! }
        #expect(off.hides(summary(theirs)) && !off.hides(summary(mine)) && !off.hides(summary(open)))
        #expect(!OthersTasksFilter(team: Team(me: nil), showsOthersTasks: false).hides(summary(theirs)))
        let reminders = ReminderSnapshot(
            tasks: [theirs, mine],
            reminders: [
                timeReminder("r-theirs", task: "theirs", fireAt: now), timeReminder("r-mine", task: "mine", fireAt: now),
            ])
        let visible = off.visible(reminders)
        #expect(visible.tasks.map(\.id) == ["mine"] && visible.reminders.map(\.taskID) == ["mine"])
    }

    @Test("The Watch's Today and Completed feeds follow the switch")
    func watchFeeds() async throws {
        let repository = makeTeamRepository()
        let hidden = await value(of: OthersTasksFilter.today(of: repository)) {
            $0.all.contains { $0.id == orderPaint }
        }
        #expect(hidden?.all.contains { $0.id == measureHallway } == false)

        try await repository.setShowsOthersTasks(true)
        let shown = await value(of: OthersTasksFilter.today(of: repository)) {
            $0.all.contains { $0.id == measureHallway }
        }
        #expect(shown?.all.contains { $0.id == orderPaint } == true)

        // A task of Alex's completed today: listed only with the switch on.
        let measure = try #require(await repository.taskSnapshot(measureHallway))
        try await repository.perform(.complete(measure, at: Fixtures.referenceDate))
        let completed = await value(of: OthersTasksFilter.completedToday(of: repository)) {
            $0.contains { $0.id == measureHallway }
        }
        #expect(completed != nil)
        try await repository.setShowsOthersTasks(false)
        let withoutTheirs = await value(of: OthersTasksFilter.completedToday(of: repository)) { _ in true }
        #expect(withoutTheirs?.contains { $0.id == measureHallway } == false)
    }

    @Test(
        "The week the Watch and the widgets get follows the switch, and keeps how far it reaches",
        arguments: [AheadFeed.watch, .widgets])
    func aheadFeed(_ feed: AheadFeed) async throws {
        let repository = makeTeamRepository()
        let all = await value(of: repository.todayAhead(days: TodayAhead.sharedDays)) { _ in true }
        #expect(all?.tasks.contains { $0.id == measureHallway } == true)
        let hidden = await value(of: feed.updates(of: repository)) {
            $0.tasks.contains { $0.id == orderPaint }
        }
        #expect(hidden?.tasks.contains { $0.id == measureHallway } == false)
        #expect(hidden?.through != nil && hidden?.through == all?.through)
    }

    @Test("The Today widget's state leaves out others' tasks while the switch is off (audit G-1)")
    func widgetState() async throws {
        let repository = makeTeamRepository()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OthersTasksFilterTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        let publisher = SharedTodayPublisher(
            container: container, account: SharedAccount(id: "account-1"), calendar: Fixtures.referenceCalendar,
            timing: .immediate, now: { Fixtures.referenceDate }, onChange: {})
        // Every task the widget's state lists, today's and the next days'.
        func listed() throws -> [TaskID] {
            let state = try #require(container.readState())
            return state.today.items.map(\.id) + (state.today.ahead ?? []).flatMap { $0.items.map(\.id) }
        }

        // What the app feeds the publisher while the account is open (AppExtensionLink.follow).
        let hidden = try #require(await value(of: SharedTodayFeed.updates(of: repository)) {
            $0.tasks.contains { $0.id == orderPaint }
        })
        await publisher.todayChanged(hidden)
        let ids = try listed()
        #expect(ids.contains(orderPaint))
        #expect(!ids.contains(measureHallway), "The widget lists Alex's task among \(ids.count) items")

        // After a background sync the app writes the list as stored now (AppExtensionLink.publishNow).
        let current = try #require(await SharedTodayFeed.current(of: repository))
        #expect(!current.tasks.contains { $0.id == measureHallway })

        try await repository.setShowsOthersTasks(true)
        let shown = try #require(await value(of: SharedTodayFeed.updates(of: repository)) {
            $0.tasks.contains { $0.id == measureHallway }
        })
        await publisher.todayChanged(shown)
        #expect(try listed().contains(measureHallway), "With the switch on the widget lists it like the lists do")
    }

    @Test("The feed updates when the switch changes while it is followed, and ends with its query")
    func feedFollowsChanges() async throws {
        let repository = makeTeamRepository()
        let feed = OthersTasksFilter.today(of: repository)
        // Observe the initial emission before changing the preference. A fixed delay
        // can expire before a loaded runner schedules the first read.
        let initial = await value(of: feed) { _ in true }
        #expect(initial?.all.contains { $0.id == measureHallway } == false)
        try await repository.setShowsOthersTasks(true)
        let updated = await value(of: feed) { buckets in
            buckets.all.contains { $0.id == measureHallway }
        }
        #expect(updated?.all.contains { $0.id == measureHallway } == true)
    }

    @Test("Spotlight indexes others' tasks only while the switch is on")
    @MainActor
    func spotlight() async throws {
        let repository = makeTeamRepository()
        let hidden = await value(of: OpenTaskCatalog.snapshots(of: repository)) { !$0.tasks.isEmpty }
        let ids = Set(hidden?.tasks.map(\.id) ?? [])
        #expect(ids.contains(orderPaint) && ids.contains(pickTiles))
        #expect(!ids.contains(measureHallway) && !ids.contains(getQuotes))

        try await repository.setShowsOthersTasks(true)
        let shown = await value(of: OpenTaskCatalog.snapshots(of: repository)) { snapshot in
            snapshot.tasks.contains { $0.id == measureHallway }
        }
        #expect(shown?.tasks.contains { $0.id == getQuotes } == true)
    }

    @Test("Reminders of others' tasks are not scheduled while the switch is off")
    func reminders() async throws {
        let now = Fixtures.referenceDate
        let repository = makeTeamRepository(reminders: [
            timeReminder("r-theirs", task: measureHallway.rawValue, fireAt: now.adding(minutes: 5)),
            timeReminder("r-mine", task: orderPaint.rawValue, fireAt: now.adding(minutes: 6)),
        ])
        let source = RepositoryReminderSource(repository: repository)
        let hidden = try await source.reminderSnapshot()
        #expect(!hidden.tasks.contains { $0.id == measureHallway })
        #expect(ReminderSelection.select(hidden, now: now).map(\.reminderID) == ["r-mine"])

        try await repository.setShowsOthersTasks(true)
        let shown = try await source.reminderSnapshot()
        #expect(ReminderSelection.select(shown, now: now).map(\.reminderID) == ["r-theirs", "r-mine"])
    }
}
