import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Every surface that names a day relative to today follows the account's day start
/// (`user_prefs.day_start`, issue #218) and, for Next Week, its week start: Upcoming's
/// today and week strip, the Completed list's day headings, the task detail's date rows
/// and editors, and the Mac Schedule menu. With 04:30, at 02:00 on Thursday it is still
/// Wednesday everywhere, as in the Today list.
@Suite("Lists: day start")
@MainActor
struct DayStartListsTests {
    /// Berlin, with a German week (Monday first).
    private var calendar: Calendar {
        var calendar = Fixtures.referenceCalendar
        calendar.locale = Locale(identifier: "de_DE")
        return calendar
    }

    /// `hour:minute` Berlin time on `day` March 2026 (Wednesday the 11th).
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute))!
    }

    private func day(_ day: Int) -> CalendarDay { CalendarDay(year: 2026, month: 3, day: day) }

    private func lists(
        _ tasks: [TaskItem], at now: Date, weekStart: WeekStart = .system, dayStart: Int = 270
    ) -> (FixtureRepository, TaskLists, Task<Void, Never>) {
        let repository = FixtureRepository(
            tasks: tasks, calendar: calendar, now: { now }, weekStart: weekStart, dayStartMinutes: dayStart)
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        return (repository, lists, Task { await lists.run() })
    }

    private func task(
        _ id: TaskID, due: Due? = nil, deadline: CalendarDay? = nil, completedAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", due: due, deadline: deadline, completedAt: completedAt,
            createdAt: date(1, 9))
    }

    // MARK: - Upcoming

    @Test("Upcoming at 02:00: today is Wednesday, the strip starts on Thursday, Thursday's task is Tomorrow")
    func upcoming() async {
        let thursday = task("thu", due: .allDay(day(12)))
        let (_, lists, run) = lists([thursday], at: date(12, 2))
        defer { run.cancel() }
        let model = lists.upcoming
        #expect(await eventually { model.hasLoaded })
        #expect(model.today == day(11))
        #expect(model.dayStartMinutes == 270)
        #expect(model.stripDays.map(\.day) == (12...18).map(day))
        #expect(model.stripDays.first?.taskCount == 1)
        #expect(model.sections.first?.day == day(12))
        #expect(model.title(for: day(12)) == .tomorrow)
        #expect(model.effectiveSelection == day(12))
    }

    @Test("Upcoming on the spring-forward night: at 05:00 summer time the 29th is today")
    func upcomingDaylightSaving() async {
        let (_, early, earlyRun) = lists([], at: date(29, 4, 15))
        defer { earlyRun.cancel() }
        #expect(await eventually { early.upcoming.hasLoaded })
        #expect(early.upcoming.today == day(28))

        let (_, late, lateRun) = lists([], at: date(29, 5))
        defer { lateRun.cancel() }
        #expect(await eventually { late.upcoming.hasLoaded })
        #expect(late.upcoming.today == day(29))
        #expect(late.upcoming.stripDays.first?.day == day(30))
    }

    @Test("Do Today from Upcoming at 02:00 puts the task in the Today list")
    func upcomingDoToday() async {
        let planned = TaskItem(
            id: "p", title: "Clear the garage", sector: TimeSector(wireValue: "2026-W11"), createdAt: date(1, 9))
        let (repository, lists, run) = lists([planned], at: date(12, 2))
        defer { run.cancel() }
        #expect(await eventually { lists.upcoming.hasLoaded })
        #expect(await lists.upcoming.doToday(planned))
        #expect(await repository.task("p")?.due == .allDay(day(11)))
        #expect(await eventually { lists.today.buckets.today.contains { $0.id == "p" } })
    }

    // MARK: - Completed

    @Test("Completed list at 02:00: last evening's and tonight's completions are under Today")
    func completed() async throws {
        let tasks = [
            task("evening", completedAt: date(11, 22)),
            task("night", completedAt: date(12, 1)),
            task("tuesday", completedAt: date(10, 18)),
            task("before-start", completedAt: date(11, 4)),
        ]
        let (_, lists, run) = lists(tasks, at: date(12, 2))
        defer { run.cancel() }
        let model = lists.completedModel()
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        try #require(await eventually { model.hasLoaded })
        #expect(model.today == day(11))
        let days = model.days
        try #require(days.map(\.day) == [day(11), day(10)])
        #expect(days.map { $0.tasks.map(\.id) } == [["night", "evening"], ["before-start", "tuesday"]])
        #expect(CompletedSchedule.title(for: days[0].day, today: model.today) == .today)
        #expect(CompletedSchedule.title(for: days[1].day, today: model.today) == .yesterday)
    }

    // MARK: - Task detail

    @Test("Task detail at 02:00: a deadline on Wednesday reads Today; the editors' Today is Wednesday")
    func taskDetail() async {
        let wednesday = task("w", deadline: day(11))
        let (_, lists, run) = lists([wednesday], at: date(12, 2))
        defer { run.cancel() }
        let model = lists.detailModel("w", initialTask: wednesday)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(model.today(in: calendar) == day(11))
        #expect(await eventually { model.rows(calendar: calendar)?.deadline != nil })
        let deadline = model.rows(calendar: calendar)?.deadline
        #expect(deadline?.relativeNameKey == "Today")
        #expect(deadline?.isPassed == false)
        let planner = model.whenPlanner(calendar: calendar)
        #expect(TaskDetailDeadlineChoice.today.day(in: planner) == day(11))
        #expect(TaskDetailDeadlineChoice.tomorrow.day(in: planner) == day(12))

        // Due today in This Evening, by the account's day.
        let evening = TaskItem(id: "e", title: "Call", due: .allDay(day(11)), evening: true, createdAt: date(1, 9))
        let rows = TaskDetailRows(
            task: evening, projectName: nil, sections: [], labels: [], places: [], reminders: [],
            today: model.today(in: calendar), calendar: calendar)
        #expect(rows.when == .thisEvening)
    }

    // MARK: - Mac Schedule menu

    @Test("Schedule options from the When planner: day start and the account's week start")
    func scheduleOptions() {
        // Monday 16 March, 02:00: still Sunday the 15th.
        let now = date(16, 2)
        #expect(ScheduleOption.today.day(now: now, calendar: calendar, dayStartMinutes: 270) == day(15))
        #expect(ScheduleOption.tomorrow.day(now: now, calendar: calendar, dayStartMinutes: 270) == day(16))
        #expect(
            ScheduleOption.nextWeek.day(now: now, calendar: calendar, weekStart: .monday, dayStartMinutes: 270)
                == day(16), "Next Week from Sunday is the coming Monday")
        #expect(ScheduleOption.nextWeek.day(now: now, calendar: calendar, weekStart: .monday) == day(23))
        // Wednesday 11 March with a Sunday or Saturday week start.
        let wednesday = date(11, 11)
        #expect(ScheduleOption.nextWeek.day(now: wednesday, calendar: calendar, weekStart: .sunday) == day(15))
        #expect(ScheduleOption.nextWeek.day(now: wednesday, calendar: calendar, weekStart: .saturday) == day(14))
        #expect(ScheduleOption.nextWeek.day(now: wednesday, calendar: calendar) == day(16), "System: Monday in Germany")
        #expect(ScheduleOption.noDate.day(now: wednesday, calendar: calendar) == nil)
    }

    @Test("Schedule menu: Next Week follows the account's week start, Today its day start")
    func scheduleFromMenu() async {
        let wednesday = task("w", due: .floating(day(20), hour: 9))
        let (repository, lists, run) = lists([wednesday], at: date(12, 2), weekStart: .sunday)
        defer { run.cancel() }

        #expect(await lists.schedule(wednesday, .nextWeek, calendar: calendar))
        #expect(await repository.task("w")?.due == .floating(day(15), hour: 9), "Sunday, the time kept")

        let moved = await repository.task("w")!
        #expect(await lists.schedule(moved, .today, calendar: calendar))
        #expect(await repository.task("w")?.due == .floating(day(11), hour: 9))
        #expect(await eventually { lists.today.buckets.today.contains { $0.id == "w" } })
    }
}
