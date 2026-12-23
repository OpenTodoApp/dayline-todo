import Foundation

/// Names one server profile and the account signed in to it. Generated once at sign-in;
/// every Keychain item and the account's local database folder are keyed by it, so two
/// accounts (or two servers) never share a credential or a database (D7: the data model
/// holds several, the UI shows one).
public struct AccountID: RawRepresentable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    /// A new random ID (a lowercase UUID).
    public static func generate() -> AccountID { AccountID(rawValue: UUID().uuidString.lowercased()) }

    public var description: String { rawValue }
}

/// Which credential of an account an item holds.
public enum CredentialKind: String, Hashable, Sendable, Codable, CaseIterable {
    /// The OpenTodo API token (`ot_…`), sent as `Authorization: Bearer`.
    case openTodoToken = "opentodo-token"
    /// Mode B: the `CF_Authorization` value from the app's own Access login web view, sent
    /// as `cf-access-token`.
    case accessToken = "cf-access-token"
    /// The local account content key and its binding. Never used as an HTTP credential.
    case contentKey = "content-key"
    /// Per-installation key for an opt-in account's sealed local database. Never sent to a server.
    case databaseKey = "database-key"
    /// The private key that opens what the Share extension sealed for an encrypted account
    /// (issue #81). Random, made on this device for this alone, and never sent anywhere.
    case shareInboxKey = "share-inbox-key"

    var requiresUnlockedDevice: Bool {
        switch self {
        case .contentKey, .databaseKey, .shareInboxKey: true
        case .openTodoToken, .accessToken: false
        }
    }

    // Mode C (a user-entered service token) is designed but not built (decision D4); it
    // would add `accessClientID` and `accessClientSecret` here.
}

/// One stored credential: the secret plus what the app needs to know about it.
///
/// `description`, `debugDescription`, interpolation and `dump` never show ``value``.
public struct StoredCredential: Hashable, Sendable, Codable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The secret. Read it only to send it to the configured host.
    public var value: String
    /// When the credential stops working, if known (the Access JWT's `exp`). API tokens
    /// have no documented expiry (server-contract.md, "Auth").
    public var expiresAt: Date?
    /// When the server first accepted it: OpenTodo answered (Access credential) or
    /// answered 2xx (token). Decides `accessGate` vs. `accessExpired` and `unauthorized`
    /// vs. `expired` later (docs/architecture.md, "Error taxonomy").
    public var acceptedAt: Date?

    public init(value: String, expiresAt: Date? = nil, acceptedAt: Date? = nil) {
        self.value = value
        self.expiresAt = expiresAt
        self.acceptedAt = acceptedAt
    }

    /// Whether the server accepted this credential before.
    public var wasAccepted: Bool { acceptedAt != nil }

    /// Whether ``expiresAt`` has passed at `now`.
    public func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    public var description: String {
        "StoredCredential(<redacted>, expiresAt: \(expiresAt.map { "\($0)" } ?? "unknown"), "
            + "accepted: \(wasAccepted))"
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["description": description]) }
}

/// Why the credential store could not do what was asked. Never carries a secret.
public enum CredentialStoreError: Error, Hashable, Sendable {
    /// The Keychain refused, with its `OSStatus`. `-25308` (`errSecInteractionNotAllowed`)
    /// means the device has not been unlocked since it started.
    case keychain(status: Int32)
    /// An item exists but does not decode (written by an incompatible version).
    case unreadable

    /// The item is there or not, but the device is locked, so nobody can say
    /// (`errSecInteractionNotAllowed`). It says nothing against the item itself.
    public var isDeviceLocked: Bool { self == .keychain(status: -25308) }
}

/// Stores the credentials of each account. Implementations must be safe to call from any
/// thread; the Keychain one is (SecItem calls are thread-safe).
public protocol CredentialStore: Sendable {
    /// The credential of `kind` for `account`, or `nil` when none is stored.
    func credential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) -> StoredCredential?

    /// Stores (adds or replaces) the credential of `kind` for `account`.
    func setCredential(
        _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError)

    /// Deletes the credential of `kind` for `account`. Deleting a missing item succeeds.
    func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError)

    /// Every account that has at least one stored credential.
    func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID>
}

extension CredentialStore {
    /// Deletes every credential of `account` (sign-out).
    public func removeAll(for account: AccountID) throws(CredentialStoreError) {
        for kind in CredentialKind.allCases { try removeCredential(kind, for: account) }
    }

    /// Records that the server accepted the credential, once: an item that is already
    /// marked, or missing, is not written again (so a request does not cost a Keychain
    /// write).
    /// - Returns: whether the item was updated.
    @discardableResult
    public func markAccepted(
        _ kind: CredentialKind, for account: AccountID, at date: Date
    ) throws(CredentialStoreError) -> Bool {
        guard var stored = try credential(kind, for: account), stored.acceptedAt == nil else { return false }
        stored.acceptedAt = date
        try setCredential(stored, kind, for: account)
        return true
    }
}

/// Keychain item naming shared by every implementation: one generic-password item per
/// account and kind, service ``service``, account `"<account ID>/<kind>"`.
enum CredentialItemName {
    static let service = "OpenTodo credentials"

    static func account(_ account: AccountID, _ kind: CredentialKind) -> String {
        "\(account.rawValue)/\(kind.rawValue)"
    }

    /// The account ID in an item's account attribute, or `nil` for a foreign item.
    static func parse(_ itemAccount: String) -> (AccountID, CredentialKind)? {
        guard let slash = itemAccount.lastIndex(of: "/"),
            let kind = CredentialKind(rawValue: String(itemAccount[itemAccount.index(after: slash)...]))
        else { return nil }
        let id = String(itemAccount[..<slash])
        guard !id.isEmpty else { return nil }
        return (AccountID(rawValue: id), kind)
    }

    static func encode(_ credential: StoredCredential) throws(CredentialStoreError) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = .sortedKeys
        do {
            return try encoder.encode(credential)
        } catch {
            throw .unreadable
        }
    }

    static func decode(_ data: Data) throws(CredentialStoreError) -> StoredCredential {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do {
            return try decoder.decode(StoredCredential.self, from: data)
        } catch {
            throw .unreadable
        }
    }
}
