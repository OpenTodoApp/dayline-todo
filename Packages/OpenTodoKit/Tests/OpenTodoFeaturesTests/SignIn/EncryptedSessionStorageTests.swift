#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import Testing
@testable import OpenTodoFeatures

/// The on-disk hardening of the Debug `EncryptedSessions` folder (issue #81). Synthetic
/// files in a temporary folder; no account, no real data.
@Suite("Encrypted session storage")
struct EncryptedSessionStorageTests {
    private let base: URL
    private var root: URL { base.appendingPathComponent("EncryptedSessions", isDirectory: true) }
    private var accountFolder: URL {
        root.appendingPathComponent("Accounts", isDirectory: true)
            .appendingPathComponent("home", isDirectory: true)
    }
    private var database: URL { AccountDataFolder(url: accountFolder).database }
    private let fileManager = FileManager.default

    init() throws {
        base = fileManager.temporaryDirectory
            .appendingPathComponent("EncryptedSessionStorageTests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: base, withIntermediateDirectories: true)
    }

    private func permissions(_ url: URL) throws -> Int {
        try #require(fileManager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    }

    private func write(_ url: URL, permissions: Int = 0o644) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755])
        try Data("synthetic".utf8).write(to: url)
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    @Test("A missing root is created private and out of backups")
    func createsRoot() throws {
        defer { try? fileManager.removeItem(at: base) }
        try EncryptedSessionStorage.prepare(root: root)
        #expect(try permissions(root) == 0o700)
        #expect(try isExcludedFromBackup(root))
    }

    @Test("Existing registry, store sidecars and drafts are tightened")
    func tightensExistingItems() throws {
        defer { try? fileManager.removeItem(at: base) }
        try fileManager.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let folder = AccountDataFolder(url: accountFolder)
        let files = [
            root.appendingPathComponent("accounts.json"),
            folder.database,
            URL(fileURLWithPath: folder.database.path + "-wal"),
            URL(fileURLWithPath: folder.database.path + "-shm"),
            URL(fileURLWithPath: folder.database.path + "-journal"),
            folder.quickAddDraft, folder.quickEntryDraft, folder.taskEditDrafts,
        ]
        for file in files { try write(file) }

        try EncryptedSessionStorage.prepare(root: root)

        for file in files { #expect(try permissions(file) == 0o600, "\(file.lastPathComponent)") }
        for directory in [root, accountFolder, folder.taskEditDrafts.deletingLastPathComponent()] {
            #expect(try permissions(directory) == 0o700, "\(directory.lastPathComponent)")
            #expect(try isExcludedFromBackup(directory), "\(directory.lastPathComponent)")
        }
    }

    @Test("Every reopen tightens what SQLite or a draft wrote since")
    func reopenTightensAgain() throws {
        defer { try? fileManager.removeItem(at: base) }
        try EncryptedSessionStorage.prepare(root: root)
        try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: database)
        #expect(try permissions(accountFolder) == 0o700)
        #expect(try isExcludedFromBackup(accountFolder))

        let wal = URL(fileURLWithPath: database.path + "-wal")
        let draft = AccountDataFolder(url: accountFolder).taskEditDrafts
        try write(wal)
        try write(draft)
        try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: database)
        #expect(try permissions(wal) == 0o600)
        #expect(try permissions(draft) == 0o600)
        #expect(try permissions(draft.deletingLastPathComponent()) == 0o700)
    }

    @Test("A root that is a file fails instead of being replaced")
    func rootFileFails() throws {
        defer { try? fileManager.removeItem(at: base) }
        try write(root)
        #expect(throws: EncryptedSessionStorage.Failure.unexpectedType(root.path)) {
            try EncryptedSessionStorage.prepare(root: root)
        }
    }

    @Test("A linked root fails and its target stays untouched")
    func linkedRootFails() throws {
        defer { try? fileManager.removeItem(at: base) }
        let elsewhere = base.appendingPathComponent("Elsewhere", isDirectory: true)
        try fileManager.createDirectory(
            at: elsewhere, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try fileManager.createSymbolicLink(at: root, withDestinationURL: elsewhere)
        #expect(throws: EncryptedSessionStorage.Failure.symbolicLink(root.path)) {
            try EncryptedSessionStorage.prepare(root: root)
        }
        #expect(throws: EncryptedSessionStorage.Failure.symbolicLink(root.path)) {
            try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: database)
        }
        #expect(try fileManager.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        #expect(try permissions(elsewhere) == 0o755)
    }

    @Test("A hard link to an external file cannot change its permissions")
    func hardLinkFails() throws {
        defer { try? fileManager.removeItem(at: base) }
        try EncryptedSessionStorage.prepare(root: root)
        let target = base.appendingPathComponent("outside.json")
        try write(target)
        let registry = root.appendingPathComponent("accounts.json")
        try fileManager.linkItem(at: target, to: registry)
        #expect(throws: EncryptedSessionStorage.Failure.unexpectedType(registry.path)) {
            try EncryptedSessionStorage.prepare(root: root)
        }
        #expect(try permissions(target) == 0o644)
    }

    @Test("A linked sidecar fails the reopen and its target stays untouched")
    func linkedSidecarFails() throws {
        defer { try? fileManager.removeItem(at: base) }
        try EncryptedSessionStorage.prepare(root: root)
        try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: database)
        let target = base.appendingPathComponent("outside.sqlite-wal")
        try write(target)
        let wal = URL(fileURLWithPath: database.path + "-wal")
        try fileManager.createSymbolicLink(at: wal, withDestinationURL: target)
        #expect(throws: EncryptedSessionStorage.Failure.symbolicLink(wal.path)) {
            try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: database)
        }
        #expect(throws: EncryptedSessionStorage.Failure.symbolicLink(wal.path)) {
            try EncryptedSessionStorage.prepare(root: root)
        }
        #expect(try permissions(target) == 0o644)
    }
}
#endif
