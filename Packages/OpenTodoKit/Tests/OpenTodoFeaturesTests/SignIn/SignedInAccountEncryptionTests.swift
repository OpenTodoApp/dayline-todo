import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// ``SignedInAccount/encryptionEnabled`` (issue #81): recorded from the sign-in's verified
/// `GET /api/v1/me`, decoded from profiles of earlier builds, and sticky once `true`.
@Suite("SignedInAccount encryption flag")
struct SignedInAccountEncryptionTests {
    let fixture = AccountFixture()
    let registry = FlakyRegistry()

    func manager(multiple: Bool = false) -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            removeFolder: AccountManager.removeFolderFromDisk, allowsMultipleAccounts: multiple)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    func result(encryption: Bool?, userID: String? = "user-1", token: String = liveToken) -> SignInResult {
        var result = signInResult(token: token, access: nil, userID: userID)
        result.account.encryptionEnabled = encryption
        return result
    }

    // MARK: - Sign-in

    @Test(
        "The sign-in records what the verified me said, and only true shows the notice",
        arguments: [
            (#","encryption":{"enabled":true,"keyVersion":1}"#, true as Bool?),
            (#","encryption":{"enabled":false}"#, false as Bool?),
            ("", nil as Bool?),
        ])
    @MainActor
    func signInRecordsFlag(encryption: String, expected: Bool?) async throws {
        let transport = ScriptedTransport()
        transport.on("/api/v1/health", Answer.health())
        transport.on(
            "/api/v1/me", Answer.json(200, #"{"user":{"id":"user-1"},"auth":{"scope":"full"}\#(encryption)}"#))
        let service = LiveSignInService(
            transport: transport, presenter: ScriptedPresenter(), environment: testEnvironment)
        let model = SignInModel(service: service, defaultServer: liveHost)
        var finished: [SignedInAccount] = []
        model.onFinish = { finished.append($0.account) }
        await model.submitServer()
        model.apiToken = liveToken
        await model.submitAPIToken()
        try #require(model.step == .done)
        #expect(model.result?.account.encryptionEnabled == expected)
        #expect(model.showsEncryptionNotice == (expected == true))
        model.finish()
        #expect(finished.map(\.encryptionEnabled) == [expected])
    }

    // MARK: - Storing

    @Test("Codable: the flag round-trips, nil writes nothing, and an earlier build's profile decodes as unknown")
    func coding() throws {
        for flag in [true, false] as [Bool?] {
            let account = result(encryption: flag).account
            let decoded = try JSONDecoder().decode(SignedInAccount.self, from: JSONEncoder().encode(account))
            #expect(decoded == account)
            #expect(decoded.encryptionEnabled == flag)
        }
        let unknown = try JSONEncoder().encode(result(encryption: nil).account)
        #expect(!String(decoding: unknown, as: UTF8.self).contains("encryptionEnabled"))
        let legacy = #"""
            {"accountName":"Alex Example","connectionMode":"tunnelOnly","serverVersion":"1.15.0",
             "server":{"url":"https:\/\/todo.example.test"},"userID":"user-1"}
            """#
        let decoded = try JSONDecoder().decode(SignedInAccount.self, from: Data(legacy.utf8))
        #expect(decoded.encryptionEnabled == nil)
        #expect(decoded.userID == "user-1")
    }

    @Test("A stored account list of an earlier build decodes with an unknown flag")
    @MainActor func legacyList() throws {
        let list = try JSONDecoder().decode(AccountList.self, from: Data(SignInKeptTests.listFromBuild1345.utf8))
        let account = try #require(list.accounts.first)
        #expect(account.account.encryptionEnabled == nil)
    }

    @Test("The merge: true is sticky; otherwise the sign-in's answer counts, and silence keeps what was known")
    func merge() {
        let values: [Bool?] = [true, false, nil]
        for known in values {
            for signedIn in values {
                let merged = AccountManager.encryptionEnabled(signedIn: signedIn, known: known)
                if known == true || signedIn == true {
                    #expect(merged == true)
                } else {
                    #expect(merged == (signedIn ?? known))
                }
            }
        }
    }

    @Test("Each flag is stored and read back by the next launch", arguments: [true, false, nil] as [Bool?])
    func stored(flag: Bool?) throws {
        defer { cleanUp() }
        let stored = manager().store(result(encryption: flag)).account
        #expect(stored.account.encryptionEnabled == flag)
        #expect(registry.stored[stored.id]?.account.encryptionEnabled == flag)
        #expect(manager().currentAccount?.account.encryptionEnabled == flag)
    }

    @Test("Signing in again to an encrypted account keeps its ID and true, whatever the server says now")
    func reSignInKeepsTrue() throws {
        defer { cleanUp() }
        let manager = manager()
        let first = manager.store(result(encryption: true)).account
        for answer in [false, nil] as [Bool?] {
            let again = manager.store(result(encryption: answer, token: "ot_again-not-real")).account
            #expect(again.id == first.id, "Its database and unsent changes stay")
            #expect(again.account.encryptionEnabled == true)
            #expect(registry.stored[first.id]?.account.encryptionEnabled == true)
        }
    }

    @Test("Signing in again keeps a known answer when the server says nothing, and takes a new one when it does")
    func reSignInUpdates() throws {
        defer { cleanUp() }
        let manager = manager()
        let first = manager.store(result(encryption: false)).account
        #expect(manager.store(result(encryption: nil)).account.account.encryptionEnabled == false)
        let encrypted = manager.store(result(encryption: true)).account
        #expect(encrypted.id == first.id)
        #expect(encrypted.account.encryptionEnabled == true)
    }

    @Test("Renewing a stored encrypted account (several accounts) keeps true")
    func renewKeepsTrue() throws {
        defer { cleanUp() }
        let manager = manager(multiple: true)
        let first = try manager.add(result(encryption: true)).account
        let renewed = try manager.renew(first.id, with: result(encryption: false)).account
        #expect(renewed.id == first.id)
        #expect(renewed.account.encryptionEnabled == true)
    }

    @Test("Another user replacing an encrypted account gets a new ID and their own flag, never its database")
    func replacementGetsNewID() throws {
        defer { cleanUp() }
        let manager = manager()
        let encrypted = manager.store(result(encryption: true)).account
        let other = manager.store(result(encryption: false, userID: "user-2")).account
        #expect(other.id != encrypted.id)
        #expect(other.account.encryptionEnabled == false)
        let unconfirmed = manager.store(result(encryption: false, userID: nil)).account
        #expect(unconfirmed.id != other.id)
        #expect(unconfirmed.account.encryptionEnabled == false)
    }

    @Test("The Access re-login keeps the account's flag")
    func accessReloginKeepsFlag() async throws {
        defer { cleanUp() }
        let newAccess = accessJWT(exp: 1_765_200_000)
        let fixture = AccountFixture(presenter: ScriptedPresenter(.token(Secret(newAccess))))
        fixture.transport.on("/api/v1/me", Answer.json(200, #"{"user":{"id":"user-1"},"auth":{"scope":"full"}}"#))
        let manager = fixture.manager()
        var encrypted = signInResult()
        encrypted.account.encryptionEnabled = true
        let id = manager.store(encrypted).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        #expect(try await manager.reauthenticateAccess(id))
        #expect(manager.currentAccount?.account.encryptionEnabled == true)
        #expect(try fixture.registry.load()[id]?.account.encryptionEnabled == true)
        try? FileManager.default.removeItem(at: fixture.directory)
    }

    @Test("A sign-in that could not be stored hands its folder back with true kept")
    func unsavedSignInKeepsTrue() throws {
        defer { cleanUp() }
        registry.failLoad(true)
        let unavailable = manager()
        let (memory, problem) = unavailable.store(result(encryption: true))
        #expect(problem == .registry)
        let folder = try #require(unavailable.dataFolder(for: memory.id))
        let mark = try String(contentsOf: folder.unsavedSignIn, encoding: .utf8)
        #expect(mark.contains("encryptionEnabled"))

        registry.failLoad(false)
        let again = manager().store(result(encryption: false)).account
        #expect(again.id == memory.id, "The same user's folder, with its unsent changes, comes back")
        #expect(again.account.encryptionEnabled == true)
    }
}
