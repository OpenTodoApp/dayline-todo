import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #58: one list of an inactive ordinary account, read from its file. Invented data only.
@Suite("Server list snapshot of an inactive account")
struct ServerListSnapshotTests {
    private static let user = "user-1"
    private let now = Fixtures.referenceDate
    private let calendar = Fixtures.referenceCalendar
    private var today: CalendarDay { CalendarDay(now, in: calendar) }

    /// A closed account file. `edit` runs last, to break one property.
    private func file(
        user: String? = ServerListSnapshotTests.user, tasks: [TaskItem] = [], projects: [Project] = [],
        workspaces: Data? = nil,
        edit: (@Sendable (Database) throws -> Void)? = nil
    ) async throws -> URL {
        let url = try TemporaryDatabase.makeURL()
        let store = try SQLiteLocalStore(fileURL: url)
        try await store.write { tx in
            for project in projects { try tx.upsertProject(project) }
            for task in tasks { try tx.upsertTask(task) }
            if let user { try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id") }
            if let workspaces { try tx.setSyncMetadata(workspaces, for: "workspaces") }
        }
        try store.closeForUpgrade()
        if let edit {
            let queue = try DatabaseQueue(path: url.path)
            try await queue.write { db in try edit(db) }
            try queue.close()
        }
        return url
    }

    private func read(
        _ url: URL, _ query: ServerListQuery = .inbox, user: String = ServerListSnapshotTests.user
    ) throws -> ServerListSnapshot {
        try ServerListSnapshot.read(fileURL: url, userID: user, query: query, now: now, calendar: calendar)
    }

    private func task(
        _ id: TaskID, _ title: String = "Invented errand", due: Int? = nil, evening: Bool = false,
        project: ProjectID? = nil, parent: TaskID? = nil, assignee: UserID? = nil
    ) -> TaskItem {
        var task = TaskItem(id: id, title: title, evening: evening, projectID: project, createdAt: now)
        task.due = due.map { Due(date: today.adding(days: $0)) }
        task.parentID = parent
        task.assigneeID = assignee
        return task
    }

    @Test("Every list has the rows and order of the open store")
    func lists() async throws {
        let url = try await file(
            tasks: [
                task("evening", due: 0, evening: true), task("today", due: 0), task("overdue", due: -1),
                task("later", due: 5), task("tomorrow", due: 1), task("inbox", "Zebra café"),
                task("mine", project: "p", assignee: "user-1"), task("other", project: "p", assignee: "user-2"),
                task("archived", "Zebra archive", project: "old", assignee: "user-1"),
            ],
            projects: [
                Project(id: "p", name: "Garden", position: 1),
                Project(id: "old", name: "Shed", position: 2, isArchived: true),
            ])

        #expect(try read(url, .today).tasks.map(\.id) == ["overdue", "today", "evening"])
        #expect(try read(url, .upcoming).tasks.map(\.id) == ["tomorrow", "later"])
        #expect(try read(url, .inbox).tasks.map(\.id) == ["inbox"])
        #expect(try read(url, .assigned).tasks.map(\.id) == ["mine"])
        #expect(try Set(read(url, .search("zeb")).tasks.map(\.id)) == ["inbox", "archived"])
        #expect(try read(url, .search("CAFE")).tasks.map(\.id) == ["inbox"])
        #expect(try read(url, .search("  ")).tasks.isEmpty)
        // WorkspaceScope needs the archived project too.
        #expect(try read(url).projects.map(\.id) == ["p", "old"])
        #expect(try read(url).workspaces.isEmpty)
    }

    @Test("Workspaces and all ancestors come along, and place a deep subtask")
    func scope() async throws {
        let workspaces = [
            Workspace(id: "home", name: "Personal", isDefault: true), Workspace(id: "work", name: "Work"),
        ]
        var root = task("root")
        root.workspaceID = "work"
        let url = try await file(
            tasks: [root, task("middle", parent: "root"), task("leaf", due: 0, parent: "middle")],
            workspaces: try JSONEncoder().encode(workspaces))

        let snapshot = try read(url, .today)
        #expect(snapshot.workspaces == workspaces)
        #expect(snapshot.tasks.map(\.id) == ["leaf"])
        #expect(Set(snapshot.parents.keys) == ["middle", "root"])
        let work = WorkspaceScope(workspaces: snapshot.workspaces, projects: snapshot.projects, chosen: "work")
        #expect(work.tasks(snapshot.tasks, parents: snapshot.parents).map(\.id) == ["leaf"])
        let home = WorkspaceScope(workspaces: snapshot.workspaces, projects: snapshot.projects, chosen: "home")
        #expect(home.tasks(snapshot.tasks, parents: snapshot.parents).isEmpty)
    }

    @Test("A broad level keeps all visible parents and skips deleted or absent ones")
    func wideTree() async throws {
        var tasks: [TaskItem] = []
        for i in 0..<1_001 {
            let id = TaskID(rawValue: "parent-\(i)")
            tasks.append(task(id))
            tasks.append(task(TaskID(rawValue: "leaf-\(i)"), due: 0, parent: id))
        }
        let url = try await file(tasks: tasks) { db in
            try db.execute(sql: "UPDATE tasks SET deleted_at = 1 WHERE id = 'parent-0'")
        }
        let snapshot = try read(url, .today)
        #expect(snapshot.parents.count == 1_000)
        #expect(snapshot.parents["parent-0"] == nil)
        #expect(snapshot.parents["parent-1000"]?.id == "parent-1000")
    }

    @Test(
        "A misleading first match cannot hide encrypted data outside the results",
        arguments: [
            "notes = 'enc:v1:invented'", #"location = '"enc:v2:invented"'"#,
        ])
    func hiddenCandidate(field: String) async throws {
        let url = try await file(tasks: [task("shown", "Banana"), task("other", "enc:v1 notes: plain")]) { db in
            try db.execute(sql: "UPDATE tasks SET \(field) WHERE id = 'other'")
        }
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url, .search("Banana")) }
    }

    @Test("A parent cycle and a missing parent end the walk")
    func brokenParents() async throws {
        let url = try await file(
            tasks: [task("a", due: 0, parent: "b"), task("b", parent: "a"), task("c", due: 0, parent: "gone")])
        #expect(try Set(read(url, .today).parents.keys) == ["a", "b"])
    }

    @Test("Reading leaves the file's bytes as they are")
    func unchanged() async throws {
        let url = try await file(tasks: [task("inbox")])
        let before = try Data(contentsOf: url)
        _ = try read(url)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("A missing file is unavailable and is not created")
    func missing() throws {
        let url = try TemporaryDatabase.makeURL()
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("A file that is no database is unavailable")
    func noDatabase() throws {
        let url = try TemporaryDatabase.makeURL()
        try Data(repeating: 0x5A, count: 4096).write(to: url)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url) }
    }

    @Test("Only the exact recorded user may read")
    func identity() async throws {
        let url = try await file()
        for wrong in ["", "user-2", "USER-1", "user-1 "] {
            #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url, user: wrong) }
        }
        let unverified = try await file(user: nil)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(unverified) }
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(unverified, user: "") }
    }

    @Test(
        "An encrypted account, an encrypted value or a damaged value is unavailable",
        arguments: [
            "INSERT INTO sync_meta (key, value) VALUES ('requires_encrypted_sync', x'01')",
            "INSERT INTO sync_meta (key, value) VALUES ('requires_encrypted_sync', x'00')",
            "INSERT INTO sync_meta (key, value) VALUES ('open_encrypted_registers', x'01')",
            "UPDATE sync_meta SET value = 'user-1' WHERE key = 'account_user_id'",
            "UPDATE tasks SET title = 'enc:v1:invented'",
            "UPDATE tasks SET notes = 'enc:v12:invented'",
            #"UPDATE tasks SET location = '"enc:v1:invented"'"#,
            "UPDATE projects SET name = 'enc:v1:invented'",
            "UPDATE tasks SET deadline = 'broken'",
        ])
    func rejectedContents(sql: String) async throws {
        let url = try await file(
            tasks: [task("inbox")], projects: [Project(id: "p", name: "Garden", position: 1)],
            edit: { db in try db.execute(sql: sql) })
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url) }
    }

    @Test("Text that only resembles an encrypted value is read")
    func plaintext() async throws {
        let url = try await file(tasks: [task("inbox", "enc:v1 notes: read them")])
        #expect(try read(url).tasks.map(\.id) == ["inbox"])
    }

    @Test(
        "Malformed workspaces are unavailable, never an unfiltered account",
        arguments: [
            "", "null", "{}", #"[{"id":"w"}]"#, #"[{"id":"","name":"A","isDefault":true}]"#,
            #"[{"id":"w","name":"A","isDefault":true},{"id":"w","name":"B","isDefault":false}]"#,
        ])
    func malformedWorkspaces(json: String) async throws {
        let url = try await file(workspaces: Data(json.utf8))
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(url) }
    }

    @Test("An older schema is unavailable and not migrated; a newer one is named")
    func schema() async throws {
        let old = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: old.path)
        try SQLiteSchema.migrator(deviceID: { "test-device" }).migrate(queue, upTo: "v18")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO sync_meta (key, value) VALUES ('account_user_id', CAST('user-1' AS BLOB))")
        }
        try queue.close()
        let before = try Data(contentsOf: old)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try read(old) }
        #expect(try Data(contentsOf: old) == before)

        let newer = try await file(edit: { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999')")
        })
        #expect(throws: DatabaseUnavailable(.newerSchema)) { try read(newer) }
        let indexed = try await file(edit: { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999-index')")
        })
        #expect(try read(indexed).tasks.isEmpty)
    }
}

extension ServerListSnapshotTests {
    @Test("The inactive server turns the day at its own day start")
    func dayBoundary() async throws {
        let url = try await file(tasks: [task("due", due: 0)])
        let store = try SQLiteLocalStore(fileURL: url)
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: EntityRef(kind: "user_prefs", id: "me"), field: "day_start",
                    value: Data(#""04:00""#.utf8), ts: 1, device: "test"))
        }
        try store.closeForUpgrade()
        let boundary = try #require(DayStart(minutes: 240).start(of: today, in: calendar))
        func at(_ now: Date) throws -> ServerListSnapshot {
            try ServerListSnapshot.read(fileURL: url, userID: Self.user, query: .today, now: now, calendar: calendar)
        }
        let early = try at(boundary.addingTimeInterval(-1))
        #expect(early.tasks.isEmpty)
        #expect(early.nextDay == boundary)
        #expect(try at(boundary).tasks.map(\.id) == ["due"])
    }

    @Test("A regular open records the user once and refuses a different user without rebinding")
    func ordinaryBinding() async throws {
        let url = try await file(user: nil, tasks: [task("existing")])
        let store = try SQLiteLocalStore(fileURL: url)
        try store.bindOrdinaryUser(Self.user)
        try store.bindOrdinaryUser(Self.user)
        #expect(throws: DatabaseUnavailable.self) { try store.bindOrdinaryUser("someone-else") }
        try store.closeForUpgrade()
        #expect(try read(url).tasks.map(\.id) == ["existing"])
        #expect(throws: DatabaseUnavailable.self) { try read(url, user: "someone-else") }
    }
}
