import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("Reminder settings and coordinator")
struct ReminderCoordinatorTests {
    private func snapshot(_ task: String, _ reminders: [(String, Double)]) -> ReminderSnapshot {
        ReminderSnapshot(
            tasks: [reminderTask(task)],
            reminders: reminders.map { timeReminder($0.0, task: task, fireAt: reminderNow.adding(minutes: $0.1)) })
    }

    private func make(
        enabled: Bool = true, authorization: ReminderAuthorization = .authorized
    ) -> (ReminderCoordinator, FakeNotificationCenter) {
        let center = FakeNotificationCenter(authorization: authorization)
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: enabled)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        return (coordinator, center)
    }

    // MARK: - Settings

    @Test("Off by default; turning reminders on asks for permission once, turning off never asks")
    func permissionOnlyWhenTurnedOn() async {
        let center = FakeNotificationCenter(authorization: .notDetermined)
        let store = InMemoryReminderPreferencesStore()
        let settings = ReminderSettingsModel(store: store, center: center)
        #expect(settings.preferences == ReminderPreferences(isEnabled: false, showsTitles: false))
        await settings.refreshAuthorization()
        #expect(center.permissionRequests == 0)

        #expect(await settings.setRemindersEnabled(true))
        #expect(center.permissionRequests == 1)
        #expect(settings.schedulesReminders)
        #expect(store.load().isEnabled)

        #expect(await settings.setRemindersEnabled(false) == false)
        #expect(await settings.setRemindersEnabled(true))
        #expect(center.permissionRequests == 1)
    }

    @Test("Refused permission: reminders stay off and the model says why")
    func permissionRefused() async {
        let center = FakeNotificationCenter(authorization: .notDetermined, answer: false)
        let settings = ReminderSettingsModel(store: InMemoryReminderPreferencesStore(), center: center)
        #expect(await settings.setRemindersEnabled(true) == false)
        #expect(settings.authorization == .denied)
        #expect(!settings.preferences.isEnabled)

        // Refused earlier in the system Settings: no question, still off.
        #expect(await settings.setRemindersEnabled(true) == false)
        #expect(center.permissionRequests == 1)
    }

    @Test("Titles are a stored preference, off by default")
    func titles() {
        let store = InMemoryReminderPreferencesStore()
        let settings = ReminderSettingsModel(store: store, center: FakeNotificationCenter())
        var changes: [ReminderPreferences] = []
        settings.onChange = { changes.append($0) }
        settings.setShowsTitles(true)
        settings.setShowsTitles(true)
        #expect(store.load().showsTitles)
        #expect(changes == [ReminderPreferences(isEnabled: false, showsTitles: true)])
    }

    /// A new install shows titles (TestFlight feedback TF-2b): iOS and macOS hide a
    /// notification's preview on a locked device by themselves ("Show Previews: When
    /// Unlocked"). Reminders stay off until the user turns them on.
    @Test("UserDefaults store: a new install shows titles, then what was saved")
    func userDefaultsStore() throws {
        try withDefaults { defaults in
            let store = UserDefaultsReminderPreferencesStore(defaults: defaults)
            #expect(store.load() == ReminderPreferences(isEnabled: false, showsTitles: true))
            store.save(ReminderPreferences(isEnabled: true, showsTitles: false))
            #expect(store.load() == ReminderPreferences(isEnabled: true, showsTitles: false))
        }
    }

    /// An install that was used before (its onboarding is finished) and never changed the
    /// switch keeps what it had: titles off.
    @Test("UserDefaults store: an install used before keeps titles off")
    func existingInstallKeepsTitlesOff() throws {
        try withDefaults { defaults in
            defaults.set(true, forKey: UserDefaultsOnboardingStorage.completedKey)
            #expect(UserDefaultsReminderPreferencesStore(defaults: defaults).load() == ReminderPreferences())
        }
    }

    /// The default is decided once, at the first launch, and kept: finishing the
    /// onboarding afterwards does not turn titles off again.
    @Test("UserDefaults store: the first launch's default is kept")
    func firstDefaultIsKept() throws {
        try withDefaults { defaults in
            #expect(UserDefaultsReminderPreferencesStore(defaults: defaults).load().showsTitles)
            defaults.set(true, forKey: UserDefaultsOnboardingStorage.completedKey)
            #expect(UserDefaultsReminderPreferencesStore(defaults: defaults).load().showsTitles)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "reminder-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    // MARK: - Coordinator

    @Test("Following an account removes everything first, then schedules its reminders")
    func followAccount() async {
        let (coordinator, center) = make()
        center.setPending([
            PendingReminderNotification(identifier: "opentodo.reminder.leftover.1", request: nil)
        ])
        coordinator.follow(FakeReminderSource(snapshot("t", [("a", 5)])))
        await coordinator.waitUntilIdle()
        #expect(center.calls.first == "removeAll")
        #expect(center.pendingRequests.map(\.reminderID) == ["a"])
    }

    @Test("An account switch removes every notification of the old account; sign-out leaves none")
    func accountSwitchAndSignOut() async {
        let (coordinator, center) = make()
        coordinator.follow(FakeReminderSource(snapshot("old", [("old1", 5), ("old2", 6)])))
        await coordinator.waitUntilIdle()
        center.deliver("opentodo.reminder.old0.1")

        coordinator.follow(FakeReminderSource(snapshot("new", [("new1", 7)])))
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["new1"])
        #expect(center.delivered.isEmpty)

        coordinator.follow(nil)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
    }

    @Test("A reschedule of the old account can't overtake the sign-out's removal")
    func orderAcrossSwitch() async {
        let (coordinator, center) = make()
        let old = FakeReminderSource(snapshot("old", [("old1", 5)]))
        coordinator.follow(old)
        coordinator.reschedule()
        coordinator.follow(nil)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
    }

    @Test("Nothing is scheduled while reminders are off or not allowed")
    func offOrNotAllowed() async {
        let (off, offCenter) = make(enabled: false)
        let source = FakeReminderSource(snapshot("t", [("a", 5)]))
        off.follow(source)
        off.appBecameActive()
        await off.waitUntilIdle()
        #expect(offCenter.pendingRequests.isEmpty)
        #expect(source.reads == 0)

        let (denied, deniedCenter) = make(authorization: .denied)
        let deniedSource = FakeReminderSource(snapshot("t", [("a", 5)]))
        denied.follow(deniedSource)
        await denied.waitUntilIdle()
        #expect(deniedCenter.pendingRequests.isEmpty)
        #expect(deniedSource.reads == 0)
    }

    @Test("Turning reminders on schedules; turning them off removes them; titles reschedule")
    func settingsChanges() async {
        let center = FakeNotificationCenter(authorization: .notDetermined)
        let settings = ReminderSettingsModel(store: InMemoryReminderPreferencesStore(), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        coordinator.follow(FakeReminderSource(snapshot("t", [("a", 5)])))
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)

        await settings.setRemindersEnabled(true)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == [nil])

        settings.setShowsTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == ["Task t"])

        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
    }

    /// Issue #81: an encrypted account's privacy policy redacts notifications whatever Show
    /// Task Titles says, and none that named a task stays pending or delivered.
    @Test("Hiding titles removes every notification and schedules them again without titles")
    func hidingTitles() async {
        let (coordinator, center) = make()
        coordinator.settings.setShowsTitles(true)
        coordinator.follow(FakeReminderSource(snapshot("t", [("a", 5), ("b", 6)])))
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == ["Task t", "Task t"])
        center.deliver("delivered-with-title")

        coordinator.setHidesTitles(true)
        await coordinator.waitUntilIdle()
        #expect(coordinator.hidesTitles)
        #expect(center.calls.contains("removeAll"))
        #expect(center.delivered.isEmpty)
        #expect(center.pendingRequests.map(\.title) == [nil, nil])

        // Show Task Titles cannot bring them back while hidden.
        coordinator.settings.setShowsTitles(false)
        coordinator.settings.setShowsTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == [nil, nil])

        coordinator.setHidesTitles(false)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == ["Task t", "Task t"])
    }

    @Test("Hiding titles without an account removes what is left and schedules nothing")
    func hidingTitlesWithoutAccount() async {
        let (coordinator, center) = make()
        center.deliver("left-over")
        coordinator.setHidesTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.delivered.isEmpty)
        #expect(center.pendingRequests.isEmpty)
        // Setting the same value again does nothing.
        let calls = center.calls.count
        coordinator.setHidesTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.calls.count == calls)
    }

    @Test("Permission withdrawn in the system Settings: the next reschedule adds nothing")
    func permissionWithdrawn() async {
        let (coordinator, center) = make()
        let source = FakeReminderSource(snapshot("t", [("a", 5)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        center.setAuthorization(.denied)
        source.set(snapshot("t", [("a", 5), ("b", 6)]))
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["a"])
        #expect(!coordinator.settings.schedulesReminders)
    }

    @Test("One committed reminder change causes one effective replan")
    func afterCommit() async {
        let (coordinator, center) = make()
        let source = FakeReminderSource(snapshot("t", [("a", 5)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()

        // A reminder set elsewhere becomes visible when the local write commits.
        source.set(snapshot("t", [("a", 5), ("web", 3)]))
        #expect(await eventually { center.pendingRequests.map(\.reminderID) == ["web", "a"] })
        #expect(source.reads == 2)
        #expect(center.calls.filter { $0 == "pending" }.count == 2)

        // The old account's revisions no longer count after a switch.
        coordinator.follow(nil)
        await coordinator.waitUntilIdle()
        source.set(snapshot("t", [("late", 4)]))
        #expect(await staysTrue { center.pendingRequests.isEmpty })
    }

    @Test("Background refresh joins a reminder replan in progress")
    func backgroundJoinsActiveReplan() async {
        let (coordinator, center) = make()
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let requested = FakeReminderSource(snapshot("t", [("a", 5)]), firstReadGate: gate)
        let started = ContinuousClock.now
        coordinator.follow(requested)
        #expect(await eventually { requested.reads == 1 })

        var joining = false
        let background = Task {
            joining = true
            await coordinator.rescheduleNow(reconcileSince: started)
        }
        #expect(await eventually { joining })
        release.finish()
        await background.value
        await coordinator.waitUntilIdle()
        #expect(requested.reads == 1)
        #expect(center.calls.filter { $0 == "pending" }.count == 1)
    }

    @Test("A revision committed during the scan is included before the refresh finishes")
    func revisionDuringReplan() async {
        let (coordinator, center) = make()
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let source = FakeReminderSource(snapshot("t", [("old", 5)]), firstReadGate: gate)
        coordinator.follow(source)
        #expect(await eventually { source.reads == 1 })
        source.set(snapshot("t", [("new", 6)]))
        release.finish()
        await coordinator.rescheduleNow()
        #expect(center.pendingRequests.map(\.reminderID) == ["new"])
        #expect(source.reads == 2)
    }

    @Test("An unchanged revision can enter the time window or regain permission")
    func foregroundTimeAndPermission() async {
        let center = FakeNotificationCenter(authorization: .denied)
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let date = Mutex(reminderNow)
        let scheduler = ReminderScheduler(center: center, now: { date.withLock { $0 } }, window: 60)
        let coordinator = ReminderCoordinator(scheduler: scheduler, settings: settings)
        let source = FakeReminderSource(snapshot("t", [("a", 2)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        #expect(source.reads == 0)
        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(source.reads == 1)
        #expect(center.pendingRequests.isEmpty)
        date.withLock { $0 = $0.addingTimeInterval(60) }
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["a"])
    }

    @Test("A language, 12/24-hour or time zone change writes every pending notification again (issue #416)")
    func textFormatChanged() async throws {
        let (coordinator, center) = make()
        let source = FakeReminderSource(snapshot("t", [("a", 5), ("b", 6)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        let scheduled = center.pendingRequests
        #expect(scheduled.map(\.reminderID) == ["a", "b"])
        let snooze = SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "old", taskID: "t", fireAt: reminderNow.adding(minutes: -5), title: nil),
            fireAt: reminderNow.adding(minutes: 10))
        await center.addSnooze(snooze)

        // A foreground entry with nothing changed writes nothing.
        let before = center.calls
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.calls.dropFirst(before.count).allSatisfy { $0 == "pending" })

        // The format change adds both again under their identifiers, and the snooze at
        // its own time; nothing is removed.
        let quiet = center.calls
        coordinator.textFormatChanged()
        await coordinator.waitUntilIdle()
        let calls = Array(center.calls.dropFirst(quiet.count))
        #expect(calls.contains("add 2"))
        #expect(calls.contains("addSnooze \(snooze.identifier)"))
        #expect(!calls.contains { $0.hasPrefix("remove") })
        #expect(center.pendingRequests == scheduled)
        #expect(center.snoozes == [snooze])

        // Once: the next replan leaves them alone again.
        let after = center.calls
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.calls.dropFirst(after.count).allSatisfy { $0 == "pending" })

        // A new reminder that arrives with the change is added once, not twice.
        source.set(snapshot("t", [("a", 5), ("b", 6), ("c", 7)]))
        coordinator.textFormatChanged()
        #expect(await eventually { center.pendingRequests.count == 3 })
        await coordinator.waitUntilIdle()
        let adds = center.calls.dropFirst(after.count).filter { $0.hasPrefix("add ") }
        #expect(adds.sorted() == ["add 1", "add 2"])
    }

    /// Finding D-2: a snoozed notification is not one of the reminders the plan writes, so
    /// turning titles off left its title and project on the lock screen until it fired.
    @Test("Turning titles off writes a pending snoozed notification again without its title and project")
    func titlesOffHideSnoozedTitles() async throws {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
            center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        coordinator.follow(FakeReminderSource(snapshot("t", [("a", 5)])))
        await coordinator.waitUntilIdle()
        let titled = SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "old", taskID: "t", fireAt: reminderNow.adding(minutes: -5), title: "Buy milk",
                due: .allDay(CalendarDay(year: 2026, month: 12, day: 8)), project: .named("Errands")),
            fireAt: reminderNow.adding(minutes: 10))
        await center.addSnooze(titled)
        #expect(center.pendingRequests.first?.title == "Task t")

        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()

        var hidden = titled
        hidden.reminder.title = nil
        hidden.reminder.project = nil
        #expect(center.snoozes == [hidden], "Same identifier, time, task, due and buttons; no title or project")
        #expect(center.pendingRequests.first?.title == nil)

        // Nothing to hide any more: the next replan leaves it alone.
        let before = center.calls
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(!center.calls.dropFirst(before.count).contains { $0.hasPrefix("addSnooze") })
    }

    /// Finding D-7: iOS keeps the 64 notifications that fire first and drops the rest, so a
    /// full schedule of reminders pushed a snoozed notification out.
    @Test("Pending snoozed notifications count against the system's limit; a delivered one frees its slot")
    func snoozesCountAgainstTheLimit() async {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }, limit: 3), settings: settings)
        coordinator.follow(FakeReminderSource(snapshot("t", [("a", 5), ("b", 6), ("c", 7), ("d", 8)])))
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["a", "b", "c"])

        let snooze = SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "old", taskID: "t", fireAt: reminderNow.adding(minutes: -5), title: nil),
            fireAt: reminderNow.adding(minutes: 60))
        await center.addSnooze(snooze)
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.pendingRequests.map(\.reminderID) == ["a", "b"], "The reminder that fires last makes room")
        #expect(center.snoozes == [snooze])

        center.deliver(snooze)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["a", "b", "c"], "The delivered snooze freed its slot")
    }

    @Test("A snoozed notification the coordinator removes as stale frees its slot in the same plan")
    func staleSnoozeFreesItsSlot() async {
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }, limit: 2), settings: settings)
        let source = FakeReminderSource(snapshot("t", [("a", 5), ("b", 6)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        let snooze = SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "old", taskID: "gone", fireAt: reminderNow.adding(minutes: -5), title: nil),
            fireAt: reminderNow.adding(minutes: 60))
        await center.addSnooze(snooze)
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.pendingRequests.map(\.reminderID) == ["a"])

        // The snoozed task is gone: the snooze is removed, and "b" takes its slot again.
        source.set(snapshot("t", [("a", 5), ("b", 6)]))
        source.closeForSnooze("gone")
        await coordinator.rescheduleNow()
        #expect(center.snoozes.isEmpty)
        #expect(center.pendingRequests.map(\.reminderID) == ["a", "b"])
    }

    /// The notification of reminder "r" of task "t", which fired five minutes ago, snoozed.
    private func snoozed(
        until: Date = reminderNow.adding(minutes: 60), account: AccountID? = nil
    ) -> SnoozedReminderRequest {
        SnoozedReminderRequest(
            reminder: ReminderNotificationRequest(
                reminderID: "r", taskID: "t", fireAt: reminderNow.adding(minutes: -5), title: nil, accountID: account),
            fireAt: until)
    }

    /// The new firing is a notification of its own, so a snooze of the old one came on top of
    /// it (issue #44). A closed account's snoozes were dropped for these changes already.
    @Test(
        "A reminder that moved, was dismissed or is on another task takes its pending snooze along",
        arguments: [
            (timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 60)), 1),
            (timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: -60)), 0),
            (timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: -5), dismissedAt: reminderNow), 0),
            (timeReminder("r", task: "u", fireAt: reminderNow.adding(minutes: -5)), 0),
        ])
    func changedReminderEndsItsSnooze(_ change: Reminder, reminds: Int) async {
        let (coordinator, center) = make()
        let source = FakeReminderSource(snapshot("t", [("r", -5)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        await center.addSnooze(snoozed())
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.snoozes == [snoozed()], "Its reminder has fired and is as it was")

        source.set(ReminderSnapshot(tasks: [reminderTask("t"), reminderTask("u")], reminders: [change]))
        #expect(await eventually { center.snoozes.isEmpty })
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.count == reminds)
    }

    @Test("A deleted reminder ends its snooze although the task is open; an unreadable task keeps it")
    func deletedReminderEndsItsSnooze() async {
        let (coordinator, center) = make()
        let source = FakeReminderSource(snapshot("t", [("r", -5)]))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        await center.addSnooze(snoozed())

        source.set(ReminderSnapshot())
        await coordinator.rescheduleNow()
        #expect(center.snoozes == [snoozed()], "Nothing says that the reminder is gone")

        source.readForSnooze("t", isOpen: true)
        source.set(ReminderSnapshot())
        await coordinator.rescheduleNow()
        #expect(center.snoozes.isEmpty)
    }

    @Test("A pending snooze shows the task as it is now, and the buttons of the time it shows again")
    func snoozeFollowsData() async throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let tomorrow = CalendarDay(year: 2026, month: 12, day: 9)
        // Due tomorrow at 14:30 and reminded 28 hours ahead, half an hour ago.
        func data(_ title: String) -> ReminderSnapshot {
            var task = reminderTask("t", title: title)
            task.due = .floating(tomorrow, hour: 14, minute: 30)
            let reminder = timeReminder(
                "r", task: "t", kind: .relative, fireAt: reminderNow.adding(minutes: -30), offset: -28 * 60)
            return ReminderSnapshot(tasks: [task], reminders: [reminder])
        }
        let (coordinator, center) = make()
        coordinator.settings.setShowsTitles(true)
        let source = FakeReminderSource(data("Buy milk"), moves: ReminderMovePolicy(calendar: berlin))
        coordinator.follow(source)
        await coordinator.waitUntilIdle()
        let shown = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow.adding(minutes: -30), title: "Buy milk",
            due: .floating(tomorrow, hour: 14, minute: 30), project: .inbox)
        let morning = ReminderSnoozeChoice.tomorrowMorning.fireDate(after: reminderNow, calendar: berlin)
        await center.addSnooze(SnoozedReminderRequest(reminder: shown, fireAt: morning))
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.snoozes.map(\.fireAt) == [morning])
        #expect(center.snoozes.map(\.reminder.category) == [.reminderWithMove], "Due today by then")

        source.set(data("Buy oat milk"))
        #expect(await eventually { center.snoozes.map(\.reminder.title) == ["Buy oat milk"] })
        #expect(center.snoozes.map(\.fireAt) == [morning])

        // As it should be: the next plan leaves it alone.
        await coordinator.waitUntilIdle()
        let before = center.calls
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.calls.dropFirst(before.count).allSatisfy { $0 == "pending" })
    }

    @Test("A pending snooze of another account than the open one is removed")
    func foreignSnooze() async {
        let (coordinator, center) = make()
        let (a, b) = (AccountID(rawValue: "account-a"), AccountID(rawValue: "account-b"))
        coordinator.follow(FakeReminderSource(snapshot("t", [("r", -5)])), account: b)
        await coordinator.waitUntilIdle()
        for account in [a, nil] {
            await center.addSnooze(snoozed(account: account))
            await coordinator.rescheduleNow(reconcileSince: .now)
            #expect(center.snoozes.isEmpty)
        }
        await center.addSnooze(snoozed(account: b))
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.snoozes.map(\.reminder.accountID) == [b])
    }

    @Test("A snooze whose time has come is not written again: it would show twice")
    func snoozeAboutToShow() async {
        let (coordinator, center) = make()
        coordinator.follow(FakeReminderSource(snapshot("t", [("r", -5)])))
        await coordinator.waitUntilIdle()
        await center.addSnooze(snoozed(until: reminderNow))
        let before = center.calls
        coordinator.textFormatChanged()
        await coordinator.waitUntilIdle()
        #expect(!center.calls.dropFirst(before.count).contains { $0.hasPrefix("addSnooze") })
    }

    @Test("Switching accounts while reading discards the old schedule")
    func switchDuringRead() async {
        let (coordinator, center) = make()
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let old = FakeReminderSource(snapshot("old", [("old", 5)]), firstReadGate: gate)
        coordinator.follow(old)
        #expect(await eventually { old.reads == 1 })
        let new = FakeReminderSource(snapshot("new", [("new", 6)]))
        coordinator.follow(new)
        release.finish()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.reminderID) == ["new"])
        #expect(center.calls.filter { $0 == "add 1" }.count == 1)
    }

    @Test("Reschedules asked for while one is waiting are one reschedule")
    func coalesced() async {
        let (coordinator, _) = make()
        let source = FakeReminderSource(snapshot("t", [("a", 5)]))
        coordinator.follow(source)
        coordinator.reschedule()
        coordinator.appBecameActive()
        coordinator.reschedule()
        await coordinator.waitUntilIdle()
        #expect(source.reads == 1)
        await coordinator.rescheduleNow()
        #expect(source.reads == 2)
    }

}
