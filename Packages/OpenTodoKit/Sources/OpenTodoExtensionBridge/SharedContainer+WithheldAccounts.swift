import Foundation

// `withheld-accounts.json` (issues #81 and #128): the accounts that were not encrypted when they
// signed in here, and whose server has said since then that they are encrypted now. `today.json`
// withholds only the account it names. It names another one after a switch, and nobody while a
// database opens. This record stays through both and through a restart, so nothing that still has a
// list of such an account can bring it back. Only the app writes it.

extension SharedContainer {
    var withheldFile: URL { url.appendingPathComponent("withheld-accounts.json", isDirectory: false) }

    private struct WithheldAccounts: Codable {
        var version = ExtensionSchema.version
        var accounts: [String]
    }

    /// Whether nothing of `account` may be shown or written until its next sign-in
    /// (``withhold(_:untilSignIn:)``); also while the record is there but cannot be read now.
    public func isWithheldUntilSignIn(_ account: String) -> Bool {
        withheldRecord(names: account) ?? true
    }

    /// Whether `account` is on record; `nil` while the record is there but cannot be read now.
    func withheldRecord(names account: String) -> Bool? {
        try? withheldAccounts().contains(account)
    }

    /// Takes out what is in the folder again for `account` although it is on record. 1.0 knows nothing
    /// of the record: it drops the report from the app's account list and writes the account's Today
    /// list (issue #61). No reader shows that list, but its titles would stay on disk.
    ///
    /// Goes by the record alone, and never adds to it. While that can't be read, nothing is known
    /// about `account` and nothing changes.
    /// - Returns: `true` when the state changed (the widgets should reload).
    /// - Throws: when the record can't be read now, or the folder can't be written.
    @discardableResult
    public func withholdRecorded(_ account: String) throws -> Bool {
        // The usual case by far; nothing to lock or to create a folder for.
        guard FileManager.default.fileExists(atPath: withheldFile.path) else { return false }
        return try withQueueLock {
            guard try withheldAccounts().contains(account) else { return false }
            return try removeContent(of: account)
        }
    }

    /// A new sign-in said that `account` is not encrypted: its lists may be written again. Changes
    /// nothing for an account that is not on record.
    /// - Returns: `true` when it was withheld until now.
    /// - Throws: when it still is, because the folder cannot be written.
    @discardableResult
    public func readmit(_ account: String) throws -> Bool {
        // The usual case by far; nothing to lock or to create a folder for.
        guard FileManager.default.fileExists(atPath: withheldFile.path) else { return false }
        return try withQueueLock {
            guard try withheldAccounts().contains(account) else { return false }
            // Before the record, which is what a later try goes by. A state that withholds the
            // account by name refuses its list too (``writeState(_:)``).
            if storedState()?.withheldAccount?.id == account { try storeState(.withheld) }
            try removeWithheld(account)
            return true
        }
    }

    /// For a caller that holds the queue's lock.
    func recordWithheld(_ account: String) throws {
        let accounts = try withheldAccounts()
        guard !accounts.contains(account) else { return }
        try write(ExtensionCoder.encode(WithheldAccounts(accounts: accounts + [account])), to: withheldFile)
    }

    /// For a caller that holds the queue's lock.
    func removeWithheld(_ account: String) throws {
        let accounts = try withheldAccounts()
        let rest = accounts.filter { $0 != account }
        guard rest != accounts else { return }
        if rest.isEmpty {
            try FileManager.default.removeItem(at: withheldFile)
        } else {
            try write(ExtensionCoder.encode(WithheldAccounts(accounts: rest)), to: withheldFile)
        }
    }

    /// Empty also for a damaged record. The app's account list says the same (issue #128), so the
    /// app withholds the accounts again when it starts; else one damaged file would keep every
    /// account's lists out for good.
    /// - Throws: when there is a record that cannot be read now.
    private func withheldAccounts() throws -> [String] {
        do {
            return try ExtensionCoder.decode(WithheldAccounts.self, from: Data(contentsOf: withheldFile)).accounts
        } catch is DecodingError {
            return []
        } catch  where Self.isMissing(error) {
            return []
        }
    }
}
