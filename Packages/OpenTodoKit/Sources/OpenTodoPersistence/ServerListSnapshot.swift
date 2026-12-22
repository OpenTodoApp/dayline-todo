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
    package let tasks: [TaskItem]
    /// Every visible ancestor of `tasks`, whether or not `tasks` lists it too.
    package let parents: [TaskID: TaskItem]

    package let lastSyncedAt: Date?
    package let nextDay: Date

    /// The longest parent chain followed, as in ``WorkspacePartition``.
    private static let maxDepth = 64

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
                    workspaces: try workspaces(db), projects: try SQLiteQueries.visibleProjects(db), tasks: rows,
                    parents: try parents(db, of: rows), lastSyncedAt: try SQLiteQueries.syncCheckpoint(db).lastSyncedAt,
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

    // MARK: - Checks

    /// Exactly this version's schema (a newer index-only migration is no difference): an
    /// older file is migrated only when its account is opened.
    private static func checkSchema(_ db: Database) throws {
        let migrator = SQLiteSchema.migrator(deviceID: { "" })
        guard try !SQLiteSchema.isSuperseded(db, by: migrator) else { throw DatabaseUnavailable(.newerSchema) }
        guard try migrator.appliedIdentifiers(db).isSuperset(of: SQLiteSchema.migrationIdentifiers) else {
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
    private static func checkPlaintext(_ db: Database) throws {
        // A single scan still checks every live row, including those outside the
        // search results. A false positive in one field must not mask another.
        let candidates = try Row.fetchCursor(
            db,
            sql: """
                SELECT title, notes, CASE WHEN location GLOB '"enc:v[0-9]*:*' THEN substr(location, 2) END
                FROM tasks
                WHERE deleted_at IS NULL AND (
                    title GLOB 'enc:v[0-9]*:*' OR notes GLOB 'enc:v[0-9]*:*' OR location GLOB '"enc:v[0-9]*:*')
                UNION ALL
                SELECT name, NULL, NULL FROM projects WHERE deleted_at IS NULL AND name GLOB 'enc:v[0-9]*:*'
                """)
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
    ) throws -> [TaskItem] {
        switch query {
        case .today:
            return try SQLiteQueries.today(db, now: now, calendar: calendar, includeDetails: false).all
        case .inbox:
            return try SQLiteQueries.inbox(db, includeDetails: false)
        case .upcoming:
            // Each task once, at its first day.
            var seen: Set<TaskID> = []
            return try SQLiteQueries.upcoming(db, now: now, calendar: calendar, includeDetails: false)
                .flatMap(\.tasks).filter { seen.insert($0.id).inserted }
        case .assigned:
            return try SQLiteQueries.assigned(db, to: UserID(userID), includeDetails: false)
        case .search(let text):
            return try SQLiteQueries.search(db, text: text, includeDetails: false)
        }
    }

    private static func parents(_ db: Database, of tasks: [TaskItem]) throws -> [TaskID: TaskItem] {
        var parents: [TaskID: TaskItem] = [:]
        var seen: Set<TaskID> = []
        var wanted = Set(tasks.compactMap(\.parentID))
        for _ in 0..<maxDepth {
            wanted.subtract(seen)
            guard !wanted.isEmpty else { break }
            try Task.checkCancellation()
            seen.formUnion(wanted)
            let level = try SQLiteQueries.visibleTasks(db, ids: wanted)
            for parent in level { parents[parent.id] = parent }
            wanted = Set(level.compactMap(\.parentID))
        }
        return parents
    }
}
