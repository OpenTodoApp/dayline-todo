import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Scheduling one suggestion of Plan Today (issue #45) through the window's undo, and every
/// way it is skipped instead. Wednesday 11 March 2026, 11:00 in Berlin; the English sample
/// tasks and one event from 11:00 to 12:00.
@Suite("Today plan scheduling")
@MainActor
struct TodayPlanModelTests {
    private static let secret = "Secret appointment"

    private struct Window {
        let repository: FixtureRepository
        let lists: TaskLists
        let source: FixtureCalendarEventSource
        let events: CalendarEventsModel
        let model: TodayPlanModel
        let run: Task<Void, Never>

        @MainActor var plan: TodayPlan { model.plan(at: Fixtures.referenceDate) }

        /// The question for the first suggestion.
        @MainActor func proposal() throws -> TodayPlanModel.Proposal {
            let plan = plan
            let first = try #require(plan.choices.first)
            return try #require(model.proposal(for: first, in: plan))
        }
    }

    private static func event(_ hours: ClosedRange<Double>, calendar: String = "work") -> CalendarEvent {
        let start = Fixtures.referenceDate.addingTimeInterval(hours.lowerBound * 3_600)
        return CalendarEvent(
            id: "event-\(hours.lowerBound)-\(calendar)", itemIdentifier: secret, calendarID: calendar,
            calendarTitle: secret, title: secret,
            time: .timed(start: start, end: Fixtures.referenceDate.addingTimeInterval(hours.upperBound * 3_600)))
    }

    private static func open(
        access: CalendarAccess = .fullAccess, preferences: CalendarEventsPreferences = .init(isEnabled: true),
        events: [CalendarEvent] = [event(0...1)]
    ) async -> Window {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        let source = FixtureCalendarEventSource(
            access: access, answer: access,
            calendars: [
                DeviceCalendar(id: "work", title: "Work", sourceTitle: "Device"),
                DeviceCalendar(id: "hidden", title: "Hidden", sourceTitle: "Device"),
            ],
            events: events)
        let calendarEvents = CalendarEventsModel(
            store: InMemoryCalendarEventsPreferencesStore(preferences), source: source,
            now: { Fixtures.referenceDate })
        let model = TodayPlanModel(
            lists: lists, calendarEvents: calendarEvents, store: .transient(),
            calendars: .fixed(Fixtures.referenceCalendar))
        await model.refresh()
        #expect(await eventually { lists.today.phase == .content })
        return Window(
            repository: repository, lists: lists, source: source, events: calendarEvents, model: model, run: run)
    }

    @Test("A confirmed suggestion is one change and one undo step")
    func scheduleAndUndo() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        var steps: [UndoToast] = []
        window.lists.undo.onPerform = { steps.append($0) }
        let proposal = try window.proposal()
        #expect(proposal.slot.lowerBound == Fixtures.referenceDate.addingTimeInterval(3_600))
        let others = await window.repository.allTasks().filter { $0.id != proposal.task.id }

        let command = try #require(await window.model.command(for: proposal))
        #expect(await window.repository.task(proposal.task.id)?.due == proposal.task.due, "Checking writes nothing")
        #expect(await window.model.schedule(command))
        #expect(
            await window.repository.task(proposal.task.id)?.due
                == .floating(CalendarDay(year: 2026, month: 3, day: 11), hour: 12))
        #expect(steps.map(\.action) == [.scheduled(.today)])
        #expect(await window.repository.allTasks().filter { $0.id != proposal.task.id } == others)
        #expect(await eventually { window.plan.leftOut.timed > 0 && window.plan.choices.first?.id != proposal.task.id })

        await window.lists.undo.undo()
        #expect(await window.repository.task(proposal.task.id)?.due == proposal.task.due)
    }

    @Test("Offline the change is stored on the device, and can be undone")
    func offline() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        await window.repository.setOffline(true)
        let proposal = try window.proposal()
        let command = try #require(await window.model.command(for: proposal))
        #expect(await window.model.schedule(command))
        #expect(await window.repository.pendingCommands().map(\.taskID) == [proposal.task.id])
        #expect(window.lists.undo.failure == nil)
        await window.lists.undo.undo()
        #expect(await window.repository.task(proposal.task.id)?.due == proposal.task.due)
    }

    @Test("A change that can't be stored is kept for Retry")
    func storageFailure() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        let command = try #require(await window.model.command(for: proposal))
        await window.repository.setFailure(.storageFailingOnce)
        #expect(await window.model.schedule(command) == false)
        #expect(window.lists.undo.failure?.canRetry == true)
        #expect(await window.repository.task(proposal.task.id)?.due == proposal.task.due)
        await window.lists.undo.retry()
        #expect(await window.repository.task(proposal.task.id)?.due != proposal.task.due)
    }

    @Test("A cancelled check returns nothing, writes nothing and gives no reason")
    func cancellation() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        // On the main actor, so it is cancelled before it starts.
        let check = Task { await window.model.command(for: proposal) }
        check.cancel()
        #expect(await check.value == nil)
        #expect(window.model.skipped == nil && !window.model.isChecking)
        #expect(await window.repository.pendingCommands().isEmpty)
        #expect(await window.repository.task(proposal.task.id)?.due == proposal.task.due)
        #expect(window.lists.undo.latestUndo == nil)
    }

    @Test("A task changed or completed after the question is skipped", arguments: [true, false])
    func staleTask(completed: Bool) async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        if completed {
            try await window.repository.perform(.complete(proposal.task, at: Fixtures.referenceDate))
        } else {
            let edit = try #require(
                WhenPlanner(now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
                    .command(for: proposal.task, choice: .tomorrow))
            try await window.repository.perform(edit)
        }
        let due = await window.repository.task(proposal.task.id)?.due
        #expect(await window.model.command(for: proposal) == nil)
        #expect(window.model.skipped == .taskChanged)
        #expect(await window.repository.task(proposal.task.id)?.due == due)
    }

    @Test("A move within the same project invalidates a scheduling proposal", arguments: [true, false])
    func changedLocation(workspace: Bool) async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        var moved = try #require(await window.repository.task(proposal.task.id))
        if workspace {
            moved.workspaceID = WorkspaceID("other-workspace")
        } else {
            moved.parentID = TaskID("other-parent")
        }
        await window.repository.receiveRevision(moved)
        #expect(await window.model.command(for: proposal) == nil)
        #expect(window.model.skipped == .taskChanged)
        #expect(await window.repository.task(moved.id) == moved)
        #expect(window.lists.undo.latestUndo == nil)
    }

    @Test("Of two free gaps, only the one still available can be confirmed and undone")
    func twoGaps() async throws {
        let events = [Self.event(0...1), Self.event(1.5...2), Self.event(2.5...7)]
        let window = await Self.open(events: events)
        defer { window.run.cancel() }
        let noon = Fixtures.referenceDate.addingTimeInterval(3_600)
        let one = noon.addingTimeInterval(3_600)
        let first = noon..<noon.addingTimeInterval(1_800)
        let second = one..<one.addingTimeInterval(1_800)
        #expect(window.plan.freeTime == .known([first, second], slot: first))
        let stale = try window.proposal()
        window.source.setEvents(events + [Self.event(1...1.5)])
        #expect(await window.model.command(for: stale) == nil)
        #expect(window.model.skipped == .timeTaken)
        #expect(window.lists.undo.latestUndo == nil)

        let fresh = try window.proposal()
        #expect(fresh.task.id == stale.task.id)
        #expect(fresh.slot == second)
        let command = try #require(await window.model.command(for: fresh))
        #expect(await window.model.schedule(command))
        #expect(
            await window.repository.task(fresh.task.id)?.due
                == .floating(CalendarDay(year: 2026, month: 3, day: 11), hour: 13))
        await window.lists.undo.undo()
        #expect(await window.repository.task(fresh.task.id)?.due == stale.task.due)
        #expect(window.lists.undo.latestUndo == nil)
    }

    @Test("A time taken by a new event is skipped, and the plan moves on")
    func staleTime() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        window.source.setEvents([Self.event(0...1), Self.event(1.25...2)])
        #expect(await window.model.command(for: proposal) == nil)
        #expect(window.model.skipped == .timeTaken)
        let next = try window.proposal()
        #expect(next.slot.lowerBound == Fixtures.referenceDate.addingTimeInterval(2 * 3_600))
        #expect(window.model.skipped == nil, "A new question clears the reason")
    }

    @Test("Access lost after the question skips it and leaves the workload")
    func accessLost() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        let proposal = try window.proposal()
        window.source.setAccess(.denied)
        #expect(await window.model.command(for: proposal) == nil)
        #expect(window.model.skipped == .timeTaken)
        #expect(window.plan.freeTime == .unavailable(.needsAccess(.denied)))
    }

    @Test("Denied access: the workload, nothing to schedule and no question from the system")
    func deniedAccess() async throws {
        let window = await Self.open(access: .denied)
        defer { window.run.cancel() }
        let plan = window.plan
        #expect(plan.freeTime == .unavailable(.needsAccess(.denied)))
        #expect(plan.workload.count == window.lists.today.buckets.count)
        let first = try #require(plan.choices.first)
        #expect(window.model.proposal(for: first, in: plan) == nil)
        #expect(window.source.requestCount == 0 && window.source.reads.isEmpty)
    }

    @Test("Calendar events turned off: nothing is read")
    func turnedOff() async {
        let window = await Self.open(preferences: CalendarEventsPreferences())
        defer { window.run.cancel() }
        #expect(window.plan.freeTime == .unavailable(.off))
        #expect(window.source.reads.isEmpty && window.source.requestCount == 0)
    }

    @Test("Only the calendars the user shows count")
    func hiddenCalendar() async {
        let window = await Self.open(
            preferences: CalendarEventsPreferences(isEnabled: true, hiddenCalendarIDs: ["hidden"]),
            events: [Self.event(0...1), Self.event(1...6, calendar: "hidden")])
        defer { window.run.cancel() }
        #expect(window.plan.freeTime.slot?.lowerBound == Fixtures.referenceDate.addingTimeInterval(3_600))
    }

    @Test("Nothing of an event but its time reaches the plan or the change")
    func privacy() async throws {
        let window = await Self.open()
        defer { window.run.cancel() }
        var text = ""
        dump(window.plan, to: &text)
        let proposal = try window.proposal()
        dump(proposal, to: &text)
        dump(try #require(await window.model.command(for: proposal)), to: &text)
        #expect(!text.contains(Self.secret))
    }

    @Test("The hours and the time per task are kept on the device")
    func constraintsAreKept() throws {
        let name = "today-plan-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = TodayPlanConstraintsStore.userDefaults(defaults)
        #expect(store.load() == TodayPlanConstraints())
        let lists = TaskLists(repository: makeRepository())
        let model = TodayPlanModel(lists: lists, calendarEvents: nil, store: store)
        model.constraints.taskMinutes = 45
        #expect(TodayPlanModel(lists: lists, calendarEvents: nil, store: store).constraints.taskMinutes == 45)
    }
}
