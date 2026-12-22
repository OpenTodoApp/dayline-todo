import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing

/// The count on the app icon and Today in each workspace when the account's day starts
/// (issue #44): at midnight, and at a synced 04:00. The account comes from the fake server
/// into SQLite, with repeating tasks in both workspaces.
@Suite("Badge and Today at the account's day start", .timeLimit(.minutes(2)))
@MainActor
struct LiveBadgeDayBoundaryTests {
    private nonisolated static let calendar = Fixtures.referenceCalendar
    /// The day of ``Fixtures/referenceDate``, 11:00 in Berlin.
    private nonisolated static let wednesday = CalendarDay(year: 2026, month: 3, day: 11)
    private nonisolated static let thursday = CalendarDay(year: 2026, month: 3, day: 12)

    /// The account's day start.
    enum DayBegins: Int, CaseIterable, CustomTestStringConvertible, Sendable {
        /// Nothing synced.
        case midnight = 0
        /// `user_prefs.day_start` is `"04:00"`.
        case four = 4

        var testDescription: String { "0\(rawValue):00" }

        /// The first instant of the account's Thursday.
        var thursday: Date {
            LiveBadgeDayBoundaryTests.calendar.date(
                from: DateComponents(year: 2026, month: 3, day: 12, hour: rawValue))!
        }
    }

    /// What the app icon and Today in each workspace count.
    private struct Counts: Equatable {
        var icon: Int?
        var home: Int
        var work: Int
    }

    @Test(
        "The repository's own timer moves the icon and both workspaces on; the next occurrence waits for it",
        arguments: DayBegins.allCases)
    func dayStart(_ begins: DayBegins) async throws {
        let h = try await account(begins)
        let timer = HeldSleep(h.clock)
        // Without `dayChanges`: the timer the app uses, on the test's clock.
        let repository = LiveRepository(
            store: h.store, client: h.client, clock: timer.clock, calendar: Self.calendar,
            options: LiveRepository.Options(autoSync: false))
        #expect(await eventually { repository.dayStartMinutes == begins.rawValue * 60 })
        let badge = AppBadgeModel(store: InMemoryAppBadgePreferencesStore(), system: SilentBadge())
        badge.follow(repository)
        let (home, homeRun) = today(in: "home", of: repository, clock: h.clock)
        let (work, workRun) = today(in: "work", of: repository, clock: h.clock)
        defer {
            badge.follow(nil)
            homeRun.cancel()
            workRun.cancel()
        }
        func counts() -> Counts {
            Counts(icon: badge.shownCount, home: home.badgeCount, work: work.badgeCount)
        }

        #expect(await eventually { counts() == Counts(icon: 3, home: 1, work: 2) }, "\(counts())")
        // The icon waits on its own, both workspaces share one source: two sleeps, each
        // until a second after the day start.
        let wake = begins.thursday.addingTimeInterval(1)
        #expect(await eventually { timer.ends == [wake, wake] }, "\(timer.ends)")

        // The account's last second of Wednesday, with 04:00 long after midnight. The
        // completed series stands on Thursday from here on and does not count yet.
        h.clock.advance(by: begins.thursday.timeIntervalSince(h.clock.now) - 1)
        let series = try #require(try await h.task("work-series"))
        #expect(series.currentOccurrence == Self.wednesday)
        try await repository.perform(.complete(series, at: h.clock.now))
        #expect(try await h.task("work-series")?.due == .allDay(Self.thursday))
        #expect(await eventually { counts() == Counts(icon: 2, home: 1, work: 1) }, "\(counts())")

        // Only the timer from here on: a sync run would notice the new day as well.
        let syncs = h.server.syncCalls.count
        h.clock.advance(by: 2)
        #expect(await eventually { counts() == Counts(icon: 4, home: 2, work: 2) }, "\(counts())")
        #expect(home.buckets.overdue.map(\.id) == ["home-series"], "an open occurrence counts once, as overdue")
        #expect(home.buckets.today.map(\.id) == ["home-thursday"])
        #expect(work.buckets.overdue.map(\.id) == ["work-wednesday"])
        #expect(work.buckets.today.map(\.id) == ["work-series"])
        #expect(h.server.syncCalls.count == syncs)
    }

    @Test(
        "With the timer missed, the background refresh counts the new day from its first instant",
        arguments: DayBegins.allCases)
    func missedDayStart(_ begins: DayBegins) async throws {
        // The harness has no day timer, like an app that was suspended overnight.
        let h = try await account(begins)
        #expect(await eventually { h.repository.dayStartMinutes == begins.rawValue * 60 })
        let badge = AppBadgeModel(store: InMemoryAppBadgePreferencesStore(), system: SilentBadge())
        badge.follow(h.repository)
        defer { badge.follow(nil) }
        #expect(await eventually { badge.shownCount == 3 })

        h.clock.advance(by: begins.thursday.timeIntervalSince(h.clock.now) - 1)
        await badge.updateNow()
        #expect(badge.shownCount == 3)

        h.clock.advance(by: 1)
        await badge.updateNow()
        // Both open series once each and Wednesday's task, now overdue, and Thursday's.
        #expect(badge.shownCount == 4)
    }

    // MARK: - Support

    /// Two workspaces at 11:00 on Wednesday, as pulled from the server. Home, the default:
    /// a daily series on Wednesday and a task due on Thursday. Work: a task due on
    /// Wednesday and, in a project, a daily series on Wednesday.
    private func account(_ begins: DayBegins) async throws -> Harness {
        func task(_ id: TaskID, due: CalendarDay, project: ProjectID? = nil) -> TaskItem {
            TaskItem(
                id: id, title: "Synthetic \(id.rawValue)", due: .allDay(due), projectID: project,
                createdAt: Fixtures.referenceDate)
        }
        let h = try await Harness(.sqlite)
        let next = [Self.thursday, Self.thursday.adding(days: 1)]
        h.server.seedSeries(task("home-series", due: Self.wednesday), rule: "every day", next: next)
        h.server.seed(task("home-thursday", due: Self.thursday))
        h.server.write("project", "work-project", "name", .string("Synthetic project"), ts: 1)
        h.server.write("project", "work-project", "workspace_id", .string("work"), ts: 1)
        h.server.seedSeries(
            task("work-series", due: Self.wednesday, project: "work-project"), rule: "every day", next: next)
        h.server.seed(task("work-wednesday", due: Self.wednesday))
        h.server.write("task", "work-wednesday", "workspace_id", .string("work"), ts: 2)
        if begins == .four { h.server.write("user_prefs", "me", "day_start", .string("04:00"), ts: 1) }
        await h.repository.refresh()

        // The fake server lists no workspaces, so the directory is stored as an exchange would.
        let directory = try JSONEncoder().encode([
            Workspace(id: "home", name: "Home", isDefault: true), Workspace(id: "work", name: "Work"),
        ])
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        return h
    }

    /// Today as a window shows it with `workspace` chosen, already observing.
    private func today(
        in workspace: WorkspaceID, of repository: LiveRepository, clock: TestClock
    ) -> (TodayModel, Task<Void, Never>) {
        let choices = InMemoryWorkspaceChoiceStore(["account": workspace])
        let scoped = WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "account", store: choices))
        let today = TaskLists(repository: scoped, now: { clock.now }, calendar: Self.calendar).today
        return (today, Task { await today.run() })
    }

    /// Polls `predicate` until it holds, for at most 20 s (loaded CI Macs).
    private func eventually(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }
}

/// ``TestClock`` with sleeps that last until the test has moved the clock to their end.
private final class HeldSleep: Sendable {
    private let time: TestClock
    private let log = Mutex<[Date]>([])

    init(_ time: TestClock) { self.time = time }

    /// When each sleep begun so far ends.
    var ends: [Date] { log.withLock { $0 } }

    var clock: LiveRepositoryClock {
        LiveRepositoryClock(
            now: { self.time.now },
            sleep: { seconds in
                let end = self.time.now.addingTimeInterval(seconds)
                self.log.withLock { $0.append(end) }
                while self.time.now < end { try await Task.sleep(for: .milliseconds(2)) }
            })
    }
}

/// Takes the count and shows nothing; the tests read ``AppBadgeModel/shownCount``.
private struct SilentBadge: AppBadgeSystem {
    func setCount(_ count: Int) async {}
    func permission() async -> AppBadgePermission { .allowed }
    func requestPermission() async -> Bool { true }
}
