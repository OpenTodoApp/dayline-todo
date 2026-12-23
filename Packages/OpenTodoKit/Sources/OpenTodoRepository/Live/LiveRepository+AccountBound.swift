#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What a sync transport bound to one account may use of that account's own database
/// (issue #81, the integration of encrypted accounts). Only
/// ``LiveRepository/accountBound(store:accountID:client:userID:avatarFolder:options:transport:)``
/// makes one, on the store the repository opens, so its outbox and its binding can never
/// name another database.
package struct AccountBoundDatabase: Sendable {
    /// What ``bind(user:)`` found.
    package enum Binding: Equatable, Sendable {
        /// The store records the given server user, from before or written now.
        case bound
        /// The store records another server user. Nothing was written.
        case conflict
    }

    /// The account's outbox on this database, for ``EncryptedOutbox/resolve(_:user:)``.
    package let outbox: EncryptedOutbox
    private let store: any LocalStore

    init(outbox: EncryptedOutbox, store: any LocalStore) {
        self.outbox = outbox
        self.store = store
    }

    static let encryptionMarker = AccountIdentity.encryptionMarker

    package func requireEncryption() async throws {
        try await store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: Self.encryptionMarker)
        }
    }

    package func requiresEncryption() async throws -> Bool {
        try await store.read { tx in try tx.syncMetadata(Self.encryptionMarker) != nil }
    }

    /// Records `user` as the store's server user (`sync_meta` under ``AccountIdentity/key``,
    /// the value the encrypted outbox checks) when none is recorded. Never replaces another
    /// user's ID: a store that names someone else stays as it is and the caller must stop.
    /// An empty `user` is a conflict.
    package func bind(user: String) async throws -> Binding {
        guard !user.isEmpty else { return .conflict }
        if let recorded = try await store.read({ tx in try Self.recordedUser(tx) }) {
            return recorded == user ? .bound : .conflict
        }
        return try await store.write { tx -> Binding in
            // Another writer (``AccountIdentity``) may have recorded one since the read.
            if let recorded = try Self.recordedUser(tx) { return recorded == user ? .bound : .conflict }
            try tx.setSyncMetadata(Data(user.utf8), for: AccountIdentity.key)
            return .bound
        }
    }

    /// The recorded server user; `nil` when none, or an empty or unreadable value, is recorded.
    package func recordedUser() async throws -> String? {
        try await store.read { tx in try Self.recordedUser(tx) }
    }

    private static func recordedUser(_ tx: any LocalStoreTransaction) throws -> String? {
        guard let data = try tx.syncMetadata(AccountIdentity.key),
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { return nil }
        return text
    }
}

extension LiveRepository {
    #if canImport(Darwin)
    /// Opens the account's sealed local database like ``open(databaseAt:client:clock:calendar:calendars:options:dayChanges:userID:)``,
    /// but every exchange goes through the transport `makeTransport` builds on this database
    /// (issue #81), and nothing else sends the account's content to the
    /// server: no Quick Add parsing and no place search. Occurrence actions carry none and
    /// go through the same transport when it is an ``OccurrenceSession``. The server's
    /// version, the account (`GET /api/v1/me`) and profile pictures still use `client`.
    package static func openAccountBound(
        databaseAt fileURL: URL, legacySHA256: String? = nil, upgradeAccount: Bool = false,
        loadKey: () throws -> Data?, saveKey: (Data) throws -> Void,
        accountID: String,
        client: OpenTodoClient,
        userID: UserID? = nil,
        confirmDisclosure: (any SharedDisclosureConfirming)? = nil,
        transport makeTransport: (AccountBoundDatabase) throws -> any SyncTransport
    ) throws -> LiveRepository {
        let repository = try accountBound(
            store: try SQLiteLocalStore.sealed(
                at: fileURL, accountID: accountID, server: client.server.baseURL,
                legacySHA256: legacySHA256, expectedUser: userID?.rawValue, upgradeAccount: upgradeAccount,
                loadKey: loadKey, saveKey: saveKey),
            accountID: accountID, client: client, userID: userID,
            avatarFolder: nil, confirmDisclosure: confirmDisclosure,
            transport: makeTransport)
        // Pictures an ordinary session cached before the account was encrypted. This session
        // keeps its own in memory and never reads them. Only a cache: one that cannot be
        // deleted goes at sign-out.
        try? FileManager.default.removeItem(at: avatarFolder(forDatabaseAt: fileURL))
        return repository
    }

    #endif

    /// A repository for a store that is
    /// already open (tests use an in-memory one).
    package static func accountBound(
        store: any LocalStore,
        accountID: String,
        client: OpenTodoClient,
        userID: UserID? = nil,
        avatarFolder: URL? = nil,
        options: Options = Options(),
        clock: LiveRepositoryClock = .system,
        confirmDisclosure: (any SharedDisclosureConfirming)? = nil,
        transport makeTransport: (AccountBoundDatabase) throws -> any SyncTransport
    ) throws -> LiveRepository {
        let database = AccountBoundDatabase(
            outbox: EncryptedOutbox(accountID: accountID, server: client.server.baseURL, store: store), store: store)
        let transport = try makeTransport(database)
        let wasDiscarded: @Sendable (CommandID) -> Bool = database.outbox.wasDiscarded
        return LiveRepository(
            store: store, transport: transport, versionCheck: client, clock: clock, options: options,
            dayChanges: nil,
            occurrences: (transport as? any OccurrenceSession).map { SessionOccurrences(session: $0) },
            placeSearch: nil, quickAddParse: nil, identity: client, userID: userID,
            avatars: client, avatarFolder: avatarFolder,
            disclosureGate: disclosureGate(confirmDisclosure, transport: transport, accountID: accountID),
            wasDiscarded: wasDiscarded)
    }

    /// The gate for `presenter`, bound to the account `transport` proved (issue #81). Without a
    /// membership-aware transport there is no proven account, and moves into shared projects
    /// stay unrecorded: the encrypted outbox keeps them blocked.
    static func disclosureGate(
        _ presenter: (any SharedDisclosureConfirming)?, transport: any SyncTransport, accountID: String
    ) -> SharedDisclosureGate? {
        guard let presenter, let aware = transport as? any MembershipAwareTransport else { return nil }
        let account = aware.intentAccount
        guard account.accountID == accountID, !account.user.isEmpty else { return nil }
        return SharedDisclosureGate(
            accountID: account.accountID, server: account.server, user: account.user, presenter: presenter,
            sessionID: { await aware.sessionID })
    }
}
#endif
