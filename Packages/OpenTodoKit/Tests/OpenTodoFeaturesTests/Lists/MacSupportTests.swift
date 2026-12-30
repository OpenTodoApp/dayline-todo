import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The platform-neutral pieces the Mac shell (WP-13) adds: sidebar items, the
/// selection that follows a completed task, and undo/redo by command ID for the
/// window's `UndoManager`.
@Suite("Mac support")
@MainActor
struct MacSupportTests {
    // MARK: - Sidebar

    @Test("Sidebar items survive scene storage; anything else is rejected")
    func sidebarRawValues() {
        let items: [SidebarItem] = [.inbox, .today, .upcoming, .project(P.work.en), .project("a:b"), .completed]
        for item in items {
            #expect(SidebarItem(rawValue: item.rawValue) == item)
        }
        // The strings the Mac stored before Upcoming moved into Features (issue #117).
        #expect(SidebarItem(rawValue: "upcoming") == .upcoming)
        #expect(SidebarItem(rawValue: "project:work") == .project("work"))
        #expect(SidebarItem(rawValue: "") == nil)
        #expect(SidebarItem(rawValue: "search") == nil)
        #expect(SidebarItem(rawValue: "project:") == nil)
        #expect(SidebarItem(rawValue: "Today") == nil)
    }

    @Test("A captured task lands in the selected project, otherwise in the Inbox")
    func captureContext() {
        #expect(SidebarItem.inbox.captureProjectID == nil)
        #expect(SidebarItem.today.captureProjectID == nil)
        #expect(SidebarItem.project(P.home.en).captureProjectID == P.home.en)
        #expect(SidebarItem.project(P.home.en).listKey == .project(P.home.en))
        #expect(SidebarItem.today.listKey == .today)
        #expect(SidebarItem.upcoming.listKey == .upcoming)
        #expect(SidebarItem.upcoming.captureProjectID == nil)
    }

    @Test("Rows get their label names in list order, each once; unknown labels are hidden")
    func labelNames() async throws {
        let data = Fixtures.sample(.english)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, labels: data.labels,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.labels.hasLoaded && lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        #expect(lists.labels.names(for: milk) == ["Errands"])

        var labelled = milk
        let known = lists.labels.labels.map(\.id)
        labelled.labelIDs = Array(known.reversed()) + [LabelID("unknown-label"), try #require(known.first)]
        #expect(lists.labels.names(for: labelled) == lists.labels.labels.map(\.name), "List order, each once")

        let model = LabelsModel(repository: repository)
        #expect(model.names(for: milk).isEmpty, "Nothing before the labels load")
    }

    @Test("The selection moves to the next row, or the previous one at the end")
    func neighbour() {
        let rows: [TaskID] = ["a", "b", "c"]
        #expect(TaskSelection.neighbour(of: "a", in: rows) == "b")
        #expect(TaskSelection.neighbour(of: "b", in: rows) == "c")
        #expect(TaskSelection.neighbour(of: "c", in: rows) == "b")
        #expect(TaskSelection.neighbour(of: "a", in: ["a"]) == nil)
        #expect(TaskSelection.neighbour(of: "x", in: rows) == nil)
        #expect(TaskSelection.neighbour(of: "x", in: []) == nil)
    }

    /// The sidebar's rows read ``TaskLists/counts``: the number of open tasks, and the ring.
    @Test("Projects show their open-task counts and progress, which follow completions")
    func projectCounts() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(
            await eventually {
                lists.projects.projects.count == P.allCases.count && lists.counts.counts.projects[P.work.en] != nil
                    && lists.counts.counts.completedProjects != nil
            })
        var counts: OpenTaskCounts { lists.counts.counts }
        // Work: expense report, slides, onboarding guide, stand-up notes, Tokyo call,
        // the upcoming team offsite, New York review and quarter plan, and (WP-27b) the
        // contract with a deadline today and the started summer party.
        #expect(counts.count(for: P.work.en) == 10)
        #expect(counts.count(for: P.garden.en) == 0)
        #expect(counts.count(for: "unknown") == 0)
        let progress = try #require(counts.progress(for: P.work.en))
        let done = try #require(counts.completedProjects)[P.work.en, default: 0]
        #expect(progress == Double(done) / Double(done + 10))

        let expense = try #require(await repository.task(T.expenseReport.en))
        _ = try await repository.perform(.complete(expense, at: Fixtures.referenceDate))
        #expect(
            await eventually {
                counts.count(for: P.work.en) == 9
                    && counts.progress(for: P.work.en) == Double(done + 1) / Double(done + 10)
            })
    }

    @Test("A column hides when the window gets narrow and returns when it gets wide")
    func columnAutoHide() {
        var hide = ColumnAutoHide(threshold: 800)
        #expect(hide.update(width: 1_000, isVisible: true) == nil)
        #expect(hide.update(width: 700, isVisible: true) == false)
        #expect(hide.update(width: 650, isVisible: false) == nil, "Only crossing acts")
        #expect(hide.update(width: 900, isVisible: false) == true)

        // The user shows it while narrow: it stays, and widening leaves it alone.
        #expect(hide.update(width: 700, isVisible: true) == false)
        hide.columnShown()
        #expect(hide.update(width: 600, isVisible: true) == nil)
        #expect(hide.update(width: 900, isVisible: true) == nil)

        // Hidden by the user before narrowing: never brought back.
        var hidden = ColumnAutoHide(threshold: 800)
        #expect(hidden.update(width: 700, isVisible: false) == nil)
        #expect(hidden.update(width: 900, isVisible: false) == nil)
    }

    @Test("The inspector shows only with room for the list beside it")
    func inspectorRoom() {
        var room = InspectorRoom()
        #expect(!room.fits(sidebarShown: true), "Not before the window is measured")
        #expect(!room.fits(sidebarShown: false))

        room.windowWidth = 1_200
        #expect(room.fits(sidebarShown: true))

        // 248 + 320 + 300: the default columns need 868 points.
        room.windowWidth = 868
        #expect(room.fits(sidebarShown: true))
        room.windowWidth = 867
        #expect(!room.fits(sidebarShown: true))
        #expect(room.fits(sidebarShown: false), "Without the sidebar it fits")

        // A widened sidebar and inspector need more (the crash at 1,075 points).
        room = InspectorRoom(windowWidth: 1_075, sidebarWidth: 340, inspectorWidth: 480)
        #expect(!room.fits(sidebarShown: true))
        room.windowWidth = 1_120
        #expect(room.fits(sidebarShown: true))
    }

    @Test("Projects become a tree for the sidebar outline; leaves have no children")
    func projectTree() throws {
        let projects = [
            Project(id: "a", name: "A", position: 1),
            Project(id: "a1", name: "A1", position: 1, parentID: "a"),
            Project(id: "a1x", name: "A1x", position: 1, parentID: "a1"),
            Project(id: "a2", name: "A2", position: 2, parentID: "a"),
            Project(id: "b", name: "B", position: 2),
        ]
        let tree = ProjectsModel.tree(of: ProjectsModel.hierarchy(of: projects))
        try #require(tree.map(\.id) == ["a", "b"])
        try #require(tree[0].children?.map(\.id) == ["a1", "a2"])
        #expect(tree[0].children?[0].children?.map(\.id) == ["a1x"])
        #expect(tree[0].children?[1].children == nil)
        #expect(tree[1].children == nil)
        #expect(ProjectsModel.tree(of: []).isEmpty)
    }

    // MARK: - Schedule and move from a menu

    @Test("Schedule options: today, tomorrow, the first day of next week, no date")
    func scheduleOptions() {
        var calendar = Fixtures.referenceCalendar
        let now = Fixtures.referenceDate  // Wednesday 11 March 2026
        calendar.firstWeekday = 2  // Monday
        #expect(ScheduleOption.today.day(now: now, calendar: calendar) == CalendarDay(year: 2026, month: 3, day: 11))
        #expect(ScheduleOption.tomorrow.day(now: now, calendar: calendar) == CalendarDay(year: 2026, month: 3, day: 12))
        #expect(ScheduleOption.nextWeek.day(now: now, calendar: calendar) == CalendarDay(year: 2026, month: 3, day: 16))
        #expect(ScheduleOption.noDate.day(now: now, calendar: calendar) == nil)
        calendar.firstWeekday = 1  // Sunday
        #expect(ScheduleOption.nextWeek.day(now: now, calendar: calendar) == CalendarDay(year: 2026, month: 3, day: 15))
        calendar.firstWeekday = 4  // Wednesday: today starts this week, so a week later
        #expect(ScheduleOption.nextWeek.day(now: now, calendar: calendar) == CalendarDay(year: 2026, month: 3, day: 18))
    }

    @Test("Scheduling keeps a due time, is undoable and moves the task between lists")
    func scheduleFromMenu() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content && lists.inbox.phase == .content })

        // Floating due today 18:00 → tomorrow 18:00: leaves Today.
        let long = try #require(lists.today.tasks.first { $0.id == T.longTitle.en })
        #expect(await lists.schedule(long, .tomorrow, calendar: Fixtures.referenceCalendar))
        let moved = await repository.task(long.id)?.due
        #expect(moved?.date == CalendarDay(year: 2026, month: 3, day: 12))
        #expect(moved?.time == long.due?.time)
        #expect(await eventually { !lists.today.tasks.contains { $0.id == long.id } })
        #expect(performed.last?.action == .dueChanged)

        // Inbox task → today: all-day, leaves the Inbox, joins Today.
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        #expect(await lists.schedule(milk, .today, calendar: Fixtures.referenceCalendar))
        #expect(await repository.task(milk.id)?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 11)))
        #expect(await eventually { lists.today.tasks.contains { $0.id == milk.id } })

        let edit = try #require(performed.last)
        await lists.undo.revert(edit.id, action: .dueChanged)
        #expect(await repository.task(milk.id)?.due == nil)

        // Nothing to change: no command.
        let count = performed.count
        #expect(await lists.schedule(milk, .noDate, calendar: Fixtures.referenceCalendar))
        #expect(performed.count == count)
    }

    @Test("Scheduling a task in Someday brings it back; undo parks it again (#101)")
    func scheduleFromSomeday() async throws {
        // "Giving it a due date or a start date brings it back" (upstream
        // docs/deadlines-and-start-dates.md v1.15.0).
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let pottery = try #require(await repository.task(T.potteryCourse.en))
        #expect(pottery.isSomeday)

        #expect(await lists.schedule(pottery, .today, calendar: Fixtures.referenceCalendar))
        let back = await repository.task(pottery.id)
        #expect(back?.start == nil)
        #expect(back?.due == .allDay(CalendarDay(year: 2026, month: 3, day: 11)))
        #expect(await eventually { lists.today.tasks.contains { $0.id == pottery.id } })

        let edit = try #require(performed.last)
        await lists.undo.revert(edit.id, action: .dueChanged)
        let parked = await repository.task(pottery.id)
        #expect(parked?.start == .someday && parked?.due == nil)
        #expect(await eventually { !lists.today.tasks.contains { $0.id == pottery.id } })
    }

    @Test("Moving to a project from a menu names the project and is undoable")
    func moveFromMenu() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.inbox.phase == .content && lists.projects.hasLoaded })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })

        #expect(await lists.move(milk, toProject: P.home.en))
        #expect(performed.last?.action == .moved(projectName: "Home"))
        #expect(await repository.task(milk.id)?.projectID == P.home.en)
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == milk.id } })

        let edit = try #require(performed.last)
        await lists.undo.revert(edit.id, action: edit.action)
        #expect(await repository.task(milk.id)?.projectID == nil)
        #expect(await lists.move(milk, toProject: nil), "Already in no project: nothing to do")
    }

    // MARK: - Undo and redo by command ID

    @Test("Each stored command is reported once, with what it did; undo is not")
    func onPerform() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })

        await lists.inbox.toggleCompletion(of: milk)
        #expect(performed.map(\.action) == [.completed(title: milk.title)])

        let edit = try #require(performed.first)
        await lists.undo.revert(edit.id, action: edit.action)
        #expect(performed.count == 1)
    }

    @Test("Revert undoes, reverting its result redoes, and so on")
    func undoRedoUndo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        await lists.inbox.toggleCompletion(of: milk)
        let action = UndoAction.completed(title: milk.title)

        let edit = try #require(performed.first)
        let undone = try #require(await lists.undo.revert(edit.id, action: action))
        #expect(lists.undo.toast == nil, "Undoing the toast's command hides the toast")
        #expect(await repository.task(milk.id)?.isCompleted == false)

        let redone = try #require(await lists.undo.revert(undone, action: action, isRedo: true))
        #expect(await repository.task(milk.id)?.isCompleted == true)
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == milk.id } })

        let undoneAgain = await lists.undo.revert(redone, action: action)
        #expect(undoneAgain != nil)
        #expect(await repository.task(milk.id)?.isCompleted == false)

        #expect(await lists.undo.revert(edit.id, action: action) == nil, "Already undone")
        #expect(lists.undo.failure == nil)
    }

    @Test("A failed redo is kept as a redo and can be retried")
    func failedRedo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        await lists.inbox.toggleCompletion(of: milk)
        let action = UndoAction.completed(title: milk.title)
        let edit = try #require(performed.first)
        let undone = try #require(await lists.undo.revert(edit.id, action: action))

        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await lists.undo.revert(undone, action: action, isRedo: true) == nil)
        #expect(lists.undo.failure?.isRedo == true)
        #expect(lists.undo.failure?.isUndo == false)
        #expect(lists.undo.failure?.canRetry == true)
        #expect(await repository.task(milk.id)?.isCompleted == false)

        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(await repository.task(milk.id)?.isCompleted == true)
    }

    @Test("A failed undo by ID is kept as an undo")
    func failedRevert() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.inbox.phase == .content })
        let milk = try #require(lists.inbox.tasks.first { $0.id == T.buyMilk.en })
        await lists.inbox.toggleCompletion(of: milk)

        await repository.setFailure(.throwingOnce(.offline))
        let edit = try #require(performed.first)
        #expect(await lists.undo.revert(edit.id, action: edit.action) == nil)
        #expect(lists.undo.failure?.isUndo == true)
        #expect(lists.undo.failure?.isRedo == false)
        #expect(await repository.task(milk.id)?.isCompleted == true)
    }

    @Test("A retried write is reported when it is finally stored")
    func retriedWriteIsReported() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        #expect(await eventually { lists.today.phase == .content })
        let plumber = try #require(lists.today.tasks.first { $0.id == T.callPlumber.en })

        await repository.setFailure(.throwing(.offline))
        await lists.today.toggleCompletion(of: plumber)
        #expect(performed.isEmpty)

        await repository.setFailure(nil)
        await lists.undo.retry()
        #expect(performed.map(\.action) == [.completed(title: plumber.title)])
    }

    @Test("Detail edits are reported too, so Edit › Undo names them")
    func detailEditsAreReported() async throws {
        await rushIsOver()
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        let detail = lists.detailModel(T.buyMilk.en)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        try #require(await eventually { detail.phase == .loaded })

        detail.titleDraft = "Buy oat milk"
        await detail.commitTitle()
        #expect(performed.map(\.action) == [.retitled])

        let edit = try #require(performed.first)
        await lists.undo.revert(edit.id, action: .retitled)
        #expect(await eventually { detail.task?.title == "Buy milk" })
        #expect(detail.titleDraft == "Buy milk")
    }
}
