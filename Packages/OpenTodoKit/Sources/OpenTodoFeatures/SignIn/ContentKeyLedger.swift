import Foundation
import OpenTodoCredentials
import Synchronization

/// Who may use, write and remove an account's content key in this process (issue #81).
///
/// The key lives in one credential slot per account (``CredentialKind/contentKey``), but
/// a sign-out, an account switch or a reopen can leave an older session of the same
/// account running next to a newer one. Every ``EncryptedAccountTransport`` therefore
/// opens a ``Lease`` here, and all its key access goes through it, serialized per slot:
///
/// - **Newest session only.** Opening a lease supersedes every earlier lease of the slot,
///   and ``retire(_:in:)`` (sign-out) supersedes all of them. A superseded lease reads no
///   key and writes none: a late unlock or exchange of an expired session fails closed.
/// - **Removal fails closed.** ``revoke(_:)`` first overwrites a stored key with a
///   ``tombstone`` and then deletes the item. Until a deletion succeeds the slot stays
///   revoked: no lease reads it, and the next read tries the deletion again. Should only the
///   deletion fail or be cut short, the tombstone keeps the next launch locked as well, and
///   only a new unlock replaces it.
/// - **A newer key is never removed.** A lease whose slot holds a key written by a newer
///   lease leaves it alone; the expired session still locks itself.
///
/// Slots are told apart by credential store instance and account, so separate stores
/// (tests, the ordinary and the Debug Keychain service) never share one.
final class ContentKeyLedger: Sendable {
    /// The ledger of the app process.
    static let shared = ContentKeyLedger()

    /// Stored instead of a key that must stop working. It never decodes as one.
    static let tombstone = StoredCredential(value: "revoked")

    /// One session's claim on an account's key slot.
    /// Unchecked only for `owner`, which is compared by identity and never used.
    struct Lease: @unchecked Sendable {
        fileprivate let slot: Slot
        fileprivate let epoch: Int
        fileprivate let store: any CredentialStore
        /// The object `slot` names, kept so a store passed by value keeps one identity.
        fileprivate let owner: AnyObject
        let account: AccountID
    }

    fileprivate struct Slot: Hashable, Sendable {
        let store: ObjectIdentifier
        let account: AccountID
    }

    /// A store compared by identity only, never used.
    private struct WeakOwner: @unchecked Sendable {
        weak var object: AnyObject?
    }

    private struct Entry {
        /// The store this entry belongs to; a new store at the same address starts afresh.
        var owner: WeakOwner
        /// The newest lease; every lower epoch is superseded.
        var latest = 0
        /// The lease whose unlock wrote the stored key, when this process wrote it.
        var writer: Int?
        /// A removal failed or was interrupted: the stored item must not be used.
        var revoked = false
    }

    private let entries = Mutex<[Slot: Entry]>([:])

    init() {}

    /// A new lease on `account`'s key in `store`; earlier leases on it expire.
    func open(_ account: AccountID, in store: any CredentialStore) -> Lease {
        let owner = store as AnyObject
        let slot = Slot(store: ObjectIdentifier(owner), account: account)
        let weakOwner = WeakOwner(object: owner)
        let epoch = entries.withLock { entries in
            var entry = Self.entry(slot, owner: weakOwner, in: entries)
            entry.latest += 1
            entries[slot] = entry
            return entry.latest
        }
        return Lease(slot: slot, epoch: epoch, store: store, owner: owner, account: account)
    }

    /// Expires every lease on `account`'s key in `store` (sign-out), without touching the
    /// stored item: the caller deletes the account's credentials.
    func retire(_ account: AccountID, in store: any CredentialStore) {
        let owner = store as AnyObject
        let slot = Slot(store: ObjectIdentifier(owner), account: account)
        entries.withLock { entries in
            guard var entry = entries[slot], entry.owner.object === owner else { return }
            entry.latest += 1
            entries[slot] = entry
        }
    }

    /// Whether `lease` is the newest one on its slot.
    func isCurrent(_ lease: Lease) -> Bool {
        entries.withLock { entries in Self.entry(lease, in: entries).latest == lease.epoch }
    }

    /// The stored key for the newest lease; `nil` for an expired lease, a revoked slot
    /// (after trying its removal again) or when none is stored.
    func read(_ lease: Lease) throws -> StoredCredential? {
        try entries.withLock { entries throws -> StoredCredential? in
            var entry = Self.entry(lease, in: entries)
            guard entry.latest == lease.epoch else { return nil }
            if entry.revoked {
                if (try? Self.erase(lease)) != nil { entry.revoked = false }
                entries[lease.slot] = entry
                return nil
            }
            // The keychain can refuse both overwriting and deleting a key while locked.
            // Even after a restart, an old key alone must never unlock a new session.
            guard entry.writer == lease.epoch,
                let stored = try lease.store.credential(.contentKey, for: lease.account),
                stored != Self.tombstone
            else { return nil }
            return stored
        }
    }

    /// Stores `key` for the newest lease.
    /// - Returns: `false` for an expired lease, which writes nothing.
    func commit(_ key: StoredCredential, for lease: Lease) throws -> Bool {
        try entries.withLock { entries throws -> Bool in
            var entry = Self.entry(lease, in: entries)
            guard entry.latest == lease.epoch else { return false }
            try lease.store.setCredential(key, .contentKey, for: lease.account)
            entry.writer = lease.epoch
            entry.revoked = false
            entries[lease.slot] = entry
            return true
        }
    }

    /// Removes the stored key, unless a newer lease wrote it. A failure leaves the slot
    /// revoked (and, where the store allowed it, a ``tombstone`` in place of the key) and
    /// is rethrown.
    func revoke(_ lease: Lease) throws {
        try entries.withLock { entries throws in
            var entry = Self.entry(lease, in: entries)
            if let writer = entry.writer, writer > lease.epoch { return }
            entry.writer = nil
            entry.revoked = true
            entries[lease.slot] = entry
            try Self.erase(lease)
            entry.revoked = false
            entries[lease.slot] = entry
        }
    }

    // MARK: Private

    /// Overwrites any stored key with the tombstone first, then deletes the item. An item
    /// that cannot be read counts as stored.
    private static func erase(_ lease: Lease) throws {
        let needsTombstone: Bool
        do {
            let stored = try lease.store.credential(.contentKey, for: lease.account)
            needsTombstone = stored != nil && stored != tombstone
        } catch {
            needsTombstone = true
        }
        if needsTombstone { try? lease.store.setCredential(tombstone, .contentKey, for: lease.account) }
        try lease.store.removeCredential(.contentKey, for: lease.account)
    }

    private static func entry(_ lease: Lease, in entries: [Slot: Entry]) -> Entry {
        entry(lease.slot, owner: WeakOwner(object: lease.owner), in: entries)
    }

    private static func entry(_ slot: Slot, owner: WeakOwner, in entries: [Slot: Entry]) -> Entry {
        guard let entry = entries[slot], let object = owner.object, entry.owner.object === object else {
            return Entry(owner: owner)
        }
        return entry
    }
}
