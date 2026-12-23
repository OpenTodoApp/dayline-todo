import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let today = CalendarDay(year: 2026, month: 12, day: 8)
/// When a snoozed reminder fired.
private let firedAt = reminderNow.adding(minutes: -1)

private func task(_ id: String = "t", due: Due? = nil) -> TaskItem {
    var task = reminderTask(id)
    task.due = due
    return task
}

/// The invented task "t" with its reminder "r".
private func data(_ kind: ReminderKind = .absolute, due: Due? = nil, fireAt: Date = firedAt) -> ReminderSnapshot {
    ReminderSnapshot(tasks: [task(due: due)], reminders: [timeReminder("r", task: "t", kind: kind, fireAt: fireAt)])
}

/// The notification of "r", without titles.
private func notification(isTimeSensitive: Bool) -> ReminderNotificationRequest {
    ReminderNotificationRequest(
        reminderID: "r", taskID: "t", fireAt: firedAt, title: nil, accountID: owner, isTimeSensitive: isTimeSensitive)
}

/// Time Sensitive reminders (issue #44): off by default, and only for a time the user chose.
@Suite("Time Sensitive reminders (issue #44)")
struct ReminderTimeSensitiveTests {
    @Test(
        "A fixed time and one relative to a due time qualify; 09:00 for a day or a deadline does not",
        arguments: [
            (ReminderKind.absolute, nil, true),
            (.absolute, .allDay(today), true),
            (.relative, .floating(today, hour: 14, minute: 30), true),
            (.relative, .zoned(today, hour: 14, minute: 30, timeZone: .gmt), true),
            (.relative, .allDay(today), false),
            (.deadline, nil, false),
            // The due time is not the deadline's.
            (.deadline, .floating(today, hour: 14, minute: 30), false),
        ] as [(ReminderKind, Due?, Bool)])
    func qualifies(_ kind: ReminderKind, _ due: Due?, isChosen: Bool) {
        let scheduler = ReminderScheduler(center: FakeNotificationCenter(), now: { reminderNow })
        let snapshot = data(kind, due: due, fireAt: reminderNow.adding(minutes: 5))
        #expect(scheduler.wanted(snapshot, showsTitles: true).map(\.isTimeSensitive) == [false], "Only when asked for")
        #expect(
            scheduler.wanted(snapshot, showsTitles: true, allowsTimeSensitive: true).map(\.isTimeSensitive)
                == [isChosen])
    }

    @Test(
        "Ten minutes and an hour stay Time Sensitive; Tomorrow Morning and an unknown button do not",
        arguments: [
            (.tenMinutes, true), (.oneHour, true), (.tomorrowMorning, false), (nil, false),
        ] as [(ReminderSnoozeChoice?, Bool)])
    func snoozes(_ choice: ReminderSnoozeChoice?, isExact: Bool) {
        for isTimeSensitive in [false, true] {
            let snooze = SnoozedReminderRequest(
                reminder: notification(isTimeSensitive: isTimeSensitive), fireAt: reminderNow, choice: choice)
            #expect(snooze.isTimeSensitive == (isTimeSensitive && isExact))
            #expect(SnoozedReminderRequest(userInfo: snooze.userInfo) == snooze)
        }
    }

    @Test("The user info names it only when it is Time Sensitive; one of an earlier build reads as not")
    func userInfo() {
        let key = ReminderNotificationRequest.UserInfoKey.timeSensitive
        let (plain, sensitive) = (notification(isTimeSensitive: false), notification(isTimeSensitive: true))
        #expect(plain.userInfo[key] == nil)
        #expect(ReminderNotificationRequest(userInfo: plain.userInfo) == plain)
        #expect(ReminderNotificationRequest(userInfo: sensitive.userInfo) == sensitive)
        #expect(plain.identifier == sensitive.identifier, "The setting replaces a notification, it adds none")
    }

    /// A failed read would fall back to the defaults and turn the user's reminders off.
    @Test("Preferences saved by an earlier build keep their values, with Time Sensitive off")
    func earlierPreferences() throws {
        let name = "time-sensitive-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data(#"{"isEnabled":true,"showsTitles":true}"#.utf8), forKey: "reminders")
        let store = UserDefaultsReminderPreferencesStore(defaults: defaults, key: "reminders")
        var preferences = store.load()
        #expect(preferences == ReminderPreferences(isEnabled: true, showsTitles: true, allowsTimeSensitive: false))

        preferences.allowsTimeSensitive = true
        store.save(preferences)
        #expect(store.load() == preferences)
    }

    @Test("A new install starts with Time Sensitive off")
    func offByDefault() throws {
        let name = "time-sensitive-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(!UserDefaultsReminderPreferencesStore(defaults: defaults).load().allowsTimeSensitive)
        #expect(!ReminderPreferences().allowsTimeSensitive)
    }
}

/// The notifications already scheduled follow the setting, the permission and the data.
@Suite("Time Sensitive reminders in the schedule (issue #44)")
@MainActor
struct ReminderTimeSensitiveScheduleTests {
    private let center = FakeNotificationCenter()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator

    init() {
        settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
    }

    private func open(_ source: FakeReminderSource) async {
        coordinator.follow(source, account: owner)
        await coordinator.waitUntilIdle()
    }

    /// Which of the pending notifications are Time Sensitive.
    private var pending: [ReminderID: Bool] {
        Dictionary(uniqueKeysWithValues: center.pendingRequests.map { ($0.reminderID, $0.isTimeSensitive) })
    }

    @Test("Turning it on and off writes the pending reminders it applies to again, and removes none")
    func setting() async {
        let source = FakeReminderSource(
            ReminderSnapshot(
                tasks: [task("timed"), task("day", due: .allDay(today))],
                reminders: [
                    timeReminder("timed", task: "timed", fireAt: reminderNow.adding(minutes: 5)),
                    timeReminder("day", task: "day", kind: .relative, fireAt: reminderNow.adding(minutes: 6)),
                ]))
        await open(source)
        #expect(pending == ["timed": false, "day": false])

        for isOn in [true, false] {
            let before = center.calls
            settings.setAllowsTimeSensitive(isOn)
            await coordinator.waitUntilIdle()
            #expect(pending == ["timed": isOn, "day": false])
            let calls = center.calls.dropFirst(before.count)
            #expect(calls.filter { $0.hasPrefix("add") } == ["add 1"])
            #expect(!calls.contains { $0.hasPrefix("remove") })
        }
    }

    @Test("A pending snooze follows the setting; Tomorrow Morning never breaks through")
    func pendingSnoozes() async {
        let reminders = ["hour", "morning"].map { timeReminder($0, task: "t", fireAt: firedAt) }
        await open(FakeReminderSource(ReminderSnapshot(tasks: [task()], reminders: reminders)))
        let snoozes: [(ReminderID, ReminderSnoozeChoice, Double)] = [
            ("hour", .oneHour, 60), ("morning", .tomorrowMorning, 900),
        ]
        for (id, choice, minutes) in snoozes {
            var reminder = notification(isTimeSensitive: false)
            reminder.reminderID = id
            await center.addSnooze(
                SnoozedReminderRequest(
                    reminder: reminder, fireAt: reminderNow.adding(minutes: minutes), choice: choice))
        }
        for isOn in [true, false] {
            settings.setAllowsTimeSensitive(isOn)
            await coordinator.waitUntilIdle()
            #expect(center.snoozes.map(\.isTimeSensitive) == [isOn, false])
            #expect(center.snoozes.map(\.choice) == [.oneHour, .tomorrowMorning])
            #expect(center.snoozes.map(\.fireAt) == snoozes.map { reminderNow.adding(minutes: $0.2) })
        }
    }

    @Test("A snooze whose task can't be read stays, and loses Time Sensitive once that is off")
    func unreadableTask() async {
        settings.setAllowsTimeSensitive(true)
        await open(FakeReminderSource())
        let snooze = SnoozedReminderRequest(
            reminder: notification(isTimeSensitive: true), fireAt: reminderNow.adding(minutes: 10), choice: .tenMinutes)
        await center.addSnooze(snooze)
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.snoozes == [snooze])

        settings.setAllowsTimeSensitive(false)
        await coordinator.waitUntilIdle()
        #expect(center.snoozes == [snooze.withoutTimeSensitive()])
    }

    /// The reminder keeps its time, and with it the notification's identifier.
    @Test("A 09:00 due time that becomes a day alone ends Time Sensitive for the reminder and its snooze")
    func dueTimeRemoved() async {
        settings.setAllowsTimeSensitive(true)
        func snapshot(_ due: Due) -> ReminderSnapshot {
            ReminderSnapshot(
                tasks: [task(due: due)],
                reminders: [("fired", -1.0), ("next", 5.0)].map {
                    timeReminder($0.0, task: "t", kind: .relative, fireAt: reminderNow.adding(minutes: $0.1))
                })
        }
        let source = FakeReminderSource(snapshot(.floating(today, hour: 9)))
        await open(source)
        var fired = notification(isTimeSensitive: true)
        fired.reminderID = "fired"
        await center.addSnooze(
            SnoozedReminderRequest(reminder: fired, fireAt: reminderNow.adding(minutes: 10), choice: .tenMinutes))
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(pending == ["next": true])
        #expect(center.snoozes.map(\.isTimeSensitive) == [true])

        source.set(snapshot(.allDay(today)))
        #expect(await eventually { center.snoozes.map(\.isTimeSensitive) == [false] })
        await coordinator.waitUntilIdle()
        #expect(pending == ["next": false])
    }

    @Test("Changed while notifications are not allowed: the schedule follows once they are again")
    func changedWithoutPermission() async {
        await open(FakeReminderSource(data(fireAt: reminderNow.adding(minutes: 5))))
        center.setAuthorization(.denied)
        settings.setAllowsTimeSensitive(true)
        await coordinator.waitUntilIdle()
        #expect(pending == ["r": false], "Nothing is written without permission")

        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(pending == ["r": true])
    }

    /// The system looks at its own switch when a notification shows, so a schedule written before
    /// a change there is right after it, also when the app does not run in between.
    @Test("Time Sensitive turned off in the system Settings is reported and leaves the schedule alone")
    func turnedOffInTheSystem() async {
        center.setTimeSensitiveTurnedOff(true)
        await open(FakeReminderSource(data(fireAt: reminderNow.adding(minutes: 5))))
        #expect(!settings.isTimeSensitiveTurnedOff, "Not the user's concern while it is off here")

        settings.setAllowsTimeSensitive(true)
        await coordinator.waitUntilIdle()
        #expect(settings.isTimeSensitiveTurnedOff)
        #expect(pending == ["r": true])

        center.setTimeSensitiveTurnedOff(false)
        let before = center.calls
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(!settings.isTimeSensitiveTurnedOff)
        #expect(center.calls.dropFirst(before.count).allSatisfy { $0 == "pending" })

        center.setTimeSensitiveTurnedOff(true)
        settings.setAllowsTimeSensitive(false)
        await coordinator.waitUntilIdle()
        #expect(!settings.isTimeSensitiveTurnedOff)
    }
}

/// The snooze buttons, and snoozes that wait for their account.
@Suite("Time Sensitive snoozes (issue #44)")
@MainActor
struct ReminderTimeSensitiveSnoozeTests {
    private let center = FakeNotificationCenter()
    private let preferences = InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true))

    private func launch() -> ReminderCoordinator {
        ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }),
            settings: ReminderSettingsModel(store: preferences, center: center))
    }

    /// Uses `action` on the notification of "r", as `AppReminders` connects the buttons.
    private func use(
        _ action: ReminderNotificationAction, on request: ReminderNotificationRequest, of snapshot: ReminderSnapshot,
        with coordinator: ReminderCoordinator
    ) async {
        let repository = FixtureRepository(
            tasks: snapshot.tasks, reminders: snapshot.reminders, now: { reminderNow })
        let handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) }, now: { reminderNow })
        coordinator.follow(RepositoryReminderSource(repository: repository), account: owner)
        handler.follow(repository, account: owner)
        await handler.handle(
            ReminderNotificationResponse(identifier: request.identifier, action: action, request: request))
        await coordinator.waitUntilIdle()
    }

    @Test(
        "A snooze is Time Sensitive by its button and its reminder",
        arguments: [ReminderNotificationAction.snoozeTenMinutes, .snoozeOneHour, .snoozeTomorrowMorning],
        [true, false])
    func buttons(_ action: ReminderNotificationAction, hasDueTime: Bool) async throws {
        preferences.save(ReminderPreferences(isEnabled: true, allowsTimeSensitive: true))
        let due = hasDueTime ? Due.floating(today, hour: 11) : .allDay(today)
        await use(
            action, on: notification(isTimeSensitive: hasDueTime), of: data(.relative, due: due), with: launch())
        let snooze = try #require(center.snoozes.first)
        #expect(snooze.choice == action.snooze)
        #expect(snooze.isTimeSensitive == (hasDueTime && action != .snoozeTomorrowMorning))
    }

    @Test("The setting counts as it is now, not as it was when the notification was written", arguments: [true, false])
    func settingChangedBeforeTheButton(isOn: Bool) async {
        preferences.save(ReminderPreferences(isEnabled: true, allowsTimeSensitive: isOn))
        await use(.snoozeTenMinutes, on: notification(isTimeSensitive: !isOn), of: data(), with: launch())
        #expect(center.snoozes.map(\.isTimeSensitive) == [isOn])
        // Turned off, it is right from the first write. Turned on, the plan that follows writes it.
        #expect(center.calls.filter { $0.hasPrefix("addSnooze") }.count == (isOn ? 2 : 1))
    }

    @Test(
        "A snooze that waited for its account returns by its button and the setting as it is then",
        arguments: ReminderSnoozeChoice.allCases, [true, false])
    func heldAcrossRestart(_ choice: ReminderSnoozeChoice, isOn: Bool) async throws {
        try await withFiles { files in
            preferences.save(ReminderPreferences(isEnabled: true, allowsTimeSensitive: !isOn))
            let first = launch()
            first.follow(FakeReminderSource(data()), account: owner, holdingSnoozesOf: [owner], heldIn: files)
            await first.waitUntilIdle()
            let until = reminderNow.adding(minutes: 60)
            await center.addSnooze(
                SnoozedReminderRequest(
                    reminder: notification(isTimeSensitive: !isOn), fireAt: until, choice: choice))
            first.follow(nil, holdingSnoozesOf: [owner])
            await first.waitUntilIdle()
            #expect(center.snoozes.isEmpty)
            #expect(files.load(owner).map(\.choice) == [choice])
            let text = String(decoding: try Data(contentsOf: files.url(for: owner)), as: UTF8.self)
            #expect(text.contains(#""choice":"\#(choice.rawValue)""#))

            preferences.save(ReminderPreferences(isEnabled: true, allowsTimeSensitive: isOn))
            let second = launch()
            second.follow(FakeReminderSource(data()), account: owner, holdingSnoozesOf: [owner], heldIn: files)
            await second.waitUntilIdle()
            #expect(center.snoozes.map(\.fireAt) == [until])
            #expect(center.snoozes.map(\.choice) == [choice])
            #expect(center.snoozes.map(\.isTimeSensitive) == [isOn && choice != .tomorrowMorning])
        }
    }

    @Test("A snooze an earlier build kept returns at its time, not Time Sensitive")
    func heldByEarlierBuild() async throws {
        try await withFiles { files in
            preferences.save(ReminderPreferences(isEnabled: true, allowsTimeSensitive: true))
            let until = reminderNow.adding(minutes: 60)
            files.save(
                [
                    HeldSnooze(
                        reminderID: "r", taskID: "t", remindedAt: Int64(firedAt.timeIntervalSince1970) * 1_000,
                        until: Int64(until.timeIntervalSince1970) * 1_000)
                ], of: owner)
            let text = String(decoding: try Data(contentsOf: files.url(for: owner)), as: UTF8.self)
            #expect(!text.contains("choice"), "As that build wrote it")

            let coordinator = launch()
            coordinator.follow(FakeReminderSource(data()), account: owner, holdingSnoozesOf: [owner], heldIn: files)
            await coordinator.waitUntilIdle()
            #expect(center.snoozes.map(\.fireAt) == [until])
            #expect(center.snoozes.map(\.isTimeSensitive) == [false])
        }
    }

    /// Account folders for one test.
    private func withFiles(_ body: @MainActor (HeldSnoozeFiles) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ReminderTimeSensitiveTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(owner.rawValue, isDirectory: true), withIntermediateDirectories: true)
        try await body(HeldSnoozeFiles(directory: root))
    }
}

/// The entitlement files and their choice per platform, read from the repository.
@Suite("Time Sensitive entitlement (issue #44)")
struct ReminderTimeSensitiveEntitlementTests {
    /// Tests/OpenTodoFeaturesTests/Reminders/ → the repository root, five levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    /// macOS does not launch an app signed without a team that has this entitlement, and the Mac
    /// UI tests run such a Debug build.
    @Test(
        "Every signed app has it; the file of Mac Debug builds does not",
        arguments: [
            ("App/OpenTodo-iOS.entitlements", true), ("App/OpenTodo-Mac.entitlements", true),
            ("App/OpenTodo-KeychainSharing.entitlements", true), ("App/OpenTodo.entitlements", false),
        ])
    func files(_ path: String, hasEntitlement: Bool) throws {
        let data = try Data(contentsOf: Self.root.appendingPathComponent(path))
        let entitlements = try #require(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let value = entitlements["com.apple.developer.usernotifications.time-sensitive"] as? Bool
        #expect((value ?? false) == hasEntitlement)
        #expect(entitlements["com.apple.security.application-groups"] != nil)
    }

    @Test(
        "The build settings pick the file of the platform",
        arguments: [
            ("", "App/OpenTodo.entitlements"), ("[sdk=iphone*]", "App/OpenTodo-iOS.entitlements"),
            ("[sdk=macosx*][config=Release]", "App/OpenTodo-Mac.entitlements"),
        ])
    func buildSettings(_ condition: String, _ file: String) throws {
        let config = try String(contentsOf: Self.root.appendingPathComponent("Config/Base.xcconfig"), encoding: .utf8)
        let line =
            "OPENTODO_APP_ENTITLEMENTS_FILE\(condition) = $(OPENTODO_APP_ENTITLEMENTS:default=\(file))"
        #expect(config.split(separator: "\n").contains { $0 == line })
    }
}
