import Foundation
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The count on the app icon (issue #308): what it counts and when the model shows it.
@MainActor
@Suite("App badge")
struct AppBadgeTests {
    /// Berlin, 2026-03-11 02:30 local (01:30 UTC): before a day start of 04:00.
    private nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private nonisolated static let now = Date(timeIntervalSince1970: 1_773_192_600)
    private nonisolated static let created = Date(timeIntervalSince1970: 1_772_000_000)

    private nonisolated static func task(
        _ id: String, due: CalendarDay? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil,
        evening: Bool = false, completedAt: Date? = nil, deletedAt: Date? = nil, skipped: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due.map(Due.allDay), deadline: deadline, start: start, evening: evening,
            completedAt: completedAt, deletedAt: deletedAt, createdAt: created,
            serverFacts: TaskServerFacts(isSkipped: skipped))
    }

    private nonisolated static let march9 = CalendarDay(year: 2026, month: 3, day: 9)
    private nonisolated static let march10 = CalendarDay(year: 2026, month: 3, day: 10)
    private nonisolated static let march11 = CalendarDay(year: 2026, month: 3, day: 11)
    private nonisolated static let march12 = CalendarDay(year: 2026, month: 3, day: 12)

    /// Open: overdue (9th), due on the 10th, due on the 11th, deadline on the 11th, This
    /// Evening on the 11th, tomorrow (12th), no date. Not open: completed, deleted, a skipped
    /// occurrence record, all due on the 9th.
    private nonisolated static let tasks: [TaskItem] = [
        task("overdue", due: march9),
        task("due-10", due: march10),
        task("due-11", due: march11),
        task("deadline-11", deadline: march11),
        task("evening-11", due: march11, evening: true),
        task("due-12", due: march12),
        task("no-date"),
        task("completed", due: march9, completedAt: created),
        task("deleted", due: march9, deletedAt: created),
        task("skipped", due: march9, completedAt: created, skipped: true),
    ]

    // MARK: - What it counts

    @Test("Counts today's and overdue open tasks on the account's day")
    func countsOnTheAccountsDay() {
        // Midnight day start: it is the 11th. Overdue: the 9th and 10th; today: due, deadline
        // and This Evening on the 11th.
        #expect(AppBadgeCount.count(of: Self.tasks, now: Self.now, calendar: Self.calendar, dayStartMinutes: 0) == 5)
        // Day start 04:00: at 02:30 it is still the 10th. Overdue: the 9th; today: the 10th.
        #expect(
            AppBadgeCount.count(of: Self.tasks, now: Self.now, calendar: Self.calendar, dayStartMinutes: 240) == 2)
    }

    @Test("Completed, deleted and skipped tasks never count")
    func closedTasksNeverCount() {
        let closed = Self.tasks.filter { ["completed", "deleted", "skipped"].contains($0.id.rawValue) }
        #expect(closed.count == 3)
        #expect(AppBadgeCount.count(of: closed, now: Self.now, calendar: Self.calendar, dayStartMinutes: 0) == 0)
    }

    @Test("The badge is the Today count, overdue included")
    func todayCount() {
        #expect(AppBadgeCount.count(OpenTaskCounts(inbox: 4, today: 3, overdue: 2)) == 3)
        #expect(AppBadgeCount.count(.zero) == 0)
    }

    // MARK: - The model

    private func repository(dayStartMinutes: Int = 0) -> FixtureRepository {
        FixtureRepository(
            tasks: Self.tasks, calendar: Self.calendar, now: { Self.now }, dayStartMinutes: dayStartMinutes)
    }

    private func make(
        _ preferences: AppBadgePreferences = AppBadgePreferences(), permission: AppBadgePermission = .allowed,
        answer: Bool = true
    ) -> (AppBadgeModel, FakeBadgeSystem, InMemoryAppBadgePreferencesStore) {
        let system = FakeBadgeSystem(permission: permission, answer: answer)
        let store = InMemoryAppBadgePreferencesStore(preferences)
        return (AppBadgeModel(store: store, system: system), system, store)
    }

    @Test("On by default: the open account's count, updated after every change")
    func followsTheRepository() async throws {
        let (model, system, _) = make()
        #expect(model.preferences.showsCount)
        let repository = repository()
        model.follow(repository)
        #expect(await eventually { system.counts.last == 5 })

        // Completing a task, and undoing that, changes the count.
        let stored = try #require(Self.tasks.first { $0.id == "due-11" })
        let completion = try await repository.perform(.complete(stored, at: Self.now))
        #expect(await eventually { system.counts.last == 4 })
        _ = try await repository.undo(completion)
        #expect(await eventually { system.counts.last == 5 })
        #expect(model.shownCount == 5)
    }

    @Test("The account's day start applies")
    func dayStart() async {
        let (model, system, _) = make()
        model.follow(repository(dayStartMinutes: 240))
        #expect(await eventually { system.counts.last == 2 })
    }

    @Test("No account: no badge, also right after launch")
    func noAccount() async {
        let (model, system, _) = make()
        model.follow(nil)
        #expect(await eventually { system.counts == [0] })
        model.follow(repository())
        #expect(await eventually { system.counts.last == 5 })
        model.follow(nil)
        #expect(await eventually { system.counts.last == 0 })
    }

    /// Issue #81: at every start the server has not said yet whether an encrypted account is
    /// unlocked.
    @Test("Paused, the icon keeps its number until the account is known; turned off, it goes")
    func paused() async {
        let (model, system, _) = make()
        model.pause()
        await model.updateNow()
        #expect(await staysTrue { system.counts.isEmpty })
        model.follow(repository())
        #expect(await eventually { system.counts.last == 5 })

        model.pause()
        await model.updateNow()
        #expect(await staysTrue { system.counts.last == 5 })
        model.follow(nil)
        #expect(await eventually { system.counts.last == 0 })

        model.follow(repository())
        #expect(await eventually { system.counts.last == 5 })
        model.pause()
        await model.setShowsCount(false)
        #expect(await eventually { system.counts.last == 0 })
    }

    @Test("Off: no badge, and turning it off never asks")
    func off() async {
        let (model, system, store) = make(permission: .notAsked)
        model.follow(repository())
        #expect(await eventually { system.counts.last == 5 })
        await model.setShowsCount(false)
        #expect(await eventually { system.counts.last == 0 })
        #expect(!store.load().showsCount)
        #expect(system.permissionRequests == 0)
        // Nothing comes back while it is off.
        #expect(await staysTrue { system.counts.last == 0 })
    }

    @Test("Turning it on asks for the permission once, only when it was never asked")
    func onAsksOnce() async {
        let (model, system, _) = make(AppBadgePreferences(showsCount: false), permission: .notAsked)
        model.follow(repository())
        #expect(await eventually { system.counts == [0] })
        await model.setShowsCount(true)
        #expect(system.permissionRequests == 1)
        #expect(model.permission == .allowed)
        #expect(await eventually { system.counts.last == 5 })

        await model.setShowsCount(false)
        await model.setShowsCount(true)
        #expect(system.permissionRequests == 1)
    }

    @Test("Refused: the model says so and keeps the setting")
    func refused() async {
        let (model, system, store) = make(AppBadgePreferences(showsCount: false), permission: .notAsked, answer: false)
        await model.setShowsCount(true)
        #expect(system.permissionRequests == 1)
        #expect(model.permission == .denied)
        #expect(store.load().showsCount)
    }

    @Test("Tasks assigned to someone else count only while the switch shows them (issue #334)")
    func othersTasks() async throws {
        let (model, system, _) = make()
        var tasks = Self.tasks
        let theirs = try #require(tasks.firstIndex { $0.id == "due-11" })
        let mine = try #require(tasks.firstIndex { $0.id == "overdue" })
        tasks[theirs].assigneeID = "u-alex"
        tasks[mine].assigneeID = "u-me"
        let repository = FixtureRepository(tasks: tasks, calendar: Self.calendar, now: { Self.now })
        await repository.setTeam(Team(me: "u-me", memberships: [ProjectMembership(projectID: "shared", role: .editor)]))
        model.follow(repository)
        #expect(await eventually { system.counts.last == 4 })
        // With the switch on Today lists them, and the badge counts them (owner decision).
        try await repository.setShowsOthersTasks(true)
        #expect(await eventually { system.counts.last == 5 })
        await model.updateNow()
        #expect(system.counts.last == 5)
        // Off again: left out again.
        try await repository.setShowsOthersTasks(false)
        #expect(await eventually { system.counts.last == 4 })
        await model.updateNow()
        #expect(system.counts.last == 4)
        // Without a known account ID nothing is left out (upstream `assignedToSomeoneElse`).
        await repository.setTeam(Team(me: nil))
        #expect(await eventually { system.counts.last == 5 })
        let both = TodayBuckets(today: [tasks[theirs], tasks[mine]])
        let me = Team(me: "u-me")
        #expect(AppBadgeCount.count(both, filter: OthersTasksFilter(team: me, showsOthersTasks: false)) == 1)
        #expect(AppBadgeCount.count(both, filter: OthersTasksFilter(team: me, showsOthersTasks: true)) == 2)
    }

    @Test("The background refresh reads the count once")
    func updateNow() async {
        let (model, system, _) = make()
        let repository = repository()
        model.follow(repository)
        await model.updateNow()
        #expect(system.counts.last == 5)
    }

    @Test("Stored setting: on when nothing or an older value is stored")
    func storedSetting() throws {
        let defaults = try #require(UserDefaults(suiteName: "app-badge-tests-\(UUID().uuidString)"))
        let store = UserDefaultsAppBadgePreferencesStore(defaults: defaults)
        #expect(store.load() == AppBadgePreferences(showsCount: true))
        store.save(AppBadgePreferences(showsCount: false))
        #expect(store.load() == AppBadgePreferences(showsCount: false))
        let empty = try JSONDecoder().decode(AppBadgePreferences.self, from: Data("{}".utf8))
        #expect(empty.showsCount)
    }
}

/// The system's badge, in memory: every count it was given, and its permission.
final class FakeBadgeSystem: AppBadgeSystem {
    private struct State {
        var counts: [Int] = []
        var permission: AppBadgePermission
        var answer: Bool
        var permissionRequests = 0
    }

    private let state: Mutex<State>

    init(permission: AppBadgePermission = .allowed, answer: Bool = true) {
        state = Mutex(State(permission: permission, answer: answer))
    }

    var counts: [Int] { state.withLock { $0.counts } }
    var permissionRequests: Int { state.withLock { $0.permissionRequests } }

    func setCount(_ count: Int) async {
        state.withLock { $0.counts.append(count) }
    }

    func permission() async -> AppBadgePermission {
        state.withLock { $0.permission }
    }

    func requestPermission() async -> Bool {
        state.withLock { state in
            state.permissionRequests += 1
            state.permission = state.answer ? .allowed : .denied
            return state.answer
        }
    }
}
