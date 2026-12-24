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
    func capture(_ title: String, due: Due? = nil, by views: ServerViewStore) async throws -> IntentTarget {
        let target = try target()
        let preference = IntentCaptureDefault(views)
        let options = try #require(try await session.intentDestinations(for: target, preference: preference))
        guard case let .store(.inbox(inbox)) = options.route(for: preference) else {
            Issue.record("The default was not found")
            throw CancellationError()
        }
        let stored = try await session.store(TaskDraft(title: title, due: due), in: inbox, for: target) { true }.target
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
    func remind(
        _ task: TaskID, _ reminder: ReminderID, title: String, at date: Date, in project: String? = nil, on side: Side
    ) async throws {
        let created = JSONValue.number(Double(Self.milliseconds(Date())))
        try await write(
            [
                ("task", task.rawValue, "project_id", project.map(JSONValue.string) ?? .null),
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

    /// The due date of the one task `title` on `side`.
    func due(of title: String, on side: Side) async throws -> Due? {
        let written = try await log(side).first { $0.field == "title" && $0.value == .string(title) }
        return try await side.audit.task(id: TaskID(try #require(written).entityId)).due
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
        try await reminders(accounts, fixture: fixture, settings: settings, center: center)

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

        // Offline, with a share for the same Inbox: both wait on this device, bound to that Inbox.
        let container = try #require(session.extensionContainer)
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: b.account.rawValue), today: TodaySnapshot(generatedAt: Date(), items: [])))
        var taken: [IntentTarget] = []
        let shares = ShareCapture(
            container: container, session: session, views: views,
            name: { $0.id == a.account ? "Alpha" : "Beta" }, send: { taken.append($0) })
        let steps = BackgroundRefreshSteps.live(
            session: session,
            reminders: ReminderCoordinator(
                scheduler: ReminderScheduler(center: FakeNotificationCenter()), settings: settings),
            beforeSync: { await shares.takeIn(after: nil) }, scheduleNext: {})
        let due = Due.floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9, minute: 30)
        accounts.network.disconnect(a.server)
        let waiting = "Alpha waiting " + UUID().uuidString
        await session.sendInactiveCapture(try await accounts.capture(waiting, due: due, by: views))
        let shared = "Alpha shared " + UUID().uuidString
        let picked = try await share(shared, to: home.id, by: shares, in: container).option
        await steps.sync()
        await steps.reschedule()
        let bound = container.queuedCommands()
        try #require(bound.count == 2 && bound.allSatisfy { $0.isBoundShare && $0.accountID == a.account.rawValue })
        try #require(bound.allSatisfy { $0.destination?.workspaceID == workspace })
        try #require(taken.isEmpty && accounts.network.refused(a.server) > 0)
        try #require(try await accounts.creations(of: [online, waiting, shared], on: a) == [1, 0, 0])

        // The app's own background run sends them although reminders are off, each once and only to A.
        accounts.network.connect(a.server)
        for _ in 0..<2 {
            await steps.sync()
            await steps.reschedule()
            try #require(try await accounts.creations(of: [online, waiting, shared], on: a) == [1, 1, 1])
            try #require(container.queuedCommands().isEmpty)
        }
        try #require(taken.map(\.owner) == [.account(a.account)])
        try #require(try await accounts.due(of: waiting, on: a) == due)
        let places = try await accounts.workspaces(of: [online, waiting, shared], on: a)
        try #require(places == Array(repeating: workspace.rawValue, count: 3))
        try #require(try await accounts.untouched(b, since: beforeB))
        try #require(try await accounts.creations(of: [online, waiting, shared], on: b) == [0, 0, 0])
        try #require(session.account?.id == b.account && opened.isSame(as: try accounts.target()))
        try await unheardDeletion(accounts, views: views, shares: shares, steps: steps)
        try await unheardDeletionWhileOpen(accounts, shares: shares)
        try await lostDefault(accounts, home: home, picked: picked, views: views, shares: shares, settings: settings)
    }

    /// Shares `title` as the share sheet does, which starts with the default `inbox`.
    @MainActor
    private func share(
        _ title: String, to inbox: WorkspaceRef, by shares: ShareCapture, in container: SharedContainer
    ) async throws -> (option: ShareOption, command: ExtensionCommand) {
        await shares.publish()
        guard case let .account(account) = inbox.owner, case let .choose(offer) = container.shareOpening(),
            let picked = offer.preselected, case let .inbox(choice) = picked,
            choice.target == ShareTarget(accountID: account.rawValue, workspaceID: inbox.value),
            case let .queued(command) = try container.queueSharedTask(
                SharedTaskDraft(title: title, notes: nil), to: picked, at: Date())
        else {
            Issue.record("The share sheet did not start with the default Inbox")
            throw CancellationError()
        }
        return (picked, command)
    }

    /// A's server deletes the workspace of the default, and Dayline has not heard of it: the test
    /// never asks A by itself. Only the app's own steps run, with reminders off.
    @MainActor
    private func unheardDeletion(
        _ accounts: TwoAccounts, views: ServerViewStore, shares: ShareCapture, steps: BackgroundRefreshSteps
    ) async throws {
        let (session, a, b) = (accounts.session, accounts.a, accounts.b)
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        let container = try #require(session.extensionContainer)
        let beforeB = try await accounts.log(b)
        let before = views.views.captureDefault
        /// A new workspace on A that Dayline knows and that is the default.
        func place(_ name: String) async throws -> WorkspaceRef {
            let place = WorkspaceRef(
                try await addWorkspace(name, to: a.server, over: direct), owner: .account(a.account))
            await session.refreshConnectedReminders()
            views.setCaptureDefault(place)
            return place
        }
        func remove(_ place: WorkspaceRef) async throws {
            try await delete("workspaces/" + (try #require(place.value)).rawValue, of: a.server, over: direct)
        }

        // A share waits, and the workspace goes before the background run takes it in.
        let first = try await place("Unheard")
        let shared = "Alpha unheard share " + UUID().uuidString
        let command = try await share(shared, to: first, by: shares, in: container).command
        try await remove(first)
        await steps.sync()
        await steps.reschedule()
        #expect(try await accounts.creations(of: [shared], on: a) == [0], "The share went to a deleted workspace")
        #expect(container.queuedCommands() == [command], "The share does not wait")

        // The workspace goes before Siri or Shortcuts. They are told, and ask from then on.
        let second = try await place("Unheard again")
        try await remove(second)
        let said = "Alpha unheard capture " + UUID().uuidString
        await #expect(throws: IntentCaptureUnavailable(isInboxGone: true)) {
            await session.sendInactiveCapture(try await accounts.capture(said, by: views))
        }
        let options = try #require(
            try await session.intentDestinations(for: try accounts.target(), preference: .inbox(second)))
        guard case let .ask(left) = options.route(for: .inbox(second)) else {
            Issue.record("Another Inbox took the place of the default")
            throw CancellationError()
        }
        #expect(!left.contains { if case let .inbox(inbox) = $0 { inbox.id == second } else { false } })
        #expect(container.queuedCommands() == [command])

        // Both while A can't be reached, and the workspace goes before it can.
        let third = try await place("Unheard offline")
        accounts.network.disconnect(a.server)
        let due = Due.allDay(year: 2030, month: 3, day: 9)
        let saidOffline = "Alpha offline capture " + UUID().uuidString
        await session.sendInactiveCapture(try await accounts.capture(saidOffline, due: due, by: views))
        let sharedOffline = "Alpha offline share " + UUID().uuidString
        _ = try await share(sharedOffline, to: third, by: shares, in: container)
        await steps.sync()
        await steps.reschedule()
        try await remove(third)
        accounts.network.connect(a.server)
        for _ in 0..<2 {
            await steps.sync()
            await steps.reschedule()
        }
        let titles = [shared, said, saidOffline, sharedOffline]
        for side in [a, b] {
            #expect(try await accounts.creations(of: titles, on: side) == [0, 0, 0, 0], "A task left its Inbox")
        }
        let waiting = container.queuedCommands()
        func title(_ command: ExtensionCommand) -> String {
            if case let .create(_, title, _) = command.action { title } else { "" }
        }
        #expect(waiting.map(title) == [shared, saidOffline, sharedOffline])
        #expect(waiting.map(\.destination?.workspaceID) == [first.value, third.value, third.value])

        // Once A is open, the user picks its remaining Inbox for each. Then each is there once.
        try await session.switchServer(to: a.account)
        try await accounts.settle()
        let intake = ExtensionCommandIntake(
            container: container, accountID: a.account.rawValue, repository: try #require(session.repository),
            ledgerFile: session.dataFolder?.extensionCommandLedger, and: shares.lastIntake,
            checkWorkspaces: { await shares.checkWorkspaces(of: a.account.rawValue) })
        try #require(await intake.takeIn().needsDestination == waiting.map(\.id))
        let home = try #require(await intake.workspacesForReview?.first { $0.isDefault })
        // One after the other, as Settings offers them.
        for command in waiting {
            try #require(
                try await intake.reviseShare(
                    command, with: SharedTaskDraft(title: title(command), notes: nil),
                    destination: .init(workspaceID: home.id)))
            try #require(await intake.takeIn().stored == [command.id])
        }
        intake.close()
        try await session.switchServer(to: b.account)
        try await accounts.settle()
        await steps.sync()
        await steps.reschedule()
        #expect(try await accounts.creations(of: titles, on: a) == [1, 0, 1, 1])
        #expect(try await accounts.workspaces(of: titles, on: a) == [nil, nil, nil, nil])
        #expect(try await accounts.due(of: saidOffline, on: a) == due)
        #expect(try await accounts.untouched(b, since: beforeB))
        views.setCaptureDefault(before)
    }

    /// The same in B, which is open: its server says that the workspace is gone before a share or
    /// a task from Siri is stored for it.
    @MainActor
    private func unheardDeletionWhileOpen(_ accounts: TwoAccounts, shares: ShareCapture) async throws {
        let (session, b) = (accounts.session, accounts.b)
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        let container = try #require(session.extensionContainer)
        let beforeB = try await accounts.log(b)
        let place = try await addWorkspace("Unheard while open", to: b.server, over: direct)
        await session.sync.refresh(manual: false)
        let target = try accounts.target()
        let options = try #require(try await session.intentDestinations(for: target))
        let inbox = try #require(
            options.destinations.lazy.compactMap { destination -> IntentInbox? in
                guard case let .inbox(inbox) = destination else { return nil }
                return inbox.id == WorkspaceRef(place, owner: target.owner) ? inbox : nil
            }.first)
        let shared = "Beta unheard share " + UUID().uuidString
        let command = ExtensionCommand(
            accountID: b.account.rawValue, action: .create(taskID: .generate(), title: shared, notes: nil),
            issuedAt: Date(), source: .share, destination: .init(workspaceID: place))
        try container.enqueue(command)
        try await delete("workspaces/" + place.rawValue, of: b.server, over: direct)

        let intake = ExtensionCommandIntake(
            container: container, accountID: b.account.rawValue, repository: try #require(session.repository),
            ledgerFile: session.dataFolder?.extensionCommandLedger, and: shares.lastIntake,
            checkWorkspaces: { await shares.checkWorkspaces(of: b.account.rawValue) })
        #expect(await intake.takeIn().needsDestination == [command.id])
        intake.close()
        let said = "Beta unheard capture " + UUID().uuidString
        await #expect(throws: IntentCaptureUnavailable(isInboxGone: true)) {
            try await session.store(TaskDraft(title: said), in: inbox, for: target) { true }
        }
        try await accounts.settle()
        #expect(container.queuedCommands() == [command])
        #expect(try await accounts.untouched(b, since: beforeB))
        container.removeCommand(command.id)
    }

    /// A's server deletes the workspace of the default `home` after a share was queued for it and
    /// before the next capture. Dayline learns that from a refresh, here one with reminders on.
    @MainActor
    private func lostDefault(
        _ accounts: TwoAccounts, home: IntentInbox, picked: ShareOption, views: ServerViewStore, shares: ShareCapture,
        settings: ReminderSettingsModel
    ) async throws {
        let (session, a, b) = (accounts.session, accounts.a, accounts.b)
        let container = try #require(session.extensionContainer)
        let beforeB = try await accounts.log(b)
        let title = "Alpha late " + UUID().uuidString
        let draft = SharedTaskDraft(title: title, notes: nil)
        guard case let .queued(command) = try container.queueSharedTask(draft, to: picked, at: Date()) else {
            Issue.record("The share was not queued")
            throw CancellationError()
        }
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        try await delete("workspaces/" + (try #require(home.id.value)).rawValue, of: a.server, over: direct)
        await session.refreshInactiveAccounts(
            for: ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)),
                center: FakeNotificationCenter()))

        // The queued share waits. The share sheet starts with no Inbox and refuses the old one.
        await shares.publish()
        await shares.takeIn(after: nil)
        try #require(container.queuedCommands() == [command])
        guard case let .choose(offer) = container.shareOpening() else {
            Issue.record("The share sheet did not ask")
            throw CancellationError()
        }
        try #require(offer.preselected == nil && !offer.options.isEmpty && !offer.options.contains(picked))
        try #require(try container.queueSharedTask(draft, to: picked, at: Date()) == .destinationUnavailable)

        // Siri or Shortcuts: the default stays set, and nothing takes its place unasked.
        let target = try accounts.target()
        let preference = IntentCaptureDefault(views)
        try #require(preference == .inbox(home.id))
        let options = try #require(try await session.intentDestinations(for: target, preference: preference))
        guard case let .ask(left) = options.route(for: preference) else {
            Issue.record("Another Inbox took the place of the default")
            throw CancellationError()
        }
        try #require(!options.isPartial && !left.isEmpty && !left.contains(.inbox(home)))
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await session.store(TaskDraft(title: title), in: home, for: target) { true }
        }
        await session.refreshInactiveAccounts(for: settings)
        for side in [a, b] { try #require(try await accounts.creations(of: [title], on: side) == [0]) }

        // Once A is open, the user picks its remaining Inbox for the share.
        try await session.switchServer(to: a.account)
        try await accounts.settle()
        let intake = ExtensionCommandIntake(
            container: container, accountID: a.account.rawValue, repository: try #require(session.repository),
            ledgerFile: session.dataFolder?.extensionCommandLedger, and: shares.lastIntake)
        try #require(await intake.takeIn().needsDestination == [command.id])
        let inbox = ExtensionCommand.Destination(
            workspaceID: try #require(await intake.workspacesForReview?.first).id)
        try #require(try await intake.reviseShare(command, with: draft, destination: inbox))
        try #require(await intake.takeIn().stored == [command.id])
        intake.close()
        try await session.switchServer(to: b.account)
        try await accounts.settle()
        await session.refreshInactiveAccounts(for: settings)
        try #require(try await accounts.creations(of: [title], on: a) == [1])
        try #require(try await accounts.workspaces(of: [title], on: a) == [nil])
        try #require(try await accounts.untouched(b, since: beforeB))
    }

    /// Both servers have the same task and reminder IDs. The coordinator is connected as the app
    /// connects it (`AppReminders`).
    @MainActor
    private func reminders(
        _ accounts: TwoAccounts, fixture: Fixture, settings: ReminderSettingsModel, center: FakeNotificationCenter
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
        typealias Expected = (side: TwoAccounts.Side, title: String?, at: Date)
        struct Planned: Hashable {
            let account: AccountID?
            let title: String?
            let at: Date
        }
        /// Exactly these are pending, each under its own account and with its own text, or none.
        /// Two may have the same time.
        func planned(_ expected: [Expected]) -> Bool {
            let pending = center.pendingRequests
            return pending.count == expected.count && Set(pending.map(\.identifier)).count == expected.count
                && Set(pending.map { Planned(account: $0.accountID, title: $0.title, at: $0.fireAt) })
                    == Set(expected.map { Planned(account: $0.side.account, title: $0.title, at: $0.at) })
        }
        func pending(_ task: TaskID, of side: TwoAccounts.Side) -> ReminderNotificationRequest? {
            center.pendingRequests.first { $0.accountID == side.account && $0.taskID == task }
        }
        /// How often `task` was completed on `side`.
        func completions(of task: TaskID, on side: TwoAccounts.Side) async throws -> Int {
            let log = try await accounts.log(side)
            return log.filter {
                $0.entityId == task.rawValue && $0.field == "completed_at" && $0.value != .null
            }.count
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
        // Two pairs, each with the same IDs and the same time on both servers. A's second task is
        // in another user's project, B's is its own.
        let task = TaskID(UUID().uuidString.lowercased())
        let reminder = ReminderID(UUID().uuidString.lowercased())
        let sharedTask = TaskID(UUID().uuidString.lowercased())
        let sharedReminder = ReminderID(UUID().uuidString.lowercased())
        try await accounts.remind(task, reminder, title: "Alpha reminds", at: hours(2), on: a)
        try await accounts.remind(task, reminder, title: "Beta reminds", at: hours(2), on: b)
        try await accounts.remind(
            sharedTask, sharedReminder, title: "Alpha shares", at: hours(3), in: fixture.sharedProject, on: a)
        try await accounts.remind(sharedTask, sharedReminder, title: "Beta keeps", at: hours(3), on: b)
        await refresh()
        try #require(center.pendingRequests.isEmpty, "Reminders are off")

        try #require(await settings.setRemindersEnabled(true))
        await refresh()
        let both: [Expected] = [
            (a, "Alpha reminds", hours(2)), (b, "Beta reminds", hours(2)), (a, "Alpha shares", hours(3)),
            (b, "Beta keeps", hours(3)),
        ]
        try #require(planned(both))
        try #require(pending(sharedTask, of: a)?.project != nil)
        try #require(session.account?.id == b.account)

        // Without titles, both accounts' notifications name nothing. They stay two, each its own.
        settings.setShowsTitles(false)
        await refresh()
        try #require(planned(both.map { ($0.side, nil, $0.at) }))
        try #require(center.pendingRequests.allSatisfy { $0.project == nil })
        settings.setShowsTitles(true)
        await refresh()
        try #require(planned(both))

        // Of two at the same time A's is snoozed and B's, which is open, completed.
        for snoozed in [task, sharedTask] {
            let request = try #require(pending(snoozed, of: a))
            guard case .snoozed(snoozed, _) = await respond(.snoozeOneHour, to: request) else {
                Issue.record("A's reminder was not snoozed")
                throw CancellationError()
            }
        }
        try #require(try await accounts.untouched(b, since: beforeB))
        let requestB = try #require(pending(task, of: b))
        try #require(await respond(.complete, to: requestB) == .completed(task))
        await refresh()
        let snoozes = await center.pendingSnoozes()
        try #require(snoozes.allSatisfy { $0.reminder.accountID == a.account })
        try #require(Set(snoozes.map(\.taskID)) == [task, sharedTask])
        try #require(pending(task, of: b) == nil)
        try #require(try await completions(of: task, on: b) == 1)
        try #require(try await completions(of: task, on: a) == 0)
        let completedB = try await accounts.log(b)

        // On A's server one reminder moves, and the other user removes this one from the project.
        // B stays open, and its reminder with the same IDs stays too.
        try await accounts.write(
            [
                (
                    "reminder", reminder.rawValue, "fire_at",
                    .number(Double(TwoAccounts.milliseconds(hours(4))))
                )
            ], to: a)
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        try await delete(
            "projects/\(fixture.sharedProject)/members/\(fixture.user)", of: a.server, as: fixture.peerCookie,
            over: direct)
        await refresh()
        try #require(planned([(b, "Beta keeps", hours(3)), (a, "Alpha reminds", hours(4))]))
        try #require(await center.pendingSnoozes().isEmpty)
        try #require(session.account?.id == b.account)

        // A's own button still works while B is open.
        let requestA = try #require(pending(task, of: a))
        try #require(await respond(.complete, to: requestA) == .completed(task))
        await refresh()
        try #require(planned([(b, "Beta keeps", hours(3))]))
        try #require(try await a.audit.task(id: task).isCompleted)
        try #require(try await !b.audit.task(id: sharedTask).isCompleted)
        try #require(try await completions(of: task, on: a) == 1)

        // More than the system keeps, under the same IDs: the nearest of both are planned.
        var expected: [Expected] = []
        for index in 0..<40 {
            let task = TaskID(UUID().uuidString.lowercased())
            let reminder = ReminderID(UUID().uuidString.lowercased())
            for (side, title, half) in [(a, "Alpha \(index)", 0.0), (b, "Beta \(index)", 0.5)] {
                let date = hours(5 + Double(index) + half)
                try await accounts.remind(task, reminder, title: title, at: date, on: side)
                expected.append((side, title, date))
            }
        }
        expected.insert((b, "Beta keeps", hours(3)), at: 0)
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
        try await revoke(a.server.captureTokenID, of: a.server, over: direct)
        await refresh()
        try #require(session.enrolledAccounts.first { $0.id == a.account }?.status == .tokenRejected)
        try #require(session.connectedReminderAccounts == [b.account])
        try #require(planned(expected.filter { $0.side.account == b.account }))
        try #require(session.account?.id == b.account && session.account?.status == .active)
        try #require(try await accounts.untouched(b, since: completedB))

        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        try #require(center.pendingRequests.isEmpty)
    }
}
#endif
