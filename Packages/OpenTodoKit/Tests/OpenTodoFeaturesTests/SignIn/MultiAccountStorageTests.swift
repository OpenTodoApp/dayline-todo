import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The account list as every build before issue #53 decodes it: `accounts` at the top
/// level and required. What such a build makes of a file this build wrote.
struct OlderBuildAccountList: Decodable {
    var accounts: [StoredAccount]
    var currentID: AccountID?
    var pendingSignOuts: [PendingSignOut]?
}

/// The storage foundation of several accounts (issue #53): off by default, add, renew,
/// select and remove as separate operations that never touch another account's data, and
/// a list that older builds cannot prune.
@Suite("Multi-account storage (issue #53)")
struct MultiAccountStorageTests {
    static let otherServer = try! ServerAddress(parsing: "todo.second.example")

    let fixture = AccountFixture()
    let registry = FlakyRegistry()

    func manager(
        multiple: Bool = true, removeFolder: AccountManager.RemoveFolder? = nil
    ) -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            removeFolder: removeFolder ?? AccountManager.removeFolderFromDisk, allowsMultipleAccounts: multiple)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    /// What an account keeps on the device, written into its data folder: the database
    /// (with the outbox), a Quick Add draft and a Watch command ledger.
    @discardableResult
    func writeData(of account: AccountID, in manager: AccountManager) throws -> [URL] {
        let folder = try #require(manager.dataFolder(for: account))
        let files = [folder.database, folder.quickAddDraft, folder.watchCommandLedger]
        for file in files {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("unsent changes of \(account.rawValue)".utf8).write(to: file)
        }
        return files
    }

    func hasData(of account: AccountID, in manager: AccountManager) -> Bool {
        guard let folder = manager.dataFolder(for: account) else { return false }
        return [folder.database, folder.quickAddDraft, folder.watchCommandLedger].allSatisfy {
            (try? Data(contentsOf: $0)) == Data("unsent changes of \(account.rawValue)".utf8)
        }
    }

    func token(of account: AccountID) -> String? {
        (try? fixture.credentials.credential(.openTodoToken, for: account))?.value
    }

    /// The stored list as the JSON file holds it.
    func storedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try encoder.encode(registry.stored)
    }

    func olderBuildReads() throws -> OlderBuildAccountList {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(OlderBuildAccountList.self, from: storedJSON())
    }

    /// A and B enrolled, each with data; B is current.
    func enrolTwo() throws -> (manager: AccountManager, a: AccountID, b: AccountID) {
        let manager = manager()
        let a = try manager.add(signInResult(token: "ot_token-a", access: nil, userID: "user-a")).account.id
        try writeData(of: a, in: manager)
        let b = try manager.add(signInResult(token: "ot_token-b", access: nil, userID: "user-b")).account.id
        try writeData(of: b, in: manager)
        return (manager, a, b)
    }

    // MARK: - Off by default

    @Test("Without the gate a further account cannot be added, and nothing changes")
    func gateOff() throws {
        defer { cleanUp() }
        let manager = manager(multiple: false)
        let a = manager.store(signInResult(userID: "user-a")).account
        #expect(throws: AccountChangeError.multipleAccountsDisabled) {
            try manager.add(signInResult(userID: "user-b"))
        }
        #expect(manager.accounts == [a])
        #expect(manager.currentAccount == a)
        #expect(registry.stored.format == .single)
    }

    @Test("Without the gate a second user's sign-in still replaces the stored account")
    func gateOffReplaces() throws {
        defer { cleanUp() }
        let manager = manager(multiple: false)
        let a = manager.store(signInResult(userID: "user-a")).account.id
        try writeData(of: a, in: manager)
        let b = manager.store(signInResult(userID: "user-b")).account.id
        #expect(manager.accounts.map(\.id) == [b])
        #expect(!hasData(of: a, in: manager))
        #expect(token(of: a) == nil)
    }

    // MARK: - Upgrade

    @Test("A single account upgrades in place: ID, credentials and data intact, file format unchanged")
    func upgradeInPlace() throws {
        defer { cleanUp() }
        let before = manager(multiple: false)
        let a = before.store(signInResult(token: "ot_token-a", userID: "user-a")).account
        try writeData(of: a.id, in: before)
        let written = registry.stored
        let saves = registry.saveCount

        let after = manager()
        #expect(after.isStoreAvailable)
        #expect(after.accounts == [a])
        #expect(after.currentAccount == a)
        #expect(token(of: a.id) == "ot_token-a")
        #expect(try fixture.credentials.credential(.accessToken, for: a.id) != nil)
        #expect(hasData(of: a.id, in: after))
        // Nothing was rewritten, and an older build still reads the file.
        #expect(registry.stored == written)
        #expect(registry.saveCount == saves)
        #expect(try olderBuildReads().accounts == [a])
    }

    @Test("A and B survive two launches, with the same selection")
    func launchTwice() throws {
        defer { cleanUp() }
        let (first, a, b) = try enrolTwo()
        let stored = first.accounts
        for _ in 0..<2 {
            let launch = manager()
            #expect(launch.accounts == stored)
            #expect(launch.currentAccount?.id == b)
            #expect(hasData(of: a, in: launch))
            #expect(hasData(of: b, in: launch))
            #expect(token(of: a) == "ot_token-a")
            #expect(token(of: b) == "ot_token-b")
        }
    }

    @Test("Accounts an earlier build left in a single-account list are discarded, not adopted")
    func legacyAccountsStayDiscarded() throws {
        defer { cleanUp() }
        let stored = { (user: String) in
            StoredAccount(id: .generate(), account: signInResult(userID: user).account, signedInAt: testNow)
        }
        let kept = stored("user-a")
        let legacy = stored("user-b")
        try registry.save(AccountList(accounts: [legacy, kept], currentID: kept.id))
        for account in [kept, legacy] {
            try fixture.credentials.setCredential(
                StoredCredential(value: "ot_token", acceptedAt: testNow), .openTodoToken, for: account.id)
            try fixture.credentials.setCredential(
                StoredCredential(value: accessJWT(exp: 1_765_086_400), acceptedAt: testNow), .accessToken,
                for: account.id)
        }
        let manager = manager()
        try writeData(of: legacy.id, in: manager)

        let launch = self.manager()
        #expect(launch.accounts.map(\.id) == [kept.id])
        #expect(launch.currentAccount?.id == kept.id)
        #expect(token(of: legacy.id) == nil)
        #expect(!hasData(of: legacy.id, in: launch))
        #expect(registry.stored.format == .single)
        #expect(!registry.stored.accounts.contains { $0.id == legacy.id })
    }

    @Test("An account whose removal is on record is not opened again, whatever the list says")
    func pendingRemovalStaysRemoved() throws {
        defer { cleanUp() }
        let (first, a, b) = try enrolTwo()
        let c = try first.add(signInResult(token: "ot_token-c", access: nil, userID: "user-c")).account.id
        // A file in which A is on record as removed and still listed (an interrupted write).
        var list = registry.stored
        list.pendingSignOuts = [PendingSignOut(id: a)]
        list.currentID = a
        try registry.save(list)

        let launch = manager()
        #expect(Set(launch.accounts.map(\.id)) == [b, c])
        #expect(launch.currentAccount == nil)
        #expect(token(of: a) == nil)
        #expect(!hasData(of: a, in: launch))
        #expect(hasData(of: b, in: launch))
        #expect(token(of: c) == "ot_token-c")
    }

    // MARK: - Add and renew

    @Test("Adding gives a new ID and an empty folder, selects it, and leaves the first account as it was")
    func add() throws {
        defer { cleanUp() }
        let manager = manager()
        let a = try manager.add(signInResult(token: "ot_token-a", access: nil, userID: "user-a")).account
        try writeData(of: a.id, in: manager)
        #expect(manager.enrolment(of: signInResult(userID: "user-b")) == .new)
        let (b, problem) = try manager.add(signInResult(token: "ot_token-b", access: nil, userID: "user-b"))
        #expect(problem == nil)
        #expect(b.id != a.id)
        #expect(manager.accounts == [a, b])
        #expect(manager.currentAccount == b)
        #expect(hasData(of: a.id, in: manager))
        #expect(token(of: a.id) == "ot_token-a")
        #expect(token(of: b.id) == "ot_token-b")
        let folder = try #require(manager.dataFolder(for: b.id))
        #expect(!FileManager.default.fileExists(atPath: folder.database.path))
    }

    @Test("A stored account cannot be enrolled twice; renewing keeps its ID, data and the selection")
    func duplicateAndRenew() throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        let again = signInResult(token: "ot_token-a2", access: nil, userID: "user-a")
        #expect(manager.enrolment(of: again) == .renewal(a))
        #expect(throws: AccountChangeError.alreadyEnrolled(a)) { try manager.add(again) }
        #expect(token(of: a) == "ot_token-a")

        let (renewed, problem) = try manager.renew(a, with: again)
        #expect(problem == nil)
        #expect(renewed.id == a)
        #expect(manager.accounts.map(\.id) == [a, b])
        #expect(manager.currentAccount?.id == b)
        #expect(token(of: a) == "ot_token-a2")
        #expect(token(of: b) == "ot_token-b")
        #expect(hasData(of: a, in: manager))
        #expect(hasData(of: b, in: manager))
    }

    @Test("A sign-in can renew only the account it is")
    func renewRefusals() throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        #expect(throws: AccountChangeError.differentAccount) {
            try manager.renew(a, with: signInResult(access: nil, userID: "user-b"))
        }
        #expect(throws: AccountChangeError.differentAccount) {
            try manager.renew(a, with: signInResult(access: nil, userID: "user-a", server: Self.otherServer))
        }
        #expect(throws: AccountChangeError.unconfirmedIdentity) {
            try manager.renew(a, with: signInResult(access: nil, userID: nil))
        }
        #expect(throws: AccountChangeError.unknownAccount) {
            try manager.renew(.generate(), with: signInResult(access: nil, userID: "user-a"))
        }
        #expect(token(of: a) == "ot_token-a")
        #expect(token(of: b) == "ot_token-b")
        #expect(manager.accounts.map(\.id) == [a, b])
    }

    @Test("An identity nothing confirms is neither added next to an account of its server nor given its outbox")
    func unconfirmedIdentity() throws {
        defer { cleanUp() }
        let manager = manager()
        let a = try manager.add(signInResult(token: "ot_token-a", access: nil, userID: "user-a")).account.id
        try writeData(of: a, in: manager)
        let unknown = signInResult(token: "ot_unknown", access: nil, userID: nil)
        #expect(manager.enrolment(of: unknown) == .unconfirmed)
        #expect(throws: AccountChangeError.unconfirmedIdentity) { try manager.add(unknown) }
        #expect(throws: AccountChangeError.unconfirmedIdentity) {
            try manager.add(signInResult(access: nil, userID: ""))
        }
        #expect(manager.accounts.map(\.id) == [a])
        #expect(token(of: a) == "ot_token-a")

        // On a server without a stored account it is somebody new: its own ID, no data.
        let elsewhere = signInResult(token: "ot_elsewhere", access: nil, userID: nil, server: Self.otherServer)
        #expect(manager.enrolment(of: elsewhere) == .new)
        let b = try manager.add(elsewhere).account.id
        #expect(b != a)
        #expect(!hasData(of: b, in: manager))
        #expect(hasData(of: a, in: manager))
        // And then nobody confirmed can be told from it there.
        #expect(throws: AccountChangeError.unconfirmedIdentity) {
            try manager.add(signInResult(access: nil, userID: "user-c", server: Self.otherServer))
        }
    }

    @Test("With the gate on, the single-account entry points sign nobody else out")
    func legacyEntryPoints() async throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        // store: a stored account is renewed, anybody else is stored next to the others.
        #expect(manager.store(signInResult(token: "ot_token-a2", access: nil, userID: "user-a")).account.id == a)
        let c = manager.store(signInResult(token: "ot_token-c", access: nil, userID: "user-c")).account.id
        #expect(manager.accounts.map(\.id) == [a, b, c])
        #expect(hasData(of: a, in: manager))
        #expect(hasData(of: b, in: manager))
        // signOut: only the named account.
        #expect(await manager.signOut(c))
        manager.removeUnsavedSignIns()
        #expect(manager.accounts.map(\.id) == [a, b])
        #expect(hasData(of: a, in: manager))
        #expect(hasData(of: b, in: manager))
        #expect(token(of: a) == "ot_token-a2")
        #expect(token(of: b) == "ot_token-b")
    }

    // MARK: - Select

    @Test("Selecting changes the current account, lasts across launches and deletes nothing")
    func select() throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        let (selected, problem) = try manager.select(a)
        #expect(problem == nil)
        #expect(selected.id == a)
        #expect(manager.currentAccount?.id == a)
        #expect(self.manager().currentAccount?.id == a)
        #expect(manager.accounts.map(\.id) == [a, b])
        #expect(hasData(of: a, in: manager))
        #expect(hasData(of: b, in: manager))
        #expect(throws: AccountChangeError.unknownAccount) { try manager.select(.generate()) }
        #expect(manager.currentAccount?.id == a)
    }

    @Test("Selecting an account whose token is gone marks that account, and no other")
    func selectChecksCredentials() throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        try fixture.credentials.removeAll(for: a)
        #expect(try manager.select(a).account.status == .tokenRejected)
        #expect(manager.accounts.first { $0.id == b }?.status == .active)
    }

    @Test("Concurrent enrolment of the same identity creates exactly one account")
    func concurrentEnrolment() async throws {
        defer { cleanUp() }
        let manager = manager()
        let login = signInResult(access: nil)
        let attempts = await withTaskGroup(of: Result<AccountID, AccountChangeError>.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    do throws(AccountChangeError) {
                        return .success(try manager.add(login).account.id)
                    } catch {
                        return .failure(error)
                    }
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        let id = try #require(manager.currentAccount?.id)
        #expect(attempts.filter { $0 == .success(id) }.count == 1)
        #expect(attempts.filter { $0 == .failure(.alreadyEnrolled(id)) }.count == 11)
        #expect(registry.stored.accounts.map(\.id) == [id])
    }

    @Test("A stale removal request cannot schedule deletion of an unknown folder")
    func unknownRemoval() throws {
        defer { cleanUp() }
        let manager = manager()
        let id = AccountID.generate()
        try writeData(of: id, in: manager)
        #expect(!manager.beginRemoval(id))
        #expect(!manager.hasPendingSignOut)
        #expect(hasData(of: id, in: manager))
    }

    @Test("Clients retain their own origin and cannot send again after removal")
    func clientOwnership() async throws {
        defer { cleanUp() }
        let manager = manager()
        let a = try manager.add(signInResult(token: "ot_a", access: nil)).account
        let b = try manager.add(signInResult(token: "ot_b", access: nil, server: Self.otherServer)).account
        let transport = fixture.transport
        transport.on("/api/v1/me", Answer.me())
        var mismatch = a
        mismatch.account = b.account
        #expect(manager.client(for: mismatch, transport: transport) == nil)
        let first = try #require(manager.client(for: a, transport: transport))
        let second = try #require(manager.client(for: b, transport: transport))
        _ = try await first.me()
        try manager.select(a.id)
        _ = try await second.me()
        #expect(await manager.remove(a.id))
        #expect(manager.client(for: a, transport: transport) == nil)
        await #expect(throws: (any Error).self) { _ = try await first.me() }
        _ = try await second.me()
        let requests = transport.requests
        #expect(requests.map { $0.url.host } == [liveHost, Self.otherServer.url.host, Self.otherServer.url.host])
        #expect(requests.map { $0.headers["Authorization"] } == ["Bearer ot_a", "Bearer ot_b", "Bearer ot_b"])
    }

    // MARK: - Remove

    @Test("Removing A deletes A only; no account is current until one is selected")
    func remove() async throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        try manager.select(a)
        #expect(await manager.remove(a))
        #expect(manager.accounts.map(\.id) == [b])
        #expect(manager.currentAccount == nil)
        #expect(!manager.hasPendingSignOut)
        #expect(token(of: a) == nil)
        #expect(!FileManager.default.fileExists(atPath: try #require(manager.dataFolder(for: a)).url.path))
        #expect(token(of: b) == "ot_token-b")
        #expect(hasData(of: b, in: manager))

        // The next launch selects nobody by itself, and B is as it was.
        let launch = self.manager()
        #expect(launch.accounts.map(\.id) == [b])
        #expect(launch.currentAccount == nil)
        #expect(try launch.select(b).account.id == b)
        #expect(hasData(of: b, in: launch))
    }

    @Test("A deletion that is interrupted is finished at the next launch; B stays intact throughout")
    func interruptedDeletion() async throws {
        defer { cleanUp() }
        let (first, a, b) = try enrolTwo()
        struct Interrupted: Error {}
        let failing = manager(removeFolder: { _ in throw Interrupted() })
        #expect(await failing.remove(a) == false)
        #expect(failing.hasUnfinishedSignOut)
        #expect(failing.accounts.map(\.id) == [b])
        #expect(registry.stored.pendingSignOuts.map(\.id) == [a])
        #expect(hasData(of: a, in: first))
        #expect(hasData(of: b, in: first))

        let launch = manager()
        #expect(launch.accounts.map(\.id) == [b])
        #expect(!launch.hasPendingSignOut)
        #expect(!hasData(of: a, in: launch))
        #expect(token(of: a) == nil)
        #expect(hasData(of: b, in: launch))
        #expect(token(of: b) == "ot_token-b")
    }

    @Test("A locked Keychain leaves the removal on record and costs B nothing")
    func lockedKeychain() async throws {
        defer { cleanUp() }
        let (manager, a, b) = try enrolTwo()
        fixture.credentials.setFailure(.keychain(status: -25308))
        #expect(await manager.remove(a) == false)
        #expect(manager.accounts.map(\.id) == [b])
        #expect(manager.hasUnfinishedSignOut)

        // A launch while it is still locked: B is listed, nothing of it is marked or deleted.
        let locked = self.manager()
        #expect(locked.accounts.map(\.id) == [b])
        #expect(locked.accounts.first?.status == .active)
        #expect(locked.hasPendingSignOut)
        #expect(hasData(of: b, in: locked))

        fixture.credentials.setFailure(nil)
        #expect(token(of: b) == "ot_token-b")
        let unlocked = self.manager()
        #expect(unlocked.accounts.map(\.id) == [b])
        #expect(!unlocked.hasPendingSignOut)
        #expect(token(of: a) == nil)
        #expect(token(of: b) == "ot_token-b")
        #expect(hasData(of: b, in: unlocked))
    }

    @Test("An unreadable account list costs neither account anything, and no second account is enrolled blind")
    func unreadableRegistry() throws {
        defer { cleanUp() }
        let (first, a, b) = try enrolTwo()
        let stored = registry.stored
        let saves = registry.saveCount
        registry.failLoad(true)

        let launch = manager()
        #expect(!launch.isStoreAvailable)
        #expect(launch.accounts.isEmpty)
        // A first sign-in works from memory, as before; a second one is refused.
        let memory = try launch.add(signInResult(token: "ot_token-c", access: nil, userID: "user-c"))
        #expect(memory.problem == .registry)
        #expect(throws: AccountChangeError.storeUnavailable) {
            try launch.add(signInResult(access: nil, userID: "user-d"))
        }
        #expect(registry.saveCount == saves)
        #expect(registry.stored == stored)
        #expect(hasData(of: a, in: first))
        #expect(hasData(of: b, in: first))
        #expect(token(of: a) == "ot_token-a")
        #expect(token(of: b) == "ot_token-b")

        registry.failLoad(false)
        let readable = manager()
        #expect(readable.accounts.map(\.id) == [a, b])
        #expect(readable.currentAccount?.id == b)
        #expect(hasData(of: a, in: readable))
        #expect(hasData(of: b, in: readable))
        // The sign-in that could not be stored keeps its folder for its user's next one.
        let folder = try #require(readable.dataFolder(for: memory.account.id))
        #expect(FileManager.default.fileExists(atPath: folder.unsavedSignIn.path))
        #expect(try readable.add(signInResult(access: nil, userID: "user-c")).account.id == memory.account.id)
    }

    // MARK: - Downgrade protection

    @Test("With two accounts the list is in a format an older build cannot decode; with one it is the old format")
    func formatFollowsAccountCount() async throws {
        defer { cleanUp() }
        let manager = manager()
        let a = try manager.add(signInResult(access: nil, userID: "user-a")).account.id
        #expect(registry.stored.format == .single)
        #expect(try olderBuildReads().accounts.map(\.id) == [a])

        let b = try manager.add(signInResult(access: nil, userID: "user-b")).account.id
        #expect(registry.stored.format == .multiple)
        #expect(throws: DecodingError.self) { try olderBuildReads() }
        let json = try #require(try JSONSerialization.jsonObject(with: storedJSON()) as? [String: Any])
        #expect(json["version"] as? Int == AccountListFormat.multipleVersion)
        #expect(json["accounts"] == nil)

        #expect(await manager.remove(a))
        #expect(registry.stored.format == .single)
        #expect(try olderBuildReads().accounts.map(\.id) == [b])
    }

    @Test("A confirmed sign-out (issue #81) is in a format no older build opens the account from, until it is recorded")
    func confirmedSignOutFormat() throws {
        defer { cleanUp() }
        let manager = manager()
        let a = try manager.add(signInResult(access: nil, userID: "user-a")).account.id
        try #require(manager.confirmSignOut(a))
        #expect(registry.stored.format == .single)
        #expect(manager.currentAccount?.id == a, "Still signed in")
        #expect(throws: DecodingError.self) { try olderBuildReads() }
        let json = try #require(try JSONSerialization.jsonObject(with: storedJSON()) as? [String: Any])
        // A build that knows version 2 only refuses it as a later build's.
        #expect(json["version"] as? Int == AccountListFormat.confirmedSignOutVersion)

        manager.withdrawSignOutConfirmation(of: a)
        #expect(try olderBuildReads().accounts.map(\.id) == [a])
        try #require(manager.confirmSignOut(a))
        #expect(manager.beginSignOut(a))
        #expect(registry.stored.confirmedSignOuts.isEmpty)
        #expect(try olderBuildReads().pendingSignOuts?.map(\.id) == [a])
    }

    @Test("A launch that keeps one account per device finds a multi-account list unavailable and deletes nothing")
    func singleAccountBuildLeavesEnrolledAccounts() async throws {
        defer { cleanUp() }
        let (first, a, b) = try enrolTwo()
        let stored = registry.stored
        let saves = registry.saveCount

        let single = manager(multiple: false)
        #expect(!single.isStoreAvailable)
        #expect(single.accounts.isEmpty)
        #expect(single.reloadStore() == false)
        // Even a sign-in and a sign-out there write and delete nothing of A and B.
        let c = single.store(signInResult(token: "ot_token-c", access: nil, userID: "user-c"))
        #expect(c.problem == .registry)
        await single.signOut(c.account.id)
        single.removeUnsavedSignIns()
        #expect(registry.saveCount == saves)
        #expect(registry.stored == stored)
        for account in [a, b] {
            #expect(hasData(of: account, in: first))
            #expect(token(of: account) != nil)
        }

        let again = manager()
        #expect(again.accounts.map(\.id) == [a, b])
        #expect(again.currentAccount?.id == b)
    }

    @Test("A damaged sign-out record cannot authorize removal or downgrade a multi-account list")
    func malformedConfirmation() throws {
        let a = StoredAccount(id: .generate(), account: signInResult(userID: "user-a").account, signedInAt: testNow)
        let b = StoredAccount(id: .generate(), account: signInResult(userID: "user-b").account, signedInAt: testNow)
        let list = AccountList(accounts: [a, b], currentID: a.id, confirmedSignOuts: [a.id], format: .multiple)
        let encoded = try JSONEncoder().encode(list)
        let envelope = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let registry = try #require(envelope["registry"] as? [String: Any])

        func refuses(_ object: [String: Any]) throws {
            let bytes = try JSONSerialization.data(withJSONObject: object)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(AccountList.self, from: bytes) }
        }

        try refuses(registry)
        try refuses(["version": AccountListFormat.multipleVersion, "registry": registry])
        for key in ["isMultiple", "confirmedSignOuts"] {
            var damaged = registry
            damaged.removeValue(forKey: key)
            try refuses(["version": AccountListFormat.confirmedSignOutVersion, "registry": damaged])
        }
        var single = registry
        single["isMultiple"] = false
        try refuses(["version": AccountListFormat.confirmedSignOutVersion, "registry": single])
    }

    @Test("The file round-trips in both formats, and a version from a later build is refused")
    func fileFormats() throws {
        defer { cleanUp() }
        let file = fixture.directory.appendingPathComponent("accounts.json")
        let files = FileAccountRegistry(fileURL: file, excludeFromBackup: { _ in })
        let a = StoredAccount(id: .generate(), account: signInResult(userID: "user-a").account, signedInAt: testNow)
        let b = StoredAccount(id: .generate(), account: signInResult(userID: "user-b").account, signedInAt: testNow)
        let single = AccountList(accounts: [a], currentID: a.id, pendingSignOuts: [PendingSignOut(id: b.id)])
        try files.save(single)
        #expect(try files.load() == single)
        let multiple = AccountList(accounts: [a, b], currentID: b.id, format: .multiple)
        try files.save(multiple)
        #expect(try files.load() == multiple)

        for list in [single, multiple] {
            var confirmed = list
            confirmed.confirmedSignOuts = [a.id]
            try files.save(confirmed)
            #expect(try files.load() == confirmed)
        }

        try Data(#"{"version":4,"registry":{"accounts":[]}}"#.utf8).write(to: file)
        #expect(throws: AccountListError.unsupportedVersion(4)) { try files.load() }
        // And the manager deletes nothing on its account.
        let manager = AccountManager(
            registry: files, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
        #expect(!manager.isStoreAvailable)
    }
}
