#if DEBUG && canImport(Darwin)
import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import SQLCipher
import Testing
@testable import OpenTodoPersistence

/// Synthetic images only, built and checked in memory: nothing touches the file system.
@Suite("Validated in-memory import of a legacy plaintext SQLite image")
struct LegacySQLiteImportTests {
    private static let user = "user-1"
    private static let now = Fixtures.referenceDate

    // MARK: Building images

    /// A legacy account database as the app wrote it, serialized. `edit` runs last,
    /// outside a transaction, to break one property.
    private static func image(
        user: String? = user, marker: Data? = Data([1]), edit: ((Database) throws -> Void)? = nil
    ) async throws -> (bytes: Data, deviceID: String) {
        let queue = try DatabaseQueue(configuration: SQLiteLocalStore.configuration())
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in
            try tx.upsertTask(TaskItem(id: "t1", title: "Invented zebra errand", createdAt: now))
            try tx.upsertTask(TaskItem(id: "t2", title: "Synthetic second task", createdAt: now))
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: "o1", commandID: "c1", entity: .task("t1"), field: "title", value: json("\"x\""), ts: 1,
                    device: "d", status: .pending, attempts: 0, createdAt: now))
            if let user { try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id") }
            if let marker { try tx.setSyncMetadata(marker, for: "requires_encrypted_sync") }
        }
        let deviceID = try await store.syncCheckpoint().deviceID
        if let edit { try queue.writeWithoutTransaction(edit) }
        return (try fileLike(queue), deviceID)
    }

    /// The main database as a file would hold it. A `:memory:` pager never writes the
    /// change counter or page count into the header, so the image is committed once more
    /// through SQLite's in-memory file (memdb), whose pager does, as on disk.
    private static func fileLike(_ queue: DatabaseQueue) throws -> Data {
        let raw = try serialize(queue)
        let memdb = try DatabaseQueue()
        try memdb.writeWithoutTransaction { db in
            let buffer = try #require(sqlite3_malloc64(UInt64(raw.count)))
            raw.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), count: raw.count)
            let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE)
            let status = sqlite3_deserialize(
                db.sqliteConnection, "main", buffer.assumingMemoryBound(to: UInt8.self), Int64(raw.count),
                Int64(raw.count), flags)
            try #require(status == SQLITE_OK)
            let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
            try db.execute(sql: "PRAGMA user_version = \(version)")
        }
        return try serialize(memdb)
    }

    private static func serialize(_ queue: DatabaseQueue) throws -> Data {
        try queue.inDatabase { db in
            var count: Int64 = 0
            let bytes = try #require(sqlite3_serialize(db.sqliteConnection, "main", &count, 0))
            defer { sqlite3_free(bytes) }
            return Data(bytes: bytes, count: Int(count))
        }
    }

    private static func failure(_ bytes: Data, user: String = user) -> LegacySQLiteImportFailure? {
        do {
            _ = try SQLiteLocalStore.importLegacy(bytes, expectedUser: user)
            return nil
        } catch let failure as LegacySQLiteImportFailure {
            return failure
        } catch {
            return .copyFailed
        }
    }

    private static func pageSize(_ bytes: Data) -> Int {
        let raw = Int(bytes[16]) << 8 | Int(bytes[17])
        return raw == 1 ? 65_536 : raw
    }

    // MARK: Accepted

    @Test("Rows, device ID, outbox, metadata and search survive in a writable in-memory queue")
    func preservesEverything() async throws {
        let (bytes, deviceID) = try await Self.image()
        let queue = try SQLiteLocalStore.importLegacy(bytes, expectedUser: Self.user)
        #expect(queue.path == ":memory:")
        let settings = try await queue.read { db in
            try (Int.fetchOne(db, sql: "PRAGMA temp_store"), Int.fetchOne(db, sql: "PRAGMA secure_delete"))
        }
        #expect(settings.0 == 2)
        #expect(settings.1 == 1)
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        #expect(try await store.syncCheckpoint().deviceID == deviceID)
        #expect(try await store.task("t1")?.title == "Invented zebra errand")
        #expect(try await store.pendingOps(.all, limit: nil).map(\.id) == ["o1"])
        #expect(try await store.searchSnapshot("zebra").map(\.id) == ["t1"])
        let user = try await store.read { try $0.syncMetadata("account_user_id") }
        #expect(user == Data(Self.user.utf8))
        try await store.write { try $0.upsertTask(TaskItem(id: "t3", title: "Added giraffe", createdAt: Self.now)) }
        #expect(try await store.searchSnapshot("giraffe").map(\.id) == ["t3"])
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
    }

    @Test("A cleanly closed WAL image (header 2/2) is taken; other journal versions are not")
    func walHeader() async throws {
        var bytes = try await Self.image().bytes
        bytes[18] = 2
        bytes[19] = 2
        let store = try SQLiteLocalStore(
            writer: SQLiteLocalStore.importLegacy(bytes, expectedUser: Self.user), faultInjector: nil)
        #expect(try await store.searchSnapshot("zebra").map(\.id) == ["t1"])
        bytes[19] = 1
        #expect(Self.failure(bytes) == .unsupportedFormat)
        bytes[18] = 3
        bytes[19] = 3
        #expect(Self.failure(bytes) == .unsupportedFormat)
    }

    @Test("An older database (v1…v10) is taken as it is and migrated when opened")
    func olderPrefix() async throws {
        let queue = try DatabaseQueue()
        try SQLiteSchema.migrator(deviceID: { "device-old" }).migrate(queue, upTo: "v10")
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO sync_meta (key, value) VALUES ('account_user_id', ?), ('requires_encrypted_sync', ?)",
                arguments: [Data(Self.user.utf8), Data([1])])
        }
        let imported = try SQLiteLocalStore.importLegacy(Self.fileLike(queue), expectedUser: Self.user)
        let applied = try await imported.read { try String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations") }
        #expect(applied.count == 10)
        let store = try SQLiteLocalStore(writer: imported, faultInjector: nil)
        #expect(try await store.syncCheckpoint().deviceID == "device-old")
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
    }

    // MARK: Account binding

    @Test("Another user's, an unbound or an empty expected account is refused")
    func account() async throws {
        let bytes = try await Self.image().bytes
        #expect(Self.failure(bytes, user: "user-2") == .accountMismatch)
        #expect(Self.failure(bytes, user: "") == .accountMismatch)
        #expect(Self.failure(try await Self.image(user: nil).bytes) == .accountMismatch)
        let text = try await Self.image(user: nil) { db in
            try db.execute(sql: "INSERT INTO sync_meta (key, value) VALUES ('account_user_id', 'user-1')")
        }
        #expect(Self.failure(text.bytes) == .accountMismatch)
    }

    @Test("A missing or different encrypted-sync marker is refused")
    func marker() async throws {
        #expect(Self.failure(try await Self.image(marker: nil).bytes) == .markerMissing)
        #expect(Self.failure(try await Self.image(marker: Data([2])).bytes) == .markerMissing)
        #expect(Self.failure(try await Self.image(marker: Data([1, 0])).bytes) == .markerMissing)
    }

    @Test("No device ID is refused")
    func deviceID() async throws {
        let bytes = try await Self.image { try $0.execute(sql: "DELETE FROM sync_state") }.bytes
        #expect(Self.failure(bytes) == .missingDeviceID)
    }

    // MARK: Schema and migrations

    @Test(
        "Any object the migrations do not create is refused",
        arguments: [
            "CREATE VIEW extra AS SELECT 1",
            "CREATE TABLE extra (x)",
            "CREATE INDEX extra ON tasks (title)",
            "CREATE TRIGGER extra AFTER INSERT ON tasks BEGIN SELECT 1; END",
            "ANALYZE",
            "DROP TRIGGER tasks_fts_delete",
            "PRAGMA user_version = 7",
            "PRAGMA application_id = 7",
        ])
    func extraObjects(sql: String) async throws {
        let bytes = try await Self.image { try $0.execute(sql: sql) }.bytes
        #expect(Self.failure(bytes) == .schemaMismatch)
    }

    @Test(
        "Unknown migrations (including index-only), missing or gapped migrations are refused",
        arguments: [
            "INSERT INTO grdb_migrations VALUES ('v99')",
            "INSERT INTO grdb_migrations VALUES ('v99-index')",
            "DELETE FROM grdb_migrations WHERE identifier = 'v5'",
            "DELETE FROM grdb_migrations",
            "DROP TABLE grdb_migrations",
        ])
    func migrations(sql: String) async throws {
        let bytes = try await Self.image { try $0.execute(sql: sql) }.bytes
        let failure = Self.failure(bytes)
        #expect(failure == .unknownMigrations || failure == .schemaMismatch)
        #expect(failure != nil)
    }

    // MARK: Header and integrity

    @Test("Non-SQLite, truncated, oversized and inconsistent headers are refused before SQLite reads them")
    func header() async throws {
        let bytes = try await Self.image().bytes
        #expect(Self.failure(Data()) == .malformedImage)
        #expect(Self.failure(Data(repeating: 0, count: 4096)) == .malformedImage)
        #expect(Self.failure(bytes.dropLast(Self.pageSize(bytes))) == .malformedImage)
        #expect(Self.failure(bytes.dropLast(1)) == .malformedImage)
        #expect(Self.failure(bytes + Data(count: Self.pageSize(bytes))) == .malformedImage)
        #expect(Self.failure(Data(count: SQLiteLocalStore.legacyImportLimit + 4096)) == .malformedImage)
        var stale = bytes
        stale[95] &+= 1  // version-valid-for no longer matches the change counter
        #expect(Self.failure(stale) == .malformedImage)
        var reserved = bytes
        reserved[20] = 8
        #expect(Self.failure(reserved) == .unsupportedFormat)
        var encoding = bytes
        encoding[59] = 2
        #expect(Self.failure(encoding) == .unsupportedFormat)
        // A slice that does not start at index 0 is read correctly.
        let sliced = (Data([0, 0, 0]) + bytes).dropFirst(3)
        #expect(Self.failure(sliced) == nil)
    }

    @Test("A damaged table page fails the integrity check")
    func damagedPage() async throws {
        var rootPage = 0
        let bytes = try await Self.image { db in
            rootPage = try Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'pending_ops'") ?? 0
        }.bytes
        try #require(rootPage > 1)
        var damaged = bytes
        damaged[(rootPage - 1) * Self.pageSize(bytes)] = 0x07  // not a b-tree page type
        #expect(Self.failure(damaged) == .integrityFailed)
    }
}
#endif
