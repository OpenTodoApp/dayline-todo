import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #61: how many requests two ordinary accounts cost, and where they go. The session, the
/// accounts' SQLite stores, their sync engines and their API clients are the app's; the two
/// servers are invented and answer from a script, so no request leaves the test.
///
/// Three kinds of request are counted apart:
/// - **exchange**, `POST /api/v1/sync`: manual when the user refreshes, incidental when the app
///   starts it itself (an account opened, a local change's delay ended, the poll). The two look
///   the same on the wire, so each step here has one cause and is counted on its own.
/// - **profile**, `GET /api/v1/me`: the ordinary client's check right before every exchange.
/// - **version**, `GET /api/v1/health`: when opening an account or reconnecting.
///
/// Nothing sleeps. The delay after a local change ends when a test says so, and the poll's timer
/// never fires.
@MainActor
@Suite("Request volume with two servers (issue #61)", .timeLimit(.minutes(1)))
struct MultiServerRequestVolumeTests {
    /// What one step sent to one server.
    private struct Volume: Equatable {
        var exchanges = 0
        var profile = 0
        var version = 0
        /// The titles the exchanges carried, in order.
        var titles: [String] = []
        /// Changes this server had already received.
        var resent = 0
        /// Requests of no known kind.
        var other: [String] = []

        /// One exchange, whoever asked for it, with its profile check.
        static func exchange(_ titles: String...) -> Volume { Volume(exchanges: 1, profile: 1, titles: titles) }

        /// What opening an account sends by itself.
        static func opening(_ titles: String...) -> Volume {
            Volume(exchanges: 1, profile: 1, version: 1, titles: titles)
        }
    }

    private struct Exchange: Decodable {
        let device: String
        let cursor: Int64
        let ops: [SyncOp]
    }

    /// Two servers behind the one ``ScriptedTransport``, which records every request.
    @MainActor
    private final class Servers {
        /// Each server's own token, and the word that starts every title written on it.
        static let known = [
            liveHost: (token: "ot_token-a", word: "Alpha"), "b.example.test": (token: "ot_token-b", word: "Beta"),
        ]

        private let transport: ScriptedTransport
        private var taken = 0
        private var received: [String: Set<String>] = [:]
        private(set) var devices: [String: Set<String>] = [:]

        init(_ transport: ScriptedTransport) {
            self.transport = transport
            transport.on("/api/v1/health", Answer.health())
            transport.on(
                "/api/v1/me", Answer.json(200, #"{"user":{"id":"user-1"},"encryption":{"enabled":false}}"#))
            let stored = Mutex<[String: Set<String>]>([:])
            transport.on("/api/v1/sync") { request in
                let ids = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data()).ops.map(\.id)
                let (new, cursor) = stored.withLock { stored in
                    let before = stored[request.url.host() ?? "", default: []]
                    let after = before.union(ids)
                    stored[request.url.host() ?? ""] = after
                    return (after.count - before.count, after.count)
                }
                return try Answer.json(
                    200,
                    #"{"applied":\#(new),"duplicates":\#(ids.count - new),"ops":[],"cursor":\#(cursor),"#
                        + #""hasMore":false,"serverTime":1765000000000,"generation":"generation-1","#
                        + #""rejected":[],"purged":[]}"#)(request)
            }
        }

        /// Everything sent since the last call, by host: a server that is not named got nothing.
        /// Checks that each request had its own server's token and no text of the other's.
        func take() throws -> [String: Volume] {
            let requests = transport.requests
            defer { taken = requests.count }
            var volumes: [String: Volume] = [:]
            for request in requests[taken...] {
                let host = try #require(request.url.host())
                let own = try #require(Self.known[host], "A request to an unknown server")
                #expect(request.url.scheme == "https")
                let route = "\(request.method.rawValue) \(request.url.path)"
                let isVersion = route == "GET /api/v1/health"
                #expect(request.headers.values(for: "Authorization") == (isVersion ? [] : ["Bearer \(own.token)"]))
                let body = String(decoding: request.body ?? Data(), as: UTF8.self)
                for (other, server) in Self.known where other != host { #expect(!body.contains(server.word)) }

                var volume = volumes[host] ?? Volume()
                switch route {
                case "GET /api/v1/health": volume.version += 1
                case "GET /api/v1/me": volume.profile += 1
                case "POST /api/v1/sync":
                    let exchange = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data())
                    volume.exchanges += 1
                    devices[host, default: []].insert(exchange.device)
                    for op in exchange.ops {
                        if !received[host, default: []].insert(op.id).inserted { volume.resent += 1 }
                        if op.field == "title", case let .string(title) = op.value { volume.titles.append(title) }
                    }
                default: volume.other.append(route)
                }
                volumes[host] = volume
            }
            return volumes
        }
    }

    /// The sync engines' delays. While they are held none ends; once released, those that wait
    /// and those that start later end at once, so a test never has to catch one waiting.
    private final class Delays: Sendable {
        private struct State {
            var isHeld = true
            var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]
            var cancelled: Set<UUID> = []
        }

        private let state = Mutex(State())

        func sleep() async throws {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    let result: Result<Void, any Error>? = state.withLock { state in
                        if state.cancelled.contains(id) { return .failure(CancellationError()) }
                        guard state.isHeld else { return .success(()) }
                        state.waiting[id] = continuation
                        return nil
                    }
                    if let result { continuation.resume(with: result) }
                }
            } onCancel: {
                let continuation = state.withLock { state in
                    state.cancelled.insert(id)
                    return state.waiting.removeValue(forKey: id)
                }
                continuation?.resume(throwing: CancellationError())
            }
        }

        func release() {
            let waiting = state.withLock { state in
                defer { state.waiting = [:] }
                state.isHeld = false
                return state.waiting.values.map(\.self)
            }
            for continuation in waiting { continuation.resume() }
        }

        func hold() { state.withLock { $0.isHeld = true } }
    }

    @MainActor
    private final class Opened {
        var accounts: [AccountID] = []
    }

    private static let a = liveHost
    private static let b = "b.example.test"

    /// The same accounts and sign-ins as the session's other server tests.
    private let accounts = AccountSessionServersTests()
    private let servers: Servers
    private let delays = Delays()
    private let opened = Opened()

    init() { servers = Servers(accounts.fixture.transport) }

    /// A launch whose repositories sync by themselves, as the app's do.
    private func launch() -> AccountSession {
        let (delays, opened) = (delays, opened)
        return AccountSession(
            manager: accounts.manager(), signInService: accounts.service(),
            transport: PausableTransport(accounts.fixture.transport),
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, client, url in
            let user = account.account.userID
            let repository = try LiveRepository.open(
                databaseAt: try #require(url), client: client.requiringOrdinaryAccount(userID: user),
                clock: LiveRepositoryClock(now: { testNow }, sleep: { _ in try await delays.sleep() }),
                options: LiveRepository.Options(jitter: { 0.5 }), userID: user.map { UserID($0) })
            opened.accounts.append(account.id)
            return OpenedRepository(repository: repository, sync: .live(repository))
        }
    }

    /// A launch with A, then B added next to it and open. Nothing of this is counted later.
    private func two() async throws -> (session: AccountSession, a: AccountID, b: AccountID) {
        var (first, second) = (AccountSessionServersTests.resultA(), AccountSessionServersTests.resultB())
        first.account.encryptionEnabled = false
        second.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account.id
        let session = launch()
        try await settle(session)
        #expect(try servers.take() == [Self.a: .opening()], "The launch")
        try await session.addServer(second)
        try await settle(session)
        #expect(try servers.take() == [Self.b: .opening()], "The added server")
        return (session, a, try #require(session.account?.id))
    }

    private func live(_ session: AccountSession) throws -> LiveRepository {
        try #require(session.repository as? LiveRepository)
    }

    /// Until the open account has done all that it was asked for. Not while a local change's
    /// delay is held: this would wait for it.
    private func settle(_ session: AccountSession) async throws {
        await session.waitUntilOpened()
        await session.sync.waitUntilTriggersSent()
        try await live(session).waitUntilIdle()
    }

    private func open(_ id: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: id)
        try await settle(session)
        try #require(session.account?.id == id)
    }

    private func create(_ titles: String..., in repository: LiveRepository) async throws {
        for title in titles { try await repository.create(TaskDraft(title: title), at: testNow) }
    }

    /// Lets the held delays end, waits for what they start, and holds the next ones.
    private func endDelays(of repository: LiveRepository) async {
        delays.release()
        await repository.waitUntilIdle()
        delays.hold()
    }

    /// Follows `list` on every server, as the combined view does, until each has reported.
    private func readCombined(
        _ list: CombinedTaskList, in session: AccountSession
    ) async -> [RouteOwner: CombinedServer] {
        let stored = session.enrolledAccounts
        let (reports, sink) = AsyncStream.makeStream(of: (RouteOwner, CombinedServer).self)
        let following = Task {
            await session.followCombinedLists(list, servers: stored) { sink.yield(($0, $1)) }
            sink.finish()
        }
        var latest: [RouteOwner: CombinedServer] = [:]
        for await (owner, server) in reports {
            latest[owner] = server
            if latest.count == stored.count { break }
        }
        following.cancel()
        await following.value
        return latest
    }

    // MARK: - Tests

    @Test("Planning is local and each requested reminder refresh checks only the inactive server")
    func connectedReminderVolume() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        #expect(Set(await session.connectedReminderSources().keys) == [a])
        #expect(try servers.take().isEmpty)
        await session.refreshConnectedReminders()
        #expect(try servers.take() == [Self.a: .opening()], "The first one of its engine also checks the version")
        await session.refreshConnectedReminders()
        #expect(try servers.take() == [Self.a: .exchange()])
        #expect(session.account?.id == b)
        #expect(opened.accounts == [a, b, a])
    }

    /// A task from Siri in the only Inbox of `account`, which is not open.
    private func capture(_ title: String, on account: AccountID, in session: AccountSession) async throws
        -> IntentTarget
    {
        let open = IntentTarget(repository: try live(session), owner: .account(try #require(session.account?.id)))
        let inbox = IntentInbox(id: WorkspaceRef(nil, owner: .account(account)), workspace: nil)
        return try await session.store(TaskDraft(title: title), in: inbox, for: open) { true }.target
    }

    private func reminders(_ enabled: Bool) -> ReminderSettingsModel {
        ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: enabled)),
            center: FakeNotificationCenter())
    }

    @Test("A captured task goes to its own server at once, also without reminders, sent by its own repository only")
    func inactiveCapture() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        let stored = try await capture("Alpha said", on: a, in: session)
        #expect(try servers.take().isEmpty)

        // Another repository of the same account, or the same one for another account, sends nothing.
        await session.sendInactiveCapture(
            IntentTarget(repository: FixtureRepository(projects: [], tasks: []), owner: .account(a)))
        await session.sendInactiveCapture(IntentTarget(repository: stored.repository, owner: .account(b)))
        #expect(try servers.take().isEmpty)

        await session.sendInactiveCapture(stored)
        #expect(try servers.take() == [Self.a: .opening("Alpha said")])
        await session.sendInactiveCapture(try await capture("Alpha again", on: a, in: session))
        #expect(try servers.take() == [Self.a: .exchange("Alpha again")])
        #expect(session.account?.id == b)

        // Its account opened meanwhile: that one sends it, and the late call does nothing.
        let late = try await capture("Alpha late", on: a, in: session)
        try await open(a, in: session)
        #expect(try servers.take() == [Self.a: .opening("Alpha late")])
        await session.sendInactiveCapture(late)
        #expect(try servers.take().isEmpty)
    }

    @Test("Without reminders only an account with something to send is opened, and it sends each change once")
    func inactiveChanges() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        await session.refreshInactiveAccounts(for: reminders(false))
        #expect(try servers.take().isEmpty)
        #expect(opened.accounts == [a, b], "Nothing to send: not opened")

        // Left in A's outbox when the user switched away.
        try await open(a, in: session)
        try await create("Alpha queued", in: live(session))
        try await open(b, in: session)
        _ = try servers.take()
        await session.refreshInactiveAccounts(for: reminders(false))
        #expect(try servers.take() == [Self.a: .opening("Alpha queued")])
        await session.refreshInactiveAccounts(for: reminders(false))
        #expect(try servers.take().isEmpty)
        // With reminders every account is asked for what changed on its server.
        await session.refreshInactiveAccounts(for: reminders(true))
        #expect(try servers.take() == [Self.a: .exchange()])
    }

    @Test("On the way to the background a closed account's outbox is sent, also while the open one can't")
    func backgroundFlush() async throws {
        defer { accounts.cleanUp() }
        let (session, a, _) = try await two()
        let time = BackgroundSyncTests.BackgroundTime()
        let flush = BackgroundFlush(system: time.system, session: session)
        #expect(flush.start())
        await flush.waitUntilDone()
        #expect(try servers.take().isEmpty)

        _ = try await capture("Alpha said", on: a, in: session)
        #expect(flush.start())
        await flush.waitUntilDone()
        #expect(try servers.take() == [Self.a: .opening("Alpha said")])
        #expect(time.begun == time.ended)

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition && session.account == nil })
        let inbox = IntentInbox(id: WorkspaceRef(nil, owner: .account(a)), workspace: nil)
        _ = try await session.store(TaskDraft(title: "Alpha alone"), in: inbox, for: nil) { true }
        _ = try servers.take()
        #expect(flush.start())
        await flush.waitUntilDone()
        #expect(try servers.take() == [Self.a: .opening("Alpha alone")], "The sign-out closed every connection")
        #expect(session.account == nil)
    }

    @Test("An outbox is only read for the user it belongs to, and never without its file")
    func outboxCheck() async throws {
        defer { accounts.cleanUp() }
        let (session, a, _) = try await two()
        let file = try #require(accounts.manager().databaseURL(for: a))
        #expect(await !LiveRepository.hasChangesToSend(at: file, user: "user-1"))
        _ = try await capture("Alpha said", on: a, in: session)
        #expect(await LiveRepository.hasChangesToSend(at: file, user: "user-1"))
        #expect(await !LiveRepository.hasChangesToSend(at: file, user: "user-2"))
        let missing = file.deletingLastPathComponent().appendingPathComponent("missing.sqlite")
        #expect(await !LiveRepository.hasChangesToSend(at: missing, user: "user-1"))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test(
        "A different user or encryption on the inactive server stops its reminders before any exchange",
        arguments: [
            #"{"user":{"id":"other"},"encryption":{"enabled":false}}"#,
            #"{"user":{"id":"user-1"},"encryption":{"enabled":true}}"#,
        ])
    func inactiveProfileChanged(_ answer: String) async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        accounts.fixture.transport.on("/api/v1/me", Answer.json(200, answer))
        await session.refreshConnectedReminders()
        #expect(try servers.take() == [Self.a: Volume(profile: 1, version: 1)])
        #expect(session.connectedReminderAccounts == [b])
        #expect(await session.connectedReminderSources().isEmpty)
        #expect(session.account?.id == b)
        #expect(session.account?.status == .active)
        #expect(session.enrolledAccounts.first(where: { $0.id == a })?.status != .active)
        await session.refreshConnectedReminders()
        #expect(try servers.take().isEmpty)
    }

    @Test("Enrolling a second server adds no requests to a refresh, an edit burst or a poll on the first")
    func singleServerBaseline() async throws {
        defer { accounts.cleanUp() }
        var first = AccountSessionServersTests.resultA()
        first.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account.id
        let session = launch()
        try await settle(session)
        #expect(try servers.take() == [Self.a: .opening()])

        func measure() async throws -> [[String: Volume]] {
            let repository = try live(session)
            await session.sync.refresh()
            let refresh = try servers.take()
            try await create("Alpha one", "Alpha two", in: repository)
            await endDelays(of: repository)
            let edits = try servers.take()
            try #require(session.sync.backgroundPoll())
            try await settle(session)
            return [refresh, edits, try servers.take()]
        }

        let baseline = try await measure()
        #expect(
            baseline == [[Self.a: .exchange()], [Self.a: .exchange("Alpha one", "Alpha two")], [Self.a: .exchange()]])
        var second = AccountSessionServersTests.resultB()
        second.account.encryptionEnabled = false
        try await session.addServer(second)
        try await settle(session)
        #expect(try servers.take() == [Self.b: .opening()])
        try await open(a, in: session)
        #expect(try servers.take() == [Self.a: .opening()])
        #expect(try await measure() == baseline)
    }

    @Test("A switch costs one exchange on the server that opens and nothing on the other; its queue waits for it")
    func switching() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        try await open(b, in: session)
        #expect(try servers.take().isEmpty, "B was open already")

        for _ in 0..<3 {
            try await open(a, in: session)
            #expect(try servers.take() == [Self.a: .opening()])
            try await open(b, in: session)
            #expect(try servers.take() == [Self.b: .opening()])
        }

        // Left in B's queue: A's opening does not send it, B's own next one does, once.
        try await create("Beta queued", in: live(session))
        #expect(try servers.take().isEmpty)
        try await open(a, in: session)
        #expect(try servers.take() == [Self.a: .opening()])
        try await open(b, in: session)
        #expect(try servers.take() == [Self.b: .opening("Beta queued")])
        try await open(a, in: session)
        try await open(b, in: session)
        #expect(try servers.take() == [Self.a: .opening(), Self.b: .opening()])

        let (onA, onB) = (servers.devices[Self.a, default: []], servers.devices[Self.b, default: []])
        #expect(onA.count == 1 && onB.count == 1 && onA != onB)
    }

    @Test("A refresh is one exchange, however much is queued, and sends each change once; so is each automatic run")
    func refreshing() async throws {
        defer { accounts.cleanUp() }
        let (session, a, _) = try await two()
        let repository = try live(session)

        // Manual, with nothing to send.
        for _ in 0..<3 {
            await session.sync.refresh()
            #expect(try servers.take() == [Self.b: .exchange()])
        }

        // Manual, with a queue. The changes themselves have not sent anything yet.
        try await create("Beta one", "Beta two", "Beta three", in: repository)
        #expect(try servers.take().isEmpty)
        await session.sync.refresh()
        #expect(try servers.take() == [Self.b: .exchange("Beta one", "Beta two", "Beta three")])
        #expect(try await repository.unsentChangeCount() == 0)
        await session.sync.refresh()
        #expect(try servers.take() == [Self.b: .exchange()])

        // A successful refresh drained the edits. Their timer must not ask for a
        // profile or an empty exchange a second time.
        await endDelays(of: repository)
        #expect(try servers.take().isEmpty)

        // Incidental: changes in a row share one exchange when nobody refreshes.
        try await create("Beta four", "Beta five", in: repository)
        await endDelays(of: repository)
        #expect(try servers.take() == [Self.b: .exchange("Beta four", "Beta five")])

        // Incidental: the poll asks the open account's server only.
        for _ in 0..<2 {
            #expect(session.sync.backgroundPoll())
            try await settle(session)
            #expect(try servers.take() == [Self.b: .exchange()])
        }

        // Manual again, on the other server.
        try await open(a, in: session)
        #expect(try servers.take() == [Self.a: .opening()])
        await session.sync.refresh()
        #expect(try servers.take() == [Self.a: .exchange()])
    }

    @Test("Each page checks the profile of the open account once and resumes at its own cursor")
    func threePages() async throws {
        defer { accounts.cleanUp() }
        let (session, _, _) = try await two()
        let transport = accounts.fixture.transport
        let sent = transport.requests.count
        func page(_ number: Int, more: Bool) -> ScriptedTransport.Handler {
            Answer.json(
                200,
                """
                {"applied":0,"duplicates":0,"cursor":\(number),"hasMore":\(more),
                "serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[],
                "ops":[{"id":"op-\(number)","entity":"task","entityId":"paged","field":"title",
                "value":"Beta page \(number)","ts":176499900000\(number),"device":"remote","seq":\(number)}]}
                """)
        }
        transport.on("/api/v1/sync", page(1, more: true), page(2, more: true), page(3, more: false))
        await session.sync.refresh()
        #expect(try servers.take() == [Self.b: Volume(exchanges: 3, profile: 3)])
        let requests = transport.requests.dropFirst(sent)
        #expect(requests.map { $0.url.lastPathComponent } == ["me", "sync", "me", "sync", "me", "sync"])
        let pulls = try requests.filter { $0.method == .post }.map {
            try JSONDecoder().decode(Exchange.self, from: $0.body ?? Data())
        }
        #expect(pulls.map(\.cursor) == [0, 1, 2])
        #expect(pulls.allSatisfy { $0.ops.isEmpty })
        #expect(try await live(session).currentTask("paged")?.title == "Beta page 3")
    }

    @Test("A lost reply costs one additional exchange and resends exactly the original operations to B")
    func lostReply() async throws {
        defer { accounts.cleanUp() }
        let (session, _, _) = try await two()
        let repository = try live(session)
        let transport = accounts.fixture.transport
        let received = Mutex<[SyncOp]>([])
        transport.on(
            "/api/v1/sync",
            { request in
                let ops = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data()).ops
                received.withLock { $0 = ops }
                throw URLError(.notConnectedToInternet)
            },
            { request in
                let ops = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data()).ops
                #expect(ops == received.withLock { $0 })
                return try Answer.json(
                    200,
                    """
                    {"applied":0,"duplicates":\(ops.count),"cursor":\(ops.count),"ops":[],"hasMore":false,
                    "serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[]}
                    """)(request)
            })
        try await create("Beta retry", in: repository)
        await session.sync.refresh()
        #expect(try servers.take() == [Self.b: .exchange("Beta retry")])
        #expect(try await repository.unsentChangeCount() == 1)
        let count = received.withLock { $0.count }
        try #require(count > 0)

        await session.sync.refresh()
        let retry = try servers.take()
        // Losing contact makes the version check due again before uploading.
        let expected = Volume(exchanges: 1, profile: 1, version: 1, titles: ["Beta retry"], resent: count)
        #expect(retry == [Self.b: expected], "Reconnect volume: \(retry)")
        #expect(try await repository.unsentChangeCount() == 0)
        await endDelays(of: repository)
        #expect(try servers.take().isEmpty)
    }

    @Test("Reading the closed server's part of the combined lists sends nothing, also when it has unsent changes")
    func combinedLists() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await two()
        try await open(a, in: session)
        _ = try servers.take()
        let closed = try live(session)
        try await create("Alpha queued", in: closed)
        try await open(b, in: session)
        #expect(try servers.take() == [Self.b: .opening()])

        // A window that still shows A writes to it. The closed account does not send it.
        try await create("Alpha late", in: closed)
        await endDelays(of: closed)
        #expect(try servers.take().isEmpty)
        #expect(try await closed.unsentChangeCount() == 2)

        let openings = opened.accounts
        try #require(session.canShowCombinedLists)
        for _ in 0..<2 {
            for list in [CombinedTaskList.inbox, .search("Alpha"), .today, .upcoming, .assigned] {
                let read = await readCombined(list, in: session)
                let inactive = try #require(read[.account(a)])
                #expect(!inactive.isLive && !inactive.isUnavailable)
                #expect(read[.account(b)]?.isLive == true)
                if list == .inbox || list == .search("Alpha") {
                    let titles = inactive.sources.flatMap(\.tasks).map(\.title)
                    #expect(Set(titles) == ["Alpha queued", "Alpha late"])
                }
            }
        }
        // Anything the reads started on either account's own engine has ended by now.
        await closed.waitUntilIdle()
        try await settle(session)
        #expect(try servers.take().isEmpty)
        #expect(opened.accounts == openings, "No account was opened for the view")
        #expect(session.account?.id == b)
        #expect(try await closed.unsentChangeCount() == 2)

        // A refresh next to the view is the open account's.
        await session.sync.refresh()
        #expect(try servers.take() == [Self.b: .exchange()])

        try await open(a, in: session)
        #expect(try servers.take() == [Self.a: .opening("Alpha queued", "Alpha late")])
        #expect(try await live(session).unsentChangeCount() == 0)
    }
}
