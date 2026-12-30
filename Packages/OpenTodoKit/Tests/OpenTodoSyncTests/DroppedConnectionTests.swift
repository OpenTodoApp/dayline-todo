import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A server behind the app's own client, for how its requests end on the wire. It applies an op
/// once by its ID, as OpenTodo does. Synthetic data only.
private final class DroppingWire: HTTPTransport {
    enum End: Sendable {
        case answered
        /// The request fails with this error; the server never saw it.
        case failed(URLError.Code)
        /// The server applied the request, then the connection dropped.
        case droppedAfterApplying
        /// The app's own transport refuses the request, as while an account is paused.
        case paused
        case status(Int, String)
    }

    private struct State {
        var ends: [End]
        var rest: End
        var paths: [String] = []
        var uploads: [[String]] = []
        var applied: Set<String> = []
        var duplicates = 0
    }

    private let state: Mutex<State>

    /// Requests end as in `ends`, in order, and as `rest` after these.
    init(_ ends: [End], then rest: End = .answered) {
        state = Mutex(State(ends: ends, rest: rest))
    }

    /// The last component of each request's path, in order.
    var paths: [String] { state.withLock { $0.paths } }
    /// The op IDs of every upload, in order.
    var uploads: [[String]] { state.withLock { $0.uploads } }
    var applied: Set<String> { state.withLock { $0.applied } }
    var duplicates: Int { state.withLock { $0.duplicates } }
    func answer(from now: End) { state.withLock { ($0.ends, $0.rest) = ([], now) } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        struct Upload: Decodable {
            struct Op: Decodable { var id: String }
            var ops: [Op]
        }
        let path = request.url.lastPathComponent
        let upload = path == "sync" ? try JSONDecoder().decode(Upload.self, from: request.body ?? Data()) : nil
        let ops = upload?.ops.map(\.id) ?? []
        let end = state.withLock { state in
            state.paths.append(path)
            if !ops.isEmpty { state.uploads.append(ops) }
            return state.ends.isEmpty ? state.rest : state.ends.removeFirst()
        }
        switch end {
        case .answered: return answer(path, ops)
        case let .failed(code): throw URLError(code)
        case .droppedAfterApplying:
            _ = answer(path, ops)
            throw URLError(.networkConnectionLost)
        case .paused: throw AppError.offline
        case let .status(status, body): return response(status, body)
        }
    }

    private func answer(_ path: String, _ ops: [String]) -> HTTPResponse {
        switch path {
        case "health": return response(200, #"{"status":"ok","version":"1.25.1"}"#)
        case "me": return response(200, #"{"user":{"id":"user-a"},"encryption":{"enabled":false}}"#)
        default:
            let (new, cursor) = state.withLock { state in
                let new = ops.filter { state.applied.insert($0).inserted }.count
                state.duplicates += ops.count - new
                return (new, state.applied.count)
            }
            return response(
                200,
                """
                {"applied":\(new),"duplicates":\(ops.count - new),"ops":[],"cursor":\(cursor),"hasMore":false,
                "serverTime":1773223200000,"generation":"generation-1"}
                """)
        }
    }

    private func response(_ status: Int, _ body: String) -> HTTPResponse {
        HTTPResponse(statusCode: status, headers: ["content-type": "application/json"], body: Data(body.utf8))
    }
}

@Suite("SyncEngine: a dropped connection is retried while the network path stays as it is", .timeLimit(.minutes(1)))
struct DroppedConnectionTests {
    private let device = Device("opentodo-apple:device-a")
    private let sleeper = ManualSleeper()

    /// An engine with its own timers over the app's client, which also reads the server's version;
    /// `checksProfile` asks for the profile before each exchange too, as a signed-in account does.
    private func engine(_ wire: DroppingWire, checksProfile: Bool = false) throws -> SyncEngine {
        let server = try #require(URL(string: "https://todo.example.test"))
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: server)), transport: wire,
            auth: OpenTodoTokenAuth(token: "synthetic"))
        let used = checksProfile ? client.requiringOrdinaryAccount(userID: "user-a") : client
        let sleeper = sleeper
        return device.engine(
            used, versionCheck: used,
            configuration: SyncEngineConfiguration(
                automaticSync: true, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! }),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
    }

    /// Fires the retry that waits and returns once its run ended.
    private func fireRetry(_ engine: SyncEngine, _ wire: DroppingWire) async {
        let requests = wire.paths.count
        sleeper.releaseAll()
        for _ in 0..<100_000 where wire.paths.count == requests { await Task.yield() }
        await engine.waitUntilIdle()
        // The retry's timer starts in a task of its own.
        for _ in 0..<1_000 { await Task.yield() }
    }

    private func pending() async throws -> [PendingOp] { try await device.store.pendingOps(.all, limit: nil) }

    @Test("Lost before the server read it or after it applied it: the same ops go again after 1 s, once applied")
    func recovers() async throws {
        for end in [DroppingWire.End.failed(.networkConnectionLost), .droppedAfterApplying] {
            let wire = DroppingWire([.answered, end])
            let engine = try engine(wire)
            let ops = try await device.createTask(UUID().uuidString, title: "Dropped")
            let ids = try await pending().map(\.id.rawValue)
            let waited = sleeper.durations.count

            #expect(await engine.sync(manual: false).outcome == .stopped(.offline))
            #expect(engine.currentActivity.isOffline)
            await sleeper.waitForSleepers(1)
            #expect(Array(sleeper.durations.dropFirst(waited)) == [1])
            #expect(try await pending().allSatisfy { $0.status == .pending })
            await fireRetry(engine, wire)

            // The server is checked again before the changes go again.
            #expect(wire.paths == ["health", "sync", "health", "sync"])
            #expect(wire.uploads == [ids, ids])
            #expect(wire.applied == Set(ids))
            let wasApplied = if case .droppedAfterApplying = end { true } else { false }
            #expect(wire.duplicates == (wasApplied ? ops : 0))
            #expect(try await pending().isEmpty)
            #expect(engine.currentActivity == SyncActivity())
            #expect(sleeper.waiting == 0)
        }
    }

    @Test("Whichever request of the run is dropped: the version, the profile or a pull without changes")
    func otherRequests() async throws {
        for (answered, dropped) in [(0, "health"), (1, "me"), (2, "sync")] {
            let ends = Array(repeating: DroppingWire.End.answered, count: answered)
            let wire = DroppingWire(ends + [.failed(.networkConnectionLost)])
            let engine = try engine(wire, checksProfile: true)
            await engine.sync(manual: false)
            #expect(wire.paths.last == dropped)
            await sleeper.waitForSleepers(1)
            #expect(sleeper.waiting == 1)
            await fireRetry(engine, wire)
            #expect(engine.currentActivity == SyncActivity())
            #expect(sleeper.waiting == 0)
        }
    }

    @Test("A connection that keeps dropping gets five retries (1, 2, 4, 8, 16 s), and later runs arm no more")
    func bounded() async throws {
        let wire = DroppingWire([.answered], then: .failed(.networkConnectionLost))
        let engine = try engine(wire)
        try await device.createTask("t", title: "Dropped")
        await engine.sync(manual: false)
        for _ in 0..<5 {
            await sleeper.waitForSleepers(1)
            #expect(sleeper.waiting == 1)
            await fireRetry(engine, wire)
        }
        #expect(sleeper.durations == [1, 2, 4, 8, 16])
        #expect(sleeper.waiting == 0)
        // Only the first run got as far as the upload; each retry asked for the version once.
        #expect(wire.paths == ["health", "sync"] + Array(repeating: "health", count: 5))

        for trigger in [SyncTrigger.periodic, .foreground, .pushHint(cursor: nil)] {
            await engine.trigger(trigger)
            await engine.waitUntilIdle()
            for _ in 0..<1_000 { await Task.yield() }
        }
        #expect(wire.paths.count == 10)
        #expect(sleeper.waiting == 0)
        #expect(try await pending().allSatisfy { $0.status == .pending })

        // The poll still delivers once the connection holds, and the next drop is a first one.
        wire.answer(from: .answered)
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()
        #expect(try await pending().isEmpty)
        wire.answer(from: .failed(.networkConnectionLost))
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations.last == 1)
    }

    @Test("When the network is really gone, the retry fails on the device and nothing is armed until it is back")
    func reallyOffline() async throws {
        let wire = DroppingWire(
            [.answered, .failed(.networkConnectionLost)], then: .failed(.notConnectedToInternet))
        let engine = try engine(wire)
        try await device.createTask("t", title: "Lift")
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)
        await fireRetry(engine, wire)
        #expect(sleeper.durations == [1])
        #expect(sleeper.waiting == 0)
        #expect(engine.currentActivity == SyncActivity(isOffline: true, lastError: .offline))

        wire.answer(from: .answered)
        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()
        #expect(try await pending().isEmpty)
    }

    @Test("The network coming back does not wait for the retry, and replaces it")
    func networkAvailable() async throws {
        let wire = DroppingWire([.answered, .failed(.networkConnectionLost)])
        let engine = try engine(wire)
        try await device.createTask("t", title: "Tunnel")
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)
        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()
        #expect(try await pending().isEmpty)
        #expect(sleeper.waiting == 0)
        #expect(wire.uploads.count == 2)
    }

    @Test(
        "Every other way of being offline still waits for the network",
        arguments: [
            URLError.Code.notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
            .dataNotAllowed,
        ])
    func offline(_ code: URLError.Code) async throws {
        // Also when an earlier request of the engine was dropped.
        let wire = DroppingWire([.answered, .failed(.networkConnectionLost), .failed(code)], then: .answered)
        let engine = try engine(wire)
        try await device.createTask("t", title: "Offline")
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)
        await fireRetry(engine, wire)
        #expect(engine.currentActivity.lastError == .offline)
        #expect(sleeper.waiting == 0)
        #expect(sleeper.durations == [1])
    }

    @Test("A paused transport arms no retry, and a refused token ends the retries")
    func pausedOrSignedOut() async throws {
        let paused = DroppingWire([], then: .paused)
        let first = try engine(paused)
        try await device.createTask("t", title: "Paused")
        #expect(await first.sync(manual: false).outcome == .stopped(.offline))
        for _ in 0..<1_000 { await Task.yield() }
        #expect(sleeper.durations.isEmpty)

        let refused = DroppingWire(
            [.answered, .failed(.networkConnectionLost), .answered],
            then: .status(401, #"{"error":{"code":"unauthorized","message":"no"}}"#))
        let second = try engine(refused)
        await second.sync(manual: false)
        await sleeper.waitForSleepers(1)
        await fireRetry(second, refused)
        #expect(second.currentActivity.lastError?.requiresSignIn == true)
        #expect(sleeper.durations == [1])
        #expect(sleeper.waiting == 0)
        #expect(try await pending().allSatisfy { $0.status != .pending })
    }

    @Test("Closing the account, and a review of blocked changes, keep the retry from sending")
    func stopped() async throws {
        let wire = DroppingWire([.answered, .failed(.networkConnectionLost)])
        let engine = try engine(wire)
        try await device.createTask("t", title: "Other account")
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)

        await engine.setAutomaticRunsHeld(true)
        sleeper.releaseAll()
        for _ in 0..<1_000 { await Task.yield() }
        await engine.waitUntilIdle()
        #expect(wire.paths.count == 2)
        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(try await pending().isEmpty)

        wire.answer(from: .failed(.networkConnectionLost))
        await engine.sync(manual: false)
        await sleeper.waitForSleepers(1)
        #expect(sleeper.waiting == 1)
        let requests = wire.paths.count
        await engine.cancelScheduledRuns()
        for _ in 0..<1_000 { await Task.yield() }
        #expect(sleeper.waiting == 0)
        #expect(wire.paths.count == requests)
    }
}
