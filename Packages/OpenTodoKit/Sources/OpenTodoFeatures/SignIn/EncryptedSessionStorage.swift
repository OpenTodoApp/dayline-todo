#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// The on-disk hardening of the Debug `EncryptedSessions` folder (issue #81): the account
/// list, each account's decrypted SQLite store with its `-wal`, `-shm` and `-journal`
/// sidecars, the drafts and ledgers next to it. No cryptography of its own, only Apple
/// file APIs:
///
/// - **File protection** (iOS, watchOS): every folder and file gets
///   `FileProtectionType.completeUntilFirstUserAuthentication`, the class the ordinary
///   store uses (``LiveRepository/openStore(at:)`` explains why not `.complete`: writes
///   while locked and SQLite's WAL). Files created later inherit the folder's class.
/// - **Backups**: the root and every folder in it are excluded from iCloud, computer and
///   Time Machine backups.
/// - **Permissions** (every Apple platform, matters on the Mac): folders `0700`, files
///   `0600`, so other local users and processes running as them can read nothing.
/// - **Existing items**: a launch that finds the folder already there checks it again. A
///   symbolic link, an item of another owner or an item that is neither a folder nor a
///   regular file fails the preparation, and the caller treats the store as unavailable
///   instead of opening it. Each reopen tightens whatever an earlier build, a crash or
///   SQLite left with looser attributes.
///
/// Ordinary accounts and Release builds never call it.
enum EncryptedSessionStorage {
    enum Failure: Error, Equatable {
        /// `path` is a symbolic link; the store must not follow it elsewhere.
        case symbolicLink(String)
        /// `path` is neither a folder nor a regular file (a socket, a device, a FIFO), or
        /// a file where a folder belongs.
        case unexpectedType(String)
        /// `path` belongs to another user.
        case foreignOwner(String)
    }

    static let folderPermissions: Int = 0o700
    static let filePermissions: Int = 0o600

    /// Creates `root` when it is missing and hardens it and everything in it.
    static func prepare(root: URL) throws {
        try prepareFolder(root)
        try hardenContents(of: root)
    }

    /// Hardens the account folder that holds `databaseURL` (and the root's own folders on
    /// the way, already prepared by ``prepare(root:)``) right before the store opens, so
    /// sidecars and drafts a previous launch left are covered on every reopen.
    static func prepareAccountFolder(forDatabaseAt databaseURL: URL) throws {
        let folder = databaseURL.deletingLastPathComponent()
        let accounts = folder.deletingLastPathComponent()
        // Check the root again before following Accounts/<id> on a reopen.
        try prepareFolder(accounts.deletingLastPathComponent())
        try prepareFolder(accounts)
        try prepareFolder(folder)
        try hardenContents(of: folder)
    }

    // MARK: - Steps

    private static func prepareFolder(_ folder: URL) throws {
        let fileManager = FileManager.default
        if try kind(of: folder) == nil {
            try fileManager.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: folderAttributes)
        }
        guard try kind(of: folder) == .folder else {
            throw Failure.unexpectedType(folder.path)
        }
        try harden(folder, as: .folder)
    }

    private static func hardenContents(of folder: URL) throws {
        let fileManager = FileManager.default
        // Not `enumerator(at:)`: it would skip errors. Recursion follows no link, because
        // ``kind(of:)`` throws for links before anything descends into them.
        let names = try fileManager.contentsOfDirectory(atPath: folder.path)
        for name in names {
            let item = folder.appendingPathComponent(name)
            guard let kind = try kind(of: item) else { continue }
            try harden(item, as: kind)
            if kind == .folder {
                try hardenContents(of: item)
            }
        }
    }

    private enum Kind { case folder, file }

    /// The item's kind without following a link, `nil` when nothing is there.
    private static func kind(of url: URL) throws -> Kind? {
        let attributes: [FileAttributeKey: Any]
        do {
            // `attributesOfItem` uses `lstat`: a link reports itself, not its target.
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch let error as NSError
            where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
        {
            return nil
        }
        guard let owner = attributes[.ownerAccountID] as? NSNumber, owner.uint32Value == getuid() else {
            throw Failure.foreignOwner(url.path)
        }
        switch attributes[.type] as? FileAttributeType {
        case .typeDirectory?: return .folder
        case .typeRegular?:
            // Tightening a hard-linked file would also change its other names,
            // which may be outside the isolated session directory.
            guard (attributes[.referenceCount] as? NSNumber)?.intValue == 1 else {
                throw Failure.unexpectedType(url.path)
            }
            return .file
        case .typeSymbolicLink?: throw Failure.symbolicLink(url.path)
        default: throw Failure.unexpectedType(url.path)
        }
    }

    private static var folderAttributes: [FileAttributeKey: Any] {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: folderPermissions]
        #if os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        return attributes
    }

    private static func harden(_ url: URL, as kind: Kind) throws {
        var attributes: [FileAttributeKey: Any] = [
            .posixPermissions: kind == .folder ? folderPermissions : filePermissions
        ]
        #if os(iOS) || os(watchOS) || os(tvOS) || os(visionOS)
        // An existing item keeps its class unless it is set again.
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
        if kind == .folder {
            try AccountManager.excludeFromBackupOnDisk(url)
        }
    }
}
#endif
