#if DEBUG && os(macOS)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #61, against two real servers. Run through scripts/qa/multi_server_loopback.py, which
/// starts two disposable OpenTodo servers from copies of one seeded database: the user ID and
/// the seeded task ID are identical on both. No existing profile, login Keychain or real token
/// is used.
///
/// Serialized: both tests write to the same two servers, and each compares their logs. What they
/// check for an account that is not open (issue #60) is in `MultiServerClosedAccountTests.swift`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_MULTI_SERVER_FIXTURE"] != nil))
struct MultiServerLoopbackTests {
    struct Fixture: Decodable, CustomReflectable {
        struct Server: Decodable, CustomReflectable {
            let port: Int
            let token: String
            let tokenID: String
            let renewalToken: String
            /// Reads the server's log beside Dayline; never given to Dayline.
            let auditToken: String
            /// Dayline's sign-in in the test for issue #60, which revokes it on A.
            let captureToken: String
            let captureTokenID: String
            /// The owner's web session: only a session may revoke a token.
            let cookie: String

            var base: String { "http://127.0.0.1:\(port)" }
            var customMirror: Mirror { Mirror(self, children: [:]) }
        }

        let user: String
        let task: String
        let series: String?
        let relativeSeries: String?
        let root: String?
        let piece: String?
        let longRoot: String?
        let longPiece: String?
        /// A's second workspace, beside its default one. The test for issue #60 deletes it.
        let workspace: String
        /// Another user's project on A that Dayline's user may edit, and the web session of its
        /// owner, who ends that in the same test.
        let sharedProject: String
        let peerCookie: String
        let title: String
        let a: Server
        let b: Server

        var customMirror: Mirror { Mirror(self, children: [:]) }

        /// The launcher's file. A test that passed writes its result next to it.
        static func load() throws -> (fixture: Fixture, file: URL) {
            let path = try #require(ProcessInfo.processInfo.environment["DAYLINE_MULTI_SERVER_FIXTURE"])
            let file = URL(fileURLWithPath: path)
            return (try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file)), file)
        }
    }

    /// Everything Dayline sends. Each server can be cut off on its own. A request to any other
    /// address, or with a credential of the other server, is counted and never sent.
    final class LoopbackTransport: HTTPTransport, CustomReflectable {
        private struct State: Sendable {
            var offline: Set<Int> = []
            var refused: [Int: Int] = [:]
            var misrouted = 0
            var loseNextCompletion = false
            var sentCompletions = 0
        }

        private let network: any HTTPTransport
        private let allowed: [Int: Set<String>]
        private let state = Mutex(State())

        init(
            _ network: any HTTPTransport, servers: [Fixture.Server],
            tokens: (Fixture.Server) -> [String] = { [$0.token, $0.renewalToken] }
        ) {
            self.network = network
            allowed = Dictionary(
                uniqueKeysWithValues: servers.map { server in
                    (server.port, Set(tokens(server).map { "Bearer " + $0 }))
                })
        }

        /// A failed expectation must not print the tokens in `allowed`.
        var customMirror: Mirror { Mirror(self, children: [:]) }
        var misrouted: Int { state.withLock { $0.misrouted } }
        var sentCompletions: Int { state.withLock { $0.sentCompletions } }
        func loseNextCompletion() { state.withLock { $0.loseNextCompletion = true } }
        func refused(_ server: Fixture.Server) -> Int { state.withLock { $0.refused[server.port] ?? 0 } }
        func disconnect(_ server: Fixture.Server) { state.withLock { _ = $0.offline.insert(server.port) } }
        func connect(_ server: Fixture.Server) { state.withLock { _ = $0.offline.remove(server.port) } }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            guard request.url.scheme == "http", request.url.host() == "127.0.0.1", let port = request.url.port,
                let credentials = allowed[port], !request.headers.contains("Cookie"),
                request.headers.values(for: "Authorization").allSatisfy(credentials.contains)
            else {
                state.withLock { $0.misrouted += 1 }
                throw URLError(.unsupportedURL)
            }
            let isOffline = state.withLock { state in
                guard state.offline.contains(port) else { return false }
                state.refused[port, default: 0] += 1
                return true
            }
            if isOffline { throw URLError(.notConnectedToInternet) }
            let reply = try await network.send(request)
            if request.url.path.contains("/occurrences/"), request.url.path.hasSuffix("/complete") {
                let drop = state.withLock { state in
                    state.sentCompletions += 1
                    guard state.loseNextCompletion else { return false }
                    state.loseNextCompletion = false
                    state.offline.insert(port)
                    return true
                }
                if drop { throw URLError(.networkConnectionLost) }
            }
            return reply
        }
    }

    /// One account's own SQLite store and repository. Automatic sync is off and no sync
    /// triggers are attached: only the test sends.
    fileprivate struct Opened {
        let store: SQLiteLocalStore
        let repository: LiveRepository

        func sync() async -> SyncRunReport { await repository.syncEngine.sync() }

        func queue() async throws -> [PendingOp] { try await store.pendingOps(.all, limit: nil) }

        func title(_ id: TaskID) async throws -> String? { try await repository.currentTask(id)?.title }

        func rename(_ id: TaskID, to title: String, command: CommandID) async throws {
            let current = try #require(try await repository.currentTask(id))
            var edited = current
            edited.title = title
            try await repository.perform(#require(Command.update(current, to: edited, id: command)))
        }

        /// As when the app quits: nothing keeps the database open.
        func close() async throws {
            await repository.waitUntilIdle()
            try store.closeForUpgrade()
        }
    }

    /// What outlives a relaunch: the files in `directory`, and the credentials, which a real
    /// launch finds in the Keychain.
    struct Profile {
        let directory: URL
        let credentials = InMemoryCredentialStore()
        let network: LoopbackTransport
        var calendar: Calendar?

        /// A launch: the account list is read from its file.
        func launch() -> AccountManager {
            AccountManager(
                registry: FileAccountRegistry(fileURL: directory.appendingPathComponent("accounts.json")),
                credentials: credentials, presenter: nil, transport: network,
                dataDirectory: directory.appendingPathComponent("Accounts", isDirectory: true),
                allowsMultipleAccounts: true)
        }

        /// Selects the account and opens its database with its own client.
        fileprivate func open(_ id: AccountID, in manager: AccountManager) throws -> Opened {
            let selected = try manager.select(id)
            try #require(selected.problem == nil && manager.currentAccount?.id == id)
            let user = try #require(selected.account.account.userID)
            let client = try #require(manager.client(for: selected.account, transport: network))
            let store = try LiveRepository.openStore(at: #require(manager.databaseURL(for: id)))
            let repository = LiveRepository(
                store: store, client: client.requiringOrdinaryAccount(userID: user),
                calendar: calendar, options: LiveRepository.Options(autoSync: false), userID: UserID(user))
            return Opened(store: store, repository: repository)
        }
    }

    /// The sign-in the app runs: probe, then the token check with `GET /api/v1/me`.
    func signIn(
        _ server: Fixture.Server, token: String, user: String, over network: any HTTPTransport
    ) async throws -> SignInResult {
        let presenter = ScriptedPresenter()
        let service = LiveSignInService(transport: network, presenter: presenter)
        let address = try ServerAddress(parsing: server.base)
        let probe = try await service.probe(address)
        try #require(probe.protection == .tunnelOnly)
        let info = try await service.validateToken(.init(token), at: address, access: nil)
        try #require(info.scope.canSync && info.userID == user && info.encryptionEnabled == false)
        try #require(presenter.calls.isEmpty)
        return SignInResult(
            account: SignedInAccount(
                server: address, connectionMode: .tunnelOnly, accountName: info.accountName,
                tokenName: info.tokenName, serverVersion: info.serverVersion, userID: info.userID,
                encryptionEnabled: info.encryptionEnabled),
            credentials: SignInCredentials(apiToken: .init(token), access: nil))
    }

    /// A client of the test itself, beside Dayline's transport and accounts.
    func auditor(_ server: Fixture.Server, over network: any HTTPTransport) throws -> OpenTodoClient {
        let url = try #require(URL(string: server.base))
        return OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: url)), transport: network,
            auth: OpenTodoTokenAuth(token: .init(server.auditToken)))
    }

    /// Every page of the server's raw log.
    func log(_ auditor: OpenTodoClient) async throws -> [SyncOp] {
        let device = UUID().uuidString
        var cursor: Int64 = 0
        var ops: [SyncOp] = []
        while true {
            let page = try await auditor.sync(SyncRequest(device: device, cursor: cursor, ops: []))
            ops += page.ops
            guard page.hasMore else { return ops }
            try #require(page.cursor > cursor)
            cursor = page.cursor
        }
    }

    /// The server has every queued title of its own account, and nothing of the other's: no
    /// operation, no device and no text.
    private func check(_ log: [SyncOp], has own: [PendingOp], not foreign: [PendingOp], titles: [String]) throws {
        let served = Set(log.map(\.id))
        let sent = own.filter { $0.field == "title" }.map(\.id.rawValue)
        try #require(!sent.isEmpty && served.isSuperset(of: sent))
        try #require(served.isDisjoint(with: foreign.map(\.id.rawValue)))
        try #require(Set(log.map(\.device)).isDisjoint(with: foreign.map(\.device)))
        let text = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        for title in titles { try #require(!text.contains(title)) }
    }

    func revoke(_ tokenID: String, of server: Fixture.Server, over network: any HTTPTransport) async throws {
        try await delete("tokens/" + tokenID, of: server, over: network)
    }

    /// As the web app does it, in the session of `cookie`: the owner's, unless another is given.
    func delete(
        _ path: String, of server: Fixture.Server, as cookie: String? = nil, over network: any HTTPTransport
    ) async throws {
        let url = try #require(URL(string: server.base + "/api/v1/" + path))
        let headers: HTTPHeaders = ["Cookie": cookie ?? server.cookie, "Origin": server.base]
        let response = try await network.send(HTTPRequest(method: .delete, url: url, headers: headers))
        try #require((200..<300).contains(response.statusCode))
    }

    /// A new workspace of the owner, as the web app makes it.
    func addWorkspace(
        _ name: String, to server: Fixture.Server, over network: any HTTPTransport
    ) async throws -> WorkspaceID {
        struct Created: Decodable { let id: String }
        let url = try #require(URL(string: server.base + "/api/v1/workspaces"))
        let headers: HTTPHeaders = [
            "Cookie": server.cookie, "Origin": server.base, "Content-Type": "application/json",
        ]
        let body = try JSONEncoder().encode(["name": name])
        let response = try await network.send(HTTPRequest(method: .post, url: url, headers: headers, body: body))
        try #require(response.statusCode == 201)
        return WorkspaceID(try JSONDecoder().decode(Created.self, from: response.body).id)
    }

    /// Two independent installations signed in to A. Only the phone loses connectivity.
    @MainActor
    private func offlineQuickAdd(
        phone: Opened, network: LoopbackTransport, fixture: Fixture, directory: URL,
        direct: any HTTPTransport, auditA: OpenTodoClient, auditB: OpenTodoClient
    ) async throws {
        let server = fixture.a
        let macNetwork = LoopbackTransport(direct, servers: [server])
        let macProfile = Profile(directory: directory.appendingPathComponent("Mac"), network: macNetwork)
        try FileManager.default.createDirectory(at: macProfile.directory, withIntermediateDirectories: true)
        let manager = macProfile.launch()
        let login = try await signIn(server, token: server.token, user: fixture.user, over: macNetwork)
        let account = try manager.add(login).account
        let mac = try macProfile.open(account.id, in: manager)
        try #require(await mac.sync().outcome == .completed)
        let beforeB = try await log(auditB)
        network.disconnect(server)
        let add = QuickAddModel(
            repository: phone.repository, projects: TaskLists(repository: phone.repository).projects,
            store: InMemoryQuickAddDraftStore())
        let title = "Offline capture " + UUID().uuidString
        add.present(in: .inbox)
        add.title = title
        try #require(await add.save())
        let id = try #require(add.lastSaved?.task.id)
        let item = try #require(try await phone.store.inboxSnapshot().first { $0.id == id })
        try #require(item.title == title && !item.isCompleted)
        try await phone.repository.perform(.complete(item, at: Date()))
        try #require(await phone.sync().outcome == .stopped(.offline))
        try #require(try await phone.repository.currentTask(id)?.isCompleted == true)
        try #require(await mac.sync().outcome == .completed)
        try #require(try await mac.repository.currentTask(id) == nil)
        let queued = try await phone.queue()
        try #require(queued.contains { $0.field == "completed_at" })
        network.connect(server)
        let upload = await phone.sync()
        try #require(upload.outcome == .completed && upload.refused.isEmpty)
        try #require(try await phone.queue().isEmpty)
        for _ in 0..<2 {
            try #require(await mac.sync().outcome == .completed)
            let completed = try await mac.store.completedSnapshot(.all, limit: 100).tasks
            try #require(completed.filter { $0.title == title && $0.isCompleted }.map(\.id) == [id])
            let inbox = try await mac.store.inboxSnapshot()
            try #require(!inbox.contains { $0.id == id || $0.title == title })
            try #require(await phone.sync().opsSent == 0)
        }
        let served = try await log(auditA).filter { $0.entityId == id.rawValue }
        // Creation may initialise completed_at to null. Only a non-null write checks it off.
        let creations = served.filter { $0.field == "created_at" }
        let completions = served.filter { $0.field == "completed_at" && $0.value != .null }
        try #require(creations.count == 1)
        try #require(completions.count == 1)
        try #require(served.filter { $0.field == "title" && $0.value == .string(title) }.count == 1)
        try #require(Set(served.map(\.id)).count == served.count)
        if let series = fixture.series {
            let peer = try #require(manager.client(for: account, transport: macNetwork))
            let day = CalendarDay(year: 2031, month: 3, day: 30)
            let piece = TaskID(try #require(fixture.piece))
            let previous = day.adding(days: -7)
            try await repairSplit(
                root: TaskID(#require(fixture.root)), piece: piece, previous: previous, day: day,
                peer: peer, phone: phone, mac: mac, audit: auditA)
            // The first 366 days have no projected date. The two ranges together cross leap day.
            try await repairSplit(
                root: TaskID(#require(fixture.longRoot)), piece: TaskID(#require(fixture.longPiece)),
                previous: previous, day: CalendarDay(year: 2033, month: 3, day: 23),
                peer: peer, phone: phone, mac: mac, audit: auditA)
            try await recoverOccurrence(
                piece, day: day, next: day.adding(days: 7),
                phone: phone, mac: mac, network: network, server: server, audit: auditA)
            try await recoverOccurrence(
                TaskID(series), day: CalendarDay(year: 2031, month: 3, day: 20),
                next: CalendarDay(year: 2032, month: 3, day: 20),
                phone: phone, mac: mac, network: network, server: server, audit: auditA)
            try await afterCompletion(TaskID(#require(fixture.relativeSeries)), phone: phone, mac: mac)
        }
        try #require(try await log(auditB) == beforeB)
        try #require(macNetwork.misrouted == 0)
        try await mac.close()
    }

    private static func calendar(in zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    /// The phone is one calendar day behind server A. Dayline must follow the server's
    /// date even when it is earlier than the original due date.
    private func afterCompletion(_ id: TaskID, phone: Opened, mac: Opened) async throws {
        let original = CalendarDay(year: 2031, month: 3, day: 20)
        let device = try Self.calendar(in: "Pacific/Honolulu")
        let server = try Self.calendar(in: "Pacific/Kiritimati")
        for kind in [OccurrenceAction.Kind.skip, .complete] {
            let at = Date()
            let today = CalendarDay(at, in: server)
            try #require(today == CalendarDay(at, in: device).adding(days: 1))
            let action = OccurrenceAction(kind: kind, seriesID: id, date: original, at: at)
            try await phone.repository.actOnOccurrence(action)
            // The server might have crossed midnight during the request.
            let expected = [today, CalendarDay(Date(), in: server)].map { Due.allDay($0.adding(days: 2)) }
            let due = try #require(try await phone.repository.currentTask(id)?.due)
            try #require(expected.contains(due))
            try #require(await mac.sync().outcome == .completed)
            try #require(try await mac.repository.currentTask(id)?.due == due)
            try await phone.repository.undo(action.id)
            try #require(await phone.sync().outcome == .completed)
            try #require(await mac.sync().outcome == .completed)
            try #require(try await mac.repository.currentTask(id)?.due == .allDay(original))
        }
    }

    /// Simulate a peer splitting a series, then moving the new piece back one occurrence.
    /// Finishing the earlier piece takes its last date without creating an occurrence record.
    /// The phone must repair on pull, before anyone tries to complete the later piece.
    private func repairSplit(
        root: TaskID, piece: TaskID, previous: CalendarDay, day: CalendarDay, peer: OpenTodoClient,
        phone: Opened, mac: Opened, audit: OpenTodoClient
    ) async throws {
        let device = UUID().uuidString
        let link = SyncOp(
            id: UUID().uuidString, entity: "task", entityId: piece.rawValue, field: "split_from",
            value: .object(["series": .string(root.rawValue), "date": .string(day.description)]),
            ts: Int64(Date().timeIntervalSince1970 * 1_000), device: device)
        let result = try await peer.sync(SyncRequest(device: device, cursor: 0, ops: [link]))
        try #require(result.applied == 1 && result.rejected.isEmpty)
        _ = try await peer.actOnOccurrence(.complete, taskID: root, date: previous, completedAt: Date())
        try #require(try await audit.task(id: root).isCompleted)
        try #require(try await audit.task(id: piece).due == .allDay(previous))
        let before = try await log(audit)
        try #require(!before.contains { $0.field == "series_id" && $0.value != .null })
        try #require(await phone.sync().outcome == .completed)
        try #require(try await phone.repository.currentTask(piece)?.due == .allDay(day))
        try #require(await phone.sync().outcome == .completed)
        try #require(try await phone.queue().isEmpty)
        try #require(try await audit.task(id: piece).due == .allDay(day))
        try #require(await mac.sync().outcome == .completed)
        try #require(try await mac.repository.currentTask(piece)?.due == .allDay(day))
    }

    /// The phone loses the reply after the server commits. Only the Mac sees the result
    /// until the phone retries the very same command.
    private func recoverOccurrence(
        _ id: TaskID, day: CalendarDay, next: CalendarDay, phone: Opened, mac: Opened, network: LoopbackTransport,
        server: Fixture.Server, audit: OpenTodoClient
    ) async throws {
        let sent = network.sentCompletions
        let dates = try await audit.seriesOccurrences(of: id, from: day.adding(days: 1), to: next)
        try #require(dates.occurrences.contains { $0.seriesID == id && $0.isProjected && $0.date == next })
        let action = OccurrenceAction(kind: .complete, seriesID: id, date: day, at: Date())
        network.loseNextCompletion()
        await #expect(throws: AppError.self) { try await phone.repository.actOnOccurrence(action) }
        try #require(network.sentCompletions == sent + 1)
        try #require(try await phone.repository.currentTask(id)?.due == .allDay(day))
        try #require(await mac.sync().outcome == .completed)
        try #require(try await mac.repository.currentTask(id)?.due == .allDay(next))
        let committed = try await log(audit)
        network.connect(server)
        try await phone.repository.actOnOccurrence(action)
        try #require(network.sentCompletions == sent + 1)
        try #require(try await log(audit) == committed)
        try #require(try await phone.repository.currentTask(id)?.due == .allDay(next))
        try await phone.repository.undo(action.id)
        try #require(await phone.sync().outcome == .completed)
        try #require(try await phone.queue().isEmpty)
        try #require(await mac.sync().outcome == .completed)
        try #require(try await mac.repository.currentTask(id)?.due == .allDay(day))
    }

    @Test("Two accounts with identical IDs keep their queues, writes and credentials on their own server")
    func isolation() async throws {
        let (fixture, file) = try Fixture.load()
        let (serverA, serverB) = (fixture.a, fixture.b)
        try #require(serverA.port != serverB.port)
        let direct = URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] }
        let auditA = try auditor(serverA, over: direct)
        let auditB = try auditor(serverB, over: direct)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let network = LoopbackTransport(direct, servers: [serverA, serverB])
        var profile = Profile(directory: directory, network: network)
        if fixture.series != nil {
            profile.calendar = try Self.calendar(in: "Pacific/Honolulu")
        }

        // The servers share the user, but not the credentials.
        await #expect(throws: AppError.unauthorized) {
            _ = try await signIn(serverA, token: serverB.token, user: fixture.user, over: direct)
        }
        await #expect(throws: AppError.unauthorized) {
            _ = try await signIn(serverB, token: serverA.token, user: fixture.user, over: direct)
        }

        // Enrol both and pull the seeded task, which has one ID on both servers.
        let first = profile.launch()
        let signInA = try await signIn(serverA, token: serverA.token, user: fixture.user, over: network)
        let signInB = try await signIn(serverB, token: serverB.token, user: fixture.user, over: network)
        let addedA = try first.add(signInA)
        let addedB = try first.add(signInB)
        try #require(addedA.problem == nil && addedB.problem == nil)
        let (a, b) = (addedA.account.id, addedB.account.id)
        try #require(a != b && first.databaseURL(for: a) != first.databaseURL(for: b))
        var openA = try profile.open(a, in: first)
        var openB = try profile.open(b, in: first)
        let seeded = TaskID(fixture.task)
        for opened in [openA, openB] {
            let report = await opened.sync()
            try #require(report.outcome == .completed)
            try #require(try await opened.title(seeded) == fixture.title)
            try #require(try await opened.queue().isEmpty)
        }
        let initialB = try await log(auditB)

        // Offline: the same task IDs and the same command IDs in both, with different text.
        network.disconnect(serverA)
        network.disconnect(serverB)
        let created = TaskID(UUID().uuidString.lowercased())
        let creation = CommandID.generate()
        let edit = CommandID.generate()
        func names(_ account: String) -> (created: String, edited: String, last: String) {
            func name(_ kind: String) -> String { "\(account) \(kind) \(UUID().uuidString)" }
            return (name("created"), name("edited"), name("last"))
        }
        let (namesA, namesB) = (names("Alpha"), names("Beta"))
        for (opened, names) in [(openA, namesA), (openB, namesB)] {
            try await opened.repository.create(TaskDraft(title: names.created), taskID: created, commandID: creation)
            try await opened.rename(seeded, to: names.edited, command: edit)
        }
        let queueA = try await openA.queue()
        let queueB = try await openB.queue()
        try #require(!queueA.isEmpty && !queueB.isEmpty)
        try #require(Set(queueA.map(\.id)).isDisjoint(with: queueB.map(\.id)))
        try #require(Set(queueA.map(\.device)).isDisjoint(with: queueB.map(\.device)))
        for opened in [openA, openB] {
            let report = await opened.sync()
            try #require(report.outcome == .stopped(.offline))
        }
        try #require(network.refused(serverA) > 0 && network.refused(serverB) > 0)

        // Relaunch: both queues are still there, each in its own account.
        try await openA.close()
        try await openB.close()
        let second = profile.launch()
        try #require(second.isStoreAvailable && Set(second.accounts.map(\.id)) == [a, b])
        try #require(second.currentAccount?.id == b)
        openA = try profile.open(a, in: second)
        openB = try profile.open(b, in: second)
        for (opened, names, queue) in [(openA, namesA, queueA), (openB, namesB, queueB)] {
            try #require(try await opened.queue().map(\.id) == queue.map(\.id))
            try #require(try await opened.repository.unsentChangeCount() == 2)
            try #require(try await opened.title(created) == names.created)
            try #require(try await opened.title(seeded) == names.edited)
        }

        // Only A reconnects, while B is the selected account: nothing reaches B's server and
        // B's queue stays.
        network.connect(serverA)
        let sentA = await openA.sync()
        try #require(sentA.outcome == .completed && sentA.opsSent == queueA.count && sentA.refused.isEmpty)
        try #require(try await openA.queue().isEmpty)
        let waitingB = await openB.sync()
        try #require(waitingB.outcome == .stopped(.offline))
        try #require(try await openB.queue().map(\.id) == queueB.map(\.id))
        let untouchedB = try await log(auditB) == initialB
        try #require(untouchedB)
        try check(
            try await log(auditA), has: queueA, not: queueB, titles: [namesB.created, namesB.edited])

        // B reconnects and sends what it kept. A's server and local copy do not change.
        let beforeB = try await log(auditA)
        network.connect(serverB)
        let sentB = await openB.sync()
        try #require(sentB.outcome == .completed && sentB.opsSent == queueB.count && sentB.refused.isEmpty)
        try #require(try await openB.queue().isEmpty)
        let untouchedA = try await log(auditA) == beforeB
        try #require(untouchedA)
        try check(
            try await log(auditB), has: queueB, not: queueA, titles: [namesA.created, namesA.edited])
        for (opened, names, audit) in [(openA, namesA, auditA), (openB, namesB, auditB)] {
            let report = await opened.sync()
            try #require(report.outcome == .completed && report.opsSent == 0)
            for (id, title) in [(created, names.created), (seeded, names.edited)] {
                try #require(try await opened.title(id) == title)
                try #require(try await audit.task(id: id).title == title)
            }
        }

        try await offlineQuickAdd(
            phone: openA, network: network, fixture: fixture, directory: directory,
            direct: direct, auditA: auditA, auditB: auditB)

        // A's token is revoked while both hold one more offline edit.
        network.disconnect(serverA)
        network.disconnect(serverB)
        let last = CommandID.generate()
        try await openA.rename(seeded, to: namesA.last, command: last)
        try await openB.rename(seeded, to: namesB.last, command: last)
        let lastA = try await openA.queue()
        let lastB = try await openB.queue()
        try await revoke(serverA.tokenID, of: serverA, over: direct)
        network.connect(serverA)
        network.connect(serverB)
        let rejected = await openA.sync()
        guard case let .stopped(error) = rejected.outcome else {
            Issue.record("A revoked token still synced")
            return
        }
        try #require(second.markNeedsSignIn(a, because: error) == .tokenRejected)
        let healthyB = await openB.sync()
        try #require(healthyB.outcome == .completed && healthyB.opsSent == lastB.count)
        try #require(try await openB.queue().isEmpty)
        try #require(try await openA.repository.unsentChangeCount() == 1)
        try check(
            try await log(auditB), has: lastB, not: queueA + lastA, titles: [namesA.last])
        try #require(try await auditA.task(id: seeded).title == namesA.edited)

        // Relaunch: only A needs a new sign-in. Renewing it sends its edit, and only to A.
        try await openA.close()
        try await openB.close()
        let third = profile.launch()
        try #require(third.accounts.first { $0.id == a }?.status == .tokenRejected)
        try #require(third.accounts.first { $0.id == b }?.status == .active)
        let renewal = try await signIn(serverA, token: serverA.renewalToken, user: fixture.user, over: network)
        try #require(third.enrolment(of: renewal) == .renewal(a))
        #expect(throws: AccountChangeError.differentAccount) { try third.renew(b, with: renewal) }
        let renewed = try third.renew(a, with: renewal)
        try #require(renewed.problem == nil && renewed.account.id == a && renewed.account.status == .active)
        openA = try profile.open(a, in: third)
        openB = try profile.open(b, in: third)
        try #require(try await openA.queue().map(\.id) == lastA.map(\.id))
        let settledB = try await log(auditB)
        await openA.repository.retryFailed()
        try #require(try await openA.queue().isEmpty)
        try check(
            try await log(auditA), has: lastA, not: queueB + lastB, titles: [namesB.last])
        let stillUntouchedB = try await log(auditB) == settledB
        try #require(stillUntouchedB)
        for (opened, names, audit) in [(openA, namesA, auditA), (openB, namesB, auditB)] {
            let report = await opened.sync()
            try #require(report.outcome == .completed && report.opsSent == 0)
            try #require(try await opened.title(seeded) == names.last)
            try #require(try await opened.title(created) == names.created)
            try #require(try await audit.task(id: seeded).title == names.last)
        }
        // Dayline never tried another address, a cookie or the other server's token.
        try #require(network.misrouted == 0)
        try await openA.close()
        try await openB.close()
        // The launcher distinguishes success from a skipped suite or a filter matching no tests.
        let result = fixture.series == nil ? "passed" : "passed-with-split-series"
        try Data(result.utf8).write(to: file.appendingPathExtension("result"))
    }
}
#endif
