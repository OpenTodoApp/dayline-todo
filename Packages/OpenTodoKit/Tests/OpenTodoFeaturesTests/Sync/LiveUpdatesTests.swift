import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// A live-updates server the test drives: each connection either fails as scripted or
/// stays open until the test ends it.
final class ScriptedLiveServer: Sendable {
    enum Answer: Sendable {
        /// The connection opens; the test sends its events.
        case stream
        /// Opening fails with this error.
        case fail(@Sendable () -> any Error)
    }

    private struct State {
        var script: [Answer] = []
        var fallback: Answer = .stream
        var opens = 0
        var current: (id: Int, continuation: SyncEventStream.Continuation)?
        var closed = 0
    }

    private let state = Mutex(State())

    /// Answers the next connections with `answers`, then with `fallback`.
    func script(_ answers: [Answer], then fallback: Answer = .stream) {
        state.withLock {
            $0.script = answers
            $0.fallback = fallback
        }
    }

    /// Connections opened (or tried) so far.
    var opens: Int { state.withLock { $0.opens } }
    /// Connections the client let go of.
    var closed: Int { state.withLock { $0.closed } }
    var hasOpenConnection: Bool { state.withLock { $0.current != nil } }

    var source: LiveUpdatesSource {
        LiveUpdatesSource { [self] in try open() }
    }

    private func open() throws -> SyncEventStream {
        let (id, answer) = state.withLock { state in
            state.opens += 1
            return (state.opens, state.script.isEmpty ? state.fallback : state.script.removeFirst())
        }
        if case let .fail(error) = answer { throw error() }
        let (stream, continuation) = SyncEventStream.makeStream()
        continuation.onTermination = { [self] _ in
            state.withLock { state in
                state.closed += 1
                if state.current?.id == id { state.current = nil }
            }
        }
        state.withLock { $0.current = (id, continuation) }
        return stream
    }

    /// Sends `event` on the open connection.
    func send(_ event: SyncEvent) {
        _ = state.withLock { $0.current?.continuation }?.yield(event)
    }

    /// The server ends the open connection.
    func end() {
        state.withLock { $0.current?.continuation }?.finish()
    }

    /// The open connection fails with `error`.
    func fail(with error: any Error) {
        state.withLock { $0.current?.continuation }?.finish(throwing: error)
    }
}

extension ScriptedLiveServer.Answer {
    static let offline = Self.fail { AppError.offline }
}

@MainActor
@Suite("Live updates (issue #159)")
struct LiveUpdatesTests {
    /// The scheduler's poll and the stream's reconnects sleep on separate clocks.
    let pollSleeper = ManualSleeper()
    let liveSleeper = ManualSleeper()
    let log = TargetLog()
    let server = ScriptedLiveServer()

    func make() -> (SyncScheduler, LiveUpdates) {
        let scheduler = SyncScheduler(clock: pollSleeper.clock)
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        let live = LiveUpdates(scheduler: scheduler, clock: liveSleeper.clock)
        live.attach(server.source)
        return (scheduler, live)
    }

    func wakeUps() async -> [SyncTrigger] {
        log.triggers.filter { if case .pushHint = $0 { true } else { false } }
    }

    @Test("Connected at the first event: the poll relaxes to 5 min and one exchange catches up")
    func connects() async throws {
        let (scheduler, live) = make()
        #expect(live.state == .off, "Nothing opens until the app wants it")
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        #expect(live.state == .connecting)
        #expect(!scheduler.isLiveChannelConnected, "An open answer alone is not proof that events get through")

        server.send(.ping)
        try await waitUntil { live.isConnected }
        #expect(scheduler.isLiveChannelConnected)
        #expect(scheduler.pollInterval == .seconds(5 * 60))
        try await waitUntil { pollSleeper.pending == [.seconds(5 * 60)] }
        await scheduler.waitUntilTriggersSent()
        #expect(await wakeUps() == [.pushHint(cursor: nil)])
    }

    @Test("A newer cursor wakes the engine with it; an equal or older one and pings send nothing")
    func cursors() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ops(cursor: 7))
        server.send(.ops(cursor: 8))
        server.send(.ops(cursor: 8))
        server.send(.ops(cursor: 6))
        server.send(.ping)
        server.send(.ops(cursor: nil))
        server.send(.ops(cursor: 9))
        try await waitUntil { await wakeUps().last == .pushHint(cursor: 9) }
        await scheduler.waitUntilTriggersSent()
        #expect(
            await wakeUps() == [
                .pushHint(cursor: nil),  // connected (its first event was ops 7)
                .pushHint(cursor: 8),
                .pushHint(cursor: nil),  // ops without a readable cursor always wakes
                .pushHint(cursor: 9),
            ])
        #expect(live.isConnected)
    }

    @Test("Reconnects after 1 s, doubling to 30 s, without real sleeps")
    func backoff() async throws {
        server.script([], then: .offline)
        let (_, live) = make()
        live.setEnabled(true)
        for (attempt, seconds) in [1, 2, 4, 8, 16, 30, 30].enumerated() {
            try await waitUntil { liveSleeper.pending == [.seconds(seconds)] }
            #expect(live.state == .waiting(.seconds(seconds)))
            #expect(server.opens == attempt + 1)
            liveSleeper.fire()
        }
        try await waitUntil { server.opens == 8 }
    }

    @Test("A connection that held for a minute resets the backoff; its end goes back to the 30 s poll")
    func resetAfterStableConnection() async throws {
        server.script([.offline, .offline, .stream])
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        liveSleeper.fire()
        try await waitUntil { liveSleeper.pending == [.seconds(2)] }
        liveSleeper.fire()
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }

        liveSleeper.advance(by: 60)
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        #expect(!scheduler.isLiveChannelConnected)
        #expect(scheduler.pollInterval == .seconds(30))
        try await waitUntil { pollSleeper.pending == [.seconds(30)] }
    }

    @Test("A stream that is cut right after it connects keeps backing off: 1, 2, 4 … 30 s (issue #414)")
    func flappingStream() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        for (attempt, seconds) in [1, 2, 4, 8, 16, 30, 30].enumerated() {
            try await waitUntil { server.hasOpenConnection }
            server.send(.ping)
            try await waitUntil { live.isConnected }
            #expect(scheduler.isLiveChannelConnected)
            // Cut after 59 s: less than two pings and some delay.
            liveSleeper.advance(by: 59)
            server.end()
            try await waitUntil { liveSleeper.pending == [.seconds(seconds)] }
            #expect(live.state == .waiting(.seconds(seconds)))
            #expect(!scheduler.isLiveChannelConnected, "The 30 s poll covers the gaps")
            #expect(server.opens == attempt + 1)
            liveSleeper.fire()
        }
        // Every connection still catches up with one exchange.
        try await waitUntil { server.hasOpenConnection }
        try await waitUntil { await wakeUps() == Array(repeating: .pushHint(cursor: nil), count: 7) }

        // Once a connection holds, the next failure starts at 1 s again.
        server.send(.ping)
        try await waitUntil { live.isConnected }
        liveSleeper.advance(by: 61)
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
    }

    @Test("A flapping stream's backoff starts over when the network comes back or the Mac wakes")
    func flappingStreamFreshStart() async throws {
        let (_, live) = make()
        live.setEnabled(true)
        for seconds in [1, 2, 4] {
            try await waitUntil { server.hasOpenConnection }
            server.send(.ping)
            try await waitUntil { live.isConnected }
            server.end()
            try await waitUntil { liveSleeper.pending == [.seconds(seconds)] }
            if seconds < 4 { liveSleeper.fire() }
        }
        live.systemDidWake()
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
    }

    @Test("Held for a minute or not; a clock set back counts as not held")
    func stability() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!LiveUpdates.isStable(from: start, to: start))
        #expect(!LiveUpdates.isStable(from: start, to: start.addingTimeInterval(59.9)))
        #expect(LiveUpdates.isStable(from: start, to: start.addingTimeInterval(60)))
        #expect(!LiveUpdates.isStable(from: start, to: start.addingTimeInterval(-3_600)))
    }

    @Test("A connection that ends before any event counts as a failure")
    func endsWithoutEvents() async throws {
        let (_, live) = make()
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        liveSleeper.fire()
        try await waitUntil { server.hasOpenConnection }
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(2)] }
    }

    @Test("busy waits the server's Retry-After (at most 5 min), else the backoff")
    func busy() async throws {
        server.script(
            [
                .fail { SyncEventsBusy(retryAfter: 120) },
                .fail { SyncEventsBusy(retryAfter: nil) },
                .fail { SyncEventsBusy(retryAfter: 86_400) },
                .fail { AppError.rateLimited(retryAfter: 45) },
            ], then: .offline)
        let (_, live) = make()
        live.setEnabled(true)
        for seconds in [120, 2, 300, 45, 16] {
            try await waitUntil { liveSleeper.pending == [.seconds(seconds)] }
            liveSleeper.fire()
        }
    }

    @Test("Failures a quick retry cannot fix wait 5 min")
    func longFailures() async throws {
        server.script(
            [
                .fail { AppError.accessExpired },
                .fail { OpenTodoRefusal(statusCode: 404, code: .notFound) },
                .fail { AppError.contract() },
            ], then: .offline)
        let (_, live) = make()
        live.setEnabled(true)
        for _ in 0..<3 {
            try await waitUntil { liveSleeper.pending == [.seconds(300)] }
            liveSleeper.fire()
        }
        try await waitUntil { liveSleeper.pending == [.seconds(8)] }
        #expect(live.state == .waiting(.seconds(8)))
    }

    @Test("Leaving the foreground closes the stream; coming back opens a new one")
    func background() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }

        live.setEnabled(false)
        #expect(live.state == .off)
        #expect(!scheduler.isLiveChannelConnected)
        try await waitUntil { server.closed == 1 }
        #expect(liveSleeper.pending.isEmpty)

        live.setEnabled(true)
        try await waitUntil { server.opens == 2 && server.hasOpenConnection }
    }

    @Test("A wait is cancelled when the app leaves the foreground")
    func backgroundWhileWaiting() async throws {
        server.script([], then: .offline)
        let (_, live) = make()
        live.setEnabled(true)
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        live.setEnabled(false)
        try await waitUntil { liveSleeper.pending.isEmpty }
        #expect(server.opens == 1)
    }

    @Test("Paused for Sign in again: no stream until resumed")
    func paused() async throws {
        let (_, live) = make()
        live.setPaused(true)
        live.setEnabled(true)
        await Task.yield()
        #expect(live.state == .off)
        #expect(server.opens == 0)
        live.setPaused(false)
        try await waitUntil { server.hasOpenConnection }
    }

    @Test("The network coming back reconnects at once with a fresh backoff")
    func networkBack() async throws {
        server.script([.offline, .offline, .offline], then: .offline)
        let (_, live) = make()
        live.networkPathChanged(isSatisfied: true)
        live.setEnabled(true)
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        liveSleeper.fire()
        try await waitUntil { liveSleeper.pending == [.seconds(2)] }
        live.networkPathChanged(isSatisfied: false)
        #expect(server.opens == 2)
        live.networkPathChanged(isSatisfied: true)
        try await waitUntil { server.opens == 3 }
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
    }

    @Test("Detaching (sign-out, another account) closes the stream")
    func detach() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { live.isConnected }
        live.detach()
        #expect(live.state == .off)
        #expect(!live.isAttached)
        #expect(!scheduler.isLiveChannelConnected)
        try await waitUntil { server.closed == 1 }
    }

    @Test("Delays: 1, 2, 4, 8, 16, 30 s")
    func delays() {
        let delays = (1...8).map(LiveUpdates.retryDelay(afterFailures:))
        #expect(delays == [1, 2, 4, 8, 16, 30, 30, 30].map(Duration.seconds))
        #expect(LiveUpdates.retryDelay(afterFailures: 1_000) == .seconds(30))
    }
}

/// The stream follows the account session: open while signed in and enabled, closed at
/// sign-out and while "Sign in again" is pending.
@MainActor
@Suite("Live updates follow the account (issue #159)")
struct LiveUpdatesAccountTests {
    let pollSleeper = ManualSleeper()
    let liveSleeper = ManualSleeper()
    let server = ScriptedLiveServer()

    func session(_ fixture: AccountFixture) -> AccountSession {
        let sync = SyncScheduler(clock: pollSleeper.clock)
        return AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost, sync: sync,
            live: LiveUpdates(scheduler: sync, clock: liveSleeper.clock)
        ) { [server] _, _, _ in
            OpenedRepository(
                repository: FixtureRepository(projects: [], tasks: []), sync: TargetLog().target, live: server.source)
        }
    }

    @Test("Sign-out closes the stream")
    func signOut() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let session = session(fixture)
        #expect(session.live.isAttached)
        session.live.setEnabled(true)
        try await waitUntil { server.hasOpenConnection }
        server.send(.ping)
        try await waitUntil { session.live.isConnected }

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(!session.live.isAttached)
        #expect(session.live.state == .off)
        try await waitUntil { server.closed == 1 }
        #expect(server.opens == 1)
    }

    @Test("Waiting for Sign in again: no stream; signing in again opens it")
    func signInAgain() async throws {
        let fixture = AccountFixture()
        let manager = fixture.manager()
        let (stored, _) = manager.store(signInResult())
        _ = manager.markNeedsSignIn(stored.id, because: .accessExpired)
        let session = session(fixture)
        session.live.setEnabled(true)
        await Task.yield()
        #expect(session.live.state == .off)
        #expect(server.opens == 0)

        session.gate.onSignedIn?(signInResult(token: "ot_another-test-token-not-real"))
        try await waitUntil { server.hasOpenConnection }
    }
}

/// From the stream to the exchange: a live repository, its sync engine and an
/// `OpenTodoClient` over a fake server that speaks `/api/v1/sync` and
/// `/api/v1/sync/events`.
@MainActor
@Suite("Live updates end to end (issue #159)")
struct LiveUpdatesEndToEndTests {
    /// The fake server: the sync exchange answers with a scripted cursor, the events
    /// route with a stream the test writes to, the health route with the tested version
    /// (the engine reads it before its first exchange, issue #31).
    final class FakeLiveServer: HTTPStreamingTransport {
        private struct State {
            var cursor: Int64 = 7
            var syncCursors: [Int64] = []
            var eventRequests: [HTTPRequest] = []
            var body: AsyncThrowingStream<Data, any Error>.Continuation?
        }

        private let state = Mutex(State())

        var syncCursors: [Int64] { state.withLock { $0.syncCursors } }
        var eventRequests: [HTTPRequest] { state.withLock { $0.eventRequests } }
        var hasStream: Bool { state.withLock { $0.body != nil } }

        func setCursor(_ cursor: Int64) { state.withLock { $0.cursor = cursor } }

        func emit(_ text: String) {
            _ = state.withLock { $0.body }?.yield(Data(text.utf8))
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            struct Sent: Decodable {
                var cursor: Int64
            }
            if request.method == .get, request.url.path == "/api/v1/health" {
                return HTTPResponse(
                    statusCode: 200, headers: ["content-type": "application/json"],
                    body: Data(#"{"status":"ok","version":"1.15.0"}"#.utf8), url: request.url)
            }
            guard request.url.path == "/api/v1/sync", let body = request.body,
                let sent = try? JSONDecoder().decode(Sent.self, from: body)
            else {
                return HTTPResponse(
                    statusCode: 404, headers: ["content-type": "application/json"],
                    body: Data(#"{"error":{"code":"not_found","message":"m"}}"#.utf8), url: request.url)
            }
            let cursor = state.withLock { state in
                state.syncCursors.append(sent.cursor)
                return state.cursor
            }
            let answer = """
                {"applied":0,"duplicates":0,"ops":[],"cursor":\(cursor),"hasMore":false,\
                "serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[]}
                """
            return HTTPResponse(
                statusCode: 200, headers: ["content-type": "application/json"], body: Data(answer.utf8),
                url: request.url)
        }

        func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
            let (body, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
            state.withLock { state in
                state.eventRequests.append(request)
                state.body = continuation
            }
            return HTTPStreamResponse(
                head: HTTPResponse(
                    statusCode: 200, headers: ["content-type": "text/event-stream"], url: request.url),
                body: body)
        }
    }

    @Test("ops with the cursor the device has runs no exchange; a newer one does")
    func cursorNotNewer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LiveUpdatesEndToEnd-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fake = FakeLiveServer()
        let server = try #require(ServerConfiguration(baseURL: URL(string: "https://\(liveHost)")!))
        let client = OpenTodoClient(
            server: server, transport: fake, auth: OpenTodoTokenAuth(token: OpenTodoAPI.Secret(liveToken)),
            retryPolicy: RetryPolicy(maximumAttempts: 1), environment: testEnvironment)
        let repository = try LiveRepository.open(
            databaseAt: folder.appendingPathComponent("db.sqlite"), client: client,
            options: LiveRepository.Options(jitter: { 0.5 }))
        let engine = repository.syncEngine

        // The scheduler's target forwards to the engine and notes what reached it.
        let log = TargetLog()
        let scheduler = SyncScheduler(clock: ManualSleeper().clock)
        let live = SyncTarget.live(repository)
        scheduler.attach(
            SyncTarget(
                trigger: { trigger in
                    await live.trigger(trigger)
                    await log.target.trigger(trigger)
                },
                refresh: live.refresh, cancelScheduledRuns: live.cancelScheduledRuns))
        try await waitUntil { log.triggers == [.launch] }
        await engine.waitUntilIdle()
        #expect(fake.syncCursors == [0], "The launch run pulled to cursor 7")

        let updates = LiveUpdates(scheduler: scheduler, clock: ManualSleeper().clock)
        updates.attach(.live(client: client, engine: engine))
        updates.setEnabled(true)
        try await waitUntil { fake.hasStream }
        let request = try #require(fake.eventRequests.first)
        let device = try await engine.deviceID()
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [URLQueryItem(name: "device", value: device)])
        #expect(request.headers["authorization"] == "Bearer \(liveToken)")

        // Connected: one exchange catches up.
        fake.emit(": ping\n\n")
        try await waitUntil { log.triggers.last == .pushHint(cursor: nil) }
        await engine.waitUntilIdle()
        #expect(fake.syncCursors == [0, 7])

        // The cursor the device already has: the engine skips the run.
        fake.emit("event: ops\ndata: {\"cursor\":7}\n\n")
        try await waitUntil { log.triggers.last == .pushHint(cursor: 7) }
        await engine.waitUntilIdle()
        #expect(fake.syncCursors == [0, 7], "No exchange for a cursor that is not newer")

        // A newer cursor: one exchange from the stored cursor.
        fake.setCursor(8)
        fake.emit("event: ops\ndata: {\"cursor\":8}\n\n")
        try await waitUntil { log.triggers.last == .pushHint(cursor: 8) }
        await engine.waitUntilIdle()
        #expect(fake.syncCursors == [0, 7, 7])
        #expect(updates.isConnected)

        updates.detach()
        try await waitUntil { !scheduler.isLiveChannelConnected }
    }
}
