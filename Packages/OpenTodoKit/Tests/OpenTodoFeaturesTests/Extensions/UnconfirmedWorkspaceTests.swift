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

/// Issue #60: a server takes a task for a workspace that was deleted, and the task then shows in the
/// default Inbox. So a share, or a task from Siri, for such a workspace is stored only once the
/// account's server confirmed it. Reminders are off throughout.
///
/// Two invented accounts with the same user and workspace IDs. Both know their workspaces from the
/// last run, and B is open. The session, the databases, the engines and the API clients are the
/// app's; the servers answer from memory. The same against real ones: `MultiServerLoopbackTests`.
@MainActor
@Suite("New tasks for a workspace that its server has not confirmed", .timeLimit(.minutes(1)))
struct UnconfirmedWorkspaceTests {
    private struct Exchange: Decodable {
        let ops: [SyncOp]
    }

    /// Both servers and the way to them.
    private final class Network: HTTPTransport {
        enum Mode {
            case up, unreachable
            /// The request does not end by itself while a test runs.
            case hanging
            /// Every answer is this one.
            case answering(Int, headers: HTTPHeaders = [:])
        }

        struct Server {
            var mode = Mode.up
            var workspaces = [personal, work]
            var isEncrypted = false
            /// Every request, whatever came of it.
            var requests = 0
            var ops: [SyncOp] = []

            /// The workspace of each task that arrived, by title; `nil` for the default one.
            var tasks: [String: WorkspaceID?] {
                var tasks: [String: WorkspaceID?] = [:]
                for op in ops where op.field == "title" {
                    guard case let .string(title) = op.value else { continue }
                    let place = ops.last { $0.entityId == op.entityId && $0.field == "workspace_id" }?.value
                    tasks[title] = if case let .string(id) = place { .some(WorkspaceID(id)) } else { .some(nil) }
                }
                return tasks
            }
        }

        private let servers = Mutex<[String: Server]>([:])
        private let arrivals = AsyncStream.makeStream(of: Void.self)

        subscript(host: String) -> Server {
            get { servers.withLock { $0[host, default: Server()] } }
            set { servers.withLock { $0[host] = newValue } }
        }

        /// Until a request hangs.
        func hangs() async { for await _ in arrivals.stream { return } }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let host = request.url.host() ?? ""
            let isExchange = request.url.path == "/api/v1/sync"
            let mode = servers.withLock { servers in
                servers[host, default: Server()].requests += 1
                return servers[host, default: Server()].mode
            }
            switch mode {
            case .up: break
            case .unreachable: throw URLError(.notConnectedToInternet)
            case .hanging:
                arrivals.continuation.yield()
                try await Task.sleep(for: .seconds(600))
            case let .answering(status, headers):
                return HTTPResponse(
                    statusCode: status, headers: headers,
                    body: Data(#"{"error":{"code":"refused","message":"m"}}"#.utf8), url: request.url)
            }
            switch request.url.path {
            case "/api/v1/health": return try Answer.health()(request)
            case "/api/v1/me":
                let isEncrypted = servers.withLock { $0[host]?.isEncrypted == true }
                return try Answer.json(
                    200, #"{"user":{"id":"user-1"},"encryption":{"enabled":\#(isEncrypted)}}"#)(request)
            default: break
            }
            guard isExchange else { throw URLError(.badURL) }
            let ops = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data()).ops
            let (cursor, workspaces) = servers.withLock { servers in
                let known = Set(servers[host, default: Server()].ops.map(\.id))
                servers[host, default: Server()].ops += ops.filter { !known.contains($0.id) }
                return (servers[host]?.ops.count ?? 0, servers[host]?.workspaces ?? [])
            }
            let list = workspaces.map {
                #"{"id":"\#($0.id.rawValue)","name":"\#($0.name)","default":\#($0.isDefault)}"#
            }
            return try Answer.json(
                200,
                #"{"applied":\#(ops.count),"duplicates":0,"ops":[],"cursor":\#(cursor),"hasMore":false,"#
                    + #""serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[],"#
                    + #""workspaces":[\#(list.joined(separator: ","))]}"#)(request)
        }
    }

    private static let a = liveHost
    private static let b = "b.example.test"

    private let fixture = AccountFixture()
    private let network = Network()
    private let views = ServerViewStore(fileURL: nil)

    private var container: SharedContainer { SharedContainer(url: fixture.directory.appendingPathExtension("group")) }

    private func cleanUp() {
        for folder in [fixture.directory, container.url] { try? FileManager.default.removeItem(at: folder) }
    }

    private struct Launch {
        let session: AccountSession
        let shares: ShareCapture
        /// The app's background run.
        let steps: BackgroundRefreshSteps
        let a: AccountID
        let b: AccountID
        /// B, as an intent finds it at its start.
        let target: IntentTarget
    }

    /// The last run left both accounts with their workspaces. This one has B open and settled, and
    /// has asked A nothing.
    /// - Parameter sends: `false` leaves what a share stored in the outbox. The app sends it at the
    ///   same time as it goes on, so a test can't tell those requests from a question.
    private func launch(sends: Bool = true) async throws -> Launch {
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: network, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
        var ids: [AccountID] = []
        for server in [liveServer, AccountSessionServersTests.serverB] {
            var result = signInResult(token: "ot_token", access: nil, server: server)
            result.account.encryptionEnabled = false
            let stored = try manager.add(result).account
            let id = stored.id
            let url = try #require(manager.databaseURL(for: id))
            let client = try #require(manager.client(for: stored, transport: network))
            try await LiveRepository.open(
                databaseAt: url, client: client, options: LiveRepository.Options(autoSync: false), userID: "user-1"
            ).closeForUpgrade()
            let store = try LiveRepository.openStore(at: url)
            let directory = try JSONEncoder().encode([personal, work])
            try await store.write { tx in
                try tx.setSyncMetadata(directory, for: "workspaces")
                var checkpoint = try tx.syncCheckpoint()
                checkpoint.lastSyncedAt = testNow
                try tx.setSyncCheckpoint(checkpoint)
            }
            try store.closeForUpgrade()
            ids.append(id)
        }
        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: network, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(network), sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, client, url in
            let user = account.account.userID
            let repository = try LiveRepository.open(
                databaseAt: try #require(url), client: client.requiringOrdinaryAccount(userID: user),
                options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) })
            return OpenedRepository(repository: repository, sync: .live(repository))
        }
        session.extensionContainer = container
        await session.waitUntilOpened()
        try #require(session.account?.id == ids[1])
        await session.sync.waitUntilTriggersSent()
        await (try #require(session.repository as? LiveRepository)).waitUntilIdle()
        views.reconcile(accounts: session.enrolledAccounts)
        let keepsBack: @MainActor (IntentTarget) -> Void = { _ in }
        let shares = ShareCapture(
            container: container, session: session, views: views,
            name: { $0.id == ids[0] ? "Home" : "Office" }, send: sends ? nil : keepsBack)
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: ids[1].rawValue), today: TodaySnapshot(generatedAt: testNow, items: [])))
        let reminders = ReminderCoordinator(
            scheduler: ReminderScheduler(center: FakeNotificationCenter()),
            settings: ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences()), center: FakeNotificationCenter()))
        try #require(network[Self.a].requests == 0)
        return Launch(
            session: session, shares: shares,
            steps: .live(
                session: session, reminders: reminders, beforeSync: { await shares.takeIn(after: nil) },
                scheduleNext: {}),
            a: ids[0], b: ids[1],
            target: IntentTarget(repository: try #require(session.repository), owner: .account(ids[1])))
    }

    @discardableResult
    private func share(_ title: String, to workspace: Workspace, of account: AccountID) throws -> ExtensionCommand {
        let command = ExtensionCommand(
            accountID: account.rawValue, action: .create(taskID: .generate(), title: title, notes: nil),
            issuedAt: testNow, source: .share, destination: .init(workspaceID: workspace.id))
        try container.enqueue(command)
        return command
    }

    private func inbox(_ workspace: Workspace, of account: AccountID) -> IntentInbox {
        IntentInbox(id: WorkspaceRef(workspace.id, owner: .account(account)), workspace: workspace)
    }

    /// The titles in the database of `account`, which is not open.
    private func stored(_ account: AccountID, in launch: Launch) async throws -> [String] {
        let url = try #require(launch.session.closedDataFolder(of: account)?.database)
        let cached = try await CombinedServer.cached(.inbox, at: url, owner: .account(account), user: "user-1")
        return cached.server.sources.flatMap { $0.tasks.map(\.title) }
    }

    // MARK: An account that is not open

    @Test("After a launch the server is asked first: a workspace it no longer has gets no share")
    func goneAfterLaunch() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        await launch.shares.publish()
        let command = try share("Late", to: work, of: launch.a)
        network[Self.a].workspaces = [personal]
        for _ in 0..<2 {
            await launch.steps.sync()
            await launch.steps.reschedule()
        }
        #expect(container.queuedCommands() == [command])
        #expect(network[Self.a].requests > 0 && network[Self.a].ops.isEmpty)
        #expect(try await stored(launch.a, in: launch).isEmpty)
        // The share sheet no longer offers it either.
        await launch.shares.publish()
        guard case let .choose(offer) = container.shareOpening() else {
            Issue.record("The share sheet has no choice")
            return
        }
        #expect(
            !offer.options.contains { option in
                guard case let .inbox(choice) = option else { return false }
                return choice.target == ShareTarget(accountID: launch.a.rawValue, workspaceID: work.id)
            })
        #expect(launch.session.account?.id == launch.b)
    }

    @Test("While its server can't be reached the share waits; then it arrives once, in its workspace")
    func waitsOffline() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let command = try share("Shared", to: work, of: launch.a)
        network[Self.a].mode = .unreachable
        await launch.steps.sync()
        #expect(container.queuedCommands() == [command])
        #expect(try await stored(launch.a, in: launch).isEmpty)
        network[Self.a].mode = .up
        for _ in 0..<2 {
            await launch.steps.sync()
            await launch.steps.reschedule()
            #expect(network[Self.a].tasks == ["Shared": work.id])
        }
        #expect(container.queuedCommands().isEmpty)
        #expect(network[Self.b].tasks.isEmpty)
    }

    @Test("Only the account of the share is asked, and nobody for the default workspace")
    func asksNobodyElse() async throws {
        defer { cleanUp() }
        let launch = try await launch(sends: false)
        network[Self.a].mode = .unreachable
        let before = network[Self.b].requests
        let command = try share("Home", to: personal, of: launch.a)
        await launch.shares.takeIn(after: nil)
        #expect(network[Self.a].requests == 0)
        #expect(container.queuedCommands().isEmpty)
        #expect(try await stored(launch.a, in: launch) == ["Home"])
        #expect(command.destination?.workspaceID == personal.id)

        try share("Work", to: work, of: launch.a)
        await launch.shares.takeIn(after: nil)
        #expect(network[Self.a].requests > 0)
        #expect(network[Self.b].requests == before)
    }

    @Test("A task from Siri waits with its due date, bound to its Inbox, and arrives once")
    func siriOffline() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let due = Due.floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9)
        network[Self.a].mode = .unreachable
        let receipt = try await launch.session.store(
            TaskDraft(title: " Said ", due: due), in: inbox(work, of: launch.a), for: launch.target
        ) { true }
        #expect(receipt.isWaiting, "Siri must not call it added")
        let target = receipt.target
        #expect(target.owner == .account(launch.a) && !target.isSame(as: launch.target))
        await launch.session.sendInactiveCapture(target)
        let command = try #require(container.queuedCommands().first)
        #expect(command.accountID == launch.a.rawValue && command.isBoundShare)
        #expect(command.destination?.workspaceID == work.id && command.due == due)
        #expect(command.action == .create(taskID: command.taskID, title: "Said", notes: nil))
        #expect(try await stored(launch.a, in: launch).isEmpty)
        let earlier = container.url.appendingPathComponent("queue").path
        #expect(!FileManager.default.fileExists(atPath: earlier), "1.0 would delete it there (issue #61)")

        // What the queue can't hold is refused, not shortened.
        await #expect(throws: IntentCaptureUnavailable()) {
            try await launch.session.store(
                TaskDraft(title: "Urgent", priority: 1), in: inbox(work, of: launch.a), for: launch.target
            ) { true }
        }
        #expect(container.queuedCommands() == [command])

        network[Self.a].mode = .up
        for _ in 0..<2 {
            await launch.steps.sync()
            await launch.steps.reschedule()
        }
        #expect(network[Self.a].tasks == ["Said": work.id])
        let sent = network[Self.a].ops.filter { $0.entityId == command.taskID.rawValue }
        #expect(sent.contains { $0.field == "due" && $0.value != .null })
        #expect(container.queuedCommands().isEmpty)

        // Once the server answers, and always in the default workspace, it is stored at once.
        let direct = try await launch.session.store(
            TaskDraft(title: "Said again"), in: inbox(work, of: launch.a), for: launch.target
        ) { true }
        #expect(!direct.isWaiting)
        network[Self.a].mode = .unreachable
        let home = try await launch.session.store(
            TaskDraft(title: "Said at home"), in: inbox(personal, of: launch.a), for: launch.target
        ) { true }
        #expect(!home.isWaiting)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Siri learns that the workspace is gone, and nothing is stored or queued")
    func siriGone() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        network[Self.a].workspaces = [personal]
        await #expect(throws: IntentCaptureUnavailable(isInboxGone: true)) {
            try await launch.session.store(
                TaskDraft(title: "Said"), in: inbox(work, of: launch.a), for: launch.target
            ) { true }
        }
        let options = try #require(try await launch.session.intentDestinations(for: launch.target))
        #expect(!options.destinations.contains(.inbox(inbox(work, of: launch.a))))
        #expect(container.queuedCommands().isEmpty)
        #expect(try await stored(launch.a, in: launch).isEmpty)
    }

    @Test("Encryption turned on while a task from Siri waits: nothing is sent, and no more text is queued")
    func encryptedMeanwhile() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let due = Due.allDay(year: 2030, month: 3, day: 9)
        network[Self.a].mode = .unreachable
        _ = try await launch.session.store(
            TaskDraft(title: "Said", due: due), in: inbox(work, of: launch.a), for: launch.target
        ) { true }
        let command = try #require(container.queuedCommands().first)
        let before = network[Self.b].ops.count

        network[Self.a].mode = .up
        network[Self.a].isEncrypted = true
        await #expect(throws: IntentCaptureUnavailable()) {
            try await launch.session.store(
                TaskDraft(title: "Private"), in: inbox(work, of: launch.a), for: launch.target
            ) { true }
        }
        for _ in 0..<2 {
            await launch.steps.sync()
            await launch.steps.reschedule()
        }
        #expect(container.queuedCommands() == [command])
        #expect(command.due == due)
        #expect(try await stored(launch.a, in: launch).isEmpty)
        #expect(network[Self.a].ops.isEmpty)
        #expect(network[Self.b].ops.count == before && network[Self.b].tasks.isEmpty)
        #expect(launch.session.account?.id == launch.b)
    }

    // MARK: Limits

    @Test("A server that hangs is waited for only until the limit")
    func limit() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let account = try #require(launch.session.enrolledAccounts.first { $0.id == launch.a })
        network[Self.a].mode = .hanging
        launch.session.workspaceCheckLimit = .milliseconds(50)
        #expect(await !launch.session.hasCurrentWorkspaces(account))
        launch.session.workspaceCheckLimit = .seconds(600)
        network[Self.a].mode = .up
        #expect(await launch.session.hasCurrentWorkspaces(account))
    }

    @Test("Opening another account does not wait for a server that hangs, and the share stays bound")
    func switchWhileHanging() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        launch.session.workspaceCheckLimit = .seconds(600)
        let command = try share("Shared", to: work, of: launch.a)
        // As the app connects it: a switch first takes in what waits, and ends a run on its way.
        launch.session.prepareForServerChange = { [shares = launch.shares] in
            await shares.takeIn(after: nil)
            return true
        }
        network[Self.a].mode = .hanging
        let taking = Task { await launch.shares.takeIn(after: nil) }
        await network.hangs()
        network[Self.a].mode = .up
        try await launch.session.switchServer(to: launch.a)
        await taking.value
        await launch.session.waitUntilOpened()
        #expect(launch.session.account?.id == launch.a)
        #expect(container.queuedCommands() == [command])
        #expect(network[Self.a].ops.isEmpty)
    }

    @Test("A server that asked for a pause is not asked again before it is over")
    func retryAfter() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let command = try share("Shared", to: work, of: launch.a)
        network[Self.a].mode = .answering(429, headers: ["content-type": "application/json", "retry-after": "600"])
        await launch.shares.takeIn(after: nil)
        let asked = network[Self.a].requests
        #expect(asked > 0)
        network[Self.a].mode = .up
        await launch.shares.takeIn(after: nil)
        #expect(network[Self.a].requests == asked)
        #expect(container.queuedCommands() == [command])
    }

    @Test("When the server asks for a new sign-in the share waits, and Siri says that nothing was saved")
    func expiredSignIn() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let command = try share("Shared", to: work, of: launch.a)
        network[Self.a].mode = .answering(401, headers: ["content-type": "application/json"])
        await #expect(throws: IntentCaptureUnavailable()) {
            try await launch.session.store(
                TaskDraft(title: "Said"), in: inbox(work, of: launch.a), for: launch.target
            ) { true }
        }
        await launch.shares.takeIn(after: nil)
        #expect(launch.session.enrolledAccounts.first { $0.id == launch.a }?.status == .tokenRejected)
        #expect(container.queuedCommands() == [command])
        #expect(network[Self.a].ops.isEmpty)
    }

    // MARK: The open account

    @Test("The open account: a workspace its server no longer has gets nothing; offline a share shows at once")
    func openAccount() async throws {
        defer { cleanUp() }
        let launch = try await launch()
        let repository = try #require(launch.session.repository)
        let intake = ExtensionCommandIntake(
            container: container, accountID: launch.b.rawValue, repository: repository,
            ledgerFile: launch.session.dataFolder?.extensionCommandLedger,
            checkWorkspaces: { [shares = launch.shares, b = launch.b] in
                await shares.checkWorkspaces(of: b.rawValue)
            })
        network[Self.b].mode = .unreachable
        let offline = try share("Offline", to: work, of: launch.b)
        #expect(await intake.takeIn().stored == [offline.id])
        #expect(try await repository.currentTask(offline.taskID)?.workspaceID == work.id)
        let said = try await launch.session.store(
            TaskDraft(title: "Said"), in: inbox(work, of: launch.b), for: launch.target
        ) { true }
        #expect(!said.isWaiting && said.target.isSame(as: launch.target))
        #expect(container.queuedCommands().isEmpty)
        let rows = try #require(await currentValue(of: repository.inboxRows()))
        #expect(Set(rows.map(\.title)) == ["Offline", "Said"])

        network[Self.b].mode = .up
        network[Self.b].workspaces = [personal]
        let late = try share("Late", to: work, of: launch.b)
        #expect(await intake.takeIn().needsDestination == [late.id])
        await #expect(throws: IntentCaptureUnavailable(isInboxGone: true)) {
            try await launch.session.store(
                TaskDraft(title: "Late"), in: inbox(work, of: launch.b), for: launch.target
            ) { true }
        }
        #expect(container.queuedCommands() == [late])
        #expect(!network[Self.b].tasks.keys.contains("Late"))
        #expect(network[Self.a].requests == 0)
        intake.close()
    }
}
