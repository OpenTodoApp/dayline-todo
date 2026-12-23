import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

@Suite("Upcoming schedule")
struct UpcomingScheduleTests {
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func task(_ id: String, on day: CalendarDay) -> TaskItem {
        TaskItem(id: TaskID(id), title: id, due: .allDay(day), createdAt: Fixtures.referenceDate, position: 0)
    }

    @Test("The seven days after today are always listed, free ones empty")
    func fixedDays() {
        let sections = UpcomingSchedule.sections(for: [], today: today)
        #expect(sections.map(\.day) == (1...7).map { today.adding(days: $0) })
        #expect(sections.allSatisfy { $0.tasks.isEmpty })
        #expect(UpcomingSchedule.fixedDays(after: today).first == today.adding(days: 1))
    }

    @Test("The week strip names a month only where the week crosses into it (U-1)")
    func monthStarts() {
        // 12 to 18 March: one month, no name in the strip.
        #expect(UpcomingStripDay.monthStarts(UpcomingSchedule.fixedDays(after: today)).isEmpty)
        // 28 March to 3 April: April begins on the 1st.
        let end = UpcomingSchedule.fixedDays(after: CalendarDay(year: 2026, month: 3, day: 27))
        #expect(UpcomingStripDay.monthStarts(end) == [CalendarDay(year: 2026, month: 4, day: 1)])
        // A strip that starts on the 1st: the subtitle names that month.
        let start = UpcomingSchedule.fixedDays(after: CalendarDay(year: 2026, month: 3, day: 31))
        #expect(UpcomingStripDay.monthStarts(start).isEmpty)
        // Into a new year.
        let year = UpcomingSchedule.fixedDays(after: CalendarDay(year: 2026, month: 12, day: 29))
        #expect(UpcomingStripDay.monthStarts(year) == [CalendarDay(year: 2027, month: 1, day: 1)])
    }

    @Test("Later days only when they have tasks; tasks keep their order")
    func laterDays() {
        let second = today.adding(days: 2)
        let later = today.adding(days: 12)
        let days = [
            UpcomingDay(day: second, tasks: [task("a", on: second), task("b", on: second)]),
            UpcomingDay(day: later, tasks: [task("c", on: later)]),
        ]
        let sections = UpcomingSchedule.sections(for: days, today: today)
        #expect(sections.count == 8)
        #expect(sections.last?.day == later)
        #expect(sections.first { $0.day == second }?.tasks.map(\.id) == ["a", "b"])
        #expect(sections.filter { !$0.tasks.isEmpty }.map(\.day) == [second, later])
    }

    @Test("Headings say Tomorrow, then weekday names for the week, then dates")
    func titles() {
        #expect(UpcomingSchedule.title(for: today.adding(days: 1), today: today) == .tomorrow)
        for offset in 2...7 {
            #expect(UpcomingSchedule.title(for: today.adding(days: offset), today: today) == .weekday)
        }
        #expect(UpcomingSchedule.title(for: today.adding(days: 8), today: today) == .date(showsYear: false))
        #expect(UpcomingSchedule.title(for: today, today: today) == .date(showsYear: false), "Around midnight")
    }

    @Test("A date heading names the year only when it differs from today's")
    func titleYear() {
        let lateDecember = CalendarDay(year: 2026, month: 12, day: 28)
        #expect(UpcomingSchedule.title(for: lateDecember.adding(days: 4), today: lateDecember) == .weekday)
        #expect(
            UpcomingSchedule.title(for: CalendarDay(year: 2027, month: 1, day: 12), today: lateDecember)
                == .date(showsYear: true))
        #expect(
            UpcomingSchedule.title(for: CalendarDay(year: 2026, month: 12, day: 31), today: CalendarDay(year: 2026, month: 12, day: 20))
                == .date(showsYear: false))
    }

    @Test("A later day with only calendar events gets its own section, in date order")
    func eventDays() {
        let later = today.adding(days: 12)
        let tasks = UpcomingSchedule.sections(
            for: [UpcomingDay(day: later, tasks: [task("c", on: later)])], today: today)
        let eventOnly = today.adding(days: 9)
        let sections = UpcomingSchedule.sections(
            tasks, addingEventDays: [today, today.adding(days: 2), eventOnly, later], today: today)
        // Day 9 is added between the fixed week and day 12; the fixed day and the day with
        // a task keep their sections, and today stays Today's.
        #expect(sections.map(\.day) == (1...7).map { today.adding(days: $0) } + [eventOnly, later])
        #expect(sections.first { $0.day == eventOnly }?.tasks.isEmpty == true)
        #expect(sections.first { $0.day == later }?.tasks.map(\.id) == ["c"])
        #expect(UpcomingSchedule.sections(tasks, addingEventDays: [], today: today) == tasks)
    }

    @Test("A day the repository lists is never dropped, even outside the range")
    func neverDropsTasks() {
        let days = [UpcomingDay(day: today, tasks: [task("late", on: today)])]
        let sections = UpcomingSchedule.sections(for: days, today: today)
        #expect(sections.first?.day == today)
        #expect(sections.first?.tasks.map(\.id) == ["late"])
        #expect(sections.count == 8)
    }
}

@Suite("Upcoming and badges")
@MainActor
struct UpcomingModelTests {
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    @Test("Upcoming lists the fixture days after today, the fixed week first")
    func sections() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(await eventually { upcoming.phase == .content })
        #expect(upcoming.today == today)

        let sections = upcoming.sections
        #expect(Array(sections.prefix(7)).map(\.day) == UpcomingSchedule.fixedDays(after: today))
        #expect(sections.dropFirst(7).map(\.day) == [today.adding(days: 10), today.adding(days: 14)])
        // The days and their order come from the model's `UpcomingGrouping` (through
        // the repository); this model adds only the free days of the fixed week. Since
        // WP-27b the fixtures include planning fields: a deadline-only task is listed
        // under its deadline day after the tasks due that day, a deferred task without
        // a project or due date under its start day, and a deferred task in a project
        // not at all.
        #expect(sections[0].tasks.map(\.id) == [T.prepareSlides.en])
        #expect(sections[1].tasks.map(\.id) == [T.bookTable.en, T.cancelMembership.en])
        #expect(sections[2].tasks.map(\.id) == [T.teamOffsite.en, T.dentist.en])
        #expect(sections[3].tasks.map(\.id) == [T.printPhotos.en], "Listed under its deadline day")
        #expect(sections[4].tasks.isEmpty, "A free day of the fixed week is listed empty")
        #expect(sections[5].tasks.map(\.id) == [T.newYorkReview.en, T.sortReceipts.en], "Due first, then by start day")
        // A day with only calendar events (issue #322) is added between days 10 and 14; the
        // week strip still counts tasks only.
        let strip = upcoming.stripDays
        let withEvents = upcoming.sections(addingEventDays: [today.adding(days: 3), today.adding(days: 12)])
        #expect(withEvents.dropFirst(7).map(\.day) == [10, 12, 14].map { today.adding(days: $0) })
        #expect(withEvents.first { $0.day == today.adding(days: 3) } == sections[2])
        #expect(upcoming.stripDays == strip)
        // Project names come from their own stream and may arrive after the tasks.
        let first = sections[0].tasks[0]
        #expect(await eventually { upcoming.projectName(for: first) == "Work" })
    }

    @Test("The week strip counts each fixed day's tasks")
    func strip() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        #expect(await eventually { lists.upcoming.phase == .content })
        let strip = lists.upcoming.stripDays
        #expect(strip.map(\.day) == UpcomingSchedule.fixedDays(after: today))
        // Counts what each listed day holds (see `sections()`): day 2 adds the
        // cancel-membership task due then, day 4 the deadline-only print-photos task,
        // day 6 the sort-receipts task listed on its start day (WP-27b fixtures), day 7
        // the morning run (WP-27c fixtures).
        #expect(strip.map(\.taskCount) == [1, 2, 2, 1, 0, 2, 2])
    }

    @Test("The selection defaults to tomorrow and forgets days that have passed")
    func selection() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(upcoming.effectiveSelection == today.adding(days: 1))
        upcoming.selectedDay = today.adding(days: 3)
        #expect(upcoming.effectiveSelection == today.adding(days: 3))
        upcoming.selectedDay = today
        #expect(upcoming.effectiveSelection == today.adding(days: 1))
    }

    @Test("The mark follows the first day on screen until a day is picked")
    func selectionFollowsScroll() async {
        let (lists, run) = makeLists(makeRepository())
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(upcoming.followsScroll)

        // Scrolling: the earliest heading on screen is the marked day.
        upcoming.visibleDaysChanged([today.adding(days: 3), today.adding(days: 2)])
        #expect(upcoming.effectiveSelection == today.adding(days: 2))
        upcoming.visibleDaysChanged([])
        #expect(upcoming.effectiveSelection == today.adding(days: 2), "No heading on screen keeps the mark")

        // Picking a day in the strip: the scroll to it (or a last day that can't
        // reach the top) doesn't move the mark.
        upcoming.select(today.adding(days: 7))
        #expect(!upcoming.followsScroll)
        upcoming.visibleDaysChanged([today.adding(days: 5), today.adding(days: 6), today.adding(days: 7)])
        #expect(upcoming.effectiveSelection == today.adding(days: 7))
        #expect(upcoming.title(for: upcoming.effectiveSelection) == .weekday)

        // Dragging the list hands the mark back to the scroll position.
        upcoming.userDidScroll()
        upcoming.visibleDaysChanged([today.adding(days: 6), today.adding(days: 7)])
        #expect(upcoming.effectiveSelection == today.adding(days: 6))

        // A later day with tasks (outside the strip) can be marked too; Quick Add
        // then captures on it.
        upcoming.visibleDaysChanged([today.adding(days: 10)])
        #expect(upcoming.effectiveSelection == today.adding(days: 10))
        #expect(upcoming.title(for: today.adding(days: 10)) == .date(showsYear: false))
    }

    @Test("Add task under a free day lands under that day")
    func addOnDay() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let upcoming = lists.upcoming
        #expect(await eventually { upcoming.phase == .content })
        let free = today.adding(days: 5)
        #expect(upcoming.sections.first { $0.day == free }?.tasks.isEmpty == true)

        upcoming.select(free)
        let quickAdd = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        quickAdd.present(in: .day(upcoming.effectiveSelection))
        quickAdd.title = "Water the balcony plants"
        #expect(await quickAdd.save())
        let id = quickAdd.lastSaved!.task.id
        #expect(await eventually { upcoming.sections.first { $0.day == free }?.tasks.map(\.id) == [id] })
        #expect(upcoming.stripDays.first { $0.day == free }?.taskCount == 1)
    }

    @Test("Completing from Upcoming removes the row and offers undo")
    func complete() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        try #require(await eventually { lists.upcoming.phase == .content })
        let slides = try #require(lists.upcoming.tasks.first { $0.id == T.prepareSlides.en })
        await lists.upcoming.toggleCompletion(of: slides)
        #expect(lists.undo.toast?.action == .completed(title: slides.title))
        #expect(await eventually { !lists.upcoming.tasks.contains { $0.id == slides.id } })
        await lists.undo.undo()
        #expect(await eventually { lists.upcoming.tasks.contains { $0.id == slides.id } })
    }

    @Test("Nothing upcoming is the empty state once synced")
    func empty() async {
        let repository = makeRepository(empty: true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.upcoming.hasLoaded && lists.status.status != nil })
        #expect(lists.upcoming.sections.count == 7)
        #expect(lists.upcoming.stripDays.allSatisfy { $0.taskCount == 0 })
    }

    @Test("Inbox and Today badges follow the open counts; other tabs have none")
    func badges() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        try #require(await eventually { lists.counts.counts != .zero && lists.today.phase == .content })
        #expect(lists.counts.badge(for: .inbox) == lists.counts.counts.inbox)
        #expect(lists.counts.badge(for: .today) == lists.today.tasks.count)
        #expect(lists.counts.badge(for: .upcoming) == 0)
        #expect(lists.counts.badge(for: .projects) == 0)
        #expect(lists.counts.badge(for: .search) == 0)

        let before = lists.counts.badge(for: .today)
        let plumber = try #require(lists.today.tasks.first { $0.id == T.callPlumber.en })
        await lists.today.toggleCompletion(of: plumber)
        #expect(await eventually { lists.counts.badge(for: .today) == before - 1 })
    }
}
