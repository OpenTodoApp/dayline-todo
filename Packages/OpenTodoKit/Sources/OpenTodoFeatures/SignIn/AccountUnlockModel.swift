import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoModel

/// Unlocks the end-to-end encryption of an account that already exists and is already
/// signed in (issue #81): the user types the passphrase or the recovery key they set up in
/// the web app, and an injected, local action turns it into the account's content key.
///
/// Staged: no production screen shows it yet, and the app's sign-in never creates one.
/// The view is only built in Debug until encrypted sync is proven safe.
///
/// A pure state machine over ``Prepare``: views bind to ``passphrase`` and ``recoveryKey``,
/// call ``submit()``, ``cancel()``, ``switchAccount(to:)`` and ``dismiss()``, and show
/// ``phase`` and ``failure``. No SwiftUI, so every transition is tested on Linux.
///
/// Secrets: the typed text lives in the two text properties only, and only until the
/// account is unlocked, the account changes or the flow is dismissed. The attempt carries it
/// as an ``AccountUnlockSecret``, which never prints, dumps or encodes its value. Nothing
/// here logs or stores either secret; storing the derived key is the action's job.
///
/// Stale attempts: every attempt has a ticket. ``cancel()``, ``switchAccount(to:)``,
/// ``dismiss()`` and a cancelled caller of ``submit()`` invalidate it, and a result that
/// arrives afterwards changes nothing on screen. Only a current attempt can start saving
/// the derived key. Discarding a prepared result never removes a previously stored key.
@Observable
@MainActor
public final class AccountUnlockModel {
    /// What the user types to unlock the account.
    public enum Method: String, Hashable, Sendable, CaseIterable {
        /// The passphrase chosen when encryption was turned on.
        case passphrase
        /// The recovery key the web app showed when encryption was turned on.
        case recoveryKey
    }

    public enum Phase: Hashable, Sendable {
        /// Typing; also after a failure, a cancel or an account change.
        case entering
        /// An attempt runs; the fields and the method are locked.
        case unlocking
        /// The account is unlocked. The model accepts no further attempt.
        case unlocked
    }

    /// Why the last attempt did not unlock the account. Also what a ``Prepare`` action
    /// throws when it can say more than "it failed".
    public enum Failure: Error, Hashable, Sendable {
        /// The field for the chosen method is empty. Nothing was attempted.
        case missingSecret
        /// The passphrase or recovery key does not unlock this account's key.
        case invalidSecret
        /// The server answered for another user than the account being unlocked.
        case wrongAccount
        /// The account is gone or not ready, for example after it was signed out.
        case accountUnavailable
        /// Encryption changed on the server (turned off, or a new key version) while unlocking.
        case encryptionChanged
        /// The attempt was cut short by something other than the user, for example a lock.
        case interrupted
        /// A network or server problem, worded by the design system's `ErrorPresentation`.
        case connection(AppError)
        /// Anything else.
        case unexpected
    }

    /// Persist the derived key only after checking cancellation and session ownership.
    public typealias Commit = @Sendable () async throws -> Void
    /// Verify the secret locally without writing credentials. Never persist the input.
    public typealias Prepare = @Sendable (AccountID, AccountUnlockSecret) async throws -> Commit

    // MARK: Input

    /// The passphrase as typed. Shown only in a secure field. Sent exactly as typed.
    public var passphrase = ""
    /// The recovery key as typed. Shown only in a secure field. Grouping is left to the action.
    public var recoveryKey = ""

    // MARK: State

    /// The account being unlocked, by the app's local ID.
    public private(set) var account: AccountID
    public private(set) var method: Method = .passphrase
    public private(set) var phase: Phase = .entering
    /// Why the last attempt failed; `nil` while typing anew, unlocking and after success.
    public private(set) var failure: Failure?
    /// The field the screen should focus: the one for ``method`` while typing.
    public private(set) var fieldToFocus: Method?
    /// Counts focus requests, so a view can refocus the same field after a failure.
    public private(set) var focusRequests = 0
    /// `true` after ``dismiss()``. A dismissed model accepts nothing; present a new one.
    public private(set) var isDismissed = false

    /// Called once when the account is unlocked.
    @ObservationIgnored public var onUnlock: (@MainActor (AccountID) -> Void)?

    private let prepare: Prepare
    /// The ticket of the attempt whose result may still change the screen.
    @ObservationIgnored private var currentTicket: UUID?
    /// The latest attempt, finished or not; the next one waits for it.
    @ObservationIgnored private var latestAttempt: Task<Void, Never>?

    public init(account: AccountID, prepare: @escaping Prepare) {
        self.account = account
        self.prepare = prepare
        fieldToFocus = .passphrase
    }

    // MARK: Derived

    public var isWorking: Bool { phase == .unlocking }

    /// Whether the Unlock button is enabled: typing, and the field is not empty.
    public var canSubmit: Bool { phase == .entering && !isDismissed && typedSecret() != nil }

    // MARK: Actions

    /// Switches between passphrase and recovery key. Not while an attempt runs.
    public func choose(_ method: Method) {
        guard method != self.method, phase == .entering, !isDismissed else { return }
        self.method = method
        failure = nil
        requestFocus(method)
    }

    /// Unlocks the account with the text typed for ``method``. Returns when the attempt is
    /// over, or at once when there is nothing to attempt. Cancelling the caller invalidates
    /// the attempt like ``cancel()``.
    public func submit() async {
        guard phase == .entering, !isDismissed else { return }
        guard let secret = typedSecret() else {
            failure = .missingSecret
            requestFocus(method)
            return
        }
        let ticket = UUID()
        currentTicket = ticket
        phase = .unlocking
        failure = nil
        fieldToFocus = nil
        let account = account
        let prepare = prepare
        let previous = latestAttempt
        let attempt = Task { [weak self] in
            await previous?.value
            do {
                try Task.checkCancellation()
                let commit = try await prepare(account, secret)
                guard self?.currentTicket == ticket else { return }
                try Task.checkCancellation()
                try await commit()
                guard self?.currentTicket == ticket else { return }
                self?.finish(.success(()))
            } catch {
                guard self?.currentTicket == ticket else { return }
                if Task.isCancelled {
                    self?.abandon(ticket)
                } else {
                    self?.finish(.failure(error))
                }
            }
        }
        latestAttempt = attempt
        await withTaskCancellationHandler {
            await attempt.value
        } onCancel: {
            attempt.cancel()
        }
    }

    /// Stops the running attempt and goes back to typing. The typed text stays.
    public func cancel() {
        guard phase == .unlocking else { return }
        invalidate()
        phase = .entering
        requestFocus(method)
    }

    /// Unlocks another account from now on, for example after the foreground account
    /// changed. Invalidates the running attempt and forgets both typed secrets.
    public func switchAccount(to account: AccountID) {
        guard account != self.account, !isDismissed else { return }
        invalidate()
        self.account = account
        clearSecrets()
        failure = nil
        phase = .entering
        requestFocus(method)
    }

    /// The screen goes away: invalidates the running attempt and forgets both typed secrets.
    public func dismiss() {
        guard !isDismissed else { return }
        invalidate()
        isDismissed = true
        clearSecrets()
        failure = nil
        fieldToFocus = nil
        if phase == .unlocking { phase = .entering }
    }

    /// Map failures from preparation and storage to the same presentation.
    public nonisolated static func failure(for error: any Error) -> Failure {
        switch error {
        case let failure as Failure: failure
        case let error as AppError: .connection(error)
        case is CancellationError: .interrupted
        default: .unexpected
        }
    }

    // MARK: Private

    private func typedSecret() -> AccountUnlockSecret? {
        switch method {
        case .passphrase:
            passphrase.isEmpty ? nil : AccountUnlockSecret(method: .passphrase, value: passphrase)
        case .recoveryKey:
            recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil : AccountUnlockSecret(method: .recoveryKey, value: recoveryKey)
        }
    }

    private func finish(_ outcome: Result<Void, any Error>) {
        currentTicket = nil
        switch outcome {
        case .success:
            phase = .unlocked
            clearSecrets()
            failure = nil
            fieldToFocus = nil
            onUnlock?(account)
        case let .failure(error):
            let failure = Self.failure(for: error)
            phase = .entering
            self.failure = failure
            // A wrong passphrase is typed again; a long recovery key is corrected in place.
            if failure == .invalidSecret, method == .passphrase { passphrase = "" }
            requestFocus(method)
        }
    }

    /// The caller of ``submit()`` was cancelled: back to typing, unless already invalidated.
    private func abandon(_ ticket: UUID) {
        guard currentTicket == ticket else { return }
        currentTicket = nil
        if phase == .unlocking { phase = .entering }
        requestFocus(method)
    }

    private func invalidate() {
        currentTicket = nil
        latestAttempt?.cancel()
    }

    private func clearSecrets() {
        passphrase = ""
        recoveryKey = ""
    }

    private func requestFocus(_ field: Method) {
        guard !isDismissed else { return }
        fieldToFocus = field
        focusRequests += 1
    }
}

extension AccountUnlockModel: CustomReflectable {
    /// Keep the typed input out of reflection and `dump`.
    public nonisolated var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The passphrase or recovery key of one attempt. Only this module reads the value, and
/// only to hand it to the unlock. Not `Equatable`, `Hashable` or `Codable` on purpose.
public struct AccountUnlockSecret: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let method: AccountUnlockModel.Method
    let value: String

    init(method: AccountUnlockModel.Method, value: String) {
        self.method = method
        self.value = value
    }

    public var description: String { "AccountUnlockSecret(\(method.rawValue), <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["method": method]) }
}
