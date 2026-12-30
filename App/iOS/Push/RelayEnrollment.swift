#if os(iOS)
import CryptoKit
import Foundation

/// The account and the servers a push registration belongs to. A change of any field is
/// another enrollment: the old one is revoked first.
struct RelayOwner: Codable, Equatable, Sendable {
    let accountID: String
    let server: String
    let relay: String
    let userID: String
    /// `production` or `development`, as in the app's push entitlement.
    let environment: String
    /// The account's sync device ID, sent as it is.
    let deviceID: String

    fileprivate var isComplete: Bool {
        [accountID, server, relay, userID, deviceID].allSatisfy { !$0.isEmpty }
            && ["production", "development"].contains(environment)
    }
}

enum RelayEnrollmentError: Error, Equatable {
    /// Push is off, or only a revocation is left.
    case notEnabled
    /// `disable()` was called meanwhile; the result was dropped.
    case stopped
    case invalidOwner
    /// The server registered another device or included content.
    case unexpectedRegistration
    /// The saved state cannot be decoded. `disable()` removes it.
    case unreadable
    case keychain(OSStatus)
}

/// The iPhone's opt-in to push through the relay, for one account at a time. Off by default.
///
/// **Revocable before it is registered.** A due token identifies a registration and is all it
/// takes to remove it, without the session. It is saved before the first request that carries
/// it, so a registration the app never heard back from can still be revoked after a relaunch.
///
/// **Stopping wins.** `disable()` erases the owner and the session before its first
/// suspension and keeps only the server and the due token. Requests run one at a time and
/// are never cancelled halfway: the revocation follows a running registration, so it also
/// covers one that arrives late, and that registration's result is dropped.
///
/// The app uses one instance: the saved state is read once and then kept in memory.
@MainActor
final class RelayEnrollment {
    /// The server asks for a renewal within the same time (`RenewWithin`).
    static let renewsBeforeExpiry: TimeInterval = 7 * 24 * 60 * 60

    private let storage: any RelayEnrollmentStorage
    private let network: RelayEnrollmentNetwork
    private let now: () -> Date

    private var record: RelayEnrollmentRecord?
    private var isLoaded = false
    /// `disable()` was called and has not reached the record yet, because it was unreadable.
    private var isStopRequested = false
    /// `false` while the storage still holds an enrollment that was stopped.
    private var isStopSaved = true
    /// A first registration is under way.
    private var isRegistering = false
    /// Counts the calls of `disable()`: work begun before one is out of date after it.
    private var stops = 0
    private var last: Task<Void, Never>?

    convenience init() {
        self.init(storage: RelayEnrollmentKeychain.app(), network: .live)
    }

    init(
        storage: any RelayEnrollmentStorage, network: RelayEnrollmentNetwork,
        now: @escaping () -> Date = { Date() }
    ) {
        self.storage = storage
        self.network = network
        self.now = now
    }

    /// The enrolled owner; `nil` when push is off or only a revocation is left. Throws while
    /// the Keychain cannot be read, as before the first unlock: that is not "off".
    ///
    /// Keychain items outlive the app's deletion, so the caller compares the account with the
    /// signed-in ones and calls `disable()` for one that is gone.
    func restore() throws -> RelayOwner? {
        try loaded()?.active?.owner
    }

    /// Whether the server may still hold a registration that was stopped or never confirmed:
    /// `disable()` tries again. `false` while the Keychain cannot be read; `restore()` throws then.
    var pendingRevocation: Bool {
        guard let record = try? loaded() else { return false }
        return record.active == nil && !isRegistering
    }

    /// Opts in. Another owner's enrollment and a revocation that is left are revoked first;
    /// if that fails, nothing is registered. A first registration that fails is revoked too.
    /// The same owner may pass a new session; the enrollment then keeps its due token.
    func enable(owner: RelayOwner, sessionCookie: String, token: Data) async throws {
        try await perform { [self] started in
            var saved = try loaded()
            if saved != nil, saved?.active?.owner != owner {
                try await revokeSaved()
                try checkNotStopped(since: started)
                saved = nil
            }
            guard owner.isComplete else { throw RelayEnrollmentError.invalidOwner }
            // Built first: an address it refuses could never be revoked either.
            let session = try network.session(owner, sessionCookie)
            if saved == nil {
                try save(RelayEnrollmentRecord(server: owner.server, dueToken: Self.makeDueToken(), active: nil))
                isRegistering = true
            }
            try await register(
                token, owner: owner, sessionCookie: sessionCookie, through: session, sendsDueToken: true, since: started
            )
        }
    }

    /// Hands over the current APNs token. Registers only when the token changed, the
    /// registration expires soon or the server asked for it (`report`), because the server
    /// takes five registrations per user and hour. Safe to call on every launch.
    func refresh(token: Data) async throws {
        try await perform { [self] started in
            guard let record = try loaded(), let active = record.active else { throw RelayEnrollmentError.notEnabled }
            let renewsAt = now().addingTimeInterval(Self.renewsBeforeExpiry).timeIntervalSince1970 * 1_000
            guard
                active.isRenewalRequested || active.tokenDigest != record.digest(of: token)
                    || Double(active.expiresAt) <= renewsAt
            else { return }
            let session = try network.session(active.owner, active.sessionCookie)
            func renew(sendsDueToken: Bool) async throws {
                try await register(
                    token, owner: active.owner, sessionCookie: active.sessionCookie, through: session,
                    sendsDueToken: sendsDueToken, since: started)
            }
            do {
                // Without the due token the server renews only a registration it still has.
                try await renew(sendsDueToken: false)
            } catch RelayClientError.notRegistered {
                // The server drops a registration whose token Apple refused.
                try checkNotStopped(since: started)
                try await renew(sendsDueToken: true)
            }
        }
    }

    /// Reports the local notifications actually scheduled. `true` asks for `refresh(token:)`;
    /// the request is saved, so that call registers even with an unchanged token.
    func report(cursor: Int64, untilMilliseconds: Int64) async throws -> Bool {
        try await perform { [self] started in
            guard var record = try loaded(), let active = record.active else { throw RelayEnrollmentError.notEnabled }
            let session = try network.session(active.owner, active.sessionCookie)
            let renews: Bool
            do {
                renews = try await session.reportScheduled(
                    registrationID: active.registrationID, cursor: cursor, untilMilliseconds: untilMilliseconds)
            } catch RelayClientError.notRegistered {
                renews = true
            }
            try checkNotStopped(since: started)
            if renews != active.isRenewalRequested {
                record.active?.isRenewalRequested = renews
                try save(record)
            }
            return renews
        }
    }

    /// Opts out, for good before the first suspension. Throws when the server could not be
    /// told; the revocation stays saved and the next call tries again. Does nothing when off.
    func disable() async throws {
        stops += 1
        isStopRequested = true
        _ = try? loaded()
        try await serialized { [self] in
            do {
                try await revokeSaved()
            } catch RelayEnrollmentError.unreadable {
                // Nothing in it can be used or revoked. Removed, so push can be enabled again.
                try storage.remove()
                isLoaded = true
                isStopRequested = false
                throw RelayEnrollmentError.unreadable
            }
        }
    }

    // MARK: - Requests

    private func register(
        _ token: Data, owner: RelayOwner, sessionCookie: String, through session: any RelayEnrollmentSession,
        sendsDueToken: Bool, since started: Int
    ) async throws {
        guard var record else { throw RelayEnrollmentError.notEnabled }
        let registration = try await session.register(
            deviceID: owner.deviceID, token: token, environment: owner.environment,
            dueToken: sendsDueToken ? record.dueToken : nil)
        try checkNotStopped(since: started)
        guard registration.deviceId == owner.deviceID, !registration.includeContent, !registration.id.isEmpty
        else { throw RelayEnrollmentError.unexpectedRegistration }
        record.active = .init(
            owner: owner, sessionCookie: sessionCookie, registrationID: registration.id,
            expiresAt: registration.expiresAt, tokenDigest: record.digest(of: token), isRenewalRequested: false)
        try save(record)
        isRegistering = false
    }

    /// Stops what is saved and removes it once the server confirmed the revocation.
    private func revokeSaved() async throws {
        guard try loaded() != nil else { return }
        stop()
        guard let record else { return }
        var savingError: (any Error)?
        if !isStopSaved {
            do {
                try save(record)
                isStopSaved = true
            } catch {
                savingError = error
            }
        }
        do {
            try await network.revoke(record.server, record.dueToken)
        } catch {
            // A stop that is not saved would come back as an enrollment after a relaunch.
            throw savingError ?? error
        }
        try storage.remove()
        self.record = nil
        isStopSaved = true
    }

    /// Errors after which the enrollment is not kept for a retry: the session, the account or
    /// the relay is no longer the one the user agreed to.
    private static func endsEnrollment(_ error: any Error) -> Bool {
        if error as? RelayEnrollmentError == .unexpectedRegistration { return true }
        switch error as? RelayClientError {
        case .wrongAccount, .relayDisabled, .wrongRelay, .sessionRequired: return true
        default: return false
        }
    }

    // MARK: - Order

    /// Runs `operation` after the earlier ones, unless `disable()` is called before it ends.
    private func perform<Value: Sendable>(
        _ operation: @escaping @MainActor (_ started: Int) async throws -> Value
    ) async throws -> Value {
        let started = stops
        return try await serialized { [self] in
            try checkNotStopped(since: started)
            do {
                return try await operation(started)
            } catch {
                // After a stop, the waiting `disable()` revokes.
                try checkNotStopped(since: started)
                if isRegistering || Self.endsEnrollment(error) { try? await revokeSaved() }
                throw error
            }
        }
    }

    /// One at a time, in the order of the calls. The work has its own task: a caller that is
    /// cancelled must not leave a request whose outcome nobody knows.
    private func serialized<Value: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            return try await operation()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }

    private func checkNotStopped(since started: Int) throws {
        guard started == stops else { throw RelayEnrollmentError.stopped }
    }

    // MARK: - Saved state

    private func loaded() throws -> RelayEnrollmentRecord? {
        if !isLoaded {
            if let data = try storage.read() {
                guard let saved = try? JSONDecoder().decode(RelayEnrollmentRecord.self, from: data)
                else { throw RelayEnrollmentError.unreadable }
                record = saved
            }
            isLoaded = true
        }
        if isStopRequested {
            isStopRequested = false
            stop()
        }
        return record
    }

    private func save(_ new: RelayEnrollmentRecord) throws {
        try storage.write(JSONEncoder().encode(new))
        record = new
    }

    /// Forgets the owner and the session at once, in memory even if the Keychain fails.
    private func stop() {
        isRegistering = false
        guard var stopped = record, stopped.active != nil else { return }
        stopped.active = nil
        record = stopped
        isStopSaved = (try? save(stopped)) != nil
    }

    /// 32 random bytes in base64url, as the server requires.
    private static func makeDueToken() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
#endif
