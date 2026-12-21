import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")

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
        reminderID: ReminderID(reminder), taskID: TaskID(task), fireAt: reminderNow.adding(minutes: -1),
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
        tasks: [reminderTask("t"), reminderTask("u"), reminderTask("done", completed: true)], now: { reminderNow })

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
        #expect(snoozed.identifier == "opentodo.snooze.r")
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
        #expect(center.snoozes == [SnoozedReminderRequest(reminder: request, fireAt: reminderNow.adding(minutes: 10))])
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
        #expect(hidden.identifier == "opentodo.snooze.r")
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

    @Test("A snooze the system takes only after a switch is removed again", .timeLimit(.minutes(1)))
    func snoozeAcrossSwitch() async {
        let handler = handler()
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        let snooze = Task { await handler.handle(response(.snoozeTenMinutes, notification())) }
        await gate.reached()
        handler.follow(nil, account: nil)
        await center.removeAllReminders()
        handler.follow(FixtureRepository(tasks: [reminderTask("t")]), account: AccountID(rawValue: "account-b"))
        await gate.open()
        #expect(await snooze.value == .ignored(.otherAccount))
        #expect(center.snoozes.isEmpty)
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

    @Test("After a reschedule, snoozes of tasks no longer open are removed")
    func schedulerPrunes() async {
        let scheduler = ReminderScheduler(center: center, now: { reminderNow })
        for (reminder, task) in [("r1", "t"), ("r2", "u"), ("r3", "gone")] {
            await center.addSnooze(
                SnoozedReminderRequest(
                    reminder: notification(reminder, task: task), fireAt: reminderNow.adding(minutes: 10)))
        }
        let snapshot = ReminderSnapshot(tasks: [reminderTask("t"), reminderTask("u", completed: true)])
        #expect(await scheduler.removeSnoozes(notIn: snapshot) == ["opentodo.snooze.r2", "opentodo.snooze.r3"])
        #expect(center.snoozes.map(\.taskID) == ["t"])
        // Nothing stale: no call.
        let calls = center.calls.count
        #expect(await scheduler.removeSnoozes(notIn: snapshot).isEmpty)
        #expect(center.calls.count == calls)
        // A reschedule never removes a snooze of an open task.
        _ = await scheduler.reschedule(snapshot, showsTitles: false, account: owner)
        #expect(center.snoozes.map(\.taskID) == ["t"])
    }

    @Test("Committed changes prune closed snooze tasks even when the scheduling snapshot stays empty")
    func coordinatorPrunesSnoozes() async throws {
        let kept = reminderTask("keep")
        let completed = reminderTask("complete")
        let purged = reminderTask("purge")
        let repository = FixtureRepository(tasks: [kept, completed, purged], now: { reminderNow })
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
        #expect(try await source.reminderSnapshot() == ReminderSnapshot())
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(Set(center.snoozes.map(\.taskID)) == [kept.id, completed.id, purged.id])

        let queueReads = center.calls.filter { $0 == "pending" }.count
        _ = try await repository.perform(.complete(completed, at: reminderNow))
        await repository.simulatePurge(of: purged.id)
        #expect(await eventually { center.snoozes.map(\.taskID) == [kept.id] })
        #expect(try await source.reminderSnapshot() == ReminderSnapshot())
        #expect(center.calls.filter { $0 == "pending" }.count == queueReads)
    }
}
