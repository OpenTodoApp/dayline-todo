#if os(iOS)
import CryptoKit
import Foundation
import Security

/// What is saved: always enough to revoke, and the enrollment only while push is on.
struct RelayEnrollmentRecord: Codable, Equatable {
    struct Active: Codable, Equatable {
        let owner: RelayOwner
        let sessionCookie: String
        let registrationID: String
        /// Unix milliseconds.
        let expiresAt: Int64
        /// Tells whether the APNs token changed. The token itself is never saved.
        let tokenDigest: Data
        /// The server asked for a renewal and has not received one yet.
        var isRenewalRequested: Bool
    }

    let server: String
    let dueToken: String
    /// `nil`: the registration was stopped or never confirmed and has to be revoked.
    var active: Active?

    /// Keyed with the due token, so the digest says nothing without this record.
    func digest(of token: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: token, using: SymmetricKey(data: Data(dueToken.utf8))))
    }
}

extension RelayEnrollmentRecord {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        server = try values.decode(String.self, forKey: .server)
        dueToken = try values.decode(String.self, forKey: .dueToken)
        // An enrollment that cannot be read is not resumed, but it can still be revoked.
        active = try? values.decodeIfPresent(Active.self, forKey: .active)
    }
}

/// Where ``RelayEnrollment`` keeps its one record.
@MainActor
protocol RelayEnrollmentStorage {
    func read() throws -> Data?
    func write(_ data: Data) throws
    /// Succeeds also when nothing is saved.
    func remove() throws
}

/// One Keychain item of the app alone, on this device alone.
///
/// Like the account's credentials (`KeychainCredentialStore`) it is readable after the first
/// unlock, because a push wakes the app while the iPhone is locked, and it is neither synced
/// nor restored to another device.
struct RelayEnrollmentKeychain: RelayEnrollmentStorage {
    /// `nil`: the app's default group.
    let accessGroup: String?

    static func app(bundle: Bundle = .main) -> RelayEnrollmentKeychain {
        RelayEnrollmentKeychain(
            accessGroup: privateAccessGroup(
                shared: bundle.object(forInfoDictionaryKey: "OpenTodoKeychainAccessGroup") as? String,
                bundleIdentifier: bundle.bundleIdentifier))
    }

    /// The default group is the app's own, unless a shared one is configured
    /// (Config/Example.xcconfig), which then comes first. The app's own group is its
    /// application identifier: the same prefix and the bundle identifier.
    static func privateAccessGroup(shared: String?, bundleIdentifier: String?) -> String? {
        guard let prefix = shared?.split(separator: ".").first, let bundleIdentifier else { return nil }
        return "\(prefix).\(bundleIdentifier)"
    }

    var query: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Dayline push relay",
            kSecAttrAccount as String: "enrollment",
            kSecAttrSynchronizable as String: false,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    func attributes(for data: Data) -> [String: Any] {
        [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
    }

    func read() throws -> Data? {
        var result: CFTypeRef?
        let query = query.merging([
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]) { _, new in new }
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw RelayEnrollmentError.keychain(status) }
        guard let data = result as? Data else { throw RelayEnrollmentError.unreadable }
        return data
    }

    func write(_ data: Data) throws {
        let attributes = attributes(for: data)
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw RelayEnrollmentError.keychain(status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound
        else { throw RelayEnrollmentError.keychain(status) }
    }
}
#endif
