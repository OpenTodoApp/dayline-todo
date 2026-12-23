import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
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

/// A time the test sets.
private final class TestDate: Sendable {
    let now = Mutex(reminderNow)
}

/// Issue #60: a switch from account A to B and back used to lose A's pending snoozes for
/// good. They now wait, and come back only after A's own data was checked. Without files,
/// as here, they wait in memory; ``ReminderSnoozeRestartTests`` has the files.
@Suite("Reminder snooze across an account switch (issue #60)")
@MainActor
struct ReminderSnoozeSwitchTests {
    private let center = FakeNotificationCenter()
    private let date = TestDate()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator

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

    /// `AppReminders.follow` hides titles before it follows a restricted account.
    @Test("Opening an account whose titles are hidden keeps the snoozes of the one before")
    func titlesHiddenByOther() async {
        await openAWithSnooze()
        coordinator.setHidesTitles(true)
        await open(accountB, holders: [accountA])
        #expect(center.snoozes.isEmpty)
        coordinator.setHidesTitles(false)
        await open(accountA, fired())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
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
            held.returning(
                to: accountB, in: fired(), now: reminderNow, showsTitles: true, allowsTimeSensitive: false, moves: nil
            ).isEmpty)
        #expect(
            held.returning(
                to: nil, in: fired(), now: reminderNow, showsTitles: true, allowsTimeSensitive: false, moves: nil
            ).isEmpty)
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

/// Issue #60, the same across a restart. Each ``Launch`` is the app started again: a new
/// coordinator on the same notification centre, settings and account folders, which is what
/// the system and the disk keep.
@Suite("Reminder snooze across a restart (issue #60)")
@MainActor
struct ReminderSnoozeRestartTests {
    private let center = FakeNotificationCenter()
    private let preferences = InMemoryReminderPreferencesStore(
        ReminderPreferences(isEnabled: true, showsTitles: true))
    private let date = TestDate()
    private let root: URL
    private let files: HeldSnoozeFiles

    @MainActor
    private struct Launch {
        let settings: ReminderSettingsModel
        let coordinator: ReminderCoordinator
        let files: HeldSnoozeFiles

        /// Opens `account`, or closes the open one, as ``ReminderSnoozeSwitchTests`` does. The
        /// session names the files only while an account is open.
        func open(
            _ account: AccountID?, _ snapshot: ReminderSnapshot = ReminderSnapshot(),
            holders: Set<AccountID> = [accountA, accountB]
        ) async {
            coordinator.follow(
                account == nil ? nil : FakeReminderSource(snapshot), account: account, holdingSnoozesOf: holders,
                heldIn: account == nil ? nil : files)
            await coordinator.waitUntilIdle()
        }

        /// As `AppReminders` follows the session, now and from now on.
        func follow(_ session: AccountSession) {
            let coordinator = coordinator
            let changed: @MainActor ((any Repository)?) -> Void = { [weak session] repository in
                coordinator.follow(
                    repository == nil ? nil : FakeReminderSource(fired()),
                    account: repository == nil ? nil : session?.account?.id,
                    holdingSnoozesOf: ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: true),
                    heldIn: HeldSnoozeFiles(session: session))
            }
            session.onRepositoryChange = changed
            changed(session.repository)
        }
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "ReminderSnoozeRestartTests-\(UUID().uuidString)", isDirectory: true)
        files = HeldSnoozeFiles(directory: root)
        for account in [accountA, accountB] { try makeFolder(of: account, in: files) }
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    private func makeFolder(of account: AccountID, in files: HeldSnoozeFiles) throws {
        try FileManager.default.createDirectory(
            at: files.directory.appendingPathComponent(account.rawValue, isDirectory: true),
            withIntermediateDirectories: true)
    }

    private func launch() -> Launch {
        let clock = date
        let settings = ReminderSettingsModel(store: preferences, center: center)
        return Launch(
            settings: settings,
            coordinator: ReminderCoordinator(
                scheduler: ReminderScheduler(center: center, now: { clock.now.withLock { $0 } }, limit: 3),
                settings: settings),
            files: files)
    }

    private func hasFile(_ account: AccountID, in files: HeldSnoozeFiles? = nil) -> Bool {
        FileManager.default.fileExists(atPath: (files ?? self.files).url(for: account).path)
    }

    /// A snoozed its reminder, B opened, and the app ended.
    private func parkA() async {
        let app = launch()
        await app.open(accountA, fired())
        await center.addSnooze(snoozed())
        await app.open(nil)
        await app.open(accountB, fired(title: "Task of B"))
    }

    @Test("A to B, restart, back to A: the snooze returns at its time, and its file is gone")
    func restart() async throws {
        defer { cleanUp() }
        await parkA()
        #expect(hasFile(accountA))

        let app = launch()
        // B has the same reminder and task IDs: nothing of A may land there.
        await app.open(accountB, fired(title: "Task of B"))
        app.coordinator.appBecameActive()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(center.pendingRequests.isEmpty)
        #expect(hasFile(accountA))
        #expect(!hasFile(accountB))

        await app.open(nil)
        await app.open(accountA, fired(title: "Buy oat milk"))
        let back = try #require(center.snoozes.first)
        #expect(center.snoozes.count == 1)
        #expect(back.identifier == snoozed().identifier)
        #expect(back.fireAt == snoozedTo)
        #expect(back.reminder.accountID == accountA)
        #expect(back.reminder.fireAt == firedAt)
        #expect(back.reminder.title == "Buy oat milk", "Read again from the account's data")
        #expect(!hasFile(accountA))

        // Once: when it is gone, neither the next plan nor the next launch brings it back.
        center.deliver(back)
        await launch().open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("Both accounts snoozed the same reminder ID: each gets its own back, also the one open at the restart")
    func sameIDs() async {
        defer { cleanUp() }
        var ofB = snoozed(of: accountB)
        ofB.fireAt = reminderNow.adding(minutes: 30)
        await parkA()
        await center.addSnooze(ofB)

        // B is open again after the restart, with its own snooze still pending until then.
        let app = launch()
        await app.open(accountB, fired())
        #expect(center.snoozes.map(\.fireAt) == [ofB.fireAt])
        #expect(center.snoozes.map(\.reminder.accountID) == [accountB])
        await app.open(accountA, fired())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
        #expect(center.snoozes.map(\.reminder.accountID) == [accountA])
        #expect(hasFile(accountB))
        #expect(!hasFile(accountA))
        await launch().open(accountB, fired())
        #expect(center.snoozes.map(\.fireAt) == [ofB.fireAt])
        #expect(center.snoozes.map(\.reminder.accountID) == [accountB])
    }

    @Test("The file holds two IDs and two times, no title, project or account")
    func content() async throws {
        defer { cleanUp() }
        await parkA()
        let held = HeldSnooze(
            reminderID: "r", taskID: "t", remindedAt: Int64(firedAt.timeIntervalSince1970) * 1_000,
            until: Int64(snoozedTo.timeIntervalSince1970) * 1_000)
        #expect(files.load(accountA) == [held])
        #expect(files.load(accountB).isEmpty)

        let data = try Data(contentsOf: files.url(for: accountA))
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(stored.keys) == ["version", "snoozes"])
        let snoozes = try #require(stored["snoozes"] as? [[String: Any]])
        #expect(snoozes.map { Set($0.keys) } == [["reminderID", "taskID", "remindedAt", "until"]])
        #expect(files.url(for: accountA).path.hasPrefix(root.appendingPathComponent(accountA.rawValue).path))
    }

    @Test(
        "A task or reminder that is gone or changed after the restart drops the snooze and its file",
        arguments: [
            ReminderSnapshot(),
            ReminderSnapshot(tasks: [reminderTask("t")]),
            ReminderSnapshot(tasks: [], reminders: [timeReminder("r", task: "t", fireAt: firedAt)]),
            ReminderSnapshot(
                tasks: [reminderTask("t")],
                reminders: [timeReminder("r", task: "t", fireAt: firedAt, deleted: true)]),
            ReminderSnapshot(
                tasks: [reminderTask("u")], reminders: [timeReminder("r", task: "u", fireAt: firedAt)]),
            fired(completed: true),
            fired(fireAt: reminderNow.adding(days: 1)),
            fired(dismissedAt: reminderNow),
        ])
    func changedMeanwhile(_ snapshot: ReminderSnapshot) async {
        defer { cleanUp() }
        await parkA()
        let app = launch()
        await app.open(accountA, snapshot)
        #expect(center.snoozes.isEmpty)
        #expect(!hasFile(accountA))
        await app.open(accountB)
        await app.open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("A damaged file or one of another version reads as no snoozes")
    func unreadableFile() async throws {
        defer { cleanUp() }
        await parkA()
        let url = files.url(for: accountA)
        let valid = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        let otherVersion = valid.replacingOccurrences(of: #""version":1"#, with: #""version":2"#)
        #expect(otherVersion != valid)
        for text in ["", "{", otherVersion] {
            try Data(text.utf8).write(to: url)
            await launch().open(accountA, fired())
            #expect(center.snoozes.isEmpty)
            #expect(!hasFile(accountA))
        }
        try Data(valid.utf8).write(to: url)
        await launch().open(accountA, fired())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
    }

    @Test("What expired is deleted while the account is still closed: at the next launch, or when the app is in front")
    func expired() async {
        defer { cleanUp() }
        var soon = snoozed("soon")
        soon.fireAt = reminderNow.adding(minutes: 10)
        let first = launch()
        await first.open(accountA, fired())
        await center.addSnooze(snoozed())
        await center.addSnooze(soon)
        await first.open(accountB)
        #expect(files.load(accountA).map(\.reminderID) == ["r", "soon"])

        date.now.withLock { $0 = soon.fireAt }
        first.coordinator.appBecameActive()
        await first.coordinator.waitUntilIdle()
        #expect(files.load(accountA).map(\.reminderID) == ["r"])

        date.now.withLock { $0 = snoozedTo }
        let app = launch()
        await app.open(accountB)
        #expect(!hasFile(accountA))
        await app.open(accountA, fired())
        #expect(center.snoozes.isEmpty)
        #expect(center.delivered.isEmpty)
    }

    @Test(
        "Turning reminders off deletes the files of accounts that were not open since the restart",
        arguments: [true, false])
    func remindersOff(whileOpen isOpen: Bool) async {
        defer { cleanUp() }
        await parkA()
        let app = launch()
        if isOpen { await app.open(accountB) }
        await app.settings.setRemindersEnabled(false)
        await app.settings.setRemindersEnabled(true)
        await app.coordinator.waitUntilIdle()
        // Before an account is open the files are not known yet: they go when it opens.
        if !isOpen { await app.open(accountB) }
        #expect(!hasFile(accountA))
        await app.open(accountA, fired())
        #expect(center.snoozes.isEmpty)
    }

    @Test("A launch with reminders off keeps no file")
    func launchedOff() async {
        defer { cleanUp() }
        await parkA()
        preferences.save(ReminderPreferences(isEnabled: false, showsTitles: true))
        await launch().open(accountB)
        #expect(!hasFile(accountA))
    }

    @Test("Without permission the snooze stays kept, also across another restart")
    func withoutPermission() async {
        defer { cleanUp() }
        await parkA()
        center.setAuthorization(.denied)
        await launch().open(accountA, fired())
        #expect(center.snoozes.isEmpty)
        #expect(hasFile(accountA))

        center.setAuthorization(.authorized)
        await launch().open(accountA, fired())
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
        #expect(!hasFile(accountA))
    }

    @Test("A sign-out deletes the file before it returns, and nothing that was still queued writes it again")
    func signedOut() async throws {
        defer { cleanUp() }
        await parkA()
        let app = launch()
        await app.open(accountB)
        app.coordinator.follow(nil, holdingSnoozesOf: [accountB])
        #expect(!hasFile(accountA), "The account's folder is deleted right after this")
        await app.coordinator.waitUntilIdle()

        // A closes for a switch and is signed out before the queue got to its snooze.
        await app.open(accountA, fired())
        await center.addSnooze(snoozed())
        app.coordinator.follow(nil, holdingSnoozesOf: [accountA, accountB])
        app.coordinator.follow(nil, holdingSnoozesOf: [accountB])
        await app.coordinator.waitUntilIdle()
        #expect(!hasFile(accountA))
        #expect(center.snoozes.isEmpty)

        // A late write does not bring the deleted folder back.
        let folder = root.appendingPathComponent(accountA.rawValue, isDirectory: true)
        try FileManager.default.removeItem(at: folder)
        files.save([HeldSnooze(reminderID: "r", taskID: "t", remindedAt: 0, until: 1)], of: accountA)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test("Through the account session: switch, relaunch, back, and a sign-out that leaves no file")
    func throughSession() async throws {
        defer { cleanUp() }
        let servers = AccountSessionServersTests()
        defer { servers.cleanUp() }
        let (session, a, b) = try await servers.two()
        let files = try #require(HeldSnoozeFiles(session: session))
        #expect(files.url(for: b).path == session.dataFolder?.heldSnoozes.path)
        // The fixture repositories make no folders.
        for account in [a, b] { try makeFolder(of: account, in: files) }

        let first = launch()
        first.follow(session)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        await first.coordinator.waitUntilIdle()
        await center.addSnooze(snoozed(of: a))
        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        await first.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(hasFile(a, in: files))

        let relaunched = servers.launch()
        #expect(relaunched.account?.id == b)
        let app = launch()
        app.follow(relaunched)
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        try await relaunched.switchServer(to: a)
        await relaunched.waitUntilOpened()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.fireAt) == [snoozedTo])
        #expect(center.snoozes.map(\.reminder.accountID) == [a])

        // Held again for B, and B signs out: A keeps its snooze, and loses it with its own.
        try await relaunched.switchServer(to: b)
        await relaunched.waitUntilOpened()
        await app.coordinator.waitUntilIdle()
        relaunched.gate.requestSignOut(unsentChangeCount: 0)
        relaunched.gate.confirmSignOut()
        #expect(hasFile(a, in: files))
        #expect(await eventually { !relaunched.isInTransition })
        try await relaunched.switchServer(to: a)
        await relaunched.waitUntilOpened()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.map(\.reminder.accountID) == [a])
        relaunched.gate.requestSignOut(unsentChangeCount: 0)
        relaunched.gate.confirmSignOut()
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(!hasFile(a, in: files))
        #expect(await eventually { !relaunched.isInTransition })
    }

    @Test("An encrypted account's file from before is deleted, and it never gets one")
    func encrypted() async throws {
        defer { cleanUp() }
        let servers = AccountSessionServersTests()
        defer { servers.cleanUp() }
        var result = AccountSessionServersTests.resultA()
        result.account.encryptionEnabled = true
        let account = servers.manager().store(result).account.id
        let session = servers.launch()
        let files = try #require(HeldSnoozeFiles(session: session))
        try makeFolder(of: account, in: files)
        files.save([HeldSnooze(reminderID: "r", taskID: "t", remindedAt: 0, until: .max)], of: account)
        #expect(hasFile(account, in: files))

        await center.addSnooze(snoozed(of: account))
        let app = launch()
        app.follow(session)
        await app.coordinator.waitUntilIdle()
        #expect(center.snoozes.isEmpty)
        #expect(!hasFile(account, in: files))
    }

    @Test("There are no files without a session or while the account list cannot be read")
    func noFiles() {
        defer { cleanUp() }
        #expect(HeldSnoozeFiles(session: nil) == nil)
        let servers = AccountSessionServersTests()
        defer { servers.cleanUp() }
        servers.registry.failLoad(true)
        let session = servers.launch()
        session.gate.onSignedIn?(AccountSessionServersTests.resultA())
        #expect(session.dataFolder != nil, "Signed in for this launch only")
        #expect(HeldSnoozeFiles(session: session) == nil, "Nobody else's file may be deleted for it")
    }
}
