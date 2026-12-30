import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

private let accountA = AccountID(rawValue: "account-a")
private let accountB = AccountID(rawValue: "account-b")
/// When the reminder "r" fired, and when its snooze shows it again.
private let firedAt = reminderNow.adding(minutes: -1)
private let snoozedTo = reminderNow.adding(minutes: 60)

/// The notification of a reminder of task "t". Both accounts have these IDs.
private func reminder(
    _ id: ReminderID = "r", of account: AccountID? = accountA, at fireAt: Date = firedAt, title: String? = nil
) -> ReminderNotificationRequest {
    ReminderNotificationRequest(reminderID: id, taskID: "t", fireAt: fireAt, title: title, accountID: account)
}

private func snooze(of account: AccountID? = accountA, until: Date = snoozedTo) -> SnoozedReminderRequest {
    SnoozedReminderRequest(reminder: reminder(of: account), fireAt: until)
}

private func followUp(of account: AccountID? = accountA) -> ReminderFollowUpRequest {
    ReminderFollowUpRequest(reason: .needsConnection, taskID: "t", title: "Buy milk", accountID: account)
}

private func team(of account: AccountID? = accountA) -> TeamNotificationRequest {
    TeamNotificationRequest(
        kind: .assigned, taskID: "t", title: "Buy milk", excerpt: "Oat milk", accountID: account, at: firedAt,
        actorName: "Alex")
}

private func location(of account: AccountID? = accountA) -> LocationNotificationRequest {
    var request = LocationNotificationRequest(
        reminderID: "r", taskID: "t", direction: .arrive, firedAt: firedAt, title: "Buy milk", placeName: "Harbour")
    request.accountID = account
    return request
}

@Suite("Accounts in notification identifiers (issue #60)")
struct AccountNotificationIdentifierTests {
    @Test("An unrelated location reminder cannot act on this task")
    func locationMismatch() {
        let request = location()
        var payload = request.userInfo
        #expect(LocationNotificationRequest.owner(of: request.identifier, userInfo: payload) == accountA)
        payload["opentodo.reminderID"] = "other"
        #expect(LocationNotificationRequest.owner(of: request.identifier, userInfo: payload) == nil)
    }

    /// One notification of each kind, all about reminder "r" and task "t".
    private func identifiers(of account: AccountID?) -> [String] {
        [
            reminder(of: account, title: "Buy milk").identifier, snooze(of: account).identifier,
            followUp(of: account).identifier, team(of: account).identifier, location(of: account).identifier,
        ]
    }

    @Test("Equal IDs in two accounts give different identifiers of the same kind, without any text")
    func equalIDs() {
        let (ofA, ofB, earlier) = (identifiers(of: accountA), identifiers(of: accountB), identifiers(of: nil))
        #expect(Set(ofA + ofB + earlier).count == 15)
        #expect(ofA == identifiers(of: accountA), "The same notification again replaces itself")
        let prefixes = [
            ReminderNotificationRequest.identifierPrefix, SnoozedReminderRequest.identifierPrefix,
            ReminderFollowUpRequest.identifierPrefix, TeamNotificationRequest.identifierPrefix,
            LocationNotificationRequest.identifierPrefix,
        ]
        for (index, prefix) in prefixes.enumerated() {
            for identifier in [ofA[index], ofB[index], earlier[index]] {
                #expect(identifier.hasPrefix(prefix))
                #expect(prefixes.filter { identifier.hasPrefix($0) }.count == 1)
                // A Watch app of either version reads both forms by the prefix.
                #expect(
                    WatchReminderResponse.Kind(identifier: identifier)
                        == WatchReminderResponse.Kind(identifier: earlier[index]))
                for text in ["Buy", "milk", "Alex", "Harbour"] { #expect(!identifier.contains(text)) }
            }
        }
    }

    @Test("Without the account, an identifier is exactly the one Dayline 1.0 wrote")
    func earlierForm() {
        let earlier = [
            "opentodo.reminder.r.1796723940000", "opentodo.snooze.r", "opentodo.followup.t",
            "opentodo.team.assigned.t.1796723940000", "opentodo.location.r.1796723940000",
        ]
        #expect(identifiers(of: nil) == earlier)
        #expect(reminder().localIdentifier == earlier[0])
        #expect(snooze().localIdentifier == earlier[1])
        #expect(followUp().localIdentifier == earlier[2])
        #expect(team().localIdentifier == earlier[3])
        #expect(reminder().identifier == "opentodo.reminder.a1/YWNjb3VudC1h.r.1796723940000")
    }

    @Test("Reading an identifier takes the account out again; an earlier build's is left as it is")
    func local() {
        let prefix = LocationNotificationRequest.identifierPrefix
        for account in [accountA, accountB] {
            #expect(
                AccountNotificationIdentifier.local(location(of: account).identifier, prefix: prefix, of: account)
                    == location(of: nil).identifier)
        }
        // Also one whose reminder ID looks like the mark: no ID contains a slash.
        for name in ["r.1", "a1.YWNjb3VudC1i.r.1", "a1"] {
            #expect(AccountNotificationIdentifier.local(prefix + name, prefix: prefix, of: accountA) == prefix + name)
        }
    }

    @Test(
        "A damaged identifier, or one of another account than the user info names, is nobody's",
        arguments: [
            "", "/", "a1/", "a1/.", "a1/YWNjb3VudC1h", "a1/YWNjb3VudC1h.", "a1/%%.r.1", "a1/.r.1",
            "a1/YWNjb3VudC1i.r.1", "a2/YWNjb3VudC1h.r.1", "r/a1/YWNjb3VudC1h.r.1",
        ])
    func damaged(_ name: String) {
        let identifier = LocationNotificationRequest.identifierPrefix + name
        #expect(LocationNotificationRequest.owner(of: identifier, userInfo: location().userInfo) == nil)
    }

    @Test("Done and Dismiss act for the account of the user info when the identifier agrees or is an earlier build's")
    func locationOwner() {
        let userInfo = location().userInfo
        for identifier in [location().identifier, location(of: nil).identifier] {
            #expect(LocationNotificationRequest.owner(of: identifier, userInfo: userInfo) == accountA)
            #expect(LocationNotificationRequest.owner(of: identifier, userInfo: location(of: nil).userInfo) == nil)
        }
        #expect(LocationNotificationRequest.owner(of: reminder().identifier, userInfo: userInfo) == nil)
    }

    @Test("A reminder is identified by its own forms and its snooze's, not by another time, ID or account")
    func identified() {
        let request = reminder()
        for identifier in [
            request.identifier, request.localIdentifier, snooze().identifier, snooze().localIdentifier,
        ] {
            #expect(request.isIdentified(by: identifier))
        }
        for identifier in [
            reminder(of: accountB).identifier, snooze(of: accountB).identifier, reminder("other").identifier,
            reminder(at: reminderNow).localIdentifier, team().identifier, "",
        ] {
            #expect(!request.isIdentified(by: identifier))
        }
    }

    @Test("A follow-up takes the place of an earlier build's about the same task, in its own account only")
    func followUpReplacesEarlier() {
        let current = followUp()
        #expect(current.replaces(identifier: current.localIdentifier, userInfo: current.userInfo))
        #expect(!current.replaces(identifier: current.identifier, userInfo: current.userInfo), "The system does")
        #expect(!current.replaces(identifier: current.localIdentifier, userInfo: followUp(of: accountB).userInfo))
        #expect(!current.replaces(identifier: current.localIdentifier, userInfo: followUp(of: nil).userInfo))
        #expect(!current.replaces(identifier: "opentodo.followup.u", userInfo: current.userInfo))
    }
}

/// What a tap or a button does, by the identifier and the user info the system hands back.
@Suite("Taps and buttons with equal IDs in two accounts (issue #60)")
@MainActor
struct AccountNotificationResponseTests {
    private let center = FakeNotificationCenter()
    private let repository = FixtureRepository(
        tasks: [reminderTask("t", title: "Buy milk")], reminders: [timeReminder("r", task: "t", fireAt: firedAt)],
        now: { reminderNow })

    /// The handler with `account` open, whose task "t" has the reminder "r".
    private func handler(as account: AccountID) -> ReminderResponseHandler {
        let handler = ReminderResponseHandler(center: center, now: { reminderNow })
        handler.follow(repository, account: account)
        return handler
    }

    /// Taps on a follow-up, a team and a location notification that name `account`.
    private func taps(
        on handler: ReminderResponseHandler, _ identifiers: [String], naming account: AccountID?
    ) async -> [ReminderResponseOutcome] {
        let target: (taskID: TaskID, accountID: AccountID?) = ("t", account)
        return [
            await handler.openFollowUp(identifier: identifiers[0], target: target),
            await handler.openTeamNotification(identifier: identifiers[1], taskID: "t", accountID: account),
            await handler.openLocationNotification(identifier: identifiers[2], taskID: "t", accountID: account),
        ]
    }

    private func expectUntouched(_ handler: ReminderResponseHandler) async {
        #expect(handler.router.pending == nil)
        #expect(handler.router.pendingMove == nil)
        #expect(center.snoozes.isEmpty)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(await repository.task("t")?.isCompleted == false)
    }

    @Test("A notification Dayline 1.0 delivered keeps its buttons after the update", arguments: [false, true])
    func earlierButtons(isSnooze: Bool) async {
        let handler = handler(as: accountA)
        let request = reminder(title: "Buy milk")
        let identifier = isSnooze ? snooze().localIdentifier : request.localIdentifier
        func press(_ action: ReminderNotificationAction) async -> ReminderResponseOutcome {
            await handler.handle(ReminderNotificationResponse(identifier: identifier, action: action, request: request))
        }
        #expect(await press(.open) == .opened("t"))
        #expect(handler.router.take(for: .account(accountA)) == "t")
        #expect(await press(.snoozeOneHour) == .snoozed("t", until: snoozedTo))
        #expect(center.pendingIdentifiers == [snooze().identifier], "What it schedules names the account")
        #expect(await press(.complete) == .completed("t"))
        #expect(await repository.task("t")?.isCompleted == true)
        #expect(center.pendingIdentifiers.isEmpty)
    }

    @Test("Taps on follow-ups, team and location notifications of Dayline 1.0 still open their task")
    func earlierTaps() async {
        let handler = handler(as: accountA)
        let earlier = [followUp().localIdentifier, team().localIdentifier, location(of: nil).identifier]
        #expect(await taps(on: handler, earlier, naming: accountA) == Array(repeating: .opened("t"), count: 3))
        #expect(handler.router.take(for: .account(accountA)) == "t")
        // Without an account in the user info either, nothing says whose they are.
        #expect(
            await taps(on: handler, earlier, naming: nil) == Array(repeating: .ignored(.otherAccount), count: 3))
        await expectUntouched(handler)
    }

    @Test("What A left behind does nothing while B is open, although B has the same reminder and task IDs")
    func stale() async {
        let handler = handler(as: accountB)
        for identifier in [
            reminder().identifier, reminder().localIdentifier, snooze().identifier, snooze().localIdentifier,
        ] {
            for action in ReminderNotificationAction.allCases {
                let response = ReminderNotificationResponse(
                    identifier: identifier, action: action, request: reminder())
                #expect(await handler.handle(response) == .ignored(.otherAccount))
            }
        }
        for identifiers in [
            [followUp().identifier, team().identifier, location().identifier],
            [followUp().localIdentifier, team().localIdentifier, location(of: nil).identifier],
        ] {
            #expect(
                await taps(on: handler, identifiers, naming: accountA)
                    == Array(repeating: .ignored(.otherAccount), count: 3))
        }
        await expectUntouched(handler)
    }

    @Test("All team events preserve the whole task ID, including dots", arguments: TeamNotificationKind.allCases)
    func dottedTask(_ kind: TeamNotificationKind) async {
        let handler = handler(as: accountA)
        var event = team()
        event.kind = kind
        event.taskID = "t.123"
        for identifier in [event.identifier, event.localIdentifier] {
            #expect(
                await handler.openTeamNotification(identifier: identifier, taskID: "t.123", accountID: accountA)
                    == .opened("t.123"))
            #expect(
                await handler.openTeamNotification(identifier: identifier, taskID: "t", accountID: accountA)
                    == .ignored(.notReminder))
        }
    }

    @Test("A matching account alone cannot redirect a tap to another task", arguments: [false, true])
    func differentTask(legacy: Bool) async {
        let handler = handler(as: accountA)
        let follow = legacy ? followUp().localIdentifier : followUp().identifier
        let event = legacy ? team().localIdentifier : team().identifier
        #expect(await handler.openFollowUp(identifier: follow, target: ("other", accountA)) == .ignored(.notReminder))
        #expect(
            await handler.openTeamNotification(identifier: event, taskID: "other", accountID: accountA)
                == .ignored(.notReminder))
        #expect(
            WatchReminderResponse(
                identifier: follow, actionIdentifier: "tap", isDefaultAction: true,
                userInfo: ["opentodo.taskID": "other", "opentodo.accountID": accountA.rawValue]) == nil)
        await expectUntouched(handler)
    }

    @Test("A damaged identifier, or one that contradicts the user info, does nothing in the open account")
    func contradiction() async {
        let handler = handler(as: accountB)
        for identifier in [
            reminder(of: accountA).identifier, snooze(of: accountA).identifier,
            reminder("other", of: accountB).identifier, "opentodo.reminder.", "opentodo.reminder.a1/",
            "opentodo.reminder.a1/%%.r.1796723940000",
            "opentodo.snooze.a1/YWNjb3VudC1i.", followUp(of: accountB).identifier,
        ] {
            for action in ReminderNotificationAction.allCases {
                let response = ReminderNotificationResponse(
                    identifier: identifier, action: action, request: reminder(of: accountB))
                #expect(await handler.handle(response) == .ignored(.notReminder))
            }
        }
        for identifiers in [
            [followUp().identifier, team().identifier, location().identifier],
            ["opentodo.followup.a1/", "opentodo.team.a1/.assigned.t.1", "opentodo.location.a1/YWNjb3VudC1i."],
        ] {
            #expect(
                await taps(on: handler, identifiers, naming: accountB)
                    == Array(repeating: .ignored(.otherAccount), count: 3))
        }
        await expectUntouched(handler)
    }
}

/// The schedule with equal IDs in two accounts, and what Dayline 1.0 left pending.
@Suite("Scheduled notifications across accounts and the update from 1.0 (issue #60)")
@MainActor
struct AccountNotificationScheduleTests {
    private let center = FakeNotificationCenter()
    private let coordinator: ReminderCoordinator

    init() {
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
            center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
    }

    /// Task "t" with the reminder "r", which fired, and "next" in ten minutes.
    private func source() -> FakeReminderSource {
        FakeReminderSource(
            ReminderSnapshot(
                tasks: [reminderTask("t", title: "Buy milk")],
                reminders: [
                    timeReminder("r", task: "t", fireAt: firedAt),
                    timeReminder("next", task: "t", fireAt: reminderNow.adding(minutes: 10)),
                ]),
            protected: ProtectedReminders(team: Team.none, completesOccurrences: false, movesReminders: false))
    }

    private func next(of account: AccountID? = accountA, title: String? = nil) -> ReminderNotificationRequest {
        reminder("next", of: account, at: reminderNow.adding(minutes: 10), title: title)
    }

    private func open(_ account: AccountID) async {
        coordinator.follow(source(), account: account, holdingSnoozesOf: [accountA, accountB])
        await coordinator.waitUntilIdle()
    }

    /// A is encrypted, and not unlocked without a source, as `AppReminders.follow` reports it.
    private func openEncrypted(_ source: FakeReminderSource?) async {
        coordinator.setHidesTitles(true, keepingContentFreeOf: accountA)
        coordinator.follow(source, account: source == nil ? nil : accountA, keepingContentFreeOf: accountA)
        await coordinator.waitUntilIdle()
    }

    @Test("Equal reminders and snoozes of two accounts are pending side by side; only the open account's stay")
    func sideBySide() async {
        await center.add([next(), next(of: accountB)])
        await center.addSnooze(snooze())
        await center.addSnooze(snooze(of: accountB, until: reminderNow.adding(minutes: 30)))
        #expect(center.pendingIdentifiers.count == 4)
        let plan = ReminderSchedulePlan.diff(
            pending: [PendingReminderNotification(next())], wanted: [next(of: accountB)])
        #expect(plan == ReminderSchedulePlan(remove: [next().identifier], add: [next(of: accountB)]))

        // As before, a switch takes the other account's away and keeps its snooze for its return.
        await open(accountB)
        #expect(center.pendingRequests.map(\.accountID) == [accountB])
        #expect(center.snoozes.map(\.reminder.accountID) == [accountB])
        #expect(center.snoozes.map(\.fireAt) == [reminderNow.adding(minutes: 30)])
        await open(accountA)
        #expect(center.pendingIdentifiers == [next().identifier, snooze().identifier].sorted())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
    }

    @Test("What Dayline 1.0 scheduled comes through the update once, at its time")
    func update() async {
        center.setEarlier([next(title: "Buy milk")], snoozes: [snooze()])
        await open(accountA)
        #expect(center.pendingIdentifiers == [next().identifier, snooze().identifier].sorted())
        #expect(center.pendingRequests.map(\.fireAt) == [next().fireAt])
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
        #expect(center.calls.filter { $0.hasPrefix("adopt") }.count == 2)
        // The next launch asks again and finds nothing to move.
        #expect(await center.adoptEarlierReminders())
        #expect(center.calls.filter { $0.hasPrefix("adopt") }.count == 2)
        #expect(center.pendingIdentifiers.count == 2)
    }

    @Test("While its account is locked, an earlier build's notification stays as it was, only renamed")
    func locked() async {
        let kept = reminder("kept", at: reminderNow.adding(minutes: -6))
        center.setEarlier(
            [
                next(), reminder("titled", at: reminderNow.adding(minutes: 20), title: "Buy milk"),
                reminder("foreign", of: accountB, at: reminderNow.adding(minutes: 25)),
                reminder("unowned", of: nil, at: reminderNow.adding(minutes: 30)),
            ], snoozes: [snooze()])
        center.deliverEarlier(kept)
        center.deliverEarlier(reminder("shown", at: reminderNow.adding(minutes: -5), title: "Buy milk"))
        await openEncrypted(nil)
        #expect(center.pendingRequests == [next()])
        #expect(center.snoozes == [snooze()])
        #expect(center.pendingIdentifiers == [next().identifier, snooze().identifier].sorted())
        #expect(center.delivered == [kept.localIdentifier], "A delivered one cannot be renamed")

        // The plan after the unlock finds both as it wants them.
        let before = center.calls.count
        await openEncrypted(source())
        #expect(center.pendingRequests == [next()])
        #expect(center.snoozes == [snooze()])
        #expect(!center.calls.dropFirst(before).contains { $0.hasPrefix("add") || $0.hasPrefix("remove ") })
    }

    @Test("A snooze from the locked screen moves the pending snooze of an earlier build, it adds none")
    func snoozeWhileLocked() async {
        center.setEarlier(snoozes: [snooze(until: reminderNow.adding(days: 1))])
        let coordinator = coordinator
        let handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) }, protectsContent: { true },
            now: { reminderNow })
        await openEncrypted(nil)
        handler.followLocked(accountA, isDecided: true)
        let outcome = await handler.handle(
            ReminderNotificationResponse(
                identifier: snooze().localIdentifier, action: .snoozeOneHour, request: reminder()))
        #expect(outcome == .snoozed("t", until: snoozedTo))
        #expect(center.pendingIdentifiers == [snooze().identifier])
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
        #expect(center.snoozes.allSatisfy { $0.reminder.isContentFree(of: accountA) })
    }

    @Test("Without permission nothing can be renamed: a locked account's snooze waits as it is, then moves once")
    func lockedWithoutPermission() async {
        center.setAuthorization(.denied)
        center.setEarlier(snoozes: [snooze()])
        await openEncrypted(nil)
        #expect(center.pendingIdentifiers == [snooze().localIdentifier])

        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingIdentifiers == [snooze().identifier])
        #expect(center.snoozes == [snooze()])
        #expect(center.calls.filter { $0.hasPrefix("adopt") }.count == 1)
    }

    @Test("Without permission an earlier build's snooze is held, and returns once notifications are allowed")
    func heldWithoutPermission() async {
        center.setAuthorization(.denied)
        center.setEarlier(snoozes: [snooze()])
        await open(accountA)
        #expect(center.pendingIdentifiers.isEmpty)

        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.pendingIdentifiers == [next().identifier, snooze().identifier].sorted())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
    }
}

@Suite("Moving the pending notifications of Dayline 1.0 (issue #60)")
struct EarlierReminderAdoptionTests {
    private func pending(
        _ identifier: String, _ userInfo: [String: String]
    ) -> (identifier: String, userInfo: [AnyHashable: Any]) {
        (identifier: identifier, userInfo: userInfo)
    }

    private func earlier(_ request: ReminderNotificationRequest) -> (identifier: String, userInfo: [AnyHashable: Any]) {
        pending(request.localIdentifier, request.userInfo)
    }

    @Test("The first to fire moves first; what names no account, is damaged or is no reminder is left alone")
    func order() {
        let soon = reminder("soon", at: reminderNow.adding(minutes: 5))
        let late = reminder("late", at: reminderNow.adding(minutes: 90))
        let current = reminder("current", at: reminderNow.adding(minutes: 6))
        let adoption = EarlierReminderAdoption(
            [
                earlier(late), pending(snooze().localIdentifier, snooze().userInfo), earlier(soon),
                pending(current.identifier, current.userInfo),
                earlier(reminder("unowned", of: nil, at: reminderNow.adding(minutes: 7))),
                pending("opentodo.reminder.unreadable", [:]),
                pending("opentodo.reminder.other.1", soon.userInfo),
                pending(reminder(of: accountB).identifier, reminder().userInfo),
                pending(followUp().localIdentifier, followUp().userInfo),
                pending("another.app", soon.userInfo),
            ], at: reminderNow)
        #expect(
            adoption.steps.map(\.earlierIdentifier)
                == [soon.localIdentifier, snooze().localIdentifier, late.localIdentifier])
        #expect(adoption.steps.map(\.identifier) == [soon.identifier, snooze().identifier, late.identifier])
        #expect(adoption.steps.map(\.fireAt) == [soon.fireAt, snoozedTo, late.fireAt])
        #expect(adoption.steps.allSatisfy { !$0.isScheduled })
        #expect(!adoption.leavesSome)
    }

    @Test("One about to fire is left for later: between adding and removing, both could show")
    func aboutToFire() {
        let request = reminder(at: reminderNow.addingTimeInterval(1))
        let adoption = EarlierReminderAdoption([earlier(request)], at: reminderNow)
        #expect(adoption.steps.isEmpty)
        #expect(adoption.leavesSome)
    }

    @Test("When the app ended halfway, only the earlier one goes, also right before it fires")
    func halfway() {
        let request = reminder(at: reminderNow.addingTimeInterval(1))
        let adoption = EarlierReminderAdoption(
            [earlier(request), pending(request.identifier, request.userInfo)], at: reminderNow)
        #expect(adoption.steps.map(\.earlierIdentifier) == [request.localIdentifier])
        #expect(adoption.steps.map(\.isScheduled) == [true])
        #expect(!adoption.leavesSome)
    }
}
