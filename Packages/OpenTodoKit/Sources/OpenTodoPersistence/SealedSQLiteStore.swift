#if DEBUG && canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import GRDB
import OpenTodoModel
import SQLite3
import Synchronization

extension SQLiteLocalStore {
    /// For small, disposable encrypted-session accounts only. The database, temporary
    /// tables and rollback journal stay in memory. Persist a single authenticated image.
    /// Key management belongs to the account that owns this folder.
    package static func sealed(
        at url: URL, accountID: String, server: URL,
        loadKey: () throws -> Data?, saveKey: (Data) throws -> Void
    ) throws -> SQLiteLocalStore {
        do {
            return try SealedImage.exclusive(url) {
                let previous = try SealedImage.read(url)
                let key: SymmetricKey
                if let bytes = try loadKey() {
                    guard bytes.count == 32, previous != nil else { throw SealedImage.failure }
                    key = SymmetricKey(data: bytes)
                } else {
                    guard previous == nil else { throw SealedImage.failure }
                    key = SymmetricKey(size: .bits256)
                    try saveKey(key.withUnsafeBytes { Data($0) })
                }
                let context = try JSONEncoder().encode(["dayline.sqlite.v1", accountID, server.absoluteString])
                let image = SealedImage(url: url, key: key, context: context, previous: previous)
                let queue = try DatabaseQueue(configuration: configuration(restricted: true))
                if let previous { try image.restore(previous, into: queue) }
                let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, prepareCommit: image.prepare)
                // Include migrations and the original device ID before returning a new store.
                try queue.read { db in try image.publish(image.seal(db)) }
                return store
            }
        } catch let error as DatabaseUnavailable {
            throw error
        } catch {
            throw SealedImage.failure
        }
    }
}

private final class SealedImage: Sendable {
    static let failure = DatabaseUnavailable(.openFailed)
    // Each write scales with the whole file. Bound transient allocations in this Debug path.
    static let limit = 32 * 1024 * 1024
    let url: URL
    let key: SymmetricKey
    let context: Data
    private let expected: Mutex<SHA256.Digest?>

    init(url: URL, key: SymmetricKey, context: Data, previous: Data?) {
        self.url = url
        self.key = key
        self.context = context
        expected = Mutex(previous.map { CryptoKit.SHA256.hash(data: $0) })
    }

    /// Serialize opening and replacement across sessions. A second opener refreshes
    /// the authenticated file so the first session can no longer overwrite it.
    static func exclusive<T>(_ url: URL, _ body: () throws -> T) throws -> T {
        let fd = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw failure }
        return try body()
    }

    static func read(_ url: URL) throws -> Data? {
        // Never reinterpret or replace a legacy plaintext database or abandoned journal.
        for suffix in ["-wal", "-shm", "-journal"] {
            var info = stat()
            guard lstat(url.path + suffix, &info) == -1, errno == ENOENT else { throw failure }
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw failure
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
            info.st_size > 28, info.st_size <= limit + 28
        else { throw failure }
        return try Data(contentsOf: url)
    }

    func restore(_ bytes: Data, into destination: DatabaseQueue) throws {
        let box = try AES.GCM.SealedBox(combined: bytes)
        let plain = try AES.GCM.open(box, using: key, authenticating: context)
        let source = try DatabaseQueue(configuration: SQLiteLocalStore.configuration(restricted: true))
        try source.writeWithoutTransaction { db in
            guard let buffer = sqlite3_malloc64(UInt64(plain.count)) else { throw Self.failure }
            let pointer = buffer.assumingMemoryBound(to: UInt8.self)
            plain.copyBytes(to: pointer, count: plain.count)
            // FREEONCLOSE transfers ownership even on failure. Copy the read-only
            // image into a normal :memory: database so subsequent writes use its pager.
            let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY)
            guard
                sqlite3_deserialize(
                    db.sqliteConnection, "main", pointer, Int64(plain.count),
                    Int64(plain.count), flags) == SQLITE_OK
            else { throw Self.failure }
        }
        try source.backup(to: destination)
    }

    func seal(_ db: Database) throws -> Data {
        guard let pages = try Int.fetchOne(db, sql: "PRAGMA main.page_count"),
            let pageSize = try Int.fetchOne(db, sql: "PRAGMA main.page_size"),
            pageSize > 0, pages > 0, pages <= Self.limit / pageSize
        else { throw Self.failure }
        var count: Int64 = 0
        guard let bytes = sqlite3_serialize(db.sqliteConnection, "main", &count, 0) else { throw Self.failure }
        defer { sqlite3_free(bytes) }
        guard count == pages * pageSize else { throw Self.failure }
        let plain = Data(bytesNoCopy: bytes, count: Int(count), deallocator: .none)
        guard let sealed = try AES.GCM.seal(plain, using: key, authenticating: context).combined
        else { throw Self.failure }
        return sealed
    }

    /// Serialize while SQLite allows queries. The last observer publishes only at
    /// the commit hook. A failed replacement vetoes the in-memory transaction.
    func prepare(_ db: Database) throws {
        let bytes = try seal(db)
        db.add(
            transactionObserver: Commit {
                do {
                    try Self.exclusive(self.url) { try self.publish(bytes) }
                } catch {
                    throw Self.failure
                }
            }, extent: .nextTransaction)
    }

    private final class Commit: TransactionObserver {
        let publish: () throws -> Void

        init(_ publish: @escaping () throws -> Void) { self.publish = publish }
        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { false }
        func databaseDidChange(with event: DatabaseEvent) {}
        func databaseWillCommit() throws { try publish() }
        func databaseDidCommit(_ db: Database) {}
        func databaseDidRollback(_ db: Database) {}
    }

    /// Caller holds the folder lock. Only complete ciphertext reaches the file system.
    func publish(_ bytes: Data) throws {
        let current = try Self.read(url).map { CryptoKit.SHA256.hash(data: $0) }
        try expected.withLock { digest in
            guard current == digest else { throw Self.failure }
            let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            let fd = open(temp.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else { throw Self.failure }
            defer { unlink(temp.path) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
            guard rename(temp.path, url.path) == 0 else { throw Self.failure }
            digest = CryptoKit.SHA256.hash(data: bytes)
        }
    }
}
#endif
