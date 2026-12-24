import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

extension AccountSessionServersTests {
    @Test("The system refreshes the other server only with reminders and permission", arguments: [false, true])
    func backgroundReminderRefresh(_ enabled: Bool) async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account.id
        let alpha = TargetLog()
        let beta = TargetLog()
        let session = AccountSession(
            manager: manager(), signInService: service(), transport: PausableTransport(fixture.transport)
        ) { account, _, _ in
            OpenedRepository(
                repository: FixtureRepository(projects: [], tasks: []),
                sync: account.id == a ? alpha.target : beta.target)
        }
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: enabled)), center: center)
        let coordinator = ReminderCoordinator(scheduler: ReminderScheduler(center: center), settings: settings)
        let steps = BackgroundRefreshSteps.live(session: session, reminders: coordinator, scheduleNext: {})
        center.state.withLock { $0.authorization = .denied }
        await steps.reschedule()
        #expect(alpha.refreshes == 0)
        center.state.withLock { $0.authorization = .authorized }
        await steps.reschedule()
        #expect(alpha.refreshKinds == (enabled ? [.automatic] : []))
        #expect(beta.refreshes == 0)
        #expect(session.account?.id == b)
    }

    private func reminderButton(_ action: ReminderNotificationAction, owner: AccountID) -> ReminderNotificationResponse
    {
        let request = ReminderNotificationRequest(
            reminderID: "r", taskID: "same-task", fireAt: reminderNow, title: nil, accountID: owner, category: .reminder
        )
        return ReminderNotificationResponse(identifier: request.identifier, action: action, request: request)
    }

    @Test("A background completion acts on the inactive server, then a tap opens that server")
    func inactiveButtons() async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account.id
        let session = launchOnDisk()
        try await #require(session.repository as? LiveRepository).create(
            TaskDraft(title: "Alpha"), taskID: "same-task", commandID: "same-command", at: testNow)
        var second = Self.resultB()
        second.account.encryptionEnabled = false
        try await session.addServer(second)
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        let current = try #require(session.repository as? LiveRepository)
        try await current.create(
            TaskDraft(title: "Beta"), taskID: "same-task", commandID: "same-command", at: testNow)
        let handler = ReminderResponseHandler(center: FakeNotificationCenter(), now: { reminderNow })
        handler.connectedSession = session
        handler.follow(session: session)
        session.onRepositoryChange = { [weak session] _ in handler.follow(session: session) }
        #expect(session.connectedReminderAccounts == [a, b])
        #expect(Set(await session.connectedReminderSources().keys) == [a])
        #expect(await handler.handle(reminderButton(.complete, owner: a)) == .completed("same-task"))
        #expect(session.account?.id == b)
        #expect(try await current.currentTask("same-task")?.isCompleted == false)
        session.prepareForServerChange = { false }
        #expect(await handler.handle(reminderButton(.open, owner: a)) == .ignored(.accountUnavailable))
        #expect(session.account?.id == b)
        session.prepareForServerChange = nil
        #expect(await handler.handle(reminderButton(.open, owner: a)) == .opened("same-task"))
        #expect(session.account?.id == a)
        let task = try await #require(session.repository).currentTask("same-task")
        #expect(task?.title == "Alpha")
        #expect(task?.isCompleted == true)
        #expect(Set(await session.connectedReminderSources().keys) == [b])
        let unknown = AccountID(rawValue: "never-signed-in")
        #expect(await handler.handle(reminderButton(.open, owner: unknown)) == .ignored(.otherAccount))
        #expect(session.account?.id == a)
    }

    @Test("Concurrent plans share an inactive store and switching closes it before reopening")
    func inactiveOpening() async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account.id
        let session = launch()
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        let left = Task { await session.connectedReminderSources() }
        let right = Task { await session.connectedReminderSources() }
        #expect(Set(await left.value.keys) == [a])
        #expect(Set(await right.value.keys) == [a])
        #expect(log.opened == [a, b, a])
        #expect(session.account?.id == b)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(log.opened == [a, b, a, a])
        #expect(log.events.filter { $0 == "closed \(first.account.server.signInText)" }.count == 2)
    }

    @Test("An unknown or encrypted inactive account is never opened for a plan", arguments: [nil, true] as [Bool?])
    func inactiveRestricted(_ encryption: Bool?) async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = encryption
        let a = manager().store(first).account.id
        let session = launch()
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        let center = FakeNotificationCenter()
        let handler = ReminderResponseHandler(center: center, now: { reminderNow })
        handler.connectedSession = session
        handler.follow(session: session)
        await session.refreshConnectedReminders()
        #expect(await session.connectedReminderSources().isEmpty)
        #expect(session.lockedReminderAccounts.contains(a) == (encryption == true))
        if encryption == true {
            #expect(await handler.handle(reminderButton(.complete, owner: a)) == .ignored(.accountLocked))
            let snooze = await handler.handle(reminderButton(.snoozeOneHour, owner: a))
            #expect(snooze == .snoozed("same-task", until: reminderNow.addingTimeInterval(3600)))
            let pending = await center.pendingSnoozes()
            #expect(pending.count == 1)
            #expect(pending.first?.reminder.accountID == a)
            #expect(pending.first?.reminder.title == nil)
        } else {
            #expect(await handler.handle(reminderButton(.complete, owner: a)) == .ignored(.accountUnavailable))
        }
        #expect(session.account?.id == b)
        #expect(log.opened == [a, b])
    }

    /// B is open; A is not, and its exchange is `alpha`.
    private func twoSyncing(_ alpha: SyncTarget) async throws -> (session: AccountSession, a: StoredAccount) {
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account
        let log = log
        let session = AccountSession(
            manager: manager(), signInService: service(), transport: PausableTransport(fixture.transport)
        ) { account, _, _ in
            log.opened.append(account.id)
            return OpenedRepository(
                repository: FixtureRepository(projects: [], tasks: []), sync: account.id == a.id ? alpha : nil,
                close: { await MainActor.run { log.events.append("closed \(account.account.server.signInText)") } })
        }
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        return (session, a)
    }

    @Test("An exchange several wait for ends early only when the last of them is cancelled")
    func sharedExchange() async throws {
        let alpha = HeldExchange()
        let shared = SharedExchange(alpha.target)
        try #require(shared.enter() && shared.enter())
        let (first, second) = (Task { await shared.wait() }, Task { await shared.wait() })
        try #require(await eventually { alpha.started == 1 })
        first.cancel()
        #expect(await staysTrue { alpha.cancelled == 0 })
        alpha.release()
        await first.value
        await second.value
        #expect(alpha.cancelled == 0)
        #expect(!shared.enter(), "Too late: the next one asks the server again")

        let last = SharedExchange(alpha.target)
        try #require(last.enter() && last.enter())
        let waiting = [Task { await last.wait() }, Task { await last.wait() }]
        try #require(await eventually { alpha.started == 2 })
        for task in waiting { task.cancel() }
        for task in waiting { await task.value }
        #expect(alpha.cancelled == 1)
        #expect(!last.enter())
    }

    @Test("The end of the background time stops the exchange of an account that is not open")
    func cancelledRefresh() async throws {
        defer { cleanUp() }
        let alpha = HeldExchange()
        let (session, _) = try await twoSyncing(alpha.target)
        let refresh = Task { await session.refreshConnectedReminders() }
        try #require(await eventually { alpha.started == 1 })
        refresh.cancel()
        await refresh.value
        #expect(alpha.cancelled == 1)
    }

    @Test("A switch waits for a write that was accepted, ends the exchange, and takes no new write")
    func switchDuringWrite() async throws {
        defer { cleanUp() }
        let alpha = HeldExchange()
        let (session, a) = try await twoSyncing(alpha.target)
        let gate = HeldExchange()
        let write = Task {
            try await session.withInactiveRepository(for: a) { repository in
                await gate.target.refresh(false)
                try await repository.create(TaskDraft(title: "Accepted"))
            }
        }
        try #require(await eventually { gate.started == 1 })
        let exchange = Task { await session.refreshConnectedReminders() }
        try #require(await eventually { alpha.started == 1 })
        let opened = log.opened.count
        let switching = Task { try await session.switchServer(to: a.id) }
        #expect(await eventually { alpha.cancelled == 1 }, "The switch waits for no server")
        await exchange.value
        #expect(await staysTrue { log.opened.count == opened })
        let late = Task {
            try await session.withInactiveRepository(for: a) { _ in Issue.record("Written during the switch") }
        }
        gate.release()
        try await write.value
        try await switching.value
        await #expect(throws: IntentCaptureUnavailable.self) { try await late.value }
        await session.waitUntilOpened()
        #expect(session.account?.id == a.id)
        #expect(log.opened.count == opened + 1)
    }

    @Test("Signing out of the open account keeps an accepted write of the other one, which stays usable")
    func signOutDuringWrite() async throws {
        defer { cleanUp() }
        let alpha = HeldExchange()
        let (session, a) = try await twoSyncing(alpha.target)
        let b = try #require(session.account?.id)
        let gate = HeldExchange()
        let write = Task {
            try await session.withInactiveRepository(for: a) { repository in
                await gate.target.refresh(false)
                try await repository.create(TaskDraft(title: "Accepted"))
            }
        }
        try #require(await eventually { gate.started == 1 })
        let exchange = Task { await session.refreshConnectedReminders() }
        try #require(await eventually { alpha.started == 1 })
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(await eventually { alpha.cancelled == 1 }, "The sign-out waits for no server")
        await exchange.value
        #expect(session.account == nil)
        #expect(session.connectedReminderAccounts == [a.id])
        #expect(await staysTrue { session.isInTransition }, "Nothing is deleted under a write that was accepted")
        gate.release()
        try await write.value
        try #require(await eventually { !session.isInTransition })
        #expect(manager().accounts.map(\.id) == [a.id])
        #expect(!manager().hasPendingSignOut)
        #expect(Set(await session.connectedReminderSources().keys) == [a.id])
        #expect(!log.opened.suffix(1).contains(b))
    }

    @Test(
        "An ended Access session keeps what is scheduled and uses nothing; a rejected token keeps nothing",
        arguments: [AppError.accessExpired, .expired])
    func needsSignIn(_ error: AppError) async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account.id
        let before = launch()
        try await before.addServer(Self.resultB())
        await before.waitUntilOpened()
        let b = try #require(before.account?.id)
        _ = manager().markNeedsSignIn(a, because: error)

        let session = launch()
        await session.waitUntilOpened()
        try #require(session.account?.id == b)
        let opened = log.opened
        let keeps = error == .accessExpired
        #expect(session.connectedReminderAccounts == (keeps ? [a, b] : [b]))
        #expect(!session.lockedReminderAccounts.contains(a))
        #expect(!session.hasOtherReminderAccounts)
        #expect(await session.connectedReminderSources().isEmpty)
        await session.refreshConnectedReminders()
        await session.sendInactiveChanges()

        let center = FakeNotificationCenter()
        let poster = FakeFollowUpPoster()
        let handler = ReminderResponseHandler(center: center, followUps: poster, now: { reminderNow })
        handler.connectedSession = session
        handler.follow(session: session)
        let complete = await handler.handle(reminderButton(.complete, owner: a))
        let snooze = await handler.handle(reminderButton(.snoozeOneHour, owner: a))
        let pending = await center.pendingSnoozes()
        if keeps {
            #expect(complete == .ignored(.accountUnavailable))
            #expect(poster.posted.map(\.reason) == [.accountUnavailable])
            #expect(poster.posted.first?.title == nil)
            #expect(snooze == .snoozed("same-task", until: reminderNow.addingTimeInterval(3600)))
            #expect(pending.map(\.reminder.accountID) == [a])
            #expect(pending.first?.reminder.title == nil)
        } else {
            #expect(complete == .ignored(.otherAccount))
            #expect(snooze == .ignored(.otherAccount))
            #expect(pending.isEmpty && poster.posted.isEmpty)
        }
        #expect(log.opened == opened, "Nothing of it was opened")
        #expect(session.account?.id == b)
    }

    @Test("A removed owner cannot open or change a task even when the remaining account uses the same IDs")
    func removedOwner() async throws {
        defer { cleanUp() }
        var first = Self.resultA()
        first.account.encryptionEnabled = false
        let a = manager().store(first).account.id
        let session = launch()
        var second = Self.resultB()
        second.account.encryptionEnabled = false
        try await session.addServer(second)
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        let handler = ReminderResponseHandler(center: FakeNotificationCenter())
        handler.connectedSession = session
        handler.follow(session: session)
        session.onRepositoryChange = { [weak session] _ in handler.follow(session: session) }
        #expect(Set(await session.connectedReminderSources().keys) == [a])
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition })
        #expect(session.connectedReminderAccounts == [a])
        #expect(Set(await session.connectedReminderSources().keys) == [a])
        #expect(await handler.handle(reminderButton(.open, owner: b)) == .ignored(.otherAccount))
        #expect(await handler.handle(reminderButton(.complete, owner: b)) == .ignored(.otherAccount))
        #expect(session.account == nil)
    }
}

/// An exchange that lasts until the test lets it go or it is cancelled.
private final class HeldExchange: Sendable {
    private struct State {
        var started = 0
        var cancelled = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var started: Int { state.withLock { $0.started } }
    var cancelled: Int { state.withLock { $0.cancelled } }

    /// Lets go of what runs now.
    func release() {
        let waiting = state.withLock { state in
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    var target: SyncTarget {
        SyncTarget(
            trigger: { _ in },
            refresh: { [self] _ in
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        state.withLock { state in
                            state.started += 1
                            state.waiting.append(continuation)
                        }
                        if Task.isCancelled { release() }
                    }
                } onCancel: {
                    state.withLock { $0.cancelled += 1 }
                    release()
                }
            },
            cancelScheduledRuns: {})
    }
}
