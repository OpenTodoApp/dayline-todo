import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")

private let berlin: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
}()

/// ``reminderNow`` is 2026-12-08, 11:00 in Berlin.
private let today = CalendarDay(year: 2026, month: 12, day: 8)
private let tomorrow = CalendarDay(year: 2026, month: 12, day: 9)
private let firedAt = reminderNow.adding(minutes: -1)

private func task(_ id: String = "t", due: Due? = .allDay(today), projectID: ProjectID? = nil) -> TaskItem {
    var task = reminderTask(id, projectID: projectID)
    task.due = due
    return task
}

private func relative(_ task: String = "t", fireAt: Date = firedAt) -> Reminder {
    timeReminder("r-\(task)", task: task, kind: .relative, fireAt: fireAt, offset: 0)
}

/// Which notifications offer Move to Tomorrow, and the due date it writes (issue #44).
@Suite("Move to Tomorrow: eligibility and timing")
struct ReminderMovePolicyTests {
    private let policy = ReminderMovePolicy(calendar: berlin)

    @Test("A task due today or overdue moves to tomorrow")
    func dueTodayOrBefore() {
        #expect(policy.movedDue(of: task(), from: relative(), at: reminderNow) == .allDay(tomorrow))
        let overdue = task(due: .allDay(today.adding(days: -5)))
        #expect(policy.movedDue(of: overdue, from: relative(), at: reminderNow) == .allDay(tomorrow))
    }

    @Test("A due date after today, or none, is never moved closer")
    func dueLater() {
        for due in [Due.allDay(tomorrow), .allDay(tomorrow.adding(days: 5)), nil] {
            #expect(policy.movedDue(of: task(due: due), from: relative(), at: reminderNow) == nil)
        }
    }

    @Test("Closed tasks, series and their occurrences are left out")
    func unsupportedTasks() {
        var series = task()
        series.serverFacts.recurrence = "every day"
        var occurrence = task()
        occurrence.serverFacts.seriesID = "series"
        occurrence.serverFacts.occurrenceDate = today
        var completed = task()
        completed.completedAt = reminderNow
        var deleted = task()
        deleted.deletedAt = reminderNow
        for task in [series, occurrence, completed, deleted] {
            #expect(policy.movedDue(of: task, from: relative(), at: reminderNow) == nil)
        }
    }

    @Test("Only a relative reminder follows the due date", arguments: [ReminderKind.absolute, .deadline, .arrive])
    func otherReminders(_ kind: ReminderKind) {
        let reminder = timeReminder("r-t", task: "t", kind: kind, fireAt: firedAt, offset: 0)
        #expect(policy.movedDue(of: task(), from: reminder, at: reminderNow) == nil)
    }

    @Test("A project the user may only view is left out")
    func viewer() {
        let shared = task(projectID: "shared")
        for (role, moves) in [(ProjectRole.viewer, false), (.editor, true)] {
            let team = Team(me: "u-me", memberships: [ProjectMembership(projectID: "shared", role: role)])
            let policy = ReminderMovePolicy(team: team, calendar: berlin)
            #expect((policy.movedDue(of: shared, from: relative(), at: reminderNow) != nil) == moves)
        }
    }

    @Test("The time and the zone are kept")
    func keepsTime() throws {
        let floating = task(due: .floating(today, hour: 14, minute: 30))
        #expect(
            policy.movedDue(of: floating, from: relative(), at: reminderNow)
                == .floating(tomorrow, hour: 14, minute: 30))
        // 20:00 in New York is 02:00 the next day in Berlin, so this is due on the 8th here.
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let zoned = task(due: .zoned(today.adding(days: -1), hour: 20, timeZone: newYork))
        #expect(
            policy.movedDue(of: zoned, from: relative(), at: reminderNow) == .zoned(today, hour: 20, timeZone: newYork))
    }

    @Test("A time in a zone this device does not know is ambiguous")
    func unknownZone() {
        let due = Due(date: today, time: WallTime(hour: 9, minute: 0), timeZoneIdentifier: "Nowhere/Invented")
        #expect(policy.movedDue(of: task(due: due), from: relative(), at: reminderNow) == nil)
    }

    @Test("Before the account's day start, tomorrow is the calendar's today")
    func dayStart() {
        // 02:00 in Berlin on the 9th; the account's day starts at 04:00.
        let night = reminderNow.adding(minutes: 15 * 60)
        let late = ReminderMovePolicy(dayStartMinutes: 240, calendar: berlin)
        #expect(late.movedDue(of: task(), from: relative(), at: night) == .allDay(tomorrow))
        #expect(late.movedDue(of: task(due: .allDay(tomorrow)), from: relative(), at: night) == nil)
        #expect(policy.movedDue(of: task(), from: relative(), at: night) == .allDay(tomorrow.adding(days: 1)))
    }

    @Test("Before the day start, a time that has passed on the calendar's day is not offered")
    func dayStartInThePast() {
        let late = ReminderMovePolicy(dayStartMinutes: 240, calendar: berlin)
        let early = task(due: .floating(today, hour: 1, minute: 30))
        // 00:30 in Berlin on the 9th: 01:30 is still ahead.
        #expect(
            late.movedDue(of: early, from: relative(), at: reminderNow.adding(minutes: 13.5 * 60))
                == .floating(tomorrow, hour: 1, minute: 30))
        // 02:00: due half an hour ago, so the reminder would never fire again.
        #expect(late.movedDue(of: early, from: relative(), at: reminderNow.adding(minutes: 15 * 60)) == nil)
    }

    @Test("A reminder whose new time has passed, or that has no offset, does not offer it")
    func newTimeOfReminder() {
        func reminder(_ offset: Int?) -> Reminder {
            timeReminder("r-t", task: "t", kind: .relative, fireAt: firedAt, offset: offset)
        }
        // 11:00 in Berlin. Due on the 9th at 09:00, a day ahead is 09:00 today.
        #expect(policy.movedDue(of: task(), from: reminder(-24 * 60), at: reminderNow) == nil)
        let afternoon = task(due: .floating(today, hour: 14, minute: 30))
        #expect(
            policy.movedDue(of: afternoon, from: reminder(-24 * 60), at: reminderNow)
                == .floating(tomorrow, hour: 14, minute: 30))
        #expect(policy.movedDue(of: afternoon, from: reminder(nil), at: reminderNow) == nil)
    }

    @Test("The notification offers it only for the tasks that can move")
    func category() async {
        let fireAt = reminderNow.adding(minutes: 5)
        var series = task("series")
        series.serverFacts.recurrence = "every day"
        let snapshot = ReminderSnapshot(
            tasks: [task(), series, task("later", due: .allDay(tomorrow))],
            reminders: ["t", "series", "later"].map { relative($0, fireAt: fireAt) })
        let scheduler = ReminderScheduler(center: FakeNotificationCenter(), now: { reminderNow })
        let wanted = scheduler.wanted(snapshot, showsTitles: false, account: owner, moves: policy)
        #expect(
            Dictionary(uniqueKeysWithValues: wanted.map { ($0.taskID, $0.category) }) == [
                "t": .reminderWithMove, "series": .reminder, "later": .reminder,
            ])
        // Without what the account allows, nothing offers it.
        #expect(
            scheduler.wanted(snapshot, showsTitles: false, account: owner).allSatisfy { $0.category == .reminder })
    }
}

@MainActor
@Suite("Move to Tomorrow: question and write")
struct ReminderMoveHandlerTests {
    private let center = FakeNotificationCenter()

    private func repository(
        _ tasks: [TaskItem] = [task()], reminders: [Reminder] = [relative()], team: Team = .none
    ) -> FixtureRepository {
        FixtureRepository(tasks: tasks, reminders: reminders, calendar: berlin, now: { reminderNow }, team: team)
    }

    private func handler(_ repository: any Repository, now: @escaping @Sendable () -> Date = { reminderNow })
        -> ReminderResponseHandler
    {
        let handler = ReminderResponseHandler(center: center, now: now, calendar: berlin)
        handler.follow(repository, account: owner)
        return handler
    }

    private func response(
        _ task: String = "t", account: AccountID? = owner, fireAt: Date = firedAt
    ) -> ReminderNotificationResponse {
        let request = ReminderNotificationRequest(
            reminderID: ReminderID("r-\(task)"), taskID: TaskID(task), fireAt: fireAt, title: nil, accountID: account,
            category: .reminderWithMove)
        return ReminderNotificationResponse(identifier: request.identifier, action: .moveToTomorrow, request: request)
    }

    /// The question a window of the account takes after the button.
    private func ask(_ handler: ReminderResponseHandler, _ task: String = "t") async throws -> ReminderMoveReview {
        #expect(await handler.handle(response(task)) == .reviewingMove(TaskID(task)))
        return try #require(handler.router.takeMove(for: .account(owner)))
    }

    private func confirm(
        _ review: ReminderMoveReview, _ handler: ReminderResponseHandler, _ undo: UndoCoordinator
    ) async -> ReminderMoveOutcome {
        await handler.confirmMove(review, in: .account(owner)) { command in
            await undo.perform(command, action: .scheduled(.tomorrow))
        }
    }

    @Test("The button asks and writes nothing; confirming writes once, and Undo restores the due date")
    func confirmAndUndo() async throws {
        let due = Due.floating(today, hour: 14, minute: 30)
        let repository = repository([task(due: due)])
        await repository.setOffline(true)
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        #expect(review.title == "Task t")
        #expect(review.movedDue == .floating(tomorrow, hour: 14, minute: 30))
        #expect(await repository.pendingCommands().isEmpty)
        #expect(handler.router.takeMove(for: .account(owner)) == nil, "One window asks")

        let request = try #require(response().request)
        center.deliver(request)
        await center.addSnooze(SnoozedReminderRequest(reminder: request, fireAt: reminderNow.adding(minutes: 10)))
        #expect(await confirm(review, handler, undo) == .moved)
        #expect(await repository.task("t")?.due == review.movedDue)
        #expect(await repository.pendingCommands().map(\.kind) == [.update])
        #expect(center.delivered.isEmpty && center.snoozes.isEmpty)
        #expect(undo.toast?.action == .scheduled(.tomorrow))

        let step = try #require(undo.toast?.id)
        _ = try await repository.undo(step)
        #expect(await repository.task("t")?.due == due)
    }

    @Test("A question is acted on once, and a second tap on the button after the move asks nothing")
    func duplicates() async throws {
        let repository = repository()
        await repository.setOffline(true)
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let first = try await ask(handler)
        // The button again before the answer: another window asks the same.
        let second = try await ask(handler)
        #expect(await confirm(first, handler, undo) == .moved)
        #expect(await confirm(first, handler, undo) == .alreadyAnswered)
        #expect(await confirm(second, handler, undo) == .alreadyAnswered)
        #expect(await handler.handle(response()) == .ignored(.cannotMove))
        #expect(handler.router.pendingMove == nil)
        #expect(handler.router.pendingTaskID == "t", "The task is shown instead")
        #expect(await repository.pendingCommands().count == 1)
    }

    @Test("Cancel writes nothing, and the question cannot be confirmed any more")
    func cancel() async throws {
        let repository = repository()
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        handler.router.cancelMove(review)
        #expect(handler.router.openMoves.isEmpty)
        #expect(await confirm(review, handler, undo) == .alreadyAnswered)
        #expect(await repository.task("t")?.due == .allDay(today))
    }

    @Test("A due change after confirmation wins over the reminder, even on Retry")
    func changedAtWrite() async throws {
        let repository = repository()
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        let stored = try #require(await repository.task("t"))
        var edited = stored
        edited.due = .allDay(today.adding(days: 3))
        let concurrent = try #require(Command.update(stored, to: edited))
        let result = await handler.confirmMove(review, in: .account(owner)) { command in
            do {
                _ = try await repository.perform(concurrent)
            } catch {
                Issue.record(error)
            }
            return await undo.perform(command, action: .scheduled(.tomorrow))
        }
        #expect(result == .notStored)
        #expect(undo.failure?.reason == .conflict)
        await undo.retry()
        #expect(await repository.task("t")?.due == edited.due)
        #expect(undo.toast == nil)
    }

    @Test("A task that changed while the question was open is not moved")
    func changedMeanwhile() async throws {
        let repository = repository()
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        let stored = try #require(await repository.task("t"))
        var edited = stored
        edited.due = .allDay(today.adding(days: -1))
        _ = try await repository.perform(try #require(Command.update(stored, to: edited)))
        #expect(await confirm(review, handler, undo) == .changed)
        #expect(await repository.task("t")?.due == edited.due)
        #expect(undo.toast == nil)
    }

    @Test("Confirming after the account's day has changed writes nothing: tomorrow is another day")
    func dayChanged() async throws {
        let repository = repository()
        let clock = MoveClock()
        let (handler, undo) = (handler(repository, now: { clock.now }), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        clock.set(reminderNow.adding(days: 1))
        #expect(await confirm(review, handler, undo) == .changed)
        #expect(await repository.task("t")?.due == .allDay(today))
    }

    @Test("Confirming in another time zone, where tomorrow is another day, writes nothing")
    func zoneChanged() async throws {
        // 00:30 on the 9th in Berlin, 18:30 on the 8th in New York.
        let night = reminderNow.adding(minutes: 13.5 * 60)
        let device = Mutex(berlin)
        let repository = repository()
        let handler = ReminderResponseHandler(
            center: center, now: { night }, calendars: CalendarProvider { device.withLock { $0 } })
        handler.follow(repository, account: owner)
        let undo = UndoCoordinator(repository: repository)
        let review = try await ask(handler)
        #expect(review.movedDue == .allDay(tomorrow.adding(days: 1)))

        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        device.withLock { $0.timeZone = newYork }
        #expect(await confirm(review, handler, undo) == .changed)
        #expect(await repository.task("t")?.due == .allDay(today))
    }

    @Test(
        "Dismissing this firing prevents a move, but dismissing a previous firing does not", arguments: [false, true])
    func dismissedFiring(current: Bool) async {
        var reminder = relative()
        reminder.dismissedAt = current ? firedAt : firedAt.addingTimeInterval(-1)
        let repository = repository(reminders: [reminder])
        let handler = handler(repository)
        let result = await handler.handle(response())
        #expect(result == (current ? .ignored(.cannotMove) : .reviewingMove("t")))
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Dismissing a reminder while the move question is open leaves the task alone")
    func dismissedDuringReview() async throws {
        let review = try await ask(handler(repository()))
        // A second snapshot models a dismissal synced from another device.
        var dismissed = relative()
        dismissed.dismissedAt = reminderNow
        let repository = repository(reminders: [dismissed])
        let handler = handler(repository)
        handler.router.ask(review)
        #expect(await confirm(review, handler, UndoCoordinator(repository: repository)) == .changed)
        #expect(await repository.task("t")?.due == .allDay(today))
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("A notification whose reminder moved, or a viewer's task, only opens the task")
    func staleOrReadOnly() async {
        let moved = handler(repository(reminders: [relative(fireAt: firedAt.adding(days: 1))]))
        #expect(await moved.handle(response()) == .ignored(.cannotMove))
        #expect(moved.router.openMoves.isEmpty && moved.router.pendingTaskID == "t")

        let team = Team(me: "u-me", memberships: [ProjectMembership(projectID: "shared", role: .viewer)])
        let viewer = handler(repository([task(projectID: "shared")], team: team))
        #expect(await viewer.handle(response()) == .ignored(.cannotMove))
        #expect(viewer.router.openMoves.isEmpty)
    }

    @Test("Another account, none, or a locked one asks nothing and drops an open question")
    func account() async throws {
        let repository = repository()
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        #expect(await handler.handle(response(account: other)) == .ignored(.otherAccount))
        #expect(await handler.handle(response(account: nil)) == .ignored(.otherAccount))
        #expect(handler.router.openMoves.isEmpty)

        // A window of another account never gets the question.
        #expect(await handler.handle(response()) == .reviewingMove("t"))
        #expect(handler.router.takeMove(for: .account(other)) == nil)
        #expect(handler.router.openMoves.isEmpty)

        let review = try await ask(handler)
        // Locking withholds the repository (`AppReminders.applyPrivacy`).
        handler.follow(nil, account: nil)
        #expect(handler.router.openMoves.isEmpty)
        #expect(await confirm(review, handler, undo) == .alreadyAnswered)
        #expect(await handler.handle(response()) == .ignored(.signedOut))
        // The same account opened again is another opening.
        handler.follow(repository, account: owner)
        #expect(await confirm(review, handler, undo) == .alreadyAnswered)
        #expect(await repository.task("t")?.due == .allDay(today))
    }

    @Test("A move that cannot be stored says so and leaves the notifications alone")
    func notStored() async throws {
        let repository = repository()
        let (handler, undo) = (handler(repository), UndoCoordinator(repository: repository))
        let review = try await ask(handler)
        await repository.setFailure(.throwing(.offline))
        #expect(await confirm(review, handler, undo) == .notStored)
        #expect(undo.failure != nil)
        #expect(!center.calls.contains("removeDelivered t"))
    }

    @Test("An encrypted title is not part of the question")
    func encryptedTitle() async throws {
        var encrypted = task()
        encrypted.title = "enc:v1:invented"
        let review = try await ask(handler(repository([encrypted])))
        #expect(review.title == nil)
    }

    @Test("Moving a task of a workspace that is not shown changes the count of the whole account")
    func countsAcrossWorkspaces() async throws {
        let base = FixtureRepository(
            projects: [
                Project(id: "home", name: "Home", workspaceID: "ws-home"),
                Project(id: "work", name: "Work", workspaceID: "ws-work"),
            ],
            tasks: [task("a", projectID: "home"), task("b", projectID: "work")],
            reminders: [relative("a"), relative("b")], calendar: berlin, now: { reminderNow },
            workspaces: [
                Workspace(id: "ws-home", name: "Home", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        let system = FakeBadgeSystem()
        let badge = AppBadgeModel(store: InMemoryAppBadgePreferencesStore(), system: system)
        badge.follow(base)
        #expect(await eventually { system.counts.last == 2 })

        // The window shows Home; the reminder is about a task in Work.
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let undo = UndoCoordinator(repository: scoped)
        let handler = handler(base)
        let review = try await ask(handler, "b")
        #expect(await confirm(review, handler, undo) == .moved)
        #expect(await eventually { system.counts.last == 1 })
        #expect(await base.task("a")?.due == .allDay(today))

        _ = try await scoped.undo(try #require(undo.toast?.id))
        #expect(await eventually { system.counts.last == 2 })
    }
}

/// A clock a test moves.
private final class MoveClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = reminderNow

    var now: Date { lock.withLock { date } }
    func set(_ date: Date) { lock.withLock { self.date = date } }
}
