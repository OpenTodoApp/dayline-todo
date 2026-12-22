import Foundation
import GRDB
import Testing
@testable import OpenTodoPersistence

@Suite("Restricted account SQLite storage")
struct RestrictedSQLiteTests {
    @Test("The pool keeps temporary tables in memory on both readers and the writer")
    func poolSettings() async throws {
        let url = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pool = try DatabasePool(path: url.path, configuration: SQLiteLocalStore.configuration(restricted: true))
        try await pool.write { db throws in
            #expect(try Int.fetchOne(db, sql: "PRAGMA temp_store") == 2)
            #expect(try Int.fetchOne(db, sql: "PRAGMA secure_delete") == 1)
            #expect(try Int.fetchOne(db, sql: "PRAGMA journal_size_limit") == 0)
        }
        try await pool.read { db throws in
            #expect(db.configuration.readonly)
            #expect(try Int.fetchOne(db, sql: "PRAGMA temp_store") == 2)
        }
    }

    @Test("Reopening retains the device and the pending encrypted-account marker")
    func reopen() async throws {
        let url = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = try SQLiteLocalStore(restrictedFileURL: url)
        let checkpoint = try await first.syncCheckpoint()
        try await first.write { try $0.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
        let second = try SQLiteLocalStore(restrictedFileURL: url)
        #expect(try await second.syncCheckpoint().deviceID == checkpoint.deviceID)
        let marker = try await second.read { try $0.syncMetadata("requires_encrypted_sync") }
        #expect(marker == Data([1]))
    }
}
