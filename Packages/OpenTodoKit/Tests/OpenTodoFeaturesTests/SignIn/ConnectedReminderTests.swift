import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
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
