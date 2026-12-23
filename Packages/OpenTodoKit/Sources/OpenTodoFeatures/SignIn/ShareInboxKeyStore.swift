#if canImport(CryptoKit)
import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge

/// The private key that opens an encrypted account's sealed shares (issue #81), in the app's
/// Keychain item ``CredentialKind/shareInboxKey``: on this device only, readable while it is
/// unlocked, and deleted with the account's other credentials at sign-out. The Share extension
/// has no access to it and holds only the public half (``SharedContainer/publishShareInbox(_:)``).
///
/// Nothing here keeps the key: it is read for each use.
struct ShareInboxKeyStore: Sendable {
    let credentials: any CredentialStore
    let account: AccountID

    /// The stored key; `nil` when none was made yet. An error is never "none": what cannot be
    /// read may still open shares that wait.
    func stored() throws(CredentialStoreError) -> ShareInboxKey? {
        guard let item = try credentials.credential(.shareInboxKey, for: account) else { return nil }
        guard let bytes = Data(base64Encoded: item.value), let key = ShareInboxKey(rawRepresentation: bytes) else {
            throw .unreadable
        }
        return key
    }

    /// The stored key, or a new one once it is safely stored: it is read back first, because a
    /// share sealed to a key that was not kept could never be opened. An item that is there is
    /// never replaced, also when it is unreadable.
    func storedOrNew() throws(CredentialStoreError) -> ShareInboxKey {
        if let key = try stored() { return key }
        let key = ShareInboxKey()
        try credentials.setCredential(
            StoredCredential(value: key.rawRepresentation.base64EncodedString()), .shareInboxKey, for: account)
        guard let kept = try stored(), kept.rawRepresentation == key.rawRepresentation else { throw .unreadable }
        return kept
    }
}
#endif
