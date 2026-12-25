import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A proxy between the engine and the fake server: every answer passes `rewrite`, with
/// the number of the exchange (from 0) and its request.
final class RewritingTransport: SyncTransport {
    let server: FakeSyncServer
    private let rewrite: @Sendable (Int, SyncRequest, SyncResponse) -> SyncResponse
    private let count = Mutex(0)

    init(_ server: FakeSyncServer, rewrite: @escaping @Sendable (Int, SyncRequest, SyncResponse) -> SyncResponse) {
        self.server = server
        self.rewrite = rewrite
    }

    /// Requests answered so far.
    var exchanges: Int { count.withLock { $0 } }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        let answer = try await server.exchange(request)
        let index = count.withLock { count in
            defer { count += 1 }
            return count
        }
        return rewrite(index, request, answer)
    }
}

/// A transport that runs `before` ahead of each request (with its number, from 0); what
/// `before` throws is the transport's failure, so the request never reaches the server.
final class HookedTransport: SyncTransport {
    let server: FakeSyncServer
    private let before: @Sendable (Int) async throws -> Void
    private let count = Mutex(0)

    init(_ server: FakeSyncServer, before: @escaping @Sendable (Int) async throws -> Void) {
        self.server = server
        self.before = before
    }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        let index = count.withLock { count in
            defer { count += 1 }
            return count
        }
        try await before(index)
        return try await server.exchange(request)
    }
}

/// How a run ends (audit R2): ``SyncRunReport/Outcome/completed`` only when the server has
/// nothing more and nothing waits to be sent; ``SyncRunReport/Outcome/yielded`` when the
/// run's requests are used up while it moves forward; ``SyncRunReport/Outcome/stalled``
/// when the server's answers stop moving it. Synthetic data, no sleeping: every wait is a
/// ``ManualSleeper`` the test releases.
@Suite("SyncEngine: a run ends complete, yielded or stalled (audit R2)", .timeLimit(.minutes(2)))
struct SyncRunProgressTests {
    private func configuration(cap: Int, automatic: Bool = false, continuations: Int = 3) -> SyncEngineConfiguration {
        var configuration = SyncEngineConfiguration.tests
        configuration.maximumExchangesPerRun = cap
        configuration.automaticSync = automatic
        configuration.maximumContinuations = continuations
        return configuration
    }

    private func remoteTasks(_ server: FakeSyncServer, count: Int, pageSize: Int) {
        server.update { $0.pageSize = pageSize }
        for index in 0..<count {
            server.write("task", "remote-\(index)", "title", .string("Item \(index)"), ts: Int64(10 + index))
        }
    }

    private func duplicates(_ server: FakeSyncServer) -> Int {
        server.state.withLock { $0.duplicates }
    }

    // MARK: - A repeated answer

    private struct CachedAnswer: SyncTransport {
        let response: SyncResponse
        func exchange(_ request: SyncRequest) async throws -> SyncResponse { response }
    }

    @Test("A cached pull answer cannot acknowledge an unseen push or advance its checkpoint")
    func staleAnswerToPush() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        remoteTasks(server, count: 1, pageSize: 1)
        let request = SyncRequest(device: "other", cursor: 0, ops: [])
        let cached = try await server.exchange(request)
        let count = try await device.createTask("local", title: "Not yet delivered")
        let ids = try await device.store.pendingOps(.sendable, limit: nil).map(\.id)
        let engine = device.engine(CachedAnswer(response: cached), configuration: configuration(cap: 2))

        let report = await engine.sync()

        #expect(report.outcome == .stopped(.contract()))
        #expect(report.opsAcknowledged == 0)
        #expect(try await device.store.syncCheckpoint().cursor == 0)
        #expect(try await device.store.pendingOps(.sendable, limit: nil).map(\.id) == ids)
        let retry = await device.engine(server, configuration: configuration(cap: 2)).sync()
        #expect(retry.outcome == .completed)
        #expect(server.applied == count)
        #expect(duplicates(server) == 0)
    }

    @Test("An invalid batch cannot use a foreign or repeated refusal, negative counts, or overflowing counts")
    func malformedBatch() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let count = try await device.createTask("local", title: "Keep")
        let plan = try await device.store.write { tx in
            try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: 4_000_000, timeZone: .gmt, now: device.clock.now)
        }
        let first = try #require(plan.sent.first)
        server.update { state in state.refuse = { $0.id == first.id.rawValue ? "forbidden" : nil } }
        var response = try await server.exchange(plan.request)
        #expect(plan.accountsForBatch(response))
        let rejection = try #require(response.rejected.first)
        response.rejected[0].id = "foreign"
        #expect(!plan.accountsForBatch(response))
        response.rejected = [rejection, rejection]
        response.applied = count - 2
        #expect(!plan.accountsForBatch(response))
        response.rejected = []
        response.applied = -1
        response.duplicates = count + 1
        #expect(!plan.accountsForBatch(response))
        response.applied = Int.max
        response.duplicates = Int.max
        #expect(!plan.accountsForBatch(response))
    }

    @Test("A series action waits for the remaining pages without issuing extra manual requests")
    func occurrenceWaits() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, configuration: configuration(cap: 2, automatic: true))
        #expect(try await engine.syncForOccurrence() == .completed)
        #expect(server.requests.map(\.cursor) == [0, 1, 2, 3, 4])
    }

    @Test("Exhausting the automatic page budget for a series action does not report offline or retry forever")
    func occurrenceDeadline() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, configuration: configuration(cap: 2, automatic: true, continuations: 1))
        await #expect(throws: AppError.timeout()) { try await engine.syncForOccurrence() }
        #expect(server.requests.map(\.cursor) == [0, 1, 2, 3])
    }

    @Test("Changes whose answer was lost before a series action go out again with one new run")
    func occurrenceAfterLostAnswer() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let count = try await device.createTask("t", title: "Local")
        server.update { $0.faults = [.lostResponse] }

        #expect(try await device.engine(server).syncForOccurrence() == .completed)

        let sent = server.requests.map { $0.ops.map(\.id) }
        #expect(sent.count == 2 && sent.first == sent.last)
        #expect(server.applied == count)
        #expect(duplicates(server) == count)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test(
        "Only one new run follows, and none before the server's Retry-After or while offline",
        arguments: [
            (AppError.timeout(), 2), (.server(statusCode: 503), 2), (.tunnelUnavailable(), 2),
            (.rateLimited(retryAfter: 30), 1), (.offline, 1),
        ] as [(AppError, Int)])
    func occurrenceWithoutAnswer(error: AppError, runs: Int) async throws {
        let device = Device("opentodo-apple:device-a")
        let count = try await device.createTask("t", title: "Local")
        let requests = Mutex(0)
        let transport = HookedTransport(FakeSyncServer()) { _ in
            requests.withLock { $0 += 1 }
            throw error
        }

        #expect(try await device.engine(transport).syncForOccurrence() == .stopped(error))

        #expect(requests.withLock { $0 } == runs)
        #expect(try await device.store.pendingOps(.sendable, limit: nil).count == count)
    }

    @Test("A page a proxy repeats stops the run as stalled after one repeat, not at the allowance")
    func repeatedPage() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 2)
        let cached = Mutex<SyncResponse?>(nil)
        let proxy = RewritingTransport(server) { _, _, answer in
            cached.withLock { cached in
                if cached == nil { cached = answer }
                return cached ?? answer
            }
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(proxy, configuration: configuration(cap: 1_000))

        let report = await engine.sync()

        #expect(report.outcome == .stalled)
        #expect(report.exchanges == 3, "the first page, then the same page twice")
        #expect(try await device.store.syncCheckpoint().cursor == 2, "the first page is kept")
        #expect(engine.currentActivity.lastError == .contract())
        #expect(engine.currentActivity.isSyncing == false)
    }

    @Test("A stalled run arms no retry; the next trigger runs again and stops as quickly")
    func stalledRunIsNotRetriedByTimer() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 2)
        let cached = Mutex<SyncResponse?>(nil)
        let proxy = RewritingTransport(server) { _, _, answer in
            cached.withLock { cached in
                if cached == nil { cached = answer }
                return cached ?? answer
            }
        }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(
            proxy, configuration: configuration(cap: 1_000, automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        #expect(proxy.exchanges == 3)
        #expect(sleeper.waiting == 0, "no timer retries a stalled run")

        await engine.trigger(.periodic)
        await engine.waitUntilIdle()
        #expect(proxy.exchanges == 5, "the same page twice more, then stopped again")
        #expect(sleeper.waiting == 0)
    }

    @Test("A repeat that starts at the end of a run's allowance yields once; its continuation stalls")
    func repeatAtTheEndOfTheAllowance() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 5, pageSize: 2)
        let cached = Mutex<SyncResponse?>(nil)
        let proxy = RewritingTransport(server) { _, _, answer in
            cached.withLock { cached in
                if cached == nil { cached = answer }
                return cached ?? answer
            }
        }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(
            proxy, configuration: configuration(cap: 2, automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        let first = await engine.sync()
        await engine.waitUntilIdle()

        #expect(first.outcome == .yielded, "one exchange without progress is not yet a stall")
        #expect(proxy.exchanges == 4, "the continuation stopped after two repeats")
        #expect(engine.currentActivity.lastError == .contract())
        #expect(sleeper.waiting == 0)
    }

    @Test("A local change made during an exchange that sent nothing is sent in the same run, not taken for a stall")
    func changeDuringIdleExchange() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        let transport = HookedTransport(server) { index in
            if index == 0 { try await device.createTask("typed", title: "Typed meanwhile") }
        }

        let report = await device.engine(transport).sync()

        #expect(report.outcome == .completed)
        #expect(report.exchanges == 2)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("task", "typed")["title"] == .string("Typed meanwhile"))
    }

    // MARK: - The allowance of a run

    @Test("A large pull capped at two exchanges yields, keeps its place and finishes after a restart")
    func cappedPullYields() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 10, pageSize: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server, configuration: configuration(cap: 2))

        let first = await engine.sync()

        #expect(first.outcome == .yielded)
        #expect(first.exchanges == 2)
        #expect(try await device.store.syncCheckpoint().cursor == 6)
        #expect(engine.currentActivity == SyncActivity(), "not an error, and nothing runs on its own in tests")

        // The app is quit and started again.
        let second = await device.engine(server, configuration: configuration(cap: 2)).sync()

        #expect(second.outcome == .completed)
        #expect(server.requests.map(\.cursor) == [0, 3, 6, 9])
        #expect(try await device.taskValues().count == 10)
    }

    @Test("A capped push yields; after a restart every op arrives once and a refused op is never sent again")
    func cappedPushConvergesAfterRestart() async throws {
        let server = FakeSyncServer()
        server.update { state in
            state.refuse = { $0.entityId == "t1" && $0.field == "title" ? "forbidden" : nil }
        }
        let device = Device("opentodo-apple:device-a")
        var created = 0
        for index in 0..<3 { created += try await device.createTask("t\(index)", title: "Task \(index)") }
        let queued = try await device.store.pendingOps(.all, limit: nil)
        let refused = try #require(queued.first { $0.entity == .task("t1") && $0.field == "title" })
        var capped = configuration(cap: 2)
        capped.opsPerRequest = created / 3

        let first = await device.engine(server, configuration: capped).sync()

        #expect(first.outcome == .yielded)
        #expect(first.refused.map(\.reason) == ["forbidden"])
        #expect(try await device.store.pendingOps(.sendable, limit: nil).count == created / 3)

        let second = await device.engine(server, configuration: capped).sync()

        #expect(second.outcome == .completed)
        #expect(second.refused.isEmpty)
        #expect(server.applied == created - 1)
        #expect(duplicates(server) == 0, "no op was sent twice")
        let carrying = server.requests.filter { request in request.ops.contains { $0.id == refused.id.rawValue } }
        #expect(carrying.count == 1, "the refused op went out once")
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(left.map(\.id) == [refused.id])
        #expect(left.first?.status == .rejected(reason: "forbidden"))
    }

    @Test("With automatic sync a yielded run is continued, at most the configured number of times in a row")
    func boundedContinuation() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 10, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(
            server, configuration: configuration(cap: 2, automatic: true, continuations: 2),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        await engine.trigger(.launch)
        await engine.waitUntilIdle()

        #expect(server.requests.count == 6, "one run and two continuations of two exchanges each")
        #expect(try await device.store.syncCheckpoint().cursor == 6)
        #expect(sleeper.waiting == 0, "no timer is armed")
        #expect(engine.currentActivity == SyncActivity())

        // The next trigger goes on, with continuations of its own.
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()

        #expect(server.requests.count == 10)
        #expect(server.requests.map(\.cursor) == Array(0..<10).map(Int64.init))
        #expect(try await device.taskValues().count == 10)
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test("cancelScheduledRuns stops the continuation of a yielded run")
    func cancelStopsContinuation() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 10, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let slot = Mutex<SyncEngine?>(nil)
        let transport = HookedTransport(server) { index in
            // Sign-out or the end of background time while the second exchange is out.
            if index == 1 { await slot.withLock { $0 }?.cancelScheduledRuns() }
        }
        let sleeper = ManualSleeper()
        let engine = device.engine(
            transport, configuration: configuration(cap: 2, automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
        slot.withLock { $0 = engine }

        let report = await engine.sync()
        await engine.waitUntilIdle()

        #expect(report.outcome == .yielded)
        #expect(server.requests.count == 2, "the running exchange finished, nothing followed")
        #expect(engine.currentActivity.isSyncing == false)
        #expect(sleeper.waiting == 0)

        // The next trigger is new work: it runs and is continued again.
        await engine.trigger(.foreground)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 10)
    }

    // MARK: - Catch-up pages

    @Test("Catch-up pages at the same cursor move the run while backfillSeq is new; capped, they go on after a restart")
    func catchUpPages() async throws {
        let server = FakeSyncServer()
        server.write("task", "replayed", "title", .string("Replayed"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        let replay = try #require(
            server.backup().log.first.flatMap { entry -> SyncOp? in
                if case let .op(op) = entry { return op }
                return nil
            })
        // A new member's catch-up: three pages at the stored cursor, then the end.
        let pages: [Int64] = [5, 9, 12]
        let proxy = RewritingTransport(server) { _, request, answer in
            let acknowledged = request.backfillAck ?? 0
            guard let next = pages.first(where: { $0 > acknowledged }) else { return answer }
            var page = answer
            page.cursor = request.cursor
            page.ops = [replay]
            page.backfillSeq = next
            page.hasMore = next != pages.last
            return page
        }

        let first = await device.engine(proxy, configuration: configuration(cap: 2)).sync()
        #expect(first.outcome == .yielded)
        let second = await device.engine(proxy, configuration: configuration(cap: 2)).sync()

        #expect(second.outcome == .completed)
        #expect(server.requests.dropFirst().map(\.backfillAck) == [0, 5, 9])
        #expect(server.requests.dropFirst().map(\.cursor).allSatisfy { $0 == server.latestSeq })
        let acknowledged = try await device.store.write { tx in try SyncMetadata.read(tx).backfillAck }
        #expect(acknowledged == 12)
    }

    @Test(
        "A catch-up page the server repeats after it was acknowledged, or two pages in turn, stop the run",
        arguments: [[Int64(5)], [5, 9]])
    func repeatedCatchUpPage(sequence: [Int64]) async throws {
        let server = FakeSyncServer()
        server.write("task", "replayed", "title", .string("Replayed"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        let replay = try #require(
            server.backup().log.first.flatMap { entry -> SyncOp? in
                if case let .op(op) = entry { return op }
                return nil
            })
        let proxy = RewritingTransport(server) { index, request, answer in
            var page = answer
            page.cursor = request.cursor
            page.ops = [replay]
            page.backfillSeq = sequence[index % sequence.count]
            page.hasMore = true
            return page
        }

        let report = await device.engine(proxy, configuration: configuration(cap: 1_000)).sync()

        #expect(report.outcome == .stalled)
        #expect(report.exchanges == sequence.count + 2, "each page once, then two repeats")
    }

    // MARK: - Server generation

    @Test("A restore in the middle of paging re-emits the registers once and the run completes")
    func restoreWhilePaging() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 2)
        let backup = server.backup()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Mine")
        let proxy = RewritingTransport(server) { index, _, answer in
            if index == 0 { server.restore(backup, generation: "generation-2") }
            return answer
        }

        let report = await device.engine(proxy, configuration: configuration(cap: 1_000)).sync()

        #expect(report.outcome == .completed)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.registerValues() == serverRegisterValues(server))
        #expect(server.values("task", "t")["title"] == .string("Mine"))
    }

    @Test("A generation that changes back and forth re-emits the registers once per run, then stops as stalled")
    func alternatingGeneration() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Before")
        await device.engine(server).sync()
        let registers = try await device.registerValues().count
        #expect(registers > 0)
        let proxy = RewritingTransport(server) { index, _, answer in
            var page = answer
            page.generation = index.isMultiple(of: 2) ? "generation-2" : "generation-1"
            return page
        }

        let report = await device.engine(proxy, configuration: configuration(cap: 50)).sync()

        #expect(report.outcome == .stalled)
        #expect(proxy.exchanges == 2)
        let resent = server.requests.dropFirst().flatMap(\.ops)
        #expect(resent.count == registers, "the registers went out once")
        let queued = try await device.store.pendingOps(.all, limit: nil)
        #expect(queued.count == registers, "the unanswered re-emission stays queued with its IDs")
        #expect(Set(queued.map(\.id.rawValue)) == Set(resent.map(\.id)))
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
    }

    // MARK: - Failures and their remedies

    @Test(
        "Access login, an expired Access login, an expired token and a certificate stop the run, each with its own remedy",
        arguments: [
            (AppError.accessGate, true), (.accessExpired, true), (.expired, true), (.unauthorized, true),
            (.certificate, false),
        ])
    func failureTaxonomy(error: AppError, needsSignIn: Bool) async throws {
        let server = FakeSyncServer()
        server.update { $0.pageSize = 1 }
        server.write("task", "remote-0", "title", .string("First page"), ts: 10)
        server.write("task", "remote-1", "title", .string("Second page"), ts: 11)
        // The first page arrives; the second request meets the failure.
        let transport = HookedTransport(server) { index in
            if index == 1 { throw error }
        }
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Kept")
        let sleeper = ManualSleeper()
        let engine = device.engine(
            transport, configuration: configuration(cap: 1_000, automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))

        let report = await engine.sync()

        #expect(report.outcome == .stopped(error))
        #expect(engine.currentActivity.lastError == error)
        #expect(engine.currentActivity.lastError?.requiresSignIn == needsSignIn)
        #expect(engine.currentActivity.isOffline == false)
        #expect(sleeper.waiting == 0, "no timer: a sign-in, or the next trigger for a certificate")
        #expect(try await device.store.syncCheckpoint().cursor == 1, "the first page is kept")
        #expect(server.applied == created, "the ops went with the first request")
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)

        // Once the cause is gone, the next run goes on from the stored cursor.
        await engine.trigger(.foreground)
        await engine.waitUntilIdle()
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        // The failed request never reached the server; the first page is not pulled again.
        #expect(server.requests.map(\.cursor) == [0, 1, 2])
        #expect(try await device.taskValues().count == 3)
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test(
        "A failure before any answer keeps the ops: held for a sign-in, pending for a certificate; sent once later",
        arguments: [
            (AppError.accessGate, true), (.accessExpired, true), (.expired, true), (.certificate, false),
        ])
    func failureKeepsOps(error: AppError, held: Bool) async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.failure(error)] }
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Kept")
        let ids = try await device.store.pendingOps(.all, limit: nil).map(\.id)
        let engine = device.engine(server)

        let report = await engine.sync()

        #expect(report.outcome == .stopped(error))
        let kept = try await device.store.pendingOps(.all, limit: nil)
        #expect(kept.map(\.id) == ids)
        #expect(kept.allSatisfy { $0.status == (held ? .failed(error) : .pending) })

        // Signed in again (or the certificate fixed), after the wait for held ops.
        device.clock.advance(by: SyncEngineConfiguration.tests.heldRetryDelay)
        let next = await engine.sync()

        #expect(next.outcome == .completed)
        #expect(server.applied == created)
        #expect(duplicates(server) == 0)
        #expect(server.requests.flatMap(\.ops).map(\.id) == ids.map(\.rawValue), "the same IDs, sent once")
    }

    // MARK: - Retry-After across a restart

    @Test("An incomplete manual pull does not release automatic runs before Retry-After, even after restart")
    func earlyManualYield() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 4, pageSize: 1)
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(
            server, configuration: configuration(cap: 2, automatic: true),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
        #expect(await engine.sync().outcome == .stopped(.rateLimited(retryAfter: 120)))
        #expect(await engine.sync().outcome == .yielded)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
        await engine.cancelScheduledRuns()

        let restarted = device.engine(server, configuration: configuration(cap: 2))
        #expect(await restarted.sync(manual: false).outcome == .skipped)
        device.clock.advance(by: 120)
        #expect(await restarted.sync(manual: false).outcome == .completed)
        #expect(server.requests.map(\.cursor) == [0, 1, 2, 3])
    }

    @Test("A 429 on the continuation of a yielded run holds the launch after a restart; the rest then converges")
    func retryAfterAcrossRestartAfterYield() async throws {
        let server = FakeSyncServer()
        remoteTasks(server, count: 6, pageSize: 1)
        let device = Device("opentodo-apple:device-a")
        let created = try await device.createTask("t", title: "Mine")
        let throttled = HookedTransport(server) { index in
            if index == 2 { throw AppError.rateLimited(retryAfter: 120) }
        }
        let before = ManualSleeper()
        let engine = device.engine(
            throttled, configuration: configuration(cap: 2, automatic: true),
            clock: device.clock.engineClock(sleep: { try await before.sleep($0) }))

        await engine.trigger(.launch)
        await engine.waitUntilIdle()
        await before.waitForSleepers(1)
        #expect(server.requests.count == 2, "the first run yielded, its continuation was refused")
        #expect(engine.currentActivity.lastError == .rateLimited(retryAfter: 120))
        #expect(before.durations == [120])
        // The app is quit 30 s later and started again.
        await engine.cancelScheduledRuns()
        device.clock.advance(by: 30)

        let after = ManualSleeper()
        let restarted = device.engine(
            server, configuration: configuration(cap: 2, automatic: true),
            clock: device.clock.engineClock(sleep: { try await after.sleep($0) }))
        await restarted.trigger(.launch)
        await restarted.waitUntilIdle()
        await after.waitForSleepers(1)
        #expect(server.requests.count == 2, "nothing reaches the server before Retry-After")
        #expect(after.durations == [90])

        device.clock.advance(by: 90)
        after.releaseAll()
        for _ in 0..<1_000 where server.requests.count == 2 { await Task.yield() }
        await restarted.waitUntilIdle()

        #expect(try await device.taskValues().count == 7)
        #expect(try await device.store.syncCheckpoint().cursor == server.latestSeq)
        #expect(server.applied == created)
        #expect(duplicates(server) == 0)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(restarted.currentActivity == SyncActivity())
    }
}
