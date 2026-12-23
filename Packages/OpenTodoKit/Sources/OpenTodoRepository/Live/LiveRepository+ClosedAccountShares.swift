import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// The database of an account that is not open, to store a share saved to its Inbox (issue
    /// #60). It has no API client and no credentials, and its sync engine reaches no server: what is
    /// stored waits in the account's outbox, like any change made offline, until the account is
    /// open again.
    ///
    /// Check the file with ``cachedList(at:user:query:now:calendar:)`` first. That refuses a
    /// missing file, another schema version, another user and an encrypted account, so nothing is
    /// created or migrated here. Close it with ``closeForUpgrade()`` when the shares are stored.
    ///
    /// - Parameter user: the account's verified ID on its server, which the file has to record.
    package static func openForShares(databaseAt fileURL: URL, user: String) throws -> LiveRepository {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { throw DatabaseUnavailable(.openFailed) }
        let store = try openStore(at: fileURL)
        do {
            try store.bindOrdinaryUser(user)
        } catch {
            try? store.closeForUpgrade()
            throw error
        }
        return LiveRepository(
            store: store, transport: NoServer(), clock: .system, options: Options(autoSync: false), dayChanges: .never,
            userID: UserID(user))
    }
}

/// Every exchange fails as it does without a network.
private struct NoServer: SyncTransport {
    func exchange(_ request: SyncRequest) async throws -> SyncResponse { throw AppError.offline }
}
