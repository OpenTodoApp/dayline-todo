import Foundation
import OpenTodoModel

// The shared folder's part of Save to Inbox for an encrypted account (issue #81): the address
// the app publishes and the sealed shares an extension leaves. What they hold: SealedShare.swift.
// Every write happens under the queue's lock, so a sign-out and a share never interleave.

extension SharedContainer {
    var shareInboxFile: URL { url.appendingPathComponent("share-inbox.json", isDirectory: false) }
    var sealedFolder: URL { url.appendingPathComponent("sealed", isDirectory: true) }

    private func sealedFile(_ id: CommandID) -> URL {
        sealedFolder.appendingPathComponent(Self.fileName(id), isDirectory: false)
    }

    // MARK: - The address (app → Share extension)

    /// The published address; `nil` when there is none, it is damaged or of another version, or
    /// its account signed out on this device.
    package func shareInbox() -> ShareInboxAddress? {
        guard let data = try? Data(contentsOf: shareInboxFile),
            let address = try? ExtensionCoder.decode(ShareInboxAddress.self, from: data),
            address.isUsable, !isRetired(address.accountID)
        else { return nil }
        return address
    }

    /// The address a share may be sealed to while the extensions see `state`: only an account
    /// whose content is withheld has one, and a state that names its account must name the same.
    func shareInbox(during state: SharedTodayState?) -> ShareInboxAddress? {
        guard let state, state.isWithheld, let address = shareInbox(),
            state.withheldAccount == nil || state.withheldAccount?.id == address.accountID
        else { return nil }
        return address
    }

    /// Lets the Share extension seal shares to `address`. The app calls it only while that
    /// account is verified and unlocked, and only once the private key is safely stored.
    /// - Returns: `true` when the published address changed.
    /// - Throws: ``SharedContainerError/accountSignedOut`` for an account that signed out on this
    ///   device, or when nothing was written.
    @discardableResult
    package func publishShareInbox(_ address: ShareInboxAddress) throws -> Bool {
        guard address.isUsable else { throw SharedContainerError.shareInboxUnavailable }
        return try withQueueLock {
            guard !isRetired(address.accountID) else { throw SharedContainerError.accountSignedOut }
            removeInterruptedSeals()
            if shareInbox() == address { return false }
            try write(ExtensionCoder.encode(address), to: shareInboxFile)
            return true
        }
    }

    /// Takes the address away, so the share sheet offers the text to copy again. Sealed shares
    /// stay for their account.
    /// - Parameter account: whose address may stay; `nil` for nobody's.
    /// - Returns: `true` when an address was removed.
    @discardableResult
    package func withdrawShareInbox(exceptFor account: String? = nil) throws -> Bool {
        // The usual case by far; nothing to lock or to create a folder for.
        guard FileManager.default.fileExists(atPath: shareInboxFile.path) else { return false }
        return try withQueueLock { try removeShareInbox(exceptFor: account) }
    }

    /// ``withdrawShareInbox(exceptFor:)`` for a caller that holds the queue's lock. An address
    /// that cannot be read is nobody's, and goes too.
    @discardableResult
    func removeShareInbox(exceptFor account: String?) throws -> Bool {
        if let account, shareInbox()?.accountID == account { return false }
        do {
            try FileManager.default.removeItem(at: shareInboxFile)
            return true
        } catch  where Self.isMissing(error) {
            return false
        }
    }

    // MARK: - Sealed shares (Share extension → app)

    /// Seals `command` and adds it to `sealed/`. Sealing the same command again replaces its file.
    ///
    /// Everything is checked again under the lock: a share lands before a sign-out looks at the
    /// queue for the last time or not at all, and only while the address is still the command's
    /// account's. Encrypted before it reaches the disk, so an interrupted write leaves no text.
    /// - Throws: ``SharedContainerError/accountSignedOut``, or
    ///   ``SharedContainerError/contentWithheld`` once the app took the address away.
    func enqueueSealed(_ command: ExtensionCommand) throws {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        try withQueueLock {
            guard !isRetired(command.accountID) else { throw SharedContainerError.accountSignedOut }
            guard let address = shareInbox(during: readState()), address.accountID == command.accountID else {
                throw SharedContainerError.contentWithheld
            }
            try write(ExtensionCoder.encode(address.seal(command)), to: sealedFile(command.id))
        }
    }

    /// The sealed shares waiting for `account`, unopened and in no particular order. Those of
    /// other accounts are left alone. A file no build can ever open (damaged, or named after
    /// another ID) is removed on the way, like in ``queuedCommands()``.
    package func sealedShares(for account: String) -> [SealedShare] {
        var shares: [SealedShare] = []
        for file in Self.listing(of: sealedFolder) ?? [] where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file) else { continue }
            let version = Self.version(of: data)
            if let version, version != ExtensionSchema.version { continue }
            guard version != nil, let share = try? ExtensionCoder.decode(SealedShare.self, from: data),
                file.lastPathComponent == Self.fileName(share.id)
            else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            if share.accountID == account { shares.append(share) }
        }
        return shares
    }

    /// Removes `share` once the app stored its task, unless the file was replaced meanwhile.
    package func removeSealedShare(ifMatching share: SealedShare) {
        guard share.id.isWellFormed else { return }
        try? withQueueLock {
            let file = sealedFile(share.id)
            guard let data = try? Data(contentsOf: file),
                try ExtensionCoder.decode(SealedShare.self, from: data) == share
            else { return }
            try FileManager.default.removeItem(at: file)
        }
    }

    /// What an interrupted write left next to its target. For a caller that holds the queue's
    /// lock: no sealed share is being written then, so whatever is not a finished file is
    /// abandoned. It only ever held an encrypted envelope.
    func removeInterruptedSeals() {
        for file in Self.listing(of: sealedFolder) ?? [] where file.pathExtension != "json" {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
