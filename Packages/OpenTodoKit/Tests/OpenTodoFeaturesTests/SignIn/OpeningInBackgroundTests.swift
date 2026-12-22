import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The app's session opens and migrates an account's database away from the main actor. Until
/// it is open the account is neither empty nor signed out, and whatever happens meanwhile (a
/// sign-out, another account, a new token) ends with the right data and nothing else.
/// Accounts and files are invented.
@MainActor
@Suite("Account session: opening the database in the background")
struct OpeningInBackgroundTests {
    /// Databases that open only when the test says so.
    final class Databases: Sendable {
        private struct State {
            var attempts: [URL?] = []
            var waiting: [Int: CheckedContinuation<OpenedRepository, any Error>] = [:]
        }

        private let state = Mutex(State())

        var attempts: [URL?] { state.withLock { $0.attempts } }

        func open(_ database: URL?) async throws -> OpenedRepository {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock {
                    $0.waiting[$0.attempts.count] = continuation
                    $0.attempts.append(database)
                }
            }
        }

        /// Ends the try with this number, counted from 0.
        func finish(_ attempt: Int, with result: Result<OpenedRepository, any Error>) throws {
            let continuation = state.withLock { $0.waiting.removeValue(forKey: attempt) }
            try #require(continuation).resume(with: result)
        }
    }

    private static func session(_ fixture: AccountFixture, _ databases: Databases) -> AccountSession {
        AccountSession.openingInBackground(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { _, _, database in try await databases.open(database) }
    }

    private static func identity(_ repository: (any Repository)?) -> ObjectIdentifier? {
        repository.map { ObjectIdentifier($0 as AnyObject) }
    }

    /// Invented local data in the account's folder, to see when it is deleted.
    private static func writeData(of account: StoredAccount, _ fixture: AccountFixture) throws -> URL {
        let url = try #require(fixture.manager().databaseURL(for: account.id))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("synthetic".utf8).write(to: url)
        return url
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: - Launch

    @Test("A launch does not wait: the account shows, its database is opening, then everything starts")
    func launch() async throws {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)
        var reported: [ObjectIdentifier?] = []
        var wasPending: [Bool] = []
        session.onRepositoryChange = { [unowned session] repository in
            reported.append(Self.identity(repository))
            wasPending.append(session.isAccountDataPending)
        }

        #expect(session.account?.id == stored.id)
        #expect(session.gate.account != nil, "Not the sign-in screen")
        #expect(session.isOpeningDatabase)
        #expect(session.gate.isOpeningDatabase)
        #expect(session.isAccountDataPending)
        #expect(session.repository == nil)
        #expect(session.databaseUnavailable == nil)
        #expect(session.quickAddDraftStore == nil)
        #expect(!session.sync.isAttached)

        #expect(await eventually { databases.attempts.count == 1 })
        #expect(databases.attempts == [fixture.manager().databaseURL(for: stored.id)])
        let repository = FixtureRepository(projects: [], tasks: [])
        let log = TargetLog()
        try databases.finish(0, with: .success(OpenedRepository(repository: repository, sync: log.target)))
        await session.waitUntilOpened()

        #expect(!session.isOpeningDatabase)
        #expect(!session.gate.isOpeningDatabase)
        #expect(Self.identity(session.repository) == ObjectIdentifier(repository))
        #expect(session.quickAddDraftStore != nil)
        #expect(session.quickEntryDraftStore != nil)
        #expect(session.sync.isAttached)
        #expect(reported == [ObjectIdentifier(repository)])
        #expect(wasPending == [false], "What follows the account sees it as settled")
        try await waitUntil { log.triggers == [.launch] }
    }

    @Test("Signed out, nothing is opening and nobody waits")
    func signedOut() async {
        let databases = Databases()
        let session = Self.session(AccountFixture(), databases)
        #expect(!session.isOpeningDatabase)
        #expect(!session.isAccountDataPending)
        await session.waitUntilOpened()
        #expect(databases.attempts.isEmpty)
    }

    @Test("A failure is the notice of issue #28; Retry opens once more and waits for it")
    func failureAndRetry() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)
        #expect(await eventually { databases.attempts.count == 1 })
        // Coming back to the app while the database opens does not open it a second time.
        session.retryDatabase()
        await session.recoverSignIn()

        let failure = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 2)
        try databases.finish(0, with: .failure(failure))
        await session.waitUntilOpened()
        #expect(session.databaseUnavailable == failure)
        #expect(session.gate.databaseUnavailable == failure)
        #expect(!session.isOpeningDatabase)
        #expect(session.isAccountDataPending, "Nobody signed out")
        #expect(session.repository == nil)
        #expect(databases.attempts.count == 1)

        let retry = Task { await session.gate.retryDatabase() }
        #expect(await eventually { databases.attempts.count == 2 })
        #expect(session.isOpeningDatabase)
        #expect(session.gate.isRetryingDatabase, "Retry shows that it works until the database is open")
        try databases.finish(1, with: .success(OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))))
        await retry.value
        #expect(!session.gate.isRetryingDatabase)
        #expect(session.repository != nil)
        #expect(session.databaseUnavailable == nil)
    }

    @Test("A database on disk is made, migrated and opened by the live opener")
    func realDatabase() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let session = AccountSession.openingInBackground(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, client, database in
            let opened = try await LiveAccounts.openInBackground(
                databaseAt: #require(database), client: client, userID: account.account.userID)
            // The repository only: this test is not about sync.
            return OpenedRepository(repository: opened.repository)
        }
        #expect(session.repository == nil)
        await session.waitUntilOpened()
        #expect(session.databaseUnavailable == nil)
        #expect(session.repository is LiveRepository)
        #expect(Self.exists(try #require(fixture.manager().databaseURL(for: stored.id))))
    }

    // MARK: - Sign-out and other accounts

    @Test("The sign-out question says that the unsent changes are unknown; the count waits for the database")
    func unsentChanges() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)
        #expect(await eventually { databases.attempts.count == 1 })

        session.gate.requestSignOut(unsentChangeCount: 0)
        #expect(session.gate.signOutRequest?.unsentChangesAreUnknown == true)
        #expect(session.gate.signOutRequest?.warnsAboutUnsentChanges == true)
        session.gate.cancelSignOut()

        var counted: Int?
        let counting = Task { counted = await session.gate.unsentChangeCount?() }
        #expect(await staysTrue { counted == nil }, "No 0 from a repository that is not there yet")
        try databases.finish(0, with: .failure(DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3)))
        await counting.value
        #expect(counted == 3)
    }

    @Test("Signing out while it opens: told at once, the data deleted only after the try ended, its result dropped")
    func signOutWhileOpening() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let data = try Self.writeData(of: stored, fixture)
        let databases = Databases()
        let session = Self.session(fixture, databases)
        var reported: [ObjectIdentifier?] = []
        session.onRepositoryChange = { repository in reported.append(Self.identity(repository)) }
        #expect(await eventually { databases.attempts.count == 1 })

        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.account == nil)
        #expect(!session.isOpeningDatabase)
        #expect(!session.gate.isOpeningDatabase)
        #expect(!session.isAccountDataPending)
        #expect(reported == [nil], "What followed the account is told that it is gone")
        #expect(await staysTrue { Self.exists(data) }, "SQLite still works in this folder")
        // The signed-out view already shows the server menu. It must learn
        // when this account's deletion finishes even if nothing else changes.
        let menuInvalidated = Mutex(false)
        let busy = withObservationTracking {
            session.isInTransition
        } onChange: {
            menuInvalidated.withLock { $0 = true }
        }
        #expect(busy)

        let log = TargetLog()
        try databases.finish(
            0, with: .success(OpenedRepository(repository: FixtureRepository(projects: [], tasks: []), sync: log.target)))
        #expect(await eventually { !session.isInTransition })
        #expect(menuInvalidated.withLock { $0 })
        #expect(!Self.exists(data))
        #expect(session.repository == nil)
        #expect(session.databaseUnavailable == nil)
        #expect(!session.sync.isAttached)
        #expect(log.triggers.isEmpty)
        #expect(reported == [nil])
    }

    @Test("Another user's sign-in waits for it; the first account's late result never becomes theirs")
    func anotherAccountWhileOpening() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (first, _) = fixture.manager().store(signInResult(access: nil))
        let firstData = try Self.writeData(of: first, fixture)
        let databases = Databases()
        let session = Self.session(fixture, databases)
        #expect(await eventually { databases.attempts.count == 1 })
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-2", fixture)
        #expect(await staysTrue { databases.attempts.count == 1 }, "One transition at a time")

        let late = FixtureRepository(projects: [], tasks: [])
        try databases.finish(0, with: .success(OpenedRepository(repository: late)))
        #expect(await eventually { databases.attempts.count == 2 })
        let second = try #require(session.account)
        #expect(second.id != first.id)
        #expect(!Self.exists(firstData))
        #expect(session.isOpeningDatabase)
        #expect(session.repository == nil, "Not the first account's")
        #expect(databases.attempts.last == fixture.manager().databaseURL(for: second.id))

        let own = FixtureRepository(projects: [], tasks: [])
        try databases.finish(1, with: .success(OpenedRepository(repository: own)))
        await session.waitUntilOpened()
        #expect(Self.identity(session.repository) == ObjectIdentifier(own))
        #expect(session.account?.id == second.id)
    }

    @Test("A new token for the same account keeps the try that runs; the failed changes go out once it is open")
    func signInAgainWhileOpening() async throws {
        let fixture = AccountFixture()
        let (stored, _) = fixture.manager().store(signInResult(access: nil))
        let databases = Databases()
        let session = Self.session(fixture, databases)
        #expect(await eventually { databases.attempts.count == 1 })

        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        try await AccountScopeTests.signIn(session.gate.signIn, as: "user-1", fixture)
        #expect(await eventually { session.gate.signIn == nil })
        #expect(session.account?.id == stored.id)
        #expect(session.isOpeningDatabase)
        #expect(databases.attempts.count == 1)

        // A change that failed before this launch.
        let task = TaskItem(id: "t", title: "Synthetic", createdAt: Fixtures.referenceDate)
        let repository = FixtureRepository(projects: [], tasks: [task])
        await repository.setFailure(.failingSync(.server(statusCode: 503)))
        try await repository.perform(.complete(task, at: Fixtures.referenceDate))
        try await waitUntil { await repository.statusSnapshot().failedChangeCount == 1 }
        await repository.setFailure(nil)

        try databases.finish(0, with: .success(OpenedRepository(repository: repository)))
        await session.waitUntilOpened()
        #expect(Self.identity(session.repository) == ObjectIdentifier(repository))
        try await waitUntil { await repository.statusSnapshot().failedChangeCount == 0 }
    }
}
