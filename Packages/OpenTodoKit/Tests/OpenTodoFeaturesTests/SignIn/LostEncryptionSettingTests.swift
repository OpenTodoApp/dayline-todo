#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #81: 1.0 does not know ``SignedInAccount/encryptionEnabled`` and drops it whenever it
/// writes the account list. Back on 1.1 the account's sealed database is then opened as an
/// ordinary one, which fails. The key of that database, kept under the account's own ID, says
/// what was lost, and only a new sign-in to exactly this account puts it back. Until then the
/// app says that, not that the token stopped working, and keeps the account as it is stored.
/// Accounts, servers and credentials are invented; the databases are real files.
@MainActor
@Suite("An encrypted account whose setting 1.0 dropped (issue #81)")
struct LostEncryptionSettingTests {
    nonisolated static let me = "/api/v1/me"
    nonisolated static let encrypted = #","encryption":{"enabled":true,"keyVersion":2}"#
    nonisolated static let ordinary = #","encryption":{"enabled":false}"#
    nonisolated static let locked = CredentialStoreError.keychain(status: -25308)

    /// The Keychain while the device is locked after its first unlock: the token can be read,
    /// the key of the sealed database can't.
    final class LockedDeviceStore: CredentialStore {
        private let store: InMemoryCredentialStore
        private let isLocked = Mutex(true)

        init(_ store: InMemoryCredentialStore) { self.store = store }

        func unlock() { isLocked.withLock { $0 = false } }

        func credential(
            _ kind: CredentialKind, for account: AccountID
        ) throws(CredentialStoreError) -> StoredCredential? {
            if kind == .databaseKey, isLocked.withLock({ $0 }) { throw LostEncryptionSettingTests.locked }
            return try store.credential(kind, for: account)
        }

        func setCredential(
            _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
        ) throws(CredentialStoreError) {
            try store.setCredential(credential, kind, for: account)
        }

        func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
            try store.removeCredential(kind, for: account)
        }

        func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
            try store.accountsWithCredentials()
        }
    }

    let fixture = AccountFixture()
    let title = "sentinel" + UUID().uuidString

    var root: URL { fixture.directory }

    init() {
        fixture.transport.on("/api/v1/health", Answer.health())
        answerProfile(Self.encrypted)
        fixture.transport.on("/api/v1/sync", Answer.json(200, #"{"applied":0,"cursor":5,"serverTime":100,"ops":[]}"#))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func answerProfile(_ encryption: String, user: String = "u") {
        fixture.transport.on(
            Self.me,
            Answer.json(200, #"{"user":{"id":"\#(user)"},"auth":{"method":"token","scope":"full"}\#(encryption)}"#))
    }

    func manager(credentials: (any CredentialStore)? = nil) -> AccountManager {
        AccountManager(
            registry: LiveAccounts.registry(in: root), credentials: credentials ?? fixture.credentials,
            presenter: fixture.presenter, transport: fixture.transport, environment: testEnvironment,
            dataDirectory: root.appendingPathComponent("Accounts", isDirectory: true), allowsMultipleAccounts: true)
    }

    func login(encryption: Bool?, server: ServerAddress = liveServer) -> SignInResult {
        var result = signInResult(access: nil, userID: "u", server: server)
        result.account.encryptionEnabled = encryption
        return result
    }

    /// What 1.1 leaves of an encrypted account: a sealed database with an unsent task, and a
    /// draft from before the encryption.
    func seed() async throws -> (id: AccountID, task: TaskID, folder: AccountDataFolder) {
        let manager = manager()
        let account = manager.store(login(encryption: true)).account
        let folder = try #require(manager.dataFolder(for: account.id))
        let server = try #require(ServerConfiguration(baseURL: account.account.server.url))
        let client = OpenTodoClient(
            server: server, transport: fixture.transport, auth: OpenTodoTokenAuth(token: .init(liveToken)),
            environment: testEnvironment)
        try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: folder.database)
        let opened = try OpenedRepository.encrypted(
            databaseAt: folder.database, account: account, client: client, credentials: fixture.credentials,
            prompt: SharedDisclosurePrompt())
        let task = TaskItem(id: .generate(), title: title, createdAt: testNow)
        _ = try await opened.repository.perform(.create(id: .generate(), task: task))
        await opened.close?()
        // The change's sync starts a quarter of a second later, also on a closed session, and
        // writes to the database. On the device 1.1 is no longer running by then.
        try await #require(opened.repository as? LiveRepository).closeForUpgrade()
        FileQuickAddDraftStore(url: folder.quickAddDraft).save(QuickAddDraft(context: .inbox, title: "Earlier draft"))
        return (account.id, task.id, folder)
    }

    /// Writes the list as 1.0 does: with what it knows, so without the setting.
    func writeListLikeVersion1(status: AccountStatus = .active) throws {
        let file = root.appendingPathComponent("accounts.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        var list = try #require(json as? [String: Any])
        var accounts = try #require(list["accounts"] as? [[String: Any]])
        try #require(accounts.count == 1, "1.0 reads no other list")
        var profile = try #require(accounts[0]["account"] as? [String: Any])
        let dropped = profile.removeValue(forKey: "encryptionEnabled") as? Bool
        try #require(dropped == true)
        accounts[0]["account"] = profile
        accounts[0]["status"] = status.rawValue
        list["accounts"] = accounts
        try JSONSerialization.data(withJSONObject: list).write(to: file)
    }

    func stored(_ id: AccountID) throws -> StoredAccount? { try LiveAccounts.registry(in: root).load()[id] }

    /// Every file in `folder` with its bytes. An open account writes to its database by itself,
    /// and SQLite removes the journal at the end of a write, which can be between the listing and
    /// the reading here. Only that file may go missing, and only with `databaseIsOpen`.
    func contents(of folder: AccountDataFolder, databaseIsOpen: Bool = false) throws -> [String: Data] {
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path)
        let journal = folder.database.lastPathComponent + "-journal"
        var files: [String: Data] = [:]
        for name in names {
            let url = folder.url.appendingPathComponent(name)
            do {
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                files[name] = try Data(contentsOf: url)
            } catch CocoaError.fileReadNoSuchFile where databaseIsOpen && name == journal {}
        }
        return files
    }

    /// A launch that opens each account as ``LiveAccounts`` does.
    func launch() async -> AccountSession {
        let credentials = fixture.credentials
        let session = AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            let url = try #require(url)
            guard account.account.encryptionEnabled == true else {
                return try OpenedRepository.live(databaseAt: url, client: client, userID: account.account.userID)
            }
            try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: url)
            return try OpenedRepository.encrypted(
                databaseAt: url, account: account, client: client, credentials: credentials,
                prompt: SharedDisclosurePrompt())
        }
        await session.waitUntilOpened()
        return session
    }

    /// The user goes through "Sign in again" with a new token.
    func signInAgain(_ session: AccountSession) async throws {
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        await flow.submitServer()
        flow.apiToken = "ot_renewed-token-not-real"
        await flow.submitAPIToken()
        try #require(flow.step == .done)
        flow.finish()
    }

    /// The account's sealed database is open again with its unsent task, and nothing left the
    /// device or was written in the clear.
    func expectReopened(
        _ session: AccountSession, _ seeded: (id: AccountID, task: TaskID, folder: AccountDataFolder), draft: Data?
    ) async throws {
        await session.waitUntilOpened()
        #expect(await eventually { session.repository != nil && !session.isInTransition })
        #expect(session.databaseUnavailable == nil)
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.account?.id == seeded.id)
        #expect(session.account?.account.encryptionEnabled == true)
        #expect(session.contentExposure == .restricted)
        #expect(try stored(seeded.id)?.account.encryptionEnabled == true)
        #expect(try stored(seeded.id)?.status == .active)
        #expect(manager().accounts.map(\.id) == [seeded.id])

        let repository = try #require(session.repository)
        #expect(await UnsentChanges.count(in: repository) == 1)
        var tasks = repository.task(seeded.task).makeAsyncIterator()
        let task = await tasks.next()
        #expect(task??.title == title)

        let files = try contents(of: seeded.folder, databaseIsOpen: true)
        #expect(files["QuickAdd/draft.json"] == draft)
        #expect(files["store.sqlite"]?.starts(with: Data("SQLite format 3".utf8)) == false)
        #expect(files.values.allSatisfy { $0.range(of: Data(title.utf8)) == nil })
        #expect(fixture.transport.requests(to: "/api/v1/sync").isEmpty)
    }

    // MARK: - Confirmed again

    @Test(
        "Sign in again shows instead of a Retry that can't help, and opens the same sealed database, still locked",
        arguments: [AccountStatus.active, .accessExpired, .tokenRejected])
    func confirmed(status: AccountStatus) async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        let before = try contents(of: seeded.folder)
        try writeListLikeVersion1(status: status)
        let entry = try stored(seeded.id)
        try #require(entry?.status == status && entry?.account.encryptionEnabled == nil)

        let session = await launch()
        for attempt in 0..<2 {
            #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
            // The server accepts the token, so a stored rejection is outdated too.
            #expect(await eventually { session.gate.signInAgainReason == .encryptionUnconfirmed })
            #expect(session.repository == nil)
            #expect(session.account?.id == seeded.id)
            // Only what is shown changes. A "rejected" account would lose its notifications as
            // soon as another server opens.
            #expect(session.account?.status == status)
            #expect(session.enrolledAccounts.map(\.status) == [status])
            #expect(session.connectedReminderAccounts == [seeded.id])
            #expect(try stored(seeded.id) == entry, "Nothing is put back on the key alone")
            #expect(try fixture.credentials.credential(.openTodoToken, for: seeded.id)?.value == liveToken)
            #expect(try contents(of: seeded.folder) == before)
            if attempt == 0 {
                await session.gate.retryDatabase()
                await session.recoverSignIn()
            }
        }

        try await signInAgain(session)
        try await expectReopened(session, seeded, draft: before["QuickAdd/draft.json"])
        #expect(await eventually { session.encryptedSessionStatus == .locked })
        #expect(!session.contentExposure.showsAccountContent(at: session.encryptedSessionStatus))
        #expect(try fixture.credentials.credential(.contentKey, for: seeded.id) == nil)
        #expect(fixture.transport.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test(
        "A server that no longer reports encryption makes neither the account nor its database an ordinary one",
        arguments: [LostEncryptionSettingTests.ordinary, ""])
    func serverSaysOtherwise(encryption: String) async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        let before = try contents(of: seeded.folder)
        try writeListLikeVersion1(status: .tokenRejected)
        answerProfile(encryption)

        // The token works, but that alone does not end "Sign in again".
        let session = await launch()
        await session.recoverSignIn()
        #expect(session.account?.status == .tokenRejected)
        #expect(session.gate.signInAgainReason == .encryptionUnconfirmed)
        #expect(try contents(of: seeded.folder) == before)

        try await signInAgain(session)
        try await expectReopened(session, seeded, draft: before["QuickAdd/draft.json"])
        #expect(await eventually { session.encryptedSessionStatus == .blocked(.encryptionChanged) })
        #expect(!session.contentExposure.showsAccountContent(at: session.encryptedSessionStatus))
        #expect(fixture.transport.requests(to: "/api/v1/sync").isEmpty)
    }

    @Test("A token that the server turns down keeps its own words, and the new one confirms the encryption too")
    func rejectedToken() async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        let before = try contents(of: seeded.folder)
        try writeListLikeVersion1(status: .tokenRejected)
        fixture.transport.on(Self.me, Answer.openTodoError(401, "unauthorized"))

        let session = await launch()
        await session.recoverSignIn()
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.gate.signInAgainReason == .tokenRejected)
        #expect(session.account?.status == .tokenRejected)
        #expect(try contents(of: seeded.folder) == before)

        answerProfile(Self.encrypted)
        try await signInAgain(session)
        try await expectReopened(session, seeded, draft: before["QuickAdd/draft.json"])
    }

    // MARK: - Not confirmed

    @Test("A database that doesn't open proves nothing, nor does the key of the same user on another server")
    func noKeyOfItsOwn() async throws {
        defer { cleanUp() }
        let manager = manager()
        let account = manager.store(login(encryption: nil)).account
        let other = try manager.add(
            login(encryption: nil, server: try ServerAddress(parsing: "b.example.test"))
        ).account
        try fixture.credentials.setCredential(StoredCredential(value: "bm90LWEta2V5"), .databaseKey, for: other.id)
        _ = try manager.select(account.id)
        let folder = try #require(manager.dataFolder(for: account.id))
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data(repeating: 0x2A, count: 8_192).write(to: folder.database)
        let before = try contents(of: folder)

        let session = await launch()
        await session.gate.retryDatabase()
        #expect(session.account?.id == account.id)
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.gate.signInAgainReason == nil)
        #expect(try contents(of: folder) == before)

        #expect(manager.hasLostEncryption(account) == false)
        #expect(manager.hasLostEncryption(other) == true)
        // Its own server's answer counts, as before.
        let renewed = try manager.renew(account.id, with: login(encryption: false)).account
        #expect(renewed.account.encryptionEnabled == false)
        #expect(try stored(other.id)?.account.encryptionEnabled == nil)
    }

    @Test("Another user's token is asked about and changes nothing")
    func anotherUser() async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        try writeListLikeVersion1()
        let before = try contents(of: seeded.folder)
        let key = try fixture.credentials.credential(.databaseKey, for: seeded.id)
        try #require(key != nil)
        let session = await launch()
        let list = try stored(seeded.id)

        answerProfile(Self.encrypted, user: "someone-else")
        try await signInAgain(session)
        #expect(await eventually { session.gate.accountSwitchRequest != nil })
        #expect(session.gate.accountSwitchRequest?.unsentChangesAreUnknown == true)
        session.gate.cancelAccountSwitch()

        #expect(session.account?.id == seeded.id)
        #expect(session.repository == nil)
        #expect(session.gate.signInAgainReason == .encryptionUnconfirmed)
        #expect(try stored(seeded.id) == list)
        #expect(try contents(of: seeded.folder) == before)
        #expect(try fixture.credentials.credential(.databaseKey, for: seeded.id) == key)
        #expect(try fixture.credentials.credential(.openTodoToken, for: seeded.id)?.value == liveToken)
    }

    @Test("A Keychain that can't be read proves nothing either way, until it can")
    func lockedKeychain() async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        try writeListLikeVersion1()
        let before = try contents(of: seeded.folder)

        fixture.credentials.setFailure(Self.locked)
        let session = await launch()
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.gate.signInAgainReason == nil)
        #expect(try contents(of: seeded.folder) == before)

        fixture.credentials.setFailure(nil)
        await session.recoverSignIn()
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.gate.signInAgainReason == .encryptionUnconfirmed)
        #expect(session.account?.status == .active)
        #expect(try contents(of: seeded.folder) == before)
    }

    @Test("A working token doesn't make the account active while the device is locked and the key can't be read")
    func lockedDevice() async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        try writeListLikeVersion1(status: .tokenRejected)
        // The server says that it is encrypted: its lists stay out of the widgets from here on. Nothing
        // else about the entry changes.
        var entry = try #require(try stored(seeded.id))
        entry.encryptionReported = true
        let device = LockedDeviceStore(fixture.credentials)
        let manager = manager(credentials: device)
        let asked = fixture.transport.requests(to: Self.me).count

        #expect(await manager.recheckRejectedToken(seeded.id) == .undecided)
        #expect(fixture.transport.requests(to: Self.me).count == asked + 1, "The token could be read and was accepted")
        #expect(try stored(seeded.id) == entry)

        device.unlock()
        #expect(await manager.recheckRejectedToken(seeded.id) == .encryptionUnconfirmed)
        #expect(try stored(seeded.id) == entry)
    }

    @Test("\"Not encrypted\" is not recorded while the Keychain can't say, and never against the key")
    func notRecordedAsOrdinary() async throws {
        defer { cleanUp() }
        let seeded = try await seed()
        try writeListLikeVersion1()
        fixture.credentials.setFailure(Self.locked)
        let unknown = manager().store(login(encryption: false)).account
        #expect(unknown.id == seeded.id)
        #expect(unknown.account.encryptionEnabled == nil)
        #expect(try stored(seeded.id)?.account.encryptionEnabled == nil)

        fixture.credentials.setFailure(nil)
        let restored = manager().store(login(encryption: false)).account
        #expect(restored.id == seeded.id)
        #expect(restored.account.encryptionEnabled == true)
    }
}
#endif
