import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The Repeat row of the task detail (issue #312), on iPhone and Mac: a preset or a custom
/// rule saves at once and is undoable; an undated task gets the rule's first date; Stop
/// Repeating keeps the date. English sample data at the reference date (Wednesday 11 March
/// 2026).
@Suite("Task detail: Repeat")
@MainActor
struct TaskDetailRepeatTests {
    init() async { await rushIsOver() }

    let repository = makeDetailRepository()
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    @Test("A rule on an undated task: the first matching day from today on, one undo step")
    func undated() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.repeatChoices(calendar: calendar)?.stored == nil)
        #expect(detail.repeatChoices(calendar: calendar)?.choices[2].rule.canonical == "every wednesday")

        await detail.setRepeat(RepeatRule.parse("every friday"), calendar: calendar)
        let stored = await repository.task(T.buyMilk.en)
        #expect(stored?.serverFacts.recurrence == "every friday")
        #expect(stored?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 13)))
        #expect(lists.undo.toast?.action == .repeatChanged)
        #expect(await eventually { detail.repeatChoices(calendar: calendar)?.stored == "every friday" })

        await lists.undo.undo()
        #expect(await eventually { detail.task?.serverFacts.recurrence == nil })
        let undone = await repository.task(T.buyMilk.en)
        #expect(undone?.serverFacts.recurrence == nil)
        #expect(undone?.due == nil)
    }

    @Test("A preset on a dated task keeps the date; Stop Repeating keeps it too")
    func dated() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.standUpNotes, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let due = try #require(detail.task?.due)
        let choices = try #require(detail.repeatChoices(calendar: calendar))
        let weekly = try #require(choices.choices.first { $0.preset == .weekly })

        await detail.setRepeat(weekly.rule, calendar: calendar)
        #expect(await repository.task(T.standUpNotes.en)?.serverFacts.recurrence == weekly.rule.canonical)
        #expect(await repository.task(T.standUpNotes.en)?.due == due)
        #expect(await eventually { detail.repeatChoices(calendar: calendar)?.current == .weekly })

        await detail.setRepeat(nil, calendar: calendar)
        #expect(await repository.task(T.standUpNotes.en)?.serverFacts.recurrence == nil)
        #expect(await repository.task(T.standUpNotes.en)?.due == due)
        #expect(lists.undo.toast?.action == .repeatStopped)
    }
}
