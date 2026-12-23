import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")
private let firedAt = reminderNow.adding(minutes: -1)
private let snoozedTo = reminderNow.adding(minutes: 60)

/// The schedule of an encrypted account (issue #81), driven as `AppReminders.follow` does:
/// titles are hidden first, then the account is followed, without a source until it is unlocked.
@Suite("Encrypted reminders: the schedule (issue #81)")
@MainActor
struct EncryptedReminderScheduleTests {
    private let center = FakeNotificationCenter()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator

    init() {
        settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
            center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
    }

    /// "t" in "Errands", due today, with the reminder "r" in ten minutes.
    private func snapshot(completed: Bool = false) -> ReminderSnapshot {
        var task = reminderTask("t", title: "Buy milk", projectID: "p", completed: completed)
        task.due = Due(date: CalendarDay(reminderNow, in: .current))
        return ReminderSnapshot(
            tasks: [task], reminders: [timeReminder("r", task: "t", fireAt: reminderNow.adding(minutes: 10))],
            projects: [Project(id: "p", name: "Errands")])
    }

    private func source(_ snapshot: ReminderSnapshot) -> FakeReminderSource {
        FakeReminderSource(
            snapshot,
            protected: ProtectedReminders(team: Team.none, completesOccurrences: false, movesReminders: false))
    }

    /// The account while it is not unlocked.
    private func followLocked(_ account: AccountID = owner) async {
        coordinator.setHidesTitles(true, keepingContentFreeOf: account)
        coordinator.follow(nil, keepingContentFreeOf: account)
        await coordinator.waitUntilIdle()
    }

    private func unlock(_ source: FakeReminderSource, _ account: AccountID = owner) async {
        coordinator.setHidesTitles(true, keepingContentFreeOf: account)
        coordinator.follow(source, account: account, keepingContentFreeOf: account)
        await coordinator.waitUntilIdle()
    }

    private func notification(
        _ id: ReminderID, title: String? = nil, of account: AccountID? = owner, minutes: Double = 20
    ) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: id, taskID: "t", fireAt: reminderNow.adding(minutes: minutes), title: title,
            accountID: account)
    }

    @Test("Unlocked, a reminder is scheduled with its buttons and without anything of the task")
    func contentFree() async throws {
        await unlock(source(snapshot()))
        let request = try #require(center.pendingRequests.first)
        #expect(center.pendingRequests.count == 1)
        #expect(request.isContentFree(of: owner))
        #expect(request.category == .reminder)
        #expect(request.fireAt == reminderNow.adding(minutes: 10))
        for value in request.userInfo.values {
            #expect(!value.contains("Buy milk") && !value.contains("Errands"))
        }
        // Show Task Titles changes nothing.
        settings.setShowsTitles(false)
        settings.setShowsTitles(true)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == [request])
    }

    @Test("A start of the app keeps the last session's reminders and snoozes, also the delivered ones")
    func keptThroughRestart() async {
        let pending = notification("r1")
        let shown = notification("r2", minutes: -5)
        let snooze = SnoozedReminderRequest(reminder: notification("r3", minutes: -5), fireAt: snoozedTo)
        center.setPending([PendingReminderNotification(pending)])
        center.deliver(shown)
        await center.addSnooze(snooze)

        await followLocked()
        #expect(center.pendingRequests == [pending])
        #expect(center.delivered == [shown.identifier])
        #expect(center.snoozes == [snooze])
        // Returning to the app before the unlock plans nothing, and so removes nothing.
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests == [pending])
    }

    @Test("Whatever names a task or another account goes, also while the account is locked")
    func othersGo() async {
        let mine = notification("r1")
        center.setPending([
            PendingReminderNotification(mine), PendingReminderNotification(notification("r2", title: "Buy milk")),
            PendingReminderNotification(notification("r3", of: other)),
            PendingReminderNotification(notification("r4", of: nil)),
            PendingReminderNotification(identifier: "opentodo.reminder.unreadable", request: nil),
        ])
        center.deliver(notification("r5", title: "Buy milk", minutes: -5))
        center.deliver("opentodo.reminder.unknown")
        await center.addSnooze(
            SnoozedReminderRequest(reminder: notification("r6", title: "Buy milk", minutes: -5), fireAt: snoozedTo))

        await followLocked()
        #expect(center.pendingRequests == [mine])
        #expect(center.state.withLock { $0.pending.count } == 1)
        #expect(center.delivered.isEmpty)
        #expect(center.snoozes.isEmpty)
    }

    @Test("The first plan after the unlock removes what is over and leaves the rest alone")
    func unlockBringsInLine() async throws {
        await unlock(source(snapshot()))
        let current = try #require(center.pendingRequests.first)
        // The next start of the app: another device completed the task of "old" meanwhile.
        center.setPending([PendingReminderNotification(notification("old"))])
        await center.addSnooze(SnoozedReminderRequest(reminder: notification("gone", minutes: -5), fireAt: snoozedTo))
        await followLocked()
        #expect(center.pendingRequests.count == 2)

        let source = source(snapshot())
        source.readForSnooze("t", isOpen: true)
        await unlock(source)
        #expect(center.pendingRequests == [current])
        #expect(center.snoozes.isEmpty)
    }

    @Test("A snooze from before the unlock stays while its reminder is right, and gets its buttons back")
    func snoozeThroughUnlock() async throws {
        var request = notification("r", minutes: -1)
        request.category = .reminderWithoutComplete
        await center.addSnooze(SnoozedReminderRequest(reminder: request, fireAt: snoozedTo))
        await followLocked()
        await unlock(
            source(
                ReminderSnapshot(
                    tasks: [reminderTask("t", title: "Buy milk")],
                    reminders: [timeReminder("r", task: "t", fireAt: firedAt)])))
        let snooze = try #require(center.snoozes.first)
        #expect(snooze.fireAt == snoozedTo)
        #expect(snooze.reminder.isContentFree(of: owner))
        #expect(snooze.reminder.category == .reminder)
    }

    @Test("A key that stopped working, a sign-out and another account take everything away")
    func removed() async {
        let ends: [@MainActor (ReminderCoordinator) -> Void] = [
            { $0.follow(nil) },
            { coordinator in
                coordinator.setHidesTitles(false)
                coordinator.follow(nil)
            },
            { coordinator in
                coordinator.setHidesTitles(false)
                coordinator.follow(FakeReminderSource(), account: other)
            },
            { $0.follow(nil, keepingContentFreeOf: other) },
        ]
        for end in ends {
            await unlock(source(snapshot()))
            center.deliver(notification("shown", minutes: -5))
            await center.addSnooze(SnoozedReminderRequest(reminder: notification("s", minutes: -5), fireAt: snoozedTo))
            #expect(!center.pendingRequests.isEmpty)
            end(coordinator)
            await coordinator.waitUntilIdle()
            #expect(center.pendingRequests.isEmpty)
            #expect(center.delivered.isEmpty)
            #expect(center.snoozes.isEmpty)
        }
    }

    @Test("With reminders off nothing stays, locked or not")
    func remindersOff() async {
        await settings.setRemindersEnabled(false)
        center.setPending([PendingReminderNotification(notification("r1"))])
        await followLocked()
        #expect(center.pendingRequests.isEmpty)

        await settings.setRemindersEnabled(true)
        center.setPending([PendingReminderNotification(notification("r1"))])
        await followLocked()
        #expect(center.pendingRequests.count == 1)
        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.isEmpty)
    }

    @Test("An account that becomes encrypted keeps none of its notifications with titles")
    func becomesEncrypted() async throws {
        coordinator.follow(source(snapshot()), account: owner)
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.title) == ["Buy milk"])
        center.deliver(notification("shown", title: "Buy milk", minutes: -5))

        await unlock(source(snapshot()))
        #expect(center.delivered.isEmpty)
        #expect(center.pendingRequests.count == 1)
        #expect(center.pendingRequests.allSatisfy { $0.isContentFree(of: owner) })
    }
}

/// The buttons and taps of an encrypted account's notifications (issue #81).
@Suite("Encrypted reminders: taps and buttons (issue #81)")
@MainActor
struct EncryptedReminderResponseTests {
    private let center = FakeNotificationCenter()
    private let followUps = FakeFollowUpPoster()
    private let sleeper = ManualSleeper()
    private let handler: ReminderResponseHandler

    init() {
        let sleep = sleeper.clock.sleep
        handler = ReminderResponseHandler(
            center: center, followUps: followUps, showsTitles: { true }, protectsContent: { true },
            now: { reminderNow }, sleep: sleep)
    }

    private func notification(
        _ task: String = "t", of account: AccountID? = owner, title: String? = nil
    ) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: "r", taskID: TaskID(task), fireAt: firedAt, title: title, accountID: account)
    }

    private func response(
        _ action: ReminderNotificationAction, _ request: ReminderNotificationRequest? = nil
    ) -> ReminderNotificationResponse {
        let request = request ?? notification()
        return ReminderNotificationResponse(identifier: request.identifier, action: action, request: request)
    }

    /// "t" with the open subtasks "sub" and "sub-shared", "s" in the shared project, "below" in a
    /// project under it, and "series", which repeats.
    private func repository() async -> FixtureRepository {
        var sub = reminderTask("sub")
        sub.parentID = "t"
        var shared = reminderTask("sub-shared", projectID: "shared")
        shared.parentID = "t"
        var child = Project(id: "child", name: "Below")
        child.parentID = "shared"
        var series = reminderTask("series")
        series.serverFacts.recurrence = "every day"
        series.due = .allDay(CalendarDay(reminderNow, in: .current))
        return FixtureRepository(
            projects: [Project(id: "shared", name: "Team"), child],
            tasks: [
                reminderTask("t", title: "Buy milk"), sub, shared, reminderTask("s", projectID: "shared"),
                reminderTask("below", projectID: "child"), series,
            ],
            reminders: [
                timeReminder("r", task: "t", fireAt: firedAt),
                timeReminder("r-series", task: "series", kind: .relative, fireAt: firedAt, offset: 0),
            ],
            now: { reminderNow },
            team: Team(me: "u-me", memberships: [ProjectMembership(projectID: "shared", role: .editor)]))
    }

    // MARK: - Before the unlock

    @Test("Open before the unlock shows the task after it, once, and only in its own account")
    func openThenUnlock() async {
        handler.followLocked(owner, isDecided: true)
        #expect(await handler.handle(response(.open)) == .ignored(.accountLocked))
        #expect(handler.router.pendingTaskID == nil)
        #expect(handler.account == nil)
        handler.follow(await repository(), account: owner)
        #expect(handler.router.take(for: .account(owner)) == "t")

        // Followed again, for example after a change of the policy: not a second time.
        handler.followLocked(owner, isDecided: false)
        handler.follow(await repository(), account: owner)
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("A switch or a sign-out before the unlock forgets the task")
    func openThenLeave() async {
        for leave in [other, nil] {
            handler.followLocked(owner, isDecided: true)
            _ = await handler.handle(response(.open))
            let next = await repository()
            handler.follow(leave == nil ? nil : next, account: leave)
            #expect(handler.router.pendingTaskID == nil)
            handler.follow(await repository(), account: owner)
            #expect(handler.router.pendingTaskID == nil)
        }
        // Another encrypted account that is locked too.
        handler.followLocked(owner, isDecided: true)
        _ = await handler.handle(response(.open))
        handler.followLocked(other, isDecided: true)
        handler.follow(await repository(), account: other)
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("Complete before the unlock writes nothing and says so; the text stays through the unlock")
    func completeLocked() async {
        handler.followLocked(owner, isDecided: true)
        #expect(await handler.handle(response(.complete, notification(title: "Buy milk"))) == .ignored(.accountLocked))
        #expect(
            followUps.posted == [
                ReminderFollowUpRequest(reason: .accountLocked, taskID: "t", title: nil, accountID: owner)
            ])
        let repository = await repository()
        handler.follow(repository, account: owner)
        #expect(await repository.task("t")?.isCompleted == false)
        await handler.postFollowUp(nil)
        #expect(followUps.removals == 0)

        // It goes with the account, also one that never was unlocked.
        handler.follow(nil, account: nil)
        #expect(await eventually { followUps.removals == 1 })
        handler.followLocked(owner, isDecided: true)
        handler.follow(nil, account: nil)
        #expect(await eventually { followUps.removals == 2 })
    }

    @Test("A snooze before the unlock schedules the notification again without content")
    func snoozeLocked() async throws {
        handler.followLocked(owner, isDecided: true)
        let outcome = await handler.handle(response(.snoozeTenMinutes, notification(title: "Buy milk")))
        #expect(outcome == .snoozed("t", until: reminderNow.adding(minutes: 10)))
        let snooze = try #require(center.snoozes.first)
        #expect(snooze.reminder.isContentFree(of: owner))
        #expect(snooze.choice == .tenMinutes)
        #expect(!snooze.isTimeSensitive)
        #expect(snooze.fireAt == reminderNow.adding(minutes: 10))
    }

    @Test("Notifications of another account do nothing while this one is locked", arguments: [other, nil])
    func otherAccount(_ account: AccountID?) async {
        handler.followLocked(owner, isDecided: true)
        for action in ReminderNotificationAction.allCases {
            #expect(await handler.handle(response(action, notification(of: account))) == .ignored(.otherAccount))
        }
        #expect(center.snoozes.isEmpty)
        #expect(followUps.posted.isEmpty)
        handler.follow(await repository(), account: owner)
        #expect(handler.router.pendingTaskID == nil)
    }

    @Test("Follow-ups and team notifications open their task after the unlock, only in their account")
    func otherTaps() async {
        let followUp = ReminderFollowUpRequest(reason: .accountLocked, taskID: "t", title: nil, accountID: owner)
        handler.followLocked(owner, isDecided: true)
        #expect(
            await handler.openFollowUp(identifier: followUp.identifier, target: (taskID: "t", accountID: owner))
                == .ignored(.accountLocked))
        #expect(
            await handler.openFollowUp(identifier: followUp.identifier, target: (taskID: "s", accountID: other))
                == .ignored(.otherAccount))
        handler.follow(await repository(), account: owner)
        #expect(handler.router.take(for: .account(owner)) == "t")

        let team = TeamNotificationRequest(kind: .assigned, taskID: "s", title: nil, at: reminderNow)
        handler.followLocked(owner, isDecided: true)
        #expect(
            await handler.openTeamNotification(identifier: team.identifier, taskID: "s", accountID: owner)
                == .ignored(.accountLocked))
        handler.follow(await repository(), account: owner)
        #expect(handler.router.take(for: .account(owner)) == "s")
    }

    @Test("While the server has not answered a button waits, then acts on what it said")
    func waitsForTheAnswer() async throws {
        let repository = await repository()
        handler.followLocked(owner, isDecided: false)
        let complete = Task { await handler.handle(response(.complete)) }
        try await waitUntil { sleeper.pending.count == 1 }
        #expect(await repository.task("t")?.isCompleted == false)
        handler.follow(repository, account: owner)
        #expect(await complete.value == .completed("t"))

        // Locked after all.
        handler.followLocked(owner, isDecided: false)
        let open = Task { await handler.handle(response(.open)) }
        try await waitUntil { sleeper.pending.count == 1 }
        handler.followLocked(owner, isDecided: true)
        #expect(await open.value == .ignored(.accountLocked))

        // Signed out while it waited.
        handler.followLocked(owner, isDecided: false)
        let snooze = Task { await handler.handle(response(.snoozeOneHour)) }
        try await waitUntil { sleeper.pending.count == 1 }
        handler.follow(nil, account: nil)
        #expect(await snooze.value == .ignored(.signedOut))
        #expect(center.snoozes.isEmpty)
    }

    @Test("Without an answer in time the account counts as locked: nothing is read or written")
    func noAnswer() async throws {
        handler.followLocked(owner, isDecided: false)
        let complete = Task { await handler.handle(response(.complete)) }
        try await waitUntil { sleeper.pending.count == 1 }
        sleeper.fire()
        #expect(await complete.value == .ignored(.accountLocked))
        #expect(followUps.posted.map(\.reason) == [.accountLocked])
    }

    @Test("Locking again closes the account for the buttons")
    func lockAgain() async {
        let repository = await repository()
        handler.follow(repository, account: owner)
        #expect(await handler.handle(response(.open)) == .opened("t"))
        handler.follow(nil, account: nil)
        #expect(handler.router.pendingTaskID == nil, "A task no window has shown yet is forgotten")
        #expect(await handler.handle(response(.complete)) == .ignored(.signedOut))
        #expect(await repository.task("t")?.isCompleted == false)
    }

    // MARK: - After the unlock

    @Test("Complete leaves a subtask in a shared project open, since that needs a question")
    func completeSkipsSharedSubtasks() async {
        let repository = await repository()
        handler.follow(repository, account: owner)
        #expect(await handler.handle(response(.complete)) == .completed("t"))
        #expect(await repository.task("t")?.isCompleted == true)
        #expect(await repository.task("sub")?.isCompleted == true)
        #expect(await repository.task("sub-shared")?.isCompleted == false)
    }

    @Test("A task that moved into or below a shared project since its notification is not completed")
    func sharedMeanwhile() async {
        let repository = await repository()
        handler.follow(repository, account: owner)
        for id in ["s", "below"] {
            #expect(await handler.handle(response(.complete, notification(id))) == .ignored(.cannotComplete))
            #expect(await repository.task(TaskID(id))?.isCompleted == false)
        }
    }

    @Test("A repeating task is not completed while the encrypted sync can't complete an occurrence")
    func repeating() async {
        let repository = await repository()
        handler.follow(repository, account: owner)
        var request = notification("series")
        request.reminderID = "r-series"
        #expect(await handler.handle(response(.complete, request)) == .ignored(.cannotComplete))
        #expect(await repository.task("series")?.isCompleted == false)
    }

    @Test("A snooze carries nothing on that an older notification still named")
    func snoozeUnlocked() async throws {
        handler.follow(await repository(), account: owner)
        var request = notification(title: "Buy milk")
        request.project = .named("Errands")
        #expect(
            await handler.handle(response(.snoozeOneHour, request))
                == .snoozed("t", until: reminderNow.adding(minutes: 60)))
        let snooze = try #require(center.snoozes.first)
        #expect(snooze.reminder.isContentFree(of: owner))
    }
}
