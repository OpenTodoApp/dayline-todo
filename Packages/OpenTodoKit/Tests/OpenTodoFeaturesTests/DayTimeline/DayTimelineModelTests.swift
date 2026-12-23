import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Today's timeline in one window (issue #68): changes through the window's undo, offline and
/// after a failure, only on the tasks this window's Today lists. Wednesday 11 March 2026,
/// 11:00 in Berlin; the English sample tasks, "Long title" at 18:00 without an estimate.
@Suite("Day timeline model")
@MainActor
struct DayTimelineModelTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    private struct Window {
        let repository: FixtureRepository
        let lists: TaskLists
        let model: DayTimelineModel
        let run: Task<Void, Never>

        @MainActor func day() throws -> DayTimeline { try #require(model.timeline(at: Fixtures.referenceDate)) }

        /// The task as stored, whatever its sending state.
        func stored(_ id: TaskID) async throws -> TaskItem {
            var task = try #require(await repository.task(id))
            task.syncState = .synced
            return task
        }

        /// Waits until the timeline shows `task` at `time` (`nil`: without one).
        @MainActor func shows(_ task: TaskID, at time: Range<Date>?) async -> Bool {
            await eventually {
                guard let day = model.timeline(at: Fixtures.referenceDate) else { return false }
                guard let time else { return day.untimed.contains { $0.id == task } }
                return day.blocks.first { $0.id == .task(task) }?.time == time
            }
        }
    }

    private static func at(_ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(today.instant(at: WallTime(hour: hour, minute: minute), in: Fixtures.referenceCalendar))
    }

    private static func due(_ hour: Int, _ minute: Int = 0) -> Due { .floating(today, hour: hour, minute: minute) }

    private static func open(
        _ repository: FixtureRepository = makeRepository(), events: CalendarEventsModel? = nil
    ) async -> Window {
        let (lists, run) = makeLists(repository)
        let model = DayTimelineModel(
            lists: lists, calendarEvents: events, calendars: .fixed(Fixtures.referenceCalendar))
        #expect(await eventually { lists.today.phase == .content && lists.projects.hasLoaded })
        return Window(repository: repository, lists: lists, model: model, run: run)
    }

    // MARK: - The day

    @Test("The day shows Today's tasks and the events of the calendars the user shows")
    func day() async throws {
        let now = Fixtures.referenceDate
        func event(_ calendar: String) -> CalendarEvent {
            CalendarEvent(
                id: "event-\(calendar)", calendarID: calendar, calendarTitle: calendar, title: "Appointment",
                time: .timed(start: now, end: now.addingTimeInterval(3_600)))
        }
        let source = FixtureCalendarEventSource(
            access: .fullAccess, answer: .fullAccess,
            calendars: ["work", "hidden"].map { DeviceCalendar(id: $0, title: $0, sourceTitle: "Device") },
            events: [event("work"), event("hidden")])
        let events = CalendarEventsModel(
            store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true, hiddenCalendarIDs: ["hidden"])),
            source: source, now: { now })
        await events.show(through: Self.today, dayStartMinutes: 0, calendar: Fixtures.referenceCalendar)
        await events.refresh()
        let window = await Self.open(events: events)
        defer { window.run.cancel() }

        let day = try window.day()
        #expect(
            day.blocks.map(\.id) == [
                .task(T.standUpNotes.en), .event("event-work@\(Self.today)"), .task(T.longTitle.en),
                .task(T.tokyoCall.en),  // Tomorrow at 06:00 in Tokyo is today at 22:00 in Berlin.
            ])
        #expect(day.untimed.count == window.lists.today.tasks.count - 3)
        #expect(day.gaps.first == (try Self.at(12)..<Self.at(18)))
    }

    // MARK: - Changes

    @Test("Moving and resizing is one change of one task and one undo step")
    func moveAndUndo() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        var steps: [UndoAction] = []
        window.lists.undo.onPerform = { steps.append($0.action) }
        func others() async -> [TaskItem] {
            await window.repository.allTasks().filter { $0.id != T.longTitle.en }
        }
        let original = try await window.stored(T.longTitle.en)
        let before = await others()

        let edit = DayTimelineEdit(start: .at(try Self.at(14, 15)), length: .minutes(90))
        #expect(await window.model.apply(edit, to: original.id))
        var expected = original
        expected.due = Self.due(14, 15)
        expected.estimateMinutes = 90
        #expect(try await window.stored(original.id) == expected)
        #expect(steps == [.timeChanged])
        #expect(await others() == before)
        #expect(await window.shows(original.id, at: try Self.at(14, 15)..<Self.at(15, 45)))

        await window.lists.undo.undo()
        #expect(try await window.stored(original.id) == original)
    }

    @Test("A new length alone keeps the due date and is named as such")
    func resize() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        var steps: [UndoAction] = []
        window.lists.undo.onPerform = { steps.append($0.action) }
        #expect(await window.model.apply(DayTimelineEdit(length: .minutes(60)), to: T.longTitle.en))
        let task = try await window.stored(T.longTitle.en)
        #expect(task.due == Self.due(18) && task.estimateMinutes == 60)
        #expect(steps == [.durationChanged])
        // The same again changes nothing and is no undo step.
        #expect(await window.model.apply(DayTimelineEdit(length: .minutes(60)), to: T.longTitle.en) == false)
        #expect(steps.count == 1)
    }

    @Test("Offline a change is stored on the device, shown at once, and can be undone")
    func offline() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        await window.repository.setOffline(true)
        let edit = DayTimelineEdit(start: .at(try Self.at(13)))
        #expect(await window.model.apply(edit, to: T.callPlumber.en))
        #expect(await window.shows(T.callPlumber.en, at: try Self.at(13)..<Self.at(13, 30)))
        #expect(await window.repository.pendingCommands().map(\.taskID) == [T.callPlumber.en])
        #expect(window.lists.undo.failure == nil)
        await window.lists.undo.undo()
        #expect(await window.shows(T.callPlumber.en, at: nil))
        #expect(await window.repository.task(T.callPlumber.en)?.due == .allDay(Self.today))
    }

    @Test("A change that can't be stored is kept for Retry")
    func storageFailure() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        await window.repository.setFailure(.storageFailingOnce)
        let edit = DayTimelineEdit(start: .at(try Self.at(13)))
        #expect(await window.model.apply(edit, to: T.longTitle.en) == false)
        #expect(window.lists.undo.failure?.canRetry == true)
        #expect(await window.repository.task(T.longTitle.en)?.due == Self.due(18))
        await window.lists.undo.retry()
        #expect(await window.repository.task(T.longTitle.en)?.due == Self.due(13))
    }

    @Test("Two quick steps move or lengthen a task twice")
    func quickSteps() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let (model, id) = (window.model, T.longTitle.en)
        for step in [DayTimelineModel.Step.later, .longer] {
            let first = Task { await model.step(id, step) }
            let second = Task { await model.step(id, step) }
            #expect(await first.value)
            #expect(await second.value)
        }
        let task = try await window.stored(id)
        // No estimate counts as 30 minutes: 45, then 60.
        #expect(task.due == Self.due(18, 30) && task.estimateMinutes == 60)
        #expect(await window.model.step(id, .earlier))
        #expect(await window.model.step(id, .shorter))
        #expect(await window.repository.task(id)?.due == Self.due(18, 15))
        #expect(await window.repository.task(id)?.estimateMinutes == 45)
    }

    @Test("A step is offered only where it changes something")
    func canStep() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let day = try window.day()
        let task = try #require(day.blocks.compactMap(\.task).first { $0.id == T.longTitle.en })
        #expect(window.model.canStep(task, .later, in: day) && window.model.canStep(task, .shorter, in: day))
        var last = task
        last.due = Self.due(23, 45)
        last.estimateMinutes = 15
        #expect(!window.model.canStep(last, .later, in: day) && !window.model.canStep(last, .shorter, in: day))
        let untimed = try #require(day.untimed.first)
        #expect(!window.model.canStep(untimed, .later, in: day))
    }

    @Test("Only an open task this window's Today lists is changed")
    func foreignTask() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        await window.repository.setOffline(true)
        let edit = DayTimelineEdit(start: .at(try Self.at(13)))
        for id in [T.buyMilk.en, T.waterPlants.en, "unknown"] {
            #expect(await window.model.apply(edit, to: id) == false)
        }
        #expect(await window.repository.pendingCommands().isEmpty)
        #expect(window.lists.undo.latestUndo == nil && window.lists.undo.failure == nil)
    }

    @Test("A viewer's project is shown but not changed; an editor's task can be moved and sized")
    func sharedProjects() async throws {
        let sample = Fixtures.teamSample(.english)
        let viewed = ProjectID("fixture-en-family-calendar")
        let edited = ProjectID("fixture-en-renovation")
        func task(_ id: TaskID, in project: ProjectID) -> TaskItem {
            TaskItem(
                id: id, title: id.rawValue, due: Self.due(14), projectID: project, createdAt: Fixtures.referenceDate)
        }
        let window = await Self.open(
            FixtureRepository(
                projects: sample.data.projects,
                tasks: sample.data.tasks + [task("concert", in: viewed), task("paint", in: edited)],
                calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, team: sample.team))
        defer { window.run.cancel() }
        await window.repository.setOffline(true)
        let (model, team) = (window.model, window.lists.team)
        #expect(await eventually { team.isReadOnly(viewed) && team.team.isShared(edited) })
        let day = try window.day()
        let tasks = Dictionary(uniqueKeysWithValues: day.blocks.compactMap(\.task).map { ($0.id, $0) })
        let concert = try #require(tasks["concert"])
        let paint = try #require(tasks["paint"])
        let own = try #require(tasks[T.longTitle.en])

        #expect(!model.canReschedule(concert) && !model.canResize(concert))
        #expect(await model.apply(DayTimelineEdit(length: .minutes(60)), to: "concert") == false)
        #expect(await window.repository.pendingCommands().isEmpty)

        #expect(model.canReschedule(paint) && model.canResize(paint) && model.canResize(own))
        #expect(await model.apply(DayTimelineEdit(length: .minutes(60)), to: "paint"))
        #expect(try await window.stored("paint").estimateMinutes == 60)
        #expect(await window.repository.pendingCommands().count == 1)
    }

    // MARK: - Workspaces and projects

    @Test("The timeline keeps to the window's workspace, and so do its changes and its filter")
    func workspaces() async throws {
        let base = FixtureRepository(
            projects: [
                Project(id: "garden", name: "Garden", position: 1),
                Project(id: "website", name: "Website", position: 2, workspaceID: "ws-work"),
            ],
            tasks: [("beds", "garden", 13), ("ship", "website", 15)].map { id, project, hour in
                TaskItem(
                    id: TaskID(id), title: id, due: Self.due(hour), projectID: ProjectID(project),
                    createdAt: Fixtures.referenceDate)
            },
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner"),
                Workspace(id: "ws-work", name: "Work", role: "owner"),
            ])
        let lists = TaskLists(
            repository: WorkspaceScopedRepository(
                base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore())),
            toastDuration: .seconds(60), now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
        let run = Task { await lists.run() }
        defer { run.cancel() }
        let model = DayTimelineModel(
            lists: lists, calendarEvents: nil, calendars: .fixed(Fixtures.referenceCalendar))
        func shown() -> [DayTimeline.Block.ID] { model.timeline(at: Fixtures.referenceDate)?.blocks.map(\.id) ?? [] }

        #expect(await eventually { shown() == [.task("beds")] && lists.projects.project("garden") != nil })
        // The other workspace's task is neither shown as busy nor changed by its ID.
        #expect(model.timeline(at: Fixtures.referenceDate)?.projectIDs == ["garden"])
        #expect(await model.apply(DayTimelineEdit(length: .minutes(60)), to: "ship") == false)
        #expect(await base.task("ship")?.estimateMinutes == nil)
        model.filter = .project("garden")
        #expect(model.filter == .project("garden"))

        #expect(lists.workspaces.choose("ws-work"))
        #expect(model.filter == .all, "The choice belongs to the other workspace")
        #expect(await eventually { shown() == [.task("ship")] })
        #expect(await model.apply(DayTimelineEdit(length: .minutes(60)), to: "ship"))
        #expect(await base.task("ship")?.estimateMinutes == 60)
        #expect(await base.task("beds")?.estimateMinutes == nil)

        #expect(lists.workspaces.choose("ws-personal"))
        #expect(await eventually { shown() == [.task("beds")] && model.filter == .project("garden") })
    }

    @Test("A chosen project filters the titles; when it is archived every task is named again")
    func filter() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let model = window.model
        #expect(model.filterProjects(in: try window.day()).map(\.id) == [P.home.en, P.work.en])
        model.filter = .project(P.work.en)
        let day = try window.day()
        #expect(day.blocks.map(\.content).contains(.hiddenTask))
        #expect(day.blocks.compactMap(\.task?.id) == [T.standUpNotes.en, T.tokyoCall.en])
        #expect(day.untimed.allSatisfy { $0.projectID == P.work.en } && day.hiddenUntimedCount > 0)

        await window.repository.setArchived(true, of: P.work.en)
        #expect(await eventually { model.filter == .all })
    }

    // MARK: - The editor

    @Test("The editor starts from the task's time, or from the next free time, and writes nothing by itself")
    func draft() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        await window.repository.setOffline(true)
        let timed = window.model.draft(for: try await window.stored(T.longTitle.en))
        #expect(timed.hasTime && timed.minutes == nil && !timed.canSave)
        #expect(timed.start == (try Self.at(18)))
        #expect(await window.model.save(timed) == false)

        let plumber = try await window.stored(T.callPlumber.en)
        var free = window.model.draft(for: plumber)
        #expect(!free.hasTime && !free.canSave)
        #expect(free.start == (try Self.at(11)))
        #expect(window.model.draft(for: plumber, startingAt: try Self.at(20)).start == (try Self.at(20)))
        free.hasTime = true
        free.minutes = 45
        #expect(free.canSave && window.model.keepsDeadline(free))
        #expect(await window.repository.pendingCommands().isEmpty)
        #expect(await window.model.save(free))
        let saved = try await window.stored(T.callPlumber.en)
        #expect(saved.due == Self.due(11) && saved.estimateMinutes == 45)
    }

    @Test("Removing the time leaves the task due today and its duration as it is")
    func removeTime() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        #expect(await window.model.apply(DayTimelineEdit(length: .minutes(60)), to: T.longTitle.en))
        var draft = window.model.draft(for: try await window.stored(T.longTitle.en))
        draft.hasTime = false
        #expect(await window.model.save(draft))
        let task = try await window.stored(T.longTitle.en)
        #expect(task.due == .allDay(Self.today) && task.estimateMinutes == 60)
    }

    @Test("Saving writes only what was changed in the editor, over what another device changed")
    func staleDraft() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let task = try await window.stored(T.longTitle.en)
        var draft = window.model.draft(for: task)
        draft.minutes = 60
        var revision = task
        revision.due = Self.due(19)
        revision.deadline = Self.today.adding(days: 1)
        await window.repository.receiveRevision(revision)
        #expect(await window.shows(task.id, at: try Self.at(19)..<Self.at(19, 30)))
        #expect(await window.model.save(draft))
        let saved = try await window.stored(task.id)
        #expect(saved.due == Self.due(19) && saved.estimateMinutes == 60 && saved.deadline == revision.deadline)
    }

    @Test("Only an overdue repeating series takes its deadline along")
    func seriesDeadline() async {
        let window = await Self.open()
        defer { window.run.cancel() }
        func keeps(due: Due, rule: String?, _ change: (inout DayTimelineDraft) -> Void) -> Bool {
            let task = TaskItem(
                id: "t", title: "Water plants", due: due, deadline: Self.today, createdAt: Fixtures.referenceDate,
                serverFacts: TaskServerFacts(recurrence: rule))
            var draft = window.model.draft(for: task)
            change(&draft)
            return window.model.keepsDeadline(draft)
        }
        let yesterday = Due.allDay(Self.today.adding(days: -1))
        #expect(!keeps(due: yesterday, rule: "every day") { $0.hasTime = true })
        #expect(keeps(due: yesterday, rule: "every day") { $0.minutes = 60 })
        #expect(keeps(due: yesterday, rule: nil) { $0.hasTime = true })
        #expect(keeps(due: .allDay(Self.today), rule: "every day") { $0.hasTime = true })
    }

    @Test(
        "Typed minutes: whole numbers in any script; anything else can't be saved",
        arguments: [
            ("90", 90, true), (" 45 ", 45, true), ("٤٥", 45, true), ("1", 1, true), ("10080", 10_080, true),
            ("", nil, false), ("10081", 10_081, false), ("0", 0, false), ("-5", 0, false), ("30.5", 0, false),
            ("abc", 0, false),
        ] as [(String, Int?, Bool)])
    func typedMinutes(text: String, minutes: Int?, canSave: Bool) {
        let task = TaskItem(id: "t", title: "t", due: Self.due(9), createdAt: Fixtures.referenceDate)
        var draft = DayTimelineDraft(task: task, start: Fixtures.referenceDate, suggested: Fixtures.referenceDate)
        draft.typeMinutes(text)
        #expect(draft.minutes == minutes && draft.canSave == canSave)
    }

    @Test("A number too long to count is out of range, not a crash")
    func hugeNumber() {
        let task = TaskItem(id: "t", title: "t", estimateMinutes: 45, createdAt: Fixtures.referenceDate)
        var draft = DayTimelineDraft(task: task, start: nil, suggested: Fixtures.referenceDate)
        draft.typeMinutes(String(repeating: "9", count: 400))
        #expect(!draft.canSave && draft.minutes != 45)
        draft.typeMinutes("")
        #expect(draft.canSave && draft.edit == DayTimelineEdit(length: .minutes(nil)))
    }
}
