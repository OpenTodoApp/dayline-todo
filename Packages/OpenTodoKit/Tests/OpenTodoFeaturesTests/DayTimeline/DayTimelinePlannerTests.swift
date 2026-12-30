import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The rules of today's timeline (issue #68, docs/timeline.md): what is drawn where, the free
/// time, and the changes made on it. The day is Wednesday 11 March 2026 in Berlin, unless a
/// test says otherwise.
@Suite("Day timeline")
struct DayTimelinePlannerTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private static func at(_ hour: Int, _ minute: Int = 0, on day: CalendarDay = today) throws -> Date {
        try #require(day.instant(at: WallTime(hour: hour, minute: minute), in: Fixtures.referenceCalendar))
    }

    private static func planner(at now: Date, dayStart: DayStart = .midnight) -> DayTimelinePlanner {
        DayTimelinePlanner(now: now, calendar: Fixtures.referenceCalendar, dayStart: dayStart)
    }

    private static func task(
        _ id: TaskID, due: Due? = nil, _ minutes: Int? = nil, project: ProjectID? = nil, deadline: CalendarDay? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, estimateMinutes: minutes, projectID: project,
            createdAt: Fixtures.referenceDate)
    }

    /// Due today at a time.
    private static func timed(
        _ id: TaskID, _ hour: Int, _ minute: Int = 0, lasting minutes: Int? = nil, project: ProjectID? = nil
    ) -> TaskItem {
        task(id, due: .floating(today, hour: hour, minute: minute), minutes, project: project)
    }

    private static func events(
        _ times: [(id: String, time: CalendarEventTime)], dayStart: DayStart = .midnight
    ) -> [CalendarEventOccurrence] {
        CalendarEventGrouping.occurrences(
            of: times.map {
                CalendarEvent(id: $0.id, calendarID: "work", calendarTitle: "Work", title: $0.id, time: $0.time)
            }, on: today, dayStart: dayStart, calendar: Fixtures.referenceCalendar)
    }

    /// The blocks as "id lane/lanes", in order.
    private static func lanes(_ timeline: DayTimeline) -> [String] {
        timeline.blocks.map { block in
            "\(block.task?.id.rawValue ?? "busy") \(block.lane)/\(block.laneCount)"
        }
    }

    // MARK: - The day

    @Test("Tasks and events with a time are on the hours, the rest are listed without one, and gaps lie between")
    func day() throws {
        let tasks = [
            Self.task("overdue", due: .floating(Self.today.adding(days: -1), hour: 17)),
            Self.task("all-day", due: .allDay(Self.today), 45),
            Self.timed("call", 13),
            Self.timed("meeting", 9, lasting: 60),
            Self.task("deadline", deadline: Self.today),
        ]
        let events = Self.events([
            ("review", .timed(start: try Self.at(14), end: try Self.at(15))),
            ("holiday", .allDay(first: Self.today, last: Self.today)),
        ])
        let day = try #require(try Self.planner(at: Self.at(11, 2)).timeline(tasks: tasks, events: events))

        #expect(day.day == Self.today)
        #expect(day.window == (try Self.at(0)..<Self.at(0, on: Self.today.adding(days: 1))))
        #expect(day.blocks.map(\.id) == [.task("meeting"), .task("call"), .event(events[1].id)])
        #expect(day.blocks.map(\.hasLength) == [true, false, true])
        #expect(
            day.blocks.map(\.time) == [
                try Self.at(9)..<Self.at(10), try Self.at(13)..<Self.at(13, 30), try Self.at(14)..<Self.at(15),
            ])
        #expect(day.untimed.map(\.id) == ["overdue", "all-day", "deadline"], "In Today's order")
        #expect(day.allDayEvents.map(\.event.id) == ["holiday"])
        // From the next five-minute mark on; an all-day event takes no time.
        #expect(
            day.gaps == [
                try Self.at(11, 5)..<Self.at(13), try Self.at(13, 30)..<Self.at(14),
                try Self.at(15)..<day.window.upperBound,
            ])
    }

    @Test("An empty day is one gap; near midnight there is none")
    func emptyDay() throws {
        let morning = try #require(try Self.planner(at: Self.at(11)).timeline(tasks: []))
        #expect(morning.blocks.isEmpty && morning.untimed.isEmpty)
        #expect(morning.gaps == [try Self.at(11)..<morning.window.upperBound])
        let late = try #require(try Self.planner(at: Self.at(23, 50)).timeline(tasks: []))
        #expect(late.gaps.isEmpty)
    }

    @Test("A time in another zone is shown at the local time")
    func zoned() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 02:00 on the 12th in Tokyo is 18:00 on the 11th in Berlin.
        let task = Self.task("call", due: .zoned(Self.today.adding(days: 1), hour: 2, timeZone: tokyo), 45)
        let day = try #require(try Self.planner(at: Self.at(11)).timeline(tasks: [task]))
        #expect(day.blocks.map(\.time) == [try Self.at(18)..<Self.at(18, 45)])
        #expect(day.untimed.isEmpty)
    }

    @Test("What overlaps is side by side, and a lane is used again once it is free")
    func overlapping() throws {
        let tasks = [
            Self.timed("a", 9, lasting: 120), Self.timed("b", 9, 30, lasting: 30), Self.timed("c", 10, lasting: 30),
            Self.timed("d", 11, lasting: 30),
        ]
        let day = try #require(try Self.planner(at: Self.at(8)).timeline(tasks: tasks))
        #expect(Self.lanes(day) == ["a 0/2", "b 1/2", "c 1/2", "d 0/1"])
        #expect(day.gaps == [try Self.at(8)..<Self.at(9), try Self.at(11, 30)..<day.window.upperBound])
    }

    @Test("At the same start the longer one comes first, and equals keep Today's order")
    func sameStart() throws {
        let tasks = [
            Self.timed("later", 10), Self.timed("b", 9), Self.timed("long", 9, lasting: 60), Self.timed("a", 9),
            Self.timed("c", 9, lasting: 30),
        ]
        let day = try #require(try Self.planner(at: Self.at(8)).timeline(tasks: tasks))
        #expect(Self.lanes(day) == ["long 0/4", "b 1/4", "a 2/4", "c 3/4", "later 0/1"])
    }

    @Test("A short task is drawn long enough to read, but only its own time is taken")
    func shortTask() throws {
        let tasks = [Self.timed("short", 12, lasting: 5), Self.timed("next", 12, 10)]
        let day = try #require(try Self.planner(at: Self.at(11)).timeline(tasks: tasks))
        #expect(day.blocks.map(\.shown) == [try Self.at(12)..<Self.at(12, 20), try Self.at(12, 10)..<Self.at(12, 40)])
        #expect(day.blocks[0].time == (try Self.at(12)..<Self.at(12, 5)))
        #expect(Self.lanes(day) == ["short 0/2", "next 1/2"])
        let one = try #require(try Self.planner(at: Self.at(11)).timeline(tasks: [tasks[0]]))
        #expect(one.gaps.last?.lowerBound == (try Self.at(12, 5)))
    }

    @Test("What reaches past the day is cut at its ends")
    func clipped() throws {
        let tasks = [Self.timed("week", 22, lasting: 10_080), Self.timed("late", 23, 50)]
        let events = Self.events([
            ("night", .timed(start: try Self.at(22, on: Self.today.adding(days: -1)), end: try Self.at(1, 30))),
            ("until-midnight", .timed(start: try Self.at(20, on: Self.today.adding(days: -1)), end: try Self.at(0))),
        ])
        let day = try #require(try Self.planner(at: Self.at(0)).timeline(tasks: tasks, events: events))
        let midnight = day.window.upperBound
        #expect(day.blocks.map(\.id) == [.event("night@\(Self.today)"), .task("week"), .task("late")])
        #expect(
            day.blocks.map(\.shown) == [
                try Self.at(0)..<Self.at(1, 30), try Self.at(22)..<midnight, try Self.at(23, 40)..<midnight,
            ])
        #expect(day.gaps == [try Self.at(1, 30)..<Self.at(22)])
    }

    @Test("An event without length takes no time; one that lasts the whole day takes all of it")
    func eventLengths() throws {
        let planner = Self.planner(at: try Self.at(11))
        let point = Self.events([("point", .timed(start: try Self.at(14), end: try Self.at(14)))])
        let withPoint = try #require(planner.timeline(tasks: [], events: point))
        #expect(withPoint.blocks.map(\.shown) == [try Self.at(14)..<Self.at(14, 20)])
        #expect(withPoint.gaps == [try Self.at(11)..<withPoint.window.upperBound])

        let trip = Self.events([
            (
                "trip",
                .timed(
                    start: try Self.at(12, on: Self.today.adding(days: -1)),
                    end: try Self.at(12, on: Self.today.adding(days: 1)))
            )
        ])
        let away = try #require(planner.timeline(tasks: [], events: trip))
        #expect(away.blocks.isEmpty && away.gaps.isEmpty)
        #expect(away.allDayEvents.map(\.event.id) == ["trip"])
    }

    @Test("An estimate the server would refuse counts as none", arguments: [-5, 0, 10_081])
    func malformedEstimate(minutes: Int) throws {
        let day = try #require(
            try Self.planner(at: Self.at(8)).timeline(tasks: [Self.timed("t", 9, lasting: minutes)]))
        #expect(day.blocks.map(\.time) == [try Self.at(9)..<Self.at(9, 30)])
        #expect(day.blocks.map(\.hasLength) == [false])
    }

    // MARK: - Day start and clock changes

    @Test("With a later day start the hours begin there, or at midnight when a task is earlier")
    func dayStart() throws {
        let four = DayStart(minutes: 4 * 60)
        let planner = Self.planner(at: try Self.at(5), dayStart: four)
        let day = try #require(planner.timeline(tasks: [Self.timed("t", 9)]))
        #expect(day.window.lowerBound == (try Self.at(4)))
        let early = try #require(planner.timeline(tasks: [Self.timed("t", 2)]))
        #expect(early.window.lowerBound == (try Self.at(0)))
        #expect(early.blocks.map(\.time.lowerBound) == [try Self.at(2)])

        // At 02:00 the account's day is still the 11th, and its last hour is over.
        let night = Self.planner(at: try Self.at(2, on: Self.today.adding(days: 1)), dayStart: four)
        let ending = try #require(night.timeline(tasks: [Self.timed("t", 9)]))
        #expect(ending.day == Self.today && ending.gaps.isEmpty)
        #expect(ending.blocks.map(\.id) == [.task("t")])
        #expect(night.start(near: night.now, in: ending) == (try Self.at(23, 45)))
    }

    @Test("On the day the clocks go forward the day has 23 hours, and the skipped hour is no start")
    func springForward() throws {
        let sunday = CalendarDay(year: 2026, month: 3, day: 29)
        let planner = Self.planner(at: try Self.at(0, 30, on: sunday))
        let task = Self.task("t", due: .floating(sunday, hour: 9), 60)
        let day = try #require(planner.timeline(tasks: [task]))
        #expect(day.window.upperBound.timeIntervalSince(day.window.lowerBound) == 23 * 3_600)
        #expect(day.blocks.map(\.time) == [try Self.at(9, on: sunday)..<Self.at(10, on: sunday)])
        let three = try Self.at(3, on: sunday)
        #expect(planner.start(near: three.addingTimeInterval(-300), in: day) == three)
        #expect(
            planner.start(steppedFrom: three, later: false, in: day.window) == (try Self.at(1, 45, on: sunday)))
        let move = try #require(planner.command(for: DayTimelineEdit(start: .at(three)), of: task))
        #expect(try move.apply(to: task, at: planner.now).due == .floating(sunday, hour: 3))
    }

    @Test("On the day the clocks go back a move never lands in the second of the two hours")
    func autumnBack() throws {
        let sunday = CalendarDay(year: 2026, month: 10, day: 25)
        let planner = Self.planner(at: try Self.at(0, 30, on: sunday))
        let day = try #require(planner.timeline(tasks: []))
        #expect(day.window.upperBound.timeIntervalSince(day.window.lowerBound) == 25 * 3_600)
        let first = try Self.at(2, 45, on: sunday)
        let three = try Self.at(3, on: sunday)
        #expect(three.timeIntervalSince(first) == 75 * 60)
        #expect(planner.start(steppedFrom: first, later: true, in: day.window) == three)
        #expect(planner.start(steppedFrom: three, later: false, in: day.window) == first)
        #expect(planner.start(near: first.addingTimeInterval(45 * 60), in: day) == three)
    }

    // MARK: - Moving and resizing

    @Test("A move snaps to the start of free time, else to the quarter hour, and stays on the day")
    func snapping() throws {
        let planner = Self.planner(at: try Self.at(8))
        let day = try #require(planner.timeline(tasks: [Self.timed("t", 9, lasting: 50)]))
        let starts: [(near: Date, start: Date)] = [
            (try Self.at(9, 55), try Self.at(9, 50)), (try Self.at(9, 43), try Self.at(9, 50)),
            (try Self.at(9, 41), try Self.at(9, 45)), (try Self.at(16, 7), try Self.at(16)),
            (try Self.at(16, 8), try Self.at(16, 15)),
            (day.window.lowerBound.addingTimeInterval(-3_600), day.window.lowerBound),
            (day.window.upperBound.addingTimeInterval(3_600), try Self.at(23, 45)),
        ]
        for (near, start) in starts {
            #expect(planner.start(near: near, in: day) == start)
        }
    }

    @Test("A step goes to the next quarter hour and ends with the day")
    func stepping() throws {
        let planner = Self.planner(at: try Self.at(8))
        let window = try #require(planner.timeline(tasks: [])).window
        func step(_ hour: Int, _ minute: Int, later: Bool) throws -> Date? {
            planner.start(steppedFrom: try Self.at(hour, minute), later: later, in: window)
        }
        #expect(try step(9, 0, later: true) == Self.at(9, 15))
        #expect(try step(9, 0, later: false) == Self.at(8, 45))
        #expect(try step(9, 7, later: true) == Self.at(9, 15))
        #expect(try step(9, 7, later: false) == Self.at(9))
        #expect(try step(0, 0, later: false) == nil)
        #expect(try step(23, 45, later: true) == nil)
    }

    @Test("Pulling the end snaps to what comes next, else to the quarter hour, from 15 minutes up")
    func resizing() throws {
        let planner = Self.planner(at: try Self.at(8))
        let day = try #require(
            planner.timeline(tasks: [Self.timed("t", 9, lasting: 30), Self.timed("next", 10, 20)]))
        let start = try Self.at(9)
        #expect(planner.minutes(from: start, to: try Self.at(10, 16), in: day) == 80)
        #expect(planner.minutes(from: start, to: try Self.at(10, 2), in: day) == 60)
        #expect(planner.minutes(from: start, to: try Self.at(8, 30), in: day) == 15)
        #expect(planner.minutes(from: start, to: day.window.upperBound.addingTimeInterval(3_600), in: day) == 15 * 60)
    }

    @Test("A length step keeps to quarter hours and to what the server takes")
    func lengthSteps() {
        let steps: [(from: Int?, longer: Int?, shorter: Int?)] = [
            (nil, 45, 15), (15, 30, nil), (10, 15, nil), (20, 30, 15), (10_065, 10_080, 10_050), (10_080, nil, 10_065),
        ]
        for step in steps {
            #expect(DayTimelinePlanner.minutes(steppedFrom: step.from, longer: true) == step.longer)
            #expect(DayTimelinePlanner.minutes(steppedFrom: step.from, longer: false) == step.shorter)
        }
    }

    // MARK: - Commands

    private static func changes(_ edit: DayTimelineEdit, of task: TaskItem) throws -> TaskChanges? {
        guard case let .update(_, _, changes)? = planner(at: try at(8)).command(for: edit, of: task) else { return nil }
        return changes
    }

    @Test("A move writes the due date alone, a resize the estimate alone, and both are one change")
    func commands() throws {
        var task = Self.timed("t", 9, lasting: 45, project: "home")
        task.deadline = Self.today.adding(days: 2)
        task.evening = true
        task.priority = 1
        let moved = FieldChange<Due?>(old: task.due, new: .floating(Self.today, hour: 14, minute: 15))
        let resized = FieldChange<Int?>(old: 45, new: 90)
        let start = DayTimelineEdit.Start.at(try Self.at(14, 15))
        #expect(try Self.changes(DayTimelineEdit(start: start), of: task) == TaskChanges(due: moved))
        #expect(
            try Self.changes(DayTimelineEdit(length: .minutes(90)), of: task) == TaskChanges(estimateMinutes: resized))
        #expect(
            try Self.changes(DayTimelineEdit(start: start, length: .minutes(90)), of: task)
                == TaskChanges(due: moved, estimateMinutes: resized))
        #expect(
            try Self.changes(DayTimelineEdit(length: .minutes(nil)), of: task)
                == TaskChanges(estimateMinutes: FieldChange(old: 45, new: nil)))
        #expect(
            try Self.changes(DayTimelineEdit(start: .untimed), of: task)
                == TaskChanges(due: FieldChange(old: task.due, new: .allDay(Self.today))))
    }

    @Test("An edit that changes nothing is no command")
    func nothingToDo() throws {
        let timed = Self.timed("t", 9, lasting: 45)
        let allDay = Self.task("t", due: .allDay(Self.today))
        #expect(try Self.changes(DayTimelineEdit(), of: timed) == nil)
        #expect(try Self.changes(DayTimelineEdit(start: .at(Self.at(9)), length: .minutes(45)), of: timed) == nil)
        #expect(try Self.changes(DayTimelineEdit(start: .untimed), of: allDay) == nil)
    }

    @Test("A task with a time in another zone keeps its zone when it moves")
    func zonedMove() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let task = Self.task("call", due: .zoned(Self.today.adding(days: 1), hour: 2, timeZone: tokyo))
        let changes = try Self.changes(DayTimelineEdit(start: .at(Self.at(19, 30))), of: task)
        #expect(
            changes
                == TaskChanges(
                    due: FieldChange(
                        old: task.due,
                        new: .zoned(Self.today.adding(days: 1), hour: 3, minute: 30, timeZone: tokyo))))
    }

    @Test("A time given to an overdue or an undated task makes it due today; the deadline stays")
    func untimedMove() throws {
        let nine = Due.floating(Self.today, hour: 9)
        for due in [nil, .allDay(Self.today), .floating(Self.today.adding(days: -1), hour: 17)] as [Due?] {
            let task = Self.task("t", due: due, deadline: Self.today)
            #expect(
                try Self.changes(DayTimelineEdit(start: .at(Self.at(9))), of: task)
                    == TaskChanges(due: FieldChange(old: due, new: nine)))
        }
    }

    // MARK: - Projects

    @Test("A project filter names only its tasks; the others stay busy time without a title")
    func filter() throws {
        let tasks = [
            Self.timed("home", 9, project: "home"), Self.timed("work", 13, project: "work"), Self.timed("none", 15),
            Self.task("home-any", due: .allDay(Self.today), project: "home"),
            Self.task("work-any", due: .allDay(Self.today), project: "work"),
        ]
        let planner = Self.planner(at: try Self.at(8))
        let all = try #require(planner.timeline(tasks: tasks))
        let home = try #require(planner.timeline(tasks: tasks, filter: .project("home")))
        #expect(home.blocks.map(\.content) == [.task(tasks[0]), .hiddenTask, .hiddenTask])
        #expect(home.untimed.map(\.id) == ["home-any"] && home.hiddenUntimedCount == 1)
        #expect(home.gaps == all.gaps, "Free time counts every task")
        #expect(home.projectIDs == ["home", "work"] && home.hasTasksWithoutProject)

        let none = try #require(planner.timeline(tasks: tasks, filter: .noProject))
        #expect(none.blocks.compactMap(\.task?.id) == ["none"])
        #expect(none.untimed.isEmpty && none.hiddenUntimedCount == 2)
        #expect(all.hiddenUntimedCount == 0 && all.blocks.allSatisfy { $0.task != nil })
    }
}
