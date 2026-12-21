import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

#if canImport(CryptoKit) && canImport(CommonCrypto)
import OpenTodoAPI
#endif

/// A scripted unlock action. Each call records what it was given and waits until the test
/// releases it, so cancellation, account changes and dismissal can land mid-attempt.
private actor UnlockProbe {
    enum Event: Equatable {
        case unlock(AccountID, AccountUnlockModel.Method, String)
    }

    private(set) var events: [Event] = []
    private var pending: [CheckedContinuation<Result<Void, any Error>, Never>] = []
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Answered at once instead of waiting, when set.
    private let immediate: Result<Void, any Error>?

    init(immediate: Result<Void, any Error>? = nil) {
        self.immediate = immediate
    }

    var unlocks: Int { events.filter { if case .unlock = $0 { true } else { false } }.count }

    func unlock(_ account: AccountID, _ secret: AccountUnlockSecret) async throws {
        record(.unlock(account, secret.method, secret.value))
        if let immediate { return try immediate.get() }
        let result: Result<Void, any Error> = await withCheckedContinuation { pending.append($0) }
        try result.get()
    }

    private(set) var commits: [AccountID] = []

    func commit(_ account: AccountID) {
        commits.append(account)
    }

    /// Answers the oldest waiting call.
    func release(_ result: Result<Void, any Error> = .success(())) {
        pending.removeFirst().resume(returning: result)
    }

    /// Returns once `count` events were recorded.
    func waitForEvents(_ count: Int) async {
        while events.count < count {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    private func record(_ event: Event) {
        events.append(event)
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }
}

@MainActor
@Suite("AccountUnlockModel")
struct AccountUnlockModelTests {
    static let home = AccountID(rawValue: "account-home")
    static let work = AccountID(rawValue: "account-work")
    /// Invented test values, never real credentials.
    static let phrase = "  correct horse not real  "
    static let recovery = "AAAA-BBBB-CCCC-NOT-REAL"

    private static func model(_ probe: UnlockProbe, account: AccountID = home) -> AccountUnlockModel {
        AccountUnlockModel(
            account: account,
            prepare: { account, secret in
                try await probe.unlock(account, secret)
                return { await probe.commit(account) }
            })
    }

    // MARK: Start and input

    @Test("Starts typing a passphrase, with nothing to submit")
    func initialState() {
        let model = Self.model(UnlockProbe())
        #expect(model.account == Self.home)
        #expect(model.method == .passphrase)
        #expect(model.phase == .entering)
        #expect(model.failure == nil)
        #expect(model.fieldToFocus == .passphrase)
        #expect(!model.canSubmit)
        #expect(!model.isWorking)
    }

    @Test("An empty field asks for the secret and attempts nothing")
    func missingSecret() async {
        let probe = UnlockProbe(immediate: .success(()))
        let model = Self.model(probe)
        await model.submit()
        #expect(model.failure == .missingSecret)
        #expect(model.phase == .entering)

        model.choose(.recoveryKey)
        #expect(model.failure == nil)
        model.recoveryKey = " \n "
        #expect(!model.canSubmit)
        let requests = model.focusRequests
        await model.submit()
        #expect(model.failure == .missingSecret)
        #expect(model.fieldToFocus == .recoveryKey)
        #expect(model.focusRequests == requests + 1)
        #expect(await probe.events.isEmpty)
    }

    // MARK: Success

    @Test("A passphrase is sent exactly as typed and forgotten once unlocked")
    func passphraseUnlocks() async {
        let probe = UnlockProbe(immediate: .success(()))
        let model = Self.model(probe)
        var unlocked: [AccountID] = []
        model.onUnlock = { unlocked.append($0) }
        model.passphrase = Self.phrase
        #expect(model.canSubmit)
        await model.submit()
        #expect(await probe.events == [.unlock(Self.home, .passphrase, Self.phrase)])
        #expect(model.phase == .unlocked)
        #expect(model.passphrase.isEmpty)
        #expect(model.failure == nil)
        #expect(model.fieldToFocus == nil)
        #expect(unlocked == [Self.home])
        #expect(await probe.commits == [Self.home])
        #expect(!model.canSubmit)
    }

    @Test("A recovery key unlocks with the recovery method, and both fields are cleared")
    func recoveryKeyUnlocks() async {
        let probe = UnlockProbe(immediate: .success(()))
        let model = Self.model(probe)
        model.passphrase = "typed first, not real"
        model.choose(.recoveryKey)
        model.recoveryKey = Self.recovery
        await model.submit()
        #expect(await probe.events == [.unlock(Self.home, .recoveryKey, Self.recovery)])
        #expect(model.phase == .unlocked)
        #expect(model.passphrase.isEmpty)
        #expect(model.recoveryKey.isEmpty)
    }

    @Test("An unlocked model accepts no further attempt")
    func unlockedIsFinal() async {
        let probe = UnlockProbe(immediate: .success(()))
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        await model.submit()
        model.passphrase = Self.phrase
        await model.submit()
        model.choose(.recoveryKey)
        #expect(await probe.unlocks == 1)
        #expect(model.method == .passphrase)
    }

    // MARK: Failures

    @Test("A wrong passphrase is cleared and refocused")
    func wrongPassphrase() async {
        let probe = UnlockProbe(immediate: .failure(AccountUnlockModel.Failure.invalidSecret))
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        await model.submit()
        #expect(model.failure == .invalidSecret)
        #expect(model.phase == .entering)
        #expect(model.passphrase.isEmpty)
        #expect(model.fieldToFocus == .passphrase)
    }

    @Test("A wrong recovery key stays for correction")
    func wrongRecoveryKey() async {
        let probe = UnlockProbe(immediate: .failure(AccountUnlockModel.Failure.invalidSecret))
        let model = Self.model(probe)
        model.choose(.recoveryKey)
        model.recoveryKey = Self.recovery
        await model.submit()
        #expect(model.failure == .invalidSecret)
        #expect(model.recoveryKey == Self.recovery)
        #expect(model.fieldToFocus == .recoveryKey)
        #expect(model.canSubmit)
    }

    @Test(
        "Failures are worded by kind, and the typed passphrase stays for anything but a wrong secret",
        arguments: [
            (AppError.offline as any Error, AccountUnlockModel.Failure.connection(.offline)),
            (AppError.timeout(), .connection(.timeout())),
            (AccountUnlockModel.Failure.wrongAccount, .wrongAccount),
            (AccountUnlockModel.Failure.encryptionChanged, .encryptionChanged),
            (AccountUnlockModel.Failure.accountUnavailable, .accountUnavailable),
            (CancellationError(), .interrupted),
            (URLError(.badURL), .unexpected),
        ]
    )
    func failures(error: any Error, expected: AccountUnlockModel.Failure) async {
        let probe = UnlockProbe(immediate: .failure(error))
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        await model.submit()
        #expect(model.failure == expected)
        #expect(model.phase == .entering)
        #expect(model.passphrase == Self.phrase)
        #expect(model.canSubmit)
    }

    @Test("Choosing the other method clears the failure; not while unlocking")
    func chooseMethod() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        await model.submit()
        #expect(model.failure == .missingSecret)
        model.choose(.recoveryKey)
        #expect(model.failure == nil)
        #expect(model.fieldToFocus == .recoveryKey)

        model.recoveryKey = Self.recovery
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)
        #expect(model.isWorking)
        model.choose(.passphrase)
        #expect(model.method == .recoveryKey)
        await probe.release()
        await submitting.value
        #expect(model.phase == .unlocked)
    }

    // MARK: Stale attempts

    @Test("Cancel goes back to typing, keeps the text and ignores the late failure")
    func cancelIgnoresLateFailure() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)
        #expect(model.phase == .unlocking)
        #expect(!model.canSubmit)

        model.cancel()
        #expect(model.phase == .entering)
        #expect(model.passphrase == Self.phrase)
        #expect(model.fieldToFocus == .passphrase)

        await probe.release(.failure(AccountUnlockModel.Failure.invalidSecret))
        await submitting.value
        #expect(model.failure == nil)
        #expect(model.passphrase == Self.phrase)
        #expect(await probe.events == [.unlock(Self.home, .passphrase, Self.phrase)])
    }

    @Test("A cancelled attempt that finishes verification never stores a key or reports success")
    func cancelDiscardsLateSuccess() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        var unlocked = 0
        model.onUnlock = { _ in unlocked += 1 }
        model.passphrase = Self.phrase
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)
        model.cancel()
        await probe.release()
        await submitting.value
        #expect(model.phase == .entering)
        #expect(unlocked == 0)
        #expect(await probe.events == [.unlock(Self.home, .passphrase, Self.phrase)])
        #expect(await probe.commits.isEmpty)
    }

    @Test("The next attempt waits until the cancelled one has finished")
    func nextAttemptWaitsForStale() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        let first = Task { await model.submit() }
        await probe.waitForEvents(1)
        model.cancel()

        model.passphrase = "second try, not real"
        let second = Task.immediate { await model.submit() }
        #expect(model.phase == .unlocking)
        #expect(await probe.events.count == 1)

        await probe.release()  // the stale first attempt succeeds after all
        await first.value
        #expect(await probe.commits.isEmpty)
        await probe.waitForEvents(2)
        #expect(
            await probe.events == [
                .unlock(Self.home, .passphrase, Self.phrase),
                .unlock(Self.home, .passphrase, "second try, not real"),
            ])
        await probe.release()
        await second.value
        #expect(model.phase == .unlocked)
    }

    @Test("Switching accounts mid-attempt forgets both secrets and ignores the old account's late unlock")
    func switchAccountMidAttempt() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        var unlocked: [AccountID] = []
        model.onUnlock = { unlocked.append($0) }
        model.choose(.recoveryKey)
        model.recoveryKey = Self.recovery
        let first = Task { await model.submit() }
        await probe.waitForEvents(1)

        model.switchAccount(to: Self.work)
        #expect(model.account == Self.work)
        #expect(model.phase == .entering)
        #expect(model.recoveryKey.isEmpty)
        #expect(model.passphrase.isEmpty)
        #expect(model.method == .recoveryKey)

        await probe.release()
        await first.value
        #expect(model.phase == .entering)
        #expect(unlocked.isEmpty)

        model.recoveryKey = Self.recovery
        let second = Task { await model.submit() }
        await probe.waitForEvents(2)
        await probe.release()
        await second.value
        #expect(
            await probe.events == [
                .unlock(Self.home, .recoveryKey, Self.recovery),
                .unlock(Self.work, .recoveryKey, Self.recovery),
            ])
        #expect(unlocked == [Self.work])
        #expect(await probe.commits == [Self.work])
    }

    @Test("Switching to another account after a failure starts over")
    func switchAccountAfterFailure() async {
        let probe = UnlockProbe(immediate: .failure(AppError.offline))
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        await model.submit()
        #expect(model.failure == .connection(.offline))
        model.switchAccount(to: Self.home)
        #expect(model.failure == .connection(.offline))
        model.switchAccount(to: Self.work)
        #expect(model.failure == nil)
        #expect(model.passphrase.isEmpty)
    }

    @Test("Dismissal mid-attempt forgets the secrets, ignores a late unlock and accepts nothing more")
    func dismissMidAttempt() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        var unlocked = 0
        model.onUnlock = { _ in unlocked += 1 }
        model.passphrase = Self.phrase
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)

        model.dismiss()
        #expect(model.isDismissed)
        #expect(model.passphrase.isEmpty)
        #expect(model.phase == .entering)
        #expect(model.fieldToFocus == nil)

        await probe.release()
        await submitting.value
        #expect(unlocked == 0)
        #expect(model.phase == .entering)

        model.passphrase = Self.phrase
        #expect(!model.canSubmit)
        await model.submit()
        model.switchAccount(to: Self.work)
        #expect(model.account == Self.home)
        #expect(await probe.events == [.unlock(Self.home, .passphrase, Self.phrase)])
        #expect(await probe.commits.isEmpty)
    }

    @Test("Cancelling the caller of submit invalidates the attempt like Cancel")
    func cancelledCaller() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)
        submitting.cancel()
        await probe.release()
        await submitting.value
        #expect(model.phase == .entering)
        #expect(model.failure == nil)
        #expect(model.passphrase == Self.phrase)
        #expect(await probe.events == [.unlock(Self.home, .passphrase, Self.phrase)])
        #expect(await probe.commits.isEmpty)
    }

    @Test("Cancel and dismiss do nothing harmful when idle")
    func idleCancel() {
        let model = Self.model(UnlockProbe())
        model.passphrase = Self.phrase
        model.cancel()
        #expect(model.phase == .entering)
        #expect(model.passphrase == Self.phrase)
        model.dismiss()
        model.dismiss()
        #expect(model.isDismissed)
    }

    // MARK: Secrets stay out of text

    @Test("Neither the secret nor the model prints, dumps or reflects typed text")
    func redaction() async {
        let probe = UnlockProbe()
        let model = Self.model(probe)
        model.passphrase = Self.phrase
        let submitting = Task { await model.submit() }
        await probe.waitForEvents(1)

        let secret = AccountUnlockSecret(method: .passphrase, value: Self.phrase)
        var dumped = ""
        dump(secret, to: &dumped)
        dump(model, to: &dumped)
        let texts = [
            String(describing: secret), String(reflecting: secret), "\(secret)", dumped,
            String(describing: Mirror(reflecting: model).children.map { "\($0.label ?? ""): \($0.value)" }),
        ]
        for text in texts {
            #expect(!text.contains("correct horse"), "\(text)")
        }
        #expect(String(describing: secret).contains("redacted"))

        model.cancel()
        await probe.release(.failure(AccountUnlockModel.Failure.invalidSecret))
        await submitting.value
    }

    #if canImport(CryptoKit) && canImport(CommonCrypto)
    // MARK: Staged transport connection

    @Test(
        "The transport's errors become the model's failures",
        arguments: [
            (EncryptedContentError.invalidSecret as any Error, AccountUnlockModel.Failure.invalidSecret),
            (EncryptedContentError.malformed, .unexpected),
            (EncryptedAccountTransport.Failure.wrongAccount, .wrongAccount),
            (EncryptedAccountTransport.Failure.locked, .interrupted),
            (EncryptedAccountTransport.Failure.profileChanged, .encryptionChanged),
            (AppError.offline, .connection(.offline)),
            (CancellationError(), .interrupted),
        ]
    )
    func transportFailures(error: any Error, expected: AccountUnlockModel.Failure) {
        #expect(AccountUnlockModel.failure(for: EncryptedAccountUnlock.failure(for: error)) == expected)
    }

    @Test("The secret maps to the API layer's form without changing it")
    func apiSecret() {
        let phrase = AccountUnlockSecret(method: .passphrase, value: Self.phrase).unlockSecret
        let recovery = AccountUnlockSecret(method: .recoveryKey, value: Self.recovery).unlockSecret
        guard case let .passphrase(text) = phrase, case let .recovery(key) = recovery else {
            Issue.record("Wrong secret kind")
            return
        }
        #expect(text == Self.phrase)
        #expect(key == Self.recovery)
    }

    @Test("A gone account fails without a transport")
    func goneAccount() async {
        let connection = EncryptedAccountUnlock(transport: { _ in nil })
        let model = AccountUnlockModel(account: Self.home, connection: connection)
        model.passphrase = Self.phrase
        await model.submit()
        #expect(model.failure == .accountUnavailable)
    }
    #endif
}
