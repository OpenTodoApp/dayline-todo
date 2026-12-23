#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// ``AccountSession/isUnlocked(for:)`` on real encrypted sessions: the two accounts, the
/// scripted network and the synthetic key of ``EncryptedAccountPrivacyTests``.
@Suite("Siri and Shortcuts ask the encrypted session itself (issue #81)")
@MainActor
struct EncryptedIntentSessionTests {
    private let accounts = EncryptedAccountPrivacyTests()

    private func target(_ session: AccountSession, _ account: AccountID) throws -> IntentTarget {
        IntentTarget(repository: try #require(session.repository), owner: .account(account))
    }

    @Test("Unlocked only for the open account's own repository, and only while the session is")
    func unlockedForItsOwnRepository() async throws {
        defer { accounts.cleanUp() }
        let (sealed, ordinary) = try accounts.enrol()
        let session = await accounts.launch()
        #expect(!session.isUnlocked(for: try target(session, sealed)), "Not unlocked yet")

        try await accounts.unlock(session)
        let own = try target(session, sealed)
        #expect(session.isUnlocked(for: own))
        let scoped = WorkspaceScopedRepository(
            base: own.repository,
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        #expect(session.isUnlocked(for: IntentTarget(repository: scoped, owner: own.owner)), "The chosen workspace")
        #expect(!session.isUnlocked(for: IntentTarget(repository: own.repository, owner: .account(ordinary))))
        #expect(!session.isUnlocked(for: IntentTarget(repository: own.repository, owner: .demo)))
        #expect(!session.isUnlocked(for: IntentTarget(repository: makeRepository(), owner: own.owner)))

        // Another account opens: the old target is over, and the ordinary one has no session.
        try await accounts.open(ordinary, in: session)
        #expect(!session.isUnlocked(for: own))
        #expect(!session.isUnlocked(for: try target(session, ordinary)))

        // The same account again has another repository.
        try await accounts.open(sealed, in: session)
        #expect(!session.isUnlocked(for: own))

        try await accounts.signOut(session)
        #expect(!session.isUnlocked(for: own))
    }

    @Test("Waits only while the session is not verified yet")
    func waiting() async throws {
        defer { accounts.cleanUp() }
        let (_, ordinary) = try accounts.enrol()
        let session = await accounts.launch()
        let clock = ContinuousClock()
        func waited() async -> Duration {
            let start = clock.now
            await session.waitUntilEncryptionVerified(atMost: .seconds(600))
            return start.duration(to: clock.now)
        }
        // Verified as unlocked: at once, although the limit is long.
        try await accounts.unlock(session)
        #expect(await waited() < .seconds(300))
        // An ordinary account has nothing to wait for.
        try await accounts.open(ordinary, in: session)
        #expect(await waited() < .seconds(300))
    }
}
#endif
