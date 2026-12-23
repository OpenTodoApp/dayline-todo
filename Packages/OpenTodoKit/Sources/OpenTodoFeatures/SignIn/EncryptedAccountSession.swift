#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync
import Synchronization

#if DEBUG
/// The Debug opt-in for encrypted account sessions (issue #81). Off unless the app is
/// launched with ``argument``, for example from the Xcode scheme. Nothing stores it, and
/// Release builds select the sealed repository from the verified account instead.
public enum EncryptedSessionOptIn {
    /// The launch argument that opens the signed-in account through an encrypted session.
    public static let argument = "--encrypted-account-sessions"

    /// Select a single stopped Debug store by its local account and file fingerprint.
    /// Neither a global switch nor the ordinary encrypted-session opt-in may convert it.
    static func legacyDigest(arguments: [String], for id: AccountID) throws -> String? {
        let prefix = "--seal-legacy-test-database="
        let flags = arguments.filter { $0.hasPrefix(prefix) }
        guard let flag = flags.first else { return nil }
        let parts = flag.dropFirst(prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard isRequested(arguments: arguments), flags.count == 1, parts.count == 2, !parts[0].isEmpty,
            parts[1].utf8.count == 64, parts[1].allSatisfy({ "0123456789abcdef".contains($0) })
        else { throw AccountStorageError.registry }
        return parts[0] == id.rawValue ? String(parts[1]) : nil
    }

    /// Whether `arguments` (the process's launch arguments) ask for encrypted sessions.
    public static func isRequested(arguments: [String]) -> Bool { arguments.contains(argument) }
}

#endif

/// The sync transport of an encrypted account: one per open
/// account, bound to that account, its server and its own database for the session's
/// whole lifetime, and never to the foreground selection.
///
/// Every exchange first reads the account's profile (`GET /api/v1/me`), once and for itself
/// alone, and fails closed:
/// - **Unknown profile** (no answer, no user): nothing is sent and the pending changes and
///   the cursor stay as they are.
/// - **Another user** than the stored account's: blocked until the account opens again.
/// - **Encrypted** (``EncryptedSessionStatus/locked``): no content is written, sent or pulled
///   before this device holds a key for the account. Then the database is bound to the
///   verified user, unless it records another one (blocked, never overwritten), and the
///   exchange goes through the session's single ``EncryptedAccountTransport``, which
///   checks key version, account, server, cursor and every planned change again, on the
///   profile this exchange just read.
/// - **Not encrypted** (``EncryptedSessionStatus/ordinary``): the exchange goes to the
///   server as before, unless this session or a stored key knew the account as encrypted:
///   then it is blocked, and nothing ever falls back to plaintext.
///
/// Completing or skipping an occurrence and reading a series' dates (``OccurrenceSession``)
/// are no exchange and carry no content, but pass the same checks on a profile read for that
/// request alone. They never change what an exchange may do: only an exchange opens the
/// account's first encrypted session, and only an exchange reports it as unlocked.
///
/// Errors never name the pending changes: what this transport throws reaches
/// ``SyncEngine`` as credentials that are unavailable, which keeps every change pending.
/// Only a rejected token is passed on as such (`AppError.unauthorized`), so the account
/// asks for a sign-in as an ordinary session would.
actor EncryptedSessionTransport: SubmissionCheckingTransport, OccurrenceSession {
    enum Failure: Error, Equatable {
        /// The profile could not be checked. Nothing was sent; the next run asks again.
        case unverified
        /// Nothing syncs until the account opens again.
        case blocked(EncryptedSessionStatus.Block)
    }

    nonisolated let owner: AccountID
    nonisolated let intentAccount: SharedIntentAccount
    private let ordinarySession = UUID()
    var sessionID: UUID {
        get async { await unlocking?.sessionID ?? ordinarySession }
    }
    /// The one transport that unlocks and exchanges for this session; `nil` for an account
    /// stored without its server user ID, which can sync only while it is not encrypted.
    nonisolated let unlocking: EncryptedAccountTransport?
    private let user: String?
    private let client: OpenTodoClient
    private let credentials: any CredentialStore
    private let database: AccountBoundDatabase
    private nonisolated let channel = StatusChannel()
    private var block: EncryptedSessionStatus.Block?
    /// Set once the profile or a stored key showed the account as encrypted.
    private var knownEncrypted = false
    private let encryptedLogin: Bool

    init(
        account: StoredAccount, client: OpenTodoClient, credentials: any CredentialStore,
        database: AccountBoundDatabase
    ) throws {
        guard !account.id.rawValue.isEmpty, account.account.server.url == client.server.baseURL,
            database.outbox.accountID == account.id.rawValue, database.outbox.server == client.server.baseURL
        else { throw Failure.blocked(.wrongAccount) }
        let user = account.account.userID.flatMap { $0.isEmpty ? nil : $0 }
        owner = account.id
        intentAccount = SharedIntentAccount(
            accountID: account.id.rawValue, server: client.server.baseURL, user: user ?? "")
        self.user = user
        self.client = client
        self.credentials = credentials
        self.database = database
        // A stored encrypted login never takes the ordinary path, even on its first
        // exchange if the server now reports a disabled or missing encryption flag.
        encryptedLogin = account.account.encryptionEnabled == true
        unlocking = try user.map { _ in
            try EncryptedAccountTransport(
                account: account, client: client, credentials: credentials, outbox: database.outbox)
        }
    }

    /// The current status first, then every change, until the iterating task is cancelled.
    nonisolated func statuses() -> AsyncStream<EncryptedSessionStatus> { channel.stream() }

    nonisolated var currentStatus: EncryptedSessionStatus { channel.current }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        try await exchange(request, observation: nil, session: sessionID)
    }

    func exchange(_ request: SyncRequest, observation: MembershipObservation?, session: UUID) async throws
        -> SyncResponse
    {
        try await exchange(request, observation: observation, session: session, submission: nil)
    }

    func exchange(
        _ request: SyncRequest, observation: MembershipObservation?, session: UUID,
        submission: SyncSubmission?
    ) async throws -> SyncResponse {
        try ensureOpen()
        let profile = try await verifiedProfile()
        try ensureOpen()
        guard profile.encryptionEnabled == true else {
            if submission?.guardedDeletion == true { try stop(.encryptionChanged) }
            if encryptedLogin { try stop(.encryptionChanged) }
            guard profile.encryptionEnabled == false || knownEncrypted else { throw Failure.unverified }
            try await submission?.submit()
            return try await ordinaryExchange(request)
        }
        if !knownEncrypted {
            try await database.requireEncryption()
            knownEncrypted = true
            try ensureOpen()
        }
        return try await encryptedExchange(
            request, profile: profile, observation: observation, session: session, submission: submission)
    }

    func whileOpen<Answer: Sendable>(
        minimumServer: ServerVersion?, _ request: @Sendable (OpenTodoClient) async throws -> Answer
    ) async throws -> Answer {
        // Before the profile is read: a lock or unlock from here on expires it.
        let session = await sessionID
        try ensureOpen()
        let profile = try await verifiedProfile()
        try ensureOpen()
        guard profile.encryptionEnabled == true else {
            if encryptedLogin { try stop(.encryptionChanged) }
            guard profile.encryptionEnabled == false || knownEncrypted else { throw Failure.unverified }
            try await ensureOrdinary()
            let answer = try await request(client)
            try ensureOpen()
            return answer
        }
        if !knownEncrypted {
            // The caller checked the series by what the store said about the account. When
            // that was not "encrypted" yet, those checks do not count: nothing is sent, and
            // the next exchange turns the account into an encrypted one here.
            let expected = try await database.requiresEncryption()
            try ensureOpen()
            guard expected else { throw Failure.unverified }
        }
        let unlocking = try await unlockedTransport(for: profile)
        if let minimumServer { try await requireServer(minimumServer) }
        do {
            let answer = try await unlocking.whileUnlocked(session: session, profile: profile, request)
            try ensureOpen()
            return answer
        } catch EncryptedAccountTransport.Failure.wrongAccount {
            try stop(.wrongAccount)
        }
    }

    /// A key was saved through ``unlocking``: the next exchange decides again.
    func unlockSaved() {
        guard block == nil, channel.current == .locked else { return }
        channel.publish(.verifying)
    }

    /// Ends the session at sign-out or when another account replaces it: no exchange or
    /// unlock of this session succeeds any more, and the key is removed, unless a newer
    /// session of the account stored it. A removal that fails still leaves the transport
    /// locked, and the account's next session too until a removal or a new unlock succeeds
    /// (``ContentKeyLedger``); the sign-out removes the account's credentials again, now and
    /// at the next launch.
    func close() async {
        unlocking?.recovery.invalidate()
        block = .closed
        channel.publish(.blocked(.closed))
        try? await unlocking?.close()
    }

    // MARK: Private

    private func ensureOpen() throws {
        try Task.checkCancellation()
        if let block { throw Failure.blocked(block) }
    }

    private func stop(_ reason: EncryptedSessionStatus.Block) throws -> Never {
        unlocking?.recovery.invalidate()
        let reason = block ?? reason
        block = reason
        channel.publish(.blocked(reason))
        throw Failure.blocked(reason)
    }

    private func verifiedProfile() async throws -> MeResponse {
        let profile: MeResponse
        do {
            profile = try await client.me()
        } catch let refusal as OpenTodoRefusal {
            // SyncEngine marks a refused exchange's changes failed for good: a refusal of the
            // profile is no verdict on them. A rejected token still asks for a sign-in.
            if refusal.isScopeProblem { throw AppError.insufficientScope }
            if refusal.statusCode == 401 { throw AppError.unauthorized }
            throw Failure.unverified
        }
        guard let id = profile.user?.id, !id.isEmpty else { throw Failure.unverified }
        if let user, id != user { try stop(.wrongAccount) }
        return profile
    }

    /// Read for every request that asks for it: a server can be replaced while the session is
    /// open.
    private func requireServer(_ minimum: ServerVersion) async throws {
        let reported: String?
        do {
            reported = try await client.health(authenticated: true).version
        } catch is OpenTodoRefusal {
            // A refusal of the health route is none of the request that waits for it.
            throw Failure.unverified
        }
        try ensureOpen()
        guard let version = reported.flatMap({ ServerVersion(parsing: $0) }), version >= minimum else {
            throw AppError.contract(serverVersion: reported, minimumVersion: minimum.description)
        }
    }

    /// Once this session or this device knew the account as encrypted, it never goes on as an
    /// ordinary one.
    private func ensureOrdinary() async throws {
        if !knownEncrypted, try credentials.credential(.contentKey, for: owner) != nil { knownEncrypted = true }
        if !knownEncrypted, try await database.requiresEncryption() { knownEncrypted = true }
        try ensureOpen()
        if knownEncrypted { try stop(.encryptionChanged) }
    }

    private func ordinaryExchange(_ request: SyncRequest) async throws -> SyncResponse {
        try await ensureOrdinary()
        channel.publish(.ordinary)
        let response = try await client.sync(request)
        try ensureOpen()
        return response
    }

    /// The transport of an encrypted account, once this device holds a key and the database
    /// is bound to the verified user.
    private func unlockedTransport(for profile: MeResponse) async throws -> EncryptedAccountTransport {
        guard let user, let unlocking else { try stop(.unknownUser) }
        // An enabled flag without a key version leaves nothing to check a key against.
        guard profile.encryptionKeyVersion != nil else { throw Failure.unverified }
        // Nothing is written, sent or pulled before this device holds a key for the account.
        let hasKey = try await unlocking.hasSessionKey()
        try ensureOpen()
        guard hasKey else {
            unlocking.recovery.invalidate()
            channel.publish(.locked)
            throw EncryptedAccountTransport.Failure.locked
        }
        switch try await database.bind(user: user) {
        case .bound: break
        case .conflict: try stop(.identityConflict)
        }
        try ensureOpen()
        return unlocking
    }

    private func encryptedExchange(
        _ request: SyncRequest, profile: MeResponse, observation: MembershipObservation?, session: UUID,
        submission: SyncSubmission?
    ) async throws -> SyncResponse {
        let unlocking = try await unlockedTransport(for: profile)
        do {
            let response = try await unlocking.exchange(
                request, observation: observation, session: session, profile: profile, submission: submission)
            try ensureOpen()
            channel.publish(.unlocked)
            return response
        } catch let failure as EncryptedAccountTransport.Failure {
            switch failure {
            case .wrongAccount:
                try stop(.wrongAccount)
            case .locked, .profileChanged:
                // No usable key (removed, locked, or one for another key version): a new
                // unlock reads the current key record.
                if block == nil { channel.publish(.locked) }
                throw failure
            }
        } catch let failure as EncryptedExchange.Failure {
            // A rejected upload or an unreadable reply leaves the batch pending.
            let reason: EncryptedSessionStatus.Pause =
                switch failure {
                case .unresolvedScope: .unconfirmedScope
                case .unsupportedWrite: .unsupportedWrite
                case .invalidContent: .invalidContent
                case .invalidResponse: .invalidResponse
                case .valueTooLarge: .valueTooLarge
                }
            if block == nil { channel.publish(.transferPaused(reason)) }
            throw failure
        }
    }
}

/// The latest status and its listeners.
private final class StatusChannel: Sendable {
    private struct State {
        var current: EncryptedSessionStatus = .verifying
        var observers: [UUID: AsyncStream<EncryptedSessionStatus>.Continuation] = [:]
    }

    private let state = Mutex(State())

    var current: EncryptedSessionStatus { state.withLock { $0.current } }

    /// Closed is final: nothing replaces it.
    func publish(_ status: EncryptedSessionStatus) {
        state.withLock { state in
            // A retry can invalidate a pending review even when the pause reason is unchanged.
            var isPaused = false
            if case .transferPaused = status { isPaused = true }
            guard state.current != .blocked(.closed), state.current != status || isPaused else { return }
            state.current = status
            for observer in state.observers.values { observer.yield(status) }
        }
    }

    func stream() -> AsyncStream<EncryptedSessionStatus> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: EncryptedSessionStatus.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        state.withLock { state in
            state.observers[token] = continuation
            continuation.yield(state.current)
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: token) }
        }
        return stream
    }
}

extension OpenedRepository {
    /// Opens the account's own database with an ``EncryptedSessionTransport`` (issue #81,
    /// ``EncryptedSessionOptIn``). The repository sends no content outside that transport, and
    /// acts on repeating tasks only through it
    /// (``LiveRepository/openAccountBound(databaseAt:legacySHA256:loadKey:saveKey:accountID:client:userID:confirmDisclosure:transport:)``),
    /// and closing the session ends the transport and removes its key.
    static func encrypted(
        databaseAt url: URL, account: StoredAccount, client: OpenTodoClient, credentials: any CredentialStore,
        prompt: SharedDisclosurePrompt, arguments: [String] = []
    ) throws -> OpenedRepository {
        guard !account.id.rawValue.isEmpty, account.account.server.url == client.server.baseURL else {
            throw EncryptedSessionTransport.Failure.blocked(.wrongAccount)
        }
        var made: EncryptedSessionTransport?
        #if DEBUG
        let digest = try EncryptedSessionOptIn.legacyDigest(arguments: arguments, for: account.id)
        let upgrading =
            account.account.encryptionEnabled == true
            && !EncryptedSessionOptIn.isRequested(arguments: arguments)
        #else
        let digest: String? = nil
        let upgrading = account.account.encryptionEnabled == true
        #endif
        if digest != nil || upgrading {
            guard url.lastPathComponent == "store.sqlite",
                url.deletingLastPathComponent().lastPathComponent == account.id.rawValue,
                let user = account.account.userID, UserID(user).isWellFormed
            else { throw AccountStorageError.registry }
        }
        let repository = try LiveRepository.openAccountBound(
            databaseAt: url, legacySHA256: digest, upgradeAccount: upgrading,
            loadKey: {
                guard let item = try credentials.credential(.databaseKey, for: account.id) else { return nil }
                guard let data = Data(base64Encoded: item.value) else { throw CredentialStoreError.unreadable }
                return data
            },
            saveKey: { bytes in
                try credentials.setCredential(
                    StoredCredential(value: bytes.base64EncodedString()), .databaseKey, for: account.id)
            },
            accountID: account.id.rawValue, client: client,
            userID: account.account.userID.flatMap { $0.isEmpty ? nil : UserID($0) },
            confirmDisclosure: prompt,
            transport: { database in
                let gate = try EncryptedSessionTransport(
                    account: account, client: client, credentials: credentials, database: database)
                made = gate
                return gate
            })
        guard let made else { throw EncryptedSessionTransport.Failure.blocked(.wrongAccount) }
        var opened = encrypted(repository, gate: made, client: client)
        opened.disclosurePrompt = prompt
        return opened
    }

    /// The session around a repository whose exchanges go through `gate`.
    static func encrypted(
        _ repository: LiveRepository, gate: EncryptedSessionTransport, client: OpenTodoClient
    ) -> OpenedRepository {
        var opened = OpenedRepository(
            repository: repository, sync: .live(repository), live: .live(client: client, engine: repository.syncEngine),
            userID: { repository.userID?.rawValue }, close: { await gate.close() })
        opened.encryptedSession = gate
        return opened
    }
}

extension LiveAccounts {
    /// ``openInBackground(databaseAt:client:userID:)`` for an encrypted session.
    static func openEncryptedInBackground(
        databaseAt url: URL, account: StoredAccount, client: OpenTodoClient, credentials: any CredentialStore
    ) async throws -> OpenedRepository {
        let prompt = await SharedDisclosurePrompt()
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        try AccountLaunchSteps.openingDatabase {
                            try OpenedRepository.encrypted(
                                databaseAt: url, account: account, client: client, credentials: credentials,
                                prompt: prompt, arguments: ProcessInfo.processInfo.arguments)
                        }
                    })
            }
        }
    }
}
#endif
