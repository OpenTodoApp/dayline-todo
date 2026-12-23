#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

/// Sync leaves an open review of blocked changes alone (issue #81): every exchange withdraws
/// the offer the review stands for, so the 30 s poll alone used to close it. The account
/// session, its scheduler, the sync engine and the encrypted transport are the app's; only
/// the server and the poll's clock are the test's. Synthetic recovery key, no real secret.
@MainActor
@Suite("Automatic sync during a review of blocked changes", .timeLimit(.minutes(2)))
struct BlockedReviewHoldTests {
    private typealias GroupReview = BlockedReviewPresentation<BlockedGroupReview>

    @MainActor
    private struct Opened {
        let session: AccountSession
        let repository: LiveRepository
        let gate: EncryptedSessionTransport
        let store: SQLiteLocalStore

        /// Whether the setting that blocks the upload still waits in the outbox.
        func isQueued() async throws -> Bool {
            try await store.pendingOps(.all, limit: nil).contains { $0.entity == UserPreferences.entity }
        }
    }

    private let fixture = AccountFixture()
    private let wire = ScriptedTransport()
    private let sleeper = ManualSleeper()
    private let recovery = UnlockSecret.recovery(
        "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG")

    /// Every exchange of the encrypted account reads the profile first, also one that sends nothing.
    private var exchanges: Int { wire.requests(to: "/api/v1/me").count }

    private func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    // MARK: - Setup

    /// An unlocked encrypted account in the foreground, paused over what `prepare` queued.
    private func openAccount(
        _ prepare: @MainActor (SQLiteLocalStore, LiveRepository) async throws -> Void
    ) async throws -> Opened {
        let manager = fixture.manager()
        let stored = manager.store(signInResult(access: nil, userID: "u")).account
        wire.on("/api/v1/health", Answer.health())
        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":2}}"#))
        wire.on(
            "/api/v1/encryption/keys",
            Answer.json(
                200,
                """
                {"keys":{"version":2,"kdf":1,"iterations":600000,"salt":"EBESExQVFhcYGRobHB0eHw",
                "wrappedByPassphrase":"jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
                "wrappedByRecovery":"LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw"}}
                """))
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":0,"cursor":10,"serverTime":100,"ops":[]}"#))
        let config = try #require(ServerConfiguration(baseURL: liveServer.url))
        let client = OpenTodoClient(
            server: config, transport: wire, auth: OpenTodoTokenAuth(token: .init(liveToken)),
            environment: testEnvironment)
        let store = try SQLiteLocalStore.inMemory()
        let credentials = fixture.credentials
        var made: EncryptedSessionTransport?
        let repository = try LiveRepository.accountBound(
            store: store, accountID: stored.id.rawValue, client: client, userID: UserID("u"),
            options: LiveRepository.Options(autoSync: false)
        ) { database in
            let gate = try EncryptedSessionTransport(
                account: stored, client: client, credentials: credentials, database: database)
            made = gate
            return gate
        }
        let gate = try #require(made)
        try await prepare(store, repository)
        // Before the session opens, so that its launch run already gets as far as the pause.
        try await #require(gate.unlocking).unlock(recovery)

        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.setSceneActive(true)
        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost, sync: scheduler,
            contentExposure: .restricted,
            openRepository: { _, _, _ in
                var opened = OpenedRepository(
                    repository: repository, sync: .live(repository), close: { await gate.close() })
                opened.encryptedSession = gate
                return opened
            })
        let opened = Opened(session: session, repository: repository, gate: gate, store: store)
        try await settle(opened)
        return opened
    }

    /// Paused over a setting no version of the server has a field for, which is reviewed as a group.
    private func openWithBlockedSetting() async throws -> Opened {
        let opened = try await openAccount { store, _ in
            let edit = LocalOp(
                entity: UserPreferences.entity, field: "future_layout", value: JSONCoding.encode("secret board"))
            try await store.write { tx in
                try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9))
                _ = try tx.enqueue([edit], commandID: nil, now: Date())
            }
        }
        try #require(opened.session.blockedGroupID != nil)
        return opened
    }

    /// Every trigger sent so far has run or was kept back, and the session shows the outcome.
    private func settle(_ opened: Opened) async throws {
        await opened.session.sync.waitUntilTriggersSent()
        await opened.repository.syncEngine.waitUntilIdle()
        try await waitUntil {
            opened.session.blockedGroupID == opened.gate.reviewableGroup?.id
                && opened.session.blockedEditID == opened.gate.reviewableEdit?.id
        }
    }

    /// Fires the poll once and waits for what comes of it.
    private func poll(_ opened: Opened, every interval: Duration) async throws {
        try await waitUntil { sleeper.pending == [interval] }
        sleeper.fire()
        // The poll sleeps again only after it sent its trigger.
        try await waitUntil { sleeper.pending == [interval] }
        try await settle(opened)
    }

    /// The group review as the banner connects it.
    private func source(_ session: AccountSession) -> GroupReview.Source {
        .init(
            offered: { session.blockedGroupID },
            hold: { await session.holdAutomaticSync(reviewing: $0) },
            load: { await session.reviewBlockedGroup($0) },
            discard: { await session.discardBlockedGroup($0) })
    }

    // MARK: - Automatic sync

    @Test("The poll leaves an open review alone, also at the pace of live updates", arguments: [false, true])
    func poll(besideLiveUpdates isLive: Bool) async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        session.sync.setLiveChannelConnected(isLive)
        let interval: Duration = isLive ? .seconds(300) : .seconds(30)
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        #expect(await presentation.open(id, from: source(session)) == nil)
        let review = try #require(presentation.review)
        let before = exchanges
        for _ in 0..<3 { try await poll(opened, every: interval) }

        #expect(exchanges == before)
        #expect(session.blockedGroupID == id)
        #expect(presentation.review?.id == id)
        // The decision made after that wait still counts, and sync goes on by itself.
        #expect(await presentation.discard(review, from: source(session)) == nil)
        #expect(presentation.review == nil && presentation.failure == nil && !presentation.isBusy)
        #expect(try await !opened.isQueued())
        try await settle(opened)
        let after = exchanges
        try await poll(opened, every: interval)
        #expect(exchanges > after)
    }

    @Test("Without a review the poll makes a new offer each time: what the hold prevents")
    func pollWithoutReview() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let id = try #require(opened.session.blockedGroupID)
        let old = try #require(await opened.session.reviewBlockedGroup(id))
        try await poll(opened, every: .seconds(30))
        #expect(opened.session.blockedGroupID != nil && opened.session.blockedGroupID != id)
        #expect(await !opened.session.discardBlockedGroup(old))
        #expect(try await opened.isQueued())
    }

    @Test("A single edit's review is left alone in the same way")
    func pollDuringEditReview() async throws {
        defer { cleanUp() }
        let task = TaskItem(
            id: "t1", title: "Personal task", notes: "Before", createdAt: Date(timeIntervalSince1970: 1))
        let huge = String(repeating: "abcde", count: 11_000)
        let opened = try await openAccount { store, repository in
            try await store.write { tx in
                try tx.setSyncMetadata(Data("[]".utf8), for: "shared_projects")
                try tx.upsertTask(task)
                let fields: [String: JSONValue] = [
                    "project_id": .null, "title": .string(task.title), "description": .string("Before"),
                ]
                for (name, value) in fields {
                    try tx.writeFieldRegister(
                        FieldRegister(
                            entity: .task(task.id), field: name, value: try JSONEncoder().encode(value),
                            ts: 1, device: "remote"))
                }
            }
            try await repository.perform(
                .update(id: .generate(), taskID: task.id, changes: .init(notes: .init(old: "Before", new: huge))))
        }
        let session = opened.session
        let id = try #require(session.blockedEditID)
        let source = BlockedReviewPresentation<BlockedEditReview>.Source(
            offered: { session.blockedEditID },
            hold: { await session.holdAutomaticSync(reviewing: $0) },
            load: { await session.reviewBlockedEdit($0) },
            discard: { await session.discardBlockedEdit($0) })
        let presentation = BlockedReviewPresentation<BlockedEditReview>()
        #expect(await presentation.open(id, from: source) == nil)
        let review = try #require(presentation.review)
        let before = exchanges
        try await poll(opened, every: .seconds(30))
        #expect(exchanges == before)
        #expect(session.blockedEditID == id && presentation.review?.id == id)
        #expect(await presentation.discard(review, from: source) == nil)
        #expect(try await opened.store.task(task.id)?.notes == "Before")
    }

    @Test("Wake-ups, the network, the foreground and the app's own runs wait, then one run follows for all")
    func resumesDeferredWork() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let start = exchanges
        await session.sync.refresh()
        try await settle(opened)
        let oneRun = exchanges - start
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        await presentation.open(id, from: source(session))
        try #require(presentation.review != nil)
        let before = exchanges

        session.sync.liveWakeUp(cursor: nil)
        session.sync.liveWakeUp(cursor: 99)
        session.sync.networkPathChanged(isSatisfied: false)
        session.sync.networkPathChanged(isSatisfied: true)
        session.sync.systemDidWake()
        // Control Center on iPhone, a covered window on the Mac.
        session.sync.setSceneActive(false)
        session.sync.setSceneActive(true)
        await session.sync.refresh(manual: false)
        try await settle(opened)
        #expect(exchanges == before)
        #expect(session.blockedGroupID == id)

        presentation.close()
        try await settle(opened)
        #expect(exchanges == before + oneRun)
        #expect(session.blockedGroupID != nil && session.blockedGroupID != id)
        #expect(try await opened.isQueued(), "Closing discards nothing")
    }

    @Test("Closing the review in one window leaves the other window's alone")
    func twoWindows() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let id = try #require(session.blockedGroupID)
        let (first, second) = (GroupReview(), GroupReview())
        await first.open(id, from: source(session))
        await second.open(id, from: source(session))
        try #require(first.review != nil && second.review != nil)
        let before = exchanges
        session.sync.liveWakeUp(cursor: nil)
        first.close()
        try await settle(opened)
        #expect(exchanges == before)
        #expect(session.blockedGroupID == id && second.review?.id == id)
        second.close()
        try await settle(opened)
        #expect(exchanges > before)
    }

    // MARK: - What still ends a review

    @Test("The user's own sync still withdraws the review, and nothing stays held after it")
    func manualRetry() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        await presentation.open(id, from: source(session))
        let review = try #require(presentation.review)
        await session.sync.refresh()
        try await settle(opened)
        #expect(session.blockedGroupID != nil && session.blockedGroupID != id)
        #expect(await session.reviewBlockedGroup(id) == nil)
        #expect(await !session.discardBlockedGroup(review))
        #expect(try await opened.isQueued())
        presentation.offerChanged(to: session.blockedGroupID)
        #expect(presentation.review == nil)

        let before = exchanges
        session.sync.liveWakeUp(cursor: nil)
        try await settle(opened)
        #expect(exchanges > before)
    }

    @Test("A lock ends every hold, also of a window that has not noticed")
    func lock() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        await presentation.open(id, from: source(session))
        let review = try #require(presentation.review)
        try await #require(opened.gate.unlocking).lock()
        #expect(await !session.discardBlockedGroup(review))
        await session.sync.refresh()
        try await settle(opened)
        #expect(session.encryptedSessionStatus == .locked)
        #expect(session.blockedGroupID == nil)

        let before = exchanges
        session.sync.liveWakeUp(cursor: nil)
        try await settle(opened)
        #expect(exchanges > before)
        #expect(await session.holdAutomaticSync(reviewing: id) == nil)
        #expect(try await opened.isQueued())
        presentation.offerChanged(to: session.blockedGroupID)
        #expect(presentation.review == nil)
    }

    @Test("Signing out during a review ends it, and the closed account does not catch up")
    func signOut() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        await presentation.open(id, from: source(session))
        let review = try #require(presentation.review)
        session.sync.liveWakeUp(cursor: nil)
        try await settle(opened)
        let before = exchanges
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
        #expect(session.blockedGroupID == nil)
        #expect(await session.holdAutomaticSync(reviewing: id) == nil)
        #expect(await !session.discardBlockedGroup(review))
        presentation.offerChanged(to: nil)
        #expect(presentation.review == nil)
        try await waitUntil { !session.isInTransition }
        await session.sync.waitUntilTriggersSent()
        await opened.repository.syncEngine.waitUntilIdle()
        #expect(exchanges == before)
    }

    // MARK: - Failures

    @Test("Discarding a review that was replaced just before is refused and says so until the user goes on")
    func staleDiscard() async throws {
        defer { cleanUp() }
        let opened = try await openWithBlockedSetting()
        let session = opened.session
        let id = try #require(session.blockedGroupID)
        let presentation = GroupReview()
        await presentation.open(id, from: source(session))
        let review = try #require(presentation.review)
        // Try Again in another window, while the user confirms here.
        await session.sync.refresh()
        try await settle(opened)
        #expect(await presentation.discard(review, from: source(session)) == .discard)
        #expect(presentation.failure == .discard)
        #expect(presentation.review == nil && !presentation.isBusy)
        #expect(try await opened.isQueued())
        // The view hears of the new offer, now or with the next run.
        presentation.offerChanged(to: session.blockedGroupID)
        #expect(presentation.failure == .discard)

        let next = try #require(session.blockedGroupID)
        #expect(await presentation.open(next, from: source(session)) == nil)
        #expect(presentation.failure == nil)
        let fresh = try #require(presentation.review)
        #expect(await presentation.discard(fresh, from: source(session)) == nil)
        #expect(try await !opened.isQueued())
    }

    @Test("A review that can't be loaded holds nothing and says so until something else is offered")
    func failedLoad() async throws {
        let log = TargetLog()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let id = UUID()
        let presentation = BlockedReviewPresentation<String>()
        let source = BlockedReviewPresentation<String>.Source(
            offered: { id }, hold: { _ in await scheduler.hold() }, load: { _ in nil }, discard: { _ in true })
        #expect(await presentation.open(id, from: source) == .load)
        #expect(presentation.failure == .load && presentation.review == nil && !presentation.isBusy)
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false])
        presentation.offerChanged(to: nil)
        #expect(presentation.failure == .load)
        presentation.offerChanged(to: UUID())
        #expect(presentation.failure == nil)

        await presentation.open(id, from: source)
        presentation.clearFailure()
        #expect(presentation.failure == nil, "Try Again")
    }

    @Test("An answer that comes after the review was closed opens nothing and holds nothing")
    func lateAnswer() async throws {
        let log = TargetLog()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let id = UUID()
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let presentation = BlockedReviewPresentation<String>()
        let source = BlockedReviewPresentation<String>.Source(
            offered: { id }, hold: { _ in await scheduler.hold() },
            load: { _ in
                for await _ in gate {}
                return "review"
            }, discard: { _ in true })
        let opening = Task { await presentation.open(id, from: source) }
        try await waitUntil { log.holds == [true] }
        // The app went to the background.
        presentation.close()
        open.finish()
        #expect(await opening.value == nil)
        #expect(presentation.review == nil && !presentation.isBusy)
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false])
    }

    @Test("Sync stays held until the discard is through, although its review has closed")
    func heldDuringDiscard() async throws {
        let log = TargetLog()
        let scheduler = SyncScheduler(clock: sleeper.clock)
        scheduler.attach(log.target)
        let id = UUID()
        let presentation = BlockedReviewPresentation<String>()
        let source = BlockedReviewPresentation<String>.Source(
            offered: { id }, hold: { _ in await scheduler.hold() }, load: { _ in "review" },
            discard: { _ in
                // The sheet reports that it closed, and its window may go away.
                presentation.close()
                await scheduler.waitUntilTriggersSent()
                return presentation.review == nil && log.holds == [true]
            })
        await presentation.open(id, from: source)
        let review = try #require(presentation.review)
        #expect(await presentation.discard(review, from: source) == nil)
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false])
    }
}
#endif
