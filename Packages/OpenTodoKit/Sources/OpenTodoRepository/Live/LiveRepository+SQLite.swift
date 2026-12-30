import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

extension LiveRepository {
    /// Stop the ordinary SQLite pool before reopening this same account encrypted.
    package func closeForUpgrade() throws {
        try (store as? SQLiteLocalStore)?.closeForUpgrade()
    }

    /// One read per level without subscribing to future commits.
    package nonisolated var ancestorSnapshot: (@Sendable (Set<TaskID>) -> AsyncStream<[TaskID: TaskItem?]>)? {
        guard let store = store as? SQLiteLocalStore else { return nil }
        return { ids in store.visibleAncestorsSnapshot(from: ids) }
    }

    /// The first value of ``groupedProjectRows(_:)`` of any number of projects, read together without
    /// subscribing to future commits (``SQLiteLocalStore/groupedProjectRowsSnapshot(of:)``). It ends
    /// without a value when that read fails. `nil` when the store can only read each project on its own.
    package nonisolated var groupedRowsSnapshot:
        (@Sendable (Set<ProjectID>) -> AsyncStream<[ProjectID: [SectionGroup]]>)?
    {
        guard let store = store as? SQLiteLocalStore else { return nil }
        return { ids in store.groupedProjectRowsSnapshot(of: ids) }
    }

    /// Observes any number of tasks with all their ancestors at once
    /// (``SQLiteLocalStore/observeVisibleAncestors(from:)``). `nil` when the store can only
    /// observe each task on its own (``task(_:)``).
    package nonisolated var ancestorObservation: (@Sendable (Set<TaskID>) -> AsyncStream<[TaskID: TaskItem?]>)? {
        guard let store = store as? SQLiteLocalStore else { return nil }
        return { ids in store.observeVisibleAncestors(from: ids) }
    }

    /// Opens the app's database at `fileURL` (creating the file and its parent folder if
    /// needed) and returns a repository on it. The app wiring itself is WP-24.
    ///
    /// - Parameters:
    ///   - fileURL: the SQLite file, for example `<Application Support>/OpenTodo/<server
    ///     profile>/store.sqlite`, one database per server profile and account. Keep it in
    ///     Application Support (not Caches: the outbox must never be purged by the system).
    ///   - client: the API client for that server profile.
    ///   - calendar, calendars: see ``init(store:client:clock:calendar:calendars:options:dayChanges:userID:avatarFolder:)``.
    ///   - userID: the signed-in account's ID on the server (issue #159), `nil` when unknown.
    public static func open(
        databaseAt fileURL: URL,
        client: OpenTodoClient,
        clock: LiveRepositoryClock = .system,
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system,
        options: Options = Options(),
        dayChanges: DayChangeSignal? = nil,
        userID: UserID? = nil
    ) throws -> LiveRepository {
        let store = try openStore(at: fileURL)
        if let userID { try store.bindOrdinaryUser(userID.rawValue) }
        return LiveRepository(
            store: store, client: client, clock: clock, calendar: calendar, calendars: calendars, options: options,
            dayChanges: dayChanges, userID: userID, avatarFolder: avatarFolder(forDatabaseAt: fileURL))
    }

    /// Where the profile pictures of the account whose database is at `fileURL` are cached
    /// (issue #397): `Avatars/` beside the database, in the account's data folder, so they
    /// stay out of backups and are deleted with the account's data at sign-out.
    public static func avatarFolder(forDatabaseAt fileURL: URL) -> URL {
        AvatarStore.folder(forDatabaseAt: fileURL)
    }

    /// Opens (or creates) the SQLite store at `fileURL`, creating the parent folder first.
    ///
    /// File protection (iOS and watchOS): the folder gets
    /// `FileProtectionType.completeUntilFirstUserAuthentication`, and the database files
    /// created in it (the main file, `-wal`, `-shm`) inherit it. The data is encrypted
    /// until the user unlocks the device once after a restart, and readable afterwards
    /// even while the device is locked. Stricter `.complete` would make every write fail
    /// while locked: background refresh, a Watch command or a notification action
    /// arriving on a locked iPhone could then not store the change, and SQLite cannot
    /// reopen its WAL. The macOS app relies on FileVault.
    public static func openStore(at fileURL: URL) throws -> SQLiteLocalStore {
        let folder = fileURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        #if os(iOS) || os(watchOS)
        let attributes: [FileAttributeKey: Any] = [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        // An existing folder keeps its class unless it is set again.
        try fileManager.setAttributes(attributes, ofItemAtPath: folder.path)
        #else
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        #endif
        return try SQLiteLocalStore(fileURL: fileURL)
    }
}

extension LiveRepository {
    /// Whether a change waits to be sent in the database of an ordinary account that is not open.
    /// Read-only, without opening the account (``ServerListSnapshot/hasSendableOps(fileURL:userID:)``).
    package static func hasChangesToSend(at file: URL, user: String) async -> Bool {
        await ServerListSnapshot.hasSendableOps(fileURL: file, userID: user)
    }

    /// No live client, credentials, sync engine or writable repository is created.
    package typealias CachedQuery = ServerListQuery

    package static func cachedList(
        at file: URL, user: String, query: CachedQuery, now: Date, calendar: Calendar
    ) async throws -> (
        scope: WorkspaceScope, rows: ServerListRows, parents: [TaskID: TaskItem], synced: Date?, next: Date
    ) {
        try Task.checkCancellation()
        let snapshot = try await ServerListSnapshot.read(
            fileURL: file, userID: user, query: query, now: now, calendar: calendar)
        let scope = WorkspaceScope(workspaces: snapshot.workspaces, projects: snapshot.projects, chosen: nil)
        return (scope, snapshot.rows, snapshot.parents, snapshot.lastSyncedAt, snapshot.nextDay)
    }
}
