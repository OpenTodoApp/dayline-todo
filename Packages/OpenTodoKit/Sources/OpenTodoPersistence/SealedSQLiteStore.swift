#if canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import GRDB
import OpenTodoModel
import SQLCipher
import Synchronization

extension SQLiteLocalStore {
    /// Only encrypted accounts enter this path. Ordinary pools never receive a key.
    package static func sealed(
        at url: URL, accountID: String, server: URL,
        legacySHA256: String? = nil, expectedUser: String? = nil, upgradeAccount: Bool = false,
        loadKey: () throws -> Data?, saveKey: (Data) throws -> Void
    ) throws -> SQLiteLocalStore {
        do {
            return try SealedImage.exclusive(url) {
                guard !accountID.isEmpty, !server.absoluteString.isEmpty else { throw SealedImage.failure }
                let context = try JSONEncoder().encode(["dayline.sqlite.v1", accountID, server.absoluteString])
                let stored = try loadKey()
                let registered =
                    upgradeAccount && legacySHA256 == nil
                    && url.lastPathComponent == "store.sqlite"
                    && url.deletingLastPathComponent().lastPathComponent == accountID
                    && expectedUser?.isEmpty == false
                if registered, stored == nil {
                    try SealedImage.finishOrdinaryWAL(at: url)
                }
                let format = try SealedImage.format(url, established: stored?.count == 32)
                let initial = InitialKey.prefix(context)
                var source: DatabaseQueue?
                var original: SHA256.Digest?
                var stage: Data?
                var upgradeUser: String?
                let raw: Data
                switch format {
                case .missing:
                    guard legacySHA256 == nil else { throw SealedImage.failure }
                    if let stored {
                        guard InitialKey.isStaged(stored), stored.starts(with: initial) else {
                            throw SealedImage.failure
                        }
                        raw = stored.suffix(32)
                    } else {
                        raw = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                        stage = initial + raw
                    }
                case .ordinary:
                    guard let user = expectedUser, !user.isEmpty, registered || legacySHA256 != nil,
                        stored == nil || stored.map(SealedImage.isPending) == true,
                        let hash = try SealedImage.fingerprint(url)
                    else { throw SealedImage.failure }
                    original = hash
                    let binding = try JSONEncoder().encode([context, Data(user.utf8), Data(hash)])
                    let prefix = SealedImage.pending + Data(CryptoKit.SHA256.hash(data: binding))
                    if let stored {
                        guard stored.starts(with: prefix) else { throw SealedImage.failure }
                        raw = stored.suffix(32)
                    } else {
                        raw = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                        stage = prefix + raw
                    }
                    if let legacySHA256 {
                        guard hash.map({ String(format: "%02x", $0) }).joined() == legacySHA256,
                            let bytes = try SealedImage.read(url)
                        else { throw SealedImage.failure }
                        source = try importLegacy(bytes, expectedUser: user)
                    } else {
                        source = try checkedOrdinaryStore(url, user: user)
                        upgradeUser = user
                    }
                case .v1, .paged:
                    guard let stored,
                        stored.count == 32 || SealedImage.isPending(stored)
                            || (InitialKey.isStaged(stored) && stored.starts(with: initial))
                    else { throw SealedImage.failure }
                    raw = stored.suffix(32)
                    if format == .v1 {
                        guard let bytes = try SealedImage.read(url) else { throw SealedImage.failure }
                        original = CryptoKit.SHA256.hash(data: bytes)
                        let box = try AES.GCM.SealedBox(combined: bytes)
                        let plain = try AES.GCM.open(box, using: SymmetricKey(data: raw), authenticating: context)
                        let queue = try DatabaseQueue(configuration: configuration(restricted: true))
                        try loadReadOnlyImage(plain, into: queue)
                        source = queue
                    }
                }

                let key = pageKey(raw, context: context)
                if let stage {
                    try saveKey(stage)
                    guard try loadKey() == stage else { throw SealedImage.failure }
                }
                if format != .paged {
                    try SealedImage.install(at: url, key: key, source: source, original: original, user: upgradeUser)
                }
                let queue = try SealedImage.open(url, key: key)
                let writer = try SealedImage.Writer(url: url, queue: queue)
                let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, checkWriter: writer.check)
                // Include changes made by migrations before the store becomes accessible.
                try writer.refresh()
                if stored?.count != 32 {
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

    /// The account and server were authenticated data in v1. Derive a separate
    /// SQLCipher raw key bound to both, keeping the Keychain item stable on upgrade.
    static func pageKey(_ raw: Data, context: Data) -> Data {
        let key = HKDF<CryptoKit.SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: raw), salt: Data("dayline.sqlite.sqlcipher.v1".utf8),
            info: context, outputByteCount: 32)
        return key.withUnsafeBytes { bytes in
            Data(("x'" + bytes.map { String(format: "%02x", $0) }.joined() + "'").utf8)
        }
    }

    static func pageConfiguration(_ key: Data) -> Configuration {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.usePassphrase(key)
            guard try String.fetchOne(db, sql: "PRAGMA cipher_version")?.hasPrefix("4.") == true else {
                throw SealedImage.failure
            }
        }
        return configuration(restricted: true, initial: config)
    }

    private enum InitialKey {
        static let marker = Data("dayline.sqlite.create.v1".utf8)

        static func prefix(_ context: Data) -> Data { marker + Data(CryptoKit.SHA256.hash(data: context)) }

        static func isStaged(_ bytes: Data) -> Bool {
            bytes.count == marker.count + 64 && bytes.starts(with: marker)
        }
    }
}

private enum SealedImage {
    static let failure = DatabaseUnavailable(.openFailed)
    static let pending = Data("dayline.sqlite.import.v1".utf8)

    static func isPending(_ bytes: Data) -> Bool {
        bytes.count == pending.count + 64 && bytes.starts(with: pending)
    }

    enum Format { case missing, ordinary, v1, paged }

    struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let modified: time_t
        let nanoseconds: Int
        let size: off_t
    }

    static func identity(_ url: URL) throws -> Identity {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_nlink == 1, info.st_uid == geteuid()
        else { throw failure }
        return Identity(
            device: info.st_dev, inode: info.st_ino, modified: info.st_mtimespec.tv_sec,
            nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size)
    }

    /// Reject a stale connection before its first mutation. SQLite tracks commits by
    /// other connections. Inode and time checks also catch external file replacement
    /// or in-place edits. SQLCipher authenticates the pages themselves when read.
    final class Writer: Sendable {
        private let url: URL
        private let version: Int
        private let expected: Mutex<Identity?>

        init(url: URL, queue: DatabaseQueue) throws {
            self.url = url
            guard let version = try queue.read({ try Int.fetchOne($0, sql: "PRAGMA data_version") }) else {
                throw failure
            }
            self.version = version
            expected = Mutex(try identity(url))
        }

        func refresh() throws {
            let current = try identity(url)
            try expected.withLock { old in
                guard current.device == old?.device, current.inode == old?.inode else { throw failure }
                old = current
            }
        }

        func check(_ db: Database) throws {
            let current = try identity(url)
            guard expected.withLock({ $0 == current }),
                try Int.fetchOne(db, sql: "PRAGMA data_version") == version
            else { throw failure }
            let update: @Sendable (Database) -> Void = { [self] _ in
                do { try refresh() } catch { expected.withLock { $0 = nil } }
            }
            db.afterNextTransaction(onCommit: update, onRollback: update)
        }
    }

    /// A v1 AES-GCM image has 28 extra bytes. SQLCipher files are whole pages.
    /// Recognition only chooses a reader. Both encrypted formats must authenticate.
    static func format(_ url: URL, established: Bool) throws -> Format {
        var info = stat()
        let journal = url.path + "-journal"
        let hasJournal = lstat(journal, &info) == 0
        if hasJournal { _ = try identity(URL(fileURLWithPath: journal)) }
        // For an established database let SQLite own all file descriptors.
        // Closing a separate descriptor could release a sibling connection's POSIX locks.
        if established {
            let file = try identity(url)
            for suffix in ["-wal", "-shm"] {
                guard lstat(url.path + suffix, &info) == -1, errno == ENOENT else { throw failure }
            }
            if file.size >= 4096, file.size % 4096 == 0 { return .paged }
            guard !hasJournal, file.size > 28, file.size % 512 == 28 else { throw failure }
            return .v1
        }
        let result =
            try withImage(url, allowJournal: true) { file, size -> Format in
                guard let header = try file.read(upToCount: 16) else { throw failure }
                if header == Data("SQLite format 3\0".utf8) { return .ordinary }
                if size % 512 == 28 { return .v1 }
                guard size % 4096 == 0 else { throw failure }
                return .paged
            } ?? .missing
        guard !hasJournal || result == .paged else { throw failure }
        return result
    }

    static func open(_ url: URL, key: Data) throws -> DatabaseQueue {
        let queue = try DatabaseQueue(
            path: url.path, configuration: SQLiteLocalStore.pageConfiguration(key))
        // Touch an authenticated page before migrations, including on interrupted promotion.
        try queue.read { db in
            guard try Int.fetchOne(db, sql: "SELECT count(*) FROM sqlite_master WHERE name='sync_state'") == 1
            else { throw failure }
        }
        return queue
    }

    /// Build a separate encrypted database in the same folder. Only publish it after
    /// reopening with its key, including migrations and validating the data and FTS index.
    static func install(
        at url: URL, key: Data, source: DatabaseQueue?, original: SHA256.Digest?, user: String?
    ) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let fd = Darwin.open(temp.path, O_RDWR | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw failure }
        defer {
            close(fd)
            unlink(temp.path)
            unlink(temp.path + "-journal")
        }
        if let source {
            try source.writeWithoutTransaction { db in
                // Bind both arguments so neither a filename nor a key appears in SQL text.
                try db.execute(sql: "ATTACH DATABASE ? AS converted KEY ?", arguments: [temp.path, key])
                try db.execute(sql: "SELECT sqlcipher_export('converted')")
                try db.execute(sql: "DETACH DATABASE converted")
            }
            try source.close()
        }
        let queue = try DatabaseQueue(
            path: temp.path, configuration: SQLiteLocalStore.pageConfiguration(key))
        try SQLiteLocalStore.migrate(queue)
        try queue.write { db in
            if let user {
                let tx = SQLiteTransaction(db: db, faultInjector: nil, sealed: true)
                try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id")
                try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
                try tx.setSyncMetadata(Data([1]), for: "open_encrypted_registers")
            }
            try db.execute(sql: "INSERT INTO tasks_fts (tasks_fts) VALUES ('integrity-check')")
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                try Row.fetchAll(db, sql: "PRAGMA foreign_key_check").isEmpty
            else { throw failure }
        }
        try queue.close()
        try open(temp, key: key).close()
        guard fsync(fd) == 0, try fingerprint(url) == original, rename(temp.path, url.path) == 0 else {
            throw failure
        }
    }

    /// Serialize creation and conversion across sessions. SQLite locks ordinary writes.
    static func exclusive<T>(_ url: URL, _ body: () throws -> T) throws -> T {
        let fd = Darwin.open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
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
            info.st_nlink == 1, info.st_uid == geteuid(), info.st_size >= 512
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
            guard size <= SQLiteLocalStore.legacyImportLimit + 28,
                let bytes = try file.read(upToCount: size + 1), bytes.count == size
            else { throw failure }
            return bytes
        }
    }

    // Only during conversion. Bound the scratch buffer even for large ordinary stores.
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

    private static func withImage<T>(_ url: URL, allowJournal: Bool = false, body: (FileHandle, Int) throws -> T) throws
        -> T?
    {
        // A live or abandoned journal may contain newer changes than the main file.
        for suffix in ["-wal", "-shm", "-journal"] {
            var info = stat()
            if allowJournal && suffix == "-journal" { continue }
            guard lstat(url.path + suffix, &info) == -1, errno == ENOENT else { throw failure }
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw failure
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1,
            info.st_size > 28
        else { throw failure }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        var actual = stat()
        guard fstat(fd, &actual) == 0, info.st_dev == actual.st_dev, info.st_ino == actual.st_ino,
            info.st_size == actual.st_size, actual.st_nlink == 1
        else { throw failure }
        return try body(FileHandle(fileDescriptor: fd, closeOnDealloc: false), Int(actual.st_size))
    }
}
#endif
