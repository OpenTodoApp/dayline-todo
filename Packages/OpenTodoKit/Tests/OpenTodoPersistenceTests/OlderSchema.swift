import GRDB
@testable import OpenTodoPersistence

/// Rows of an older schema version, written with today's `upsertTask`.
enum OlderSchema {
    /// Runs `body` on a database from before v21, whose `tasks` has no `estimate_minutes`
    /// (issue #68) yet. Today's `upsertTask` writes that column, so it exists only while
    /// `body` runs: afterwards the schema is the older version's again, and v21 adds the
    /// column as it does on a real file.
    static func write(_ db: Database, _ body: (SQLiteTransaction) throws -> Void) throws {
        try db.execute(sql: "ALTER TABLE tasks ADD COLUMN estimate_minutes INTEGER")
        try body(SQLiteTransaction(db: db, faultInjector: nil))
        try db.execute(sql: "ALTER TABLE tasks DROP COLUMN estimate_minutes")
    }
}
