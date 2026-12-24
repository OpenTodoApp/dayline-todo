#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

@Suite("Encrypted account transport")
struct EncryptedAccountTransportTests {
    private typealias Session = EncryptedAccountTransport
    private let owner = AccountID(rawValue: "home")
    private let recovery = UnlockSecret.recovery(
        "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG")
    private let profile = #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":2}}"#
    private let wire = ScriptedTransport()
    private let store = InMemoryCredentialStore()

    private func session(
        _ id: AccountID, database: any LocalStore = InMemoryLocalStore(deviceID: "d"), boundTo: AccountID? = nil,
        credentials: (any CredentialStore)? = nil, ledger: ContentKeyLedger = .shared
    ) throws -> Session {
        let config = try #require(ServerConfiguration(baseURL: liveServer.url))
        let account = SignedInAccount(server: liveServer, connectionMode: .tunnelOnly, userID: "u")
        let client = OpenTodoClient(server: config, transport: wire, auth: OpenTodoTokenAuth(token: .init(liveToken)))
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
        return try Session(
            account: StoredAccount(id: id, account: account, signedInAt: Date()), client: client,
            credentials: credentials ?? store,
            outbox: EncryptedOutbox(accountID: (boundTo ?? id).rawValue, server: liveServer.url, store: database),
            ledger: ledger)
    }

    /// The same SQLite schema, pending values and checkpoint the planner leaves for exchange.
    private func planned(_ request: SyncRequest, shared: Bool = false) async throws -> SQLiteLocalStore {
        let database = try SQLiteLocalStore.inMemory()
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: request.device, cursor: request.cursor))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            if shared {
                try tx.setSyncMetadata(JSONEncoder().encode(["s"]), for: "shared_projects")
                let membership = ProjectMembership(projectID: "s", role: ProjectRole("editor"))
                try tx.setSyncMetadata(JSONEncoder().encode([membership]), for: "memberships")
            }
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "project_id",
                    value: try JSONEncoder().encode(shared ? JSONValue.string("s") : .null), ts: 1, device: "d"))
            for op in request.ops {
                _ = try tx.insertPendingOp(
                    PendingOp(
                        id: OpID(op.id), entity: EntityRef(kind: EntityKind(rawValue: op.entity), id: op.entityId),
                        field: op.field, value: try JSONEncoder().encode(op.value), ts: op.ts, device: op.device,
                        createdAt: Date()))
            }
            try tx.markOpsSent(request.ops.map { OpID($0.id) })
        }
        return database
    }

    private func change(_ field: String, _ value: JSONValue) -> SyncOp {
        SyncOp(id: "op-\(field)", entity: "task", entityId: "t1", field: field, value: value, ts: 1, device: "d")
    }

    private var request: SyncRequest {
        SyncRequest(
            device: "d", cursor: 9,
            ops: [
                change("title", .string("Private dentist visit")),
                change("description", .string("Confidential appointment")),
                change("origin", .object(["url": .string("https://secret.example.test")])),
                change("location", .object(["name": .string("Private address")])),
                change("priority", .number(2)),
                change("fields.cost", .number(12)),
                change("fields.note", .string("Hidden note")),
                change("fields.empty", .string("")),
            ])
    }

    @Test("Dropping a verified unlock never writes or removes a pre-existing key")
    func abandonedUnlock() async throws {
        let session = try session(owner)
        _ = try await session.prepareUnlock(recovery, for: owner)
        #expect(store.itemCount == 0)
        try await session.unlock(recovery)
        let before = try store.credential(.contentKey, for: owner)
        _ = try await session.prepareUnlock(recovery, for: owner)
        #expect(try store.credential(.contentKey, for: owner) == before)
    }

    @Test("Prepared keys are single-use and expire on lock, replacement or sign-out")
    func staleUnlock() async throws {
        let session = try session(owner)
        let old = try await session.prepareUnlock(recovery, for: owner)
        let newer = try await session.prepareUnlock(recovery, for: owner)
        await #expect(throws: Session.Failure.locked) { try await old() }
        #expect(store.itemCount == 0)
        try await newer()
        await #expect(throws: Session.Failure.locked) { try await newer() }
        #expect(store.itemCount == 1)
        let beforeLock = try await session.prepareUnlock(recovery, for: owner)
        try await session.lock()
        await #expect(throws: Session.Failure.locked) { try await beforeLock() }
        let beforeRemoval = try await session.prepareUnlock(recovery, for: owner)
        try await session.close()
        await #expect(throws: Session.Failure.locked) { try await beforeRemoval() }
        #expect(store.itemCount == 0)
    }

    @Test("The screen refuses a mismatched account before sending a request")
    @MainActor
    func wrongSession() async throws {
        let session = try session(owner)
        let model = AccountUnlockModel(
            account: AccountID(rawValue: "work"), connection: EncryptedAccountUnlock(transport: { _ in session }))
        model.passphrase = "not a real passphrase"
        await model.submit()
        #expect(model.failure == .wrongAccount)
        #expect(wire.requests(to: "/api/v1/me").isEmpty)
        #expect(store.itemCount == 0)
    }

    @Test("The screen only confirms an unlock after the credential store accepts the key")
    @MainActor
    func storageFailure() async throws {
        let session = try session(owner)
        let model = AccountUnlockModel(
            account: owner, connection: EncryptedAccountUnlock(transport: { _ in session }))
        guard case let .recovery(text) = recovery else { return }
        model.choose(.recoveryKey)
        model.recoveryKey = text
        store.setFailure(.keychain(status: -25308))
        await model.submit()
        #expect(model.failure == .unexpected)
        #expect(model.phase == .entering)
        #expect(store.itemCount == 0)
        store.setFailure(nil)
        await model.submit()
        #expect(model.phase == .unlocked)
        #expect(model.recoveryKey.isEmpty)
        #expect(store.itemCount == 1)
    }

    @Test("The sync body contains ciphertext, public metadata and the original operation IDs on every retry")
    func roundTrip() async throws {
        let database = try await planned(request)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        wire.on(
            "/api/v1/sync",
            { request in
                let data = try #require(request.body)
                let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let ops = try #require(json["ops"] as? [[String: Any]])
                let reply = try JSONSerialization.data(withJSONObject: ["cursor": 10, "serverTime": 100, "ops": ops])
                return HTTPResponse(
                    statusCode: 200, headers: ["content-type": "application/json"], body: reply, url: request.url)
            })
        let original = request
        for _ in 0..<2 {
            let response = try await transport.exchange(original)
            #expect(response.ops == original.ops)
        }
        let sent = wire.requests(to: "/api/v1/sync")
        #expect(sent.count == 2)
        for attempt in sent {
            let data = try #require(attempt.body)
            let body = String(decoding: data, as: UTF8.self)
            for privateValue in [
                "Private dentist visit", "Confidential appointment", "secret.example.test", "Private address",
                "Hidden note",
            ] {
                #expect(!body.contains(privateValue))
            }
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let ops = try #require(json["ops"] as? [[String: Any]])
            #expect(ops.compactMap { $0["id"] as? String } == original.ops.map(\.id))
            #expect(ops.compactMap { $0["value"] as? String }.filter { $0.hasPrefix("enc:v1:") }.count == 5)
            #expect(ops[4]["value"] as? Int == 2)
        }
        #expect(try store.accountsWithCredentials() == [owner])
        try await transport.lock()
        #expect(store.itemCount == 0)
    }

    @Test("A failed upload is not repeated by the client; the next exchange checks the account first", arguments: 0..<2)
    func failedUpload(failure: Int) async throws {
        let failures: [(ScriptedTransport.Handler, AppError)] = [
            (Answer.openTodoError(503, "busy"), .server(statusCode: 503)),
            ({ _ in throw URLError(.timedOut) }, .timeout()),
        ]
        let (reply, error) = failures[failure]
        let transport = try session(owner, database: try await planned(request))
        try await transport.unlock(recovery)
        wire.on("/api/v1/sync", reply, Answer.json(200, #"{"applied":8,"cursor":10,"serverTime":100,"ops":[]}"#))
        await #expect(throws: error) { _ = try await transport.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").count == 1)
        #expect(try await transport.exchange(request).cursor == 10)
        #expect(wire.requests(to: "/api/v1/sync").count == 2)
        #expect(wire.requests(to: "/api/v1/me").count == 3, "One read by the unlock, one by each exchange")
    }

    @Test(
        "No upload after an account switch, a change to the key record or a missing flag",
        arguments: [
            #"{"user":{"id":"other"},"encryption":{"enabled":true,"keyVersion":2}}"#,
            #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#,
            #"{"user":{"id":"u"},"encryption":{"enabled":false}}"#,
            #"{"user":{"id":"u"}}"#,
        ])
    func revalidate(_ changed: String) async throws {
        let transport = try session(owner)
        try await transport.unlock(recovery)
        wire.on("/api/v1/me", Answer.json(200, changed))
        await #expect(throws: Session.Failure.self) { _ = try await transport.exchange(request) }
        #expect(wire.requests(to: "/api/v1/me").count == 2, "One read by the unlock, one by the exchange")
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    // MARK: - A profile the session already read

    private func answer(_ json: String) throws -> MeResponse {
        try JSONDecoder().decode(MeResponse.self, from: Data(json.utf8))
    }

    @Test("A handed-over profile serves only its own exchange; the next one without it reads the profile again")
    func handedOverProfile() async throws {
        let database = try await planned(request)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        #expect(wire.requests(to: "/api/v1/me").count == 1)
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":8,"cursor":10,"serverTime":100,"ops":[]}"#))
        let ticket = await transport.sessionID
        _ = try await transport.exchange(request, observation: nil, session: ticket, profile: try answer(profile))
        #expect(wire.requests(to: "/api/v1/me").count == 1)
        #expect(wire.requests(to: "/api/v1/sync").count == 1)
        _ = try await transport.exchange(request)
        #expect(wire.requests(to: "/api/v1/me").count == 2)
        #expect(wire.requests(to: "/api/v1/sync").count == 2)
        // Nothing remembers the accepted answers: a changed account stops the next exchange.
        wire.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#))
        await #expect(throws: Session.Failure.profileChanged) { _ = try await transport.exchange(request) }
        #expect(wire.requests(to: "/api/v1/me").count == 3)
        #expect(wire.requests(to: "/api/v1/sync").count == 2)
    }

    @Test(
        "A handed-over profile passes the same checks as an own read, and no second read can rescue it",
        arguments: [
            (#"{"user":{"id":"other"},"encryption":{"enabled":true,"keyVersion":2}}"#, .wrongAccount),
            (#"{"encryption":{"enabled":true,"keyVersion":2}}"#, .wrongAccount),
            (#"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#, .profileChanged),
            (#"{"user":{"id":"u"},"encryption":{"enabled":true}}"#, .profileChanged),
            (#"{"user":{"id":"u"},"encryption":{"enabled":false}}"#, .profileChanged),
            (#"{"user":{"id":"u"}}"#, .profileChanged),
        ] as [(String, EncryptedAccountTransport.Failure)])
    func refusedHandover(_ json: String, _ failure: EncryptedAccountTransport.Failure) async throws {
        let transport = try session(owner, database: try await planned(request))
        try await transport.unlock(recovery)
        let ticket = await transport.sessionID
        let changed = try answer(json)
        // The server would still answer with the valid profile.
        await #expect(throws: failure) {
            _ = try await transport.exchange(request, observation: nil, session: ticket, profile: changed)
        }
        #expect(wire.requests(to: "/api/v1/me").count == 1, "Only the unlock read the profile")
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("A valid handed-over profile cannot replace a current ticket or a usable key")
    func handoverNeedsSession() async throws {
        let transport = try session(owner, database: try await planned(request))
        let valid = try answer(profile)
        let beforeUnlock = await transport.sessionID
        await #expect(throws: Session.Failure.locked) {
            _ = try await transport.exchange(request, observation: nil, session: beforeUnlock, profile: valid)
        }
        try await transport.unlock(recovery)
        await #expect(throws: Session.Failure.locked) {
            _ = try await transport.exchange(request, observation: nil, session: beforeUnlock, profile: valid)
        }
        try await transport.lock()
        let afterLock = await transport.sessionID
        await #expect(throws: Session.Failure.locked) {
            _ = try await transport.exchange(request, observation: nil, session: afterLock, profile: valid)
        }
        try await transport.unlock(recovery)
        let unlocked = await transport.sessionID
        store.setFailure(.keychain(status: -25308))
        await #expect(throws: CredentialStoreError.self) {
            _ = try await transport.exchange(request, observation: nil, session: unlocked, profile: valid)
        }
        store.setFailure(nil)
        ContentKeyLedger.shared.retire(owner, in: store)
        await #expect(throws: Session.Failure.locked) {
            _ = try await transport.exchange(request, observation: nil, session: unlocked, profile: valid)
        }
        #expect(wire.requests(to: "/api/v1/me").count == 2, "Only the two unlocks read the profile")
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("Locked, unavailable and removed accounts cannot borrow another account's key")
    func isolation() async throws {
        let home = try session(owner)
        let work = try session(AccountID(rawValue: "work"))
        try await home.unlock(recovery)
        await #expect(throws: Session.Failure.locked) { _ = try await work.exchange(request) }
        try await work.unlock(recovery)
        #expect(store.itemCount == 2)
        try store.removeAll(for: owner)
        await #expect(throws: Session.Failure.locked) { _ = try await home.exchange(request) }
        #expect(store.itemCount == 1)
        store.setFailure(.keychain(status: -25308))
        await #expect(throws: CredentialStoreError.self) { _ = try await work.exchange(request) }
        store.setFailure(nil)
        try await work.close()
        await #expect(throws: Session.Failure.locked) { try await work.unlock(recovery) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(store.itemCount == 0)
    }

    @Test("A failed key deletion leaves the session locked even after Keychain access returns")
    func interruptedLock() async throws {
        let transport = try session(owner)
        try await transport.unlock(recovery)
        store.setFailure(.keychain(status: -25308))
        await #expect(throws: CredentialStoreError.self) { try await transport.lock() }
        store.setFailure(nil)
        await #expect(throws: Session.Failure.locked) { _ = try await transport.exchange(request) }
        try await transport.lock()
        #expect(store.itemCount == 0)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("A failed removal at sign-out keeps the reopened account locked and retries the removal")
    func failedRemovalOnReopen() async throws {
        let first = try session(owner)
        try await first.unlock(recovery)
        store.setFailure(.keychain(status: -25308))
        await #expect(throws: CredentialStoreError.self) { try await first.close() }
        store.setFailure(nil)
        // The Keychain refused everything, so the old key is still there.
        #expect(store.itemCount == 1)
        let reopened = try session(owner)
        await #expect(throws: Session.Failure.locked) { _ = try await reopened.exchange(request) }
        #expect(store.itemCount == 0)
        await #expect(throws: Session.Failure.locked) { _ = try await reopened.exchange(request) }
        try await reopened.unlock(recovery)
        #expect(store.itemCount == 1)
        #expect(try store.credential(.contentKey, for: owner) != ContentKeyLedger.tombstone)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("A previous session's key cannot unlock a relaunch even if the entire Keychain was unavailable")
    func unavailableAtCloseAndRelaunch() async throws {
        let first = try session(owner, ledger: ContentKeyLedger())
        try await first.unlock(recovery)
        store.setFailure(.keychain(status: -25308))
        await #expect(throws: CredentialStoreError.self) { try await first.close() }
        store.setFailure(nil)
        try #require(store.itemCount == 1)
        let relaunched = try session(owner, ledger: ContentKeyLedger())
        #expect(try await !relaunched.hasSessionKey())
        await #expect(throws: Session.Failure.locked) { _ = try await relaunched.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        try await relaunched.unlock(recovery)
        #expect(try await relaunched.hasSessionKey())
        try await relaunched.close()
        #expect(store.itemCount == 0)
    }

    @Test("An interrupted deletion leaves a tombstone that keeps the next launch locked")
    func tombstoneAfterRelaunch() async throws {
        let keychain = RemovalFailingStore()
        let first = try session(owner, credentials: keychain, ledger: ContentKeyLedger())
        try await first.unlock(recovery)
        keychain.failsRemoval = true
        await #expect(throws: CredentialStoreError.self) { try await first.close() }
        #expect(try keychain.credential(.contentKey, for: owner) == ContentKeyLedger.tombstone)
        // A new process: nothing in memory remembers the failed removal.
        let relaunched = try session(owner, credentials: keychain, ledger: ContentKeyLedger())
        await #expect(throws: Session.Failure.locked) { _ = try await relaunched.exchange(request) }
        #expect(try keychain.credential(.contentKey, for: owner) == ContentKeyLedger.tombstone)
        try await relaunched.unlock(recovery)
        #expect(try keychain.credential(.contentKey, for: owner) != ContentKeyLedger.tombstone)
        keychain.failsRemoval = false
        try await relaunched.close()
        #expect(try keychain.credential(.contentKey, for: owner) == nil)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("Removing a missing key leaves no tombstone behind, even when the deletion fails")
    func noTombstoneWithoutKey() async throws {
        let keychain = RemovalFailingStore()
        let transport = try session(owner, credentials: keychain, ledger: ContentKeyLedger())
        keychain.failsRemoval = true
        await #expect(throws: CredentialStoreError.self) { try await transport.close() }
        #expect(try keychain.credential(.contentKey, for: owner) == nil)
    }

    @Test("An expired session cannot store, use or remove the key of a newer session of the account")
    func expiredSession() async throws {
        let old = try session(owner)
        let prepared = try await old.prepareUnlock(recovery, for: owner)
        let newer = try session(owner)
        await #expect(throws: Session.Failure.locked) { try await prepared() }
        #expect(store.itemCount == 0)
        await #expect(throws: Session.Failure.locked) { _ = try await old.prepareUnlock(recovery, for: owner) }
        try await newer.unlock(recovery)
        let key = try #require(try store.credential(.contentKey, for: owner))
        await #expect(throws: Session.Failure.locked) { _ = try await old.exchange(request) }
        try await old.lock()
        try await old.close()
        #expect(try store.credential(.contentKey, for: owner) == key)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) { _ = try await newer.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("A late close of the previous session still removes the key it left for a reopened session")
    func lateClose() async throws {
        let old = try session(owner)
        try await old.unlock(recovery)
        let reopened = try session(owner)
        #expect(try await !reopened.hasSessionKey())
        try await old.close()
        #expect(store.itemCount == 0)
        await #expect(throws: Session.Failure.locked) { _ = try await reopened.exchange(request) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("Sign-out expires every session of the account before its close runs")
    func retiredAtSignOut() async throws {
        let transport = try session(owner)
        try await transport.unlock(recovery)
        let prepared = try await transport.prepareUnlock(recovery, for: owner)
        ContentKeyLedger.shared.retire(owner, in: store)
        await #expect(throws: Session.Failure.locked) { try await prepared() }
        await #expect(throws: Session.Failure.locked) { _ = try await transport.exchange(request) }
        await #expect(throws: Session.Failure.locked) { try await transport.unlock(recovery) }
        try await transport.close()
        #expect(store.itemCount == 0)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("Duplicate operation IDs cannot reuse another operation's scope")
    func duplicateIDs() async throws {
        let database = try await planned(request)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        var batch = request
        batch.ops[1].id = batch.ops[0].id
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) { _ = try await transport.exchange(batch) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("The account transport rejects a database bound to a different local account")
    func differentAccount() {
        #expect(throws: Session.Failure.wrongAccount) {
            _ = try session(owner, boundTo: AccountID(rawValue: "work"))
        }
    }

    @Test("A changed op, stale checkpoint or foreign device cannot reuse the original scope")
    func replacedOperation() async throws {
        let database = try await planned(request)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        let before = try await database.pendingOps(.all, limit: nil)
        var changed = request
        changed.ops[0].value = .string("Replacement")
        var stale = request
        stale.cursor += 1
        var foreign = request
        foreign.device = "another-installation"
        for attempt in [changed, stale, foreign] {
            await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
                _ = try await transport.exchange(attempt)
            }
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await database.pendingOps(.all, limit: nil) == before)
        #expect(try await database.syncCheckpoint().cursor == request.cursor)
    }

    @Test("Cached sharing alone cannot authorize disclosing an offline edit in plaintext")
    func cachedSharing() async throws {
        let database = try await planned(request, shared: true)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        await #expect(throws: SyncPreflightError.refreshMemberships) {
            _ = try await transport.exchange(request)
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test(
        "SQLite refreshes sharing before sending and refuses missing or changed permissions",
        arguments: ["editor", "viewer", "future-role", "missing", "transferred", "restored"])
    func sharedRefresh(_ scenario: String) async throws {
        let database = try SQLiteLocalStore.inMemory()
        let transport = try session(owner, database: database)
        let account = transport.intentAccount
        let title = "Written for the shared project"
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9, generation: "original"))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(JSONCoding.encode(["s"]), for: "shared_projects")
            let member = ProjectMembership(projectID: "s", role: .editor, ownerID: "creator")
            try tx.setSyncMetadata(JSONCoding.encode([member]), for: "memberships")
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "project_id", value: JSONCoding.encode("s"), ts: 1, device: "d"))
            let date = Date()
            let ops = try tx.enqueue(
                [LocalOp(entity: .task("t1"), field: "title", value: JSONCoding.encode(title))],
                commandID: nil, now: date)
            try SharedIntentLedger.record(ops.map(\.id), in: "s", origin: .shared, account: account, at: date, tx: tx)
        }
        try await transport.unlock(recovery)
        let role = ["viewer", "future-role"].contains(scenario) ? scenario : "editor"
        let ownerID = scenario == "transferred" ? "replacement" : "creator"
        let generation = scenario == "restored" ? "replacement" : "original"
        var refresh: [String: Any] = [
            "applied": 0, "cursor": 10, "serverTime": 100, "ops": [], "generation": generation,
        ]
        if scenario != "missing" {
            refresh["memberships"] = [["projectId": "s", "role": role, "ownerId": ownerID]]
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: refresh), as: UTF8.self)
        let followUp = scenario == "restored"
            ? json
            : #"{"applied":1,"cursor":11,"serverTime":100,"ops":[],"generation":"original"}"#
        wire.on("/api/v1/sync", Answer.json(200, json), Answer.json(200, followUp))
        let engine = SyncEngine(store: database, transport: transport, configuration: .init(automaticSync: false))
        let report = await engine.sync()
        let sent = wire.requests(to: "/api/v1/sync")
        let first = try #require(sent.first?.body)
        let initial = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect((initial["ops"] as? [Any])?.isEmpty == true)
        #expect(!String(decoding: first, as: UTF8.self).contains(title))
        if scenario == "editor" {
            #expect(report.outcome == .completed)
            #expect(report.opsSent == 1)
            #expect(sent.count == 2)
            let body = try #require(sent.last?.body)
            #expect(String(decoding: body, as: UTF8.self).contains(title))
            #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
            #expect(try await database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        } else {
            #expect(sent.count == (scenario == "restored" ? 2 : 1))
            if scenario == "restored" {
                let body = try #require(sent.last?.body)
                let fresh = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(fresh["cursor"] as? Int == 0)
                #expect((fresh["ops"] as? [Any])?.isEmpty == true)
                #expect(!String(decoding: body, as: UTF8.self).contains(title))
            }
            #expect(report.opsSent == 0)
            #expect(try await database.pendingOps(.all, limit: nil).contains { $0.field == "title" })
        }
    }

    @Test("After a server restore a cached reminder cannot block the encrypted pull from zero")
    func restoredWithReminder() async throws {
        let database = try SQLiteLocalStore.inMemory()
        let transport = try session(owner, database: database)
        let title = "Personal appointment"
        let reminder = FieldRegister(
            entity: .reminder("r1"), field: "task_id", value: JSONCoding.encode("t1"), ts: 3, device: "d")
        try await database.write { tx in
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9, generation: "original"))
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
            try tx.setSyncMetadata(Data("[]".utf8), for: "memberships")
            try tx.setSyncMetadata(Data("[]".utf8), for: "shared_projects")
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "project_id", value: JSONCoding.encode(JSONValue.null),
                    ts: 1, device: "d"))
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("t1"), field: "title", value: JSONCoding.encode(title), ts: 2, device: "d"))
            try tx.writeFieldRegister(reminder)
        }
        try await transport.unlock(recovery)
        wire.on(
            "/api/v1/sync",
            Answer.json(
                200, #"{"applied":0,"cursor":1,"serverTime":100,"ops":[],"memberships":[],"generation":"new"}"#),
            Answer.json(
                200, #"{"applied":3,"cursor":2,"serverTime":100,"ops":[],"memberships":[],"generation":"new"}"#))
        let engine = SyncEngine(store: database, transport: transport, configuration: .init(automaticSync: false))
        let report = await engine.sync()
        #expect(report.outcome == .completed)
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await database.read { try $0.fieldRegister(reminder.entity, field: reminder.field) } == reminder)
        let checkpoint = try await database.syncCheckpoint()
        #expect(checkpoint.generation == "new")
        #expect(checkpoint.cursor == 2)
        let requests = wire.requests(to: "/api/v1/sync")
        try #require(requests.count == 2)
        let body = try #require(requests.last?.body)
        let retry = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(retry["cursor"] as? Int == 0)
        let ops = try #require(retry["ops"] as? [[String: Any]])
        #expect(ops.count == 3)
        #expect(ops.filter { $0["entity"] as? String == "task" }.count == 2)
        let sentReminder = try #require(ops.first { $0["entity"] as? String == "reminder" })
        #expect(sentReminder["field"] as? String == "task_id")
        #expect(sentReminder["value"] as? String == "t1")
        let sentTitle = try #require(ops.first { $0["field"] as? String == "title" })
        #expect((sentTitle["value"] as? String)?.hasPrefix("enc:v1:") == true)
        #expect(!String(decoding: body, as: UTF8.self).contains(title))
    }

    @Test("A private change stays pending while locked, then syncs once after unlock")
    func retryFromEngine() async throws {
        var original = request
        original.ops = [original.ops[0]]
        let database = try await planned(original)
        let transport = try session(owner, database: database)
        let engine = SyncEngine(store: database, transport: transport, configuration: .init(automaticSync: false))
        let locked = await engine.sync()
        #expect(locked.outcome == .credentialsUnavailable)
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        let queued = try await database.pendingOps(.sendable, limit: nil)
        #expect(queued.map(\.id.rawValue) == original.ops.map(\.id))
        #expect(try await database.syncCheckpoint().cursor == original.cursor)
        try await transport.unlock(recovery)
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":1,"cursor":10,"serverTime":100,"ops":[]}"#))
        let completed = await engine.sync()
        #expect(completed.outcome == .completed)
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await database.syncCheckpoint().cursor == 10)
        let sent = wire.requests(to: "/api/v1/sync")
        #expect(sent.count == 1)
        let data = try #require(sent.first?.body)
        let body = String(decoding: data, as: UTF8.self)
        #expect(body.contains("enc:v1:"))
        #expect(!body.contains("Private dentist visit"))
    }

    @Test("Sealed values over the server limit stay offline", arguments: ["title", "notes_doc"])
    func sealedSize(_ field: String) async throws {
        let count = field == "title" ? 52_000 : 205_000
        var batch = request
        batch.ops = [change(field, .string(String(repeating: "a", count: count)))]
        let database = try await planned(batch)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        await #expect(throws: EncryptedExchange.Failure.valueTooLarge) { _ = try await transport.exchange(batch) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await database.pendingOps(.sendable, limit: nil).count == 1)
    }

    @Test("Individually valid fields that exceed the request budget together stay queued")
    func sealedBatchSize() async throws {
        var batch = request
        let value = String(repeating: "a", count: 48_000)
        batch.ops = (0..<32).map { change("fields.note\($0)", .string(value)) }
        let originalSize = try JSONEncoder().encode(batch).count
        try #require(originalSize < SyncEngineConfiguration().bytesPerRequest)
        let database = try await planned(batch)
        let transport = try session(owner, database: database)
        try await transport.unlock(recovery)
        await #expect(throws: SyncPreflightError.bodyTooLarge) { _ = try await transport.exchange(batch) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
        #expect(try await database.pendingOps(.sendable, limit: nil).count == batch.ops.count)
        #expect(try await database.syncCheckpoint().cursor == batch.cursor)

        // Force an optimistic first plan. Only the two replanned halves reach the wire.
        wire.on("/api/v1/sync", Answer.json(200, #"{"applied":16,"cursor":10,"serverTime":100,"ops":[]}"#))
        let engine = SyncEngine(
            store: database, transport: transport,
            configuration: .init(bytesPerRequest: 4_000_000, automaticSync: false))
        let report = await engine.sync()
        #expect(report.outcome == .completed)
        #expect(report.opsSent == batch.ops.count)
        let requests = wire.requests(to: "/api/v1/sync")
        #expect(requests.count == 2)
        let ids = try requests.flatMap { request -> [String] in
            let data = try #require(request.body)
            #expect(data.count <= SyncEngineConfiguration.defaultBytesPerRequest)
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let ops = try #require(json["ops"] as? [[String: Any]])
            return ops.compactMap { $0["id"] as? String }
        }
        #expect(ids == batch.ops.map(\.id))
        #expect(try await database.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("Missing scope, unknown writes and invalid object content never start an upload")
    func failClosed() async throws {
        let blocked = try session(owner)
        try await blocked.unlock(recovery)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) { _ = try await blocked.exchange(request) }
        for op in [change("new_field", .string("confidential")), change("origin", .string("enc:v9:opaque"))] {
            var batch = request
            batch.ops = [batch.ops[0], op]
            let database = try await planned(batch)
            let known = try session(owner, database: database)
            try await known.unlock(recovery)
            await #expect(throws: EncryptedExchange.Failure.self) { _ = try await known.exchange(batch) }
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }
}

/// A Keychain stand-in whose deletions can fail while reads and writes still work: a
/// removal cut short between overwriting and deleting the item. Synthetic values only.
private final class RemovalFailingStore: CredentialStore {
    private let base = InMemoryCredentialStore()
    private let failing = Mutex(false)

    var failsRemoval: Bool {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }

    func credential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) -> StoredCredential? {
        try base.credential(kind, for: account)
    }

    func setCredential(
        _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) {
        try base.setCredential(credential, kind, for: account)
    }

    func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
        if failsRemoval { throw .keychain(status: -25308) }
        try base.removeCredential(kind, for: account)
    }

    func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
        try base.accountsWithCredentials()
    }
}
#endif
