#if canImport(Darwin)
import Foundation
import GRDB
import OpenTodoModel
import SQLCipher

/// Why ``SQLiteLocalStore/importLegacy(_:expectedUser:)`` refused an image. It names
/// no path and carries no user data.
enum LegacySQLiteImportFailure: Error, Equatable {
    /// Empty, too large, not a SQLite 3 file, or an inconsistent header.
    case malformedImage
    /// A valid SQLite file in a format this import does not take (reserved bytes,
    /// another text encoding, an unknown journal version).
    case unsupportedFormat
    /// SQLite refused to load the image.
    case openFailed
    /// The applied migrations are not an exact prefix of this version's migrations.
    case unknownMigrations
    /// Tables, indexes, triggers, views or pragmas differ from those the migrations create.
    case schemaMismatch
    /// `integrity_check`, `foreign_key_check` or the FTS5 check failed.
    case integrityFailed
    /// No device ID, or not exactly one `sync_state` row.
    case missingDeviceID
    /// No account recorded, an empty expected user, or another user's database.
    case accountMismatch
    /// The `requires_encrypted_sync` marker is missing or has another value.
    case markerMissing
    /// Copying the checked image into the returned queue failed.
    case copyFailed
}

extension SQLiteLocalStore {
    /// A registered ordinary account can be larger than the old in-memory format.
    /// Validate it in place before exporting into a separate encrypted database.
    static func checkedOrdinaryStore(_ url: URL, user: String) throws -> DatabaseQueue {
        var config = configuration(restricted: true)
        config.prepareDatabase { db in try db.execute(sql: "PRAGMA trusted_schema = OFF") }
        let source = try DatabaseQueue(path: url.path, configuration: config)
        try source.read { db in
            try LegacyImage.checkSchema(db)
            try LegacyImage.checkIntegrity(db)
            try LegacyImage.checkContents(db, expectedUser: user, upgradeAccount: true)
        }
        return source
    }

    /// Common to authenticated images and explicit legacy imports. Only pass a
    /// fresh in-memory queue. The caller validates the input before loading it.
    static func loadReadOnlyImage(_ plain: Data, into queue: DatabaseQueue) throws {
        try queue.writeWithoutTransaction { db in
            guard let buffer = sqlite3_malloc64(UInt64(plain.count)) else {
                throw DatabaseUnavailable(.openFailed)
            }
            let pointer = buffer.assumingMemoryBound(to: UInt8.self)
            plain.copyBytes(to: pointer, count: plain.count)
            // FREEONCLOSE transfers ownership even on failure. Copy the read-only
            // image into a normal :memory: database so subsequent writes use its pager.
            let flags = UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_READONLY)
            guard
                sqlite3_deserialize(
                    db.sqliteConnection, "main", pointer, Int64(plain.count),
                    Int64(plain.count), flags) == SQLITE_OK
            else { throw DatabaseUnavailable(.openFailed) }
            // Parse the schema now so an unreadable sqlite_master fails here.
            _ = try Int.fetchOne(db, sql: "SELECT count(*) FROM main.sqlite_master")
        }
    }

    /// One-time bound for the old in-memory Debug import and whole-image AES-GCM reader.
    /// Normal SQLite upgrades stream through SQLCipher and do not have this limit.
    static let legacyImportLimit = 32 * 1024 * 1024

    /// Convert a returning account or an explicitly selected Debug database.
    /// Checks `bytes` entirely in memory and returns a
    /// writable in-memory queue holding a page-for-page copy: every row, the device ID,
    /// the outbox, drafts, sync metadata and the FTS index stay as they were. The
    /// returned queue uses ``configuration(restricted:)`` with `restricted: true`.
    /// Nothing is written to the file system and no sidecar is read.
    ///
    /// Fails closed (``LegacySQLiteImportFailure``) unless all of these hold:
    /// - the header is a consistent SQLite 3 header: UTF-8, no reserved bytes, a page
    ///   size SQLite allows, the file a whole number of pages matching the header's
    ///   page count, and that count valid for the header's change counter;
    /// - the applied GRDB migrations are exactly `v1`…`vN` for some known `vN` (no
    ///   unknown migrations, even index-only ones, and no gaps), and `sqlite_master` (type, name,
    ///   table and SQL of every object) equals what those migrations create on an empty
    ///   database, with the same `user_version`, `application_id` and `auto_vacuum`.
    ///   Anything extra (a view, trigger, `sqlite_stat1`, an attached schema) is refused.
    ///   The schema is compared with `trusted_schema` off and before any row is read;
    /// - `integrity_check` reports `ok`, `foreign_key_check` nothing, and the FTS5
    ///   `integrity-check` passes;
    /// - exactly one `sync_state` row with a non-empty device ID;
    /// - a Debug import has a matching user and encrypted-sync marker. For a registered
    ///   ordinary account, the marker must be absent and any saved user must match.
    ///
    /// The caller guarantees the bytes come from a regular owner-only file with no
    /// sidecars, and handles opt-in, keys, persistence and file replacement.
    ///
    /// Limitations:
    /// - WAL: an image whose header says WAL (versions 2/2) is taken as cleanly closed,
    ///   with every frame checkpointed. The header is set to rollback (1/1) in the copy
    ///   only. Frames lost with a missing `-wal` file cannot be detected here; the
    ///   checks above catch only what leaves the main file inconsistent.
    /// - The schema SQL is compared as text, so a database whose SQL SQLite or GRDB
    ///   wrote differently (an older `ALTER TABLE` rewrite) is refused rather than
    ///   normalised.
    /// - Free pages of the image are copied too (the copy is page for page, no
    ///   `VACUUM`, which could renumber the FTS rowids). They stay in memory and inside
    ///   whatever image the caller seals.
    /// - An older database (`vN` before the latest) is returned as it is; opening it as
    ///   a ``SQLiteLocalStore`` migrates it.
    /// - SQLite cannot back up into an in-memory database of another page size, so an
    ///   image whose page size is not SQLite's default (4096, what the app writes) fails
    ///   with ``LegacySQLiteImportFailure/copyFailed``.
    /// - The caller's `bytes` are not zeroed. The header-checked copy is zeroed after
    ///   loading; SQLite's read-only buffer is freed, not zeroed.
    static func importLegacy(_ bytes: Data, expectedUser: String, upgradeAccount: Bool = false) throws
        -> DatabaseQueue
    {
        var image = try LegacyImage.checkedHeader(bytes)
        guard !expectedUser.isEmpty else { throw LegacySQLiteImportFailure.accountMismatch }

        let source: DatabaseQueue
        do {
            var config = Configuration()
            config.label = "OpenTodoLegacyImport"
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA trusted_schema = OFF")
                try db.execute(sql: "PRAGMA temp_store = MEMORY")
            }
            source = try DatabaseQueue(configuration: config)
        } catch {
            throw LegacySQLiteImportFailure.openFailed
        }
        defer { image.resetBytes(in: 0..<image.count) }
        do {
            try loadReadOnlyImage(image, into: source)
        } catch {
            throw LegacySQLiteImportFailure.openFailed
        }

        try source.read { db in
            try LegacyImage.checkSchema(db)
            try LegacyImage.checkIntegrity(db)
            try LegacyImage.checkContents(db, expectedUser: expectedUser, upgradeAccount: upgradeAccount)
        }

        let destination: DatabaseQueue
        do {
            destination = try DatabaseQueue(configuration: configuration(restricted: true))
            try source.backup(to: destination)
        } catch {
            throw LegacySQLiteImportFailure.copyFailed
        }
        // Writable now: FTS5 checks its index with an INSERT that changes nothing.
        do {
            try destination.inDatabase { db in
                try db.execute(sql: "INSERT INTO tasks_fts (tasks_fts) VALUES ('integrity-check')")
                guard try String.fetchAll(db, sql: "PRAGMA main.quick_check") == ["ok"] else {
                    throw LegacySQLiteImportFailure.integrityFailed
                }
            }
        } catch {
            throw LegacySQLiteImportFailure.integrityFailed
        }
        return destination
    }
}

private enum LegacyImage {
    typealias Failure = LegacySQLiteImportFailure

    static let magic = Data("SQLite format 3\0".utf8)

    /// The header checks, before SQLite sees any byte. Returns a copy whose WAL header
    /// (2/2) is set to rollback (1/1), since an in-memory database cannot use WAL.
    static func checkedHeader(_ bytes: Data) throws -> Data {
        guard bytes.count >= 512, bytes.count <= SQLiteLocalStore.legacyImportLimit else {
            throw Failure.malformedImage
        }
        var image = bytes.withUnsafeBytes { Data($0) }  // A zero-based copy.
        guard image.prefix(16) == magic else { throw Failure.malformedImage }
        func byte(_ offset: Int) -> Int { Int(image[offset]) }
        func uint32(_ offset: Int) -> Int {
            (byte(offset) << 24) | (byte(offset + 1) << 16) | (byte(offset + 2) << 8) | byte(offset + 3)
        }
        let rawPageSize = (byte(16) << 8) | byte(17)
        let pageSize = rawPageSize == 1 ? 65_536 : rawPageSize
        guard pageSize >= 512, pageSize <= 65_536, pageSize & (pageSize - 1) == 0,
            image.count % pageSize == 0
        else { throw Failure.malformedImage }
        // Payload fractions are fixed by the file format.
        guard byte(21) == 64, byte(22) == 32, byte(23) == 32 else { throw Failure.malformedImage }
        let pages = uint32(28)
        guard pages == image.count / pageSize, uint32(24) == uint32(92) else { throw Failure.malformedImage }
        guard byte(20) == 0, uint32(56) == 1 else { throw Failure.unsupportedFormat }
        switch (byte(18), byte(19)) {
        case (1, 1): break
        case (2, 2):
            image[18] = 1
            image[19] = 1
        default: throw Failure.unsupportedFormat
        }
        return image
    }

    struct SchemaObject: Equatable, Comparable {
        let type: String
        let name: String
        let table: String
        let sql: String?

        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.type, lhs.name) < (rhs.type, rhs.name) }
    }

    struct Schema: Equatable {
        let objects: [SchemaObject]
        let userVersion: Int
        let applicationID: Int
        let autoVacuum: Int
        let encoding: String

        init(_ db: Database) throws {
            objects = try Row.fetchAll(db, sql: "SELECT type, name, tbl_name, sql FROM main.sqlite_master").map {
                SchemaObject(type: $0[0], name: $0[1], table: $0[2], sql: $0[3])
            }.sorted()
            userVersion = try Int.fetchOne(db, sql: "PRAGMA main.user_version") ?? -1
            applicationID = try Int.fetchOne(db, sql: "PRAGMA main.application_id") ?? -1
            autoVacuum = try Int.fetchOne(db, sql: "PRAGMA main.auto_vacuum") ?? -1
            encoding = try String.fetchOne(db, sql: "PRAGMA main.encoding") ?? ""
        }
    }

    /// The migrations must be `v1`…`vN`, and the schema exactly what they create.
    static func checkSchema(_ db: Database) throws {
        let applied: [String]
        let schema: Schema
        let attached: [String]
        do {
            let hasMigrations = try Bool.fetchOne(
                db, sql: "SELECT count(*) = 1 FROM main.sqlite_master WHERE type = 'table' AND name = 'grdb_migrations'"
            )
            guard hasMigrations == true else { throw Failure.unknownMigrations }
            applied = try String.fetchAll(db, sql: "SELECT identifier FROM main.grdb_migrations")
            schema = try Schema(db)
            attached = try Row.fetchAll(db, sql: "PRAGMA database_list").map { $0["name"] as String }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.schemaMismatch
        }
        let known = SQLiteSchema.migrationIdentifiers
        guard !applied.isEmpty, applied.count <= known.count, Set(applied).count == applied.count,
            Set(applied) == Set(known.prefix(applied.count))
        else { throw Failure.unknownMigrations }
        guard attached == ["main"] || attached == ["main", "temp"] else { throw Failure.schemaMismatch }

        let expected: Schema
        do {
            let reference = try DatabaseQueue()
            try SQLiteSchema.migrator(deviceID: { "reference" }).migrate(reference, upTo: known[applied.count - 1])
            expected = try reference.read { try Schema($0) }
        } catch {
            throw Failure.schemaMismatch
        }
        guard schema == expected else { throw Failure.schemaMismatch }
    }

    static func checkIntegrity(_ db: Database) throws {
        do {
            guard try String.fetchAll(db, sql: "PRAGMA main.integrity_check") == ["ok"],
                try Row.fetchAll(db, sql: "PRAGMA main.foreign_key_check").isEmpty
            else { throw Failure.integrityFailed }
        } catch {
            throw Failure.integrityFailed
        }
    }

    static func checkContents(_ db: Database, expectedUser: String, upgradeAccount: Bool) throws {
        let deviceIDs: [String?]
        let user: Row?
        let marker: Row?
        do {
            deviceIDs = try String?.fetchAll(db, sql: "SELECT device_id FROM main.sync_state")
            let sql = "SELECT typeof(value) AS type, value FROM main.sync_meta WHERE key = ?"
            user = try Row.fetchOne(db, sql: sql, arguments: ["account_user_id"])
            marker = try Row.fetchOne(db, sql: sql, arguments: ["requires_encrypted_sync"])
        } catch {
            throw Failure.integrityFailed
        }
        guard deviceIDs.count == 1, let id = deviceIDs[0], !id.isEmpty else { throw Failure.missingDeviceID }
        // An ordinary 1.0 account records its verified ID in the registry. Only
        // accounts that learned it later also have an ID inside SQLite. An explicit
        // Debug import still requires both records and the encryption marker.
        if upgradeAccount {
            guard marker == nil else { throw Failure.markerMissing }
            if user == nil { return }
        }
        guard let user, (user["type"] as String?) == "blob", (user["value"] as Data?) == Data(expectedUser.utf8) else {
            throw Failure.accountMismatch
        }
        if upgradeAccount { return }
        guard let marker, (marker["type"] as String?) == "blob", (marker["value"] as Data?) == Data([1]) else {
            throw Failure.markerMissing
        }
    }
}
#endif
