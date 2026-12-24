import Foundation
import GRDB
import OpenTodoModel

/// One of the lists a combined, multi-server view reads from an account that is not open
/// (issue #58).
package enum ServerListQuery: Sendable {
    case today
    case inbox
    case upcoming
    case assigned
    case search(String)
}

/// One list of an inactive, ordinary (not end-to-end encrypted) account, read once from its
/// database file, with what `WorkspaceScope` needs to filter it.
package struct ServerListSnapshot: Sendable {
    /// The stored workspace directory, in its stored order; empty before the first exchange
    /// that listed one.
    package let workspaces: [Workspace]
    /// Every project that is not deleted, archived ones included.
    package let projects: [Project]
    /// The whole account's rows, not filtered by workspace, in the list's order.
    package let rows: ServerListRows
    package var tasks: [TaskItem] { rows.tasks }
    /// Every visible ancestor of `tasks`, whether or not `tasks` lists it too.
    package let parents: [TaskID: TaskItem]

    package let lastSyncedAt: Date?
    package let nextDay: Date

    /// Reads `query` in one transaction on a read-only connection that is closed before
    /// this returns. The file is never created, migrated or written.
    ///
    /// - Parameters:
    ///   - userID: The account's verified ID on its server. The file must record exactly it.
    ///   - now: The current instant, before applying this account’s day start.
    /// - Throws: `CancellationError` when superseded. ``DatabaseUnavailable`` for a
    ///   missing or unreadable file, another or no recorded user, an encrypted account or
    ///   value, another schema version, or a value that cannot be decoded.
    package static func read(
        fileURL: URL, userID: String, query: ServerListQuery, now: Date, calendar: Calendar
    ) async throws -> ServerListSnapshot {
        try Task.checkCancellation()
        do {
            var configuration = SQLiteLocalStore.configuration(restricted: true)
            configuration.readonly = true
            configuration.label = "ServerListSnapshot"
            let queue = try DatabaseQueue(path: fileURL.path, configuration: configuration)
            defer { try? queue.close() }
            // GRDB cancels the running statement when a newer search supersedes this one.
            // This queue is private to the snapshot, so no other reader is interrupted.
            let snapshot = try await queue.read { db in
                try checkSchema(db)
                try checkAccount(db, userID: userID)
                try checkPlaintext(db)
                let start = try dayStart(db)
                let rows = try tasks(
                    db, query: query, userID: userID, now: start.accountTime(now, in: calendar), calendar: calendar)
                return ServerListSnapshot(
                    workspaces: try workspaces(db), projects: try SQLiteQueries.visibleProjects(db), rows: rows,
                    parents: try parents(db, of: rows.tasks),
                    lastSyncedAt: try SQLiteQueries.syncCheckpoint(db).lastSyncedAt,
                    nextDay: start.interval(containing: now, in: calendar).upperBound)
            }
            try Task.checkCancellation()
            return snapshot
        } catch let error as DatabaseUnavailable {
            throw error
        } catch {
            try Task.checkCancellation()
            // The underlying failure can name a path or a value and is not passed on.
            throw DatabaseUnavailable(.openFailed)
        }
    }

    /// Whether the outbox of the file holds a change to send. For an account that is not open, so
    /// that one with nothing to send is not opened for it. The connection is read-only and closed
    /// before this returns, and nothing is migrated: any schema has the outbox.
    ///
    /// - Returns: `false` also when the file is missing, cannot be read, records another user or
    ///   belongs to an encrypted account.
    package static func hasSendableOps(fileURL: URL, userID: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        var configuration = SQLiteLocalStore.configuration(restricted: true)
        configuration.readonly = true
        configuration.label = "ServerOutboxCheck"
        guard let queue = try? DatabaseQueue(path: fileURL.path, configuration: configuration) else { return false }
        defer { try? queue.close() }
        let found = try? await queue.read { db in
            try checkAccount(db, userID: userID)
            return try !SQLiteQueries.pendingOps(db, filter: .sendable, limit: 1).isEmpty
        }
        return found ?? false
    }

    // MARK: - Checks

    /// Exactly this version's schema (a newer index-only migration is no difference): an
    /// older file is migrated only when its account is opened.
    private static func checkSchema(_ db: Database) throws {
        let migrator = SQLiteSchema.migrator(deviceID: { "" })
        guard try !SQLiteSchema.isSuperseded(db, by: migrator) else { throw DatabaseUnavailable(.newerSchema) }
        // A v19 account still has every column. SQLite scans for candidates until
        // the next ordinary open installs the optional indexes.
        let required = SQLiteSchema.migrationIdentifiers.filter { !SQLiteSchema.isIndexOnly($0) }
        guard try migrator.appliedIdentifiers(db).isSuperset(of: required) else {
            throw DatabaseUnavailable(.openFailed)
        }
    }

    private static func checkAccount(_ db: Database, userID: String) throws {
        guard !userID.isEmpty, try metadata(db, "account_user_id") == Data(userID.utf8) else {
            throw DatabaseUnavailable(.openFailed)
        }
        // Whatever their value: an ordinary account has neither.
        for marker in ["requires_encrypted_sync", "open_encrypted_registers"] {
            guard try metadata(db, marker) == nil else { throw DatabaseUnavailable(.openFailed) }
        }
    }

    /// No live task or project holds a value of an encrypted account. SQL finds the
    /// candidates; ``EncryptedValue`` decides. A location is stored as JSON, so its
    /// ciphertext begins after a quotation mark.
    static let envelopeCandidates = """
        SELECT title, notes, CASE WHEN location GLOB '"enc:v[0-9]*:*' THEN substr(location, 2) END
        FROM tasks WHERE \(SQLiteSchema.v20TaskCandidate)
        UNION ALL
        SELECT name, NULL, NULL FROM projects WHERE \(SQLiteSchema.v20ProjectCandidate)
        """

    private static func checkPlaintext(_ db: Database) throws {
        // A false positive in one field must not mask another.
        let candidates = try Row.fetchCursor(db, sql: envelopeCandidates)
        while let row = try candidates.next() {
            for index in 0..<3 {
                let value = try row.decode(String?.self, atIndex: index)
                guard !EncryptedValue.isEncrypted(value) else { throw DatabaseUnavailable(.openFailed) }
            }
        }
    }

    private static func dayStart(_ db: Database) throws -> DayStart {
        let sql = """
            SELECT value FROM field_registers
            WHERE entity = 'user_prefs' AND entity_id = 'me' AND field = 'day_start'
            """
        guard let data = try Data.fetchOne(db, sql: sql),
            let value = try? JSONDecoder().decode(String.self, from: data)
        else { return .midnight }
        return DayStart(minutes: DayStart.parseMinutes(value))
    }

    // MARK: - Reads

    /// A `sync_meta` value; `nil` when there is none. The store writes only BLOBs.
    private static func metadata(_ db: Database, _ key: String) throws -> Data? {
        guard
            let row = try Row.fetchOne(
                db, sql: "SELECT typeof(value), value FROM sync_meta WHERE key = ?", arguments: [key])
        else { return nil }
        guard row[0] as String == "blob" else { throw LocalStoreError.corruptValue("sync_meta.\(key)") }
        return row[1] as Data
    }

    /// The directory as `WorkspaceDirectory` (OpenTodoSync) stores it: a JSON array of
    /// ``Workspace`` with unique, non-empty IDs. Unlike there, a malformed value throws:
    /// read as "no workspaces" it would show every workspace's tasks unfiltered.
    private static func workspaces(_ db: Database) throws -> [Workspace] {
        guard let data = try metadata(db, "workspaces") else { return [] }
        let workspaces = try JSONDecoder().decode([Workspace].self, from: data)
        let ids = Set(workspaces.map(\.id.rawValue))
        guard ids.count == workspaces.count, !ids.contains("") else {
            throw LocalStoreError.corruptValue("sync_meta.workspaces")
        }
        return workspaces
    }

    /// The rows and order of `CombinedTaskList` (OpenTodoFeatures) before its workspace
    /// filter. Strict: a task that cannot be decoded throws instead of being left out.
    private static func tasks(
        _ db: Database, query: ServerListQuery, userID: String, now: Date, calendar: Calendar
    ) throws -> ServerListRows {
        switch query {
        case .today:
            return try ServerListRows(
                today: SQLiteQueries.today(db, now: now, calendar: calendar, includeDetails: false))
        case .inbox:
            return try ServerListRows(SQLiteQueries.inbox(db, includeDetails: false))
        case .upcoming:
            return try ServerListRows(
                upcoming: SQLiteQueries.upcoming(db, now: now, calendar: calendar, includeDetails: false))
        case .assigned:
            return try ServerListRows(SQLiteQueries.assigned(db, to: UserID(userID), includeDetails: false))
        case .search(let text):
            return try ServerListRows(SQLiteQueries.search(db, text: text, includeDetails: false))
        }
    }

    private static func parents(_ db: Database, of tasks: [TaskItem]) throws -> [TaskID: TaskItem] {
        try SQLiteQueries.visibleAncestors(db, from: Set(tasks.compactMap(\.parentID))).compactMapValues { $0 }
    }
}
