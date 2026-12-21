#if canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import GRDB
import OpenTodoModel
import SQLite3
import Synchronization

extension SQLiteLocalStore {
    /// For encrypted accounts within the image size limit. The database, temporary
    /// tables and rollback journal stay in memory. Persist a single authenticated image.
    /// Key management belongs to the account that owns this folder.
    package static func sealed(
        at url: URL, accountID: String, server: URL,
        legacySHA256: String? = nil, expectedUser: String? = nil, upgradeAccount: Bool = false,
        loadKey: () throws -> Data?, saveKey: (Data) throws -> Void
    ) throws -> SQLiteLocalStore {
        do {
            return try SealedImage.exclusive(url) {
                let stored = try loadKey()
                let registered =
                    upgradeAccount && legacySHA256 == nil
                    && url.lastPathComponent == "store.sqlite"
                    && url.deletingLastPathComponent().lastPathComponent == accountID
                    && !accountID.isEmpty && expectedUser?.isEmpty == false && !server.absoluteString.isEmpty
                if registered, stored == nil {
                    try SealedImage.finishOrdinaryWAL(at: url)
                }
                let previous = try SealedImage.read(url)
                let context = try JSONEncoder().encode(["dayline.sqlite.v1", accountID, server.absoluteString])
                let creation = InitialKey.prefix(context)
                let staged = stored.flatMap { InitialKey.isStaged($0) ? $0 : nil }
                if let previous, previous.starts(with: Data("SQLite format 3\0".utf8)) {
                    // A creation marker never authorizes reading a plaintext file.
                    guard staged == nil, let expectedUser, !expectedUser.isEmpty,
                        legacySHA256 != nil || registered,
                        !accountID.isEmpty, !server.absoluteString.isEmpty
                    else { throw SealedImage.failure }
                    return try migrateLegacy(
                        previous, at: url, user: expectedUser, digest: legacySHA256, context: context,
                        stored: stored, loadKey: loadKey, saveKey: saveKey)
                }
                let key: SymmetricKey
                // The staged first key, until an authenticated image exists under it.
                var initial: Data?
                if let staged {
                    // Interrupted first open: bound to this account and server, never to an import.
                    guard staged.starts(with: creation), previous != nil || legacySHA256 == nil else {
                        throw SealedImage.failure
                    }
                    initial = staged
                    key = SymmetricKey(data: staged.suffix(32))
                } else if let stored {
                    // An established or import key never recreates a missing file.
                    guard previous != nil, stored.count == 32 || SealedImage.isPending(stored) else {
                        throw SealedImage.failure
                    }
                    key = SymmetricKey(data: stored.suffix(32))
                } else {
                    guard previous == nil, legacySHA256 == nil else { throw SealedImage.failure }
                    key = SymmetricKey(size: .bits256)
                    let marker = creation + key.withUnsafeBytes { Data($0) }
                    try saveKey(marker)
                    initial = marker
                }
                // Publish nothing until the key item returns exactly the staged key.
                if let initial, try loadKey() != initial { throw SealedImage.failure }
                let image = SealedImage(url: url, key: key, context: context, previous: previous)
                let queue = try DatabaseQueue(configuration: configuration(restricted: true))
                if let previous {
                    try image.restore(previous, into: queue)
                    // A crash between rename and promotion leaves the key staged. Only an
                    // authenticated, readable image can finish this step without the flag.
                    if let stored, SealedImage.isPending(stored) || initial != nil {
                        let raw = Data(stored.suffix(32))
                        try saveKey(raw)
                        guard try loadKey() == raw else { throw SealedImage.failure }
                    }
                }
                let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, prepareCommit: image.prepare)
                // Include migrations and the original device ID before returning a new store.
                let sealed = try queue.read { db in try image.seal(db) }
                try image.publish(sealed)
                if previous == nil, let initial {
                    // Promote the first key only once the file on disk authenticates under it.
                    guard let written = try SealedImage.read(url), written == sealed else {
                        throw SealedImage.failure
                    }
                    try image.restore(written, into: DatabaseQueue(configuration: configuration(restricted: true)))
                    let raw = Data(initial.suffix(32))
                    try saveKey(raw)
                    guard try loadKey() == raw else { throw SealedImage.failure }
                }
                return store
            }
        } catch let error as DatabaseUnavailable {
            throw error
        } catch {
            throw SealedImage.failure
        }
    }

    /// The very first key of a new sealed store, staged in the key item until the first
    /// image is published and authenticates. Distinct from the legacy import marker.
    private enum InitialKey {
        static let marker = Data("dayline.sqlite.create.v1".utf8)

        static func prefix(_ context: Data) -> Data { marker + Data(CryptoKit.SHA256.hash(data: context)) }

        static func isStaged(_ bytes: Data) -> Bool {
            bytes.count == marker.count + 64 && bytes.starts(with: marker)
        }
    }

    /// Called only under the account directory lock, on an explicitly selected legacy
    /// image. There is no plaintext fallback for an account with an established key.
    private static func migrateLegacy(
        _ bytes: Data, at url: URL, user: String, digest: String?, context: Data,
        stored: Data?, loadKey: () throws -> Data?, saveKey: (Data) throws -> Void
    ) throws -> SQLiteLocalStore {
        let hash = Data(CryptoKit.SHA256.hash(data: bytes))
        if let digest, hash.map({ String(format: "%02x", $0) }).joined() != digest { throw SealedImage.failure }
        let binding = try JSONEncoder().encode([context, Data(user.utf8), hash])
        let prefix = SealedImage.pending + Data(CryptoKit.SHA256.hash(data: binding))
        let key: SymmetricKey
        if let stored {
            guard SealedImage.isPending(stored), stored.starts(with: prefix) else { throw SealedImage.failure }
            key = SymmetricKey(data: stored.suffix(32))
        } else {
            key = SymmetricKey(size: .bits256)
        }
        let queue = try importLegacy(bytes, expectedUser: user, upgradeAccount: digest == nil)
        if digest == nil {
            // Conversion of a registered ordinary account. Preserve the cursor and all
            // pending ops. Only the authenticated unlock can open old placeholders.
            try queue.write { db in
                let tx = SQLiteTransaction(db: db, faultInjector: nil, sealed: true)
                try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id")
                try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
                try tx.setSyncMetadata(Data([1]), for: "open_encrypted_registers")
            }
        }
        let image = SealedImage(url: url, key: key, context: context, previous: bytes)
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, prepareCommit: image.prepare)
        let sealed = try queue.read { try image.seal($0) }
        // Verify that the normal opener can authenticate and read the replacement before
        // touching the source file. Never write a second plaintext copy.
        try image.restore(sealed, into: DatabaseQueue(configuration: configuration(restricted: true)))
        let raw = key.withUnsafeBytes { Data($0) }
        let pending = prefix + raw
        if stored == nil { try saveKey(pending) }
        guard try loadKey() == pending else { throw SealedImage.failure }
        try image.publish(sealed)
        guard try SealedImage.read(url) == sealed else { throw SealedImage.failure }
        try saveKey(raw)
        guard try loadKey() == raw else { throw SealedImage.failure }
        return store
    }
}

private final class SealedImage: Sendable {
    static let failure = DatabaseUnavailable(.openFailed)
    // Stored in the device-only database key item during conversion. Accept the
    // old file only with its original account, server, user and exact fingerprint.
    static let pending = Data("dayline.sqlite.import.v1".utf8)

    static func isPending(_ bytes: Data) -> Bool {
        bytes.count == pending.count + 64 && bytes.starts(with: pending)
    }

    // Each write scales with the whole file. Bound transient allocations for large databases.
    static let limit = SQLiteLocalStore.legacyImportLimit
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

    /// Only for a registered, previously ordinary database. SQLite must checkpoint
    /// its own log and obtain exclusive access. Never remove sidecars ourselves.
    static func finishOrdinaryWAL(at url: URL) throws {
        var hasSidecars = false
        for suffix in ["-wal", "-shm", "-journal"] {
            var info = stat()
            if lstat(url.path + suffix, &info) == -1, errno == ENOENT { continue }
            guard suffix != "-journal", info.st_mode & S_IFMT == S_IFREG,
                info.st_uid == geteuid(), info.st_nlink == 1
            else { throw failure }
            hasSidecars = true
        }
        guard hasSidecars else { return }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_nlink == 1, info.st_uid == geteuid(), info.st_size >= 512, info.st_size <= limit
        else { throw failure }
        // Apple container paths can start with /var, a link to /private/var.
        // Resolve only the parent. SQLite still rejects a linked final component.
        guard let directory = realpath(url.deletingLastPathComponent().path, nil) else { throw failure }
        defer { free(directory) }
        let path = String(cString: directory) + "/" + url.lastPathComponent
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK,
            sqlite3_exec(db, "PRAGMA trusted_schema = OFF", nil, nil, nil) == SQLITE_OK
        else { throw failure }
        var persist: Int32 = 0
        guard sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist) == SQLITE_OK else {
            throw failure
        }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "PRAGMA journal_mode = DELETE", -1, &statement, nil) == SQLITE_OK,
            sqlite3_step(statement) == SQLITE_ROW, let mode = sqlite3_column_text(statement, 0),
            String(cString: mode) == "delete", sqlite3_step(statement) == SQLITE_DONE
        else { throw failure }
    }

    static func read(_ url: URL) throws -> Data? {
        try withImage(url) { file, size in
            guard let bytes = try file.read(upToCount: size + 1), bytes.count == size else { throw failure }
            return bytes
        }
    }

    // The writer only needs to check that the old authenticated bytes are still
    // there. Keep at most one chunk of the previous image alongside the new one.
    static func fingerprint(_ url: URL) throws -> SHA256.Digest? {
        try withImage(url) { file, size in
            var hash = CryptoKit.SHA256()
            var buffer = [UInt8](repeating: 0, count: min(size, 256 * 1024))
            try buffer.withUnsafeMutableBytes { bytes in
                var remaining = size
                while true {
                    let count = Darwin.read(file.fileDescriptor, bytes.baseAddress, bytes.count)
                    if count == -1, errno == EINTR { continue }
                    guard count >= 0, count <= remaining else { throw failure }
                    if count == 0 { break }
                    hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[..<count]))
                    remaining -= count
                }
                guard remaining == 0 else { throw failure }
            }
            return hash.finalize()
        }
    }

    private static func withImage<T>(_ url: URL, body: (FileHandle, Int) throws -> T) throws -> T? {
        // A live or abandoned journal may contain newer changes than the main file.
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
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        var actual = stat()
        guard fstat(fd, &actual) == 0, info.st_dev == actual.st_dev, info.st_ino == actual.st_ino,
            info.st_size == actual.st_size, actual.st_nlink == 1
        else { throw failure }
        return try body(FileHandle(fileDescriptor: fd, closeOnDealloc: false), Int(actual.st_size))
    }

    func restore(_ bytes: Data, into destination: DatabaseQueue) throws {
        let box = try AES.GCM.SealedBox(combined: bytes)
        let plain = try AES.GCM.open(box, using: key, authenticating: context)
        let source = try DatabaseQueue(configuration: SQLiteLocalStore.configuration(restricted: true))
        try SQLiteLocalStore.loadReadOnlyImage(plain, into: source)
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
        // FTS5 can hold new terms outside the serialized pages until commit. A
        // savepoint flushes those terms while the outer write can still roll back.
        try db.execute(sql: "SAVEPOINT sealed_index; RELEASE sealed_index")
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
        let current = try Self.fingerprint(url)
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
