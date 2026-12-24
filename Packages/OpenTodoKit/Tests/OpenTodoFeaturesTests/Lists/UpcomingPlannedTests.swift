import Foundation
import Observation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Issue #188: Upcoming's planned part (``UpcomingModel/planned``): the tasks planned by a
/// time sector and no date, under upstream's groups, with the account's week start, and
/// Do today with undo.
@Suite("Upcoming: planned by time sector", .timeLimit(.minutes(2)))
@MainActor
struct UpcomingPlannedTests {
    /// Wednesday 11 March 2026 (ISO week 11).
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(
        _ id: String, sector: String?, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil,
        project: ProjectID? = nil, position: Double
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, deadline: deadline, start: start,
            sector: sector.flatMap(TimeSector.init(wireValue:)), projectID: project, createdAt: Fixtures.referenceDate,
            position: position)
    }

    /// Lists on `tasks` at `now` in the reference calendar (Berlin).
    private func lists(
        _ tasks: [TaskItem], now: Date = Fixtures.referenceDate, weekStart: WeekStart = .system
    ) -> (TaskLists, FixtureRepository, Task<Void, Never>) {
        let repository = FixtureRepository(
            projects: [], tasks: tasks, calendar: Fixtures.referenceCalendar, now: { now }, weekStart: weekStart)
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        return (lists, repository, run)
    }

    /// `true` once `condition` holds: checked now and after each change of the models it reads.
    /// `false` only when the test is cancelled, by the suite's time limit if the change never
    /// comes.
    ///
    /// Unlike `eventually` it has no deadline of its own: wall time also passes while the main
    /// actor is busy with other tests and the models have no turn (CI, 2026-12-24).
    private func observed(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
        for await _ in Observations({ @MainActor in condition() }) where condition() { return true }
        return false
    }

    @Test("The sample: This week and This month; the carried-over task with a deadline stays on its deadline day")
    func sample() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let upcoming = lists.upcoming
        // Wait for both observations: the planned part and the dated days.
        #expect(await observed {
            !upcoming.planned.isEmpty && upcoming.sections.contains { $0.day == today.adding(days: 14) }
        })
        #expect(upcoming.planned.map(\.group) == [.thisWeek, .thisMonth])
        #expect(upcoming.planned.map { $0.tasks.map(\.id) } == [[T.clearGarage.en], [T.chooseWallpaper.en]])
        // Tax return: carried over (last quarter) and a deadline in fourteen days, so
        // Upcoming lists it on that day; one row per task on the screen.
        let deadlineDay = upcoming.sections.first { $0.day == today.adding(days: 14) }
        #expect(deadlineDay?.tasks.map(\.id).contains(T.taxReturn.en) == true)
        #expect(!upcoming.planned.flatMap(\.tasks).contains { $0.id == T.taxReturn.en })
        // Every planned row is one of the screen's tasks (scroll positions, the Mac's selection).
        let ids = upcoming.tasks.map(\.id)
        #expect(ids.contains(T.clearGarage.en) && ids.contains(T.chooseWallpaper.en))
        #expect(Set(ids).count == ids.count, "No task twice")
    }

    @Test("Only planned tasks: Upcoming is not empty, and every group is listed in order")
    func plannedOnly() async {
        let (lists, _, run) = lists([
            task("later", sector: "2027-Q1", position: 0),
            task("next-week", sector: "2026-W12", position: 1),
            task("carried", sector: "2026-W10", position: 2),
            task("next-month", sector: "2026-04", position: 3),
            task("this-quarter-week", sector: "2026-W13", position: 4),
            task("next-quarter", sector: "2026-Q2", position: 5),
            task("this-quarter", sector: "2026-Q1", position: 6),
            task("this-week", sector: "2026-W11", position: 7),
            task("this-month", sector: "2026-03", position: 8),
            task("next-quarter-month", sector: "2026-05", position: 9),
        ])
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(await observed { upcoming.phase == .content && upcoming.planned.count == 8 })
        #expect(upcoming.days.isEmpty)
        #expect(
            upcoming.planned.map(\.group) == [
                .carriedOver, .thisWeek, .nextWeek, .thisMonth, .nextMonth, .thisQuarter, .nextQuarter, .later,
            ])
        #expect(upcoming.planned.map { $0.tasks.map(\.id.rawValue) } == [
            ["carried"], ["this-week"], ["next-week"],
            // Week 13 (23 March) is in March.
            ["this-month", "this-quarter-week"],
            ["next-month"], ["this-quarter"], ["next-quarter", "next-quarter-month"], ["later"],
        ])
    }

    @Test("The account's week start moves This week: Sunday 15 March with Sunday weeks is week 12")
    func weekStart() async {
        // Sunday 15 March 2026, 11:00 in Berlin.
        let sunday = Fixtures.referenceDate.addingTimeInterval(4 * 86_400)
        let (lists, repository, run) = lists(
            [task("w11", sector: "2026-W11", position: 0), task("w12", sector: "2026-W12", position: 1)],
            now: sunday, weekStart: .monday)
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(await observed { upcoming.planned.map(\.group) == [.thisWeek, .nextWeek] })
        #expect(upcoming.firstWeekday == 2)

        await repository.setWeekStart(.sunday)
        #expect(await observed { upcoming.planned.map(\.group) == [.carriedOver, .thisWeek] })
        #expect(upcoming.weekStart == .sunday && upcoming.firstWeekday == 1)
        #expect(upcoming.planned.map { $0.tasks.map(\.id.rawValue) } == [["w11"], ["w12"]])
    }

    @Test("Someday and deferred tasks wait; a dated task with a sector is placed by its date")
    func waitingAndDated() async throws {
        let (lists, _, run) = lists([
            task("available", sector: "2026-W11", position: 0),
            task("someday", sector: "2026-W11", start: .someday, position: 1),
            // In a project: Upcoming does not list it on its start day (only a deferred
            // task without a project is), so it waits here.
            task("deferred", sector: "2026-W11", start: .date(today.adding(days: 2)), project: "p", position: 2),
            task("dated", sector: "2026-W11", due: .allDay(today.adding(days: 1)), position: 3),
        ])
        defer { run.cancel() }
        let upcoming = lists.upcoming
        // The planned part and the dated sections arrive from separate observations: wait
        // until both are in (on a loaded CI machine the sections came a moment later).
        try #require(await observed {
            upcoming.planned.count == 1 && upcoming.sections.first?.tasks.map(\.id.rawValue) == ["dated"]
        })
        let thisWeek = try #require(upcoming.planned.first)
        #expect(thisWeek.tasks.map(\.id.rawValue) == ["available"])
        #expect(thisWeek.waiting.map(\.id.rawValue) == ["someday", "deferred"])
        #expect(upcoming.sections.first?.tasks.map(\.id.rawValue) == ["dated"])
        #expect(upcoming.tasks.map(\.id.rawValue) == ["dated", "available", "someday", "deferred"])
    }

    @Test("The planned part is shown whether or not time sectors are on")
    func switchOff() async {
        let (lists, repository, run) = lists([task("t", sector: "2026-W11", position: 0)])
        defer { run.cancel() }
        var offers: Bool?
        for await value in repository.offersTimeSectors() {
            offers = value
            break
        }
        #expect(offers == false)
        #expect(await observed { lists.upcoming.planned.map(\.group) == [.thisWeek] })
    }

    @Test("Do today: due today, the sector cleared in the same change; Undo puts it back in its group")
    func doToday() async throws {
        let (lists, repository, run) = lists([
            task("garage", sector: "2026-W11", deadline: today.adding(days: -1), position: 0),
            task("other", sector: "2026-W12", position: 1),
        ])
        defer { run.cancel() }
        let upcoming = lists.upcoming
        try #require(await observed { upcoming.planned.map(\.group) == [.thisWeek, .nextWeek] })
        let garage = try #require(upcoming.planned.first?.tasks.first)

        #expect(await upcoming.doToday(garage))
        let done = try #require(await repository.taskSnapshot("garage"))
        #expect(done.due == .allDay(today))
        #expect(done.sector == nil)
        #expect(done.deadline == today.adding(days: -1), "The deadline stays")
        #expect(lists.undo.toast?.action == .dueChanged)
        #expect(await observed { upcoming.planned.map(\.group) == [.nextWeek] })

        await lists.undo.undo()
        #expect(await observed { upcoming.planned.map(\.group) == [.thisWeek, .nextWeek] })
        let restored = try #require(await repository.taskSnapshot("garage"))
        #expect(restored.due == nil && restored.sector?.wireValue == "2026-W11")
    }
}
