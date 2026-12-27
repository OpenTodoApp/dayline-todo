import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The task detail's suggestion for a date or time typed into the title (issue #350):
/// offered for newly typed words only, applied on a tap as one undoable When change,
/// and the title is never changed. English sample data at the reference date
/// (Wednesday 11 March 2026, 11:00 in Berlin).
@Suite("Task detail: When suggestion from the title")
@MainActor
struct TitleWhenSuggestionTests {
    let repository = makeDetailRepository()
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    init() async { await rushIsOver() }

    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    private var planner: WhenPlanner {
        WhenPlanner(now: Fixtures.referenceDate, calendar: calendar)
    }

    // MARK: What a tap would set

    @Test("A day, a day with a time, and a time alone")
    func resolution() throws {
        let plain = TaskItem(id: "t", title: "Call Anna", createdAt: .distantPast)
        let friday = today.adding(days: 2)

        let day = try #require(TitleWhenSuggestion(title: "Call Anna Friday", task: plain, planner: planner))
        #expect(day.due == .allDay(friday))
        #expect(day.words == ["Friday"])
        #expect(day.choice == .date(friday))
        #expect(day.time == .keep)

        let both = try #require(TitleWhenSuggestion(title: "Anna anrufen Freitag 14 Uhr", task: plain, planner: planner))
        #expect(both.due == .floating(friday, hour: 14))
        #expect(both.words == ["Freitag", "14 Uhr"])

        // A time alone: its next occurrence, here later today.
        let time = try #require(TitleWhenSuggestion(title: "Call Anna 3pm", task: plain, planner: planner))
        #expect(time.due == .floating(today, hour: 15))
    }

    @Test("A part of the day beside a clock time: the clock time counts, a contradiction suggests nothing (issue #42)")
    func partOfDayWithClockTime() throws {
        var task = TaskItem(id: "t", title: "Call Anna", createdAt: .distantPast)
        let tomorrow = Due.floating(today.adding(days: 1), hour: 8)
        for (title, words) in [
            ("Dentist tomorrow morning at 8", ["tomorrow", " morning", "at 8"]),
            ("Zahnarzt morgen früh um 8", ["morgen", " früh", "um 8"]),
        ] {
            let found = try #require(TitleWhenSuggestion(title: title, task: task, planner: planner), "\(title)")
            #expect(found.due == tomorrow && found.words == words)
        }
        for title in ["Dentist tomorrow morning at 8pm", "Zahnarzt morgen früh um 20 Uhr"] {
            #expect(TitleWhenSuggestion(title: title, task: task, planner: planner) == nil, "\(title)")
        }

        // No day is named: the task keeps its coming day.
        task.due = .allDay(today.adding(days: 5))
        let time = try #require(TitleWhenSuggestion(title: "Zahnarzt um 8 Uhr morgens", task: task, planner: planner))
        #expect(time.due == .floating(today.adding(days: 5), hour: 8))
    }

    @Test("A day keeps the task's time; a time alone keeps the task's coming day")
    func existingDue() throws {
        var timed = TaskItem(id: "t", title: "Call Anna", createdAt: .distantPast)
        timed.due = .floating(today.adding(days: 5), hour: 9, minute: 30)

        let day = try #require(TitleWhenSuggestion(title: "Call Anna tomorrow", task: timed, planner: planner))
        #expect(day.due == .floating(today.adding(days: 1), hour: 9, minute: 30))

        let time = try #require(TitleWhenSuggestion(title: "Call Anna 15:00", task: timed, planner: planner))
        #expect(time.due == .floating(today.adding(days: 5), hour: 15))

        // An overdue task's day has passed: the time's next occurrence.
        var overdue = timed
        overdue.due = .allDay(today.adding(days: -3))
        let next = try #require(TitleWhenSuggestion(title: "Call Anna 15:00", task: overdue, planner: planner))
        #expect(next.due == .floating(today, hour: 15))
    }

    @Test("Nothing to suggest: no date, a completed task, or the plan the task already has")
    func nothing() {
        var task = TaskItem(id: "t", title: "Call Anna", createdAt: .distantPast)
        #expect(TitleWhenSuggestion(title: "Call Anna", task: task, planner: planner) == nil)
        #expect(TitleWhenSuggestion(title: "Water plants every Monday", task: task, planner: planner) == nil)

        task.due = .allDay(today.adding(days: 1))
        #expect(TitleWhenSuggestion(title: "Call Anna tomorrow", task: task, planner: planner) == nil)
        #expect(TitleWhenSuggestion(title: "Call Anna Friday", task: task, planner: planner) != nil)

        task.due = nil
        task.completedAt = Fixtures.referenceDate
        #expect(TitleWhenSuggestion(title: "Call Anna Friday", task: task, planner: planner) == nil)
    }

    // MARK: In the detail

    @Test("Typing a date offers it; a tap sets When, keeps the title, and undo restores the plan")
    func applies() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.whenSuggestion(calendar: calendar) == nil, "Nothing typed yet")

        let stored = try #require(detail.task?.title)
        detail.titleDraft = stored + " Friday 14:00"
        let suggestion = try #require(detail.whenSuggestion(calendar: calendar))
        let due = Due.floating(today.adding(days: 2), hour: 14)
        #expect(suggestion.due == due)
        #expect(await repository.task(T.buyMilk.en)?.due == nil, "Nothing is set before the tap")

        await detail.applyWhenSuggestion(calendar: calendar)
        #expect(await repository.task(T.buyMilk.en)?.due == due)
        #expect(await repository.task(T.buyMilk.en)?.title == stored + " Friday 14:00", "The title stays as typed")
        #expect(lists.undo.toast?.action == .scheduled(.date(today.adding(days: 2))))
        #expect(await eventually { detail.task?.due == due })
        #expect(detail.whenSuggestion(calendar: calendar) == nil, "Applied: not offered again")

        await lists.undo.undo()
        #expect(await eventually { detail.task?.due == nil })
        #expect(await repository.task(T.buyMilk.en)?.title == stored + " Friday 14:00", "Undo is the When change only")
        #expect(detail.whenSuggestion(calendar: calendar) == nil, "Not offered again after undo")

        // Other words are a new suggestion.
        detail.titleDraft = stored + " tomorrow"
        #expect(detail.whenSuggestion(calendar: calendar)?.due == .allDay(today.adding(days: 1)))
    }

    @Test("A date the title already had when the detail opened is not suggested")
    func openedWithADate() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (first, firstRun) = open(.buyMilk, lists: lists)
        #expect(await eventually { first.phase == .loaded })
        first.titleDraft = "Buy milk Friday"
        await first.commitTitle()
        #expect(first.whenSuggestion(calendar: calendar) != nil, "Typed in this visit")
        firstRun.cancel()

        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && detail.titleDraft == "Buy milk Friday" })
        #expect(detail.whenSuggestion(calendar: calendar) == nil)
        detail.titleDraft = "Buy oat milk Friday"
        #expect(detail.whenSuggestion(calendar: calendar) == nil, "The same words, edited around")
        detail.titleDraft = "Buy oat milk Saturday"
        #expect(detail.whenSuggestion(calendar: calendar)?.due == .allDay(today.adding(days: 3)))
    }

    @Test("Dismissing hides the suggestion until the title names something else")
    func dismisses() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        detail.titleDraft = "Buy milk tomorrow"
        #expect(detail.whenSuggestion(calendar: calendar) != nil)
        detail.dismissWhenSuggestion(calendar: calendar)
        #expect(detail.whenSuggestion(calendar: calendar) == nil)
        #expect(await repository.task(T.buyMilk.en)?.due == nil)
        detail.titleDraft = "Buy milk tomorrow 9:00"
        #expect(detail.whenSuggestion(calendar: calendar)?.due == .floating(today.adding(days: 1), hour: 9))
    }
}
