#if DEBUG && os(macOS)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// Issue #60, against two real servers: what Dayline stores, sends and schedules for an account that
/// is signed in but not open. The session, its two databases, the engines and the API clients are
/// the app's, opened as the app opens them. In memory are only the credentials, the settings and
/// the notification centre: no system notification is ever scheduled.
///
/// The other client that writes reminders has a token of its own and does not go through Dayline.
@MainActor
private struct TwoAccounts {
    typealias Fixture = MultiServerLoopbackTests.Fixture

    /// One server, as the test sees it beside Dayline. A failed expectation prints nothing of it.
    struct Side: CustomReflectable {
        let server: Fixture.Server
        let audit: OpenTodoClient
        let account: AccountID
        /// The device the test itself writes as.
        let device = UUID().uuidString

        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    let suite: MultiServerLoopbackTests
    let session: AccountSession
    let network: MultiServerLoopbackTests.LoopbackTransport
    /// Not open, except where a notification is opened.
    let a: Side
    /// Open.
    let b: Side

    // MARK: The app

    /// Until the open account has done all that it was asked for.
    func settle() async throws {
        await session.waitUntilOpened()
        await session.sync.waitUntilTriggersSent()
        await (try #require(session.repository as? LiveRepository)).waitUntilIdle()
    }

    /// The open account, as an intent finds it at its start.
    func target() throws -> IntentTarget {
        IntentTarget(
            repository: try #require(session.repository), owner: .account(try #require(session.account?.id)))
    }

    /// Add Task without a destination: it goes to the Default for New Tasks.
    func capture(_ title: String, by views: ServerViewStore) async throws -> IntentTarget {
        let target = try target()
        let preference = IntentCaptureDefault(views)
        let options = try #require(try await session.intentDestinations(for: target, preference: preference))
        guard case let .store(.inbox(inbox)) = options.route(for: preference) else {
            Issue.record("The default was not found")
            throw CancellationError()
        }
        let stored = try await session.store(TaskDraft(title: title), in: inbox, for: target) { true }
        try #require(stored.owner == .account(a.account) && !stored.isSame(as: target))
        return stored
    }

    // MARK: The servers

    func log(_ side: Side) async throws -> [SyncOp] { try await suite.log(side.audit) }

    /// Writes as another client of `side`'s own user.
    func write(_ fields: [(entity: String, id: String, field: String, value: JSONValue)], to side: Side) async throws {
        let now = Self.milliseconds(Date())
        let ops = fields.map { field in
            SyncOp(
                id: UUID().uuidString.lowercased(), entity: field.entity, entityId: field.id, field: field.field,
                value: field.value, ts: now, device: side.device)
        }
        let result = try await side.audit.sync(SyncRequest(device: side.device, cursor: 0, ops: ops))
        try #require(result.applied == ops.count && result.rejected.isEmpty)
    }

    /// A task with a reminder at a fixed time, under the given IDs.
    func remind(_ task: TaskID, _ reminder: ReminderID, title: String, at date: Date, on side: Side) async throws {
        let created = JSONValue.number(Double(Self.milliseconds(Date())))
        try await write(
            [
                ("task", task.rawValue, "title", .string(title)),
                ("task", task.rawValue, "created_at", created),
                ("reminder", reminder.rawValue, "task_id", .string(task.rawValue)),
                ("reminder", reminder.rawValue, "kind", .string("absolute")),
                ("reminder", reminder.rawValue, "fire_at", .number(Double(Self.milliseconds(date)))),
                ("reminder", reminder.rawValue, "created_at", created),
            ], to: side)
    }

    static func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

    /// Dayline has written nothing to the open account's server since `before`.
    func untouched(_ side: Side, since before: [SyncOp]) async throws -> Bool {
        let known = Set(before.map(\.id))
        return try await log(side).allSatisfy { known.contains($0.id) || $0.device == side.device }
    }

    /// How often each of `titles` was created on `side`: once each, or never.
    func creations(of titles: [String], on side: Side) async throws -> [Int] {
        let log = try await log(side)
        return titles.map { title in
            let tasks = Set(log.filter { $0.field == "title" && $0.value == .string(title) }.map(\.entityId))
            return log.filter { $0.entity == "task" && $0.field == "created_at" && tasks.contains($0.entityId) }.count
        }
    }

    /// The workspace each of `titles` was written to on `side`; `nil` for the default one.
    func workspaces(of titles: [String], on side: Side) async throws -> [String?] {
        let log = try await log(side)
        return titles.map { title in
            let task = log.first { $0.field == "title" && $0.value == .string(title) }?.entityId
            let written = log.last { $0.entityId == task && $0.field == "workspace_id" }?.value
            guard case let .string(id) = written else { return nil }
            return id
        }
    }
}

extension MultiServerLoopbackTests {
    @MainActor
    private func open(_ fixture: Fixture, in directory: URL) async throws -> TwoAccounts {
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        let network = LoopbackTransport(direct, servers: [fixture.a, fixture.b], tokens: { [$0.captureToken] })
        let signInA = try await signIn(fixture.a, token: fixture.a.captureToken, user: fixture.user, over: network)
        let signInB = try await signIn(fixture.b, token: fixture.b.captureToken, user: fixture.user, over: network)
        let manager = Profile(directory: directory, network: network).launch()
        let first = try manager.add(signInA)
        try #require(first.problem == nil)
        let session = AccountSession.openingInBackground(
            manager: manager,
            signInService: LiveSignInService(transport: network, presenter: ScriptedPresenter()),
            transport: PausableTransport(network)
        ) { account, client, url in
            try await LiveAccounts.openInBackground(
                databaseAt: try #require(url), client: client, userID: account.account.userID)
        }
        session.extensionContainer = SharedContainer(url: directory.appendingPathComponent("Group"))
        await session.waitUntilOpened()
        try #require(session.account?.id == first.account.id)
        await session.sync.waitUntilTriggersSent()
        await (try #require(session.repository as? LiveRepository)).waitUntilIdle()
        try await session.addServer(signInB)
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        try #require(b != first.account.id)
        let accounts = TwoAccounts(
            suite: self, session: session, network: network,
            a: .init(server: fixture.a, audit: try auditor(fixture.a, over: direct), account: first.account.id),
            b: .init(server: fixture.b, audit: try auditor(fixture.b, over: direct), account: b))
        try await accounts.settle()
        return accounts
    }

    @Test("An account that is not open takes captures, reminds and acts on its own server only")
    @MainActor
    func closedAccount() async throws {
        let (fixture, file) = try Fixture.load()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = try await open(fixture, in: directory)
        let center = FakeNotificationCenter()
        let settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(showsTitles: true)), center: center)

        try await captures(accounts, workspace: WorkspaceID(fixture.workspace), settings: settings)
        try #require(center.calls.isEmpty && center.permissionRequests == 0)
        try await reminders(accounts, settings: settings, center: center)

        try #require(accounts.network.misrouted == 0)
        try await accounts.settle()
        try Data("passed".utf8).write(to: file.appendingPathExtension("closed-account.result"))
    }

    /// Reminders are off. The default is the Inbox of A's second workspace, and B stays open.
    @MainActor
    private func captures(
        _ accounts: TwoAccounts, workspace: WorkspaceID, settings: ReminderSettingsModel
    ) async throws {
        let (session, a, b) = (accounts.session, accounts.a, accounts.b)
        try #require(!settings.preferences.isEnabled)
        let beforeB = try await accounts.log(b)
        let opened = try accounts.target()
        let views = ServerViewStore(fileURL: nil)
        views.reconcile(accounts: session.enrolledAccounts)
        let offered = try #require(try await session.intentDestinations(for: opened))
        try #require(!offered.isPartial)
        let inboxes = offered.destinations.compactMap { destination -> IntentInbox? in
            guard case let .inbox(inbox) = destination, inbox.id.owner == .account(a.account) else { return nil }
            return inbox
        }
        let home = try #require(inboxes.first { $0.id.value == workspace })
        views.setCaptureDefault(home.id)

        // Siri or Shortcuts: stored in A's database, then sent by A's own engine.
        let online = "Alpha captured " + UUID().uuidString
        await session.sendInactiveCapture(try await accounts.capture(online, by: views))
        try #require(try await accounts.creations(of: [online], on: a) == [1])

        // Offline, with a share for the same Inbox: both wait on this device.
        accounts.network.disconnect(a.server)
        let waiting = "Alpha waiting " + UUID().uuidString
        await session.sendInactiveCapture(try await accounts.capture(waiting, by: views))
        let shared = "Alpha shared " + UUID().uuidString
        let container = try #require(session.extensionContainer)
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: b.account.rawValue), today: TodaySnapshot(generatedAt: Date(), items: [])))
        var taken: [IntentTarget] = []
        let shares = ShareCapture(
            container: container, session: session, views: views,
            name: { $0.id == a.account ? "Alpha" : "Beta" }, send: { taken.append($0) })
        await shares.publish()
        guard case let .choose(offer) = container.shareOpening(), let picked = offer.preselected,
            case let .inbox(choice) = picked, choice.target.accountID == a.account.rawValue,
            case .queued = try container.queueSharedTask(
                SharedTaskDraft(title: shared, notes: nil), to: picked, at: Date())
        else {
            Issue.record("The share sheet did not start with A's Inbox")
            throw CancellationError()
        }
        await shares.takeIn(after: nil)
        try #require(container.queuedCommands().isEmpty)
        try #require(taken.map(\.owner) == [.account(a.account)])
        for target in taken { await session.sendInactiveCapture(target) }
        try #require(accounts.network.refused(a.server) > 0)
        try #require(try await accounts.creations(of: [online, waiting, shared], on: a) == [1, 0, 0])

        // The app's own refresh sends them although reminders are off, each once and only to A.
        accounts.network.connect(a.server)
        for _ in 0..<2 {
            await session.refreshInactiveAccounts(for: settings)
            try #require(try await accounts.creations(of: [online, waiting, shared], on: a) == [1, 1, 1])
        }
        let places = try await accounts.workspaces(of: [online, waiting, shared], on: a)
        try #require(places == Array(repeating: workspace.rawValue, count: 3))
        try #require(try await accounts.untouched(b, since: beforeB))
        try #require(try await accounts.creations(of: [online, waiting, shared], on: b) == [0, 0, 0])
        try #require(session.account?.id == b.account && opened.isSame(as: try accounts.target()))
    }

    /// Both servers have the same task and reminder IDs. The coordinator is connected as the app
    /// connects it (`AppReminders`).
    @MainActor
    private func reminders(
        _ accounts: TwoAccounts, settings: ReminderSettingsModel, center: FakeNotificationCenter
    ) async throws {
        let (session, a, b) = (accounts.session, accounts.a, accounts.b)
        let coordinator = ReminderCoordinator(scheduler: ReminderScheduler(center: center), settings: settings)
        coordinator.connect(
            ConnectedReminderAccounts(
                known: {
                    guard session.integrationAccounts != nil else { return nil }
                    return .init(accounts: session.connectedReminderAccounts, locked: session.lockedReminderAccounts)
                },
                sources: { await session.connectedReminderSources() }))
        let handler = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now, asksConnected: false) },
            followUps: FakeFollowUpPoster(), showsTitles: { true })
        handler.connectedSession = session
        func follow() {
            coordinator.follow(
                session.repository.map { RepositoryReminderSource(repository: $0) }, account: session.account?.id,
                holdingSnoozesOf: ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: true),
                heldIn: HeldSnoozeFiles(session: session))
            handler.follow(session: session)
        }
        session.onRepositoryChange = { _ in follow() }
        defer { session.onRepositoryChange = nil }
        follow()
        /// A background run: both accounts are asked, then everything is planned at once.
        func refresh() async {
            let steps = BackgroundRefreshSteps.live(session: session, reminders: coordinator, scheduleNext: {})
            await steps.sync()
            await steps.reschedule()
            await coordinator.waitUntilIdle()
        }
        /// Exactly these are pending, nearest first, each under its own account and with its own text.
        func planned(_ expected: [(side: TwoAccounts.Side, title: String, at: Date)]) -> Bool {
            let pending = center.pendingRequests
            return pending.map(\.accountID) == expected.map(\.side.account)
                && pending.map(\.title) == expected.map(\.title) && pending.map(\.fireAt) == expected.map(\.at)
                && Set(pending.map(\.identifier)).count == expected.count
        }
        func respond(
            _ action: ReminderNotificationAction, to request: ReminderNotificationRequest
        ) async -> ReminderResponseOutcome {
            await handler.handle(
                ReminderNotificationResponse(identifier: request.identifier, action: action, request: request))
        }

        let beforeB = try await accounts.log(b)
        let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        func hours(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3_600) }
        let task = TaskID(UUID().uuidString.lowercased())
        let reminder = ReminderID(UUID().uuidString.lowercased())
        try await accounts.remind(task, reminder, title: "Alpha reminds", at: hours(2), on: a)
        try await accounts.remind(task, reminder, title: "Beta reminds", at: hours(3), on: b)
        await refresh()
        try #require(center.pendingRequests.isEmpty, "Reminders are off")

        try #require(await settings.setRemindersEnabled(true))
        await refresh()
        try #require(planned([(a, "Alpha reminds", hours(2)), (b, "Beta reminds", hours(3))]))
        try #require(session.account?.id == b.account)

        // A's reminder moves on its server. B's, which has the same ID, stays.
        try await accounts.write(
            [
                (
                    "reminder", reminder.rawValue, "fire_at",
                    .number(Double(TwoAccounts.milliseconds(hours(4))))
                )
            ], to: a)
        await refresh()
        try #require(planned([(b, "Beta reminds", hours(3)), (a, "Alpha reminds", hours(4))]))

        // The buttons of A's notification, while B is open.
        let request = try #require(center.pendingRequests.last)
        guard case .snoozed(task, _) = await respond(.snoozeOneHour, to: request) else {
            Issue.record("A's reminder was not snoozed")
            throw CancellationError()
        }
        await refresh()
        try #require(await center.pendingSnoozes().map(\.reminder.accountID) == [a.account])
        try #require(await respond(.complete, to: request) == .completed(task))
        await refresh()
        try #require(planned([(b, "Beta reminds", hours(3))]))
        try #require(await center.pendingSnoozes().isEmpty)
        try #require(try await a.audit.task(id: task).isCompleted)
        try #require(try await !b.audit.task(id: task).isCompleted)
        let completions = try await accounts.log(a).filter {
            $0.entityId == task.rawValue && $0.field == "completed_at" && $0.value != .null
        }
        try #require(completions.count == 1)

        // More than the system keeps, under the same IDs: the nearest of both are planned.
        var expected: [(side: TwoAccounts.Side, title: String, at: Date)] = []
        for index in 0..<40 {
            let task = TaskID(UUID().uuidString.lowercased())
            let reminder = ReminderID(UUID().uuidString.lowercased())
            for (side, title, half) in [(a, "Alpha \(index)", 0.0), (b, "Beta \(index)", 0.5)] {
                let date = hours(5 + Double(index) + half)
                try await accounts.remind(task, reminder, title: title, at: date, on: side)
                expected.append((side, title, date))
            }
        }
        expected.insert((b, "Beta reminds", hours(3)), at: 0)
        await refresh()
        try #require(planned(Array(expected.prefix(ReminderSelection.limit))))

        // Opening A's notification opens A, and the plan stays the same.
        let tapped = try #require(center.pendingRequests.first { $0.accountID == a.account })
        try #require(await respond(.open, to: tapped) == .opened(tapped.taskID))
        try await accounts.settle()
        try #require(session.account?.id == a.account)
        await refresh()
        try #require(planned(Array(expected.prefix(ReminderSelection.limit))))
        try await session.switchServer(to: b.account)
        try await accounts.settle()
        await refresh()
        try #require(planned(Array(expected.prefix(ReminderSelection.limit))))

        // A's token is revoked: its reminders go, and B's take their places.
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        try await revoke(a.server.captureTokenID, of: a.server, over: direct)
        await refresh()
        try #require(session.enrolledAccounts.first { $0.id == a.account }?.status == .tokenRejected)
        try #require(session.connectedReminderAccounts == [b.account])
        try #require(planned(expected.filter { $0.side.account == b.account }))
        try #require(session.account?.id == b.account && session.account?.status == .active)
        try #require(try await accounts.untouched(b, since: beforeB))

        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        try #require(center.pendingRequests.isEmpty)
    }
}
#endif
