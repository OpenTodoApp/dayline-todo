import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Links to other apps (issue #120, docs/app-links.md): which schemes the account allows, and
/// which of them open without asking on this device.
extension LiveRepository {
    /// Read (``AppLinksPreference``) now, after every change of the outbox, after every change
    /// of the sync engine's activity and after every choice made on this device. Nothing is
    /// allowed when it cannot be read.
    public nonisolated func appLinks() -> AsyncStream<AppLinkSettings> {
        observeSyncedValue(default: AppLinkSettings.none, also: appLinkChoices.stream()) { store in
            try await store.read { tx in try AppLinksPreference.settings(in: tx) }
        }
    }

    public nonisolated func currentAppLinks() async throws -> AppLinkSettings {
        try await store.read { tx in try AppLinksPreference.settings(in: tx) }
    }

    /// Changes the list as it is at that moment, in one transaction with this device's choice
    /// about the entry: an entry removed here can never stay trusted. The list itself is
    /// written like every preference (``writePreference(_:)``).
    ///
    /// - Throws: ``StructureError/notAllowed`` on an account whose list cannot be written here,
    ///   and ``AppLinkEntryProblem/full`` for one entry too many. Nothing has changed then.
    public func changeAppLinks(_ change: AppLinkChange) async throws {
        let now = clock.now()
        let listChanged = try await store.write { tx in
            let current = try AppLinksPreference.settings(in: tx)
            switch change {
            case .allow, .remove:
                guard current.isEditable else { throw StructureError.notAllowed }
            case .stopAsking, .askAgain, .forgetRemoved:
                break
            }
            let next = current.applying(change)
            if case let .allow(entry) = change, !next.entries.contains(entry) { throw AppLinkEntryProblem.full }
            if next.trusted != current.trusted {
                try tx.setSyncMetadata(next.trustedValue.map { Data($0.utf8) }, for: AppLinksPreference.trustedKey)
            }
            guard next.entries != current.entries else { return false }
            try SyncedUserPreference.queue(AppLinksPreference.op(next), now: now, in: tx)
            return true
        }
        appLinkChoices.signal()
        if listChanged { await syncEngine.trigger(.localChange) }
    }
}

/// The account's `user_prefs.app_link_schemes` and this device's choices about its entries, as
/// ``LiveRepository`` reads and writes them.
///
/// The server keeps the list as one string field that holds a JSON array, `""` when it is
/// empty, and refuses any other type (upstream internal/sync/ops.go v1.15.0). The list is
/// account data and syncs, last writer wins. Whether a link opens without asking is a choice
/// for one device: it stays in the account's local database, is never sent, and is deleted
/// with it on sign-out.
enum AppLinksPreference {
    /// The register's field name.
    static let field = "app_link_schemes"
    /// The `sync_meta` key of this device's choices.
    static let trustedKey = "app_links_trusted"

    static func settings(in tx: any LocalStoreTransaction) throws -> AppLinkSettings {
        let choices = try tx.syncMetadata(trustedKey).map { String(decoding: $0, as: UTF8.self) }
        // Asks the guard about the change this account would make, so the list can be edited
        // exactly where the change can also be sent.
        let canWrite = try EncryptedWriteGuard.refusal(of: [op(AppLinkSettings.none)], in: tx) == nil
        return AppLinkSettings(
            stored: try SyncedUserPreference.value(of: field, in: tx),
            trusted: AppLinkSettings.trusted(stored: choices), isEditable: canWrite)
    }

    /// The op that writes the list.
    static func op(_ settings: AppLinkSettings) throws -> LocalOp {
        try SyncedUserPreference.op(field, settings.storedValue)
    }
}
