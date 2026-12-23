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
/// When the reminder "fired" did.
private let firedAt = reminderNow.adding(minutes: -1)

/// An account's data, read as the app reads it while the test lets it.
private final class InterruptedSource: ReminderSource {
    let fails = Mutex(false)
    private let base: RepositoryReminderSource

    init(_ repository: FixtureRepository) {
        base = RepositoryReminderSource(repository: repository, calendars: .fixed(berlin))
    }

    func reminderSnapshot() async throws -> ReminderSnapshot {
        guard !fails.withLock({ $0 }) else { throw CocoaError(.fileReadUnknown) }
        return try await base.reminderSnapshot()
    }

    func reminderMovePolicy() async -> ReminderMovePolicy? { await base.reminderMovePolicy() }
}

extension ReminderNotificationRequest {
    /// The same request with nothing but its title and project gone.
    fileprivate var untitled: ReminderNotificationRequest {
        var request = self
        request.title = nil
        request.project = nil
        return request
    }
}

extension SnoozedReminderRequest {
    fileprivate var untitled: SnoozedReminderRequest {
        var snooze = self
        snooze.reminder = reminder.untitled
        return snooze
    }
}

/// Show Task Titles turned off while the account's data cannot be read (issue #44). What is
/// pending must not name a task on the Lock Screen until a read works again. Connected as in
/// `AppReminders`, with titles and Time Sensitive on.
@Suite("Titles turned off while the account can't be read (issue #44)", .timeLimit(.minutes(1)))
@MainActor
struct ReminderTitlesOffTests {
    private let center: FakeNotificationCenter
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator
    private let handler: ReminderResponseHandler
    private let repository: FixtureRepository
    private let source: InterruptedSource

    /// "Buy milk" reminded a minute ago and "Call Alex" will in five, both in "Errands".
    init() {
        func task(_ id: String, _ title: String, hour: Int, minute: Int) -> TaskItem {
            var task = reminderTask(id, title: title, projectID: "p")
            task.due = .floating(today, hour: hour, minute: minute)
            return task
        }
        let repository = FixtureRepository(
            projects: [Project(id: "p", name: "Errands")],
            tasks: [task("milk", "Buy milk", hour: 10, minute: 59), task("call", "Call Alex", hour: 11, minute: 5)],
            reminders: [
                timeReminder("fired", task: "milk", kind: .relative, fireAt: firedAt, offset: 0),
                timeReminder("next", task: "call", kind: .relative, fireAt: reminderNow.adding(minutes: 5), offset: 0),
            ],
            calendar: berlin, now: { reminderNow })
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(
                ReminderPreferences(isEnabled: true, showsTitles: true, allowsTimeSensitive: true)),
            center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        self.repository = repository
        self.center = center
        self.settings = settings
        self.coordinator = coordinator
        source = InterruptedSource(repository)
        handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) },
            showsTitles: { settings.preferences.showsTitles }, now: { reminderNow }, calendar: berlin)
    }

    private func setFails(_ fails: Bool) {
        source.fails.withLock { $0 = fails }
    }

    /// Opens the account, snoozes "Buy milk" for ten minutes, and lets every later read fail.
    private func openThenFail() async throws {
        coordinator.follow(source, account: owner, holdingSnoozesOf: [owner])
        handler.follow(repository, account: owner)
        let delivered = ReminderNotificationRequest(
            reminderID: "fired", taskID: "milk", fireAt: firedAt, title: "Buy milk", accountID: owner,
            category: .reminderWithMove, due: .floating(today, hour: 10, minute: 59), project: .named("Errands"),
            isTimeSensitive: true)
        await handler.handle(
            ReminderNotificationResponse(
                identifier: delivered.identifier, action: .snoozeTenMinutes, request: delivered))
        await coordinator.waitUntilIdle()

        #expect(center.snoozes.map(\.reminder) == [delivered])
        let next = try #require(center.pendingRequests.first)
        #expect(center.pendingRequests.count == 1)
        #expect(next.title == "Call Alex")
        #expect(next.project == .named("Errands"))
        #expect(next.category == .reminderWithMove)
        #expect(next.isTimeSensitive)
        setFails(true)
    }

    /// What was written to or removed from the system since `count` calls.
    private func changes(since count: Int) -> [String] {
        center.calls.dropFirst(count).filter { $0 != "pending" }
    }

    @Test("What is pending loses title and project at once, and nothing else, with one write each")
    func turnedOff() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        var before = center.calls.count
        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        // Whole requests: identifier, time, account, due date, buttons and Time Sensitive stay.
        #expect(center.pendingRequests == reminders.map(\.untitled))
        #expect(center.snoozes == snoozes.map(\.untitled))
        #expect(changes(since: before) == ["add 1"] + snoozes.map { "addSnooze \($0.identifier)" })

        // Neither another failed read nor the first one that works has anything left to write.
        before = center.calls.count
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        setFails(false)
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(changes(since: before).isEmpty)
        #expect(center.pendingRequests == reminders.map(\.untitled))
        #expect(center.snoozes == snoozes.map(\.untitled))
    }

    @Test("Turned on again, the titles come back with the first read that works")
    func turnedOnAgain() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        settings.setShowsTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == reminders.map(\.untitled), "Only the data has the titles")
        #expect(center.snoozes == snoozes.map(\.untitled))

        // The same plan as the first one, but not the same notifications.
        setFails(false)
        await coordinator.rescheduleNow()
        #expect(center.pendingRequests == reminders)
        #expect(center.snoozes == snoozes)
    }

    @Test("Together with Time Sensitive, each notification is written once, with neither")
    func turnedOffWithTimeSensitive() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        let before = center.calls.count
        settings.setShowsTitles(false)
        settings.setAllowsTimeSensitive(false)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == reminders.map { $0.untitled.withoutTimeSensitive() })
        #expect(center.snoozes == snoozes.map { $0.untitled.withoutTimeSensitive() })
        #expect(changes(since: before) == ["add 1"] + snoozes.map { "addSnooze \($0.identifier)" })
    }

    /// The plan had already chosen what to write, titles included.
    @Test("Turned off while a failed plan is still writing, the titles go right after it")
    func turnedOffWhileWriting() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        settings.setAllowsTimeSensitive(false)
        await gate.reached()
        settings.setShowsTitles(false)
        await gate.open()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == reminders.map { $0.untitled.withoutTimeSensitive() })
        #expect(center.snoozes == snoozes.map { $0.untitled.withoutTimeSensitive() })
    }

    @Test("A notification whose time has come is not written again: it would show twice")
    func timeHasCome() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        var due = try #require(reminders.first)
        due.reminderID = "due"
        due.fireAt = reminderNow
        var dueSnooze = try #require(snoozes.first)
        dueSnooze.reminder.reminderID = "due"
        dueSnooze.fireAt = reminderNow
        center.setPending([PendingReminderNotification(due)])
        await center.addSnooze(dueSnooze)
        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == [due] + reminders.map(\.untitled))
        #expect(center.snoozes == [dueSnooze] + snoozes.map(\.untitled))
    }

    @Test("Without permission nothing is written or asked; once it is back, the titles go")
    func withoutPermission() async throws {
        try await openThenFail()
        let (reminders, snoozes) = (center.pendingRequests, center.snoozes)
        let before = center.calls.count
        center.setAuthorization(.denied)
        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        #expect(changes(since: before).isEmpty)

        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == reminders.map(\.untitled))
        #expect(center.snoozes == snoozes.map(\.untitled))
        #expect(center.permissionRequests == 0)
    }

    @Test("Reminders turned off while the titles are being taken out: nothing comes back")
    func remindersTurnedOff() async throws {
        try await openThenFail()
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        settings.setShowsTitles(false)
        await gate.reached()
        await settings.setRemindersEnabled(false)
        await gate.open()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
        #expect(center.snoozes.isEmpty)
        #expect(center.calls.last == "removeAll")
    }

    @Test("A switch or sign-out meanwhile leaves nothing of the account", arguments: [other, nil])
    func accountLeft(for next: AccountID?) async throws {
        try await openThenFail()
        let snoozes = center.snoozes
        let gate = WriteGate()
        center.beforeSnooze.withLock { $0 = { await gate.pass() } }
        settings.setShowsTitles(false)
        await gate.reached()
        // The next account has a reminder with the same ID and time.
        let ofNext = FakeReminderSource(
            ReminderSnapshot(
                tasks: [reminderTask("call", title: "Water plants")],
                reminders: [timeReminder("next", task: "call", fireAt: reminderNow.adding(minutes: 5))]))
        coordinator.follow(
            next == nil ? nil : ofNext, account: next, holdingSnoozesOf: next == nil ? [] : [owner, other])
        await gate.open()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.accountID) == (next == nil ? [] : [next]))
        #expect(center.pendingRequests.allSatisfy { $0.title == nil && $0.project == nil })
        #expect(center.snoozes.isEmpty)

        // Back, and still not readable: nothing to show. Then the snooze a switch keeps returns.
        coordinator.follow(source, account: owner, holdingSnoozesOf: [owner])
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
        #expect(center.snoozes.isEmpty)
        setFails(false)
        await coordinator.rescheduleNow()
        #expect(center.pendingRequests.map(\.reminderID) == ["next"])
        #expect(center.pendingRequests.allSatisfy { $0.title == nil && $0.accountID == owner })
        #expect(center.snoozes == (next == nil ? [] : snoozes.map(\.untitled)))
    }

    /// An encrypted account's notifications never name a task (issue #81), so there is nothing
    /// to take out of them, whether it waits for its unlock or its data cannot be read.
    @Test("What an encrypted account keeps stays exactly as it is", arguments: [true, false])
    func encrypted(isUnlocked: Bool) async {
        let reminder = ReminderNotificationRequest(
            reminderID: "next", taskID: "call", fireAt: reminderNow.adding(minutes: 5), title: nil, accountID: owner,
            category: .reminderWithoutComplete, isTimeSensitive: true)
        let snooze = SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "fired", taskID: "milk", fireAt: firedAt, title: nil, accountID: owner,
                isTimeSensitive: true),
            fireAt: reminderNow.adding(minutes: 10), choice: .tenMinutes)
        center.setPending([PendingReminderNotification(reminder)])
        await center.addSnooze(snooze)
        setFails(true)
        coordinator.setHidesTitles(true, keepingContentFreeOf: owner)
        coordinator.follow(
            isUnlocked ? source : nil, account: isUnlocked ? owner : nil, keepingContentFreeOf: owner)
        await coordinator.waitUntilIdle()

        let before = center.calls.count
        for showsTitles in [false, true] {
            settings.setShowsTitles(showsTitles)
            await coordinator.waitUntilIdle()
            #expect(center.pendingRequests == [reminder])
            #expect(center.snoozes == [snooze])
        }
        #expect(changes(since: before).isEmpty)
    }
}
