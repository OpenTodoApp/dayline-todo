#if canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoSync

/// Uses the identity and outbox of one encrypted account for both unlock and sync.
/// A change of foreground selection cannot redirect an exchange.
actor EncryptedAccountTransport: SubmissionCheckingTransport {
    enum Failure: Error, Equatable {
        case wrongAccount
        case locked
        case profileChanged
    }

    private struct StoredKey: Codable {
        let version: Int
        let user: String
        let server: URL
        let key: Data
    }

    private let owner: AccountID
    private let user: String
    private let client: OpenTodoClient
    private let outbox: EncryptedOutbox
    private let ledger: ContentKeyLedger
    /// This session's claim on the account's key: a newer session of the account, or a
    /// sign-out, expires it (``ContentKeyLedger``).
    private let lease: ContentKeyLedger.Lease
    nonisolated let recovery = BlockedEditRecovery()
    private var generation = UUID() {
        didSet {
            recovery.invalidate()
        }
    }
    var sessionID: UUID { generation }
    nonisolated let intentAccount: SharedIntentAccount
    private var checkedPlaceholders = false
    private var closed = false
    // A failed Keychain deletion must still prevent this session from resuming.
    private var explicitlyLocked = false

    init(
        account: StoredAccount, client: OpenTodoClient, credentials: any CredentialStore,
        outbox: EncryptedOutbox, ledger: ContentKeyLedger = .shared
    ) throws {
        guard account.account.server.url == client.server.baseURL,
            outbox.accountID == account.id.rawValue, outbox.server == client.server.baseURL,
            let user = account.account.userID, !user.isEmpty, !account.id.rawValue.isEmpty
        else { throw Failure.wrongAccount }
        owner = account.id
        intentAccount = SharedIntentAccount(accountID: account.id.rawValue, server: client.server.baseURL, user: user)
        self.user = user
        self.client = client
        self.outbox = outbox
        self.ledger = ledger
        lease = ledger.open(account.id, in: credentials)
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        guard !closed, generation == ticket, ledger.isCurrent(lease) else { throw Failure.locked }
    }

    /// Authorization failures on preflight say nothing about the ops. In particular
    /// they must not be interpreted by SyncEngine as rejections of pending edits.
    private func version(_ ticket: UUID) async throws -> Int {
        try check(ticket)
        let profile: MeResponse
        do {
            profile = try await client.me()
        } catch is OpenTodoRefusal {
            throw Failure.profileChanged
        }
        try check(ticket)
        return try keyVersion(of: profile)
    }

    /// The key version `profile` names, only for this account's user and while it is encrypted.
    private func keyVersion(of profile: MeResponse) throws -> Int {
        guard profile.user?.id == user else { throw Failure.wrongAccount }
        guard profile.encryptionEnabled == true, let version = profile.encryptionKeyVersion else {
            throw Failure.profileChanged
        }
        return version
    }

    func unlock(_ secret: UnlockSecret) async throws {
        let commit = try await prepareUnlock(secret, for: owner)
        try await commit()
    }

    /// The caller can drop this single-use action if its screen or account changed.
    /// No Keychain operation takes place until the current attempt accepts the result.
    func prepareUnlock(_ secret: UnlockSecret, for account: AccountID) async throws -> AccountUnlockModel.Commit {
        guard account == owner else { throw Failure.wrongAccount }
        let ticket = UUID()
        generation = ticket
        let expected = try await version(ticket)
        let record = try await client.encryptionRecord(expectedVersion: expected)
        try check(ticket)
        let key = try await record.unlock(with: secret)
        try check(ticket)
        let item = StoredKey(
            version: expected, user: user, server: client.server.baseURL, key: key.withUnsafeBytes { Data($0) })
        let value = try JSONEncoder().encode(item).base64EncodedString()
        return { try await self.commitUnlock(value, ticket: ticket) }
    }

    private func commitUnlock(_ value: String, ticket: UUID) throws {
        // No suspension between validating this attempt and the actual write.
        try check(ticket)
        generation = UUID()
        // An expired session (a newer one of the account, or a sign-out) writes nothing.
        guard try ledger.commit(StoredCredential(value: value), for: lease) else { throw Failure.locked }
        explicitlyLocked = false
    }

    /// Locks this session and removes the key, unless a newer session of the account
    /// stored it. A removal that fails keeps the key unusable for every session of the
    /// account until a later removal or a new unlock succeeds (``ContentKeyLedger``).
    func lock() throws {
        generation = UUID()
        explicitlyLocked = true
        try ledger.revoke(lease)
    }

    /// Invalidate outstanding unlocks and replies before the account is removed.
    func close() throws {
        closed = true
        try lock()
    }

    /// Check the lease before allowing even the local database to bind to this user.
    func hasSessionKey() throws -> Bool {
        guard !closed, !explicitlyLocked else { return false }
        return try ledger.read(lease) != nil
    }

    private func storedKey() throws -> StoredKey {
        guard !explicitlyLocked, let item = try ledger.read(lease),
            let data = Data(base64Encoded: item.value),
            let stored = try? JSONDecoder().decode(StoredKey.self, from: data),
            stored.key.count == 32, stored.version > 0
        else { throw Failure.locked }
        guard stored.user == user, stored.server == client.server.baseURL else { throw Failure.wrongAccount }
        return stored
    }

    /// Never reuse a previous dialog, even if a retry paused for the same reason.
    func discardBlockedEdit(_ id: UUID) async throws -> Bool {
        let ticket = generation
        try check(ticket)
        guard let offer = recovery.current, offer.id == id else { return false }
        let saved = try storedKey()
        guard saved.version == offer.version else { return false }
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(data: saved.key)))
        defer { recovery.finish(id) }
        return try await outbox.discard(offer.proposal, user: user, exchange: exchange) { [recovery, ledger, lease] in
            recovery.current?.id == id && ledger.isCurrent(lease)
        }
    }

    /// Runs a request that carries no content (``OccurrenceSession``) while the session holds
    /// the account's current key.
    ///
    /// - Parameters:
    ///   - ticket: ``sessionID`` as the caller read it before `profile`: any lock or unlock
    ///     since then expires it.
    ///   - profile: the server's answer the caller read for this request alone.
    /// - Throws: ``Failure`` before the request is sent, or in place of its answer when the
    ///   session was locked or its key changed meanwhile. The server may have applied it then.
    func whileUnlocked<Answer: Sendable>(
        session ticket: UUID, profile: MeResponse, _ request: @Sendable (OpenTodoClient) async throws -> Answer
    ) async throws -> Answer {
        try check(ticket)
        let saved = try storedKey()
        guard try keyVersion(of: profile) == saved.version else { throw Failure.profileChanged }
        let answer = try await request(client)
        try check(ticket)
        let active = try storedKey()
        guard active.version == saved.version, active.key == saved.key else { throw Failure.locked }
        return answer
    }

    /// The complete content of the group offered as `id`, checked against the outbox again.
    func reviewBlockedGroup(_ id: UUID) async throws -> BlockedGroupReview? {
        let ticket = generation
        try check(ticket)
        guard let offer = recovery.currentGroup, offer.id == id else { return nil }
        let saved = try storedKey()
        guard saved.version == offer.version else { return nil }
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(data: saved.key)))
        let content = try await outbox.reviewGroup(offer.group, user: user, exchange: exchange)
        try check(ticket)
        guard let content, recovery.currentGroup?.id == id else { return nil }
        return BlockedGroupReview(id: id, group: offer.group, content: content)
    }

    /// Like ``discardBlockedEdit(_:)``: only the group offered as `id`, once.
    func discardBlockedGroup(_ id: UUID) async throws -> Bool {
        let ticket = generation
        try check(ticket)
        guard let offer = recovery.currentGroup, offer.id == id else { return false }
        let saved = try storedKey()
        guard saved.version == offer.version else { return false }
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(data: saved.key)))
        defer { recovery.finish(id) }
        return try await outbox.discardGroup(offer.group, user: user, exchange: exchange) {
            [recovery, ledger, lease] in
            recovery.currentGroup?.id == id && ledger.isCurrent(lease)
        }
    }

    /// Offers the first changes of a refused request that can only be discarded together.
    /// Nothing about the request changes, and a failed check must not mask why it was refused.
    private func offerGroup(
        of request: SyncRequest, pausing pause: EncryptedSessionStatus.Pause, exchange: EncryptedExchange,
        observation: MembershipObservation?, attempt: UUID, version: Int, session ticket: UUID
    ) async throws {
        let group = try? await outbox.prepareGroupDiscard(
            request, user: user, exchange: exchange, observation: observation)
        try check(ticket)
        if let group { recovery.offer(group, pausing: pause, attempt: attempt, version: version) }
    }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        try await exchange(request, observation: nil, session: generation)
    }

    func exchange(_ request: SyncRequest, observation: MembershipObservation?, session ticket: UUID) async throws
        -> SyncResponse
    {
        try await exchange(request, observation: observation, session: ticket, profile: nil)
    }

    func exchange(
        _ request: SyncRequest, observation: MembershipObservation?, session: UUID,
        submission: SyncSubmission?
    ) async throws -> SyncResponse {
        try await exchange(
            request, observation: observation, session: session, profile: nil, submission: submission)
    }

    /// - Parameter profile: The server's answer the caller read for this request alone, after it
    ///   took `ticket`: any lock or unlock since then expires the ticket. It is checked here like
    ///   an own read and never kept. Without one the transport reads the profile itself.
    func exchange(
        _ request: SyncRequest, observation: MembershipObservation?, session ticket: UUID, profile: MeResponse?,
        submission: SyncSubmission? = nil
    ) async throws -> SyncResponse {
        try check(ticket)
        let attempt = recovery.invalidate()
        let saved = try storedKey()
        let reported = if let profile { try keyVersion(of: profile) } else { try await version(ticket) }
        guard reported == saved.version else { throw Failure.profileChanged }
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(data: saved.key)))
        if !checkedPlaceholders {
            try await outbox.openPlaceholders(user: user, exchange: exchange)
            try check(ticket)
            checkedPlaceholders = true
        }
        let authorization = try await outbox.authorizeShared(request, user: user, observation: observation)
        try check(ticket)
        guard authorization.isAuthorized else {
            // Both a revoked approval and a shared edit predating approvals require
            // fresh memberships for local review. A pull can also reveal lost access.
            // It never supplies the missing consent, even for an editor.
            let needsReviewPull =
                observation == nil
                && !authorization.refused.isDisjoint(with: [.projectRevoked, .intentMissing])
            if needsReviewPull || authorization.refused == [.membershipsStale]
                || authorization.resolution.blocked == [.membershipsUnknown]
            {
                throw SyncPreflightError.refreshMemberships
            }
            // A reminder or preference queued before encryption is not a sharing
            // problem. Leave the entire request in place, including unrelated edits.
            if authorization.resolution.blocked == [.unsupportedEntity],
                authorization.refused.isSubset(of: [.scopeUnresolved])
            {
                try await offerGroup(
                    of: request, pausing: .unsupportedWrite, exchange: exchange, observation: observation,
                    attempt: attempt, version: saved.version, session: ticket)
                throw EncryptedExchange.Failure.unsupportedWrite
            }
            // A local recovery option must never make this request eligible for upload.
            if let observation, authorization.refused == [.projectRevoked],
                authorization.resolution.isResolved
            {
                if let proposal = try? await outbox.prepareRevokedDiscard(
                    request, user: user, observation: observation)
                {
                    try check(ticket)
                    recovery.offer(proposal, attempt: attempt, version: saved.version)
                }
            }
            if recovery.current == nil {
                try await offerGroup(
                    of: request, pausing: .unconfirmedScope, exchange: exchange, observation: observation,
                    attempt: attempt, version: saved.version, session: ticket)
            }
            throw EncryptedExchange.Failure.unresolvedScope
        }
        let current = try storedKey()
        guard current.version == saved.version, current.key == saved.key else { throw Failure.profileChanged }
        let encrypted: SyncRequest
        do {
            encrypted = try exchange.sending(request, scope: authorization.exchangeScope(for:))
        } catch EncryptedExchange.Failure.valueTooLarge {
            try check(ticket)
            let replaced: Bool
            do {
                replaced = try await outbox.retireOversizedText(
                    request, user: user, exchange: exchange, observation: observation)
            } catch EncryptedExchange.Failure.valueTooLarge {
                // The later edit of the same field is too large as well.
                replaced = false
            }
            try check(ticket)
            if replaced { throw SyncPreflightError.supersededOversizedText }
            // A failed review preflight must not mask the original sync error.
            if let proposal = try? await outbox.prepareDiscard(request, user: user, exchange: exchange) {
                try check(ticket)
                recovery.offer(proposal, attempt: attempt, version: current.version)
            } else {
                try await offerGroup(
                    of: request, pausing: .valueTooLarge, exchange: exchange, observation: observation,
                    attempt: attempt, version: current.version, session: ticket)
            }
            throw EncryptedExchange.Failure.valueTooLarge
        } catch let failure as EncryptedExchange.Failure
            where failure == .unsupportedWrite || failure == .invalidContent
        {
            try await offerGroup(
                of: request, pausing: failure == .invalidContent ? .invalidContent : .unsupportedWrite,
                exchange: exchange, observation: observation, attempt: attempt, version: current.version,
                session: ticket)
            throw failure
        }
        try check(ticket)
        // The planner estimates growth. Check the complete envelope too, without
        // splitting the batch behind the engine's back or acknowledging a prefix.
        let response = try await client.sync(encrypted) { bytes in
            guard bytes <= SyncEngineConfiguration.defaultBytesPerRequest else {
                throw SyncPreflightError.bodyTooLarge
            }
            if let submission {
                try await submission.submit()
                do {
                    try await self.check(ticket)
                } catch {
                    submission.stoppedBeforeSending()
                    throw error
                }
            }
        }
        try check(ticket)
        let active = try storedKey()
        guard active.version == saved.version, active.key == current.key else { throw Failure.locked }
        return try exchange.receiving(response)
    }
}
#endif
