import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")
/// When the reminder fired, and when Snooze 1 Hour shows it again.
private let firedAt = reminderNow.adding(minutes: -1)
private let inAnHour = reminderNow.adding(minutes: 60)

private func date(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

/// The invented task "t" with its reminders, as an account's local copy has them.
private func local(
    _ task: TaskItem = reminderTask("t"),
    _ reminders: [Reminder] = [timeReminder("r", task: "t", fireAt: firedAt)], dayStartMinutes: Int = 0
) -> FixtureRepository {
    FixtureRepository(tasks: [task], reminders: reminders, now: { reminderNow }, dayStartMinutes: dayStartMinutes)
}

/// A button of the notification of A's reminder "r", as the system delivers it.
private func button(
    _ action: ReminderNotificationAction = .snoozeOneHour, of fired: Date = firedAt
) -> ReminderNotificationResponse {
    let request = ReminderNotificationRequest(
        reminderID: "r", taskID: "t", fireAt: fired, title: "Buy milk", accountID: owner,
        project: .named("Errands"))
    return ReminderNotificationResponse(identifier: request.identifier, action: action, request: request)
}

/// The device's clock and time zone, which the test sets.
private final class Device: Sendable {
    private let state = Mutex((now: reminderNow, zone: "Europe/Berlin"))

    var now: Date { state.withLock { $0.now } }

    var calendars: CalendarProvider {
        CalendarProvider { [self] in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: state.withLock { $0.zone })!
            return calendar
        }
    }

    func set(_ now: Date, zone: String = "Europe/Berlin") {
        state.withLock { $0 = (now, zone) }
    }
}

/// How many task reads began.
private final class Reads: Sendable {
    private let value = Mutex(0)
    var count: Int { value.withLock { $0 } }
    func add() { value.withLock { $0 += 1 } }
}

/// The app from one start to the next: the buttons and the coordinator as `AppReminders`
/// connects them, on a notification centre, settings and account folders that outlive it.
@MainActor
private struct Run {
    let settings: ReminderSettingsModel
    let coordinator: ReminderCoordinator
    let handler: ReminderResponseHandler
    let calendars: CalendarProvider
    let files: HeldSnoozeFiles

    /// Opens `account` with `repository`, or closes the open one, as `AppReminders.follow` does.
    /// - Parameter buttons: What the buttons read, when it is not `repository` itself.
    func follow(
        _ repository: FixtureRepository?, as account: AccountID? = nil, buttons: (any Repository)? = nil,
        holders: Set<AccountID> = [owner, other]
    ) {
        coordinator.follow(
            repository.map { RepositoryReminderSource(repository: $0, calendars: calendars) }, account: account,
            holdingSnoozesOf: holders, heldIn: repository == nil ? nil : files)
        handler.follow(buttons ?? repository, account: account)
    }

    func open(_ repository: FixtureRepository, as account: AccountID, buttons: (any Repository)? = nil) async {
        follow(repository, as: account, buttons: buttons)
        await coordinator.waitUntilIdle()
    }
}

/// Issue #44: a snooze first reads whether its task is still open. An account that closed in
/// that moment used to lose the snooze, since there was no notification yet to keep. It now
/// waits for the account by the rules of every other snooze (``HeldSnoozes``).
///
/// The reads wait at `gate`, and the clock, the time zone and the notification centre are the
/// test's.
@Suite("Reminder snooze while its task is being read (issue #44)", .timeLimit(.minutes(1)))
@MainActor
struct ReminderSnoozeLookupTests {
    private let center = FakeNotificationCenter()
    private let preferences = InMemoryReminderPreferencesStore(
        ReminderPreferences(isEnabled: true, showsTitles: true))
    private let device = Device()
    private let gate = WriteGate()
    private let reads = Reads()
    private let ofA = local()
    private let ofB = local()
    private let root: URL
    private let files: HeldSnoozeFiles

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ReminderSnoozeLookupTests-\(UUID().uuidString)", isDirectory: true)
        files = HeldSnoozeFiles(directory: root)
        for account in [owner, other] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(account.rawValue, isDirectory: true), withIntermediateDirectories: true)
        }
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// Starts the app. What ran before is over: only the centre, settings and files go on.
    private func start(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) -> Run {
        let device = device
        let settings = ReminderSettingsModel(store: preferences, center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { device.now }), settings: settings)
        let handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) }, showsTitles: { true },
            now: { device.now }, calendars: device.calendars, sleep: sleep)
        return Run(
            settings: settings, coordinator: coordinator, handler: handler, calendars: device.calendars, files: files)
    }

    /// `repository`, whose task reads wait at the gate.
    private func slow(_ repository: FixtureRepository) -> FailingWritesRepository {
        let (gate, reads) = (gate, reads)
        return FailingWritesRepository(
            base: repository,
            afterRead: { _ in
                reads.add()
                await gate.pass()
            }, fails: { _ in false })
    }

    /// A is open, and Snooze 1 Hour was used while its reads wait.
    private func snoozeWhileReading(
        _ app: Run, _ repository: FixtureRepository
    ) async -> Task<ReminderResponseOutcome, Never> {
        await app.open(repository, as: owner, buttons: slow(repository))
        let snooze = Task { await app.handler.handle(button()) }
        await gate.reached()
        return snooze
    }

    private func held(until: Date) -> HeldSnooze {
        HeldSnooze(
            reminderID: "r", taskID: "t", remindedAt: Int64(firedAt.timeIntervalSince1970) * 1_000,
            until: Int64(until.timeIntervalSince1970) * 1_000, choice: .oneHour)
    }

    // MARK: - The account closes

    @Test("A switch keeps the snooze for its account, without waiting for the read, also across a restart")
    func switched() async throws {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        // B has the same task and reminder IDs: nothing of A may land there.
        app.follow(nil)
        app.follow(ofB, as: other)
        #expect(await snooze.value == .snoozed("t", until: inAnHour))
        await app.coordinator.waitUntilIdle()
        #expect(!center.calls.contains { $0.hasPrefix("addSnooze") }, "Not even for a moment")
        #expect(files.load(owner) == [held(until: inAnHour)])
        #expect(files.load(other).isEmpty)
        // The read answers after all.
        await gate.open()
        #expect(await staysTrue { center.snoozes.isEmpty })

        let relaunched = start()
        await relaunched.open(ofB, as: other)
        #expect(center.snoozes.isEmpty)
        relaunched.follow(nil)
        await relaunched.open(ofA, as: owner)
        let back = try #require(center.snoozes.first)
        #expect(center.snoozes.count == 1)
        #expect(back.fireAt == inAnHour)
        #expect(back.reminder.fireAt == firedAt)
        #expect(back.reminder.accountID == owner)
        #expect(back.reminder.title == "Task t", "Read from the account's data, not from the notification")
        #expect(files.load(owner).isEmpty)
    }

    @Test("Away and back brings one snooze, also when the account is open again at once", arguments: [false, true])
    func awayAndBack(atOnce: Bool) async {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        app.follow(nil)
        if !atOnce {
            _ = await snooze.value
            await app.coordinator.waitUntilIdle()
            #expect(center.snoozes.isEmpty)
        }
        app.follow(ofA, as: owner)
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == [inAnHour])
        #expect(center.snoozes.map(\.reminder.accountID) == [owner])
        #expect(files.load(owner).isEmpty)
    }

    @Test("It joins the snooze that was pending when the account closed")
    func nextToPending() async {
        defer { cleanUp() }
        let both = local(reminderTask("t"), ["r", "s"].map { timeReminder($0, task: "t", fireAt: firedAt) })
        let app = start()
        let snooze = await snoozeWhileReading(app, both)
        let pending = ReminderNotificationRequest(
            reminderID: "s", taskID: "t", fireAt: firedAt, title: nil, accountID: owner)
        await center.addSnooze(SnoozedReminderRequest(reminder: pending, fireAt: reminderNow.adding(minutes: 10)))
        app.follow(nil)
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(files.load(owner).map(\.reminderID) == ["r", "s"])

        await start().open(both, as: owner)
        #expect(center.snoozes.map(\.reminder.reminderID) == ["s", "r"])
    }

    // MARK: - Nothing is kept

    enum End: CaseIterable, Sendable {
        case signedOut
        /// Another account opened first, and this one was signed out right after.
        case signedOutAfterSwitch
        /// The account became encrypted: it stays open, with titles hidden.
        case encrypted
        case remindersOff
        case remindersOffBeforeSwitch
    }

    @Test("A sign-out, encryption and turning reminders off drop it for good", arguments: End.allCases)
    func dropped(_ end: End) async {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        switch end {
        case .signedOut:
            app.follow(nil, holders: [other])
        case .signedOutAfterSwitch:
            app.follow(nil)
            app.follow(ofB, as: other, holders: [other])
        case .encrypted:
            // In the order of `AppReminders.applyPrivacy`.
            app.handler.follow(nil, account: nil)
            app.coordinator.setHidesTitles(true)
            app.follow(ofA, as: owner, holders: [other])
        case .remindersOff:
            app.follow(nil)
            await app.settings.setRemindersEnabled(false)
        case .remindersOffBeforeSwitch:
            await app.settings.setRemindersEnabled(false)
            app.follow(nil)
        }
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(files.load(owner).isEmpty)

        // The account as it was, with reminders on: nothing was kept anywhere.
        await app.settings.setRemindersEnabled(true)
        app.coordinator.setHidesTitles(false)
        app.follow(nil)
        await app.open(ofA, as: owner)
        #expect(center.snoozes.isEmpty)
        #expect(!center.calls.contains { $0.hasPrefix("addSnooze") })
    }

    @Test("Turning reminders off doesn't wait for the read, and no snooze follows it")
    func turnedOffWhileOpen() async {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        center.deliver(button().identifier)
        await app.settings.setRemindersEnabled(false)
        await app.coordinator.waitUntilIdle()
        #expect(center.delivered.isEmpty, "Removed although the read has not answered")

        await gate.open()
        _ = await snooze.value
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        await app.settings.setRemindersEnabled(true)
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
    }

    @Test("A snooze whose time passes before its account returns stays silent", arguments: [false, true])
    func expired(beforeClosing: Bool) async {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        if beforeClosing { device.set(inAnHour) }
        app.follow(nil)
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(files.load(owner).isEmpty == beforeClosing)

        device.set(inAnHour)
        await start().open(ofA, as: owner)
        #expect(center.snoozes.isEmpty)
        #expect(center.delivered.isEmpty)
        #expect(files.load(owner).isEmpty)
    }

    @Test(
        "The task was not checked when the account closed, so it is when the account returns",
        arguments: [
            (reminderTask("t", completed: true), timeReminder("r", task: "t", fireAt: firedAt)),
            (reminderTask("t", deleted: true), timeReminder("r", task: "t", fireAt: firedAt)),
            (reminderTask("t"), timeReminder("r", task: "t", fireAt: firedAt, deleted: true)),
            (reminderTask("t"), timeReminder("r", task: "t", fireAt: firedAt, dismissedAt: reminderNow)),
            (reminderTask("t"), timeReminder("r", task: "t", fireAt: reminderNow.adding(days: 1))),
        ])
    func overOnReturn(_ task: TaskItem, _ reminder: Reminder) async {
        defer { cleanUp() }
        let app = start()
        let snooze = await snoozeWhileReading(app, ofA)
        app.follow(nil)
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(files.load(owner) == [held(until: inAnHour)])

        await app.open(local(task, [reminder]), as: owner)
        #expect(center.snoozes.isEmpty)
        // As it was before: too late, the snooze is not held any more.
        app.follow(nil)
        await app.open(ofA, as: owner)
        #expect(center.snoozes.isEmpty)
    }

    // MARK: - Late and repeated buttons

    @Test("A button delivered again leaves one snooze: during the read, with another account open and at a restart")
    func deliveredAgain() async throws {
        defer { cleanUp() }
        let app = start()
        await app.open(ofA, as: owner, buttons: slow(ofA))
        let first = Task { await app.handler.handle(button()) }
        let second = Task { await app.handler.handle(button()) }
        #expect(await eventually { reads.count == 2 })
        app.follow(nil)
        app.follow(ofB, as: other)
        #expect(await first.value == .snoozed("t", until: inAnHour))
        #expect(await second.value == .snoozed("t", until: inAnHour))
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(files.load(owner) == [held(until: inAnHour)])

        #expect(await app.handler.handle(button()) == .ignored(.otherAccount))
        #expect(center.snoozes.isEmpty)
        #expect(files.load(owner) == [held(until: inAnHour)])

        // Five minutes later the same button starts the app, and waits for its account. The
        // snooze that comes back is replaced, so the task reminds once.
        let later = reminderNow.adding(minutes: 65)
        device.set(reminderNow.adding(minutes: 5))
        let sleeper = ManualSleeper()
        let relaunched = start(sleep: sleeper.clock.sleep)
        let third = Task { await relaunched.handler.handle(button()) }
        try await waitUntil { sleeper.pending.count == 1 }
        relaunched.follow(ofA, as: owner)
        #expect(await third.value == .snoozed("t", until: later))
        await relaunched.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == [later])
        #expect(files.load(owner).isEmpty)

        // The next start keeps that one.
        await start().open(ofA, as: owner)
        #expect(center.snoozes.map(\.fireAt) == [later])
    }

    struct Timing: Sendable {
        var action: ReminderNotificationAction
        var used: String
        /// When the read answers or the account closes, and where the device is then.
        var ended: String
        var zone = "Europe/Berlin"
        var until: String
    }

    @Test(
        "The time counts from the button, not from the answer: past midnight, the day start or a flight",
        arguments: [
            // 23:59:30 in Berlin, answered at 00:00:30: the morning of the 9th, not of the 10th.
            Timing(
                action: .snoozeTomorrowMorning, used: "2026-12-08T22:59:30Z", ended: "2026-12-08T23:00:30Z",
                until: "2026-12-09T08:00:00Z"),
            // The night summer time begins: 09:00 is CEST.
            Timing(
                action: .snoozeTomorrowMorning, used: "2027-03-27T22:59:30Z", ended: "2027-03-27T23:00:30Z",
                until: "2027-03-28T07:00:00Z"),
            // From before to after the account's day start at 04:00. A snooze goes by the calendar day.
            Timing(
                action: .snoozeTomorrowMorning, used: "2026-12-09T02:59:30Z", ended: "2026-12-09T03:00:30Z",
                until: "2026-12-10T08:00:00Z"),
            // 09:00 where the button was used, also when the device is in New York by then.
            Timing(
                action: .snoozeTomorrowMorning, used: "2026-12-08T10:00:00Z", ended: "2026-12-08T19:00:00Z",
                zone: "America/New_York", until: "2026-12-09T08:00:00Z"),
            Timing(
                action: .snoozeTenMinutes, used: "2026-12-08T22:55:00Z", ended: "2026-12-08T23:01:00Z",
                zone: "America/New_York", until: "2026-12-08T23:05:00Z"),
        ], [false, true])
    func countsFromTheButton(_ timing: Timing, closes: Bool) async {
        defer { cleanUp() }
        let repository = local(dayStartMinutes: 240)
        let until = date(timing.until)
        device.set(date(timing.used))
        let app = start()
        await app.open(repository, as: owner, buttons: slow(repository))
        let snooze = Task { await app.handler.handle(button(timing.action)) }
        await gate.reached()

        device.set(date(timing.ended), zone: timing.zone)
        if closes { app.follow(nil) } else { await gate.open() }
        #expect(await snooze.value == .snoozed("t", until: until))
        await gate.open()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == (closes ? [] : [until]))

        // The app starts again: the same moment, where the device is now.
        await start().open(repository, as: owner)
        #expect(center.snoozes.map(\.fireAt) == [until])
    }

    @Test("A button that waits past midnight for its account means the morning after it was used")
    func accountOpensAfterMidnight() async throws {
        defer { cleanUp() }
        device.set(date("2026-12-08T22:59:55Z"))
        let sleeper = ManualSleeper()
        let app = start(sleep: sleeper.clock.sleep)
        let snooze = Task { await app.handler.handle(button(.snoozeTomorrowMorning)) }
        try await waitUntil { sleeper.pending.count == 1 }
        device.set(date("2026-12-08T23:00:02Z"))
        app.follow(ofA, as: owner)
        #expect(await snooze.value == .snoozed("t", until: date("2026-12-09T08:00:00Z")))
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == [date("2026-12-09T08:00:00Z")])
    }

    /// 03:21 in Berlin, before the account's day start at 04:00: a task due on the 9th is due
    /// tomorrow until then, and today afterwards.
    @Test(
        "A snooze that returns has the buttons of the time it shows, by the account's day start",
        arguments: [
            (ReminderNotificationAction.snoozeTenMinutes, ReminderNotificationCategory.reminder),
            (ReminderNotificationAction.snoozeOneHour, ReminderNotificationCategory.reminderWithMove),
        ])
    func buttonsAroundTheDayStart(
        _ action: ReminderNotificationAction, _ category: ReminderNotificationCategory
    ) async {
        defer { cleanUp() }
        let fired = date("2026-12-09T02:20:00Z")
        var task = reminderTask("t")
        task.due = .floating(CalendarDay(year: 2026, month: 12, day: 9), hour: 14, minute: 30)
        // 03:20 is 670 minutes before 14:30.
        let reminder = timeReminder("r", task: "t", kind: .relative, fireAt: fired, offset: -670)
        let repository = local(task, [reminder], dayStartMinutes: 240)
        device.set(fired.adding(minutes: 1))

        let app = start()
        await app.open(repository, as: owner, buttons: slow(repository))
        let snooze = Task { await app.handler.handle(button(action, of: fired)) }
        await gate.reached()
        app.follow(nil)
        _ = await snooze.value
        await gate.open()
        await app.coordinator.waitUntilIdle()

        await start().open(repository, as: owner)
        #expect(center.snoozes.map(\.reminder.category) == [category])
    }
}
