import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The task detail's chips and breadcrumb (issue #318), on iPhone and Mac: only the
/// values that are set are chips, in a fixed order; the + chip offers the rest; a chip's
/// × clears its value as one undoable change. English sample data at the reference date
/// (Wednesday 11 March 2026).
@Suite("Task detail: chips")
@MainActor
struct TaskDetailChipsTests {
    init() async { await rushIsOver() }

    let repository = makeDetailRepository()
    let calendar = Fixtures.referenceCalendar

    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    /// Waits until the detail has its task and the labels the chips are made of.
    ///
    /// ``TaskDetailModel/phase`` is `.loaded` as soon as the task arrived; the labels come
    /// from an observation of their own, started at the same time, and may arrive later.
    /// A test that reads label chips right after `.loaded` saw none whenever the task won
    /// that race (issue #379: a failure on a busy CI runner). The sample data has labels,
    /// and they arrive in one snapshot, so "not empty" means all of them.
    private func loadedWithLabels(_ detail: TaskDetailModel) async -> Bool {
        await eventually { detail.phase == .loaded && !detail.labels.isEmpty }
    }

    @Test("A task with only a label: one chip; + offers everything else")
    func onlyALabel() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await loadedWithLabels(detail))
        let chips = try #require(detail.chips(calendar: calendar))
        #expect(chips.chips.map(\.id) == ["label-\(Fixtures.SampleLabel.errands.id(.english).rawValue)"])
        #expect(chips.addable == [.when, .deadline, .repeat, .priority, .labels, .location, .reminder])
        #expect(chips.chips.allSatisfy(chips.canClear))
    }

    @Test("Set values in order: When, Deadline, Priority; + without them")
    func order() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.returnContract, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let chips = try #require(detail.chips(calendar: calendar))
        let properties = chips.chips.map(\.property)
        #expect(properties.contains(.deadline))
        #expect(properties.contains(.priority))
        #expect(properties == TaskDetailProperty.allCases.filter(properties.contains))
        #expect(!chips.addable.contains(.deadline))
        #expect(!chips.addable.contains(.priority))
        #expect(chips.chips.contains(.priority(2)))
    }

    @Test("× on Deadline and Priority clears each as one undo step")
    func clearDeadlineAndPriority() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.returnContract, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let deadline = try #require(detail.chips(calendar: calendar)?.chips.first { $0.property == .deadline })
        let before = await repository.task(T.returnContract.en)?.deadline
        #expect(before != nil)

        await detail.clear(deadline, calendar: calendar)
        #expect(await repository.task(T.returnContract.en)?.deadline == nil)
        #expect(await eventually { detail.chips(calendar: calendar)?.addable.contains(.deadline) == true })
        await lists.undo.undo()
        #expect(await eventually { detail.task?.deadline == before })

        await detail.clear(.priority(2), calendar: calendar)
        #expect(await repository.task(T.returnContract.en)?.priority == TaskItem.defaultPriority)
        #expect(await eventually { detail.chips(calendar: calendar)?.chips.contains(.priority(2)) == false })
        await lists.undo.undo()
        #expect(await eventually { detail.task?.priority == 2 })
    }

    @Test("× on When removes the due date; × on a label takes it off")
    func clearWhenAndLabel() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.renewPassport, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let when = try #require(detail.chips(calendar: calendar)?.chips.first { $0.property == .when })
        await detail.clear(when, calendar: calendar)
        #expect(await repository.task(T.renewPassport.en)?.due == nil)
        #expect(await eventually { detail.chips(calendar: calendar)?.addable.contains(.when) == true })

        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        #expect(await loadedWithLabels(milk))
        let label = try #require(milk.chips(calendar: calendar)?.chips.first)
        await milk.clear(label, calendar: calendar)
        #expect(await repository.task(T.buyMilk.en)?.labelIDs.isEmpty == true)
        #expect(await eventually { milk.chips(calendar: calendar)?.chips.isEmpty == true })
    }

    @Test("A repeat rule is a chip after the deadline; × stops it and keeps the date")
    func repeatChip() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.standUpNotes, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.chips(calendar: calendar)?.addable.contains(.repeat) == true)
        let due = detail.task?.due
        await detail.setRepeat(RepeatRule.parse("every weekday"), calendar: calendar)
        #expect(await eventually { detail.chips(calendar: calendar)?.chips.map(\.property).contains(.repeat) == true })
        let chips = try #require(detail.chips(calendar: calendar))
        let chip = try #require(chips.chips.first { $0.property == .repeat })
        #expect(chips.canClear(chip))
        #expect(!chips.addable.contains(.repeat))

        await detail.clear(chip, calendar: calendar)
        #expect(await repository.task(T.standUpNotes.en)?.serverFacts.recurrence == nil)
        #expect(await repository.task(T.standUpNotes.en)?.due == due)
        #expect(lists.undo.toast?.action == .repeatStopped)
    }

    @Test("A done task: no Repeat in +, its plan can't be cleared if it can't change")
    func doneTask() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.waterPlants, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let task = try #require(detail.task)
        let chips = try #require(detail.chips(calendar: calendar))
        #expect(!chips.addable.contains(.repeat))
        if let when = chips.chips.first(where: { $0.property == .when }) {
            #expect(chips.canClear(when) == task.canChangeDue)
        }
    }

    @Test("Other reminders are counted, never cleared")
    func otherReminders() {
        let task = TaskItem(id: TaskID("chips-task"), title: "Made-up task", createdAt: Date(timeIntervalSince1970: 0))
        let rows = TaskDetailRows(
            task: task, projectName: nil, sections: [], labels: [], places: [], reminders: [],
            today: CalendarDay(year: 2026, month: 3, day: 11), calendar: calendar)
        let chips = TaskDetailChips(task: task, rows: rows, repeatChoices: nil, labelOptions: [])
        #expect(chips.chips.isEmpty)
        #expect(!chips.canClear(.otherReminders(2)))
        #expect(!chips.addable.contains(.repeat), "No Repeat menu, no Repeat in +")
        #expect(!chips.addable.contains(.labels), "No labels to add")
    }

    @Test("Breadcrumb: Project › Section; nothing without a project")
    func breadcrumb() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (meeting, meetingRun) = open(.standUpNotes, lists: lists)
        defer { meetingRun.cancel() }
        #expect(await eventually { meeting.phase == .loaded })
        #expect(await eventually { meeting.breadcrumb(calendar: calendar)?.sectionName != nil })
        let crumb = try #require(meeting.breadcrumb(calendar: calendar))
        #expect(crumb.hasProject)
        #expect(crumb.projectName == "Work")
        #expect(crumb.sectionName == "Meetings")

        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        #expect(await eventually { milk.phase == .loaded })
        let inbox = try #require(milk.breadcrumb(calendar: calendar))
        #expect(!inbox.hasProject)
        #expect(inbox.projectName == nil)
        #expect(inbox.sectionName == nil)
    }
}
