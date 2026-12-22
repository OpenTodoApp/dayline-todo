import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization

/// Asks the server who is signed in: `GET /api/v1/me`, whose `user.id` is the account's ID
/// (server-contract.md, "Teams").
protocol AccountIdentityTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func me() async throws -> MeResponse
}

extension OpenTodoClient: AccountIdentityTransport {}

/// The signed-in account's ID on the server (issue #159): ``Team/me`` and Assigned to me.
///
/// Sign-in stores it with the account and hands it to ``LiveRepository``.
/// An account signed in before the app knew about teams has none; for it the repository
/// asks the server itself (owner decision, 2026-12-10: no new sign-in): once the account
/// has synced and sync is idle without an error (at the latest after the next sync run
/// that ends without one) it calls `GET /api/v1/me` and keeps the answer's `user.id` in
/// the account's own database (`sync_meta`, key ``key``), so the next launch knows it at
/// once. A failed or empty answer is asked again after the next run.
final class AccountIdentity: Sendable {
    /// The `sync_meta` key.
    static let key = "account_user_id"

    /// Pending edits still belong to an encrypted account even without a device key.
    /// Repository writes must be able to check this metadata on platforms without CryptoKit.
    static let encryptionMarker = "requires_encrypted_sync"

    private struct State {
        var id: UserID?
        var hasReadStored = false
        var isAsking = false
        var observers: [UUID: AsyncStream<UserID?>.Continuation] = [:]
    }

    private let state: Mutex<State>

    init(_ id: UserID?) {
        state = Mutex(State(id: id))
    }

    /// The ID, `nil` while it is unknown.
    var current: UserID? { state.withLock { $0.id } }

    /// The ID right away, then once more when it becomes known, until the iterating task is
    /// cancelled.
    func changes() -> AsyncStream<UserID?> {
        let (stream, continuation) = AsyncStream.makeStream(of: UserID?.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        let current = state.withLock { state in
            state.observers[token] = continuation
            return state.id
        }
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: token) }
        }
        return stream
    }

    /// Learns the ID while it is unknown: the one kept in `store`, else, when `server` is
    /// given, the server's answer, which is then kept in `store`. Does nothing once the ID
    /// is known or while another call asks the server.
    func resolve(store: any LocalStore, server: (any AccountIdentityTransport)?) async {
        let readsStored = state.withLock { state -> Bool? in
            guard state.id == nil else { return nil }
            defer { state.hasReadStored = true }
            return !state.hasReadStored
        }
        guard let readsStored else { return }
        if readsStored,
            let data = try? await store.read({ tx in try tx.syncMetadata(Self.key) }),
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        {
            learn(UserID(text))
            return
        }
        guard let server else { return }
        let asks = state.withLock { state -> Bool in
            guard state.id == nil, !state.isAsking else { return false }
            state.isAsking = true
            return true
        }
        guard asks else { return }
        defer { state.withLock { $0.isAsking = false } }
        guard let id = try? await server.me().user?.id, !id.isEmpty else { return }
        _ = try? await store.write { tx in try tx.setSyncMetadata(Data(id.utf8), for: Self.key) }
        learn(UserID(id))
    }

    /// Resolves the ID while it is unknown, following `activity`: the stored one at once,
    /// else the server's whenever sync is idle without an error and the account has
    /// synced before (``SyncCheckpoint/lastSyncedAt``), so at the latest after the next
    /// sync run that ends without an error. Returns once the ID is known.
    static func follow(
        _ identity: AccountIdentity, activity: AsyncStream<SyncActivity>, store: any LocalStore,
        server: (any AccountIdentityTransport)?
    ) async {
        for await state in activity {
            await identity.resolve(store: store, server: nil)
            if identity.current != nil { return }
            guard !state.isSyncing, state.lastError == nil, state.lastRefusal == nil,
                (try? await store.syncCheckpoint().lastSyncedAt) != nil
            else { continue }
            await identity.resolve(store: store, server: server)
            if identity.current != nil { return }
        }
    }

    private func learn(_ id: UserID) {
        let observers: [AsyncStream<UserID?>.Continuation] = state.withLock { state in
            guard state.id == nil else { return [] }
            state.id = id
            return Array(state.observers.values)
        }
        for observer in observers { observer.yield(id) }
    }
}
