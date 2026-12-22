#if canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Encrypted account stores beyond the old whole-image limit. These tests rely only on the
/// `sealed` API and the store URL: never on the on-disk format, magic bytes or sidecar names.
@Suite("Page-encrypted account stores")
struct PagedAccountStoreTests {
    private static let marker = "Synthetic paged plaintext marker"
    private static let blobSize = 1024 * 1024
    private static let blobCount = 34
    private static let threshold = 32 * 1024 * 1024
    private let server = URL(string: "https://one.example.invalid")!

    private struct Account {
        let root: URL
        let id: String
        var key: Data?

        var folder: URL { root.appendingPathComponent(id, isDirectory: true) }
        var url: URL { folder.appendingPathComponent("store.sqlite") }

        init(root: URL, id: String) throws {
            self.root = root
            self.id = id
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private static func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PagedAccountStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func open(
        _ account: inout Account, id: String? = nil, server: URL? = nil, upgrade: Bool = false,
        user: String? = nil
    ) throws -> SQLiteLocalStore {
        var key = account.key
        defer { account.key = key }
        return try SQLiteLocalStore.sealed(
            at: account.url, accountID: id ?? account.id, server: server ?? self.server,
            expectedUser: user, upgradeAccount: upgrade, loadKey: { key }, saveKey: { key = $0 })
    }

    /// A distinct, incompressible 1 MiB blob that starts and ends with the plaintext marker.
    private static func blob(_ index: Int) -> Data {
        var bytes = Data(count: blobSize)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, blobSize) }
        let tag = Data("\(marker) \(index)".utf8)
        bytes.replaceSubrange(0..<tag.count, with: tag)
        bytes.replaceSubrange((blobSize - tag.count)..<blobSize, with: tag)
        return bytes
    }

    /// Writes enough blobs to grow the database above 32 MiB, in several transactions.
    private static func grow(_ store: SQLiteLocalStore) async throws -> [Int: Data] {
        var blobs: [Int: Data] = [:]
        for batch in stride(from: 0, to: blobCount, by: 4) {
            let range = batch..<min(batch + 4, blobCount)
            let items = range.map { ($0, blob($0)) }
            try await store.write { tx in
                for (index, data) in items { try tx.setSyncMetadata(data, for: "blob-\(index)") }
            }
            for (index, data) in items { blobs[index] = data }
        }
        try await store.write { tx in
            try tx.upsertTask(TaskItem(id: "marker", title: marker, createdAt: Date()))
        }
        return blobs
    }

    /// Every regular file in the folder, sidecars included, keyed by name.
    private static func files(in folder: URL) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue
            else { continue }
            result[name] = try Data(contentsOf: url)
        }
        return result
    }

    private static func digests(in folder: URL) throws -> [String: CryptoKit.SHA256.Digest] {
        try files(in: folder).mapValues { CryptoKit.SHA256.hash(data: $0) }
    }

    private static func expectNoPlaintext(in folder: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let all = try files(in: folder)
        #expect(!all.isEmpty, sourceLocation: sourceLocation)
        for (name, bytes) in all {
            #expect(
                bytes.range(of: Data(marker.utf8)) == nil, "plaintext in \(name)", sourceLocation: sourceLocation)
            #expect(
                bytes.range(of: Data("unsent paged edit".utf8)) == nil, "pending edit in \(name)",
                sourceLocation: sourceLocation)
        }
    }

    private static func totalSize(of folder: URL) throws -> Int {
        try files(in: folder).values.reduce(0) { $0 + $1.count }
    }

    private static func expectIntact(
        _ store: SQLiteLocalStore, _ blobs: [Int: Data], sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for index in [0, blobCount / 2, blobCount - 1] {
            let stored = try await store.read { try $0.syncMetadata("blob-\(index)") }
            #expect(stored == blobs[index], sourceLocation: sourceLocation)
        }
        let matches = try await store.searchSnapshot("paged plaintext")
        #expect(matches.map(\.id) == ["marker"], sourceLocation: sourceLocation)
    }

    @Test("An encrypted store above 32 MiB takes a tiny change, reopens intact and leaks no plaintext")
    func largeEncrypted() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var account = try Account(root: root, id: "alice")
        let store = try open(&account)
        let device = try await store.syncCheckpoint().deviceID
        let blobs = try await Self.grow(store)
        #expect(try Self.totalSize(of: account.folder) > Self.threshold)
        try await store.write { try $0.setSyncMetadata(Data([7]), for: "small") }
        try Self.expectNoPlaintext(in: account.folder)
        #expect(account.key?.count == 32)

        let reopened = try open(&account)
        #expect(try await reopened.syncCheckpoint().deviceID == device)
        #expect(try await reopened.read { try $0.syncMetadata("small") } == Data([7]))
        try await Self.expectIntact(reopened, blobs)
        try await reopened.write { try $0.setSyncMetadata(Data([8]), for: "small") }
        let third = try open(&account)
        #expect(try await third.read { try $0.syncMetadata("small") } == Data([8]))
        try await Self.expectIntact(third, blobs)
        try Self.expectNoPlaintext(in: account.folder)
    }

    @Test("A large encrypted store refuses another account, server or key and stays unchanged")
    func largeMismatched() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var account = try Account(root: root, id: "alice")
        let blobs = try await Self.grow(try open(&account))
        let before = try Self.digests(in: account.folder)
        let original = account.key
        let failure = DatabaseUnavailable(.openFailed)
        #expect(throws: failure) { try open(&account, id: "bob") }
        #expect(throws: failure) { try open(&account, server: URL(string: "https://two.example.invalid")!) }
        account.key = Data(repeating: 3, count: 32)
        #expect(throws: failure) { try open(&account) }
        account.key = nil
        #expect(throws: failure) { try open(&account) }
        #expect(account.key == nil)
        #expect(try Self.digests(in: account.folder) == before)
        account.key = original
        try await Self.expectIntact(try open(&account), blobs)
    }

    @Test("Ordinary accounts keep plain SQLite next to an encrypted account")
    func coexist() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var encrypted = try Account(root: root, id: "alice")
        let plain = try Account(root: root, id: "carol")
        let sealedStore = try open(&encrypted)
        let ordinary = try SQLiteLocalStore(fileURL: plain.url)
        try await ordinary.write { tx in
            try tx.upsertTask(TaskItem(id: "plain", title: Self.marker, createdAt: Date()))
            try tx.setSyncMetadata(Data([1]), for: "plain")
        }
        let blobs = try await Self.grow(sealedStore)
        try await ordinary.write { try $0.setSyncMetadata(Data([2]), for: "plain") }
        try ordinary.closeForUpgrade()

        let plainBytes = try Data(contentsOf: plain.url)
        #expect(plainBytes.starts(with: Data("SQLite format 3\0".utf8)))
        let plainFiles = try Self.files(in: plain.folder)
        #expect(plainFiles.values.contains { $0.range(of: Data(Self.marker.utf8)) != nil })
        try Self.expectNoPlaintext(in: encrypted.folder)

        let reopenedPlain = try SQLiteLocalStore(fileURL: plain.url)
        #expect(try await reopenedPlain.read { try $0.syncMetadata("plain") } == Data([2]))
        #expect(try await reopenedPlain.searchSnapshot("paged plaintext").map(\.id) == ["plain"])
        try await Self.expectIntact(try open(&encrypted), blobs)
        // The encrypted key never opens the ordinary account as encrypted.
        var misdirected = plain
        misdirected.key = encrypted.key
        #expect(throws: DatabaseUnavailable(.openFailed)) { try open(&misdirected) }
        #expect(try await reopenedPlain.read { try $0.syncMetadata("plain") } == Data([2]))
    }

    @Test("An ordinary account above 32 MiB upgrades to encrypted storage with its queue intact")
    func largeUpgrade() async throws {
        let root = try Self.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var account = try Account(root: root, id: "account")
        let edit = PendingOp(
            id: "edit", entity: .task("marker"), field: "description",
            value: Data(#""unsent paged edit""#.utf8), ts: 2_000, device: "d", createdAt: Date())
        let ordinary = try SQLiteLocalStore(fileURL: account.url)
        try await ordinary.write { try $0.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9)) }
        let blobs = try await Self.grow(ordinary)
        try await ordinary.write { _ = try $0.insertPendingOp(edit) }
        try ordinary.closeForUpgrade()
        #expect(try Self.totalSize(of: account.folder) > Self.threshold)
        #expect(try Data(contentsOf: account.url).starts(with: Data("SQLite format 3\0".utf8)))
        let before = try Self.digests(in: account.folder)

        let failure = DatabaseUnavailable(.openFailed)
        #expect(throws: failure) { try open(&account, user: "user") }
        #expect(throws: failure) { try open(&account, id: "another", upgrade: true, user: "user") }
        #expect(throws: failure) { try open(&account, upgrade: true) }
        #expect(account.key == nil)
        #expect(try Self.digests(in: account.folder) == before)

        let upgraded = try open(&account, upgrade: true, user: "user")
        #expect(account.key?.count == 32)
        try Self.expectNoPlaintext(in: account.folder)
        try await upgraded.write { try $0.setSyncMetadata(Data([5]), for: "small") }
        try Self.expectNoPlaintext(in: account.folder)

        let reopened = try open(&account)
        let checkpoint = try await reopened.syncCheckpoint()
        #expect(checkpoint.deviceID == "d" && checkpoint.cursor == 9)
        let ops = try await reopened.read { try $0.pendingOps(.all, limit: nil) }
        #expect(ops.map(\.id) == ["edit"])
        #expect(ops.first?.value == edit.value)
        #expect(try await reopened.read { try $0.syncMetadata("account_user_id") } == Data("user".utf8))
        #expect(try await reopened.read { try $0.syncMetadata("small") } == Data([5]))
        try await Self.expectIntact(reopened, blobs)
        #expect(throws: failure) { try open(&account, server: URL(string: "https://two.example.invalid")!) }
    }
}
#endif
