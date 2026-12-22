import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let accountA = AccountID(rawValue: "account-a")
private let accountB = AccountID(rawValue: "account-b")
/// When the snoozed reminder fired, and when it was snoozed to.
private let firedAt = reminderNow.adding(minutes: -1)
private let snoozedTo = reminderNow.adding(minutes: 60)

/// The notification of reminder "r" of task "t" as `account` snoozed it, with its title.
private func snoozed(_ reminder: ReminderID = "r", of account: AccountID? = accountA) -> SnoozedReminderRequest {
    SnoozedReminderRequest(
        reminder: ReminderNotificationRequest(
            reminderID: reminder, taskID: "t", fireAt: firedAt, title: "Buy milk", accountID: account,
            project: .named("Errands")),
        fireAt: snoozedTo)
}

/// Task "t" with the reminder "r" that fired, as an account's local copy has them.
private func fired(
    title: String = "Buy milk", completed: Bool = false, projects: [Project] = [], fireAt: Date = firedAt,
    dismissedAt: Date? = nil, others: [(String, Double)] = []
) -> ReminderSnapshot {
    let later = others.map { timeReminder($0.0, task: "t", fireAt: reminderNow.adding(minutes: $0.1)) }
    return ReminderSnapshot(
        tasks: [reminderTask("t", title: title, projectID: projects.first?.id, completed: completed)],
        reminders: [timeReminder("r", task: "t", fireAt: fireAt, dismissedAt: dismissedAt)] + later,
        projects: projects)
}

/// Issue #60: a switch from account A to B and back used to lose A's pending snoozes for
/// good. They now wait in memory, and come back only after A's own data was checked.
@Suite("Reminder snooze across an account switch (issue #60)")
@MainActor
struct ReminderSnoozeSwitchTests {
    private let center = FakeNotificationCenter()
    private let date = TestDate()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator

    private final class TestDate: Sendable {
        let now = Mutex(reminderNow)
    }

    init() {
        let clock = date
        settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
            center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { clock.now.withLock { $0 } }, limit: 3),
            settings: settings)
    }

    /// Opens `account` with `snapshot`, or closes the open one, as the app's session reports it.
    private func open(
        _ account: AccountID?, _ snapshot: ReminderSnapshot = ReminderSnapshot(),
        holders: Set<AccountID> = [accountA, accountB]
    ) async {
        coordinator.follow(
            account == nil ? nil : FakeReminderSource(snapshot), account: account, holdingSnoozesOf: holders)
        await coordinator.waitUntilIdle()
    }

    /// A is open with its reminder snoozed.
    private func openAWithSnooze() async {
        await open(accountA, fired())
        await center.addSnooze(snoozed())
    }

    @Test("Away and back: the snooze returns at its time, and is gone while the other account is open")
    func awayAndBack() async throws {
        await openAWithSnooze()

        await open(nil)
        #expect(center.snoozes.isEmpty)
        // B has the same reminder and task IDs: nothing of A may land there.
        await open(accountB, fired(title: "Task of B"))
        coordinator.appBecameActive()
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(center.snoozes.isEmpty)
        #expect(center.pendingRequests.isEmpty)
        #expect(center.delivered.isEmpty)

        await open(nil)
        await open(accountA, fired(title: "Buy oat milk"))
        let back = try #require(center.snoozes.first)
        #expect(center.snoozes.count == 1)
        #expect(back.identifier == snoozed().identifier)
        #expect(back.fireAt == snoozedTo)
        #expect(back.reminder.accountID == accountA)
        #expect(back.reminder.fireAt == firedAt, "Complete still checks the occurrence it was about")
        #expect(back.reminder.title == "Buy oat milk", "Read again from the account's data")
        #expect(back.reminder.project == .inbox)

        // Once: when it is gone, the next plan does not bring it back.
        center.deliver(back)
        coordinator.appBecameActive()
        await coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
    }

    @Test("Without a pause between the switches, and again on the next round trip")
    func quickSwitches() async {
        await openAWithSnooze()
        for _ in 0..<2 {
            coordinator.follow(nil, holdingSnoozesOf: [accountA, accountB])
            coordinator.follow(FakeReminderSource(fired()), account: accountB, holdingSnoozesOf: [accountA, accountB])
            coordinator.follow(FakeReminderSource(fired()), account: accountA, holdingSnoozesOf: [accountA, accountB])
            await coordinator.waitUntilIdle()
            #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
            #expect(center.snoozes.map(\.reminder.accountID) == [accountA])
        }
    }

    @Test("With titles off, the snooze returns without title and project")
    func titlesOff() async {
        await openAWithSnooze()
        await open(accountB)
        settings.setShowsTitles(false)
        await open(accountA, fired())
        #expect(center.snoozes.map(\.reminder.title) == [nil])
        #expect(center.snoozes.map(\.reminder.project) == [nil])
    }

    @Test("What is held names no title or project, and only the account's own snoozes are held")
    func heldContent() {
        var held = HeldSnoozes()
        held.hold([snoozed(), snoozed("other", of: accountB), snoozed("legacy", of: nil)], of: accountA)
        var text = ""
        dump(held, to: &text)
        #expect(!text.contains("Buy milk"))
        #expect(!text.contains("Errands"))
        #expect(!text.contains("other"))
        #expect(!text.contains("legacy"))
        #expect(
            held.returning(to: accountB, in: fired(), now: reminderNow, showsTitles: true, moves: nil).isEmpty)
        #expect(held.returning(to: nil, in: fired(), now: reminderNow, showsTitles: true, moves: nil).isEmpty)
    }

    @Test("A snooze whose time passed while the account was closed is dropped, not shown late")
    func expired() async {
        await openAWithSnooze()
        await open(accountB)
        date.now.withLock { $0 = snoozedTo }
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)
        #expect(center.delivered.isEmpty)
    }

    @Test(
        "A task or reminder that changed meanwhile drops the snooze for good",
        arguments: [
            ReminderSnapshot(),
            fired(completed: true),
            fired(fireAt: reminderNow.adding(days: 1)),
            fired(dismissedAt: reminderNow),
            fired(projects: [Project(id: "p", name: "Archive", isArchived: true)]),
            ReminderSnapshot(
                tasks: [reminderTask("u")], reminders: [timeReminder("r", task: "u", fireAt: firedAt)]),
        ])
    func changedMeanwhile(_ snapshot: ReminderSnapshot) async {
        await openAWithSnooze()
        await open(accountB)
        await open(accountA, snapshot)
        #expect(center.snoozes.isEmpty)
        // As it was before: too late, the snooze is not held any more.
        await open(accountB)
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("An account that signed out or became restricted loses its snoozes, also while it is closed")
    func signedOutOrRestricted() async {
        // At the moment it closes.
        await openAWithSnooze()
        await open(nil, holders: [accountB])
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)

        // Later, while B is open.
        await center.addSnooze(snoozed())
        await open(accountB)
        await open(accountB, holders: [accountB])
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("Turning reminders off drops the snoozes of closed accounts too")
    func remindersOff() async {
        await openAWithSnooze()
        await open(accountB)
        await settings.setRemindersEnabled(false)
        await settings.setRemindersEnabled(true)
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("Without permission nothing is scheduled; the snooze stays held until it can be")
    func withoutPermission() async {
        await openAWithSnooze()
        await open(accountB)
        center.setAuthorization(.denied)
        await open(accountA, fired())
        #expect(center.snoozes.isEmpty)
        await open(accountB)

        center.setAuthorization(.authorized)
        await open(accountA, fired())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
    }

    @Test("A snooze that returns counts against the system's limit")
    func returningTakesASlot() async {
        let snapshot = fired(others: [("x", 5), ("y", 6), ("z", 7)])
        await open(accountA, snapshot)
        #expect(center.pendingRequests.map(\.reminderID) == ["x", "y", "z"])
        await center.addSnooze(snoozed())
        await open(accountB)
        await open(accountA, snapshot)
        #expect(center.snoozes.count == 1)
        #expect(center.pendingRequests.map(\.reminderID) == ["x", "y"])
    }

    /// `AppReminders` asks at the moment the session reports the closed repository.
    @Test("The session names the account that closes for a switch, but not for a sign-out or while restricted")
    func holdersOfSession() async throws {
        let servers = AccountSessionServersTests()
        defer { servers.cleanUp() }
        let (session, a, b) = try await servers.two()
        var atClose: [Set<AccountID>] = []
        session.onRepositoryChange = { [weak session] repository in
            guard repository == nil else { return }
            atClose.append(ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: true))
        }
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: false) == [b])
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(atClose == [[a, b], [b]])
        #expect(ReminderCoordinator.snoozeHolders(in: nil, disclosesOpenAccount: true).isEmpty)
        #expect(await eventually { !session.isInTransition })
    }

    @Test("An encrypted account never holds snoozes")
    func encryptedHoldsNone() {
        let servers = AccountSessionServersTests()
        defer { servers.cleanUp() }
        var result = AccountSessionServersTests.resultA()
        result.account.encryptionEnabled = true
        _ = servers.manager().store(result)
        #expect(ReminderCoordinator.snoozeHolders(in: servers.launch(), disclosesOpenAccount: true).isEmpty)
    }
}
