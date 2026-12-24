import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let alpha = AccountID(rawValue: "account-alpha")
private let beta = AccountID(rawValue: "account-beta")
/// When the snoozed reminder "snoozed" fired, and when it was snoozed to.
private let firedAt = reminderNow.adding(minutes: -1)
private let snoozedTo = reminderNow.adding(minutes: 60)

/// One account's local copy. Like a repository's, every subscription hears of later changes, and
/// a closed one cannot be read.
private final class AccountCopy: ReminderSource {
    private struct State {
        var snapshot: ReminderSnapshot?
        var revision: UInt64 = 1
        var listeners: [AsyncStream<Void>.Continuation] = []
        /// What a server restore took out of sight (issue #81).
        var hidden: Set<TaskID> = []
        var gate: WriteGate?
    }
    private struct Closed: Error {}

    private let state: Mutex<State>

    init(_ snapshot: ReminderSnapshot?) { state = Mutex(State(snapshot: snapshot)) }

    var reminderRevision: UInt64 { state.withLock { $0.revision } }

    func reminderChanges() -> AsyncStream<Void> {
        let (stream, listener) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.listeners.append(listener) }
        return stream
    }

    func reminderSnapshot() async throws -> ReminderSnapshot {
        guard let snapshot = state.withLock({ $0.snapshot }) else { throw Closed() }
        return snapshot
    }

    /// An encrypted account's personal tasks can be completed.
    func protectedReminders() async -> ProtectedReminders {
        ProtectedReminders(team: Team.none, completesOccurrences: false, movesReminders: false)
    }

    /// A closed copy names none. The answer is what was true before the gate.
    func tasksHiddenByRestore(among tasks: Set<TaskID>) async -> Set<TaskID> {
        let (hidden, gate) = state.withLock { state in
            (state.snapshot == nil ? [] : state.hidden.intersection(tasks), state.gate)
        }
        await gate?.pass()
        return hidden
    }

    /// Holds the answers about a server restore at `gate`.
    func hold(at gate: WriteGate) { state.withLock { $0.gate = gate } }

    /// The coordinator listens for changes, so it took this copy as a source.
    var isFollowed: Bool { state.withLock { !$0.listeners.isEmpty } }

    /// - Parameter hidden: The tasks among those `snapshot` lacks that went in a server restore.
    func set(_ snapshot: ReminderSnapshot?, hiding hidden: Set<TaskID> = []) {
        let listeners = state.withLock { state in
            state.snapshot = snapshot
            state.hidden = hidden
            state.revision += 1
            return state.listeners
        }
        for listener in listeners { listener.yield() }
    }
}

/// The accounts signed in on the device, as the session answers for them.
@MainActor
private final class SignedIn {
    var known: ConnectedReminderAccounts.Known? = ConnectedReminderAccounts.Known(accounts: [alpha, beta])
    var sources: [AccountID: any ReminderSource] = [:]
    /// Holds the answer about the sources: another account's database is still opening.
    var gate: WriteGate?
    private(set) var asked = 0

    var accounts: ConnectedReminderAccounts {
        ConnectedReminderAccounts(
            known: { self.known },
            sources: {
                self.asked += 1
                let sources = self.sources
                await self.gate?.pass()
                return sources
            })
    }
}

/// A time the test sets.
private final class TestDate: Sendable {
    let now = Mutex(reminderNow)
}

/// Task "t" of `account` with reminders at `minutes` from now, named after them, and "snoozed",
/// which fired already. The IDs are the same in every account.
private func copy(of account: String, at minutes: [Double], completed: Bool = false) -> ReminderSnapshot {
    ReminderSnapshot(
        tasks: [reminderTask("t", title: "Task of \(account)", completed: completed)],
        reminders: [timeReminder("snoozed", task: "t", fireAt: firedAt)]
            + minutes.map { timeReminder("r\(Int($0))", task: "t", fireAt: reminderNow.adding(minutes: $0)) },
        projects: [])
}

private func notification(
    of account: AccountID?, at minutes: Double = 10, title: String? = "Leftover", isTimeSensitive: Bool = false
) -> ReminderNotificationRequest {
    ReminderNotificationRequest(
        reminderID: ReminderID("r\(Int(minutes))"), taskID: "t", fireAt: reminderNow.adding(minutes: minutes),
        title: title, accountID: account, project: title == nil ? nil : .inbox, isTimeSensitive: isTimeSensitive)
}

private func snooze(of account: AccountID, title: String? = "Leftover") -> SnoozedReminderRequest {
    SnoozedReminderRequest(
        reminder: ReminderNotificationRequest(
            reminderID: "snoozed", taskID: "t", fireAt: firedAt, title: title, accountID: account,
            project: title == nil ? nil : .inbox),
        fireAt: snoozedTo, choice: .oneHour)
}

/// Issue #60: the owner decided on 2026-12-23 that every connected account reminds, open or not.
/// Driven as `AppReminders` does: the account session says who is connected and where the
/// reminders of the accounts that are not open can be read.
@Suite("Reminders of all connected accounts (issue #60)")
@MainActor
struct ReminderAccountsTests {
    private let center = FakeNotificationCenter()
    private let date = TestDate()
    private let session = SignedIn()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator

    /// The limit stands for the system's 64.
    init() {
        let clock = date
        settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
            center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { clock.now.withLock { $0 } }, limit: 4),
            settings: settings)
        coordinator.connect(session.accounts)
    }

    /// Opens `account`, or closes the open one. Returns when the others are planned too.
    private func open(
        _ account: AccountID?, _ source: AccountCopy? = nil, holders: Set<AccountID> = [alpha, beta]
    ) async {
        coordinator.follow(source, account: account, holdingSnoozesOf: holders)
        await settle()
    }

    /// Asks for the other accounts again and waits for every plan that follows.
    private func settle() async {
        await coordinator.rescheduleNow()
        await coordinator.waitUntilIdle()
    }

    private func pending(of account: AccountID) -> [ReminderNotificationRequest] {
        center.pendingRequests.filter { $0.accountID == account }
    }

    private func snoozes(of account: AccountID) -> [SnoozedReminderRequest] {
        center.snoozes.filter { $0.reminder.accountID == account }
    }

    // MARK: - One schedule for all

    @Test("The same task and reminder IDs in two accounts: both remind, each with its own title and owner")
    func bothAccounts() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        #expect(pending(of: alpha).map(\.title) == ["Task of Alpha"])
        #expect(pending(of: beta).map(\.title) == ["Task of Beta"])
        #expect(
            center.pendingIdentifiers
                == [notification(of: alpha).identifier, notification(of: beta).identifier].sorted(),
            "The identifiers of 1.1 name the account already")
    }

    @Test("All accounts share one limit, snoozes included: whichever reminder fires first gets the slot")
    func sharedLimit() async throws {
        await center.addSnooze(snooze(of: beta))
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [20, 40, 80]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10, 30, 50])))
        #expect(center.pendingRequests.map(\.reminderID) == ["r10", "r20", "r30"])
        #expect(center.pendingRequests.map(\.accountID) == [alpha, beta, alpha])
        #expect(snoozes(of: beta).map(\.reminder.title) == ["Task of Beta"], "Checked with its own account's data")

        // The snooze is delivered: its slot goes to the next reminder, which is Beta's.
        center.deliver(try #require(center.snoozes.first))
        await settle()
        #expect(center.pendingRequests.map(\.reminderID) == ["r10", "r20", "r30", "r40"])
        #expect(center.pendingRequests.map(\.accountID) == [alpha, beta, alpha, beta])
    }

    @Test("A change in an account that is not open is scheduled, again and again")
    func inactiveChange() async {
        let other = AccountCopy(copy(of: "Beta", at: [10]))
        session.sources = [beta: other]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [15])))
        for minutes in [25.0, 35.0] {
            other.set(copy(of: "Beta", at: [minutes]))
            #expect(await eventually { pending(of: beta).map(\.fireAt) == [reminderNow.adding(minutes: minutes)] })
        }
        await center.addSnooze(snooze(of: beta))
        // Completed there: nothing of the task is left to remind of.
        other.set(copy(of: "Beta", at: [35], completed: true))
        #expect(await eventually { pending(of: beta).isEmpty && snoozes(of: beta).isEmpty })
        await coordinator.waitUntilIdle()
        #expect(pending(of: alpha).count == 1)
    }

    @Test("A full schedule whose first notification is due waits for the next one, not for the past")
    func boundary() {
        let next = ReminderSelection.nextBoundary(
            ReminderSnapshot(), now: reminderNow, window: ReminderSelection.window, limit: 2,
            scheduled: [notification(of: beta, at: -1), notification(of: alpha, at: 5)])
        #expect(next == reminderNow.adding(minutes: 5).addingTimeInterval(1))
    }

    // MARK: - Switches, sign-out and accounts that disappear

    @Test("A switch leaves the account that closes alone: pending, snoozed and delivered")
    func switching() async {
        let first = AccountCopy(copy(of: "Alpha", at: [10, 20]))
        let second = AccountCopy(copy(of: "Beta", at: [15]))
        session.sources = [beta: second]
        await open(alpha, first)
        await center.addSnooze(snooze(of: alpha))
        center.deliver(notification(of: alpha, at: -5))
        await settle()
        let before = pending(of: alpha)

        // Between the two repositories nothing of either can be read.
        session.sources = [:]
        await open(nil)
        #expect(pending(of: alpha) == before)
        #expect(pending(of: beta).count == 1)
        session.sources = [alpha: first]
        await open(beta, second)
        #expect(pending(of: alpha) == before)
        #expect(pending(of: beta).map(\.title) == ["Task of Beta"])
        #expect(snoozes(of: alpha).map(\.fireAt) == [snoozedTo])
        #expect(center.delivered == [notification(of: alpha, at: -5).identifier])
        #expect(!center.calls.contains("removeAll"))
    }

    @Test("The snooze of an account that opens is still there afterwards")
    func openingKeepsSnooze() async {
        let second = AccountCopy(copy(of: "Beta", at: []))
        session.sources = [beta: second]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [])))
        await center.addSnooze(snooze(of: beta))
        session.sources = [:]
        await open(beta, second)
        #expect(snoozes(of: beta).map(\.fireAt) == [snoozedTo])
        #expect(snoozes(of: beta).map(\.choice) == [.oneHour])
    }

    @Test("A sign-out removes that account's notifications only, and the other one goes on without an open account")
    func signOut() async {
        let other = AccountCopy(copy(of: "Beta", at: [10]))
        session.sources = [beta: other]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        await center.addSnooze(snooze(of: alpha))
        await center.addSnooze(snooze(of: beta))
        center.deliver(notification(of: alpha, at: -5))
        center.deliver(notification(of: beta, at: -5))

        // While Alpha's data is deleted, no other database opens.
        session.known = ConnectedReminderAccounts.Known(accounts: [beta])
        session.sources = [:]
        await open(nil, holders: [beta])
        #expect(pending(of: alpha).isEmpty)
        #expect(snoozes(of: alpha).isEmpty)
        #expect(pending(of: beta).count == 1)
        #expect(snoozes(of: beta).count == 1)
        #expect(center.delivered == [notification(of: beta, at: -5).identifier])

        other.set(copy(of: "Beta", at: [30]))
        session.sources = [beta: other]
        coordinator.connectedAccountsChanged()
        #expect(await eventually { pending(of: beta).map(\.reminderID) == ["r30"] })
    }

    @Test("The last account signs out: nothing stays")
    func lastSignOut() async {
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        session.known = ConnectedReminderAccounts.Known(accounts: [])
        await open(nil, holders: [])
        #expect(center.pendingIdentifiers.isEmpty)
        #expect(center.calls.contains("removeAll"))
    }

    @Test("Another account that is not connected any more loses its notifications; its snooze waits for the return")
    func disconnected() async {
        let other = AccountCopy(copy(of: "Beta", at: [10]))
        session.sources = [beta: other]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        await center.addSnooze(snooze(of: beta))
        center.deliver(notification(of: beta, at: -5))

        session.known = ConnectedReminderAccounts.Known(accounts: [alpha])
        session.sources = [:]
        coordinator.connectedAccountsChanged()
        await settle()
        #expect(center.pendingIdentifiers == [notification(of: alpha).identifier])
        #expect(center.delivered.isEmpty)

        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta])
        session.sources = [beta: other]
        coordinator.connectedAccountsChanged()
        await settle()
        #expect(pending(of: beta).count == 1)
        #expect(snoozes(of: beta).map(\.fireAt) == [snoozedTo])
    }

    @Test("A snooze that comes too late for its account's closing is scheduled from the closed account's data")
    func lateSnooze() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: []))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [])))
        await coordinator.serialized { coordinator in coordinator?.hold(snooze(of: beta)) }
        await coordinator.waitUntilIdle()
        #expect(snoozes(of: beta).map(\.reminder.title) == ["Task of Beta"])
    }

    @Test("Notifications without an owner never stay")
    func ownerless() async {
        center.setPending([PendingReminderNotification(notification(of: nil))])
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [])))
        #expect(center.pendingIdentifiers.isEmpty)
    }

    // MARK: - Accounts that cannot be read

    @Test("An account that cannot be read keeps its schedule within what the settings allow", arguments: [true, false])
    func unreadable(isClosed: Bool) async {
        settings.setAllowsTimeSensitive(true)
        center.setPending([PendingReminderNotification(notification(of: beta, isTimeSensitive: true))])
        await center.addSnooze(snooze(of: beta))
        session.sources = isClosed ? [beta: AccountCopy(nil)] : [:]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [20])))
        #expect(pending(of: beta) == [notification(of: beta, isTimeSensitive: true)])
        #expect(snoozes(of: beta) == [snooze(of: beta)])

        settings.setAllowsTimeSensitive(false)
        await coordinator.waitUntilIdle()
        #expect(pending(of: beta) == [notification(of: beta)])
        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        #expect(pending(of: beta) == [notification(of: beta, title: nil)])
        #expect(snoozes(of: beta) == [snooze(of: beta, title: nil)])
        #expect(pending(of: alpha).map(\.title) == [nil])
    }

    @Test("While the account list cannot be read, nobody signed out and nothing new is planned for the others")
    func unknownAccounts() async {
        center.setPending([PendingReminderNotification(notification(of: beta))])
        center.deliver(notification(of: beta, at: -5))
        session.known = nil
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [30]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [20])))
        #expect(pending(of: alpha).count == 1)
        #expect(pending(of: beta) == [notification(of: beta)])
        #expect(center.delivered == [notification(of: beta, at: -5).identifier])
        #expect(session.asked == 0)
    }

    @Test("At a launch nothing changes until the app says which account is open")
    func beforeFirstAccount() async {
        center.setPending([PendingReminderNotification(notification(of: beta))])
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha])
        coordinator.appBecameActive()
        coordinator.connectedAccountsChanged()
        await settle()
        #expect(pending(of: beta) == [notification(of: beta)])
        #expect(session.asked == 0)
    }

    // MARK: - Encrypted accounts (issue #81)

    @Test("The open account's database can't be opened at launch: its notifications stay, and the others are planned")
    func openDatabaseUnavailable() async {
        center.setPending([PendingReminderNotification(notification(of: alpha))])
        await center.addSnooze(snooze(of: alpha))
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [20]))]
        // As `AppReminders.connectedAccountsChanged` does: no source, and alpha is still signed in.
        await open(nil)
        #expect(pending(of: alpha).map(\.reminderID) == ["r10"])
        #expect(snoozes(of: alpha).count == 1)
        #expect(pending(of: beta).map(\.reminderID) == ["r20"])

        // It opens after a retry: its own plan replaces what was left, once.
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10, 30])))
        #expect(pending(of: alpha).map(\.reminderID) == ["r10", "r30"])
        #expect(pending(of: alpha).first?.title == "Task of Alpha")
        #expect(snoozes(of: alpha).count == 1)
        #expect(pending(of: beta).map(\.reminderID) == ["r20"])
    }

    @Test("A locked account keeps only what names nothing, and nothing new is scheduled for it")
    func locked() async {
        center.setPending([
            PendingReminderNotification(notification(of: beta, at: 10)),
            PendingReminderNotification(notification(of: beta, at: 20, title: nil)),
        ])
        await center.addSnooze(snooze(of: beta))
        center.deliver(notification(of: beta, at: -5))
        center.deliver(notification(of: beta, at: -6, title: nil))
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [beta])
        // The session never offers one. If it did, it would not be read.
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [30]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [40])), holders: [alpha])
        #expect(pending(of: beta) == [notification(of: beta, at: 20, title: nil)])
        #expect(snoozes(of: beta).isEmpty)
        #expect(center.delivered == [notification(of: beta, at: -6, title: nil).identifier])
        #expect(pending(of: alpha).count == 1)

        await center.addSnooze(snooze(of: beta, title: nil))
        await settle()
        #expect(snoozes(of: beta) == [snooze(of: beta, title: nil)], "Snoozed while it is locked")
        #expect(session.asked == 0, "No database opens for a locked account")
    }

    @Test("An account that turns out to be encrypted loses its titles without a switch")
    func newlyLocked() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        center.deliver(notification(of: beta, at: -5))
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [beta])
        session.sources = [:]
        await settle()
        #expect(pending(of: beta).isEmpty)
        #expect(center.delivered.isEmpty)
        #expect(pending(of: alpha).map(\.title) == ["Task of Alpha"])
    }

    @Test("An open encrypted account names nothing, unlocked or not; the other one follows Show Task Titles")
    func encryptedOpen() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        coordinator.setHidesTitles(true, keepingContentFreeOf: alpha)
        coordinator.follow(
            AccountCopy(copy(of: "Alpha", at: [10])), account: alpha, holdingSnoozesOf: [beta],
            keepingContentFreeOf: alpha)
        await settle()
        #expect(pending(of: alpha).map { $0.isContentFree(of: alpha) } == [true])
        #expect(pending(of: beta).map(\.title) == ["Task of Beta"])

        // Locked again, while the other account's database is closed.
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [alpha])
        session.sources = [:]
        coordinator.follow(nil, holdingSnoozesOf: [beta], keepingContentFreeOf: alpha)
        await settle()
        #expect(pending(of: alpha).map { $0.isContentFree(of: alpha) } == [true])
        #expect(pending(of: beta).map(\.title) == ["Task of Beta"])

        settings.setShowsTitles(false)
        await coordinator.waitUntilIdle()
        #expect(pending(of: beta).map(\.title) == [nil])
    }

    @Test("An open account that becomes encrypted loses what named its tasks, and only that")
    func becomesEncrypted() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        center.deliver(notification(of: alpha, at: -5))
        center.deliver(notification(of: beta, at: -5))
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [alpha])
        coordinator.setHidesTitles(true, keepingContentFreeOf: alpha)
        coordinator.follow(nil, holdingSnoozesOf: [beta], keepingContentFreeOf: alpha)
        await settle()
        #expect(pending(of: alpha).isEmpty)
        #expect(pending(of: beta).map(\.title) == ["Task of Beta"])
        #expect(center.delivered == [notification(of: beta, at: -5).identifier])
    }

    // MARK: - After a server restore (issue #81)

    /// Delivers one notification of every kind about `task` and returns their identifiers.
    private func deliverAll(about task: TaskID, of account: AccountID) -> Set<String> {
        var reminder = notification(of: account, at: -5)
        reminder.taskID = task
        reminder.reminderID = ReminderID("fired-\(task.rawValue)")
        center.deliver(reminder)
        let snoozed = SnoozedReminderRequest(reminder: reminder, fireAt: firedAt, choice: .tenMinutes)
        center.deliver(snoozed)
        return deliverOthers(about: task, of: account).union([reminder.identifier, snoozed.identifier])
    }

    /// The kinds that do not depend on the time reminders.
    private func deliverOthers(about task: TaskID, of account: AccountID) -> Set<String> {
        let followUp = ReminderFollowUpRequest(
            reason: .needsConnection, taskID: task, title: "Leftover", accountID: account)
        let team = TeamNotificationRequest(
            kind: .commented, taskID: task, title: "Leftover", excerpt: "Words", accountID: account, at: firedAt)
        var place = LocationNotificationRequest(
            reminderID: ReminderID("place-\(task.rawValue)"), taskID: task, direction: .arrive, firedAt: firedAt,
            title: "Leftover", placeName: "Somewhere")
        place.accountID = account
        center.deliver(followUp.identifier, userInfo: followUp.userInfo)
        center.deliver(team.identifier, userInfo: team.userInfo)
        center.deliver(place.identifier, userInfo: place.userInfo)
        return [followUp.identifier, team.identifier, place.identifier]
    }

    @Test(
        "After a restore every delivered kind about a lost task goes, in its account only, open or not",
        arguments: [true, false])
    func restoreTakesDelivered(isOpen: Bool) async {
        let first = AccountCopy(copy(of: "Alpha", at: [10]))
        let second = AccountCopy(copy(of: "Beta", at: [10]))
        session.sources = [beta: second]
        await open(alpha, first)
        let (loser, other) = isOpen ? (alpha, beta) : (beta, alpha)
        let lost = deliverAll(about: "t", of: loser)
        // The same task ID in the other account, and another task in this one.
        let kept = deliverAll(about: "t", of: other).union(deliverAll(about: "u", of: loser))
        await settle()
        #expect(center.delivered == lost.union(kept))

        (isOpen ? first : second).set(ReminderSnapshot(), hiding: ["t"])
        #expect(await eventually { center.delivered == kept })
        await coordinator.waitUntilIdle()
        #expect(center.delivered == kept)
        #expect(pending(of: loser).isEmpty)
        #expect(pending(of: other).count == 1)
        #expect(center.calls.filter { $0.hasPrefix("removeDelivered") } == ["removeDelivered 5 by identifier"])
    }

    @Test("With reminders off, what the team, a place or a button posted about a lost task goes all the same")
    func restoreWithRemindersOff() async {
        let first = AccountCopy(copy(of: "Alpha", at: [10]))
        await open(alpha, first)
        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        _ = deliverOthers(about: "t", of: alpha)
        let kept = deliverOthers(about: "u", of: alpha)
        first.set(ReminderSnapshot(), hiding: ["t"])
        #expect(await eventually { center.delivered == kept })
        await coordinator.waitUntilIdle()
        #expect(center.pendingIdentifiers.isEmpty)
    }

    @Test("A task that is only missing keeps what is delivered about it, and so does an account that has no answer")
    func missingIsNotLost() async {
        let first = AccountCopy(copy(of: "Alpha", at: [10]))
        let second = AccountCopy(copy(of: "Beta", at: [10]))
        session.sources = [beta: second]
        await open(alpha, first)
        let mine = deliverAll(about: "t", of: alpha)
        let delivered = mine.union(deliverAll(about: "t", of: beta))

        // Not listed for the moment, deleted, or revoked without a restore.
        first.set(ReminderSnapshot())
        second.set(ReminderSnapshot())
        await settle()
        #expect(center.delivered == delivered)

        // A restore took Beta's task, but its database cannot be read, or is not open.
        second.set(nil, hiding: ["t"])
        await settle()
        #expect(center.delivered == delivered)
        session.sources = [:]
        await settle()
        #expect(center.delivered == delivered)

        second.set(ReminderSnapshot(), hiding: ["t"])
        session.sources = [beta: second]
        await settle()
        #expect(center.delivered == mine)
    }

    @Test("A switch removes nothing for a restore; the account that lost the task cleans up once it can be read")
    func restoreAcrossSwitch() async {
        let second = AccountCopy(ReminderSnapshot())
        second.set(ReminderSnapshot(), hiding: ["t"])
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [])))
        let mine = notification(of: alpha, at: -5)
        let theirs = notification(of: beta, at: -5)
        center.deliver(mine)
        center.deliver(theirs)

        // Between two repositories nothing of either can be read.
        await open(nil)
        #expect(center.delivered == [mine.identifier, theirs.identifier])
        session.sources = [beta: second]
        coordinator.connectedAccountsChanged()
        await settle()
        #expect(center.delivered == [mine.identifier])
    }

    /// What can happen while an account still looks up what a restore took.
    enum Meanwhile: CaseIterable {
        case openedAgain, switched, otherSource, locked, newerData
    }

    @Test(
        "An answer from before a switch, another source, a lock or newer data removes nothing",
        arguments: Meanwhile.allCases)
    func lateRestoreAnswer(_ event: Meanwhile) async {
        let first = AccountCopy(copy(of: "Alpha", at: []))
        let second = AccountCopy(copy(of: "Beta", at: []))
        session.sources = [beta: second]
        await open(alpha, first)
        let isOpen = event != .otherSource && event != .locked
        let (old, loser, other) = isOpen ? (first, alpha, beta) : (second, beta, alpha)
        let kept = deliverOthers(about: "t", of: other)
        let delivered = kept.union(deliverOthers(about: "t", of: loser))
        let gate = WriteGate()
        old.hold(at: gate)
        old.set(ReminderSnapshot(), hiding: ["t"])
        await gate.reached()

        // The answer names the task. Before it arrives, the task is back or its account locked.
        let back = copy(of: "Back", at: [])
        let new = event == .newerData ? old : AccountCopy(back)
        switch event {
        case .openedAgain:
            coordinator.follow(new, account: alpha)
        case .switched:
            session.sources = [alpha: new]
            coordinator.follow(second, account: beta)
        case .otherSource:
            session.sources = [beta: new]
            coordinator.connectedAccountsChanged()
            #expect(await eventually { new.isFollowed })
        case .locked:
            session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [beta])
            coordinator.connectedAccountsChanged()
        case .newerData:
            old.set(back)
        }
        await gate.open()
        await settle()
        #expect(center.delivered == delivered)

        // Once the account can be read and still lacks the task, the next answer counts.
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta])
        if event == .locked { session.sources = [beta: new] }
        new.set(ReminderSnapshot(), hiding: ["t"])
        await settle()
        #expect(center.delivered == kept)
    }

    @Test("A locked account is not asked what a restore took, although its source is still there")
    func lockedIsNotAsked() async {
        let second = AccountCopy(copy(of: "Beta", at: []))
        session.sources = [beta: second]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [])))
        let delivered = deliverOthers(about: "t", of: beta)

        // The list says so at once, before the coordinator hears of it.
        session.known = ConnectedReminderAccounts.Known(accounts: [alpha, beta], locked: [beta])
        second.set(ReminderSnapshot(), hiding: ["t"])
        await coordinator.reschedule().value
        await coordinator.waitUntilIdle()
        #expect(center.delivered == delivered)
    }

    @Test("Reminders turned off while the answer is on its way: what doesn't depend on them goes all the same")
    func remindersOffBeforeAnswer() async {
        let first = AccountCopy(copy(of: "Alpha", at: [10]))
        await open(alpha, first)
        _ = deliverOthers(about: "t", of: alpha)
        let kept = deliverOthers(about: "u", of: alpha)
        let gate = WriteGate()
        first.hold(at: gate)
        first.set(ReminderSnapshot(), hiding: ["t"])
        await gate.reached()

        await settings.setRemindersEnabled(false)
        await gate.open()
        await coordinator.waitUntilIdle()
        #expect(center.delivered == kept)
        #expect(center.pendingIdentifiers.isEmpty)
    }

    // MARK: - Settings, permission and time

    @Test("Titles and Time Sensitive follow the settings in every account, and turning reminders off ends all")
    func settingsForAll() async {
        settings.setAllowsTimeSensitive(true)
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        #expect(center.pendingRequests.map(\.isTimeSensitive) == [true, true])
        settings.setAllowsTimeSensitive(false)
        settings.setShowsTitles(false)
        await settle()
        #expect(center.pendingRequests.map(\.isTimeSensitive) == [false, false])
        #expect(center.pendingRequests.map(\.title) == [nil, nil])

        await settings.setRemindersEnabled(false)
        let asked = session.asked
        await settle()
        #expect(center.pendingIdentifiers.isEmpty)
        #expect(session.asked == asked, "No other database opens")
        await settings.setRemindersEnabled(true)
        await settle()
        #expect(Set(center.pendingRequests.map(\.accountID)) == [alpha, beta])
    }

    @Test("Without permission no other database opens; once it is given, both accounts remind")
    func permission() async {
        center.setAuthorization(.denied)
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        #expect(center.pendingIdentifiers.isEmpty)
        #expect(session.asked == 0)
        center.setAuthorization(.authorized)
        coordinator.appBecameActive()
        #expect(await eventually { center.pendingRequests.count == 2 })
    }

    @Test("A database that opens slowly holds up neither the open account nor a sign-out")
    func slowSources() async {
        let gate = WriteGate()
        session.gate = gate
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        coordinator.follow(
            AccountCopy(copy(of: "Alpha", at: [10])), account: alpha, holdingSnoozesOf: [alpha, beta])
        await gate.reached()
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.map(\.accountID) == [alpha])

        session.known = ConnectedReminderAccounts.Known(accounts: [])
        coordinator.follow(nil)
        await coordinator.waitUntilIdle()
        #expect(center.pendingIdentifiers.isEmpty)

        // What it found belongs to accounts that are gone.
        await gate.open()
        await settle()
        #expect(center.pendingIdentifiers.isEmpty)
    }

    @Test("A background run waits for the other accounts, a button does not, and an expired run stops waiting")
    func waiting() async {
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10])))
        let gate = WriteGate()
        session.gate = gate
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [10]))]
        let expired = Task { await coordinator.rescheduleNow(reconcileSince: .now) }
        await gate.reached()
        await coordinator.rescheduleNow(reconcileSince: .now, asksConnected: false)
        expired.cancel()
        await expired.value
        #expect(pending(of: beta).isEmpty)

        let run = Task { await coordinator.rescheduleNow(reconcileSince: .now) }
        await gate.open()
        await run.value
        #expect(pending(of: beta).count == 1)
    }

    @Test("Time that passes brings the later reminders of every account in")
    func laterReminders() async {
        session.sources = [beta: AccountCopy(copy(of: "Beta", at: [20, 40, 60]))]
        await open(alpha, AccountCopy(copy(of: "Alpha", at: [10, 30, 50])))
        #expect(center.pendingRequests.map(\.reminderID) == ["r10", "r20", "r30", "r40"])
        for request in center.pendingRequests.prefix(2) { center.deliver(request) }
        date.now.withLock { $0 = reminderNow.adding(minutes: 25) }
        await settle()
        #expect(center.pendingRequests.map(\.reminderID) == ["r30", "r40", "r50", "r60"])
        #expect(center.pendingRequests.map(\.accountID) == [alpha, beta, alpha, beta])
    }
}
