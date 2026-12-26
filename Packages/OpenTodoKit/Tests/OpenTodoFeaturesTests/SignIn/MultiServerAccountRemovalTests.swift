import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")

/// The IDs and times that both servers have alike.
private enum Same {
    static let user = "user-1"
    static let project: ProjectID = "same-project"
    /// In ``project``: one reminder is still to come, an earlier one was shown.
    static let task: TaskID = "same-task"
    static let next: ReminderID = "same-next"
    static let nextAt = reminderNow.adding(minutes: 120)
    static let shown: ReminderID = "same-shown"
    static let shownAt = reminderNow.adding(minutes: -30)
    /// In the Inbox: its reminder was just shown and is snoozed for an hour.
    static let dueTask: TaskID = "same-due-task"
    static let due: ReminderID = "same-due"
    static let dueAt = reminderNow.adding(minutes: -5)
    static let snoozedTo = reminderNow.adding(minutes: 60)
}

/// Issue #60: a share waits for Alpha, which is not open, while the app starts again. Later the user
/// removes Alpha and is told what is lost. Beta has the same user, project, task and reminder IDs and
/// keeps everything, its reminders and snoozes included.
///
/// The session, both SQLite databases, the engines, the API clients, the shared folder and the
/// reminder plan are the app's. The servers answer from memory; the credentials, the account list and
/// the notification centre are in memory and outlive a launch. `MultiServerLoopbackTests` has two real
/// servers, but neither a restart nor a removal.
@MainActor
@Suite("Removing one of two servers after a restart with a waiting share", .timeLimit(.minutes(2)))
struct MultiServerAccountRemovalTests {
    /// How new tasks get their place.
    enum Capture: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// "Ask Every Time": the share sheet and Add Task name no Inbox by themselves.
        case withoutDefault
        /// A shortcut with Add Task and a project of one account.
        case fixedProject

        var testDescription: String {
            switch self {
            case .withoutDefault: "without a default"
            case .fixedProject: "with a fixed project"
            }
        }
    }

    /// Both servers and the way to them.
    private final class Network: HTTPTransport {
        struct Server {
            var word = ""
            var token = ""
            var isReachable = true
            /// Every request, whatever came of it.
            var requests = 0
            /// Requests with a token that is not this server's.
            var misdirected = 0
            /// What Dayline sent, each change once.
            var received: [SyncOp] = []

            /// The project of each task that Dayline created here, by title; `nil` for the Inbox.
            var created: [String: ProjectID?] {
                var created: [String: ProjectID?] = [:]
                for op in received where op.entity == "task" && op.field == "title" {
                    guard case let .string(title) = op.value else { continue }
                    let place = received.last { $0.entityId == op.entityId && $0.field == "project_id" }?.value
                    created[title] = if case let .string(id) = place { .some(ProjectID(id)) } else { .some(nil) }
                }
                return created
            }
        }

        private struct Exchange: Decodable {
            let cursor: Int64
            let ops: [SyncOp]
        }

        static let a = liveHost
        static let b = "b.example.test"

        private let servers = Mutex([
            Network.a: Server(word: "Alpha", token: "ot_token-a"),
            Network.b: Server(word: "Beta", token: "ot_token-b"),
        ])

        subscript(host: String) -> Server {
            get { servers.withLock { $0[host, default: Server()] } }
            set { servers.withLock { $0[host] = newValue } }
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let host = request.url.host() ?? ""
            let known = servers.withLock { servers in
                servers[host]?.requests += 1
                return servers[host]
            }
            guard let server = known, server.isReachable else { throw URLError(.notConnectedToInternet) }
            if request.url.path == "/api/v1/health" { return try Answer.health()(request) }
            guard request.headers["Authorization"] == "Bearer \(server.token)" else {
                servers.withLock { $0[host]?.misdirected += 1 }
                return try Answer.openTodoError(401, "unauthorized")(request)
            }
            switch request.url.path {
            case "/api/v1/me":
                return try Answer.json(
                    200, #"{"user":{"id":"\#(Same.user)"},"encryption":{"enabled":false}}"#)(request)
            case "/api/v1/sync": return try exchange(request, with: host, word: server.word)
            default: throw URLError(.badURL)
            }
        }

        /// As the server does: it never sends a device its own changes back.
        private func exchange(_ request: HTTPRequest, with host: String, word: String) throws -> HTTPResponse {
            let exchange = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data())
            let seeds = Self.seeds(word)
            let (applied, total) = servers.withLock { servers in
                let known = Set((servers[host]?.received ?? []).map(\.id))
                let new = exchange.ops.filter { !known.contains($0.id) }
                servers[host]?.received += new
                return (new.count, seeds.count + known.count + new.count)
            }
            let missing = seeds.filter { ($0.seq ?? 0) > exchange.cursor }
            let ops = String(decoding: try JSONEncoder().encode(missing), as: UTF8.self)
            let workspaces = [personal, work].map {
                #"{"id":"\#($0.id.rawValue)","name":"\#($0.name)","default":\#($0.isDefault)}"#
            }
            return try Answer.json(
                200,
                #"{"applied":\#(applied),"duplicates":\#(exchange.ops.count - applied),"cursor":\#(total),"#
                    + #""ops":\#(ops),"hasMore":false,"serverTime":\#(Self.milliseconds(reminderNow)),"#
                    + #""generation":"generation-1","rejected":[],"purged":[],"#
                    + #""workspaces":[\#(workspaces.joined(separator: ","))]}"#)(request)
        }

        /// What the same user wrote with another client before Dayline signed in: the same objects on
        /// both servers, with the server's own words.
        private static func seeds(_ word: String) -> [SyncOp] {
            typealias Field = (entity: String, id: String, field: String, value: JSONValue)
            let written = reminderNow.adding(minutes: -60)
            func number(_ date: Date) -> JSONValue { .number(Double(milliseconds(date))) }
            func reminder(_ id: ReminderID, of task: TaskID, at date: Date) -> [Field] {
                [
                    ("reminder", id.rawValue, "task_id", .string(task.rawValue)),
                    ("reminder", id.rawValue, "kind", .string("absolute")),
                    ("reminder", id.rawValue, "fire_at", number(date)),
                    ("reminder", id.rawValue, "created_at", number(written)),
                ]
            }
            var fields: [Field] = [
                ("project", Same.project.rawValue, "name", .string("\(word) plans")),
                ("project", Same.project.rawValue, "position", .number(1)),
                ("task", Same.task.rawValue, "project_id", .string(Same.project.rawValue)),
                ("task", Same.task.rawValue, "title", .string("\(word) errand")),
                ("task", Same.task.rawValue, "created_at", number(written)),
                ("task", Same.dueTask.rawValue, "title", .string("\(word) errand due")),
                ("task", Same.dueTask.rawValue, "created_at", number(written)),
            ]
            fields += reminder(Same.next, of: Same.task, at: Same.nextAt)
            fields += reminder(Same.shown, of: Same.task, at: Same.shownAt)
            fields += reminder(Same.due, of: Same.dueTask, at: Same.dueAt)
            return fields.enumerated().map { index, field in
                SyncOp(
                    id: "seed-\(index)", entity: field.entity, entityId: field.id, field: field.field,
                    value: field.value, ts: milliseconds(written), device: "web", seq: Int64(index + 1))
            }
        }

        private static func milliseconds(_ date: Date) -> Int64 {
            Int64((date.timeIntervalSince1970 * 1_000).rounded())
        }
    }

    /// Every database a launch opened, also of the account that is not open.
    private final class Databases: Sendable {
        private let repositories = Mutex<[LiveRepository]>([])

        func opened(_ repository: LiveRepository) { repositories.withLock { $0.append(repository) } }

        /// Closes them all, as when the app quits, so the next launch finds only the files.
        func close() async throws {
            let opened = repositories.withLock { repositories in
                defer { repositories = [] }
                return repositories
            }
            for repository in opened {
                await repository.waitUntilIdle()
                try await repository.closeForUpgrade()
            }
        }
    }

    /// One of the two accounts, with the word that all its titles on its server start with.
    private struct Side {
        let id: AccountID
        let host: String
        let word: String

        /// The titles it has from its server.
        var errands: [String] { ["\(word) errand", "\(word) errand due"] }
    }

    /// A running app, as far as it stores, sends and schedules.
    private struct Launch {
        let session: AccountSession
        let coordinator: ReminderCoordinator
        let handler: ReminderResponseHandler
        let shares: ShareCapture
    }

    /// One notification that is still to come.
    private struct Notice: Hashable {
        let account: AccountID?
        let title: String?
        let at: Date
        let isSnooze: Bool
    }

    private let fixture = AccountFixture()
    private let network = Network()
    private let databases = Databases()
    private let center = FakeNotificationCenter()
    /// No "Default for New Tasks" is ever set in it.
    private let views = ServerViewStore(fileURL: nil)

    private var container: SharedContainer { SharedContainer(url: fixture.directory.appendingPathExtension("group")) }

    private func cleanUp() {
        for folder in [fixture.directory, container.url] { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - Launches

    /// Starts the app on what the last launch left, connected as `AppAccounts` and `AppReminders` do.
    /// - Parameter result: a first sign-in, which is stored before.
    private func launch(signingIn result: SignInResult? = nil) async throws -> Launch {
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: network, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
        if let result {
            let problem = try manager.add(result).problem
            try #require(problem == nil)
        }
        let databases = databases
        let session = AccountSession.openingInBackground(
            manager: manager,
            signInService: LiveSignInService(
                transport: network, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(network), sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, client, database in
            let user = account.account.userID
            let check = OrdinaryAccountCheck()
            let repository = try LiveRepository.open(
                databaseAt: try #require(database),
                client: client.requiringOrdinaryAccount(userID: user, reportingTo: check),
                clock: LiveRepositoryClock(
                    now: { reminderNow }, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }),
                options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) })
            databases.opened(repository)
            var opened = OpenedRepository(repository: repository, sync: .live(repository))
            opened.ordinaryCheck = check
            return opened
        }
        session.extensionContainer = container

        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }),
            settings: ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
                center: center))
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
            followUps: FakeFollowUpPoster(), showsTitles: { true }, now: { reminderNow },
            // A busy machine must not make a button give up on its account.
            sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        handler.connectedSession = session
        func follow() {
            // The account is signed in and its database is just opening: nothing is taken away.
            guard !session.isAccountDataPending else {
                coordinator.connectedAccountsChanged()
                return
            }
            let repository = session.repository
            coordinator.follow(
                repository.map { RepositoryReminderSource(repository: $0) },
                account: repository == nil ? nil : session.account?.id,
                holdingSnoozesOf: ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: true),
                heldIn: HeldSnoozeFiles(session: session))
            handler.follow(session: session)
        }
        session.onRepositoryChange = { _ in follow() }
        session.onConnectedAccountsChange = { coordinator.connectedAccountsChanged() }
        follow()

        let shares = ShareCapture(
            container: container, session: session, views: views,
            name: { $0.account.server == liveServer ? "Alpha" : "Beta" })
        session.prepareForServerChange = {
            await shares.takeIn(after: nil)
            return true
        }
        let app = Launch(session: session, coordinator: coordinator, handler: handler, shares: shares)
        try await settle(app)
        return app
    }

    /// Until the open account's database is open and what that started has ended. The extensions then
    /// know which account is open.
    private func settle(_ app: Launch) async throws {
        await app.session.waitUntilOpened()
        await app.session.sync.waitUntilTriggersSent()
        let repository = try #require(app.session.repository as? LiveRepository, "No database is open")
        await repository.waitUntilIdle()
        await app.coordinator.waitUntilIdle()
        views.reconcile(accounts: app.session.enrolledAccounts)
        let open = try #require(app.session.account?.id)
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: open.rawValue), today: TodaySnapshot(generatedAt: reminderNow, items: [])))
    }

    /// The app's background run: it takes in what waits for an account that is not open, asks both
    /// servers and plans the notifications.
    private func refresh(_ app: Launch) async {
        let steps = BackgroundRefreshSteps.live(
            session: app.session, reminders: app.coordinator,
            beforeSync: { [shares = app.shares] in await shares.takeIn(after: nil) }, scheduleNext: {})
        await steps.sync()
        await steps.reschedule()
        await app.coordinator.waitUntilIdle()
    }

    private func quit(_ app: Launch) async throws {
        await app.coordinator.waitUntilIdle()
        app.session.onRepositoryChange = nil
        app.session.onConnectedAccountsChange = nil
        app.session.prepareForServerChange = nil
        try await databases.close()
    }

    /// Both accounts, synced once. Beta was added last and is open.
    private func signInBoth() async throws -> (app: Launch, a: Side, b: Side) {
        func signIn(_ token: String, _ server: ServerAddress) -> SignInResult {
            var result = signInResult(token: token, access: nil, userID: Same.user, server: server)
            result.account.encryptionEnabled = false
            return result
        }
        let app = try await launch(signingIn: signIn("ot_token-a", liveServer))
        let a = Side(id: try #require(app.session.account?.id), host: Network.a, word: "Alpha")
        try await app.session.addServer(signIn("ot_token-b", AccountSessionServersTests.serverB))
        try await settle(app)
        let b = Side(id: try #require(app.session.account?.id), host: Network.b, word: "Beta")
        try #require(a.id != b.id)
        return (app, a, b)
    }

    // MARK: - New tasks

    /// The second Inbox of `side` in the share sheet, which starts with none.
    private func inbox(of side: Side, in app: Launch) async throws -> ShareOption {
        await app.shares.publish()
        let offer: ShareOffer? = if case let .choose(offer) = container.shareOpening() { offer } else { nil }
        let offered = try #require(offer, "The share sheet has no choice")
        #expect(offered.preselected == nil)
        return try #require(
            offered.options.first { option in
                guard case let .inbox(choice) = option else { return false }
                return choice.target == ShareTarget(accountID: side.id.rawValue, workspaceID: work.id)
            })
    }

    /// Save in the share sheet.
    private func share(_ title: String, to option: ShareOption) throws -> ExtensionCommand {
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: title, notes: nil), to: option, at: reminderNow)
        let command: ExtensionCommand? = if case let .queued(command) = result { command } else { nil }
        return try #require(command, "The share was not queued")
    }

    /// What the app takes in for the account it has open.
    private func takeInForOpenAccount(_ app: Launch) async throws -> [CommandID] {
        let account = try #require(app.session.account?.id.rawValue)
        let intake = ExtensionCommandIntake(
            container: container, accountID: account, repository: try #require(app.session.repository),
            ledgerFile: app.session.dataFolder?.extensionCommandLedger, and: app.shares.lastIntake,
            checkWorkspaces: { [shares = app.shares] in await shares.checkWorkspaces(of: account) })
        let stored = await intake.takeIn().stored
        intake.close()
        return stored
    }

    /// The open account, as an intent finds it at its start.
    private func intentTarget(_ app: Launch) throws -> IntentTarget {
        IntentTarget(
            repository: try #require(app.session.repository),
            owner: .account(try #require(app.session.account?.id)))
    }

    /// Add Task without a project: whose Inboxes the user is asked about, or `nil` when there is
    /// nothing to choose.
    private func ownersToAskAbout(_ app: Launch) async throws -> Set<RouteOwner>? {
        let preference = IntentCaptureDefault(views)
        try #require(preference == .ask)
        guard
            let options = try await app.session.intentDestinations(for: try intentTarget(app), preference: preference)
        else { return nil }
        #expect(!options.isPartial)
        let asked: [IntentDestination]? =
            if case let .ask(inboxes) = options.route(for: preference) { inboxes } else { nil }
        return Set(
            try #require(asked, "An Inbox was taken without a default").compactMap { destination -> RouteOwner? in
                guard case let .inbox(inbox) = destination else { return nil }
                return inbox.id.owner
            })
    }

    /// Runs a shortcut with Add Task and the project of `side`, up to its write as the app's intent does.
    private func runShortcut(_ title: String, withProjectOf side: Side, in app: Launch) async throws {
        let stored = ProjectRef(Same.project, owner: .account(side.id)).intentIdentifier
        let target = try intentTarget(app)
        let project = try IntentRouting.project(stored, for: target.owner).get()
        let projects = try await target.repository.unscoped.currentProjects()
        try #require(ProjectDestinations.projects(in: projects).contains { $0.id == project })
        try await target.create(TaskDraft(title: title, projectID: project))
    }

    /// Every task of `side` in its database on this device, open or not. All titles have the word.
    private func errands(of side: Side, in app: Launch) async throws -> [String] {
        let isOpen = app.session.account?.id == side.id
        let folder = isOpen ? app.session.dataFolder : app.session.closedDataFolder(of: side.id)
        let cached = try await CombinedServer.cached(
            .search("errand"), at: try #require(folder?.database), owner: .account(side.id), user: Same.user)
        try #require(!cached.server.isUnavailable)
        return cached.server.sources.flatMap { $0.tasks.map(\.title) }.sorted()
    }

    // MARK: - Notifications

    /// The system shows a reminder of `side`, and it stays in Notification Center.
    private func show(
        _ reminder: ReminderID, of task: TaskID, at date: Date, title: String, for side: Side
    ) -> ReminderNotificationRequest {
        let request = ReminderNotificationRequest(
            reminderID: reminder, taskID: task, fireAt: date, title: title, accountID: side.id)
        center.deliver(request)
        return request
    }

    private func press(
        _ action: ReminderNotificationAction, on request: ReminderNotificationRequest, in app: Launch
    ) async -> ReminderResponseOutcome {
        await app.handler.handle(
            ReminderNotificationResponse(identifier: request.identifier, action: action, request: request))
    }

    /// Exactly the next reminder and the snooze of each of `sides` are still to come, with its own words.
    private func expectScheduled(_ sides: [Side], sourceLocation: SourceLocation = #_sourceLocation) {
        let pending = center.pendingRequests.map {
            Notice(account: $0.accountID, title: $0.title, at: $0.fireAt, isSnooze: false)
        }
        let snoozed = center.snoozes.map {
            Notice(account: $0.reminder.accountID, title: $0.reminder.title, at: $0.fireAt, isSnooze: true)
        }
        let expected = sides.flatMap { side in
            [
                Notice(account: side.id, title: "\(side.word) errand", at: Same.nextAt, isSnooze: false),
                Notice(account: side.id, title: "\(side.word) errand due", at: Same.snoozedTo, isSnooze: true),
            ]
        }
        #expect(Set(pending + snoozed) == Set(expected), sourceLocation: sourceLocation)
        #expect(pending.count + snoozed.count == expected.count, sourceLocation: sourceLocation)
    }

    // MARK: - The removal

    /// The question before the open account is removed, as Settings asks it.
    private func askToRemove(_ app: Launch) async throws -> SignInGateModel.SignOutRequest {
        let gate = app.session.gate
        await gate.requestSignOut(counting: { await gate.unsentChangeCount?() })
        return try #require(gate.signOutRequest)
    }

    private func exists(_ folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.path) }

    @Test(
        "A share waits for Alpha across a restart; removing Alpha takes all of it and nothing of Beta",
        arguments: Capture.allCases)
    func removal(capture: Capture) async throws {
        defer { cleanUp() }
        let (first, a, b) = try await signInBoth()
        for side in [a, b] {
            #expect(try await errands(of: side, in: first) == side.errands)
            let due = show(Same.due, of: Same.dueTask, at: Same.dueAt, title: "\(side.word) errand due", for: side)
            let outcome = await press(.snoozeOneHour, on: due, in: first)
            #expect(outcome == .snoozed(Same.dueTask, until: Same.snoozedTo))
        }
        await refresh(first)
        expectScheduled([a, b])

        // Beta is open and Alpha can't be reached: the share for its second Inbox waits, bound to it.
        network[a.host].isReachable = false
        let sheet = try await inbox(of: a, in: first)
        let waiting = try share("Alpha errand shared", to: sheet)
        #expect(waiting.accountID == a.id.rawValue && waiting.destination?.workspaceID == work.id)
        await refresh(first)
        #expect(container.queuedCommands() == [waiting])
        try await quit(first)

        let app = try await launch()
        await refresh(app)
        #expect(app.session.account?.id == b.id)
        #expect(app.session.enrolledAccounts.map(\.id) == [a.id, b.id])
        #expect(container.queuedCommands() == [waiting])
        #expect(try await errands(of: a, in: app) == a.errands)
        #expect(try await errands(of: b, in: app) == b.errands)
        #expect(network[b.host].created.isEmpty)
        expectScheduled([a, b])

        var errandsOfB = b.errands
        var createdOnB: [String: ProjectID?] = [:]
        switch capture {
        case .withoutDefault:
            #expect(try await ownersToAskAbout(app) == [.account(a.id), .account(b.id)])
        case .fixedProject:
            // Both have a project with this ID. Each shortcut works only in the account it was made in.
            await #expect(throws: IntentRouteRefusal.otherOwner) {
                try await runShortcut("Alpha errand said", withProjectOf: a, in: app)
            }
            try await runShortcut("Beta errand said", withProjectOf: b, in: app)
            await refresh(app)
            errandsOfB.append("Beta errand said")
            createdOnB["Beta errand said"] = .some(Same.project)
        }
        #expect(try await errands(of: b, in: app) == errandsOfB)
        #expect(network[b.host].created == createdOnB)

        // Only the open account can be removed. Alpha takes its share in when it opens, still offline.
        try await app.session.switchServer(to: a.id)
        try await settle(app)
        #expect(try await takeInForOpenAccount(app) == [waiting.id])
        #expect(container.queuedCommands().isEmpty)
        var errandsOfA = a.errands + ["Alpha errand shared"]
        if capture == .fixedProject {
            try await runShortcut("Alpha errand said", withProjectOf: a, in: app)
            await #expect(throws: IntentRouteRefusal.otherOwner) {
                try await runShortcut("Beta errand said again", withProjectOf: b, in: app)
            }
            errandsOfA.append("Alpha errand said")
        }
        errandsOfA.sort()
        let late = try share("Alpha errand late", to: sheet)
        let shown = [a, b].map {
            show(Same.shown, of: Same.task, at: Same.shownAt, title: "\($0.word) errand", for: $0)
        }
        await refresh(app)
        let folderOfA = try #require(app.session.dataFolder?.url)
        let folderOfB = try #require(app.session.closedDataFolder(of: b.id)?.url)

        // The question counts what is in the outbox and what still waits in the shared folder.
        let unsent = capture == .fixedProject ? 3 : 2
        let question = try await askToRemove(app)
        #expect(question.warnsAboutUnsentChanges && !question.unsentChangesAreUnknown)
        #expect(question.unsentChangeCount == unsent)
        #expect(question.extensionSaves?.waiting == [late.id])

        // Cancel, as the control: without the confirmation nothing goes, on either side.
        app.session.gate.cancelSignOut()
        await refresh(app)
        #expect(app.session.gate.signOutRequest == nil)
        #expect(app.session.account?.id == a.id)
        #expect(app.session.enrolledAccounts.map(\.id) == [a.id, b.id])
        #expect(!container.isRetired(a.id.rawValue))
        #expect(container.queuedCommands() == [late])
        #expect(try await errands(of: a, in: app) == errandsOfA)
        #expect(try await errands(of: b, in: app) == errandsOfB)
        #expect(center.delivered.isSuperset(of: shown.map(\.identifier)))
        expectScheduled([a, b])

        // Asked again and confirmed.
        let again = try await askToRemove(app)
        #expect(again.unsentChangeCount == unsent)
        await app.session.gate.recountAndConfirmSignOut(again)
        try #require(await eventually { !app.session.isInTransition })
        await app.coordinator.waitUntilIdle()
        #expect(app.session.gate.signOutRequest == nil)
        #expect(app.session.account == nil)
        #expect(app.session.enrolledAccounts.map(\.id) == [b.id])
        #expect(app.session.storageNotice == nil)
        #expect(!exists(folderOfA) && exists(folderOfB))
        #expect(try fixture.credentials.accountsWithCredentials() == [b.id])
        #expect(container.isRetired(a.id.rawValue) && !container.isRetired(b.id.rawValue))
        #expect(container.queuedCommands().isEmpty)
        // A share sheet that is still open can't save to Alpha any more, and nobody else gets the task.
        #expect(
            try container.queueSharedTask(
                SharedTaskDraft(title: "Alpha errand too late", notes: nil), to: sheet, at: reminderNow)
                == .destinationUnavailable)
        #expect(!center.delivered.contains(shown[0].identifier))
        #expect(center.delivered.contains(shown[1].identifier))
        expectScheduled([b])

        // Beta opens, and Alpha's server is back: nobody asks it, and nothing of Alpha arrives anywhere.
        let requestsToA = network[a.host].requests
        network[a.host].isReachable = true
        try await app.session.switchServer(to: b.id)
        try await settle(app)
        for _ in 0..<2 { await refresh(app) }
        #expect(try await errands(of: b, in: app) == errandsOfB)
        expectScheduled([b])
        // The button of a notification of Alpha that was on screen: Beta's task with this ID stays open.
        #expect(await press(.complete, on: shown[0], in: app) == .ignored(.otherAccount))
        switch capture {
        case .withoutDefault:
            #expect(try await ownersToAskAbout(app) == nil)
        case .fixedProject:
            await #expect(throws: IntentRouteRefusal.otherOwner) {
                try await runShortcut("Alpha errand said again", withProjectOf: a, in: app)
            }
        }
        try await quit(app)

        let last = try await launch()
        await refresh(last)
        #expect(last.session.account?.id == b.id)
        #expect(last.session.enrolledAccounts.map(\.id) == [b.id])
        #expect(try await errands(of: b, in: last) == errandsOfB)
        #expect(container.queuedCommands().isEmpty)
        expectScheduled([b])
        #expect(network[a.host].requests == requestsToA && network[a.host].created.isEmpty)
        #expect(network[b.host].created == createdOnB)
        #expect(network[a.host].misdirected == 0 && network[b.host].misdirected == 0)
        try await quit(last)
    }
}
