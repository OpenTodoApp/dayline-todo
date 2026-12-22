import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Plan Today's rules (issue #45): free time, the order of the suggestions and what is left
/// out. The reference time is Wednesday 11 March 2026, 11:00 in Berlin.
@Suite("Today planner")
struct TodayPlannerTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let hours = TodayPlanConstraints(from: WallTime(hour: 9), until: WallTime(hour: 18))

    private static func calendar(_ zone: String = "Europe/Berlin") throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private static func at(
        _ hour: Int, _ minute: Int = 0, on day: CalendarDay = today, zone: String = "Europe/Berlin"
    ) throws -> Date {
        try #require(day.instant(at: WallTime(hour: hour, minute: minute), in: calendar(zone)))
    }

    private static func planner(
        at now: Date, _ constraints: TodayPlanConstraints = hours, zone: String = "Europe/Berlin",
        dayStart: DayStart = .midnight
    ) throws -> TodayPlanner {
        TodayPlanner(now: now, calendar: try calendar(zone), dayStart: dayStart, constraints: constraints)
    }

    private static func task(
        _ id: String, due: Due? = nil, priority: Int = 4, deadline: CalendarDay? = nil, evening: Bool = false,
        position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, priority: priority, deadline: deadline, evening: evening,
            createdAt: Fixtures.referenceDate, position: position)
    }

    private static func buckets(_ tasks: [TaskItem], _ planner: TodayPlanner) -> TodayBuckets {
        TodayBucketing.buckets(for: tasks, now: planner.now, calendar: planner.calendar)
    }

    private static func free(_ plan: TodayPlan) throws -> [Range<Date>] {
        guard case let .known(intervals, _) = plan.freeTime else {
            Issue.record("Free time is unknown: \(plan.freeTime)")
            return []
        }
        return intervals
    }

    // MARK: - Free time

    @Test("Overlapping, nested and touching events merge, whatever their order")
    func overlap() throws {
        let planner = try Self.planner(at: Self.at(8))
        let busy = TodayPlanBusyTime(timed: [
            try Self.at(13)..<Self.at(14), try Self.at(10)..<Self.at(12), try Self.at(11)..<Self.at(13),
            try Self.at(10, 30)..<Self.at(11), try Self.at(7)..<Self.at(9, 10), try Self.at(17)..<Self.at(20),
        ])
        let plan = planner.plan(TodayBuckets(), calendar: .known(busy))
        #expect(try Self.free(plan) == [Self.at(9, 10)..<Self.at(10), Self.at(14)..<Self.at(17)])
        #expect(plan.freeTime.slot == (try Self.at(9, 10)..<Self.at(9, 40)))
        #expect(plan.freeDuration == TimeInterval((50 + 180) * 60))
    }

    @Test("The first interval that is long enough is suggested, on a five-minute mark")
    func slot() throws {
        var constraints = Self.hours
        constraints.taskMinutes = 60
        let planner = try Self.planner(at: Self.at(9, 2), constraints)
        let busy = TodayPlanBusyTime(timed: [
            try Self.at(9, 50)..<Self.at(11, 3), try Self.at(12, 5)..<Self.at(12, 30),
        ])
        let plan = planner.plan(TodayBuckets(), calendar: .known(busy))
        // 9:07–9:50 is too short; 11:03 becomes 11:05, exactly an hour before 12:05.
        #expect(plan.freeTime.slot == (try Self.at(11, 5)..<Self.at(12, 5)))
    }

    @Test("No free time: a full day, the hours over, or gaps that are too short")
    func noFreeTime() throws {
        let task = Self.task("late", due: .allDay(Self.today.adding(days: -1)))
        let full = try Self.planner(at: Self.at(11))
        let tasks = Self.buckets([task], full)
        let filled = full.plan(tasks, calendar: .known(TodayPlanBusyTime(timed: [try Self.at(8)..<Self.at(19)])))
        #expect(filled.freeTime == .known([], slot: nil))
        #expect(filled.freeDuration == 0)
        #expect(filled.choices.map(\.id) == ["late"], "The workload still says what comes first")

        let over = try Self.planner(at: Self.at(18)).plan(tasks, calendar: .known(TodayPlanBusyTime()))
        #expect(over.freeTime == .known([], slot: nil))

        let short = full.plan(
            tasks,
            calendar: .known(TodayPlanBusyTime(timed: [
                try Self.at(11)..<Self.at(12), try Self.at(12, 20)..<Self.at(18),
            ])))
        #expect(short.freeTime == .known([try Self.at(12)..<Self.at(12, 20)], slot: nil))
    }

    @Test("All-day events take no time unless the user says so")
    func allDay() throws {
        let day = CalendarDay(year: 2026, month: 3, day: 11)
        let calendar = try Self.calendar()
        let events = [
            CalendarEvent(
                id: "a", calendarID: "c", calendarTitle: "c", title: "Fair",
                time: .allDay(first: day.adding(days: -1), last: day.adding(days: 1))),
            CalendarEvent(
                id: "b", calendarID: "c", calendarTitle: "c", title: "Reminder",
                time: .timed(start: try Self.at(12), end: try Self.at(12))),
        ]
        let busy = TodayPlanBusyTime(CalendarEventGrouping.occurrences(of: events, on: day, calendar: calendar))
        #expect(busy == TodayPlanBusyTime(allDayCount: 1), "An event without length takes no time")

        let ignoring = try Self.planner(at: Self.at(8)).plan(TodayBuckets(), calendar: .known(busy))
        #expect(ignoring.hasAllDayEvents)
        #expect(try Self.free(ignoring) == [Self.at(9)..<Self.at(18)])

        var constraints = Self.hours
        constraints.allDayEventsAreBusy = true
        let counting = try Self.planner(at: Self.at(8), constraints)
        #expect(counting.plan(TodayBuckets(), calendar: .known(busy)).freeTime == .known([], slot: nil))
        #expect(try Self.free(counting.plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime()))).count == 1)
    }

    @Test("A timed event over the whole day leaves nothing")
    func timedEventOverTheDay() throws {
        let event = CalendarEvent(
            id: "a", calendarID: "c", calendarTitle: "c", title: "Trip",
            time: .timed(
                start: try Self.at(12, on: Self.today.adding(days: -1)),
                end: try Self.at(12, on: Self.today.adding(days: 1))))
        let occurrences = CalendarEventGrouping.occurrences(of: [event], on: Self.today, calendar: try Self.calendar())
        let plan = try Self.planner(at: Self.at(11))
            .plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime(occurrences)))
        #expect(plan.freeTime == .known([], slot: nil))
    }

    @Test("Hours follow the viewer's zone; an event keeps its instant")
    func timeZones() throws {
        // 09:00–10:00 in New York (summer time since 8 March) is 14:00–15:00 in Berlin.
        let event = try Self.at(9, zone: "America/New_York")..<Self.at(10, zone: "America/New_York")
        let berlin = try Self.planner(at: Self.at(13)).plan(
            TodayBuckets(), calendar: .known(TodayPlanBusyTime(timed: [event])))
        #expect(try Self.free(berlin) == [Self.at(13, 5)..<Self.at(14), Self.at(15)..<Self.at(18)])

        let newYork = try Self.planner(at: Self.at(8, zone: "America/New_York"), zone: "America/New_York").plan(
            TodayBuckets(), calendar: .known(TodayPlanBusyTime(timed: [event])))
        #expect(newYork.freeTime.slot?.lowerBound == event.upperBound)
    }

    @Test("Five-minute marks are the local clock's in a zone off the hour")
    func zoneOffTheHour() throws {
        let zone = "Asia/Kathmandu"
        let plan = try Self.planner(at: Self.at(10, 1, zone: zone), zone: zone)
            .plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.freeTime.slot?.lowerBound == (try Self.at(10, 10, zone: zone)))
    }

    @Test("A day with a clock change has its real length")
    func daylightSaving() throws {
        // 29 March 2026, Berlin: 02:00 becomes 03:00.
        let day = CalendarDay(year: 2026, month: 3, day: 29)
        let constraints = TodayPlanConstraints(from: WallTime(hour: 1), until: WallTime(hour: 5))
        let plan = try Self.planner(at: Self.at(0, on: day), constraints)
            .plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.freeDuration == TimeInterval(3 * 3_600))
    }

    @Test("In the repeated hour a time names its first occurrence, so the second one is skipped")
    func repeatedHour() throws {
        // 25 October 2026, Berlin: 03:00 becomes 02:00. 01:00 UTC is the second 02:00.
        let day = CalendarDay(year: 2026, month: 10, day: 25)
        let second = try Self.at(1, on: day).addingTimeInterval(2 * 3_600)
        let constraints = TodayPlanConstraints(from: WallTime(hour: 0), until: WallTime(hour: 5))
        let plan = try Self.planner(at: second, constraints)
            .plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.freeTime.slot?.lowerBound == (try Self.at(3, on: day)))
    }

    @Test("Hours: 00:00 ends at midnight, an end before the start is refused, the day start clips")
    func hours() throws {
        let evening = TodayPlanConstraints(from: WallTime(hour: 20), until: WallTime(hour: 0))
        let window = try Self.planner(at: Self.at(11), evening).window
        #expect(window == (try Self.at(20)..<Self.at(0, on: Self.today.adding(days: 1))))

        let reversed = TodayPlanConstraints(from: WallTime(hour: 18), until: WallTime(hour: 9))
        let plan = try Self.planner(at: Self.at(11), reversed)
            .plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.freeTime == .invalidHours)

        let early = TodayPlanConstraints(from: WallTime(hour: 2), until: WallTime(hour: 9))
        let clipped = try Self.planner(at: Self.at(5), early, dayStart: DayStart(minutes: 240)).window
        #expect(clipped?.lowerBound == (try Self.at(4)))

        // 02:00 on Thursday is still Wednesday: its hours are over.
        let night = try Self.planner(at: Self.at(2, on: Self.today.adding(days: 1)), dayStart: DayStart(minutes: 240))
        #expect(night.today == Self.today)
        #expect(night.plan(TodayBuckets(), calendar: .known(TodayPlanBusyTime())).freeTime == .known([], slot: nil))
    }

    // MARK: - Suggestions

    @Test("Deadlines come first, then overdue, then today; by priority, then the oldest; three at most")
    func order() throws {
        let planner = try Self.planner(at: Self.at(11))
        let tasks = [
            Self.task("today", due: .allDay(Self.today), priority: 1),
            Self.task("old", due: .allDay(Self.today.adding(days: -9)), priority: 3),
            Self.task("older", due: .allDay(Self.today.adding(days: -10)), priority: 3),
            Self.task("urgent", due: .allDay(Self.today.adding(days: -1)), priority: 1),
            Self.task("deadline", due: .allDay(Self.today.adding(days: 2)), deadline: Self.today),
        ]
        let plan = planner.plan(Self.buckets(tasks, planner), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.choices.map(\.id) == ["deadline", "urgent", "older"])
        #expect(
            plan.choices.map(\.reason) == [
                .deadlineToday, .overdue(since: Self.today.adding(days: -1)),
                .overdue(since: Self.today.adding(days: -10)),
            ])
        #expect(plan.workload.count == 5)
        #expect(plan.workload.duration == 5 * 30 * 60)

        let again = planner.plan(Self.buckets(tasks.reversed(), planner), calendar: .known(TodayPlanBusyTime()))
        #expect(again == plan, "The same input gives the same plan")
    }

    @Test("Tasks set for later today are busy time; a time that passed is suggested again")
    func plannedTasks() throws {
        let planner = try Self.planner(at: Self.at(11))
        let tasks = [
            Self.task("later", due: .floating(Self.today, hour: 12)),
            Self.task("running", due: .floating(Self.today, hour: 10, minute: 45)),
            Self.task("missed", due: .floating(Self.today, hour: 9)),
        ]
        let plan = planner.plan(Self.buckets(tasks, planner), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.choices.map(\.id) == ["missed"])
        #expect(plan.leftOut.timed == 2)
        #expect(plan.workload.duration == 30 * 60, "Their time is taken out of the free time already")
        #expect(try Self.free(plan) == [Self.at(11, 15)..<Self.at(12), Self.at(12, 30)..<Self.at(18)])
    }

    @Test("Repeating, evening and read-only tasks are left out and counted")
    func leftOut() throws {
        var repeating = Self.task("repeating", due: .allDay(Self.today))
        repeating.serverFacts = Fixtures.repeatingSeries(.english).task.serverFacts
        var shared = Self.task("shared", due: .allDay(Self.today))
        shared.projectID = "view-only"
        let tasks = [repeating, shared, Self.task("evening", due: .allDay(Self.today), evening: true)]
        let planner = TodayPlanner(
            now: try Self.at(11), calendar: try Self.calendar(), constraints: Self.hours,
            isReadOnly: { $0.projectID != nil })
        let plan = planner.plan(Self.buckets(tasks, planner), calendar: .known(TodayPlanBusyTime()))
        #expect(plan.choices.isEmpty)
        #expect(plan.leftOut == TodayPlan.LeftOut(evening: 1, repeating: 1, locked: 1))
        #expect(plan.workload.count == 3)
    }

    @Test(
        "Without calendars there is a workload and an order, but no time",
        arguments: [
            CalendarEventsStatus.off, .needsAccess(.denied), .needsAccess(.writeOnly), .needsAccess(.restricted),
            .needsAccess(.notDetermined), .noCalendars,
        ])
    func workloadOnly(_ status: CalendarEventsStatus) throws {
        let planner = try Self.planner(at: Self.at(11))
        let tasks = Self.buckets([Self.task("a", due: .allDay(Self.today))], planner)
        let plan = planner.plan(tasks, calendar: .unavailable(status))
        #expect(plan.freeTime == .unavailable(status))
        #expect(plan.freeTime.slot == nil && plan.freeDuration == nil)
        #expect(plan.workload.count == 1 && plan.choices.count == 1)
    }

    // MARK: - Limits

    @Test("Stored limits are read back; an unknown time per task becomes the default")
    func storedConstraints() throws {
        let constraints = TodayPlanConstraints(
            from: WallTime(hour: 7, minute: 30), until: WallTime(hour: 0), taskMinutes: 90, allDayEventsAreBusy: true)
        let data = try JSONEncoder().encode(constraints)
        #expect(try JSONDecoder().decode(TodayPlanConstraints.self, from: data) == constraints)
        let odd = Data(#"{"from":"09:00","until":"18:00","taskMinutes":0,"allDayEventsAreBusy":false}"#.utf8)
        #expect(try JSONDecoder().decode(TodayPlanConstraints.self, from: odd).taskMinutes == 30)
    }
}
