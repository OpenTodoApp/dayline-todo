import Foundation
import OpenTodoModel
#if canImport(CryptoKit)
import CryptoKit
#endif

// Save to Inbox from the share sheet for an encrypted account (issue #81;
// docs/encrypted-share-inbox-1.1.md).
//
// The extension may hold neither the account's data key nor anything that reads a task. So the
// app gives it an address to seal to: a public key made for this alone, whose private half
// stays in the app's Keychain. The extension seals the new task with HPKE (RFC 9180, CryptoKit)
// and drops the envelope in `sealed/`. From then on only the app can read it, and it does so
// only while the same account is verified and unlocked.
//
// Everything here is `package`: the extension targets are outside the package, so they can
// reach sealing only through ``SharedContainer/queueSharedTask(_:at:shownFor:sealedOnly:taskID:commandID:)``
// and opening not at all.

/// Where a share for an encrypted account can be sealed to (`share-inbox.json`): the account's
/// random local ID and a public key. Written by the app while the account is verified and
/// unlocked; it stays while the account is locked, and goes when another account opens or the
/// account signs out. It says nothing about the account's data key, which it is not derived from.
package struct ShareInboxAddress: Hashable, Sendable, Codable {
    package var version: Int
    /// The app's local account ID, as in ``SharedAccount/id``.
    package var accountID: String
    /// A Curve25519 public key (32 bytes).
    package var publicKey: Data

    package init(accountID: String, publicKey: Data, version: Int = ExtensionSchema.version) {
        self.version = version
        self.accountID = accountID
        self.publicKey = publicKey
    }
}

/// A new Inbox task only the app can read (`sealed/<command id>.json`): an ``ExtensionCommand``
/// encrypted with HPKE. The IDs and the public key are random and visible; when it was shared,
/// its title and its notes are not.
package struct SealedShare: Hashable, Sendable, Codable, Identifiable {
    package var version: Int
    /// The sealed command's ID, so the app knows a repeated delivery without opening it.
    package var id: CommandID
    /// The account it is for. Bound to the content like ``id``: changing either makes the
    /// envelope unreadable.
    package var accountID: String
    /// The public key it was sealed to.
    package var publicKey: Data
    /// HPKE's encapsulated key: the public half of a key pair used for this envelope only.
    package var encapsulatedKey: Data
    package var ciphertext: Data

    package init(
        id: CommandID, accountID: String, publicKey: Data, encapsulatedKey: Data, ciphertext: Data,
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.id = id
        self.accountID = accountID
        self.publicKey = publicKey
        self.encapsulatedKey = encapsulatedKey
        self.ciphertext = ciphertext
    }
}

extension SealedShare {
    /// Whether `task` has a text an encrypted account never sends: one that starts like an
    /// encrypted value of the server (`enc:`), which the app's encryption refuses to wrap again.
    static func cannotCarry(_ task: TaskDraft) -> Bool {
        [task.trimmedTitle, task.notes ?? ""].contains { $0.hasPrefix("enc:") }
    }
}

/// What an envelope is bound to besides its key.
private enum SealedShareBinding {
    /// HPKE's `info`: the purpose, its format and the account.
    static func info(account: String) -> Data {
        Data("Dayline share inbox v1\0\(account)".utf8)
    }

    /// The additional authenticated data of the one message in an envelope.
    static func authenticated(_ id: CommandID) -> Data {
        Data("command\0\(id.rawValue)".utf8)
    }
}

#if canImport(CryptoKit)
extension ShareInboxAddress {
    /// The key to seal to; `nil` for an address of another version or a damaged one.
    private var recipient: CryptoKit.Curve25519.KeyAgreement.PublicKey? {
        guard version == ExtensionSchema.version, SharedAccount.isUsableID(accountID) else { return nil }
        return try? CryptoKit.Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey)
    }

    /// Whether a share can be sealed to this address.
    var isUsable: Bool { recipient != nil }

    /// Encrypts `command` for the app. Every call makes a new key pair and discards its private
    /// half, so the extension cannot read what it sealed either.
    package func seal(_ command: ExtensionCommand) throws -> SealedShare {
        guard let recipient, command.accountID == accountID else { throw SharedContainerError.shareInboxUnavailable }
        var sender = try HPKE.Sender(
            recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly,
            info: SealedShareBinding.info(account: accountID))
        let ciphertext = try sender.seal(
            ExtensionCoder.encode(command), authenticating: SealedShareBinding.authenticated(command.id))
        return SealedShare(
            id: command.id, accountID: accountID, publicKey: publicKey, encapsulatedKey: sender.encapsulatedKey,
            ciphertext: ciphertext)
    }
}

/// The private half of a ``ShareInboxAddress``. Only the app has it, in its Keychain.
package struct ShareInboxKey: Sendable, CustomStringConvertible, CustomReflectable {
    private let key: CryptoKit.Curve25519.KeyAgreement.PrivateKey

    package var description: String { "ShareInboxKey(<redacted>)" }
    package var customMirror: Mirror { Mirror(self, children: [:]) }

    /// A new random key.
    package init() {
        key = CryptoKit.Curve25519.KeyAgreement.PrivateKey()
    }

    /// The stored key; `nil` when `rawRepresentation` is not one.
    package init?(rawRepresentation: Data) {
        guard let key = try? CryptoKit.Curve25519.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation) else {
            return nil
        }
        self.key = key
    }

    /// The key itself, for the Keychain only.
    package var rawRepresentation: Data { key.rawRepresentation }

    /// Where shares for `account` can be sealed so that this key opens them.
    package func address(for account: String) -> ShareInboxAddress {
        ShareInboxAddress(accountID: account, publicKey: key.publicKey.rawRepresentation)
    }

    /// The new task in `share`; `nil` when it is not for `account`, was sealed to another key or
    /// was changed since. Whoever can write into the shared folder can seal something, so the
    /// content is held to what the share sheet may do: create one task, for this account, under
    /// the ID on the envelope. A completion or a reopen is never accepted from here.
    package func open(_ share: SealedShare, for account: String) -> ExtensionCommand? {
        guard share.version == ExtensionSchema.version, share.accountID == account,
            share.publicKey == key.publicKey.rawRepresentation,
            var recipient = try? HPKE.Recipient(
                privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                info: SealedShareBinding.info(account: account), encapsulatedKey: share.encapsulatedKey),
            let opened = try? recipient.open(
                share.ciphertext, authenticating: SealedShareBinding.authenticated(share.id)),
            let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: opened),
            command.version == ExtensionSchema.version, command.id == share.id, command.accountID == account,
            command.source == .share, case let .create(taskID, _, _) = command.action, taskID.isWellFormed
        else { return nil }
        return command
    }
}
#else
extension ShareInboxAddress {
    /// Without CryptoKit (Linux) nothing is ever sealed: the share sheet offers the text to copy.
    var isUsable: Bool { false }

    package func seal(_ command: ExtensionCommand) throws -> SealedShare {
        throw SharedContainerError.shareInboxUnavailable
    }
}
#endif
