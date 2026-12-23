import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")
/// When the reminders of ``notification(_:task:category:)`` fired.
private let firedAt = reminderNow.adding(minutes: -1)

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private func date(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

/// The notification of `task`'s reminder `reminder`.
private func notification(
    _ reminder: String = "r", task: String = "t", category: ReminderNotificationCategory = .reminder
) -> ReminderNotificationRequest {
    ReminderNotificationRequest(
        reminderID: ReminderID(reminder), taskID: TaskID(task), fireAt: firedAt,
        title: "Buy milk", accountID: owner, category: category)
}

private func response(
    _ action: ReminderNotificationAction, _ request: ReminderNotificationRequest, snoozed: Bool = false
) -> ReminderNotificationResponse {
    let identifier =
        snoozed ? SnoozedReminderRequest(reminder: request, fireAt: reminderNow).identifier : request.identifier
    return ReminderNotificationResponse(identifier: identifier, action: action, request: request)
}

/// Show task titles, as the app's settings hold it.
@MainActor
private final class TitlesSwitch {
    var isOn = false
}

/// How often the handler asked for a reschedule.
@MainActor
private final class Counter {
    var count = 0
}

/// Snooze on a reminder notification (issue #336): Snooze 10 Min, Snooze 1 Hour and Tomorrow
/// Morning schedule the notification again on this device only; opening or completing the
/// task removes it.
@Suite("Reminder snooze")
@MainActor
struct ReminderSnoozeTests {
    private let center = FakeNotificationCenter()
    private let repository = FixtureRepository(
        tasks: [reminderTask("t"), reminderTask("u"), reminderTask("done", completed: true)],
        reminders: [("r", "t"), ("r1", "t"), ("r2", "u")].map { timeReminder($0.0, task: $0.1, fireAt: firedAt) },
        now: { reminderNow })

    /// Titles are on, as for the notifications below, which show "Buy milk".
    private func handler(calendar: Calendar = calendar("Europe/Berlin")) -> ReminderResponseHandler {
        let handler = ReminderResponseHandler(
            center: center, showsTitles: { true }, now: { reminderNow }, calendar: calendar)
        handler.follow(repository, account: owner)
        return handler
    }

    @Test("Ten minutes and an hour count from now")
    func later() {
        let now = date("2026-12-08T10:00:00Z")
        let berlin = calendar("Europe/Berlin")
        #expect(ReminderSnoozeChoice.tenMinutes.fireDate(after: now, calendar: berlin) == date("2026-12-08T10:10:00Z"))
        #expect(ReminderSnoozeChoice.oneHour.fireDate(after: now, calendar: berlin) == date("2026-12-08T11:00:00Z"))
    }

    @Test(
        "Tomorrow Morning is 09:00 on the next calendar day, in the device's time zone",
        arguments: [
            // 11:00 in Berlin → 09:00 Berlin the next day.
            ("Europe/Berlin", "2026-12-08T10:00:00Z", "2026-12-09T08:00:00Z"),
            // 23:30 in Berlin: still the next day, not the day after.
            ("Europe/Berlin", "2026-12-08T22:30:00Z", "2026-12-09T08:00:00Z"),
            // 00:30 in Berlin: a new day has begun, so tomorrow is the day after it.
            ("Europe/Berlin", "2026-12-08T23:30:00Z", "2026-12-10T08:00:00Z"),
            // The night summer time begins: 09:00 is CEST.
            ("Europe/Berlin", "2027-03-27T19:00:00Z", "2027-03-28T07:00:00Z"),
            ("America/Los_Angeles", "2026-12-08T10:00:00Z", "2026-12-09T17:00:00Z"),
            ("UTC", "2026-12-08T10:00:00Z", "2026-12-09T09:00:00Z"),
        ])
    func tomorrowMorning(_ zone: String, _ now: String, _ expected: String) {
        #expect(
            ReminderSnoozeChoice.tomorrowMorning.fireDate(after: date(now), calendar: calendar(zone)) == date(expected))
    }

    @Test("Each choice has its button, and each button its choice")
    func buttons() {
        for choice in ReminderSnoozeChoice.allCases {
            #expect(choice.action.snooze == choice)
        }
        #expect(ReminderSnoozeChoice.morning.hour == 9 && ReminderSnoozeChoice.morning.minute == 0)
    }

    @Test("A snoozed notification keeps the reminder's content and reads back the same")
    func snoozedUserInfo() throws {
        let request = notification(category: .reminderWithoutComplete)
        let snoozed = SnoozedReminderRequest(reminder: request, fireAt: reminderNow.adding(minutes: 10))
        #expect(snoozed.identifier == "opentodo.snooze.a1/YWNjb3VudC1h.r")
        #expect(SnoozedReminderRequest.isSnoozeIdentifier(snoozed.identifier))
        #expect(!ReminderNotificationRequest.isReminderIdentifier(snoozed.identifier), "The scheduler never removes it")
        #expect(ReminderNotificationRequest(userInfo: snoozed.userInfo) == request)
        #expect(SnoozedReminderRequest(userInfo: snoozed.userInfo) == snoozed)
        #expect(SnoozedReminderRequest(userInfo: request.userInfo) == nil)
    }

    @Test("A snooze schedules the notification again on this device and writes nothing", arguments: [false, true])
    func snooze(fromSnoozed: Bool) async throws {
        let handler = handler()
        let request = notification()
        let outcome = await handler.handle(response(.snoozeTenMinutes, request, snoozed: fromSnoozed))
        #expect(outcome == .snoozed("t", until: reminderNow.adding(minutes: 10)))
        #expect(
            center.snoozes == [
                SnoozedReminderRequest(
                    reminder: request, fireAt: reminderNow.adding(minutes: 10), choice: .tenMinutes)
            ])
        #expect(await repository.pendingCommands().isEmpty, "Nothing goes to the server")
        #expect(await repository.task("t")?.completedAt == nil)

        // Snoozed again: the one snoozed notification moves.
        _ = await handler.handle(response(.snoozeOneHour, request, snoozed: true))
        #expect(center.snoozes.map(\.fireAt) == [reminderNow.adding(minutes: 60)])
        _ = await handler.handle(response(.snoozeTomorrowMorning, request, snoozed: true))
        #expect(center.snoozes.map(\.fireAt) == [date("2026-12-09T08:00:00Z")])
        #expect(await repository.pendingCommands().isEmpty)
    }

    /// Finding D-2: the delivered notification was written while titles were on; Show task
    /// titles is off when it is snoozed, so the snoozed one shows neither title nor project.
    @Test("A snooze follows Show task titles as it is now, not as it was when the reminder was written")
    func snoozeFollowsTitles() async throws {
        let titles = TitlesSwitch()
        let handler = ReminderResponseHandler(
            center: center, showsTitles: { titles.isOn }, now: { reminderNow }, calendar: calendar("Europe/Berlin"))
        handler.follow(repository, account: owner)
        var request = notification()
        request.project = .named("Errands")
        request.due = .allDay(CalendarDay(year: 2026, month: 12, day: 8))

        _ = await handler.handle(response(.snoozeTenMinutes, request))
        let hidden = try #require(center.snoozes.first)
        #expect(hidden.reminder.title == nil)
        #expect(hidden.reminder.project == nil)
        #expect(hidden.reminder.due == request.due, "The due time stays, as on every reminder without titles")
        #expect(hidden.identifier == SnoozedReminderRequest(reminder: request, fireAt: reminderNow).identifier)
        #expect(hidden.reminder.category == request.category)

        titles.isOn = true
        _ = await handler.handle(response(.snoozeOneHour, request, snoozed: true))
        #expect(center.snoozes.map(\.reminder) == [request], "With titles on it keeps what it showed")
    }

    /// Finding D-7: iOS keeps the 64 notifications that fire first and drops the rest, which
    /// could be the snooze the user just asked for.
    @Test("A snooze with 64 notifications pending makes room: the reminder that fires last goes")
    func snoozeMakesRoom() async throws {
        let pending = (0..<ReminderSelection.limit).map { index in
            ReminderNotificationRequest(
                reminderID: ReminderID("p\(index)"), taskID: "u", fireAt: reminderNow.adding(minutes: Double(index + 1)),
                title: nil, accountID: owner)
        }
        center.setPending(pending.map(PendingReminderNotification.init))
        let reschedules = Counter()
        let handler = ReminderResponseHandler(
            center: center, reschedule: { reschedules.count += 1 }, showsTitles: { true }, now: { reminderNow },
            calendar: calendar("Europe/Berlin"))
        handler.follow(repository, account: owner)

        _ = await handler.handle(response(.snoozeTomorrowMorning, notification()))

        #expect(center.pendingRequests == Array(pending.dropLast()))
        #expect(center.snoozes.count == 1)
        #expect(reschedules.count == 1, "The schedule is planned again with the snooze counted")

        // Snoozed again: it replaces itself, so nothing more makes room.
        _ = await handler.handle(response(.snoozeOneHour, notification(), snoozed: true))
        #expect(center.pendingRequests.count == ReminderSelection.limit - 1)
        #expect(center.snoozes.count == 1)
    }

    @Test("With room to spare, a snooze removes nothing")
    func snoozeWithRoom() async {
        let handler = handler()
        _ = await handler.handle(response(.snoozeTenMinutes, notification()))
        #expect(!center.calls.contains { $0.hasPrefix("remove") })
        #expect(center.snoozes.count == 1)
    }

    @Test("A completed, deleted or unknown task, or another account's, is not snoozed")
    func notSnoozed() async {
        let handler = handler()
        #expect(
            await handler.handle(response(.snoozeTenMinutes, notification(task: "done"))) == .alreadyCompleted("done"))
        #expect(await handler.handle(response(.snoozeTenMinutes, notification(task: "gone"))) == .ignored(.taskGone))
        let other = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow, title: nil, accountID: AccountID(rawValue: "b"))
        #expect(await handler.handle(response(.snoozeTenMinutes, other)) == .ignored(.otherAccount))
        #expect(center.snoozes.isEmpty)
    }

    @Test(
        "A reminder that is gone, dismissed or moved since its notification was shown is not snoozed",
        arguments: [
            [Reminder](),
            [timeReminder("r", task: "t", fireAt: firedAt, deleted: true)],
            [timeReminder("r", task: "t", fireAt: firedAt, dismissedAt: reminderNow)],
            // Snoozed on the web, or the due date or the occurrence moved: it fires by itself.
            [timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 9))],
            [timeReminder("r", task: "t", fireAt: nil)],
            [timeReminder("another", task: "t", fireAt: firedAt)],
        ])
    func reminderChanged(_ reminders: [Reminder]) async {
        let handler = ReminderResponseHandler(center: center, now: { reminderNow })
        handler.follow(
            FixtureRepository(tasks: [reminderTask("t")], reminders: reminders, now: { reminderNow }), account: owner)
        #expect(await handler.handle(response(.snoozeOneHour, notification())) == .ignored(.reminderChanged))
        #expect(center.snoozes.isEmpty)
        #expect(!center.calls.contains { $0.hasPrefix("remove") })
    }

    @Test("A dismissal of an earlier firing does not stop a snooze")
    func dismissedBefore() async {
        let reminder = timeReminder("r", task: "t", fireAt: firedAt, dismissedAt: firedAt.adding(minutes: -30))
        let handler = ReminderResponseHandler(center: center, now: { reminderNow })
        handler.follow(
            FixtureRepository(tasks: [reminderTask("t")], reminders: [reminder], now: { reminderNow }), account: owner)
        _ = await handler.handle(response(.snoozeTenMinutes, notification()))
        #expect(center.snoozes.map(\.reminder.reminderID) == ["r"])
    }

    @Test("Complete used just before a switch, also away and back, writes nothing", .timeLimit(.minutes(1)))
    func completeAcrossSwitch() async {
        for returns in [false, true] {
            let gate = WriteGate()
            let base = FixtureRepository(tasks: [reminderTask("t")], now: { reminderNow })
            let held = FailingWritesRepository(
                base: base, afterRead: { _ in await gate.pass() }, fails: { _ in false })
            let b = FixtureRepository(tasks: [reminderTask("t")], now: { reminderNow })
            let handler = ReminderResponseHandler(center: center, now: { reminderNow })
            handler.follow(held, account: owner)
            let complete = Task { await handler.handle(response(.complete, notification())) }
            await gate.reached()
            handler.follow(nil, account: nil)
            handler.follow(b, account: AccountID(rawValue: "account-b"))
            if returns { handler.follow(base, account: owner) }
            await gate.open()
            #expect(await complete.value == .ignored(.otherAccount))
            #expect(await base.task("t")?.isCompleted == false)
            #expect(await b.task("t")?.isCompleted == false)
        }
    }

    @Test("Opening the task removes its snoozed notifications, only its own")
    func openRemoves() async {
        let handler = handler()
        _ = await handler.handle(response(.snoozeTenMinutes, notification("r1", task: "t")))
        _ = await handler.handle(response(.snoozeTenMinutes, notification("r2", task: "u")))
        #expect(center.snoozes.count == 2)
        // Its detail opened in the app.
        await handler.taskOpened(TaskRef("t", owner: .account(AccountID(rawValue: "b"))))
        #expect(center.snoozes.count == 2)
        await handler.taskOpened(TaskRef("t", owner: .account(owner)))
        #expect(center.snoozes.map(\.taskID) == ["u"])
        // The notification's Open (or a tap), the snoozed one included.
        #expect(await handler.handle(response(.open, notification("r2", task: "u"), snoozed: true)) == .opened("u"))
        #expect(center.snoozes.isEmpty)
    }

    @Test("Completing the task from a notification removes its snoozed notification")
    func completeRemoves() async {
        let handler = handler()
        _ = await handler.handle(response(.snoozeOneHour, notification()))
        #expect(center.snoozes.count == 1)
        #expect(await handler.handle(response(.complete, notification(), snoozed: true)) == .completed("t"))
        #expect(center.snoozes.isEmpty)
        #expect(await repository.task("t")?.completedAt != nil)
    }

    @Test("Committed changes prune the snoozes of closed tasks when no reminder is left to schedule")
    func coordinatorPrunesSnoozes() async throws {
        let kept = reminderTask("keep")
        let completed = reminderTask("complete")
        let purged = reminderTask("purge")
        let repository = FixtureRepository(
            tasks: [kept, completed, purged],
            reminders: ["keep", "complete", "purge"].map { timeReminder($0, task: $0, fireAt: firedAt) },
            now: { reminderNow })
        let source = RepositoryReminderSource(repository: repository)
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        coordinator.follow(source, account: owner)
        await coordinator.waitUntilIdle()

        for task in [kept, completed, purged] {
            let request = notification(task.id.rawValue, task: task.id.rawValue)
            await center.addSnooze(SnoozedReminderRequest(reminder: request, fireAt: reminderNow.adding(minutes: 10)))
        }
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(Set(center.snoozes.map(\.taskID)) == [kept.id, completed.id, purged.id])
        #expect(center.pendingRequests.isEmpty)

        let queueReads = center.calls.filter { $0 == "pending" }.count
        _ = try await repository.perform(.complete(completed, at: reminderNow))
        await repository.simulatePurge(of: purged.id)
        #expect(await eventually { center.snoozes.map(\.taskID) == [kept.id] })
        #expect(center.calls.filter { $0 == "pending" }.count == queueReads)
    }
}

/// The buttons and the coordinator on one notification centre, as `AppReminders` connects them.
/// A launch and an account switch take every pending notification away and bring back what
/// belongs to the account, and a button can be used at any moment of it (issues #44 and #60).
@Suite("Reminder snooze in turn with the coordinator")
@MainActor
struct ReminderSnoozeOrderTests {
    private let center = FakeNotificationCenter()
    private let repository = FixtureRepository(
        tasks: [reminderTask("t")], reminders: [timeReminder("r", task: "t", fireAt: firedAt)], now: { reminderNow })
    private let coordinator: ReminderCoordinator
    private let handler: ReminderResponseHandler

    init() {
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }),
            settings: ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
                center: center))
        self.coordinator = coordinator
        handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) }, showsTitles: { true },
            now: { reminderNow }, calendar: calendar("Europe/Berlin"))
    }

    /// Opens `account` with `repository`, or closes the open one, as `AppReminders.follow` does.
    private func follow(
        _ repository: FixtureRepository?, _ account: AccountID?, holders: Set<AccountID> = [owner, other]
    ) {
        coordinator.follow(
            repository.map { RepositoryReminderSource(repository: $0) }, account: account, holdingSnoozesOf: holders)
        handler.follow(repository, account: account)
    }

    @Test("A snooze whose button started the app survives the launch's removal", .timeLimit(.minutes(1)))
    func coldStart() async {
        let gate = WriteGate()
        center.beforeRemoveAll.withLock { $0 = { await gate.pass() } }
        let snooze = Task { await handler.handle(response(.snoozeTenMinutes, notification())) }
        follow(repository, owner)
        await gate.reached()
        #expect(await staysTrue { center.snoozes.isEmpty }, "It waits for its turn")
        await gate.open()
        #expect(await snooze.value == .snoozed("t", until: reminderNow.adding(minutes: 10)))
        #expect(center.snoozes.map(\.fireAt) == [reminderNow.adding(minutes: 10)])
        #expect(center.snoozes.map(\.reminder.accountID) == [owner])
    }

    @Test("A snooze the system takes while its account closes waits for that account", .timeLimit(.minutes(1)))
    func switchDuringSnooze() async {
        follow(repository, owner)
        await coordinator.waitUntilIdle()
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        let snooze = Task { await handler.handle(response(.snoozeOneHour, notification())) }
        await gate.reached()
        // B has the same task and reminder IDs: nothing of A may land there.
        let ofB = FixtureRepository(
            tasks: [reminderTask("t")], reminders: [timeReminder("r", task: "t", fireAt: firedAt)],
            now: { reminderNow })
        follow(nil, nil)
        follow(ofB, other)
        await gate.open()
        _ = await snooze.value
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)

        follow(nil, nil)
        follow(repository, owner)
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == [reminderNow.adding(minutes: 60)])
        #expect(center.snoozes.map(\.reminder.accountID) == [owner])
    }

    @Test("A snooze the system takes while its account signs out is gone", .timeLimit(.minutes(1)))
    func signOutDuringSnooze() async {
        follow(repository, owner)
        await coordinator.waitUntilIdle()
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        let snooze = Task { await handler.handle(response(.snoozeOneHour, notification())) }
        await gate.reached()
        follow(nil, nil, holders: [other])
        await gate.open()
        _ = await snooze.value
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        follow(repository, owner)
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
    }

    @Test("A launch that opens the task does not bring its snooze back", .timeLimit(.minutes(1)))
    func openedAtLaunch() async {
        let until = reminderNow.adding(minutes: 30)
        await center.addSnooze(SnoozedReminderRequest(reminder: notification(), fireAt: until))
        let gate = WriteGate()
        center.beforeRemoveAll.withLock { $0 = { await gate.pass() } }
        follow(repository, owner)
        await gate.reached()
        // Its detail is on screen while the launch still holds the snooze.
        let opened = Task { await handler.taskOpened(TaskRef("t", owner: .account(owner))) }
        #expect(await staysTrue { center.snoozes.count == 1 })
        await gate.open()
        await opened.value
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
    }
}
