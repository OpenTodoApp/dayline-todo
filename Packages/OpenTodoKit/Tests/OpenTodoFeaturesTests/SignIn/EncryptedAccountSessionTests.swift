#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

/// The Debug integration of encrypted accounts (issue #81): the session transport on the
/// account's own database. Synthetic key record and recovery key from the transport tests;
/// no real secret.
@Suite("Encrypted account session")
struct EncryptedAccountSessionTests {
    private let owner = AccountID(rawValue: "home")
    private let recovery = UnlockSecret.recovery(
        "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG")
    private let recoveryText = "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"
    static let encrypted = #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":2}}"#
    static let ordinary = #"{"user":{"id":"u"},"encryption":{"enabled":false}}"#
    private let wire = ScriptedTransport()
    private let credentials = InMemoryCredentialStore()

    private var client: OpenTodoClient {
        get throws {
            let config = try #require(ServerConfiguration(baseURL: liveServer.url))
            return OpenTodoClient(
                server: config, transport: wire, auth: OpenTodoTokenAuth(token: .init(liveToken)),
                environment: testEnvironment)
        }
    }

    private func account(userID: String? = "u") -> StoredAccount {
        StoredAccount(
            id: owner, account: SignedInAccount(server: liveServer, connectionMode: .tunnelOnly, userID: userID),
            signedInAt: Date())
    }

    @Test("The Debug opener keeps a separate local key across close and protects pending edits on disk")
    @MainActor
    func sealedReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("store.sqlite")
        func open() throws -> OpenedRepository {
            try OpenedRepository.encrypted(
                databaseAt: url, account: account(), client: client, credentials: credentials,
                prompt: SharedDisclosurePrompt())
        }
        let first = try open()
        let title = "Synthetic unsent edit " + UUID().uuidString
        let task = TaskItem(id: .generate(), title: title, createdAt: Date())
        _ = try await first.repository.perform(.create(id: .generate(), task: task))
        await first.close?()
        #expect(try credentials.credential(.contentKey, for: owner) == nil)
        #expect(try credentials.credential(.databaseKey, for: owner) != nil)
        #expect(try Data(contentsOf: url).range(of: Data(title.utf8)) == nil)
        let second = try open()
        var iterator = second.repository.task(task.id).makeAsyncIterator()
        let result = await iterator.next()
        #expect(result??.title == title)
        await second.close?()
        try credentials.removeAll(for: owner)
        let saved = try Data(contentsOf: url)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try open() }
        #expect(try Data(contentsOf: url) == saved)
        #expect(try credentials.credential(.databaseKey, for: owner) == nil)
    }

    @Test("The account opener requires both opt-ins, the selected file and the bound user")
    @MainActor
    func legacySelection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = directory.appendingPathComponent(owner.rawValue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = folder.appendingPathComponent("store.sqlite")
        let title = "Synthetic offline edit " + UUID().uuidString
        let task = TaskItem(id: .generate(), title: title, createdAt: Date())
        func seed() async throws {
            let queue = try DatabaseQueue(path: url.path)
            let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
            try await store.write { tx in
                try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
                try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
            }
            let (repository, _) = try openSession(store)
            _ = try await repository.perform(.create(id: .generate(), task: task))
            try queue.close()
        }
        try await seed()
        let bytes = try Data(contentsOf: url)
        let digest = CryptoKit.SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let enabled = EncryptedSessionOptIn.argument
        let flag = "--seal-legacy-test-database=home:" + digest
        func open(_ args: [String], user: String? = "u") throws -> OpenedRepository {
            try OpenedRepository.encrypted(
                databaseAt: url, account: account(userID: user), client: client, credentials: credentials,
                prompt: SharedDisclosurePrompt(), arguments: args)
        }
        for args in [
            [enabled], [flag], [enabled, flag, flag], [enabled, flag + "a"],
            [enabled, "--seal-legacy-test-database=other:" + digest],
        ] {
            #expect(throws: (any Error).self) { try open(args) }
        }
        #expect(throws: (any Error).self) { try open([enabled, flag], user: nil) }
        #expect(throws: (any Error).self) { try open([enabled, flag], user: "other") }
        #expect(try credentials.credential(.databaseKey, for: owner) == nil)
        #expect(try Data(contentsOf: url) == bytes)
        let converted = try open([enabled, flag])
        await converted.close?()
        #expect(try Data(contentsOf: url).range(of: Data(title.utf8)) == nil)
        let reopened = try open([enabled])
        var iterator = reopened.repository.task(task.id).makeAsyncIterator()
        let result = await iterator.next()
        #expect(result??.title == title)
        await reopened.close?()
    }

    /// The account's repository and session transport on `store`, as the Debug opener makes them.
    private func openSession(
        _ store: any LocalStore, userID: String? = "u", profile: String = Self.encrypted,
        stored: StoredAccount? = nil
    ) throws -> (LiveRepository, EncryptedSessionTransport) {
        wire.on("/api/v1/health", Answer.health())
        wire.on("/api/v1/me", Answer.json(200, profile))
        wire.on(
            "/api/v1/encryption/keys",
            Answer.json(
                200,
                """
                {"keys":{"version":2,"kdf":1,"iterations":600000,"salt":"EBESExQVFhcYGRobHB0eHw",
                "wrappedByPassphrase":"jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
                "wrappedByRecovery":"LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw"}}
                """))
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":0,"cursor":5,"serverTime":100,"ops":[]}"#))
        let client = try self.client
        let account = stored ?? self.account(userID: userID)
        var made: EncryptedSessionTransport?
        let repository = try LiveRepository.accountBound(
            store: store, accountID: account.id.rawValue, client: client,
            userID: userID.map { UserID($0) }, options: LiveRepository.Options(autoSync: false)
        ) { database in
            let gate = try EncryptedSessionTransport(
                account: account, client: client, credentials: credentials, database: database)
            made = gate
            return gate
        }
        return (repository, try #require(made))
    }

    private func recordedUser(_ store: any LocalStore) async throws -> String? {
        try await store.read { tx in
            try tx.syncMetadata("account_user_id").map { String(decoding: $0, as: UTF8.self) }
        }
    }

    /// A store with one planned private title change, as the sync planner leaves it.
    private func plannedStore(user: String? = "u", at url: URL? = nil) async throws -> (SQLiteLocalStore, SyncRequest) {
        let op = SyncOp(
            id: "op-title", entity: "task", entityId: "t1", field: "title",
            value: .string("Private dentist visit"), ts: 1, device: "d")
        let request = SyncRequest(device: "d", cursor: 9, ops: [op])
        let store = try url.map { try SQLiteLocalStore(fileURL: $0) } ?? SQLiteLocalStore.inMemory()
        try await store.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9))
            if let user { try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id") }
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "project_id", value: try JSONEncoder().encode(JSONValue.null), ts: 1,
                    device: "d"))
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: OpID(op.id), entity: .task("t1"), field: op.field, value: try JSONEncoder().encode(op.value),
                    ts: op.ts, device: op.device, createdAt: Date()))
            try tx.markOpsSent([OpID(op.id)])
        }
        return (store, request)
    }

    // MARK: - Bootstrap and initial sync

    @Test("A locked encrypted account sends, pulls and writes nothing; the first sync after unlock binds and pulls")
    func bootstrap() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let (repository, gate) = try openSession(store)
        #expect(gate.currentStatus == .verifying)

        let locked = await repository.syncEngine.sync()
        #expect(locked.outcome == .credentialsUnavailable)
        #expect(gate.currentStatus == .locked)
        #expect(wire.requests(to: "/api/v1/me").count == 1)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await recordedUser(store) == nil, "Nothing is written before the account is unlocked")
        #expect(try await store.syncCheckpoint().cursor == 0)

        let unlocking = try #require(gate.unlocking)
        try await unlocking.unlock(recovery)
        await gate.unlockSaved()
        #expect(gate.currentStatus == .verifying)

        let first = await repository.syncEngine.sync()
        #expect(first.outcome == .completed)
        #expect(gate.currentStatus == .unlocked)
        #expect(wire.requests(to: "/api/v1/me").count == 3, "The locked run, the unlock and this run")
        #expect(wire.requests(to: "/api/v1/sync").count == 1)
        #expect(try await recordedUser(store) == "u")
        #expect(try await store.syncCheckpoint().cursor == 5)
    }

    @Test("A database bound to another user is never rebound and never syncs")
    func identityConflict() async throws {
        let (store, request) = try await plannedStore(user: "someone-else")
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.identityConflict)) {
            _ = try await gate.exchange(request)
        }
        #expect(try await recordedUser(store) == "someone-else")
        #expect(gate.currentStatus == .blocked(.identityConflict))
        // Sticky: the same session never tries again.
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.identityConflict)) {
            _ = try await gate.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
    }

    @Test("Subsequent syncs keep the session's transport and send ciphertext only")
    func sameTransport() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        let unlocking = try #require(gate.unlocking)
        try await unlocking.unlock(recovery)
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":1,"cursor":10,"serverTime":100,"ops":[]}"#))
        for _ in 0..<2 { _ = try await gate.exchange(request) }
        #expect(gate.unlocking === unlocking)
        let sent = wire.requests(to: "/api/v1/sync")
        #expect(sent.count == 2)
        for body in sent.compactMap(\.body).map({ String(decoding: $0, as: UTF8.self) }) {
            #expect(body.contains("enc:v1:"))
            #expect(!body.contains("Private dentist visit"))
        }
    }

    @Test("An unknown reminder field queued before encryption keeps both edits and reports an unsupported change")
    func previouslyQueuedReminder() async throws {
        let (store, title) = try await plannedStore()
        let reminder = SyncOp(
            id: "op-reminder", entity: "reminder", entityId: "r1", field: "future_field",
            value: .string("t1"), ts: 2, device: "d")
        try await store.write { tx in
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: OpID(reminder.id), entity: .reminder("r1"), field: reminder.field,
                    value: try JSONEncoder().encode(reminder.value), ts: reminder.ts,
                    device: reminder.device, createdAt: Date()))
            try tx.markOpsSent([OpID(reminder.id)])
        }
        let request = SyncRequest(device: "d", cursor: 9, ops: title.ops + [reminder])
        let pending = try await store.pendingOps(.all, limit: nil)
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        for _ in 0..<2 {
            await #expect(throws: EncryptedExchange.Failure.unsupportedWrite) {
                _ = try await gate.exchange(request)
            }
            #expect(gate.currentStatus == .transferPaused(.unsupportedWrite))
            #expect(try await store.pendingOps(.all, limit: nil) == pending)
            #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        }
    }

    @Test("A pre-upgrade date and reminder are sent together or held together", arguments: [true, false])
    func pullWithOlderChanges(supported: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent(owner.rawValue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("store.sqlite")
        let (ordinary, _) = try await plannedStore(at: url)
        let pending = try await ordinary.write { tx in
            _ = try tx.enqueue(
                [
                    LocalOp(entity: .task("t1"), field: "due", value: JSONCoding.encode(["date": "2032-03-15"])),
                    LocalOp(
                        entity: .reminder("r1"), field: supported ? "fire_at" : "unknown_time",
                        value: JSONCoding.encode(1_962_960_000_000)),
                ], commandID: "move-both", now: Date())
            _ = try tx.enqueue(
                [LocalOp(entity: UserPreferences.entity, field: "today_assignees", value: JSONCoding.encode("all"))],
                commandID: nil, now: Date())
            return try tx.pendingOps(.all, limit: nil)
        }
        try #require(pending.count == 4)
        try ordinary.closeForUpgrade()
        var localKey: Data?
        func openStore(upgrade: Bool) throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: url, accountID: owner.rawValue, server: liveServer.url, expectedUser: "u", upgradeAccount: upgrade,
                loadKey: { localKey }, saveKey: { localKey = $0 })
        }
        let database = try openStore(upgrade: true)
        try #require(try await database.pendingOps(.all, limit: nil) == pending)
        let (repository, session) = try openSession(database)
        try await #require(session.unlocking).unlock(recovery)
        if supported {
            wire.on(
                Self.sync, Answer.json(200, #"{"applied":4,"cursor":13,"serverTime":100,"ops":[]}"#))
            let result = await repository.syncEngine.sync()
            #expect(result.outcome == .completed)
            #expect(result.opsAcknowledged == 4)
            let sent = try sentExchanges(withholding: "Private dentist visit")
            try #require(sent.count == 1)
            #expect(
                Set(sent[0].ops.compactMap { $0["field"] as? String }) == [
                    "title", "due", "fire_at", "today_assignees",
                ])
            #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
            return
        }
        wire.on(
            Self.sync,
            Answer.json(
                200,
                """
                {"applied":0,"cursor":10,"hasMore":true,"serverTime":100,"ops":[
                {"id":"a","entity":"task","entityId":"t1","field":"priority","value":2,"device":"other","ts":3}]}
                """),
            Answer.json(
                200,
                """
                {"applied":0,"cursor":11,"serverTime":101,"ops":[
                {"id":"b","entity":"task","entityId":"t1","field":"priority","value":3,"device":"other","ts":4}]}
                """))
        let report = await repository.syncEngine.sync()
        #expect(report.outcome == .transferPaused)
        #expect(report.opsSent == 0 && report.opsAcknowledged == 0)
        #expect(report.opsPulled == 2)
        #expect(session.currentStatus == .transferPaused(.unsupportedWrite))
        #expect(session.reviewableEdit == nil)
        let exchanges = try sentExchanges(withholding: "Private dentist visit", "2032-03-15", "today_assignees")
        #expect(exchanges.map(\.cursor) == [9, 10])
        #expect(exchanges.allSatisfy { $0.ops.isEmpty })
        #expect(try await database.syncCheckpoint().cursor == 11)
        let received = try await database.read { try $0.fieldRegister(.task("t1"), field: "priority") }
        #expect(received?.value == JSONCoding.encode(3))
        // Replanning counts as another attempt, even before the transport accepts a batch.
        let after = try await database.pendingOps(.all, limit: nil)
        #expect(after.count == pending.count)
        let reopened = try openStore(upgrade: false)
        #expect(try await reopened.pendingOps(.all, limit: nil) == after)
        #expect(try await reopened.syncCheckpoint().cursor == 11)
        #expect(try Data(contentsOf: url).range(of: Data("Private dentist visit".utf8)) == nil)
        for (var before, kept) in zip(pending, after) {
            before.attempts = kept.attempts
            #expect(before == kept)
        }
    }

    @Test("An unconfirmed change pauses transfer without locking or sending, then a valid retry clears it")
    func pausedTransfer() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        let unlocking = try #require(gate.unlocking)
        try await unlocking.unlock(recovery)
        var stale = request
        stale.ops[0].value = .string("An edit made after planning")
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await gate.exchange(stale)
        }
        #expect(gate.currentStatus == .transferPaused(.unconfirmedScope))
        #expect(AccountContentExposure.restricted.showsAccountContent(at: gate.currentStatus))
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
        _ = try await gate.exchange(request)
        #expect(gate.currentStatus == .unlocked)
    }

    @Test("A missing, stale or oversized correction preserves every operation", arguments: ["none", "stale", "large"])
    func unsafeCorrection(_ kind: String) async throws {
        let store = try SQLiteLocalStore.inMemory()
        let (repository, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        let huge = String(repeating: "abcde", count: 11_000)
        let task = TaskItem(id: "t1", title: "Test", notes: huge, createdAt: Date())
        try await repository.perform(.create(id: .generate(), task: task))
        if kind != "none" {
            let replacement = kind == "large" ? huge + "!" : "corrected"
            let changes = TaskChanges(notes: .init(old: huge, new: replacement))
            try await repository.perform(.update(id: .generate(), taskID: task.id, changes: changes))
            if kind == "stale" {
                try await store.write { tx in try tx.upsertTask(task) }
            }
        }
        let before = try await store.pendingOps(.all, limit: nil).map(\.id)
        let report = await repository.syncEngine.sync()
        #expect(report.outcome == .transferPaused)
        #expect(report.opsSent == 0)
        #expect(report.opsAcknowledged == 0)
        #expect(gate.currentStatus == .transferPaused(.valueTooLarge))
        #expect(gate.reviewableEdit == nil, "A new task has no confirmed field to restore")
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).map(\.id) == before)
    }

    @MainActor
    @Test("Review reveals the task only on demand and a retry or sign-out invalidates the old decision")
    func reviewDiscard() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = fixture.manager()
        let stored = manager.store(signInResult(access: nil, userID: "u")).account
        let store = try SQLiteLocalStore.inMemory()
        let (repository, gate) = try openSession(store, stored: stored)
        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost, contentExposure: .restricted,
            openRepository: { _, _, _ in
                var opened = OpenedRepository(repository: repository, close: { await gate.close() })
                opened.encryptedSession = gate
                return opened
            })
        let task = TaskItem(
            id: "t1", title: "Personal task", notes: "Before", createdAt: Date(timeIntervalSince1970: 1))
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
        try await #require(gate.unlocking).unlock(recovery)
        let huge = String(repeating: "abcde", count: 11_000)
        let command = Command.update(
            id: .generate(), taskID: task.id, changes: .init(notes: .init(old: "Before", new: huge)))
        try await repository.perform(command)
        let pause = await repository.syncEngine.sync()
        try #require(pause.outcome == .transferPaused)
        try #require(await eventually { session.blockedEditID != nil })
        let id = try #require(session.blockedEditID)
        let old = try #require(await session.reviewBlockedEdit(id))
        #expect(old.title == task.title && !old.isTitle)
        #expect(!old.isRevokedShared)
        #expect(old.preview == String(huge.prefix(512)) + "…")
        #expect(old.text == huge)
        #expect(!String(reflecting: old).contains(task.title))
        #expect(!String(reflecting: old).contains("abcde"))
        #expect(try await store.task(task.id)?.notes == huge)
        _ = await repository.syncEngine.sync()
        try #require(await eventually { session.blockedEditID != nil && session.blockedEditID != id })
        let refused = await session.discardBlockedEdit(old)
        #expect(!refused)
        #expect(try await store.task(task.id)?.notes == huge)
        let latest = try #require(session.blockedEditID)
        let review = try #require(await session.reviewBlockedEdit(latest))
        #expect(await session.discardBlockedEdit(review))
        #expect(try await store.task(task.id)?.notes == "Before")
        #expect(session.blockedEditID == nil)
        let next = command.withID(.generate())
        try await repository.perform(next)
        _ = await repository.syncEngine.sync()
        try #require(await eventually { session.blockedEditID != nil })
        let finalID = try #require(session.blockedEditID)
        let beforeClose = try #require(await session.reviewBlockedEdit(finalID))
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
        #expect(session.blockedEditID == nil)
        let discarded = await session.discardBlockedEdit(beforeClose)
        #expect(!discarded)
        #expect(try await store.task(task.id)?.notes == huge)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(await eventually { !session.isInTransition })
    }

    @Test("An unreadable reply covers the account and cannot settle or replay a partial page")
    func invalidReply() async throws {
        let (store, _) = try await plannedStore()
        let (repository, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        wire.on(
            "/api/v1/sync",
            Answer.json(
                200,
                """
                {"applied":1,"cursor":10,"serverTime":100,"ops":[
                {"id":"bad","entity":"task","entityId":"t1","field":"title","value":"enc:v1:bad","device":"d","ts":2}]}
                """))
        let report = await repository.syncEngine.sync()
        #expect(report.outcome == .transferPaused)
        #expect(report.opsSent == 1)
        #expect(report.opsAcknowledged == 0)
        #expect(gate.currentStatus == .transferPaused(.invalidResponse))
        #expect(!AccountContentExposure.restricted.showsAccountContent(at: gate.currentStatus))
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
        #expect(try await store.read { try $0.syncCheckpoint().cursor } == 9)
    }

    // MARK: - One profile read per exchange

    private static let me = "/api/v1/me"
    private static let sync = "/api/v1/sync"

    /// The profile reads and the exchanges on the wire, in order.
    private var exchanged: [String] {
        wire.requests.map(\.url.path).filter { $0 == Self.me || $0 == Self.sync }
    }

    @Test("Each exchange reads the profile exactly once, before its own upload")
    func oneReadPerExchange() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        #expect(exchanged == [Self.me], "A locked account reads its profile and nothing else")
        try await #require(gate.unlocking).unlock(recovery)
        #expect(exchanged == [Self.me, Self.me], "The unlock reads the profile for itself")
        for _ in 0..<3 { _ = try await gate.exchange(request) }
        #expect(
            exchanged == [Self.me, Self.me, Self.me, Self.sync, Self.me, Self.sync, Self.me, Self.sync])
    }

    @Test(
        "An accepted profile never covers the next exchange, which stops on a changed answer",
        arguments: [
            (#"{"user":{"id":"other"},"encryption":{"enabled":true,"keyVersion":2}}"#, .blocked(.wrongAccount)),
            (#"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#, .locked),
            (#"{"user":{"id":"u"},"encryption":{"enabled":false}}"#, .blocked(.encryptionChanged)),
            (#"{"user":{"id":"u"}}"#, .blocked(.encryptionChanged)),
        ] as [(String, EncryptedSessionStatus)])
    func changedBetweenExchanges(_ changed: String, _ status: EncryptedSessionStatus) async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        let before = try await store.pendingOps(.all, limit: nil)
        // A second read by the first exchange would already meet the changed answer.
        wire.on(Self.me, Answer.json(200, Self.encrypted), Answer.json(200, changed))
        _ = try await gate.exchange(request)
        #expect(gate.currentStatus == .unlocked)
        await #expect(throws: (any Error).self) { _ = try await gate.exchange(request) }
        #expect(gate.currentStatus == status)
        #expect(exchanged == [Self.me, Self.me, Self.sync, Self.me])
        #expect(try await store.pendingOps(.all, limit: nil) == before)
    }

    @Test("A failed profile read is not repeated, sends nothing and leaves the next exchange to read again")
    func failedRead() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        let before = try await store.pendingOps(.all, limit: nil)
        var reads = 1
        let failures: [(ScriptedTransport.Handler, AppError)] = [
            ({ _ in throw URLError(.notConnectedToInternet) }, .offline),
            (Answer.openTodoError(401, "unauthorized"), .expired),
            (Answer.openTodoError(403, "token_restricted"), .insufficientScope),
        ]
        for (answer, error) in failures {
            wire.on(Self.me, answer)
            await #expect(throws: error) { _ = try await gate.exchange(request) }
            reads += 1
            #expect(wire.requests(to: Self.me).count == reads)
        }
        let unverified = [
            Answer.openTodoError(403, "forbidden"),
            Answer.json(200, #"{"encryption":{"enabled":true,"keyVersion":2}}"#),
            Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true}}"#),
        ]
        for answer in unverified {
            wire.on(Self.me, answer)
            await #expect(throws: EncryptedSessionTransport.Failure.unverified) { _ = try await gate.exchange(request) }
            reads += 1
            #expect(wire.requests(to: Self.me).count == reads)
        }
        #expect(wire.requests(to: Self.sync).isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        #expect(try await store.syncCheckpoint().cursor == 9)

        wire.on(Self.me, Answer.json(200, Self.encrypted))
        _ = try await gate.exchange(request)
        #expect(wire.requests(to: Self.me).count == reads + 1)
        #expect(wire.requests(to: Self.sync).count == 1)
    }

    @Test("A valid profile authorizes nothing once the session it was read for was unlocked again or retired")
    func sessionChangedAroundRead() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        let unlocking = try #require(gate.unlocking)
        try await unlocking.unlock(recovery)
        // A sync run keeps the session it started with.
        let started = await gate.sessionID
        try await unlocking.unlock(recovery)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) {
            _ = try await gate.exchange(request, observation: nil, session: started)
        }
        #expect(exchanged == [Self.me, Self.me, Self.me])
        // Signed out while the server answers.
        wire.on(
            Self.me,
            { [owner, credentials] request in
                ContentKeyLedger.shared.retire(owner, in: credentials)
                return try Answer.json(200, Self.encrypted)(request)
            })
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        #expect(exchanged == [Self.me, Self.me, Self.me, Self.me])
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
    }

    @Test("An exchange cancelled while its profile is read sends nothing")
    func cancelledDuringRead() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        wire.on(
            Self.me,
            { request in
                withUnsafeCurrentTask { $0?.cancel() }
                return try Answer.json(200, Self.encrypted)(request)
            })
        let attempt = Task { try await gate.exchange(request) }
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        #expect(exchanged == [Self.me, Self.me])
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
    }

    // MARK: - Ordinary accounts

    @Test("An ordinary account syncs as before, with no key, no unlock and no binding by the session")
    func ordinarySession() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let (repository, gate) = try openSession(store, profile: Self.ordinary)
        let report = await repository.syncEngine.sync()
        #expect(report.outcome == .completed)
        #expect(gate.currentStatus == .ordinary)
        #expect(wire.requests(to: "/api/v1/sync").count == 1)
        #expect(wire.requests(to: "/api/v1/encryption/keys").isEmpty)
        #expect(credentials.itemCount == 0)
        #expect(try await recordedUser(store) == nil)
    }

    @Test("An account stored without its user ID syncs while ordinary and is blocked once encrypted")
    func unknownUser() async throws {
        let (ordinaryStore, request) = try await plannedStore(user: nil)
        let (_, ordinary) = try openSession(ordinaryStore, userID: nil, profile: Self.ordinary)
        #expect(ordinary.unlocking == nil)
        _ = try await ordinary.exchange(request)
        #expect(wire.requests(to: "/api/v1/sync").count == 1)

        wire.on("/api/v1/me", Answer.json(200, Self.encrypted))
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.unknownUser)) {
            _ = try await ordinary.exchange(request)
        }
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.unknownUser)) {
            _ = try await ordinary.exchange(request)
        }
        let (store, _) = try await plannedStore(user: nil)
        let (_, fresh) = try openSession(store, userID: nil, profile: Self.encrypted)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.unknownUser)) {
            _ = try await fresh.exchange(request)
        }
        #expect(fresh.currentStatus == .blocked(.unknownUser))
        #expect(wire.requests(to: "/api/v1/sync").count == 1)
    }

    @Test(
        "The account session refreshes sharing before a queued edit and reports changes lost to revocation",
        arguments: [false, true])
    func revokedWhileOffline(_ revoked: Bool) async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let title = "Offline title"
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(JSONCoding.encode(["s"]), for: "shared_projects")
            let membership = ProjectMembership(projectID: "s", role: .editor, ownerID: "creator")
            try tx.setSyncMetadata(JSONCoding.encode([membership]), for: "memberships")
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "project_id", value: JSONCoding.encode("s"), ts: 1, device: "d"))
            let date = Date()
            let edits = try tx.enqueue(
                [LocalOp(entity: .task("t1"), field: "title", value: JSONCoding.encode(title))],
                commandID: "shared-edit", now: date)
            try SharedIntentLedger.record(edits.map(\.id), in: "s", origin: .shared, account: account, at: date, tx: tx)
        }
        try await #require(session.unlocking).unlock(recovery)
        let memberships = revoked ? "[]" : #"[{"projectId":"s","role":"editor","ownerId":"creator"}]"#
        wire.on(
            "/api/v1/sync",
            Answer.json(200, #"{"applied":0,"cursor":10,"serverTime":100,"ops":[],"memberships":\#(memberships)}"#),
            Answer.json(200, #"{"applied":1,"cursor":11,"serverTime":100,"ops":[]}"#))
        let report = await repository.syncEngine.sync()
        let sent = wire.requests(to: "/api/v1/sync")
        let first = try #require(sent.first?.body)
        let initial = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect((initial["ops"] as? [Any])?.isEmpty == true)
        #expect(!String(decoding: first, as: UTF8.self).contains(title))
        #expect(report.opsSent == (revoked ? 0 : 1))
        #expect(sent.count == (revoked ? 1 : 2))
        #expect(try await database.read { try PurgedUnsentChanges.count($0) } == (revoked ? 1 : 0))
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    @Test("Offline shared notes can be discarded only while the same unlocked session holds the review")
    func downgradedNotes() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let text = "Local draft unavailable to the owner"
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(JSONCoding.encode(["s"]), for: "shared_projects")
            let membership = ProjectMembership(projectID: "s", role: .editor, ownerID: "creator")
            try tx.setSyncMetadata(JSONCoding.encode([membership]), for: "memberships")
            let task = TaskItem(
                id: "t1", title: "Shared", notes: text, projectID: "s", createdAt: Date(timeIntervalSince1970: 1))
            try tx.upsertTask(task)
            let fields: [String: JSONValue] = [
                "project_id": .string("s"), "title": .string(task.title), "description": .null,
                "created_at": .number(1000),
            ]
            for (name, value) in fields {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .task(task.id), field: name, value: try JSONEncoder().encode(value),
                        ts: 1, device: "remote"))
            }
            let date = Date()
            let edits = try tx.enqueue(
                [LocalOp(entity: .task(task.id), field: "description", value: JSONCoding.encode(text))],
                commandID: "notes", now: date)
            try SharedIntentLedger.record(edits.map(\.id), in: "s", origin: .shared, account: account, at: date, tx: tx)
        }
        let transport = try #require(session.unlocking)
        try await transport.unlock(recovery)
        wire.on(
            "/api/v1/sync",
            Answer.json(
                200,
                """
                {"applied":0,"cursor":10,"serverTime":100,"ops":[],
                "memberships":[{"projectId":"s","role":"viewer","ownerId":"creator"}]}
                """))
        let report = await repository.syncEngine.sync()
        try #require(report.opsSent == 0 && report.outcome == .transferPaused)
        let first = try #require(session.reviewableEdit)
        #expect(first.proposal.isRevokedShared && !first.proposal.isTitle)
        try await transport.lock()
        #expect(session.reviewableEdit == nil)
        try await transport.unlock(recovery)
        let stale = try await transport.discardBlockedEdit(first.id)
        #expect(!stale)
        #expect(try await database.task("t1")?.notes == text)
        let retry = await repository.syncEngine.sync()
        try #require(retry.opsSent == 0 && retry.outcome == .transferPaused)
        let latest = try #require(session.reviewableEdit)
        try #require(latest.id != first.id)
        try #require(try await transport.discardBlockedEdit(latest.id))
        #expect(try await database.task("t1")?.notes == nil)
        #expect(try await database.task("t1")?.title == "Shared")
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        let sent = wire.requests(to: "/api/v1/sync")
        #expect(sent.count == 2)
        for request in sent {
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect((json["ops"] as? [Any])?.isEmpty == true)
            #expect(!String(decoding: body, as: UTF8.self).contains(text))
        }
    }

    // MARK: - Shared edits approved before a server restore

    private struct SentExchange {
        let cursor: Int
        let ops: [[String: Any]]
    }

    /// Every exchange so far, in order. None of them may name one of `texts` in plaintext.
    private func sentExchanges(withholding texts: String...) throws -> [SentExchange] {
        var sent: [SentExchange] = []
        for request in wire.requests(to: Self.sync) {
            let body = try #require(request.body)
            let text = String(decoding: body, as: UTF8.self)
            for secret in texts { #expect(!text.contains(secret)) }
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let cursor = try #require(json["cursor"] as? Int)
            let ops = try #require(json["ops"] as? [[String: Any]])
            sent.append(SentExchange(cursor: cursor, ops: ops))
        }
        return sent
    }

    /// An empty page of the restored server. Without `owner` it lists no memberships.
    private func restoredPage(applied: Int = 0, cursor: Int, owner: String?) -> ScriptedTransport.Handler {
        let listed = owner.map { #","memberships":[{"projectId":"s","role":"editor","ownerId":"\#($0)"}]"# } ?? ""
        return Answer.json(
            200,
            #"{"applied":\#(applied),"cursor":\#(cursor),"serverTime":100,"ops":[],"generation":"new"\#(listed)}"#)
    }

    /// Queues `text` as an approved edit of the shared task `t1`, whose confirmed title is
    /// "Shared" and note "Agreed", and behind it a private edit of `p1`. Returns the shared one.
    private func queueApprovedEdit(
        of field: TaskField, _ text: String, personal title: String, in database: SQLiteLocalStore,
        account: SharedIntentAccount
    ) async throws -> PendingOp {
        try await database.write { tx -> PendingOp in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9, generation: "original"))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(JSONCoding.encode(["s"]), for: "shared_projects")
            let membership = ProjectMembership(projectID: "s", role: .editor, ownerID: "creator")
            try tx.setSyncMetadata(JSONCoding.encode([membership]), for: "memberships")
            try tx.upsertTask(
                TaskItem(
                    id: "t1", title: field == .title ? text : "Shared", notes: field == .description ? text : "Agreed",
                    projectID: "s", createdAt: Date(timeIntervalSince1970: 1)))
            let confirmed: [(task: TaskID, field: String, value: JSONValue)] = [
                ("t1", "project_id", .string("s")), ("t1", "title", .string("Shared")),
                ("t1", "description", .string("Agreed")), ("t1", "created_at", .number(1_000)),
                ("p1", "project_id", .null),
            ]
            for entry in confirmed {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .task(entry.task), field: entry.field, value: JSONCoding.encode(entry.value),
                        ts: 1, device: "remote"))
            }
            let date = Date()
            let edits = try tx.enqueue(
                [LocalOp(entity: .task("t1"), field: field.rawValue, value: JSONCoding.encode(text))],
                commandID: "shared-edit", now: date)
            try SharedIntentLedger.record(edits.map(\.id), in: "s", origin: .shared, account: account, at: date, tx: tx)
            _ = try tx.enqueue(
                [LocalOp(entity: .task("p1"), field: "title", value: JSONCoding.encode(title))],
                commandID: "private-edit", now: date)
            return try #require(edits.first)
        }
    }

    /// Queues `text` as an approved note of `t1` behind the title edit of
    /// ``queueApprovedEdit(of:_:personal:in:account:)``.
    private func queueApprovedNote(
        _ text: String, commandID: CommandID, in database: SQLiteLocalStore, account: SharedIntentAccount
    ) async throws -> PendingOp {
        try await database.write { tx -> PendingOp in
            var task = try #require(try tx.task("t1"))
            task.notes = text
            try tx.upsertTask(task)
            let date = Date()
            let edits = try tx.enqueue(
                [LocalOp(entity: .task("t1"), field: "description", value: JSONCoding.encode(text))],
                commandID: commandID, now: date)
            try SharedIntentLedger.record(edits.map(\.id), in: "s", origin: .shared, account: account, at: date, tx: tx)
            return try #require(edits.first)
        }
    }

    /// The edits wait in order, exactly as the user wrote them and alone on `t1`, and all that
    /// is left of their approvals is one revoked record each.
    private func expectWaitingUnapproved(
        _ edits: PendingOp..., in database: SQLiteLocalStore, account: SharedIntentAccount
    ) async throws {
        let queued = try await database.pendingOps(.all, limit: nil).filter { $0.entity == .task("t1") }
        try #require(queued.map(\.id) == edits.map(\.id))
        let row = try #require(try await database.task("t1"))
        for (waiting, edit) in zip(queued, edits) {
            #expect(waiting.register == edit.register)
            #expect(waiting.commandID == edit.commandID)
            #expect(waiting.status == .pending)
            let field = try #require(TaskField(rawValue: edit.field))
            #expect(field.value(of: row) == edit.value)
        }
        let intents = try await database.read { try SharedIntentLedger.intents(for: account, in: $0) }
        try #require(intents.count == edits.count)
        #expect(Set(intents.map(\.opID)) == Set(edits.map(\.id.rawValue)))
        #expect(intents.allSatisfy { $0.revokedAt != nil })
    }

    @Test(
        "A server restore revokes the approval of a shared edit, which only an explicit discard then removes",
        arguments: [TaskField.title, .description])
    func restoredApproval(_ field: TaskField) async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let text = "Approved before the restore"
        let personal = "Private dentist visit"
        let edit = try await queueApprovedEdit(
            of: field, text, personal: personal, in: database, account: session.intentAccount)
        let transport = try #require(session.unlocking)
        try await transport.unlock(recovery)
        // The project, its owner and the role are the ones the edit was approved for.
        wire.on(
            Self.sync, restoredPage(cursor: 1, owner: "creator"), restoredPage(cursor: 2, owner: "creator"))

        // The answer naming the new generation offers nothing yet: the same run pulls again,
        // from zero. A retry pulls once more, and neither stands in for the lost approval.
        var offers: [UUID] = []
        for cursors in [[9, 0], [9, 0, 2]] {
            let report = await repository.syncEngine.sync()
            #expect(report.outcome == .transferPaused)
            #expect(report.opsSent == 0)
            let sent = try sentExchanges(withholding: text, personal)
            #expect(sent.map(\.cursor) == cursors)
            #expect(sent.allSatisfy { $0.ops.isEmpty })
            try await expectWaitingUnapproved(edit, in: database, account: session.intentAccount)
            let offer = try #require(session.reviewableEdit)
            #expect(offer.proposal.isRevokedShared)
            #expect(offer.proposal.isTitle == (field == .title))
            #expect(offer.proposal.taskID == "t1")
            offers.append(offer.id)
        }

        let superseded = try await transport.discardBlockedEdit(offers[0])
        #expect(!superseded)
        try await expectWaitingUnapproved(edit, in: database, account: session.intentAccount)
        try #require(try await transport.discardBlockedEdit(offers[1]))
        #expect(session.reviewableEdit == nil)
        let row = try #require(try await database.task("t1"))
        #expect(row.title == "Shared")
        #expect(row.notes == "Agreed")
        #expect(try await database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        let left = try await database.pendingOps(.all, limit: nil)
        #expect(left.allSatisfy { $0.entity == .task("p1") })
        #expect(left.contains { $0.commandID == "private-edit" })
        #expect(wire.requests(to: Self.sync).count == 3, "Discarding sends nothing")

        // The private edit and the register the restore queued again, both held back until now.
        wire.on(Self.sync, restoredPage(applied: 2, cursor: 3, owner: "creator"))
        let resumed = await repository.syncEngine.sync()
        #expect(resumed.outcome == .completed)
        #expect(resumed.opsSent == 2)
        #expect(session.currentStatus == .unlocked)
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        let sent = try sentExchanges(withholding: text, personal)
        try #require(sent.count == 4)
        #expect(sent[3].ops.allSatisfy { $0["entityId"] as? String == "p1" })
        let sealed = try #require(sent[3].ops.first { $0["field"] as? String == "title" })
        #expect((sealed["value"] as? String)?.hasPrefix("enc:v1:") == true)
        #expect(try await database.task("t1") == row)
    }

    @Test(
        "After a server restore no discard is offered unless a new answer lists the project with the same owner",
        arguments: ["unlisted", "transferred"])
    func restoredWithoutEvidence(_ scenario: String) async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let text = "Approved before the restore"
        let personal = "Private dentist visit"
        let edit = try await queueApprovedEdit(
            of: .title, text, personal: personal, in: database, account: session.intentAccount)
        try await #require(session.unlocking).unlock(recovery)
        // The restoring answer still agrees with the approval; only the one after it does not.
        wire.on(
            Self.sync, restoredPage(cursor: 1, owner: "creator"),
            restoredPage(cursor: 2, owner: scenario == "transferred" ? "successor" : nil))
        let report = await repository.syncEngine.sync()
        #expect(report.outcome != .completed)
        #expect(report.opsSent == 0)
        #expect(session.reviewableEdit == nil)
        let sent = try sentExchanges(withholding: text, personal)
        #expect(sent.map(\.cursor) == [9, 0])
        #expect(sent.allSatisfy { $0.ops.isEmpty })
        try await expectWaitingUnapproved(edit, in: database, account: session.intentAccount)
    }

    @Test("After a server restore two edits of one shared task are discarded one at a time, each on its own review")
    func restoredWithTwoEdits() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let title = "Shared title before restore"
        let note = "Local shared note"
        let personal = "Private title"
        let first = try await queueApprovedEdit(of: .title, title, personal: personal, in: database, account: account)
        let second = try await queueApprovedNote(note, commandID: "second-edit", in: database, account: account)
        let transport = try #require(session.unlocking)
        try await transport.unlock(recovery)
        wire.on(
            Self.sync, restoredPage(cursor: 1, owner: "creator"), restoredPage(cursor: 2, owner: "creator"))

        // Only the edit queued first is offered, and a retry offers it anew.
        var offers: [UUID] = []
        for cursors in [[9, 0], [9, 0, 2]] {
            let result = await repository.syncEngine.sync()
            #expect(result.outcome == .transferPaused)
            #expect(result.opsSent == 0)
            let requests = try sentExchanges(withholding: title, note, personal)
            #expect(requests.map(\.cursor) == cursors)
            #expect(requests.allSatisfy { $0.ops.isEmpty })
            try await expectWaitingUnapproved(first, second, in: database, account: account)
            let offer = try #require(session.reviewableEdit)
            #expect(offer.proposal.isRevokedShared)
            #expect(offer.proposal.isTitle)
            #expect(offer.proposal.taskID == "t1")
            offers.append(offer.id)
        }
        let superseded = try await transport.discardBlockedEdit(offers[0])
        #expect(!superseded)
        try await expectWaitingUnapproved(first, second, in: database, account: account)

        // Confirming the title removes that edit and its record. All others stay as they were.
        let queued = try await database.pendingOps(.all, limit: nil)
        let intents = try await database.read { try SharedIntentLedger.intents(for: account, in: $0) }
        try #require(try await transport.discardBlockedEdit(offers[1]))
        #expect(session.reviewableEdit == nil)
        let kept = try await database.pendingOps(.all, limit: nil)
        #expect(kept == queued.filter { $0.id != first.id })
        #expect(kept.contains { $0.commandID == "private-edit" })
        let keptIntents = try await database.read { try SharedIntentLedger.intents(for: account, in: $0) }
        #expect(keptIntents == intents.filter { $0.opID != first.id.rawValue })
        let repeated = try await transport.discardBlockedEdit(offers[1])
        #expect(!repeated, "One confirmation never reaches the next edit")
        try await expectWaitingUnapproved(second, in: database, account: account)
        #expect(try await database.task("t1")?.title == "Shared")
        #expect(wire.requests(to: Self.sync).count == 3, "Discarding sends nothing")

        // The note needs a new pull and a review of its own.
        let pulled = await repository.syncEngine.sync()
        #expect(pulled.outcome == .transferPaused)
        #expect(pulled.opsSent == 0)
        let pulls = try sentExchanges(withholding: title, note, personal)
        #expect(pulls.map(\.cursor) == [9, 0, 2, 2])
        #expect(pulls.allSatisfy { $0.ops.isEmpty })
        let latest = try #require(session.reviewableEdit)
        #expect(latest.proposal.isRevokedShared)
        #expect(!latest.proposal.isTitle)
        #expect(latest.proposal.taskID == "t1")
        for stale in offers {
            let discarded = try await transport.discardBlockedEdit(stale)
            #expect(!discarded)
        }
        #expect(session.reviewableEdit?.id == latest.id)
        try await expectWaitingUnapproved(second, in: database, account: account)
        try #require(try await transport.discardBlockedEdit(latest.id))
        #expect(session.reviewableEdit == nil)
        let row = try #require(try await database.task("t1"))
        #expect(row.title == "Shared")
        #expect(row.notes == "Agreed")
        #expect(row.projectID == "s")
        #expect(try await database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        let left = try await database.pendingOps(.all, limit: nil)
        #expect(left.map(\.id) == queued.filter { $0.entity == .task("p1") }.map(\.id))
        #expect(wire.requests(to: Self.sync).count == 4, "Discarding sends nothing")

        // Now the private edit goes out, sealed, with the register the restore queued again.
        wire.on(Self.sync, restoredPage(applied: 2, cursor: 3, owner: "creator"))
        let resumed = await repository.syncEngine.sync()
        #expect(resumed.outcome == .completed)
        #expect(resumed.opsSent == 2)
        #expect(session.currentStatus == .unlocked)
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        let sent = try sentExchanges(withholding: title, note, personal)
        try #require(sent.count == 5)
        #expect(sent[4].ops.allSatisfy { $0["entityId"] as? String == "p1" })
        let sealed = sent[4].ops.filter { ($0["value"] as? String)?.hasPrefix("enc:v1:") == true }
        #expect(sealed.map { $0["field"] as? String } == ["title"])
        #expect(try await database.task("t1") == row)
        let stored = try #require(try await database.read { try $0.syncMetadata("memberships") })
        let memberships = try JSONDecoder().decode([ProjectMembership].self, from: stored)
        try #require(memberships.map(\.projectID) == ["s"])
        #expect(memberships[0].ownerID == "creator")
    }

    @Test("Restoring a server never splits one command that edited two fields of a shared task for discard")
    func restoredWithOneCommandForTwoFields() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let title = "Shared title before restore"
        let note = "Local shared note"
        let personal = "Private title"
        let first = try await queueApprovedEdit(of: .title, title, personal: personal, in: database, account: account)
        let command = try #require(first.commandID)
        let second = try await queueApprovedNote(note, commandID: command, in: database, account: account)
        try await #require(session.unlocking).unlock(recovery)
        wire.on(
            Self.sync, restoredPage(cursor: 1, owner: "creator"), restoredPage(cursor: 2, owner: "creator"))
        for cursors in [[9, 0], [9, 0, 2]] {
            let result = await repository.syncEngine.sync()
            #expect(result.outcome == .transferPaused)
            #expect(result.opsSent == 0)
            #expect(session.reviewableEdit == nil)
            let requests = try sentExchanges(withholding: title, note, personal)
            #expect(requests.map(\.cursor) == cursors)
            #expect(requests.allSatisfy { $0.ops.isEmpty })
            try await expectWaitingUnapproved(first, second, in: database, account: account)
            let pending = try await database.pendingOps(.all, limit: nil)
            #expect(pending.contains { $0.commandID == "private-edit" })
        }
    }

    private func queueLegacyTitle(
        _ title: String, personal: String, in database: SQLiteLocalStore, account: SharedIntentAccount
    ) async throws -> PendingOp {
        let first = try await queueApprovedEdit(of: .title, title, personal: personal, in: database, account: account)
        // The old client saved the command and already knew the project, but kept no approval.
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9, generation: "new"))
            try tx.setSyncMetadata(nil, for: SharedIntentLedger.key)
        }
        return first
    }

    @Test("A legacy edit waits for fresh memberships even when the previous role is known")
    func olderSharedEditMissingMemberships() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let title = "Older title"
        let personal = "Personal edit"
        let first = try await queueLegacyTitle(title, personal: personal, in: database, account: session.intentAccount)
        try await #require(session.unlocking).unlock(recovery)
        wire.on(Self.sync, restoredPage(cursor: 10, owner: nil), restoredPage(cursor: 11, owner: "creator"))

        let missing = await repository.syncEngine.sync()
        #expect(missing.outcome != .completed)
        #expect(missing.opsSent == 0)
        #expect(session.reviewableGroup == nil)
        #expect(session.reviewableEdit == nil)
        let pending = try await database.pendingOps(.all, limit: nil)
        #expect(pending.first?.register == first.register)
        #expect(pending.map(\.commandID) == ["shared-edit", "private-edit"])
        #expect(try sentExchanges(withholding: title, personal).map(\.cursor) == [9])

        let retry = await repository.syncEngine.sync()
        #expect(retry.outcome == .transferPaused)
        #expect(retry.opsSent == 0)
        #expect(session.reviewableGroup != nil)
        let sent = try sentExchanges(withholding: title, personal)
        #expect(sent.map(\.cursor) == [9, 10])
        #expect(sent.allSatisfy { $0.ops.isEmpty })
    }

    @Test("An edit from before encryption gets a review after an empty pull", arguments: [false, true])
    func olderSharedEdit(_ withApprovedNote: Bool) async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let title = "Shared title from before encryption"
        let note = "Later approved note"
        let personal = "Private title"
        let first = try await queueLegacyTitle(title, personal: personal, in: database, account: account)
        if withApprovedNote {
            _ = try await queueApprovedNote(note, commandID: "later", in: database, account: account)
        }
        let transport = try #require(session.unlocking)
        try await transport.unlock(recovery)
        wire.on(Self.sync, restoredPage(cursor: 10, owner: "creator"), restoredPage(cursor: 11, owner: "creator"))
        var offers: [UUID] = []
        for cursor in [10, 11] {
            let result = await repository.syncEngine.sync()
            #expect(result.outcome == .transferPaused)
            #expect(result.opsSent == 0)
            #expect(try await database.syncCheckpoint().cursor == cursor)
            let offer = try #require(session.reviewableGroup)
            offers.append(offer.id)
            let review = try #require(try await transport.reviewBlockedGroup(offer.id))
            #expect(review.reason == .sharingNotApproved)
            #expect(review.isShared)
            let values = review.edits.flatMap(\.items).flatMap(\.changes).map(\.value)
            #expect(values == [.text(title)])
        }
        let stale = try await transport.discardBlockedGroup(offers[0])
        #expect(!stale)
        let pending = try await database.pendingOps(.all, limit: nil)
        #expect(pending.first?.register == first.register)
        try #require(try await transport.discardBlockedGroup(offers[1]))
        let remaining = try await database.pendingOps(.all, limit: nil)
        #expect(remaining == Array(pending.dropFirst()))
        let task = try #require(try await database.task("t1"))
        #expect(task.title == "Shared")
        #expect(task.notes == (withApprovedNote ? note : "Agreed"))
        let sent = try sentExchanges(withholding: title, note, personal)
        #expect(sent.map(\.cursor) == [9, 10])
        #expect(sent.allSatisfy { $0.ops.isEmpty })
    }

    @Test("One command for two shared fields is reviewed whole and discarded only with the latest review")
    func restoredCommandDiscardedWhole() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let (repository, session) = try openSession(database)
        let account = session.intentAccount
        let title = "Shared title before restore"
        let note = "Local shared note"
        let personal = "Private title"
        let first = try await queueApprovedEdit(of: .title, title, personal: personal, in: database, account: account)
        let command = try #require(first.commandID)
        let second = try await queueApprovedNote(note, commandID: command, in: database, account: account)
        let transport = try #require(session.unlocking)
        try await transport.unlock(recovery)
        wire.on(
            Self.sync, restoredPage(cursor: 1, owner: "creator"), restoredPage(cursor: 2, owner: "creator"))
        var offers: [UUID] = []
        for _ in 0..<2 {
            let result = await repository.syncEngine.sync()
            #expect(result.outcome == .transferPaused)
            #expect(result.opsSent == 0)
            #expect(session.reviewableEdit == nil)
            offers.append(try #require(session.reviewableGroup).id)
        }
        // A retry replaces the offer: the earlier one shows and discards nothing.
        #expect(try await transport.reviewBlockedGroup(offers[0]) == nil)
        let superseded = try await transport.discardBlockedGroup(offers[0])
        #expect(!superseded)
        try await expectWaitingUnapproved(first, second, in: database, account: account)

        let review = try #require(try await transport.reviewBlockedGroup(offers[1]))
        #expect(review.reason == .sharingNotApproved)
        #expect(review.isShared)
        #expect(review.edits.count == 1)
        let item = try #require(review.edits.first?.items.first)
        #expect(item.name == title)
        #expect(item.changes.map(\.value) == [.text(title), .text(note)])
        #expect(item.changes.map(\.restored) == [.text("Shared"), .text("Agreed")])
        #expect(!String(describing: session.currentStatus).contains(title))
        try await expectWaitingUnapproved(first, second, in: database, account: account)

        try #require(try await transport.discardBlockedGroup(offers[1]))
        #expect(session.reviewableGroup == nil)
        let repeated = try await transport.discardBlockedGroup(offers[1])
        #expect(!repeated)
        let row = try #require(try await database.task("t1"))
        #expect(row.title == "Shared")
        #expect(row.notes == "Agreed")
        #expect(try await database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        let left = try await database.pendingOps(.all, limit: nil)
        #expect(left.allSatisfy { $0.entity == .task("p1") })
        #expect(left.contains { $0.commandID == "private-edit" })
        #expect(wire.requests(to: Self.sync).count == 3, "Discarding sends nothing")

        // The private edit was held back only by the group.
        wire.on(Self.sync, restoredPage(applied: 2, cursor: 3, owner: "creator"))
        let resumed = await repository.syncEngine.sync()
        #expect(resumed.outcome == .completed)
        #expect(session.currentStatus == .unlocked)
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        let sent = try sentExchanges(withholding: title, note, personal)
        try #require(sent.count == 4)
        #expect(sent[3].ops.allSatisfy { $0["entityId"] as? String == "p1" })
    }

    @MainActor
    @Test("A setting without a command is reviewed on demand; a retry or sign-out invalidates the review")
    func settingReview() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = fixture.manager()
        let stored = manager.store(signInResult(access: nil, userID: "u")).account
        let (store, _) = try await plannedStore()
        func queueSetting(_ value: String) async throws {
            // No version of the server has this field, so the transport never learns to write it.
            let edit = LocalOp(
                entity: UserPreferences.entity, field: "future_layout", value: JSONCoding.encode(value))
            try await store.write { tx in _ = try tx.enqueue([edit], commandID: nil, now: Date()) }
        }
        func isQueued() async throws -> Bool {
            try await store.pendingOps(.all, limit: nil).contains { $0.entity == UserPreferences.entity }
        }
        try await queueSetting("secret board")
        let (repository, gate) = try openSession(store, stored: stored)
        let session = AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost, contentExposure: .restricted,
            openRepository: { _, _, _ in
                var opened = OpenedRepository(repository: repository, close: { await gate.close() })
                opened.encryptedSession = gate
                return opened
            })
        try await #require(gate.unlocking).unlock(recovery)
        wire.on(Self.sync, Answer.json(200, #"{"applied":0,"cursor":10,"serverTime":100,"ops":[]}"#))
        let pause = await repository.syncEngine.sync()
        try #require(pause.outcome == .transferPaused)
        #expect(gate.currentStatus == .transferPaused(.unsupportedWrite))
        try #require(await eventually { session.blockedGroupID != nil })
        #expect(session.blockedEditID == nil)
        let id = try #require(session.blockedGroupID)
        let old = try #require(await session.reviewBlockedGroup(id))
        #expect(old.reason == .unsupported && !old.isShared)
        let item = try #require(old.edits.first?.items.first)
        #expect(item.kind == .setting)
        #expect(item.changes.map(\.field) == [.other("future_layout")])
        #expect(item.changes.map(\.value) == [.text("secret board")])
        #expect(!String(reflecting: old).contains("secret board"))

        // Paused for the same reason again, and still a new review.
        _ = await repository.syncEngine.sync()
        try #require(await eventually { session.blockedGroupID != nil && session.blockedGroupID != id })
        #expect(await session.reviewBlockedGroup(id) == nil)
        let refused = await session.discardBlockedGroup(old)
        #expect(!refused)
        #expect(try await isQueued())

        let latest = try #require(session.blockedGroupID)
        let review = try #require(await session.reviewBlockedGroup(latest))
        #expect(await session.discardBlockedGroup(review))
        #expect(try await !isQueued())

        try await queueSetting("secret list")
        _ = await repository.syncEngine.sync()
        try #require(await eventually { session.blockedGroupID != nil })
        let finalID = try #require(session.blockedGroupID)
        let beforeClose = try #require(await session.reviewBlockedGroup(finalID))
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
        #expect(session.blockedGroupID == nil)
        let discarded = await session.discardBlockedGroup(beforeClose)
        #expect(!discarded)
        #expect(try await isQueued())
        _ = try sentExchanges(withholding: "secret board", "secret list", "future_layout", "Private dentist visit")
        #expect(await eventually { !session.isInTransition })
    }

    // MARK: - No fallback to plaintext

    @Test("The account screen stays covered until a verified session can show content")
    func hiddenBeforeUnlock() {
        let hidden: [EncryptedSessionStatus?] = [
            nil, .verifying, .locked, .blocked(.closed), .blocked(.wrongAccount),
            .blocked(.identityConflict), .blocked(.encryptionChanged), .blocked(.unknownUser),
        ]
        for state in hidden {
            #expect(!AccountContentExposure.restricted.showsAccountContent(at: state))
            #expect(AccountContentExposure.allowed.showsAccountContent(at: state))
        }
        #expect(AccountContentExposure.restricted.showsAccountContent(at: .ordinary))
        #expect(AccountContentExposure.restricted.showsAccountContent(at: .unlocked))
    }

    @Test("A persisted encrypted login rejects a downgraded profile even before the first exchange")
    func firstExchangeDowngrade() async throws {
        let (store, request) = try await plannedStore()
        var login = account()
        login.account.encryptionEnabled = true
        let (_, gate) = try openSession(store, profile: Self.ordinary, stored: login)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.encryptionChanged)) {
            _ = try await gate.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
        #expect(try await store.syncCheckpoint().cursor == 9)
    }

    @Test("Once the session saw encryption, a profile without it never syncs in plaintext")
    func noFallbackAfterEncryption() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        for profile in [Self.ordinary, #"{"user":{"id":"u"}}"#] {
            wire.on("/api/v1/me", Answer.json(200, profile))
            await #expect(throws: EncryptedSessionTransport.Failure.blocked(.encryptionChanged)) {
                _ = try await gate.exchange(request)
            }
        }
        wire.on("/api/v1/me", Answer.json(200, Self.encrypted))
        try await #require(gate.unlocking).unlock(recovery)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.encryptionChanged)) {
            _ = try await gate.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
        #expect(try await store.syncCheckpoint().cursor == 9)
    }

    @Test("A new session cannot send queued personal edits in plaintext after losing the device key")
    func noFallbackAfterReopening() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        await gate.close()
        let (_, reopened) = try openSession(store, profile: Self.ordinary)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.encryptionChanged)) {
            _ = try await reopened.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 1)
    }

    @Test("A key stored on this device blocks plaintext sync even if this session never saw encryption")
    func noFallbackWithStoredKey() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store, profile: Self.ordinary)
        try credentials.setCredential(StoredCredential(value: "synthetic"), .contentKey, for: owner)
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.encryptionChanged)) {
            _ = try await gate.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    // MARK: - Unknown or changed profile

    @Test("An unknown profile sends nothing and keeps the changes; another user blocks the session")
    func unknownOrChangedProfile() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        let before = try await store.pendingOps(.all, limit: nil)

        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"u"}}"#))
        await #expect(throws: EncryptedSessionTransport.Failure.unverified) { _ = try await gate.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"name":"No ID"}}"#))
        await #expect(throws: EncryptedSessionTransport.Failure.unverified) { _ = try await gate.exchange(request) }
        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true}}"#))
        await #expect(throws: EncryptedSessionTransport.Failure.unverified) { _ = try await gate.exchange(request) }
        wire.on("/api/v1/me", Answer.openTodoError(403, "forbidden"))
        await #expect(throws: EncryptedSessionTransport.Failure.unverified) { _ = try await gate.exchange(request) }
        #expect(gate.currentStatus == .verifying, "Not blocked: the next run asks again")

        wire.on(
            "/api/v1/me", Answer.json(200, #"{"user":{"id":"other"},"encryption":{"enabled":true,"keyVersion":2}}"#))
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.wrongAccount)) {
            _ = try await gate.exchange(request)
        }
        wire.on("/api/v1/me", Answer.json(200, Self.encrypted))
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.wrongAccount)) {
            _ = try await gate.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        #expect(try await store.syncCheckpoint().cursor == 9)
    }

    @Test("A new key version locks the session again instead of sending with the old key")
    func keyVersionChange() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#))
        await #expect(throws: EncryptedAccountTransport.Failure.profileChanged) { _ = try await gate.exchange(request) }
        #expect(gate.currentStatus == .locked)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    // MARK: - Repeating tasks

    private static let occurrenceDay = CalendarDay(year: 2026, month: 3, day: 11)
    private static let occurrencePath = "/api/v1/tasks/series/occurrences/2026-03-11/complete"
    private static let occurrenceTime = Date(timeIntervalSince1970: 1_773_223_200)

    /// The session of an account whose store already requires encryption, on a server that
    /// answers an occurrence action.
    private func occurrenceSession(unlocked: Bool = true) async throws -> EncryptedSessionTransport {
        let store = try SQLiteLocalStore.inMemory()
        try await store.write { tx in
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
        }
        let (_, gate) = try openSession(store)
        if unlocked { try await #require(gate.unlocking).unlock(recovery) }
        wire.on("/api/v1/health", Answer.health("1.25.1"))
        wire.on(Self.occurrencePath, Answer.json(200, #"{"id":"record"}"#))
        return gate
    }

    /// Completes an occurrence as the repository does. `meanwhile` runs after the server
    /// answered and before the session returns the answer.
    @discardableResult
    private func complete(
        through gate: EncryptedSessionTransport, minimumServer: ServerVersion? = ServerVersion(1, 25, 1),
        meanwhile: @escaping @Sendable () async throws -> Void = {}
    ) async throws -> OccurrenceAnswer {
        try await gate.whileOpen(minimumServer: minimumServer) { client in
            let answer = try await client.actOnOccurrence(
                .complete, taskID: "series", date: Self.occurrenceDay, completedAt: Self.occurrenceTime)
            try await meanwhile()
            return answer
        }
    }

    private var sentActions: [HTTPRequest] { wire.requests(to: Self.occurrencePath) }

    @Test("An unlocked session sends an occurrence action with nothing but its completion time")
    func occurrenceAction() async throws {
        let gate = try await occurrenceSession()
        let profileReads = wire.requests(to: "/api/v1/me").count
        let answer = try await complete(through: gate)
        #expect(answer.id == "record")
        #expect(sentActions.count == 1)
        #expect(sentActions.first?.body == Data(#"{"completed_at":1773223200000}"#.utf8))
        #expect(wire.requests(to: "/api/v1/me").count == profileReads + 1, "a profile for this request alone")
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(gate.currentStatus == .verifying, "only an exchange reports the account as unlocked")
    }

    @Test("A locked or closed session sends no occurrence action")
    func occurrenceWithoutKey() async throws {
        let gate = try await occurrenceSession(unlocked: false)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { try await complete(through: gate) }
        #expect(gate.currentStatus == .locked)

        try await #require(gate.unlocking).unlock(recovery)
        await gate.close()
        let profileReads = wire.requests(to: "/api/v1/me").count
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.closed)) {
            try await complete(through: gate)
        }
        #expect(wire.requests(to: "/api/v1/me").count == profileReads)
        #expect(sentActions.isEmpty)
    }

    @Test("An account that turns out to be encrypted sends no action checked as an ordinary one")
    func occurrenceBeforeFirstEncryptedExchange() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let (_, gate) = try openSession(store)
        try await #require(gate.unlocking).unlock(recovery)
        await #expect(throws: EncryptedSessionTransport.Failure.unverified) { try await complete(through: gate) }
        #expect(sentActions.isEmpty)
        #expect(try await recordedUser(store) == nil, "Binding the store stays with the exchange")
    }

    @Test("Another user, a downgraded profile or a new key version sends no occurrence action")
    func occurrenceWithAnotherProfile() async throws {
        let cases: [(profile: String, failure: any Error)] = [
            (
                #"{"user":{"id":"other"},"encryption":{"enabled":true,"keyVersion":2}}"#,
                EncryptedSessionTransport.Failure.blocked(.wrongAccount)
            ),
            (Self.ordinary, EncryptedSessionTransport.Failure.blocked(.encryptionChanged)),
            (#"{"encryption":{"enabled":true,"keyVersion":2}}"#, EncryptedSessionTransport.Failure.unverified),
            (
                #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#,
                EncryptedAccountTransport.Failure.profileChanged
            ),
        ]
        for (profile, expected) in cases {
            let gate = try await occurrenceSession()
            wire.on("/api/v1/me", Answer.json(200, profile))
            do {
                try await complete(through: gate)
                Issue.record("Expected \(expected)")
            } catch {
                #expect(String(reflecting: error) == String(reflecting: expected))
            }
            await gate.close()
        }
        #expect(sentActions.isEmpty)
    }

    @Test("An older server or one of unknown version gets no action that writes a record")
    func occurrenceOnOlderServer() async throws {
        let gate = try await occurrenceSession()
        for version in ["1.24.0", "dev"] {
            wire.on("/api/v1/health", Answer.health(version))
            await #expect(throws: AppError.contract(serverVersion: version, minimumVersion: "1.25.1")) {
                try await complete(through: gate)
            }
        }
        #expect(sentActions.isEmpty)
        // A request that writes nothing, such as the dates for a repair, asks for no version.
        try await complete(through: gate, minimumServer: nil)
        #expect(sentActions.count == 1)
    }

    @Test("An answer that arrives after a lock or a new unlock is thrown away")
    func occurrenceWhileSessionChanges() async throws {
        let gate = try await occurrenceSession()
        let unlocking = try #require(gate.unlocking)
        let secret = recovery
        await #expect(throws: EncryptedAccountTransport.Failure.locked) {
            try await complete(through: gate) { try await unlocking.lock() }
        }
        try await unlocking.unlock(secret)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) {
            try await complete(through: gate) { try await unlocking.unlock(secret) }
        }
        #expect(sentActions.count == 2)
        try await complete(through: gate)
        #expect(sentActions.count == 3)
    }

    @Test("An ordinary account completes an occurrence on every supported server")
    func ordinaryOccurrence() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let (_, gate) = try openSession(store, profile: Self.ordinary)
        wire.on(Self.occurrencePath, Answer.json(200, #"{"id":"record"}"#))
        let answer = try await complete(through: gate)
        #expect(answer.id == "record")
        #expect(sentActions.count == 1)
    }

    @Test("The repository completes an occurrence only through its unlocked session")
    func occurrenceThroughRepository() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let title = "Private dentist visit"
        try await store.write { tx in
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
            try tx.upsertTask(
                TaskItem(id: "series", title: title, due: .allDay(Self.occurrenceDay), createdAt: Self.occurrenceTime))
            let fields: [(String, JSONValue)] = [
                ("title", .string(title)), ("project_id", .null), ("recurrence", .string("every week")),
                ("due", .object(["date": .string("2026-03-11")])),
            ]
            for (field, value) in fields {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .task("series"), field: field, value: try JSONEncoder().encode(value), ts: 1,
                        device: "d"))
            }
        }
        let (repository, gate) = try openSession(store)
        wire.on("/api/v1/health", Answer.health("1.25.1"))
        wire.on(
            "/api/v1/sync",
            Answer.json(200, #"{"applied":0,"cursor":5,"serverTime":100,"ops":[],"memberships":[]}"#))
        wire.on(Self.occurrencePath, Answer.json(200, #"{"id":"series"}"#))
        let action = OccurrenceAction(
            kind: .complete, seriesID: "series", date: Self.occurrenceDay, at: Self.occurrenceTime)

        await #expect(throws: AppError.self) { try await repository.actOnOccurrence(action) }
        #expect(sentActions.isEmpty)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)

        try await #require(gate.unlocking).unlock(recovery)
        await gate.unlockSaved()
        #expect(await repository.syncEngine.sync().outcome == .completed)
        try await repository.actOnOccurrence(action)
        #expect(sentActions.count == 1)
        for request in wire.requests {
            #expect(request.body?.range(of: Data(title.utf8)) == nil)
        }
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
    }

    // MARK: - Closing and cancellation

    @Test("Closing ends exchanges and unlocks of the session and removes its key")
    func closing() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        let unlocking = try #require(gate.unlocking)
        try await unlocking.unlock(recovery)
        #expect(credentials.itemCount == 1)
        let profileReads = wire.requests(to: "/api/v1/me").count
        await gate.close()
        #expect(credentials.itemCount == 0)
        #expect(gate.currentStatus == .blocked(.closed))
        await #expect(throws: EncryptedSessionTransport.Failure.blocked(.closed)) {
            _ = try await gate.exchange(request)
        }
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { try await unlocking.unlock(recovery) }
        await gate.unlockSaved()
        #expect(gate.currentStatus == .blocked(.closed))
        #expect(wire.requests(to: "/api/v1/me").count == profileReads)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(credentials.itemCount == 0)
    }

    @Test("A cancelled exchange sends nothing")
    func cancelledExchange() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await gate.exchange(request)
        }
        await #expect(throws: CancellationError.self) { _ = try await attempt.value }
        #expect(wire.requests.isEmpty)
        #expect(gate.currentStatus == .verifying)
    }

    @Test("A cancelled unlock stores no key and leaves the session locked")
    @MainActor
    func cancelledUnlock() async throws {
        let (store, request) = try await plannedStore()
        let (_, gate) = try openSession(store)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        let model = AccountUnlockModel(
            account: owner,
            connection: EncryptedAccountUnlock(transport: { [owner] id in
                id == owner ? gate.unlocking : nil
            }))
        model.choose(.recoveryKey)
        model.recoveryKey = recoveryText
        let submitting = Task { await model.submit() }
        submitting.cancel()
        await submitting.value
        #expect(model.phase == .entering)
        #expect(credentials.itemCount == 0)
        #expect(gate.currentStatus == .locked)
        await #expect(throws: EncryptedAccountTransport.Failure.locked) { _ = try await gate.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("The opt-in is off unless the launch asks for it")
    func optIn() {
        #expect(!EncryptedSessionOptIn.isRequested(arguments: ["Dayline"]))
        #expect(!EncryptedSessionOptIn.isRequested(arguments: ["Dayline", "--fixtures"]))
        #expect(EncryptedSessionOptIn.isRequested(arguments: ["Dayline", "--encrypted-account-sessions"]))
    }
}

/// The session side: content exposure, closing on sign-out, and the unlock model.
@MainActor
@Suite("Encrypted account session in AccountSession")
struct EncryptedAccountSessionLifecycleTests {
    let fixture = AccountFixture()

    @MainActor
    final class Closes {
        var count = 0
    }

    private func session(
        _ manager: AccountManager, exposure: AccountContentExposure = .allowed,
        open: @escaping AccountSession.OpenRepository
    ) -> AccountSession {
        AccountSession(
            manager: manager,
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost, contentExposure: exposure,
            openRepository: open)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    @Test("Ordinary sessions keep content exposure allowed and offer no unlock")
    func ordinaryExposure() {
        defer { cleanUp() }
        let manager = fixture.manager()
        _ = manager.store(signInResult(access: nil))
        let session = session(manager) { _, _, _ in
            OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        #expect(session.contentExposure == .allowed)
        #expect(session.encryptedSessionStatus == nil)
        #expect(session.makeEncryptedUnlock() == nil)
    }

    @Test("Signing in again as an encrypted account changes the repository and privacy before publication")
    func upgradedLogin() async throws {
        defer { cleanUp() }
        let manager = fixture.manager()
        var login = signInResult(access: nil, userID: "u")
        login.account.encryptionEnabled = false
        let id = manager.store(login).account.id
        var opened = [Bool]()
        let session = session(manager) { account, _, _ in
            opened.append(account.account.encryptionEnabled == true)
            return OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        var published = [AccountContentExposure]()
        session.onRepositoryChange = { [weak session] repository in
            if repository != nil, let session { published.append(session.contentExposure) }
        }
        #expect(session.contentExposure == .allowed)
        login.account.encryptionEnabled = true
        session.gate.onSignedIn?(login)
        #expect(session.isAccountDataPending)
        #expect(session.gate.isOpeningDatabase)
        await session.waitUntilOpened()
        #expect(!session.gate.isOpeningDatabase)
        #expect(session.repository != nil)
        #expect(await eventually { session.repository != nil && !session.isInTransition })
        #expect(session.account?.id == id)
        #expect(opened == [false, true])
        #expect(published == [.restricted])
        #expect(session.contentExposure == .restricted)
        #expect(!session.contentExposure.showsAccountContent(at: nil))
    }

    @Test("Sign-out during an encryption upgrade prevents the queued open")
    func signOutDuringUpgrade() async throws {
        defer { cleanUp() }
        let manager = fixture.manager()
        var login = signInResult(access: nil, userID: "u")
        login.account.encryptionEnabled = false
        _ = manager.store(login)
        var opens = 0
        let session = session(manager) { _, _, _ in
            opens += 1
            return OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        login.account.encryptionEnabled = true
        session.gate.onSignedIn?(login)
        #expect(session.gate.isOpeningDatabase)
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(await eventually { !session.isInTransition })
        #expect(opens == 1)
        #expect(session.account == nil)
        #expect(session.repository == nil)
        #expect(!session.gate.isOpeningDatabase)
        #expect(!session.isAccountDataPending)
    }

    @Test("Reauthentication removes pinned project names before the encrypted database opens, even if it fails")
    func upgradeClearsPins() async throws {
        defer { cleanUp() }
        let manager = fixture.manager()
        var login = signInResult(access: nil, userID: "u")
        login.account.encryptionEnabled = false
        let stored = manager.store(login).account
        let session = session(manager) { account, _, _ in
            if account.account.encryptionEnabled == true { throw DatabaseUnavailable(.openFailed) }
            return OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        let file = ServerFavoritesFile(fileURL: fixture.directory.appendingPathComponent("pins.json"))
        let favorites = ServerFavorites(store: file)
        favorites.reconcile(accounts: session.enrolledAccounts)
        let project = Project(id: "p", name: "private-name-sentinel")
        favorites.toggle(account: stored, project: project, workspace: nil)
        let name = Data(project.name.utf8)
        try #require(file.load()?.range(of: name) != nil)
        session.onRepositoryChange = { [weak session] _ in
            guard let session, session.integrationAccounts != nil else { return }
            favorites.reconcile(accounts: session.enrolledAccounts)
        }
        login.account.encryptionEnabled = true
        session.gate.onSignedIn?(login)
        #expect(session.isAccountDataPending)
        #expect(session.gate.isOpeningDatabase)
        await session.waitUntilOpened()
        #expect(!session.gate.isOpeningDatabase)
        #expect(session.databaseUnavailable != nil)
        #expect(await eventually { session.databaseUnavailable != nil && !session.isInTransition })
        #expect(try file.load()?.range(of: name) == nil)
    }

    @Test("An opt-in session is restricted for every account and state, also signed out")
    func restrictedExposure() async {
        defer { cleanUp() }
        let manager = fixture.manager()
        let session = session(manager, exposure: .restricted) { _, _, _ in
            OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
        #expect(session.contentExposure == .restricted)
        session.gate.onSignedIn?(signInResult(access: nil))
        #expect(await eventually { session.repository != nil })
        #expect(session.contentExposure == .restricted)
    }

    @Test("Sign-out and another account close what was opened beside the repository, once")
    func closeOnSignOutAndSwitch() async throws {
        defer { cleanUp() }
        let manager = fixture.manager()
        _ = manager.store(signInResult(access: nil))
        let closes = Closes()
        let session = session(manager) { _, _, _ in
            OpenedRepository(
                repository: FixtureRepository(projects: [], tasks: []),
                close: { await MainActor.run { closes.count += 1 } })
        }
        #expect(session.repository != nil)
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(await eventually { closes.count == 1 && !session.isInTransition })

        session.gate.onSignedIn?(signInResult(token: "ot_second-not-real", access: nil, userID: "user-2"))
        #expect(await eventually { session.repository != nil && !session.isInTransition })
        session.gate.onSignedIn?(signInResult(token: "ot_third-not-real", access: nil, userID: "user-3"))
        #expect(await eventually { closes.count == 2 })
        #expect(await staysTrue { closes.count == 2 })
    }

    @Test("A real encrypted session reports its status, unlocks through its own transport and closes at sign-out")
    func encryptedSessionLifecycle() async throws {
        defer { cleanUp() }
        let manager = fixture.manager()
        let stored = manager.store(signInResult(access: nil, userID: "u")).account
        let wire = ScriptedTransport()
        wire.on("/api/v1/health", Answer.health())
        wire.on("/api/v1/me", Answer.json(200, EncryptedAccountSessionTests.encrypted))
        let config = try #require(ServerConfiguration(baseURL: liveServer.url))
        let client = OpenTodoClient(
            server: config, transport: wire, auth: OpenTodoTokenAuth(token: .init(liveToken)),
            environment: testEnvironment)
        let credentials = fixture.credentials
        var gates: [EncryptedSessionTransport] = []
        let session = session(manager, exposure: .restricted) { account, _, _ in
            var made: EncryptedSessionTransport?
            let repository = try LiveRepository.accountBound(
                store: try SQLiteLocalStore.inMemory(), accountID: account.id.rawValue, client: client,
                userID: UserID("u"), options: LiveRepository.Options(autoSync: false)
            ) { database in
                let gate = try EncryptedSessionTransport(
                    account: account, client: client, credentials: credentials, database: database)
                made = gate
                return gate
            }
            let gate = try #require(made)
            gates.append(gate)
            return OpenedRepository.encrypted(repository, gate: gate, client: client)
        }
        let gate = try #require(gates.first)
        #expect(gate.owner == stored.id)
        // The launch trigger may already have found the account locked; nothing was sent.
        let status = try #require(session.encryptedSessionStatus)
        #expect([.verifying, .locked].contains(status))
        let model = try #require(session.makeEncryptedUnlock())
        #expect(model.account == stored.id)
        #expect(session.encryptedTransport(for: AccountID(rawValue: "another")) == nil)
        #expect(session.encryptedTransport(for: stored.id) === gate.unlocking)

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.encryptedSessionStatus == nil)
        #expect(session.makeEncryptedUnlock() == nil)
        #expect(await eventually { gate.currentStatus == .blocked(.closed) && !session.isInTransition })
        #expect(session.encryptedTransport(for: stored.id) == nil)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }
}
#endif
