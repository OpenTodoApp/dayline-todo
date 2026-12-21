#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoSync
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
        _ id: AccountID, scope: EncryptedExchange.Scope = .personal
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
            account: StoredAccount(id: id, account: account, signedInAt: Date()), client: client, credentials: store
        ) { owner, ops in
            guard owner == id else { throw Session.Failure.wrongAccount }
            return Dictionary(uniqueKeysWithValues: ops.map { ($0.id, scope) })
        }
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
        let transport = try session(owner)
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

    @Test("Duplicate operation IDs cannot reuse another operation's scope")
    func duplicateIDs() async throws {
        let transport = try session(owner)
        try await transport.unlock(recovery)
        var batch = request
        batch.ops[1].id = batch.ops[0].id
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) { _ = try await transport.exchange(batch) }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("Missing scope, unknown writes and invalid object content never start an upload")
    func failClosed() async throws {
        let blocked = try session(owner, scope: .unresolved)
        try await blocked.unlock(recovery)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) { _ = try await blocked.exchange(request) }
        let known = try session(owner)
        for op in [change("new_field", .string("confidential")), change("origin", .string("enc:v9:opaque"))] {
            var batch = request
            batch.ops = [batch.ops[0], op]
            await #expect(throws: EncryptedExchange.Failure.self) { _ = try await known.exchange(batch) }
        }
        #expect(wire.requests(to: "/api/v1/sync").isEmpty)
    }
}
#endif
