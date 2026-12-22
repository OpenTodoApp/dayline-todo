#if canImport(Security)
import Foundation
import Security
import Synchronization

/// The ``CredentialStore`` of the app: one generic-password Keychain item per account and
/// credential kind.
///
/// Content keys require an unlocked device and the data protection Keychain.
/// **Token data protection: `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.** Apple: "The
/// data in the keychain item cannot be accessed after a restart until the device has been
/// unlocked once by the user. After the first unlock, the data remains accessible until
/// the next restart. This is recommended for items that need to be accessed by background
/// applications. Items with this attribute do not migrate to a new device."
/// (Security, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.) Why this class:
/// - background sync, notification actions, App Intents and (later) widgets and
///   extensions run while the device is locked; `…WhenUnlocked` would make every one of
///   them fail with `errSecInteractionNotAllowed` (the same reasoning as the database's
///   `completeUntilFirstUserAuthentication`, LiveRepository+SQLite.swift);
/// - `ThisDeviceOnly`: the OpenTodo token and the Access session belong to this device.
///   They are not restored onto another device from a backup and never synced through
///   iCloud Keychain (`kSecAttrSynchronizable` is never set); a new device signs in anew.
///
/// **Access group.** `accessGroup` comes from the build setting
/// `OPENTODO_KEYCHAIN_ACCESS_GROUP` (Info.plist key `OpenTodoKeychainAccessGroup`); empty
/// means none is set, and Keychain Services uses the app's default group ("If you don't
/// explicitly set a group, keychain services defaults to the app's first access group",
/// Security, `kSecAttrAccessGroup`). Extensions get the same group later, which needs the
/// Keychain Sharing entitlement and therefore a Team ID (decision D2).
///
/// **macOS.** Items go to the data protection keychain (`kSecUseDataProtectionKeychain`),
/// which behaves like iOS (TN3137 "On Mac keychain APIs and implementations"). That
/// keychain needs entitlements authorized by a provisioning profile; a build signed
/// without a team ("Sign to Run Locally") gets `errSecMissingEntitlement`.
///
/// **Debug builds only** (``LoginKeychainFallback``, security review S10): the store then
/// falls back to the user's login keychain (file-based) for the rest of the process,
/// where the item is readable only by this app without a prompt, so a developer's build
/// without a team can sign in. ``usesDataProtectionKeychain`` tells which one is in use.
/// The login keychain has other rules (no access group, no accessibility class, items in a
/// file of the user's), so **a Release build never uses it**: there a missing entitlement
/// is a signing error, every call throws `CredentialStoreError.keychain(status: -34018)`
/// (``CredentialStoreError/isMissingEntitlement``), and the release checks fail the archive
/// before it is uploaded (`scripts/release/verify_archive.py`). Every TestFlight and App
/// Store build is signed with a provisioning profile and so has always kept its items in
/// the data protection keychain; nothing of theirs is in the login keychain.
public final class KeychainCredentialStore: CredentialStore {
    /// The Keychain access group, or `nil` for the app's default group.
    public let accessGroup: String?
    private let service: String
    private let fallback: LoginKeychainFallback
    private let dataProtection = Mutex(true)

    /// - Parameters:
    ///   - accessGroup: the shared access group; `nil` or empty uses the app's default.
    ///   - service: the items' service attribute. Tests on a Mac pass their own, so they
    ///     never touch the app's items.
    ///   - loginKeychainFallback: whether a Mac build without the data protection
    ///     keychain's entitlements may use the login keychain; by default only a Debug
    ///     build may.
    public init(
        accessGroup: String? = nil, service: String = "OpenTodo credentials",
        loginKeychainFallback: LoginKeychainFallback = .buildDefault
    ) {
        let trimmed = accessGroup?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.accessGroup = trimmed.isEmpty ? nil : trimmed
        self.service = service
        fallback = loginKeychainFallback
    }

    /// The store configured by the app's Info.plist (`OpenTodoKeychainAccessGroup`).
    public static func app(bundle: Bundle = .main) -> KeychainCredentialStore {
        KeychainCredentialStore(
            accessGroup: bundle.object(forInfoDictionaryKey: "OpenTodoKeychainAccessGroup") as? String)
    }

    /// `false` once a Mac Debug build without a provisioning profile fell back to the login
    /// keychain. Always `true` on iOS and watchOS, and in a Release build.
    public var usesDataProtectionKeychain: Bool { dataProtection.withLock { $0 } }

    public func credential(
        _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) -> StoredCredential? {
        let name = CredentialItemName.account(account, kind)
        var data: Data?
        let status = perform { query in
            if kind.requiresUnlockedDevice && query[kSecUseDataProtectionKeychain as String] == nil {
                return errSecMissingEntitlement
            }
            var query = query
            query[kSecAttrAccount as String] = name
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            data = result as? Data
            return status
        }
        switch status {
        case errSecSuccess:
            guard let data else { throw .unreadable }
            return try CredentialItemName.decode(data)
        case errSecItemNotFound:
            return nil
        default:
            throw .keychain(status: status)
        }
    }

    public func setCredential(
        _ credential: StoredCredential, _ kind: CredentialKind, for account: AccountID
    ) throws(CredentialStoreError) {
        let name = CredentialItemName.account(account, kind)
        let data = try CredentialItemName.encode(credential)
        let status = perform { query in
            if kind.requiresUnlockedDevice && query[kSecUseDataProtectionKeychain as String] == nil {
                return errSecMissingEntitlement
            }
            var query = query
            query[kSecAttrAccount as String] = name
            var attributes: [String: Any] = [kSecValueData as String: data]
            if query[kSecUseDataProtectionKeychain as String] != nil {
                attributes[kSecAttrAccessible as String] =
                    kind.requiresUnlockedDevice
                    ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            guard updated == errSecItemNotFound else { return updated }
            query.merge(attributes) { _, new in new }
            return SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw .keychain(status: status) }
    }

    public func removeCredential(_ kind: CredentialKind, for account: AccountID) throws(CredentialStoreError) {
        let name = CredentialItemName.account(account, kind)
        let status = perform { query in
            var query = query
            query[kSecAttrAccount as String] = name
            return SecItemDelete(query as CFDictionary)
        }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status: status) }
    }

    public func accountsWithCredentials() throws(CredentialStoreError) -> Set<AccountID> {
        var items: [[String: Any]] = []
        let status = perform { query in
            var query = query
            query[kSecReturnAttributes as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitAll
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            items = result as? [[String: Any]] ?? []
            return status
        }
        switch status {
        case errSecSuccess:
            let names = items.compactMap { $0[kSecAttrAccount as String] as? String }
            return Set(names.compactMap { CredentialItemName.parse($0)?.0 })
        case errSecItemNotFound:
            return []
        default:
            throw .keychain(status: status)
        }
    }

    /// Runs one SecItem call with the base query (class, service, keychain, group). On a
    /// Mac without the entitlements for the data protection keychain, a Debug build
    /// switches to the login keychain and runs the call again; a Release build returns the
    /// status, which the caller throws (``LoginKeychainFallback``).
    private func perform(_ call: ([String: Any]) -> OSStatus) -> OSStatus {
        let useDataProtection = dataProtection.withLock { $0 }
        let status = call(baseQuery(dataProtection: useDataProtection))
        #if os(macOS)
        if useDataProtection, fallback.allowsLoginKeychain(after: status) {
            dataProtection.withLock { $0 = false }
            return call(baseQuery(dataProtection: false))
        }
        #endif
        return status
    }

    private func baseQuery(dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
            if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        }
        return query
    }
}
#endif
