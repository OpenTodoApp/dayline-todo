import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")

/// A notification of `task`'s reminder "r", scheduled for `account`.
private func notification(
    task: String = "t", account: AccountID? = owner, category: ReminderNotificationCategory = .reminder
) -> ReminderNotificationRequest {
    ReminderNotificationRequest(
        reminderID: "r", taskID: TaskID(task), fireAt: reminderNow.adding(minutes: -1), title: nil,
        accountID: account, category: category)
}

private func response(
    _ action: ReminderNotificationAction, _ request: ReminderNotificationRequest
) -> ReminderNotificationResponse {
    ReminderNotificationResponse(identifier: request.identifier, action: action, request: request)
}

/// "t" with the subtask "sub" (open) and "done" (completed earlier); "series" repeats;
/// "gone" is deleted.
private func repository(keepsOpenSubtasks: Bool = false) -> FixtureRepository {
    var series = reminderTask("series")
    series.serverFacts.recurrence = "every day"
    var sub = reminderTask("sub")
    sub.parentID = "t"
    var done = reminderTask("done", completed: true)
    done.parentID = "t"
    return FixtureRepository(
        tasks: [reminderTask("t"), sub, done, series, reminderTask("gone", deleted: true)],
        now: { reminderNow }, keepsOpenSubtasks: keepsOpenSubtasks)
}

/// The day of ``reminderNow`` in the test's calendar.
private let reminderToday = CalendarDay(reminderNow, in: .current)

/// "series", due today and repeating daily, with the relative reminder "r" at `fireAt`.
@MainActor
private func seriesRepository(reminderAt fireAt: Date, dismissed: Bool = false) async -> FixtureRepository {
    var series = reminderTask("series")
    series.serverFacts.recurrence = "every day"
    series.due = .allDay(reminderToday)
    let repository = FixtureRepository(
        tasks: [series],
        reminders: [
            timeReminder(
                "r", task: "series", kind: .relative, fireAt: fireAt, offset: 0,
                dismissedAt: dismissed ? fireAt : nil)
        ],
        now: { reminderNow })
    await repository.setOccurrenceDates([reminderToday.adding(days: 1)], of: "series")
    return repository
}

/// What the handler did after a completion, in order.
private final class Steps: Sendable {
    let log = Mutex<[String]>([])
    func add(_ step: String) { log.withLock { $0.append(step) } }
    var all: [String] { log.withLock { $0 } }
}

@MainActor
private func makeHandler(
    _ repository: (any Repository)?, account: AccountID? = owner,
    center: FakeNotificationCenter = FakeNotificationCenter(), steps: Steps = Steps()
) -> ReminderResponseHandler {
    let handler = ReminderResponseHandler(
        center: center, reschedule: { steps.add("reschedule") }, now: { reminderNow })
    handler.follow(repository, account: account) { steps.add("sync") }
    return handler
}

@Suite("Reminder notification categories and content")
struct ReminderNotificationCategoryTests {
    @Test("Four categories, registered once: with Complete, also with Move to Tomorrow, without Complete, Open alone")
    func categories() {
        #expect(ReminderNotificationCategory.allCases.map(\.rawValue).count == 4)
        #expect(Set(ReminderNotificationCategory.allCases.map(\.rawValue)).count == 4)
        #expect(
            ReminderNotificationCategory.reminder.actions == [
                .complete, .snoozeOneHour, .snoozeTenMinutes, .snoozeTomorrowMorning, .open,
            ])
        #expect(
            ReminderNotificationCategory.reminderWithMove.actions == [
                .complete, .snoozeOneHour, .moveToTomorrow, .snoozeTenMinutes, .snoozeTomorrowMorning, .open,
            ])
        #expect(
            ReminderNotificationCategory.reminderWithoutComplete.actions == [
                .snoozeOneHour, .snoozeTenMinutes, .snoozeTomorrowMorning, .open,
            ])
        // A follow-up's (issue #239): nothing to write, nothing to snooze. Its identifier is
        // the one reminders without Complete had before issue #336.
        #expect(ReminderNotificationCategory.openOnly.actions == [.open])
        #expect(ReminderNotificationCategory.openOnly.rawValue == "opentodo.category.reminder.open-only")
        #expect(ReminderNotificationCategory(canComplete: false) == .reminderWithoutComplete)
        #expect(ReminderNotificationCategory(canComplete: true) == .reminder)
        #expect(ReminderNotificationCategory(canComplete: true, canMoveToTomorrow: true) == .reminderWithMove)
        #expect(ReminderNotificationCategory(canComplete: false, canMoveToTomorrow: true) == .reminderWithoutComplete)
        // Move to Tomorrow asks in the app, on an unlocked device (issue #44).
        #expect(ReminderNotificationAction.moveToTomorrow.opensApp)
        #expect(ReminderNotificationAction.moveToTomorrow.requiresUnlock)
        #expect(ReminderNotificationAction.moveToTomorrow.snooze == nil)
        #expect(ReminderNotificationAction.open.opensApp)
        #expect(!ReminderNotificationAction.complete.opensApp)
        #expect(ReminderNotificationAction.complete.requiresUnlock)
        // A snooze runs in the background without unlocking: it only moves a notification
        // on this device (issue #336).
        for snooze in [ReminderNotificationAction.snoozeTenMinutes, .snoozeOneHour, .snoozeTomorrowMorning] {
            #expect(!snooze.opensApp)
            #expect(!snooze.requiresUnlock)
            #expect(snooze.snooze != nil)
        }
        #expect(ReminderNotificationAction.complete.snooze == nil)
        #expect(ReminderNotificationAction.open.snooze == nil)
        // Never confused with a notification identifier.
        for action in ReminderNotificationAction.allCases {
            #expect(!ReminderNotificationRequest.isReminderIdentifier(action.rawValue))
        }
    }

    @Test("One set holds every category: the time reminders' everywhere, the location ones on iPhone")
    func registeredTogether() {
        let timeReminders = Set(ReminderNotificationCategory.allCases.map(\.rawValue))
        let iPhone = AppNotificationCategory.all(locationReminders: true).map(\.identifier)
        #expect(
            Set(iPhone)
                == timeReminders.union([
                    LocationNotificationRequest.categoryIdentifier,
                    LocationNotificationRequest.categoryWithoutDoneIdentifier,
                ]))
        #expect(Set(iPhone).count == iPhone.count)
        #expect(Set(AppNotificationCategory.all(locationReminders: false).map(\.identifier)) == timeReminders)
    }

    @Test("The Watch reads the identifiers and keys the iPhone writes")
    func watchReadsTheSameNotification() {
        #expect(WatchReminderResponse.identifierPrefix == ReminderNotificationRequest.identifierPrefix)
        #expect(WatchReminderResponse.taskIDKey == ReminderNotificationRequest.UserInfoKey.taskID)
        // Issue #60: the Watch reads the account a notification names from the same key.
        #expect(WatchReminderResponse.accountIDKey == ReminderNotificationRequest.UserInfoKey.accountID)
        // Issue #10: and the occurrence of a repeating task it reminds of.
        #expect(WatchReminderResponse.dueDateKey == ReminderNotificationRequest.UserInfoKey.dueDate)
        // Issue #81: and which of two tasks with the ID it is about.
        #expect(WatchReminderResponse.namesakeKey == ReminderNotificationRequest.UserInfoKey.namesake)
        #expect(WatchReminderResponse.completeAction == ReminderNotificationAction.complete.rawValue)
        #expect(WatchReminderResponse.openAction == ReminderNotificationAction.open.rawValue)
        #expect(WatchReminderResponse.snoozeIdentifierPrefix == SnoozedReminderRequest.identifierPrefix)
        let request = notification()
        let snoozed = SnoozedReminderRequest(reminder: request, fireAt: reminderNow.adding(minutes: 10))
        for (identifier, userInfo) in [(request.identifier, request.userInfo), (snoozed.identifier, snoozed.userInfo)] {
            for action in ReminderNotificationAction.allCases {
                let watch = WatchReminderResponse(
                    identifier: identifier, actionIdentifier: action.rawValue, isDefaultAction: false,
                    userInfo: userInfo)
                // The snoozes are background actions: they run on the iPhone, never on the Watch.
                let expected: WatchReminderResponse? =
                    switch action {
                    case .open: .open("t")
                    case .complete: .complete("t")
                    case .snoozeTenMinutes, .snoozeOneHour, .snoozeTomorrowMorning: nil
                    // The Watch has no question to ask, so it must never write (issue #44).
                    case .moveToTomorrow: nil
                    }
                #expect(watch == expected)
            }
        }
    }

    @Test(
        "A repeating task's notification has Complete only from a relative reminder of a dated occurrence (issue #221)"
    )
    func repeatingTask() {
        var undated = reminderTask("undated")
        undated.serverFacts.recurrence = "every day"
        var series = reminderTask("series")
        series.serverFacts.recurrence = "every day"
        series.due = .allDay(reminderToday)
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t"), undated, series],
            reminders: [
                timeReminder("r1", task: "t", fireAt: reminderNow.adding(minutes: 5)),
                timeReminder("r2", task: "undated", kind: .relative, fireAt: reminderNow.adding(minutes: 6), offset: 0),
                timeReminder("r3", task: "series", kind: .relative, fireAt: reminderNow.adding(minutes: 7), offset: 0),
                timeReminder("r4", task: "series", fireAt: reminderNow.adding(minutes: 8)),
                timeReminder("r5", task: "series", kind: .deadline, fireAt: reminderNow.adding(minutes: 9), offset: 0),
            ])
        let wanted = ReminderScheduler(center: FakeNotificationCenter(), now: { reminderNow })
            .wanted(snapshot, showsTitles: false, account: owner)
        #expect(
            wanted.map(\.category) == [
                .reminder, .reminderWithoutComplete, .reminder, .reminderWithoutComplete, .reminderWithoutComplete,
            ])
        #expect(wanted.map(\.accountID) == [owner, owner, owner, owner, owner])
    }

    @Test("The user info carries the account and the category, and reads back the same")
    func userInfoRoundTrip() {
        let request = notification(category: .reminderWithoutComplete)
        #expect(request.userInfo[ReminderNotificationRequest.UserInfoKey.accountID] == owner.rawValue)
        #expect(ReminderNotificationRequest(userInfo: request.userInfo) == request)
    }

    @Test("A notification of a build before issue #27 reads without an account and is replaced")
    func olderNotification() async {
        let request = notification()
        var info = request.userInfo
        info[ReminderNotificationRequest.UserInfoKey.accountID] = nil
        info[ReminderNotificationRequest.UserInfoKey.category] = nil
        let older = ReminderNotificationRequest(userInfo: info)
        #expect(older?.accountID == nil)
        #expect(older?.category == .reminder)

        let center = FakeNotificationCenter()
        let wanted = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow.adding(minutes: 5), title: nil, accountID: owner)
        var stale = wanted
        stale.accountID = nil
        center.setPending([PendingReminderNotification(stale)])
        let snapshot = ReminderSnapshot(
            tasks: [reminderTask("t")], reminders: [timeReminder("r", task: "t", fireAt: wanted.fireAt)])
        let plan = await ReminderScheduler(center: center, now: { reminderNow })
            .reschedule(snapshot, showsTitles: false, account: owner)
        // The unidentified request must go before scheduling the account's own reminder.
        #expect(plan.remove == [stale.identifier])
        #expect(stale.identifier != wanted.identifier)
        #expect(plan.add.map(\.identifier) == [wanted.identifier])
        #expect(center.pendingRequests.map(\.accountID) == [owner])
    }

    @Test("The coordinator schedules every notification for the account it follows")
    @MainActor
    func coordinatorAccount() async {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        let source = FakeReminderSource(
            ReminderSnapshot(
                tasks: [reminderTask("t")],
                reminders: [timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 5))]))
        coordinator.follow(source, account: owner)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.accountID) == [owner])
        coordinator.follow(nil, account: owner)
        #expect(coordinator.account == nil)
    }
}

@MainActor
@Suite("Reminder notification responses")
struct ReminderResponseHandlerTests {
    @Test("Tapping the notification, or Open, asks the first window to show the task")
    func open() async {
        let handler = makeHandler(repository())
        #expect(await handler.handle(response(.open, notification())) == .opened("t"))
        #expect(handler.router.pendingTaskID == "t")
        #expect(handler.router.take(for: .account(owner)) == "t")
        #expect(handler.router.take(for: .account(owner)) == nil)
    }

    @Test("A window that gained focus cannot take another account's reminder")
    func focusChangesBeforeOpen() async {
        let handler = makeHandler(repository())
        #expect(await handler.handle(response(.open, notification())) == .opened("t"))
        #expect(handler.router.pending == TaskRef("t", owner: .account(owner)))
        #expect(handler.router.take(for: .account(other)) == nil)
        #expect(handler.router.take(for: .account(owner)) == nil)
    }

    @Test("Complete completes the task and its open subtasks through the repository, at one time")
    func complete() async {
        let repository = repository()
        let center = FakeNotificationCenter()
        let other = notification(task: "t")
        center.deliver(other)
        let steps = Steps()
        let handler = makeHandler(repository, center: center, steps: steps)
        #expect(await handler.handle(response(.complete, notification())) == .completed("t"))
        #expect(await repository.task("t")?.completedAt == reminderNow)
        #expect(await repository.task("sub")?.completedAt == reminderNow)
        // Completed earlier: left as it was.
        #expect(await repository.task("done")?.completedAt == reminderNow.adding(minutes: -5))
        // The task's delivered reminders go, the pending ones are rescheduled, then a sync
        // run takes the completion to the server.
        #expect(center.delivered.isEmpty)
        #expect(center.calls == ["removeDelivered t"])
        #expect(steps.all == ["reschedule", "sync"])
        // Nothing to open.
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("Completing a task preserves another owner's notifications with the same task ID")
    func cleanupByOwner() async {
        let center = FakeNotificationCenter()
        let foreign = notification(account: other)
        center.deliver(foreign)
        let snooze = SnoozedReminderRequest(reminder: foreign, fireAt: reminderNow.adding(minutes: 10))
        await center.addSnooze(snooze)
        let handler = makeHandler(repository(), center: center)
        #expect(await handler.handle(response(.complete, notification())) == .completed("t"))
        #expect(center.delivered == [foreign.identifier])
        #expect(center.snoozes == [snooze])
    }

    @Test("Complete goes into the outbox as commands with inverses: undo reopens what it completed")
    func completeHasInverse() async throws {
        let repository = repository(keepsOpenSubtasks: true)
        // Offline, so the change stays in the outbox where the test can see it.
        await repository.setOffline(true)
        let handler = makeHandler(repository)
        #expect(await handler.handle(response(.complete, notification())) == .completed("t"))
        let commands = await repository.pendingCommands()
        // The account keeps open subtasks: only the task.
        #expect(commands.map(\.kind) == [.complete])
        #expect(commands.map(\.taskID) == ["t"])
        #expect(await repository.task("sub")?.isCompleted == false)
        _ = try await repository.undo(try #require(commands.first).id)
        #expect(await repository.task("t")?.isCompleted == false)
    }

    @Test("A completion that cannot be stored reports it and reschedules nothing")
    func notStored() async {
        let repository = repository()
        await repository.setFailure(.throwing(.offline))
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)
        #expect(await handler.handle(response(.complete, notification())) == .ignored(.notStored))
        #expect(steps.all.isEmpty)
    }

    @Test("A task completed already writes nothing more")
    func alreadyCompleted() async {
        let repository = repository()
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)
        #expect(await handler.handle(response(.complete, notification(task: "done"))) == .alreadyCompleted("done"))
        #expect(await repository.task("done")?.completedAt == reminderNow.adding(minutes: -5))
        #expect(steps.all == ["reschedule", "sync"])
    }

    @Test("A deleted or unknown task is not touched")
    func taskGone() async {
        let repository = repository()
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)
        #expect(await handler.handle(response(.complete, notification(task: "gone"))) == .ignored(.taskGone))
        #expect(await handler.handle(response(.complete, notification(task: "unknown"))) == .ignored(.taskGone))
        #expect(await repository.task("gone")?.completedAt == nil)
        #expect(steps.all.isEmpty)
    }

    @Test("A repeating task without a date is refused as in the list: nothing is written")
    func repeatingTask() async {
        let repository = repository()
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)
        #expect(await handler.handle(response(.complete, notification(task: "series"))) == .ignored(.cannotComplete))
        #expect(await repository.task("series")?.isCompleted == false)
        #expect(steps.all.isEmpty)
    }

    @Test("Dismissing the reminder does not advance the occurrence", arguments: [false, true])
    func repeatingOccurrence(dismissed: Bool) async throws {
        let request = notification(task: "series")
        let repository = await seriesRepository(reminderAt: request.fireAt, dismissed: dismissed)
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)

        #expect(await handler.handle(response(.complete, request)) == .completed("series"))
        #expect(await repository.task("series")?.isCompleted == false)
        #expect(await repository.task("series")?.due == .allDay(reminderToday.adding(days: 1)))
        #expect(await repository.task(TaskID("series:\(reminderToday)"))?.completedAt == reminderNow)
        #expect(steps.all == ["reschedule", "sync"])
    }

    @Test("A notification whose occurrence moved on (its reminder fires at another time now) writes nothing")
    func repeatingOccurrenceMoved() async {
        let request = notification(task: "series")
        let repository = await seriesRepository(reminderAt: request.fireAt.adding(days: 1))
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)

        #expect(await handler.handle(response(.complete, request)) == .ignored(.occurrenceMoved))
        #expect(await repository.task("series")?.due == .allDay(reminderToday))
        #expect(steps.all.isEmpty)
    }

    @Test("Complete whose occurrence another completion took first is an occurrence that moved on (C-3)")
    func repeatingOccurrenceTaken() async {
        let request = notification(task: "series")
        let base = await seriesRepository(reminderAt: request.fireAt)
        let repository = FailingWritesRepository(base: base, error: CommandError.occurrenceMoved("series")) { _ in
            true
        }
        let steps = Steps()
        let handler = makeHandler(repository, steps: steps)

        #expect(await handler.handle(response(.complete, request)) == .ignored(.occurrenceMoved))
        #expect(await base.task("series")?.due == .allDay(reminderToday))
        #expect(steps.all.isEmpty)
    }

    @Test("Another account's notification neither opens nor completes anything")
    func otherAccount() async {
        let repository = repository()
        let handler = makeHandler(repository)
        #expect(await handler.handle(response(.open, notification(account: other))) == .ignored(.otherAccount))
        #expect(await handler.handle(response(.complete, notification(account: other))) == .ignored(.otherAccount))
        // A notification without an account (scheduled by a build before issue #27).
        #expect(await handler.handle(response(.complete, notification(account: nil))) == .ignored(.otherAccount))
        #expect(await repository.task("t")?.isCompleted == false)
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("Signed out (or fixture data): nothing is acted on")
    func signedOut() async {
        let handler = makeHandler(nil, account: nil)
        #expect(await handler.handle(response(.open, notification())) == .ignored(.signedOut))
        let withoutRepository = makeHandler(nil, account: owner)
        #expect(withoutRepository.account == nil)
        #expect(await withoutRepository.handle(response(.complete, notification())) == .ignored(.signedOut))
    }

    @Test("Not one of this client's notifications, or unreadable: ignored")
    func notReminder() async {
        let handler = makeHandler(repository())
        let request = notification()
        #expect(
            await handler.handle(ReminderNotificationResponse(identifier: "other.1", action: .open, request: request))
                == .ignored(.notReminder))
        let unreadable = ReminderNotificationResponse(identifier: request.identifier, action: .open, request: nil)
        #expect(await handler.handle(unreadable) == .ignored(.notReminder))
    }

    @Test("Cold start: a response that arrives before the account is known waits for it")
    func coldStart() async throws {
        let sleeper = ManualSleeper()
        let repository = repository()
        let handler = ReminderResponseHandler(
            center: FakeNotificationCenter(), now: { reminderNow }, sleep: sleeper.clock.sleep)
        let open = Task { await handler.handle(response(.open, notification())) }
        let complete = Task { await handler.handle(response(.complete, notification())) }
        try await waitUntil { sleeper.pending.count == 2 }
        #expect(await repository.task("t")?.isCompleted == false)
        handler.follow(repository, account: owner)
        #expect(await open.value == .opened("t"))
        #expect(await complete.value == .completed("t"))
        #expect(handler.router.pendingTaskID == "t")
        #expect(await repository.task("t")?.isCompleted == true)
    }

    @Test("Cold start while signed out: the waiting response is dropped")
    func coldStartSignedOut() async throws {
        let sleeper = ManualSleeper()
        let handler = ReminderResponseHandler(
            center: FakeNotificationCenter(), now: { reminderNow }, sleep: sleeper.clock.sleep)
        let open = Task { await handler.handle(response(.open, notification())) }
        try await waitUntil { sleeper.pending.count == 1 }
        handler.follow(nil, account: nil)
        #expect(await open.value == .ignored(.signedOut))
        #expect(handler.router.pendingTaskID == nil)
    }

    /// Finding B-4: the account's database cannot be opened (or the account list cannot be
    /// read before the first unlock), so the app never says which account is open. A button
    /// waits a while for it, then gives up instead of waiting until the system ends the app.
    @Test("A button used while the account's data never opens gives up after ten seconds")
    func accountNeverKnown() async throws {
        let sleeper = ManualSleeper()
        let center = FakeNotificationCenter()
        let handler = ReminderResponseHandler(center: center, now: { reminderNow }, sleep: sleeper.clock.sleep)
        let complete = Task { await handler.handle(response(.complete, notification())) }
        let snooze = Task { await handler.handle(response(.snoozeTenMinutes, notification())) }
        try await waitUntil { sleeper.pending.count == 2 }
        try #require(sleeper.pending == [.seconds(10), .seconds(10)], "Both buttons wait, ten seconds at most")

        sleeper.fire()

        #expect(await complete.value == .ignored(.accountUnavailable))
        #expect(await snooze.value == .ignored(.accountUnavailable))
        #expect(center.snoozes.isEmpty)
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("The account that opens within the wait is acted on, and its timer ends")
    func accountKnownInTime() async throws {
        let sleeper = ManualSleeper()
        let repository = repository()
        let handler = ReminderResponseHandler(
            center: FakeNotificationCenter(), now: { reminderNow }, sleep: sleeper.clock.sleep)
        let complete = Task { await handler.handle(response(.complete, notification())) }
        try await waitUntil { sleeper.pending.count == 1 }
        try #require(sleeper.pending == [.seconds(10)])

        handler.follow(repository, account: owner)

        #expect(await complete.value == .completed("t"))
        #expect(sleeper.pending.isEmpty, "The timer is cancelled once the account is known")
        // Known from now on: the next button does not wait.
        #expect(await handler.handle(response(.open, notification())) == .opened("t"))
        #expect(sleeper.pending.isEmpty)
    }

    @Test("After a wait that gave up, a later button waits again and acts once the account opens")
    func waitsAgainAfterGivingUp() async throws {
        let sleeper = ManualSleeper()
        let repository = repository()
        let handler = ReminderResponseHandler(
            center: FakeNotificationCenter(), now: { reminderNow }, sleep: sleeper.clock.sleep)
        let first = Task { await handler.handle(response(.open, notification())) }
        try await waitUntil { sleeper.pending.count == 1 }
        try #require(sleeper.pending.count == 1)
        sleeper.fire()
        #expect(await first.value == .ignored(.accountUnavailable))

        let second = Task { await handler.handle(response(.open, notification())) }
        try await waitUntil { sleeper.pending.count == 1 }
        try #require(sleeper.pending.count == 1)
        handler.follow(repository, account: owner)
        #expect(await second.value == .opened("t"))
    }

    @Test("Tapping a location notification opens its task through the same router, only while signed in")
    func openLocationNotification() async {
        let request = LocationNotificationRequest(
            reminderID: "r", taskID: "t", direction: .arrive, firedAt: reminderNow, title: nil, placeName: nil)
        let handler = makeHandler(repository())
        #expect(
            await handler.openLocationNotification(identifier: request.identifier, taskID: "t", accountID: owner) == .opened("t"))
        #expect(handler.router.take(for: .account(owner)) == "t")
        #expect(
            await handler.openLocationNotification(identifier: request.identifier, taskID: "t", accountID: nil)
                == .ignored(.otherAccount))
        #expect(handler.router.take(for: .account(owner)) == nil)
        // A time reminder's identifier, or no task: not a location notification to open.
        #expect(
            await handler.openLocationNotification(identifier: notification().identifier, taskID: "t", accountID: owner)
                == .ignored(.notReminder))
        #expect(
            await handler.openLocationNotification(identifier: request.identifier, taskID: nil, accountID: owner)
                == .ignored(.notReminder))
        let signedOut = makeHandler(nil, account: nil)
        #expect(
            await signedOut.openLocationNotification(identifier: request.identifier, taskID: "t", accountID: owner)
                == .ignored(.signedOut))
        #expect(signedOut.router.pendingTaskID == nil)
    }

    @Test("Tapping a team notification opens its task, only in the account it names (issue #159)")
    func openTeamNotification() async {
        let request = TeamNotificationRequest(kind: .assigned, taskID: "t", title: nil, accountID: owner, at: reminderNow)
        let handler = makeHandler(repository())
        #expect(
            await handler.openTeamNotification(identifier: request.identifier, taskID: "t", accountID: owner)
                == .opened("t"))
        #expect(handler.router.take(for: .account(owner)) == "t")
        #expect(
            await handler.openTeamNotification(identifier: notification().identifier, taskID: "t", accountID: owner)
                == .ignored(.notReminder))
        #expect(
            await handler.openTeamNotification(
                identifier: request.identifier, taskID: "t", accountID: AccountID(rawValue: "someone-else"))
                == .ignored(.otherAccount))
        #expect(
            await handler.openTeamNotification(identifier: request.identifier, taskID: "t", accountID: nil)
                == .ignored(.otherAccount))
        let signedOut = makeHandler(nil, account: nil)
        #expect(
            await signedOut.openTeamNotification(identifier: request.identifier, taskID: "t", accountID: owner)
                == .ignored(.signedOut))
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("Another account, or sign-out, forgets a task that was waiting to be shown")
    func accountChangeClearsRoute() async {
        let repository = repository()
        let handler = makeHandler(repository)
        #expect(await handler.handle(response(.open, notification())) == .opened("t"))
        // The same account again (a new token) keeps it.
        handler.follow(repository, account: owner)
        #expect(handler.router.pendingTaskID == "t")
        handler.follow(nil, account: nil)
        #expect(handler.router.pendingTaskID == nil)
        handler.follow(repository, account: owner)
        #expect(await handler.handle(response(.open, notification())) == .opened("t"))
        handler.follow(FixtureRepository(), account: other)
        #expect(handler.router.pendingTaskID == nil)
    }
}

/// ``ReminderResponseHandler/follow(session:)`` with the live ``AccountSession``.
@MainActor
@Suite("Reminder responses with an account session")
struct ReminderResponseSessionTests {
    private func session(_ fixture: AccountFixture, repository: FixtureRepository, log: TargetLog) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { _, _, _ in
            OpenedRepository(repository: repository, sync: log.target)
        }
    }

    @Test("Signed in: acts on the stored account's notifications and syncs after completing")
    func signedIn() async {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult())
        let repository = repository()
        let log = TargetLog()
        let session = session(fixture, repository: repository, log: log)
        let handler = ReminderResponseHandler(center: FakeNotificationCenter(), now: { reminderNow })
        handler.follow(session: session)
        #expect(handler.account == stored.id)
        #expect(await handler.handle(response(.complete, notification(account: stored.id))) == .completed("t"))
        #expect(log.refreshes == 1)
        #expect(await handler.handle(response(.open, notification(account: other))) == .ignored(.otherAccount))
    }

    @Test("Waiting for Sign in again: the completion is stored, but no request leaves the device")
    func needsSignIn() async {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let repository = repository()
        let log = TargetLog()
        let session = session(fixture, repository: repository, log: log)
        let handler = ReminderResponseHandler(center: FakeNotificationCenter(), now: { reminderNow })
        handler.follow(session: session)
        #expect(await handler.handle(response(.complete, notification(account: stored.id))) == .completed("t"))
        #expect(await repository.task("t")?.isCompleted == true)
        #expect(log.refreshes == 0)
    }

    @Test("No session (fixture data): nothing is acted on")
    func noSession() async {
        let handler = ReminderResponseHandler(center: FakeNotificationCenter(), now: { reminderNow })
        handler.follow(session: nil)
        #expect(await handler.handle(response(.open, notification())) == .ignored(.signedOut))
    }
}
