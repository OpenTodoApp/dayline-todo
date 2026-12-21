#if DEBUG && canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Foundation
import GRDB
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Interruptions between staging the very first database key and publishing the first
/// sealed image. All keys, accounts and servers are synthetic.
@Suite("Sealed store first key staging and recovery")
struct SealedInitialKeyTests {
    private struct Interrupted: Error {}

    private final class Harness {
        let url: URL
        var item: Data?
        var saves: [Data] = []
        var loads = 0
        /// Throw before the key item changes.
        var rejectSave: (Data) -> Bool = { _ in false }
        /// Store, then throw, as if the process died right after the write.
        var crashAfterSave: (Data) -> Bool = { _ in false }
        /// The nth load returns nothing, as if the write never persisted.
        var dropLoad: Int?

        init() throws { url = try TemporaryDatabase.makeURL() }

        var folder: URL { url.deletingLastPathComponent() }
        var files: [String] { (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] }
        var file: Data? { try? Data(contentsOf: url) }

        func cleanUp() {
            chmod(folder.path, 0o700)
            try? FileManager.default.removeItem(at: folder)
        }

        func open(
            _ account: String = "alice", host: String = "one", legacy: String? = nil, user: String? = nil
        ) throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: url, accountID: account, server: URL(string: "https://\(host).example.invalid")!,
                legacySHA256: legacy, expectedUser: user,
                loadKey: {
                    self.loads += 1
                    return self.loads == self.dropLoad ? nil : self.item
                },
                saveKey: { bytes in
                    self.saves.append(bytes)
                    if self.rejectSave(bytes) { throw Interrupted() }
                    self.item = bytes
                    if self.crashAfterSave(bytes) { throw Interrupted() }
                })
        }
    }

    private let failure = DatabaseUnavailable(.openFailed)

    private static func isStaged(_ bytes: Data?) -> Bool {
        guard let bytes else { return false }
        return bytes.count == 88 && bytes.starts(with: Data("dayline.sqlite.create.v1".utf8))
    }

    /// Opens the authenticated v1 image directly with CryptoKit and reads its device ID.
    private func deviceID(in sealed: Data, key: Data, account: String = "alice") async throws -> String {
        let context = try JSONEncoder().encode(["dayline.sqlite.v1", account, "https://one.example.invalid"])
        let box = try AES.GCM.SealedBox(combined: sealed)
        let plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: context)
        let copy = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try plain.write(to: copy)
        let queue = try DatabaseQueue(path: copy.path, configuration: SQLiteLocalStore.configuration(restricted: true))
        defer { try? queue.close() }
        return try await SQLiteLocalStore(writer: queue, faultInjector: nil).syncCheckpoint().deviceID
    }

    @Test("A fresh store stages a bound key, then promotes the raw key after the first image")
    func freshCreation() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let store = try harness.open()
        #expect(harness.saves.count == 2)
        #expect(Self.isStaged(harness.saves.first))
        #expect(harness.saves.last == harness.saves.first?.suffix(32))
        #expect(harness.item?.count == 32)
        let id = try await store.syncCheckpoint().deviceID
        let file = try #require(harness.file)
        let key = try #require(harness.item)
        #expect(try await deviceID(in: file, key: key) == id)
        #expect(try await harness.open().syncCheckpoint().deviceID == id)
        #expect(harness.files == ["store.sqlite"])
    }

    @Test("A key write that fails before staging leaves nothing behind")
    func failedStaging() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.rejectSave = { _ in true }
        #expect(throws: failure) { try harness.open() }
        #expect(harness.item == nil && harness.files.isEmpty)
        harness.rejectSave = { _ in false }
        _ = try harness.open()
        #expect(harness.item?.count == 32)
    }

    @Test("Nothing is published until the staged key reads back, and recovery reuses that key")
    func unverifiedReadback() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.dropLoad = 2
        #expect(throws: failure) { try harness.open() }
        let staged = try #require(harness.item)
        #expect(Self.isStaged(staged))
        #expect(harness.files.isEmpty)
        // The staged key is bound to its account and server and never authorizes an import.
        #expect(throws: failure) { try harness.open("bob") }
        #expect(throws: failure) { try harness.open(host: "two") }
        #expect(throws: failure) { try harness.open(legacy: String(repeating: "0", count: 64), user: "u") }
        #expect(harness.item == staged && harness.files.isEmpty)
        let store = try harness.open()
        #expect(harness.item == staged.suffix(32))
        try await store.write { try $0.setSyncMetadata(Data([4]), for: "example") }
        #expect(try await harness.open().read { try $0.syncMetadata("example") } == Data([4]))
    }

    @Test("A publish that fails before rename recovers with the staged key")
    func failedPublish() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        // The folder lock still opens; creating the temporary image does not.
        harness.crashAfterSave = { bytes in
            if Self.isStaged(bytes) { chmod(harness.folder.path, 0o500) }
            return false
        }
        #expect(throws: failure) { try harness.open() }
        chmod(harness.folder.path, 0o700)
        harness.crashAfterSave = { _ in false }
        let staged = try #require(harness.item)
        #expect(Self.isStaged(staged) && harness.files.isEmpty)
        let store = try harness.open()
        #expect(harness.item == staged.suffix(32))
        let id = try await store.syncCheckpoint().deviceID
        let file = try #require(harness.file)
        let key = try #require(harness.item)
        #expect(try await deviceID(in: file, key: key) == id)
    }

    @Test("A crash after rename keeps the published identity and promotes only after authentication")
    func failedPromotion() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.rejectSave = { $0.count == 32 }
        #expect(throws: failure) { try harness.open() }
        let staged = try #require(harness.item)
        #expect(Self.isStaged(staged))
        let published = try #require(harness.file)
        let id = try await deviceID(in: published, key: staged.suffix(32))
        harness.rejectSave = { _ in false }
        #expect(throws: failure) { try harness.open("bob") }
        #expect(throws: failure) { try harness.open(host: "two") }
        #expect(harness.item == staged && harness.file == published)
        // Modified bytes do not authenticate, so the staged key is never promoted for them.
        var tampered = published
        tampered[30] ^= 1
        try tampered.write(to: harness.url)
        #expect(throws: failure) { try harness.open() }
        #expect(harness.item == staged)
        try published.write(to: harness.url)
        let store = try harness.open()
        #expect(harness.item == staged.suffix(32))
        #expect(try await store.syncCheckpoint().deviceID == id)
        #expect(try await harness.open().syncCheckpoint().deviceID == id)
    }

    @Test("A key item rolled back to the staged marker re-promotes without losing data")
    func rolledBackMarker() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let store = try harness.open()
        let staged = try #require(harness.saves.first)
        try await store.write { try $0.setSyncMetadata(Data([9]), for: "example") }
        harness.item = staged
        let reopened = try harness.open()
        #expect(try await reopened.read { try $0.syncMetadata("example") } == Data([9]))
        #expect(harness.item == staged.suffix(32))
    }

    @Test("An established key with a missing file never recreates the store")
    func establishedKeyMissingFile() throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        _ = try harness.open()
        let key = harness.item
        try FileManager.default.removeItem(at: harness.url)
        harness.saves = []
        #expect(throws: failure) { try harness.open() }
        #expect(harness.item == key && harness.saves.isEmpty && harness.files.isEmpty)
    }

    @Test("Creation and import markers never cross, and a creation marker never reads plaintext")
    func foreignMarkers() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.dropLoad = 2
        #expect(throws: failure) { try harness.open() }
        harness.dropLoad = nil
        let staged = try #require(harness.item)
        // A legacy import marker never creates a first image.
        harness.item = Data("dayline.sqlite.import.v1".utf8) + staged.suffix(64)
        #expect(throws: failure) { try harness.open() }
        #expect(harness.files.isEmpty)
        // A truncated creation marker is not a key.
        harness.item = staged.prefix(80)
        #expect(throws: failure) { try harness.open() }
        #expect(harness.files.isEmpty)
        // An exact plaintext import request is refused under a creation marker.
        let queue = try DatabaseQueue(
            path: harness.url.path, configuration: SQLiteLocalStore.configuration(restricted: true))
        try await SQLiteLocalStore(writer: queue, faultInjector: nil).write { tx in
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
        }
        try queue.close()
        let plaintext = try #require(harness.file)
        let digest = CryptoKit.SHA256.hash(data: plaintext).map { String(format: "%02x", $0) }.joined()
        harness.item = staged
        harness.saves = []
        #expect(throws: failure) { try harness.open(legacy: digest, user: "u") }
        #expect(harness.file == plaintext && harness.item == staged && harness.saves.isEmpty)
    }
}
#endif
