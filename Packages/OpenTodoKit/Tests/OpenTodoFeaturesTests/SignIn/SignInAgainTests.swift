import Foundation
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("Sign in again (gate)")
struct SignInAgainGateTests {
    static let account = SignedInAccount(server: liveServer, connectionMode: .accessLogin)

    static func gate(reason: AccountStatus? = nil) -> SignInGateModel {
        SignInGateModel(account: account, signInAgainReason: reason) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly))
        } makeSignInAgain: { account in
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: account.server.displayName)
        }
    }

    @Test("A stored reason is shown at launch; active is not a reason")
    func launchReason() {
        #expect(Self.gate(reason: .accessExpired).signInAgainReason == .accessExpired)
        #expect(Self.gate(reason: .active).signInAgainReason == nil)
        #expect(Self.gate().signIn == nil)
    }

    @Test("Access expired: only the Access login runs; success clears the reason")
    func accessLogin() async {
        let gate = Self.gate()
        var calls = 0
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in
            calls += 1
            return true
        }
        gate.markNeedsSignIn(.accessExpired)
        #expect(gate.signInAgainReason == .accessExpired)
        await gate.signInAgain()
        #expect(calls == 1)
        #expect(gate.signInAgainReason == nil)
        #expect(gate.signIn == nil)
        #expect(gate.account == Self.account)
    }

    @Test("A closed login keeps the reason; another failure is shown")
    func accessLoginCancelledOrFailing() async {
        let gate = Self.gate(reason: .accessExpired)
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in false }
        await gate.signInAgain()
        #expect(gate.signInAgainReason == .accessExpired)
        #expect(gate.signInAgainError == nil)
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in throw .offline }
        await gate.signInAgain()
        #expect(gate.signInAgainReason == .accessExpired)
        #expect(gate.signInAgainError == .offline)
        gate.dismissSignInAgainError()
        #expect(gate.signInAgainError == nil)
    }

    @Test("A rejected token during the Access re-login opens the token flow for the same server")
    func accessLoginTokenRejected() async throws {
        let gate = Self.gate(reason: .accessExpired)
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in throw .expired }
        await gate.signInAgain()
        #expect(gate.signInAgainReason == .tokenRejected)
        #expect(gate.isRenewingSignIn)
        #expect(gate.signIn?.serverText == liveHost)
    }

    @Test("Token rejected: the sign-in flow runs over the content and its result replaces the account")
    func tokenFlow() async throws {
        let gate = Self.gate()
        var results: [SignInResult] = []
        gate.onSignedIn = { results.append($0) }
        gate.markNeedsSignIn(.tokenRejected)
        // An ended Access session does not hide a rejected token.
        gate.markNeedsSignIn(.accessExpired)
        #expect(gate.signInAgainReason == .tokenRejected)
        await gate.signInAgain()
        let flow = try #require(gate.signIn)
        #expect(gate.account == Self.account)
        gate.cancelSignInAgain()
        #expect(gate.signIn == nil)
        #expect(gate.signInAgainReason == .tokenRejected)
        await gate.signInAgain()
        let again = try #require(gate.signIn)
        #expect(again !== flow)
        await again.submitServer()
        again.apiToken = "ot_not-a-real-token"
        await again.submitAPIToken()
        again.finish()
        #expect(gate.signIn == nil)
        #expect(gate.signInAgainReason == nil)
        #expect(results.count == 1)
    }

    @Test(
        "Unconfirmed encryption: the complete sign-in runs, also when the Access session ended (issue #81)",
        arguments: [nil, AccountStatus.accessExpired])
    func encryptionUnconfirmed(status: AccountStatus?) async throws {
        let gate = Self.gate(reason: status)
        gate.onSignInAgain = { (_: Bool) async throws(AppError) -> Bool in
            Issue.record("The Access login alone does not confirm the encryption")
            return true
        }
        gate.markEncryptionUnconfirmed()
        gate.markNeedsSignIn(.accessExpired)
        #expect(gate.signInAgainReason == .encryptionUnconfirmed)
        await gate.signInAgain()
        #expect(gate.signIn?.serverText == liveHost)
        #expect(gate.account == Self.account)
        gate.cancelSignInAgain()
        #expect(gate.signInAgainReason == .encryptionUnconfirmed)
    }

    @Test("A rejected token outranks unconfirmed encryption until the server accepts it (issue #81)")
    func rejectedTokenOrEncryption() {
        let gate = Self.gate(reason: .tokenRejected)
        gate.markEncryptionUnconfirmed()
        #expect(gate.signInAgainReason == .tokenRejected)
        gate.markEncryptionUnconfirmed(tokenWorks: true)
        #expect(gate.signInAgainReason == .encryptionUnconfirmed)
        gate.markNeedsSignIn(.tokenRejected)
        #expect(gate.signInAgainReason == .tokenRejected)
    }

    @Test("An Access login that is open when the lost encryption is found doesn't end \"Sign in again\" (issue #81)")
    func encryptionFoundDuringAccessLogin() async {
        let gate = Self.gate(reason: .accessExpired)
        gate.onSignInAgain = { [weak gate] (_: Bool) async throws(AppError) -> Bool in
            gate?.markEncryptionUnconfirmed()
            return true
        }
        await gate.signInAgain()
        #expect(gate.signInAgainReason == .encryptionUnconfirmed)
        #expect(!gate.isSigningInAgain)
    }

    @Test("Sign-out clears the reason")
    func signOutClears() {
        let gate = Self.gate(reason: .accessExpired)
        gate.requestSignOut(unsentChangeCount: 1)
        gate.confirmSignOut()
        #expect(gate.signInAgainReason == nil)
        #expect(gate.account == nil)
    }
}

@MainActor
@Suite("AccountSession")
struct AccountSessionTests {
    final class Opened {
        var accounts: [AccountID] = []
        var repositories: [FixtureRepository] = []
    }

    static func session(_ fixture: AccountFixture, opened: Opened) -> (AccountSession, PausableTransport) {
        let transport = PausableTransport(fixture.transport)
        let session = AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: transport, defaultServer: liveHost
        ) { account, _, _ in
            let repository = FixtureRepository(projects: [], tasks: [])
            opened.accounts.append(account.id)
            opened.repositories.append(repository)
            return OpenedRepository(repository: repository)
        }
        return (session, transport)
    }

    @Test("Without a stored account the sign-in flow shows; after it, the repository opens")
    func firstSignIn() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/health", Answer.accessGate, Answer.health())
        fixture.transport.on("/api/v1/me", Answer.me())
        let opened = Opened()
        let (session, _) = Self.session(fixture, opened: opened)
        #expect(session.repository == nil)
        let flow = try #require(session.gate.signIn)
        await flow.submitServer()
        await flow.signInWithCloudflare()
        flow.apiToken = liveToken
        await flow.submitAPIToken()
        flow.finish()
        #expect(session.account?.account.connectionMode == .accessLogin)
        #expect(session.repository != nil)
        #expect(opened.accounts == [try #require(session.account?.id)])
        #expect(try fixture.credentials.credential(.openTodoToken, for: opened.accounts[0])?.value == liveToken)
    }

    @Test("A stored account opens at once; a stored expiry pauses the network and asks to sign in again")
    func launchExpired() throws {
        let fixture = AccountFixture()
        let id = fixture.manager().store(signInResult(access: accessJWT(exp: 1_764_000_000))).account.id
        let opened = Opened()
        let (session, transport) = Self.session(fixture, opened: opened)
        #expect(opened.accounts == [id])
        #expect(session.gate.account != nil)
        #expect(session.gate.signInAgainReason == .accessExpired)
        #expect(transport.pauseReason == .accessExpired)
    }

    @Test("accessExpired from sync: paused, marked, outbox kept; the Access re-login resumes and retries")
    func expiryFromSync() async throws {
        let fixture = AccountFixture()
        fixture.transport.on("/api/v1/me", Answer.me())
        let id = fixture.manager().store(signInResult()).account.id
        let opened = Opened()
        let (session, transport) = Self.session(fixture, opened: opened)
        let repository = try #require(opened.repositories.first)
        await repository.setFailure(.failingSync(.accessExpired))
        try await repository.create(TaskDraft(title: "Kept while signed out of Access"))
        try await waitUntil { session.gate.signInAgainReason == .accessExpired }
        #expect(transport.pauseReason == .accessExpired)
        #expect(try fixture.registry.load()[id]?.status == .accessExpired)
        #expect(await repository.statusSnapshot().failedChangeCount == 1)

        await repository.setFailure(nil)
        await session.gate.signInAgain()
        #expect(session.gate.signInAgainReason == nil)
        #expect(transport.pauseReason == nil)
        #expect(session.account?.status == .active)
        try await waitUntil { await repository.statusSnapshot().failedChangeCount == 0 }
    }

    @Test("Sign-out wipes the account and shows the sign-in flow")
    func signOut() async throws {
        let fixture = AccountFixture()
        _ = fixture.manager().store(signInResult())
        let (session, _) = Self.session(fixture, opened: Opened())
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.repository == nil)
        #expect(session.gate.signIn != nil)
        try await waitUntil { fixture.credentials.itemCount == 0 }
        #expect(try fixture.registry.load().accounts.isEmpty)
    }

    private func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        Issue.record("condition not met in time")
    }
}
