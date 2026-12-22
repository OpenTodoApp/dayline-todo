import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issues #54 and #59: an account stored by 1.0 has no ``SignedInAccount/encryptionEnabled``,
/// which kept it out of the combined lists and favorites until its next new token. The
/// server's explicit answer to the account's own client settles it, and nothing less does.
/// Accounts, servers and files are invented; the databases are real SQLite stores.
@MainActor
@Suite("Accounts stored without an encryption flag (issues #54, #59)")
struct LegacyEncryptionFlagTests {
    /// What the opened repositories' own profile checks found, in the order they opened.
    @MainActor
    final class Checks {
        var all: [OrdinaryAccountCheck] = []
    }

    /// `GET /api/v1/me` for the stored user, with `rest` after the token.
    nonisolated static func profile(_ rest: String, id: String = "user-1") -> String {
        #"{"user":{"id":"\#(id)"},"auth":{"method":"token","scope":"full"}\#(rest)}"#
    }

    nonisolated static let ordinary = profile(#","encryption":{"enabled":false}"#)
    /// Answers that settle nothing: they don't say, or they are about nobody, somebody else
    /// or an encrypted account.
    nonisolated static let unconfirmed = [
        profile(""), profile(#","encryption":null"#), profile(#","encryption":{}"#),
        profile(#","encryption":{"enabled":0}"#), profile(#","encryption":{"enabled":"false"}"#),
        profile(#","encryption":{"enabled":false}"#, id: "user-2"),
        profile(#","encryption":{"enabled":false}"#, id: ""),
        #"{"auth":{"scope":"full"},"encryption":{"enabled":false}}"#,
        profile(#","encryption":{"enabled":true,"keyVersion":1}"#),
    ]
    nonisolated static let me = "/api/v1/me"
    nonisolated static let sync = "/api/v1/sync"

    let fixture = AccountFixture()
    let registry: FlakyRegistry
    let checks = Checks()
    /// The account in the list that build 1345 wrote, open and signed in.
    let legacy: AccountID

    init() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let list = try decoder.decode(AccountList.self, from: Data(SignInKeptTests.listFromBuild1345.utf8))
        legacy = try #require(list.currentID)
        registry = FlakyRegistry(list)
        try fixture.credentials.setCredential(
            StoredCredential(value: liveToken, acceptedAt: testNow), .openTodoToken, for: legacy)
        fixture.transport.on("/api/v1/health", Answer.health())
        fixture.transport.on(Self.sync, Answer.json(200, #"{"applied":0,"cursor":5,"serverTime":100,"ops":[]}"#))
    }

    func manager() -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    /// A launch as the app's: the accounts' own databases, clients and sync.
    func launch() -> AccountSession {
        let checks = checks
        return AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            let opened = try OpenedRepository.live(
                databaseAt: try #require(url), client: client, userID: account.account.userID)
            if let check = opened.ordinaryCheck { checks.all.append(check) }
            return opened
        }
    }

    /// Enrols the same user ID on a second server, next to the legacy account, which stays
    /// the open one.
    func addSecondServer(encryption: Bool?) throws -> AccountID {
        var result = signInResult(
            token: "ot_token-b", access: nil, server: try ServerAddress(parsing: "b.example.test"))
        result.account.encryptionEnabled = encryption
        let manager = manager()
        let id = try manager.add(result).account.id
        _ = try manager.select(legacy)
        return id
    }

    /// A new token of the legacy account, whose sign-in reported `encryption`.
    func newSignIn(encryption: Bool?) throws -> SignInResult {
        let server = try #require(registry.stored[legacy]).account.server
        var result = signInResult(token: "ot_new-token-not-real", access: nil, server: server)
        result.account.encryptionEnabled = encryption
        return result
    }

    func flag(_ id: AccountID, in session: AccountSession) -> Bool? {
        session.enrolledAccounts.first { $0.id == id }?.account.encryptionEnabled
    }

    func storedFlag(_ id: AccountID) -> Bool? { registry.stored[id]?.account.encryptionEnabled }

    func requests(_ path: String) -> Int { fixture.transport.requests(to: path).count }

    // MARK: - Confirmed

    @Test("The first sync settles a 1.0 account: combined lists and favorites open up, and the session goes on")
    func promoted() async throws {
        defer { cleanUp() }
        _ = try addSecondServer(encryption: false)
        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        let session = launch()
        let favorites = ServerFavorites(store: TransientSidebarStore())
        favorites.reconcile(accounts: session.enrolledAccounts)
        let before = try #require(session.account)
        #expect(!favorites.allowsFavorites(before))
        #expect(flag(legacy, in: session) == nil)
        #expect(!session.canShowCombinedLists)
        let repository = session.repository
        let drafts = session.quickAddDraftStore
        var repositoryChanges = 0
        var confirmations = 0
        session.onRepositoryChange = { _ in repositoryChanges += 1 }
        session.onAccountConfirmedUnencrypted = { [weak session] in
            confirmations += 1
            // Everything is in place when the app is told.
            #expect(session?.account?.account.encryptionEnabled == false)
            favorites.reconcile(accounts: session?.enrolledAccounts ?? [])
        }

        #expect(await eventually { confirmations == 1 })
        let account = try #require(session.account)
        #expect(account.id == legacy)
        #expect(account.account.encryptionEnabled == false)
        #expect(session.enrolledAccounts.first { $0.id == legacy } == account)
        #expect(storedFlag(legacy) == false)
        #expect(session.canShowCombinedLists)
        #expect(favorites.allowsFavorites(account))
        #expect(requests(Self.me) == requests(Self.sync), "Only the check before each exchange")

        await session.sync.refresh()
        #expect(await staysTrue { confirmations == 1 })
        #expect(repositoryChanges == 0)
        #expect(AccountSessionServersTests.same(session.repository, repository))
        #expect(session.quickAddDraftStore === drafts)
        #expect(drafts?.isClosed == false)
        #expect(session.account?.status == .active)
        #expect(manager().currentAccount?.account.encryptionEnabled == false, "The next launch knows it at once")
    }

    @Test("The same user ID on another server says nothing about this one, which is settled when it opens")
    func onlyTheServerThatAnswered() async throws {
        defer { cleanUp() }
        let second = try addSecondServer(encryption: nil)
        _ = try manager().select(second)
        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        let session = launch()
        #expect(session.account?.id == second)
        #expect(await eventually { flag(second, in: session) == false })
        #expect(flag(legacy, in: session) == nil)
        #expect(storedFlag(legacy) == nil)
        #expect(fixture.transport.requests.allSatisfy { $0.url.host() == "b.example.test" })

        try await session.switchServer(to: legacy)
        await session.waitUntilOpened()
        #expect(await eventually { flag(legacy, in: session) == false })
        #expect(storedFlag(legacy) == false)
        #expect(storedFlag(second) == false)
    }

    @Test("An account stored without a user ID is settled once its own ID is known too")
    func withoutUserID() async throws {
        defer { cleanUp() }
        var list = registry.stored
        list[legacy]?.account.userID = nil
        try registry.save(list)
        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        let session = launch()
        // What a team list asks for (issue #159).
        let team = try #require(session.repository).team()
        let follow = Task { for await _ in team {} }
        defer { follow.cancel() }
        let live = try #require(session.repository as? LiveRepository)
        #expect(await eventually { live.userID != nil })
        await session.sync.refresh()
        #expect(await eventually { flag(legacy, in: session) == false })
        #expect(session.account?.account.userID == "user-1")
        #expect(storedFlag(legacy) == false)
    }

    // MARK: - Not confirmed

    @Test(
        "A profile that does not say so, or names nobody or somebody else, leaves the account unknown and sends nothing",
        arguments: LegacyEncryptionFlagTests.unconfirmed)
    func notConfirmed(answer: String) async throws {
        defer { cleanUp() }
        _ = try addSecondServer(encryption: false)
        fixture.transport.on(Self.me, Answer.json(200, answer))
        let session = launch()
        var confirmations = 0
        session.onAccountConfirmedUnencrypted = { confirmations += 1 }
        #expect(await eventually { requests(Self.me) > 0 })
        await session.sync.refresh()
        #expect(await staysTrue { flag(legacy, in: session) == nil && confirmations == 0 })
        #expect(session.account?.account.encryptionEnabled == nil)
        #expect(storedFlag(legacy) == nil)
        #expect(!session.canShowCombinedLists)
        #expect(requests(Self.sync) == 0)
    }

    @Test("A check that fails leaves the account unknown, and the next one that works settles it", arguments: 0..<3)
    func failedCheck(failure: Int) async throws {
        defer { cleanUp() }
        let failures: [ScriptedTransport.Handler] = [
            { _ in throw URLError(.notConnectedToInternet) }, Answer.tunnelDown, Answer.openTodoError(503, "busy"),
        ]
        fixture.transport.on(Self.me, failures[failure])
        let session = launch()
        #expect(await eventually { requests(Self.me) > 0 })
        #expect(await staysTrue { flag(legacy, in: session) == nil })
        #expect(storedFlag(legacy) == nil)
        #expect(requests(Self.sync) == 0)

        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        await session.sync.refresh()
        #expect(await eventually { flag(legacy, in: session) == false })
        #expect(storedFlag(legacy) == false)
    }

    @Test("An answer from before a new sign-in that did not say is stale; only a check after it counts")
    func staleAnswer() async throws {
        defer { cleanUp() }
        // Confirmed, but the list cannot be written: nothing is claimed from memory either.
        registry.failSave(true)
        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        let session = launch()
        let repository = session.repository
        let check = try #require(checks.all.first)
        #expect(await eventually { check.confirmed != nil })
        #expect(await staysTrue { flag(legacy, in: session) == nil })
        #expect(session.account?.account.encryptionEnabled == nil)

        registry.failSave(false)
        fixture.transport.on(Self.me, Answer.json(200, Self.profile("")))
        let result = try newSignIn(encryption: nil)
        session.gate.onSignedIn?(result)
        #expect(check.confirmed == nil)
        #expect(session.account?.id == legacy)
        #expect(AccountSessionServersTests.same(session.repository, repository))
        await session.sync.refresh()
        #expect(await staysTrue { flag(legacy, in: session) == nil })
        #expect(storedFlag(legacy) == nil)

        fixture.transport.on(Self.me, Answer.json(200, Self.ordinary))
        await session.sync.refresh()
        #expect(await eventually { flag(legacy, in: session) == false })
        #expect(storedFlag(legacy) == false)
    }

    // MARK: - The stored account

    @Test("Only the stored account's own server and user settle it, while it is signed in and can be written")
    func managerRefuses() throws {
        defer { cleanUp() }
        let manager = manager()
        let stored = try #require(manager.currentAccount)
        let server = try #require(ServerConfiguration(baseURL: stored.account.server.url))
        let elsewhere = try #require(ServerConfiguration(baseURL: liveServer.url))
        let profile = OrdinaryProfile(server: server, userID: "user-1")
        for wrong in [
            OrdinaryProfile(server: server, userID: "user-2"), OrdinaryProfile(server: server, userID: ""),
            OrdinaryProfile(server: elsewhere, userID: "user-1"),
        ] {
            #expect(manager.confirmUnencrypted(wrong, of: legacy) == nil)
        }
        #expect(manager.confirmUnencrypted(profile, of: .generate()) == nil)
        registry.failSave(true)
        #expect(manager.confirmUnencrypted(profile, of: legacy) == nil)
        registry.failSave(false)
        #expect(manager.currentAccount == stored)
        #expect(registry.stored[legacy] == stored)

        var expected = stored
        expected.account.encryptionEnabled = false
        #expect(manager.confirmUnencrypted(profile, of: legacy) == expected, "Nothing but the flag changes")
        #expect(manager.currentAccount == expected)
        #expect(registry.stored[legacy] == expected)
        let saves = registry.saveCount
        #expect(manager.confirmUnencrypted(profile, of: legacy) == nil, "Once is enough")
        #expect(registry.saveCount == saves)
    }

    @Test("An account that waits for a sign-in, or was signed out, is not settled")
    func managerNeedsAnActiveAccount() throws {
        defer { cleanUp() }
        let manager = manager()
        let stored = try #require(manager.currentAccount)
        let server = try #require(ServerConfiguration(baseURL: stored.account.server.url))
        let profile = OrdinaryProfile(server: server, userID: "user-1")
        manager.markNeedsSignIn(legacy, because: .expired)
        #expect(manager.confirmUnencrypted(profile, of: legacy) == nil)
        #expect(storedFlag(legacy) == nil)
        manager.beginRemoval(legacy)
        #expect(manager.confirmUnencrypted(profile, of: legacy) == nil)
        #expect(manager.accounts.isEmpty)
    }

    @Test("An account once seen encrypted stays encrypted, whatever its server says later")
    func neverDowngrades() throws {
        defer { cleanUp() }
        let manager = manager()
        let stored = manager.store(try newSignIn(encryption: true)).account
        #expect(stored.id == legacy)
        let server = try #require(ServerConfiguration(baseURL: stored.account.server.url))
        let saves = registry.saveCount
        #expect(manager.confirmUnencrypted(OrdinaryProfile(server: server, userID: "user-1"), of: legacy) == nil)
        #expect(manager.currentAccount?.account.encryptionEnabled == true)
        #expect(storedFlag(legacy) == true)
        #expect(registry.saveCount == saves)
    }
}
