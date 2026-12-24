import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// What the user did with a notification of the task "same-task", which both servers have.
private enum Tap: CustomTestStringConvertible {
    case button(ReminderNotificationAction)
    case followUp

    var testDescription: String {
        switch self {
        case .button(let action): action.rawValue
        case .followUp: "follow-up"
        }
    }
}

/// The time a response has, which ends when the test says so.
private final class Budget: Sendable {
    private let sleeper = ManualSleeper()
    private let log = Mutex<[Duration]>([])

    /// Every timer that was started, in order.
    var started: [Duration] { log.withLock { $0 } }
    var isRunning: Bool { !sleeper.pending.isEmpty }

    func end() { sleeper.fire() }

    func sleep(_ duration: Duration) async throws {
        log.withLock { $0.append(duration) }
        try await sleeper.clock.sleep(duration)
    }
}

/// A launch with the servers A and B, A being the open one. No database opens before the test says
/// so. The handler follows the session as the app's does (`AppAccounts.repositoryDidChange`).
@MainActor
private struct ColdStart {
    let a: AccountID
    let b: AccountID
    let session: AccountSession
    let handler: ReminderResponseHandler
    let databases: OpeningInBackgroundTests.Databases
    let center: FakeNotificationCenter
    let poster: FakeFollowUpPoster
    let budget: Budget
    let alpha = Self.repository("Alpha")
    let beta = Self.repository("Beta")

    private static func repository(_ title: String) -> FixtureRepository {
        FixtureRepository(
            tasks: [reminderTask("same-task", title: title)],
            reminders: [timeReminder("r", task: "same-task", fireAt: reminderNow)], now: { reminderNow })
    }

    func perform(_ tap: Tap, owner: AccountID) async -> ReminderResponseOutcome {
        switch tap {
        case .button(let action):
            let request = ReminderNotificationRequest(
                reminderID: "r", taskID: "same-task", fireAt: reminderNow, title: "Title", accountID: owner,
                category: .reminder)
            return await handler.handle(
                ReminderNotificationResponse(identifier: request.identifier, action: action, request: request))
        case .followUp:
            let request = ReminderFollowUpRequest(
                reason: .needsConnection, taskID: "same-task", title: nil, accountID: owner)
            return await handler.openFollowUp(
                identifier: request.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: request.userInfo))
        }
    }

    /// Starts `tap` and returns once it waits.
    func start(_ tap: Tap, owner: AccountID) async throws -> Task<ReminderResponseOutcome, Never> {
        let timers = budget.started.count
        let running = Task { await perform(tap, owner: owner) }
        try #require(await eventually { budget.started.count == timers + 1 && budget.isRunning })
        return running
    }

    /// Ends the try to open a database with this number, once it has begun.
    func open(_ attempt: Int, _ repository: FixtureRepository) async throws {
        try #require(await eventually { databases.attempts.count > attempt })
        try databases.finish(attempt, with: .success(OpenedRepository(repository: repository)))
    }

    func isCompleted(_ repository: FixtureRepository) async throws -> Bool {
        let task = try await repository.currentTask("same-task")
        return try #require(task).isCompleted
    }

    func signOut() {
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
    }

    /// The one wait in all is over, and its timer with it.
    func expectOneWait(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(budget.started == [ReminderResponseHandler.accountWait], sourceLocation: sourceLocation)
        #expect(!budget.isRunning, sourceLocation: sourceLocation)
    }
}

/// Notification buttons and taps that arrive while an account opens, closes or signs out, or before
/// the account list can be read (issue #60).
extension AccountSessionServersTests {
    private func coldStart(encryption: Bool? = false, listIsReadable: Bool = true) throws -> ColdStart {
        let setup = manager()
        var (first, second) = (Self.resultA(), Self.resultB())
        first.account.encryptionEnabled = false
        second.account.encryptionEnabled = encryption
        let a = setup.store(first).account.id
        let b = setup.store(second).account.id
        _ = try setup.select(a)
        registry.failLoad(!listIsReadable)
        let databases = OpeningInBackgroundTests.Databases()
        let session = AccountSession.openingInBackground(
            manager: manager(), signInService: service(), transport: PausableTransport(fixture.transport),
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { _, _, url in try await databases.open(url) }
        let (center, poster, budget) = (FakeNotificationCenter(), FakeFollowUpPoster(), Budget())
        let handler = ReminderResponseHandler(
            center: center, followUps: poster, showsTitles: { true }, now: { reminderNow },
            sleep: { try await budget.sleep($0) })
        handler.connectedSession = session
        session.onRepositoryChange = { [weak session] _ in
            guard let session, !session.isAccountDataPending else { return }
            handler.follow(session: session)
        }
        return ColdStart(
            a: a, b: b, session: session, handler: handler, databases: databases, center: center, poster: poster,
            budget: budget)
    }

    // MARK: - The open account's database is still opening

    /// - Parameter opens: whether the open account's database can be opened. The other one's doesn't
    ///   depend on it.
    @Test(
        "A button of the other server that starts the app waits for the open one, then acts on its own server",
        arguments: [true, false])
    func inactiveCompleteAtLaunch(_ opens: Bool) async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let complete = try await start.start(.button(.complete), owner: start.b)
        #expect(start.databases.attempts == [manager().databaseURL(for: start.a)], "One database at a time")
        if opens {
            try await start.open(0, start.alpha)
        } else {
            try start.databases.finish(0, with: .failure(DatabaseUnavailable(.openFailed)))
        }
        try await start.open(1, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(start.databases.attempts.last == manager().databaseURL(for: start.b))
        #expect(try await start.isCompleted(start.beta))
        #expect(try await !start.isCompleted(start.alpha))
        #expect(start.session.account?.id == start.a, "The window keeps its account")
        #expect(start.poster.posted.isEmpty)
        start.expectOneWait()
    }

    @Test("A snooze of the other server that starts the app keeps its title")
    func inactiveSnoozeAtLaunch() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let snooze = try await start.start(.button(.snoozeOneHour), owner: start.b)
        try await start.open(0, start.alpha)
        try await start.open(1, start.beta)
        #expect(await snooze.value == .snoozed("same-task", until: reminderNow.addingTimeInterval(3600)))
        let pending = await start.center.pendingSnoozes()
        #expect(pending.map(\.reminder.accountID) == [start.b])
        #expect(pending.first?.reminder.title == "Title")
        start.expectOneWait()
    }

    /// - Parameter opensFirst: the open account's database opens in time, but not the other's. Both
    ///   share one budget.
    @Test("After ten seconds in all nothing is written, also not later", arguments: [false, true])
    func inactiveButtonGivesUp(_ opensFirst: Bool) async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let complete = try await start.start(.button(.complete), owner: start.b)
        if opensFirst {
            try await start.open(0, start.alpha)
            try #require(await eventually { start.databases.attempts.count == 2 })
        }
        start.budget.end()
        #expect(await complete.value == .ignored(.accountUnavailable))
        #expect(start.poster.posted.map(\.reason) == [.accountUnavailable])
        #expect(start.poster.posted.first?.accountID == start.b)
        start.expectOneWait()

        // Too late.
        if opensFirst {
            try await start.open(1, start.beta)
            #expect(Set(await start.session.connectedReminderSources().keys) == [start.b])
        } else {
            try await start.open(0, start.alpha)
            await start.session.waitUntilOpened()
        }
        #expect(await staysTrue { start.databases.attempts.count == (opensFirst ? 2 : 1) })
        #expect(try await !start.isCompleted(start.beta))
        #expect(try await !start.isCompleted(start.alpha))
        #expect(start.poster.posted.count == 1)
    }

    @Test("A snooze that waited in vain comes back once, without a title")
    func inactiveSnoozeGivesUp() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let snooze = try await start.start(.button(.snoozeOneHour), owner: start.b)
        start.budget.end()
        #expect(await snooze.value == .snoozed("same-task", until: reminderNow.addingTimeInterval(3600)))
        let pending = await start.center.pendingSnoozes()
        #expect(pending.map(\.reminder.accountID) == [start.b])
        #expect(pending.first?.reminder.title == nil)
        start.expectOneWait()
        try await start.open(0, start.alpha)
    }

    @Test("Nobody waits for what no opening changes: an unknown account, or one that stays locked")
    func nothingToWaitFor() async throws {
        defer { cleanUp() }
        let start = try coldStart(encryption: true)
        let unknown = AccountID(rawValue: "never-signed-in")
        for tap in [Tap.button(.complete), .button(.snoozeOneHour), .button(.open), .followUp] {
            #expect(await start.perform(tap, owner: unknown) == .ignored(.otherAccount))
        }
        #expect(start.budget.started.isEmpty)
        // The open account's database is still opening.
        #expect(await start.perform(.button(.complete), owner: start.b) == .ignored(.accountLocked))
        #expect(!start.budget.isRunning)
        #expect(start.poster.posted.map(\.reason) == [.accountLocked])
        #expect(start.session.account?.id == start.a)
        try await start.open(0, start.alpha)
    }

    // MARK: - Opening a task of the other server

    @Test(
        "A tap that starts the app opens the other server after the open one",
        arguments: [Tap.button(.open), .followUp])
    fileprivate func openAtLaunch(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let open = try await start.start(tap, owner: start.b)
        #expect(start.session.account?.id == start.a, "Nothing closes while its database is opening")
        try await start.open(0, start.alpha)
        try await start.open(1, start.beta)
        #expect(await open.value == .opened("same-task"))
        #expect(start.session.account?.id == start.b)
        #expect(start.handler.router.pending == TaskRef("same-task", owner: .account(start.b)))
        start.expectOneWait()
    }

    @Test("A server that takes too long to open shows no task later", arguments: [Tap.button(.open), .followUp])
    fileprivate func openGivesUp(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let open = try await start.start(tap, owner: start.b)
        try await start.open(0, start.alpha)
        try #require(await eventually { start.databases.attempts.count == 2 })
        start.budget.end()
        #expect(await open.value == .ignored(.accountUnavailable))
        start.expectOneWait()
        try await start.open(1, start.beta)
        await start.session.waitUntilOpened()
        #expect(start.session.account?.id == start.b)
        #expect(start.handler.router.pending == nil)
    }

    @Test("A switch that is not ready in time is taken back, not made later")
    func switchGivesUp() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        try await start.open(0, start.alpha)
        await start.session.waitUntilOpened()
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        // As the app's: a cancelled switch is refused.
        start.session.prepareForServerChange = {
            for await _ in held { break }
            return !Task.isCancelled
        }
        let open = try await start.start(.button(.open), owner: start.b)
        try #require(await eventually { start.session.isChangingServer })
        start.budget.end()
        #expect(await open.value == .ignored(.accountUnavailable))
        release.finish()
        #expect(await eventually { !start.session.isChangingServer })
        #expect(start.session.account?.id == start.a)
        #expect(start.databases.attempts.count == 1)
        #expect(start.handler.router.pending == nil)
    }

    // MARK: - The account list can't be read yet

    @Test("Before the first unlock a button waits for the account list, then for its own account")
    func buttonsBeforeAccountList() async throws {
        defer { cleanUp() }
        let start = try coldStart(listIsReadable: false)
        try #require(start.session.isWaitingForAccountStore)
        let first = try await start.start(.button(.complete), owner: start.a)
        let second = try await start.start(.button(.complete), owner: start.b)
        #expect(start.databases.attempts.isEmpty)

        registry.failLoad(false)
        await start.session.recoverSignIn()
        try await start.open(0, start.alpha)
        #expect(await first.value == .completed("same-task"))
        #expect(try await !start.isCompleted(start.beta))
        try await start.open(1, start.beta)
        #expect(await second.value == .completed("same-task"))
        #expect(try await start.isCompleted(start.beta))
        #expect(start.session.account?.id == start.a)
        #expect(start.budget.started == [.seconds(10), .seconds(10)], "One wait each, however many things it was for")
        #expect(!start.budget.isRunning)
    }

    @Test("Before the first unlock a tap waits for the account list too", arguments: [Tap.button(.open), .followUp])
    fileprivate func openBeforeAccountList(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart(listIsReadable: false)
        let open = try await start.start(tap, owner: start.b)
        registry.failLoad(false)
        await start.session.recoverSignIn()
        try await start.open(0, start.alpha)
        try await start.open(1, start.beta)
        #expect(await open.value == .opened("same-task"))
        #expect(start.session.account?.id == start.b)
        #expect(start.handler.router.pending == TaskRef("same-task", owner: .account(start.b)))
        start.expectOneWait()
    }

    @Test(
        "An account list that stays unreadable touches nothing after ten seconds",
        arguments: [Tap.button(.complete), .button(.snoozeOneHour), .button(.open), .followUp])
    fileprivate func accountListStaysUnreadable(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart(listIsReadable: false)
        let running = try await start.start(tap, owner: start.b)
        start.budget.end()
        #expect(await running.value == .ignored(.accountUnavailable))
        start.expectOneWait()
        // Nothing says yet whether the account is still signed in.
        #expect(start.poster.posted.isEmpty)
        #expect(await start.center.pendingSnoozes().isEmpty)
        #expect(start.databases.attempts.isEmpty)
        #expect(start.handler.router.pending == nil)
    }

    @Test(
        "An account list without the account ends the wait at once",
        arguments: [Tap.button(.complete), .button(.snoozeOneHour), .button(.open), .followUp])
    fileprivate func accountListWithoutOwner(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart(listIsReadable: false)
        let running = try await start.start(tap, owner: start.b)
        try registry.save(AccountList())
        registry.failLoad(false)
        await start.session.recoverSignIn()
        #expect(await running.value == .ignored(.otherAccount))
        start.expectOneWait()
        #expect(start.poster.posted.isEmpty)
        #expect(await start.center.pendingSnoozes().isEmpty)
        // Known from now on.
        #expect(await start.perform(tap, owner: start.b) == .ignored(.otherAccount))
        #expect(start.budget.started.count == 1)
    }

    @Test("An account list with the account but none open lets its button act")
    func accountListWithoutOpenAccount() async throws {
        defer { cleanUp() }
        let start = try coldStart(listIsReadable: false)
        let complete = try await start.start(.button(.complete), owner: start.b)
        var list = registry.stored
        list.currentID = nil
        try registry.save(list)
        registry.failLoad(false)
        await start.session.recoverSignIn()
        try #require(start.session.account == nil)
        try await start.open(0, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(start.databases.attempts == [manager().databaseURL(for: start.b)])
        start.expectOneWait()
    }

    // MARK: - Switches and sign-outs meanwhile

    @Test("The account a button waits for is opened by the user: the button acts there, once")
    func switchToOwnerWhileWaiting() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let complete = try await start.start(.button(.complete), owner: start.b)
        try await start.session.switchServer(to: start.b)
        try await start.open(0, start.alpha)
        try await start.open(1, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(start.session.account?.id == start.b)
        #expect(Self.same(start.session.repository, start.beta))
        #expect(try await start.isCompleted(start.beta))
        #expect(start.poster.posted.isEmpty)
        start.expectOneWait()
    }

    @Test("A switch to the account whose repository a button is opening does not lose the button")
    func switchToOwnerWhileOpening() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        try await start.open(0, start.alpha)
        await start.session.waitUntilOpened()
        let complete = try await start.start(.button(.complete), owner: start.b)
        try #require(await eventually { start.databases.attempts.count == 2 })
        try await start.session.switchServer(to: start.b)
        // The one for the button is closed before the window's is opened.
        let stale = FixtureRepository(tasks: [reminderTask("same-task")], now: { reminderNow })
        try await start.open(1, stale)
        try await start.open(2, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(try await start.isCompleted(start.beta))
        #expect(try await !start.isCompleted(stale))
        start.expectOneWait()
    }

    @Test("A button used while its account opens after a switch waits for it")
    func buttonDuringSwitch() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        try await start.open(0, start.alpha)
        await start.session.waitUntilOpened()
        try await start.session.switchServer(to: start.b)
        let complete = try await start.start(.button(.complete), owner: start.b)
        try await start.open(1, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(try await start.isCompleted(start.beta))
        start.expectOneWait()
    }

    @Test("Signing out of the open account lets the other one's button act once its data is deleted")
    func signOutOfOpenAccountWhileWaiting() async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let complete = try await start.start(.button(.complete), owner: start.b)
        start.signOut()
        #expect(start.session.account == nil)
        #expect(start.session.isInTransition)
        try await start.open(0, start.alpha)
        try await start.open(1, start.beta)
        #expect(await complete.value == .completed("same-task"))
        #expect(!start.session.isInTransition)
        #expect(manager().accounts.map(\.id) == [start.b])
        start.expectOneWait()
    }

    @Test(
        "Signing out of the account a response waits for ends it at once, without touching the other one",
        arguments: [Tap.button(.complete), .button(.snoozeOneHour), .button(.open), .followUp])
    fileprivate func signOutOfOwnerWhileWaiting(_ tap: Tap) async throws {
        defer { cleanUp() }
        let start = try coldStart()
        let running = try await start.start(tap, owner: start.b)
        try await start.session.switchServer(to: start.b)
        try #require(start.session.isOpeningDatabase)
        start.signOut()
        #expect(await running.value == .ignored(.otherAccount))
        start.expectOneWait()
        #expect(start.poster.posted.isEmpty)
        #expect(await start.center.pendingSnoozes().isEmpty)
        #expect(start.handler.router.pending == nil)
        // The try of the first account ends, and the deletion with it.
        try await start.open(0, start.alpha)
        #expect(await eventually { !start.session.isInTransition })
        #expect(start.session.connectedReminderAccounts == [start.a])
        #expect(try await !start.isCompleted(start.alpha))
    }
}
