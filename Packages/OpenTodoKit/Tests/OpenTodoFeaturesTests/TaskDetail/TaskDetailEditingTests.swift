import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The iPhone task detail's rows and edits (WP-37): When, priority, section and
/// subtasks save immediately and are undoable; the rows follow sections, labels and
/// reminders. English sample data at the reference date (Wednesday 11 March 2026).
@Suite("Task detail editing")
@MainActor
struct TaskDetailEditingTests {
    let repository = makeDetailRepository()
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    init() async { await rushIsOver() }

    /// A running detail model for `task`, opened without a list snapshot (like a
    /// restored route).
    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    // MARK: Finding

    @Test("Tasks only Upcoming lists are found: a later due date or a start day without a project")
    func foundInUpcoming() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (table, tableRun) = open(.bookTable, lists: lists)
        defer { tableRun.cancel() }
        let (receipts, receiptsRun) = open(.sortReceipts, lists: lists)
        defer { receiptsRun.cancel() }
        #expect(await eventually { table.phase == .loaded && receipts.phase == .loaded })
        #expect(receipts.rows(calendar: calendar)?.when == .starts(today.adding(days: 6)))
    }

    // MARK: Rows

    @Test("Rows follow the project's sections, the labels and the reminders")
    func rowsFollowRepository() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (standUp, standUpRun) = open(.standUpNotes, lists: lists)
        defer { standUpRun.cancel() }
        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        let (gym, gymRun) = open(.cancelMembership, lists: lists)
        defer { gymRun.cancel() }

        #expect(await eventually { standUp.rows(calendar: calendar)?.section?.options.count == 2 })
        #expect(standUp.rows(calendar: calendar)?.section?.current?.id == sectionID(.meetings))
        #expect(await eventually { standUp.rows(calendar: calendar)?.projectName == "Work" })
        #expect(await eventually { milk.rows(calendar: calendar)?.labels.map(\.name) == ["Errands"] })
        #expect(milk.rows(calendar: calendar)?.section == nil)
        #expect(await eventually { gym.rows(calendar: calendar)?.reminders.location.first?.state == .armed })
        #expect(gym.rows(calendar: calendar)?.deadline?.isPassed == true)
    }

    @Test("Moving to a project with sections shows the Section row")
    func sectionsFollowProject() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && lists.projects.hasLoaded })
        #expect(detail.sections.isEmpty)

        await detail.moveToProject(P.work.en)
        #expect(await eventually { detail.rows(calendar: calendar)?.section?.options.count == 2 })
        #expect(detail.rows(calendar: calendar)?.section?.current == nil)

        await lists.undo.undo()
        #expect(await eventually { detail.task?.projectID == nil && detail.sections.isEmpty })
        #expect(detail.rows(calendar: calendar)?.section == nil)
    }

    // MARK: Section

    @Test("Moving to another section saves immediately, names it, and is undoable")
    func moveToSection() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.standUpNotes, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.sections.count == 2 && detail.projectName == "Work" })

        await detail.moveToSection(sectionID(.planning))
        let moved = await repository.task(T.standUpNotes.en)
        #expect(moved?.sectionID == sectionID(.planning))
        #expect(moved?.projectID == P.work.en)
        #expect(lists.undo.toast?.action == .moved(projectName: "Work › Planning"))
        #expect(await eventually { detail.rows(calendar: calendar)?.section?.current?.id == sectionID(.planning) })

        await detail.moveToSection(sectionID(.planning))  // Already there: nothing to do.
        await lists.undo.undo()
        #expect(await eventually { detail.task?.sectionID == sectionID(.meetings) })

        await detail.moveToSection(nil)
        #expect(await repository.task(T.standUpNotes.en)?.sectionID == nil)
        #expect(lists.undo.toast?.action == .moved(projectName: "Work"))
    }

    @Test("A subtask keeps its parent when its section changes")
    func sectionKeepsParent() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.labelBoxes, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.sections.count == 1 })
        await detail.moveToSection(sectionID(.longName))
        let task = await repository.task(T.labelBoxes.en)
        #expect(task?.sectionID == sectionID(.longName))
        #expect(task?.parentID == T.longTitle.en)
    }

    // MARK: Priority

    @Test("Priority saves immediately and undo restores it")
    func priority() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        await detail.setPriority(1)
        #expect(await repository.task(T.buyMilk.en)?.priority == 1)
        #expect(lists.undo.toast?.action == .priorityChanged(priority: 1))
        #expect(await eventually { detail.rows(calendar: calendar)?.priority == 1 })

        await lists.undo.undo()
        #expect(await eventually { detail.task?.priority == TaskItem.defaultPriority })
        #expect(await repository.task(T.buyMilk.en)?.priority == TaskItem.defaultPriority)
    }

    @Test("No priority, the same priority and values outside 1…4")
    func priorityEdges() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.renewPassport, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        await detail.setPriority(2)  // Already 2.
        await detail.setPriority(0)
        await detail.setPriority(5)
        #expect(lists.undo.toast == nil)
        #expect(await repository.pendingCommands().isEmpty)

        await detail.setPriority(TaskItem.defaultPriority)
        #expect(await repository.task(T.renewPassport.en)?.priority == TaskItem.defaultPriority)
        #expect(lists.undo.toast?.action == .priorityChanged(priority: TaskItem.defaultPriority))
    }

    // MARK: Deadline

    @Test("The deadline saves immediately, leaves the due date alone, and undo restores it")
    func deadline() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.rows(calendar: calendar)?.deadline == nil)

        let friday = CalendarDay(year: 2026, month: 3, day: 13)
        await detail.setDeadline(friday)
        let stored = await repository.task(T.buyMilk.en)
        #expect(stored?.deadline == friday)
        #expect(stored?.due == nil)
        #expect(lists.undo.toast?.action == .deadlineChanged)
        #expect(await eventually { detail.rows(calendar: calendar)?.deadline?.daysFromToday == 2 })

        await detail.setDeadline(friday)  // Already that day: nothing to do.
        await lists.undo.undo()
        #expect(await eventually { detail.task?.deadline == nil })
        #expect(await repository.task(T.buyMilk.en)?.deadline == nil)
    }

    @Test("No Deadline removes a passed deadline; the When row keeps its plan")
    func removeDeadline() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.cancelMembership, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.rows(calendar: calendar)?.deadline?.isPassed == true })
        let when = detail.rows(calendar: calendar)?.when

        await detail.setDeadline(nil)
        #expect(await repository.task(T.cancelMembership.en)?.deadline == nil)
        #expect(await eventually { detail.rows(calendar: calendar)?.deadline == nil })
        #expect(detail.rows(calendar: calendar)?.when == when)
        #expect(lists.undo.toast?.action == .deadlineChanged)
    }

    @Test("The deadline sheet's quick choices follow the When planner")
    func deadlineChoices() {
        let planner = WhenPlanner(now: Fixtures.referenceDate, calendar: calendar)
        #expect(TaskDetailDeadlineChoice.today.day(in: planner) == today)
        #expect(TaskDetailDeadlineChoice.tomorrow.day(in: planner) == today.adding(days: 1))
        #expect(TaskDetailDeadlineChoice.nextWeek.day(in: planner) == planner.day(for: .nextWeek))
        for choice in TaskDetailDeadlineChoice.allCases {
            #expect(TaskDetailRows.localizationKeys.contains(choice.titleKey))
        }
    }

    // MARK: Labels

    @Test("Adding and removing a label saves immediately and is undoable")
    func labels() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        let errands = Fixtures.SampleLabel.errands.id(.english)
        let phone = Fixtures.SampleLabel.phone.id(.english)
        let labelCount = Fixtures.SampleLabel.allCases.count
        #expect(await eventually { detail.phase == .loaded && detail.labelOptions.count == labelCount })

        await detail.setLabel(phone, isOn: true)
        #expect(await repository.task(T.buyMilk.en)?.labelIDs == [errands, phone])
        #expect(lists.undo.toast?.action == .labelsChanged)
        #expect(await eventually { detail.rows(calendar: calendar)?.labels.map(\.id) == [errands, phone] })

        await detail.setLabel(phone, isOn: true)  // Already on.
        await detail.setLabel(errands, isOn: false)
        #expect(await repository.task(T.buyMilk.en)?.labelIDs == [phone])

        await lists.undo.undo()
        #expect(await eventually { detail.task?.labelIDs == [errands, phone] })
    }

    @Test("Label IDs the detail does not show are kept when a label changes")
    func hiddenLabelsKept() async throws {
        let now = Fixtures.referenceDate
        var data = Fixtures.sample(.english)
        let unknown = LabelID("not-yet-received")
        let index = try #require(data.tasks.firstIndex { $0.id == T.buyMilk.en })
        data.tasks[index].labelIDs.append(unknown)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, labels: data.labels, calendar: calendar, now: { now })
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && !detail.labels.isEmpty })
        #expect(detail.rows(calendar: calendar)?.labels.count == 1)

        await detail.setLabel(Fixtures.SampleLabel.errands.id(.english), isOn: false)
        #expect(await repository.task(T.buyMilk.en)?.labelIDs == [unknown])
    }

    // MARK: Add subtask

    @Test("A subtask is added at the end, in the task's project and section, and undo removes it")
    func addSubtask() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (parent, parentRun) = open(.standUpNotes, lists: lists)
        defer { parentRun.cancel() }
        #expect(await eventually { parent.phase == .loaded && parent.canAddSubtask })
        #expect(parent.subtasks.isEmpty)

        parent.subtaskDraft = "  Book the room \n"
        #expect(await parent.commitSubtask())
        #expect(parent.subtaskDraft.isEmpty)
        #expect(await eventually { parent.subtasks.count == 1 })
        let subtask = try #require(parent.subtasks.first)
        #expect(subtask.title == "Book the room")
        #expect(subtask.parentID == T.standUpNotes.en)
        #expect(subtask.projectID == P.work.en)
        #expect(subtask.sectionID == sectionID(.meetings))
        #expect(!subtask.isCompleted)
        #expect(lists.undo.toast?.action == .subtaskAdded(title: "Book the room"))

        parent.subtaskDraft = "Send the agenda"
        #expect(await parent.commitSubtask())
        #expect(await eventually { parent.subtasks.map(\.title) == ["Book the room", "Send the agenda"] })

        await lists.undo.undo()
        #expect(await eventually { parent.subtasks.map(\.title) == ["Book the room"] })
    }

    @Test("A blank subtask is not added; a completed task offers no Add subtask")
    func addSubtaskEdges() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        detail.subtaskDraft = "   "
        #expect(await detail.commitSubtask() == false)
        #expect(detail.subtaskDraft.isEmpty)
        #expect(await repository.pendingCommands().isEmpty)

        await detail.toggleCompletion()
        #expect(await eventually { detail.task?.isCompleted == true })
        #expect(!detail.canAddSubtask)
        detail.subtaskDraft = "Oat milk"
        #expect(await detail.commitSubtask() == false)
        #expect(await staysTrue { detail.subtasks.isEmpty })
    }

    // MARK: When

    @Test("A When choice saves immediately, the row follows, and undo restores it")
    func when() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.rows(calendar: calendar)?.when == .noDate)

        await detail.applyWhen(.tomorrow, calendar: calendar)
        let tomorrow = Due.allDay(today.adding(days: 1))
        #expect(await repository.task(T.buyMilk.en)?.due == tomorrow)
        #expect(lists.undo.toast?.action == .scheduled(.tomorrow), "The toast names the choice")
        #expect(await eventually { detail.rows(calendar: calendar)?.when == .due(tomorrow) })

        await detail.applyWhen(.thisEvening, calendar: calendar)
        #expect(await eventually { detail.rows(calendar: calendar)?.when == .thisEvening })

        await lists.undo.undo()
        #expect(await eventually { detail.rows(calendar: calendar)?.when == .due(tomorrow) })
    }

    @Test("Someday takes the task out of every list; the detail still shows it")
    func someday() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.callPlumber, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        await detail.applyWhen(.someday, calendar: calendar)
        #expect(await eventually { !lists.today.tasks.contains { $0.id == T.callPlumber.en } })
        #expect(await staysTrue { detail.rows(calendar: calendar)?.when == .someday })

        await lists.undo.undo()
        #expect(await eventually { detail.rows(calendar: calendar)?.when == .due(.allDay(today)) })
    }

    @Test("Weekend uses the chosen weekend day")
    func weekend() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        await detail.applyWhen(.weekend, calendar: calendar, weekend: .sunday)
        #expect(await repository.task(T.buyMilk.en)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 15)))
    }

    // MARK: Subtasks

    @Test("Subtasks are the tasks whose parent is this task")
    func subtasks() async throws {
        // Every detail starts with an empty list, so that one says nothing about what arrived.
        // Milk has a subtask of its own first, and is empty again once that is deleted.
        let oat = TaskItem(
            id: "milk-oat", title: "Oat milk", parentID: T.buyMilk.en, createdAt: Fixtures.referenceDate, position: 1)
        try await repository.perform(.create(id: "add-oat", task: oat))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (parent, parentRun) = open(.longTitle, lists: lists)
        defer { parentRun.cancel() }
        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        // Each detail follows its task and its subtasks on its own: one says nothing about the other.
        #expect(await eventually { parent.phase == .loaded && parent.subtasks.map(\.id) == [T.labelBoxes.en] })
        #expect(await eventually { milk.phase == .loaded && milk.subtasks.map(\.id) == [oat.id] })

        let stored = try #require(await repository.task(oat.id))
        try await repository.perform(.delete(stored))
        #expect(await eventually { milk.subtasks.isEmpty })
        #expect(milk.phase == .loaded)
        #expect(parent.subtasks.map(\.id) == [T.labelBoxes.en])
    }

    @Test("Subtasks no list holds are in the checklist: completed elsewhere, parked in Someday")
    func subtasksOutsideTheLists() async throws {
        let now = Fixtures.referenceDate
        var data = Fixtures.sample(.english)
        // Subtasks of an Inbox task (no project): one parked in Someday, one completed.
        var someday = TaskItem(
            id: "milk-someday", title: "Oat milk", parentID: T.buyMilk.en, createdAt: now, position: 2)
        someday.start = .someday
        var done = TaskItem(
            id: "milk-done", title: "Check the fridge", parentID: T.buyMilk.en, createdAt: now, position: 1)
        done.completedAt = now
        data.tasks += [someday, done]
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: calendar, now: { Fixtures.referenceDate })
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        #expect(await eventually { milk.subtasks.map(\.id) == ["milk-done", "milk-someday"] })
        #expect(milk.subtasks.first?.isCompleted == true)

        // Completed elsewhere (not on this screen): it stays, struck through.
        let (parent, parentRun) = open(.longTitle, lists: lists)
        defer { parentRun.cancel() }
        #expect(await eventually { parent.subtasks.count == 1 })
        let boxes = try #require(await repository.task(T.labelBoxes.en))
        try await repository.perform(.complete(boxes, at: now))
        #expect(await eventually { parent.subtasks.first?.isCompleted == true && parent.subtasks.count == 1 })
    }

    @Test("A subtask completed here stays, struck through; undo and reopening work")
    func completeSubtask() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (parent, parentRun) = open(.longTitle, lists: lists)
        defer { parentRun.cancel() }
        #expect(await eventually { parent.subtasks.count == 1 })
        let boxes = try #require(parent.subtasks.first)

        await parent.toggleSubtask(boxes)
        #expect(await repository.task(T.labelBoxes.en)?.isCompleted == true)
        #expect(lists.undo.toast?.action == .completed(title: "Label the boxes"))
        #expect(await staysTrue { parent.subtasks.first?.isCompleted == true && parent.subtasks.count == 1 })

        await lists.undo.undo()
        #expect(await eventually { parent.subtasks.first?.isCompleted == false })

        await parent.toggleSubtask(boxes)
        #expect(await eventually { parent.subtasks.first?.isCompleted == true })
        await parent.toggleSubtask(boxes)
        #expect(await repository.task(T.labelBoxes.en)?.isCompleted == false)
        #expect(lists.undo.toast?.action == .reopened(title: "Label the boxes"))
        #expect(await eventually { parent.subtasks.first?.isCompleted == false && parent.subtasks.count == 1 })
    }

    @Test("Only this task's subtasks can be toggled here")
    func toggleOtherTask() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (parent, parentRun) = open(.longTitle, lists: lists)
        defer { parentRun.cancel() }
        #expect(await eventually { parent.phase == .loaded })
        let milk = try #require(await repository.task(T.buyMilk.en))
        await parent.toggleSubtask(milk)
        #expect(await repository.task(T.buyMilk.en)?.isCompleted == false)
        #expect(lists.undo.toast == nil)
    }
}
