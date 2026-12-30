import Foundation
import GRDB
import OpenTodoModel

/// The tasks a query left out because their stored values cannot be decoded, by ID. Used
/// within one read.
final class UnreadableTasks {
    var ids: Set<String> = []
}

/// Reads of ``SQLiteLocalStore``, shared by snapshot reads, observations and
/// transactions. Final ordering and bucketing use ``QueryLogic`` and the model's own
/// sort helpers, so results match ``InMemoryLocalStore`` exactly.
///
/// A query that takes an ``UnreadableTasks`` leaves out a task whose stored values cannot
/// be decoded and records it there. Without one (`nil`) it throws: every read that decides
/// a write does, so that nothing is written from an incomplete answer.
enum SQLiteQueries {
    /// Hides tasks of a deleted project (`t` is the tasks alias).
    private static let projectVisible = isVisibleProject(of: "t")

    private static func isVisibleProject(of task: String) -> String {
        "NOT EXISTS (SELECT 1 FROM projects p WHERE p.id = \(task).project_id AND p.deleted_at IS NOT NULL)"
    }

    /// Hides tasks of an archived project (`t` is the tasks alias) from every list but the
    /// archived project's own and Search (owner decision 2026-12-12, issue #418): Today,
    /// Upcoming, Planned, Assigned to me, the label lists, Completed, completed today and
    /// the Spotlight index, with the Today and Overdue counts. Upstream: "the tasks the cross-project
    /// views consider: tasks of archived projects stay out, except in the archived
    /// project's own list" (upstream web/src/lib/dayLists.ts v1.15.0). The counts follow
    /// the lists (owner decision 2026-12-12), where upstream's sidebar count does not.
    private static let projectNotArchived = """
        NOT EXISTS (SELECT 1 FROM projects a WHERE a.id = t.project_id AND a.archived = 1)
        """

    /// Hides the open subtasks of a completed task (`t` is the tasks alias): the rule of
    /// ``KeptSubtasks/contains(_:parent:)``. A task without a parent, nearly every one, costs
    /// nothing; any other a look at each parent and its project, through their IDs. `UNION` ends a
    /// cycle.
    private static let notKept = """
        (t.parent_id IS NULL OR NOT EXISTS (
            WITH RECURSIVE above(id, parent_id, completed_at) AS (
                SELECT a.id, a.parent_id, a.completed_at FROM tasks a
                WHERE a.id = t.parent_id AND a.deleted_at IS NULL AND \(isVisibleProject(of: "a"))
                UNION
                SELECT a.id, a.parent_id, a.completed_at FROM above JOIN tasks a ON a.id = above.parent_id
                WHERE above.completed_at IS NULL AND a.deleted_at IS NULL AND \(isVisibleProject(of: "a"))
            )
            SELECT 1 FROM above WHERE completed_at IS NOT NULL))
        """

    /// The open tasks (`t` is the tasks alias) that lists show. Every list, count and reminder of
    /// open tasks has this condition, so they agree.
    private static let openTask = "t.completed_at IS NULL AND t.deleted_at IS NULL AND \(notKept)"

    /// An open task its project's screen lists (`t` is the tasks alias), however it is
    /// planned: deferred and Someday tasks included. ``projectTasks(_:id:)`` lists these
    /// and ``openTaskCounts(_:now:calendar:)`` counts them per project, so a project's row
    /// count and its screen agree (issue #152).
    private static let openProjectTask = "\(openTask) AND \(projectVisible)"

    /// The rows of the `v19` indexes.
    private static let completedRow = "t.completed_at IS NOT NULL AND t.deleted_at IS NULL AND t.skipped = 0"
    private static let completedTask = "\(completedRow) AND \(projectVisible)"

    /// Starts with the sparse reminder table. Only referenced rows are fetched, through
    /// their primary keys. Outbox state and list filters are irrelevant to delivery.
    /// The reminders of an unreadable task are left out; the others still fire. Those of a task
    /// that no list shows wait (``KeptSubtasks``).
    static func reminderSnapshot(_ db: Database, unreadable: UnreadableTasks? = nil) throws -> ReminderSnapshot {
        return try ReminderSnapshot.collect(
            liveReminders(db),
            task: { id in
                guard let row = try Row.fetchOne(
                    db.cachedStatement(sql: "SELECT \(taskColumns()) FROM tasks t WHERE t.id = ? AND \(openTask)"),
                    arguments: [id.rawValue])
                else { return nil }
                return try readable(id.rawValue, unreadable) { try decodeTask(row) }
            },
            project: { id in
                try Row.fetchOne(
                    db.cachedStatement(sql: "SELECT * FROM projects WHERE id = ? AND deleted_at IS NULL"),
                    arguments: [id.rawValue]
                ).map(decodeProject)
            },
            place: { id in
                try Row.fetchOne(
                    db.cachedStatement(sql: "SELECT * FROM places WHERE id = ? AND deleted_at IS NULL"),
                    arguments: [id.rawValue]
                ).map(decodePlace)
            })
    }

    // MARK: Tasks

    /// What `decode` returns; `nil` for a task that cannot be decoded, when `unreadable`
    /// takes it. Any other failure is the query's.
    private static func readable<Value>(
        _ taskID: @autoclosure () -> String, _ unreadable: UnreadableTasks?, _ decode: () throws -> Value
    ) throws -> Value? {
        do {
            return try decode()
        } catch let LocalStoreError.corruptValue(value) {
            guard let unreadable else { throw LocalStoreError.corruptValue(value) }
            unreadable.ids.insert(taskID())
            return nil
        }
    }

    static func task(_ db: Database, id: TaskID) throws -> TaskItem? {
        try task(db, id: id, condition: "t.id = ?")
    }

    private static func task(_ db: Database, id: TaskID, condition: String) throws -> TaskItem? {
        guard let row = try Row.fetchOne(
            db, sql: "SELECT \(taskColumns()) FROM tasks t WHERE \(condition)", arguments: [id.rawValue])
        else { return nil }
        var task = try decodeTask(row)
        task.syncState = QueryLogic.syncState(from: try taskStatuses(db, id: id))
        return task
    }

    /// The task with `id`, open or completed, when it is not deleted and not in a deleted
    /// project (``LocalStore/visibleTaskSnapshot(_:)``); kept tasks included.
    static func visibleTask(_ db: Database, id: TaskID) throws -> TaskItem? {
        try task(db, id: id, condition: "t.id = ? AND t.deleted_at IS NULL AND \(projectVisible)")
    }

    /// One level of ancestors, including completed tasks.
    /// Use the same visibility predicate and whole-row decoding as visibleTask.
    private static func visibleTasks(
        _ db: Database, ids: Set<TaskID>, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        guard !ids.isEmpty else { return [] }
        let json = String(decoding: try JSONEncoder().encode(ids.map(\.rawValue)), as: UTF8.self)
        return try tasks(
            db, where: "t.id IN (SELECT value FROM json_each(?)) AND t.deleted_at IS NULL AND " + projectVisible,
            arguments: [json], unreadable: unreadable)
    }

    /// The tasks with `ids` and their ancestors, one query per level: `nil` for a task that
    /// does not exist or is hidden. A task that cannot be decoded has no entry and goes to
    /// `unreadable`, so it is never taken for a missing one. Without that collector a
    /// decoding error fails the entire snapshot. Follow at most 64 levels, as in
    /// ``WorkspacePartition``, and a cycle once.
    static func visibleAncestors(
        _ db: Database, from ids: Set<TaskID>, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskID: TaskItem?] {
        var ancestors: [TaskID: TaskItem?] = [:]
        var seen: Set<TaskID> = []
        var wanted = ids
        for _ in 0..<64 {
            guard !wanted.isEmpty else { break }
            try Task.checkCancellation()
            seen.formUnion(wanted)
            let level = try visibleTasks(db, ids: wanted, unreadable: unreadable)
            for id in wanted where unreadable?.ids.contains(id.rawValue) != true {
                ancestors.updateValue(nil, forKey: id)
            }
            for task in level { ancestors.updateValue(task, forKey: task.id) }
            wanted = Set(level.compactMap(\.parentID)).subtracting(seen)
        }
        return ancestors
    }

    /// A candidate for Today: a stored due date that can be today or earlier for the
    /// viewer, a deadline today or earlier, or a start date today or earlier (a started
    /// task). Deadlines and start dates are floating dates, so `latest` is a safe superset.
    /// ``TodayBucketing`` then decides exactly (a deferred or parked task without a hard
    /// date that has come is left out there).
    private static let todayCandidate = """
        (t.due_date <= ?1 OR t.deadline <= ?1 OR (t.start <> 'someday' AND t.start <= ?1))
        """

    /// One account-wide projection of the Inbox, Today, Upcoming and visible projects.
    /// A task of an unknown project qualifies only through Today or Upcoming, exactly
    /// as when the catalog followed the list of known projects.
    ///
    /// Runs again after every change of a task, so it names the index of the open tasks and
    /// sorts. Left to itself, SQLite walks every task by ID, the whole completed history
    /// included, to save the sort.
    static func spotlightTasks(
        _ db: Database, now: Date, calendar: Calendar, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskSummary] {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT t.id, t.title, p.name, t.project_id, t.due_date, t.due_time, t.due_tz, t.deadline, t.start,
                p.id IS NOT NULL OR (\(inboxPlacement)) AS listed, t.assignee_id
            FROM tasks t INDEXED BY tasks_open_by_project LEFT JOIN projects p ON p.id = t.project_id
            WHERE \(openTask) AND p.deleted_at IS NULL
              AND COALESCE(p.archived, 0) = 0
              AND (listed OR t.due_date IS NOT NULL OR t.deadline IS NOT NULL OR t.start IS NOT NULL)
            ORDER BY t.id
            """)
        var result: [TaskSummary] = []
        while let row = try rows.next() {
            let id: String = row[0]
            if !(row[9] as Bool) {
                let project: String? = row[3]
                let decoded = try readable(id, unreadable) {
                    TaskItem(
                        id: TaskID(id), title: "",
                        due: try decodeDue(date: row[4], time: row[5], timeZone: row[6], taskID: id),
                        deadline: try decodeDeadline(row[7], taskID: id), start: try decodeStart(row[8], taskID: id),
                        projectID: project.map { ProjectID($0) }, createdAt: now)
                }
                guard let plan = decoded else { continue }
                guard TodayBucketing.bucket(for: plan, now: now, calendar: calendar) != nil else { continue }
            }
            let assignee: String? = row[10]
            if let summary = TaskSummary(
                visibleTitle: row[1], id: TaskID(id), projectName: row[2], assigneeID: assignee.map { UserID($0) })
            {
                result.append(summary)
            }
        }
        return result
    }

    static func today(
        _ db: Database, now: Date, calendar: Calendar, includeDetails: Bool = true,
        unreadable: UnreadableTasks? = nil
    ) throws -> TodayBuckets {
        let latest = QueryLogic.latestTodayCandidate(now: now, calendar: calendar)
        let candidates = try tasks(db, where: """
            \(openTask) AND \(todayCandidate) AND \(projectVisible)
                AND \(projectNotArchived)
            """, arguments: [latest.description], includeDetails: includeDetails, unreadable: unreadable)
        return TodayBucketing.buckets(for: candidates, now: now, calendar: calendar)
    }

    /// Candidates: a stored due date that can be after today for the viewer, or any
    /// deadline or start date (deadline-only tasks are listed on their deadline day, some
    /// deferred tasks on their start day). ``UpcomingGrouping`` then decides exactly.
    static func upcoming(
        _ db: Database, now: Date, calendar: Calendar, includeDetails: Bool = true,
        unreadable: UnreadableTasks? = nil
    ) throws -> [UpcomingDay] {
        let earliest = QueryLogic.earliestUpcomingCandidate(now: now, calendar: calendar)
        let candidates = try tasks(db, where: """
            \(openTask)
                AND (t.due_date >= ? OR t.deadline IS NOT NULL OR t.start IS NOT NULL) AND \(projectVisible)
                AND \(projectNotArchived)
            """, arguments: [earliest.description], includeDetails: includeDetails, unreadable: unreadable)
        return UpcomingGrouping.days(for: candidates, now: now, calendar: calendar)
    }

    /// Counts with the list queries' conditions: Inbox and projects in SQL, Today and
    /// Overdue by bucketing only the planning values of the Today candidates (no full
    /// rows, no sync states). ``OpenTaskCounts/completedProjects`` stays `nil`: the history
    /// is counted by ``completedTaskCounts(_:)``.
    static func openTaskCounts(
        _ db: Database, now: Date, calendar: Calendar, unreadable: UnreadableTasks? = nil
    ) throws -> OpenTaskCounts {
        var counts = OpenTaskCounts()
        counts.inbox = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM tasks t
            WHERE \(openTask)
                AND \(inboxPlacement)
            """) ?? 0

        // Every task the project's screen lists (``OpenTaskCounts/projects``).
        let perProject = try Row.fetchCursor(db, sql: """
            SELECT t.project_id, COUNT(*) FROM tasks t
            WHERE t.project_id IS NOT NULL AND \(openProjectTask)
            GROUP BY t.project_id
            """)
        while let row = try perProject.next() {
            counts.projects[ProjectID(row[0] as String)] = row[1]
        }

        let latest = QueryLogic.latestTodayCandidate(now: now, calendar: calendar)
        let plans = try Row.fetchCursor(db, sql: """
            SELECT t.id, t.due_date, t.due_time, t.due_tz, t.deadline, t.start, t.evening, t.project_id FROM tasks t
            WHERE \(openTask) AND \(todayCandidate) AND \(projectVisible)
                AND \(projectNotArchived)
            """, arguments: [latest.description])
        while let row = try plans.next() {
            let id: String = row[0]
            let projectID: String? = row[7]
            let decoded = try readable(id, unreadable) {
                TaskItem(
                    id: TaskID(id), title: "",
                    due: try decodeDue(date: row[1], time: row[2], timeZone: row[3], taskID: id),
                    deadline: try decodeDeadline(row[4], taskID: id), start: try decodeStart(row[5], taskID: id),
                    evening: row[6], projectID: projectID.map { ProjectID($0) },
                    createdAt: Date(timeIntervalSince1970: 0), position: 0)
            }
            guard let plan = decoded else { continue }
            switch TodayBucketing.todayGroup(for: plan, now: now, calendar: calendar) {
            case .overdue:
                counts.overdue += 1
                counts.today += 1
            case .today, .evening:
                counts.today += 1
            case nil:
                break
            }
        }
        return counts
    }

    /// The completed tasks of each visible project, with the Completed list's conditions,
    /// from `counter` when it has them for `db` (audit A-3), or else counted from the
    /// covering index, each project looked up once.
    static func completedTaskCounts(_ db: Database, counter: CompletedTaskCounter? = nil) throws -> [ProjectID: Int] {
        // The counter reads no task; an observation still follows the table.
        try db.registerAccess(to: Table("tasks"))
        let counts = try counter?.counts(db) ?? completedCountsByProject(db)
        let hidden = try hiddenProjects(db, archivedToo: false)
        var result: [ProjectID: Int] = [:]
        for case let (project?, count) in counts where !hidden.contains(project) {
            result[project] = count
        }
        return result
    }

    /// The completed rows of each project (`nil`: no project) whatever the project's state,
    /// read from the `v19` index alone (``CompletedTaskCounter``).
    static func completedCountsByProject(_ db: Database) throws -> [ProjectID?: Int] {
        let rows = try Row.fetchCursor(db.cachedStatement(sql: """
            SELECT t.project_id, COUNT(*) FROM tasks t WHERE \(completedRow) GROUP BY t.project_id
            """))
        var counts: [ProjectID?: Int] = [:]
        while let row = try rows.next() {
            let project: String? = row[0]
            counts[project.map { ProjectID($0) }] = row[1]
        }
        return counts
    }

    /// The completed rows of `project` (`nil`: no project): a range of the `v19` index.
    static func completedCount(_ db: Database, project: ProjectID?) throws -> Int {
        let (sql, arguments) = completedCountStatement(project: project)
        return try Int.fetchOne(db.cachedStatement(sql: sql), arguments: arguments) ?? 0
    }

    static func completedCountStatement(project: ProjectID?) -> (sql: String, arguments: StatementArguments) {
        guard let project else {
            return ("SELECT COUNT(*) FROM tasks t WHERE t.project_id IS NULL AND \(completedRow)", [])
        }
        return ("SELECT COUNT(*) FROM tasks t WHERE t.project_id = ? AND \(completedRow)", [project.rawValue])
    }

    /// The projects whose completed tasks the lists leave out: deleted ones
    /// (``projectVisible``), and with `archivedToo` archived ones (``projectNotArchived``).
    private static func hiddenProjects(_ db: Database, archivedToo: Bool) throws -> Set<ProjectID> {
        let condition = archivedToo ? "deleted_at IS NOT NULL OR archived = 1" : "deleted_at IS NOT NULL"
        return Set(try String.fetchAll(db, sql: "SELECT id FROM projects WHERE \(condition)").map { ProjectID($0) })
    }

    private static let inboxPlacement = """
        t.project_id IS NULL AND t.due_date IS NULL AND t.start IS NULL AND t.sector IS NULL
        """

    /// ``TaskItem/isInInbox``: no project and no plan (a due date, a start date or Someday,
    /// or a time sector, WP-27c).
    static func inbox(
        _ db: Database, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        try tasks(db, where: """
            \(openTask)
                AND \(inboxPlacement)
            """, includeDetails: includeDetails, unreadable: unreadable).sortedForList()
    }

    /// ``SectorPlan/isPlanned(_:)``: open, a time sector and no due date, with or without a
    /// project (issue #188). The sector column holds `NULL` for "no sector" (an empty wire
    /// value is stored as `NULL`, ``SyncedRows/sector(_:)``).
    static func planned(
        _ db: Database, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        try tasks(db, where: """
            t.sector IS NOT NULL AND t.due_date IS NULL AND \(openProjectTask) AND \(projectNotArchived)
            """, includeDetails: includeDetails, unreadable: unreadable).sortedForList()
    }

    /// Open tasks assigned to `user` (issue #159): every open task a project's screen or the
    /// Inbox would list, deferred and Someday ones included, with or without a project.
    static func assigned(
        _ db: Database, to user: UserID, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        try tasks(db, where: """
            t.assignee_id = ? AND \(openProjectTask) AND \(projectNotArchived)
            """, arguments: [user.rawValue], includeDetails: includeDetails, unreadable: unreadable).sortedForList()
    }

    static func projectTasks(
        _ db: Database, id: ProjectID, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        try tasks(db, where: """
            t.project_id = ? AND \(openProjectTask)
            """, arguments: [id.rawValue], includeDetails: includeDetails, unreadable: unreadable).sortedForList()
    }

    /// A subtask row (`t` is the tasks alias): a direct child in its parent's project, open
    /// or completed, not deleted, of a parent that is not deleted
    /// (``LocalStore/subtasksSnapshot(of:)``). `IS` compares two NULL projects as equal.
    private static let subtaskRow = """
        t.parent_id IS NOT NULL AND t.id <> t.parent_id AND t.deleted_at IS NULL AND \(projectVisible)
            AND EXISTS (
                SELECT 1 FROM tasks parent
                WHERE parent.id = t.parent_id AND parent.deleted_at IS NULL AND parent.project_id IS t.project_id)
        """

    /// Every subtask row, in list order.
    static func subtaskRows(_ db: Database, unreadable: UnreadableTasks? = nil) throws -> [TaskItem] {
        try tasks(db, where: subtaskRow, includeDetails: false, unreadable: unreadable).sortedForList()
    }

    /// The subtask rows of only `parents`, in list order (audit R6, ``SubtaskRowsCache``):
    /// each parent's children through the `tasks_by_parent` index. One JSON parameter holds
    /// any number of parents.
    static func subtaskRows(
        _ db: Database, parents: Set<String>, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        guard !parents.isEmpty else { return [] }
        let ids = String(decoding: try JSONEncoder().encode(parents.sorted()), as: UTF8.self)
        return try tasks(
            db, where: "t.parent_id IN (SELECT value FROM json_each(?)) AND " + subtaskRow, arguments: [ids],
            includeDetails: false, unreadable: unreadable
        ).sortedForList()
    }

    /// The parent IDs of the tasks with `ids`, each with its tasks: for the subtask rows that
    /// cannot be decoded, whose parent a row would name.
    static func parentIDs(of ids: Set<String>, _ db: Database) throws -> [String: Set<String>] {
        guard !ids.isEmpty else { return [:] }
        let json = String(decoding: try JSONEncoder().encode(ids.sorted()), as: UTF8.self)
        let rows = try Row.fetchCursor(
            db, sql: "SELECT id, parent_id FROM tasks WHERE id IN (SELECT value FROM json_each(?))",
            arguments: [json])
        var result: [String: Set<String>] = [:]
        while let row = try rows.next() {
            let parent: String? = row[1]
            guard let parent else { continue }
            result[parent, default: []].insert(row[0])
        }
        return result
    }

    static func subtasks(_ db: Database, parentID: TaskID, unreadable: UnreadableTasks? = nil) throws -> [TaskItem] {
        try tasks(db, where: """
            t.parent_id = ?1 AND t.id <> ?1 AND t.deleted_at IS NULL AND \(projectVisible)
                AND EXISTS (
                    SELECT 1 FROM tasks parent
                    WHERE parent.id = ?1 AND parent.deleted_at IS NULL AND parent.project_id IS t.project_id)
            """, arguments: [parentID.rawValue], unreadable: unreadable).sortedForList()
    }

    /// ``LocalStore/observeSubtaskChecklist(of:)``. The rows below come through `tasks_by_parent`.
    static func subtaskChecklist(
        _ db: Database, of id: TaskID, unreadable: UnreadableTasks? = nil
    ) throws -> [SubtaskChecklist.Row] {
        let showsAll = try Bool.fetchOne(
            db, sql: """
                SELECT t.completed_at IS NOT NULL OR NOT \(notKept) FROM tasks t
                WHERE t.id = ? AND t.deleted_at IS NULL AND \(projectVisible)
                """, arguments: [id.rawValue])
        guard showsAll == true else {
            return try subtasks(db, parentID: id, unreadable: unreadable).map { SubtaskChecklist.Row(task: $0) }
        }
        let below = try tasks(db, where: """
            t.id IN (
                WITH RECURSIVE below(id) AS (
                    SELECT t.id FROM tasks t
                    WHERE t.parent_id = ? AND t.deleted_at IS NULL AND \(projectVisible)
                    UNION
                    SELECT t.id FROM below JOIN tasks t ON t.parent_id = below.id
                    WHERE t.deleted_at IS NULL AND \(projectVisible)
                )
                SELECT id FROM below)
            """, arguments: [id.rawValue], unreadable: unreadable)
        let rows = SubtaskChecklist.rows(below: id, among: below)
        // What is below a task that cannot be read has no place in the tree, but it is shown.
        let placed = Set(rows.map(\.id)).union([id])
        return rows
            + below.filter { !placed.contains($0.id) }.sortedForList().map {
                SubtaskChecklist.Row(task: $0, isKept: !$0.isCompleted)
            }
    }

    static func search(
        _ db: Database, text: String, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        guard let query = QueryLogic.ftsQuery(text) else { return [] }
        let matches = try tasks(db, where: """
            t.local_id IN (SELECT rowid FROM tasks_fts WHERE tasks_fts MATCH ?)
                AND t.deleted_at IS NULL AND (t.completed_at IS NOT NULL OR \(notKept)) AND \(projectVisible)
            """, arguments: [query], includeDetails: includeDetails, unreadable: unreadable)
        return QueryLogic.searchOrder(matches)
    }

    /// Tasks completed within the account's day of `now` (``CompletedToday``, beginning
    /// `dayStartMinutes` after midnight), not deleted, not skipped occurrence records
    /// (issue #83) and not in a deleted project, most recently completed first (issue #75).
    static func completedToday(
        _ db: Database, now: Date, calendar: Calendar, dayStartMinutes: Int, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        let day = CompletedToday.interval(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
        let candidates = try tasks(db, where: """
            t.completed_at >= ? AND t.completed_at < ? AND t.deleted_at IS NULL AND t.skipped = 0
            AND \(projectVisible) AND \(projectNotArchived)
            """, arguments: [day.lowerBound.unixMilliseconds, day.upperBound.unixMilliseconds], unreadable: unreadable)
        return CompletedToday.tasks(candidates, now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    /// The first `limit` completed tasks in `scope` (``CompletedList``), not deleted, not
    /// skipped occurrence records (issue #83) and not in a deleted project, most recently
    /// completed first, and how many there are (issues #89, #168). The count needs no
    /// decoding; only the page's rows are decoded. It comes from `counter` when it has the
    /// counts for `db` (audit A-3), or else from the index.
    /// `ORDER BY` is the list order (``CompletedToday/isOrderedBefore(_:_:)``: completion
    /// time descending, then ID; IDs compare by their UTF-8 bytes in SQLite and by their
    /// scalars in Swift, which agree), and the page is sorted by the model rule again.
    static func completed(
        _ db: Database, scope: CompletedScope, limit: Int, counter: CompletedTaskCounter? = nil,
        unreadable: UnreadableTasks? = nil
    ) throws -> CompletedPage {
        var condition = completedTask
        var arguments: StatementArguments = []
        let total: Int
        switch scope {
        case let .project(id):
            condition = "t.project_id = ? AND " + condition
            arguments = [id.rawValue]
            if try hiddenProjects(db, archivedToo: false).contains(id) {
                total = 0
            } else if let counts = try counter?.counts(db) {
                total = counts[id] ?? 0
            } else {
                total = try completedCount(db, project: id)
            }
        case .all:
            // An archived project's completed tasks are on its own screen only (issue #418).
            condition += " AND " + projectNotArchived
            let counts = try counter?.counts(db) ?? completedCountsByProject(db)
            let hidden = try hiddenProjects(db, archivedToo: true)
            total = counts.reduce(0) { sum, entry in
                entry.key.map(hidden.contains) == true ? sum : sum + entry.value
            }
        }
        let rows = try tasks(
            db, where: condition, arguments: arguments + [Int64(max(limit, 0))],
            suffix: "ORDER BY t.completed_at DESC, t.id LIMIT ?", unreadable: unreadable)
        return CompletedPage(tasks: CompletedList.tasks(rows, in: scope), totalCount: total)
    }

    /// Tombstones, and with `includingLiveChildren` every task that has a parent. With
    /// `unreadable`, a task that cannot be decoded is left out (the Trash list); without, it
    /// throws (restore).
    static func trashTasks(
        _ db: Database, includingLiveChildren: Bool, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        let condition = includingLiveChildren ? "t.deleted_at IS NOT NULL OR t.parent_id IS NOT NULL" : "t.deleted_at IS NOT NULL"
        let sql = "SELECT \(taskColumns(includeDetails: false)) FROM tasks t WHERE \(condition)"
        let cursor = try Row.fetchCursor(db, sql: sql)
        var result: [TaskItem] = []
        while let row = try cursor.next() {
            if let task = try readable(row[0], unreadable, { try decodeTask(row) }) { result.append(task) }
        }
        return result
    }

    /// Tasks matching `condition`, with their derived sync states, unordered unless
    /// `suffix` (an `ORDER BY` and `LIMIT`) says otherwise.
    private static func tasks(
        _ db: Database,
        from source: String = "tasks t",
        where condition: String,
        arguments: StatementArguments = [],
        suffix: String = "",
        includeDetails: Bool = true,
        unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        let statement = try db.cachedStatement(
            sql: "SELECT \(taskColumns(includeDetails: includeDetails)) FROM \(source) WHERE \(condition)"
                + (suffix.isEmpty ? "" : " \(suffix)"))
        let rows = try Row.fetchCursor(statement, arguments: arguments)
        var result: [TaskItem] = []
        while let row = try rows.next() {
            if let task = try readable(row[0], unreadable, { try decodeTask(row) }) { result.append(task) }
        }
        // A column-free EXISTS registers the entire table with GRDB. Read one status
        // instead so a retry that only increments attempts leaves this list alone.
        guard !result.isEmpty, try Row.fetchOne(db, sql: "SELECT status FROM pending_ops LIMIT 1") != nil
        else { return result }
        let statuses = try taskStatuses(db, taskIDs: result.map(\.id))
        for index in result.indices {
            result[index].syncState = QueryLogic.syncState(from: statuses[result[index].id.rawValue] ?? [])
        }
        return result
    }

    /// The most characters of a note a list row carries: what the row's notes preview
    /// scans (`NotesPreview.scannedLength` in OpenTodoDesignSystem, 1,000) and one more,
    /// so the preview still sees that the note goes on. Notes can be 64 KB.
    static let rowNotesLength = 1_001

    /// A list row's notes (issue #384): the start of a plaintext note, for the preview
    /// under the row's title, and nothing for an end-to-end encrypted one (`enc:v<n>:…`,
    /// `EncryptedValue`), so no ciphertext reaches a list. The whole note is read by the
    /// detail queries only.
    private static let rowNotes = """
        CASE WHEN t.notes GLOB 'enc:v[0-9]*:*' THEN NULL ELSE substr(t.notes, 1, \(rowNotesLength)) END
        """

    /// The columns ``decodeTask(_:)`` reads, in its order (`t` is the tasks alias).
    /// List rows use the same metadata and order without the location payload, and with
    /// only the start of a plaintext note (``rowNotes``).
    private static func taskColumns(includeDetails: Bool = true) -> String {
        let notes = includeDetails ? "t.notes" : rowNotes
        let location = includeDetails ? "t.location" : "NULL"
        return """
            t.id, t.title, \(notes), t.due_date, t.due_time, t.due_tz, t.priority, t.label_ids,
            t.completed_at, t.deleted_at, t.project_id, t.section_id, t.parent_id, t.created_at, t.position,
            t.recurrence, t.series_id, t.occurrence_date, t.skipped, t.has_note_doc,
            t.deadline, t.start, t.evening, \(location), t.day_part, t.sector, t.workspace_id, t.assignee_id,
            t.estimate_minutes
            """
    }

    /// Decodes a row selected with ``taskColumns``. Reads columns by position: this is
    /// the hot path of every list query.
    static func decodeTask(_ row: Row) throws -> TaskItem {
        let id: String = row[0]
        let due = try decodeDue(date: row[3], time: row[4], timeZone: row[5], taskID: id)
        let labels = try decodeLabels(row[7], taskID: id)
        let completedAt: Int64? = row[8]
        let deletedAt: Int64? = row[9]
        let projectID: String? = row[10]
        let sectionID: String? = row[11]
        let parentID: String? = row[12]
        let createdAt: Int64 = row[13]
        let title: String = row[1]
        let notes: String? = row[2]
        let priority: Int = row[6]
        let position: Double = row[14]
        let recurrence: String? = row[15]
        let seriesID: String? = row[16]
        let occurrenceDate: String? = row[17]
        let skipped: Bool = row[18]
        let hasNoteDocument: Bool = row[19]
        let deadline = try decodeDeadline(row[20], taskID: id)
        let start = try decodeStart(row[21], taskID: id)
        let evening: Bool = row[22]
        let location = try TaskLocation.fromStorage(row[23], taskID: id)
        let dayPart = try decodeDayPart(row[24], taskID: id)
        let sector: String? = row[25]
        let workspaceID: String? = row[26]
        let assigneeID: String? = row[27]
        let estimateMinutes: Int? = row[28]
        return TaskItem(
            id: TaskID(id),
            title: title,
            notes: notes,
            due: due,
            priority: priority,
            deadline: deadline,
            start: start,
            evening: evening,
            dayPart: dayPart,
            sector: sector.flatMap(TimeSector.init(wireValue:)),
            estimateMinutes: TaskItem.validEstimate(estimateMinutes),
            labelIDs: labels,
            location: location,
            completedAt: completedAt.map { Date(unixMilliseconds: $0) },
            deletedAt: deletedAt.map { Date(unixMilliseconds: $0) },
            projectID: projectID.map { ProjectID($0) },
            sectionID: sectionID.map { SectionID($0) },
            parentID: parentID.map { TaskID($0) },
            workspaceID: workspaceID.map { WorkspaceID($0) },
            assigneeID: assigneeID.map { UserID($0) },
            createdAt: Date(unixMilliseconds: createdAt),
            position: position,
            serverFacts: TaskServerFacts(
                recurrence: recurrence, seriesID: seriesID.map { TaskID($0) },
                occurrenceDate: occurrenceDate.flatMap(CalendarDay.init), isSkipped: skipped,
                hasNoteDocument: hasNoteDocument)
        )
    }

    /// The due value from the `due_date`, `due_time` and `due_tz` columns; `nil` without
    /// a date.
    private static func decodeDue(date: String?, time: String?, timeZone: String?, taskID: String) throws -> Due? {
        guard let date else { return nil }
        guard let day = CalendarDay(date) else {
            throw LocalStoreError.corruptValue("tasks.due_date of \(taskID)")
        }
        var wallTime: WallTime?
        if let time {
            guard let parsed = WallTime(time) else {
                throw LocalStoreError.corruptValue("tasks.due_time of \(taskID)")
            }
            wallTime = parsed
        }
        return Due(date: day, time: wallTime, timeZoneIdentifier: timeZone)
    }

    /// The `deadline` column: `"YYYY-MM-DD"` or NULL.
    private static func decodeDeadline(_ text: String?, taskID: String) throws -> CalendarDay? {
        guard let text else { return nil }
        guard let day = CalendarDay(text) else { throw LocalStoreError.corruptValue("tasks.deadline of \(taskID)") }
        return day
    }

    /// The `start` column: `"someday"`, `"YYYY-MM-DD"` or NULL.
    private static func decodeStart(_ text: String?, taskID: String) throws -> StartValue? {
        guard let text else { return nil }
        guard let start = StartValue(wireValue: text) else {
            throw LocalStoreError.corruptValue("tasks.start of \(taskID)")
        }
        return start
    }

    /// The `day_part` column: `"morning"`, `"afternoon"` or NULL (WP-27c).
    private static func decodeDayPart(_ text: String?, taskID: String) throws -> DayPart? {
        guard let text else { return nil }
        guard let part = DayPart(wireValue: text) else {
            throw LocalStoreError.corruptValue("tasks.day_part of \(taskID)")
        }
        return part
    }

    /// Label IDs are stored as a JSON array of strings; most tasks have none.
    private static func decodeLabels(_ text: String, taskID: String) throws -> [LabelID] {
        if text == "[]" { return [] }
        do {
            return try JSONDecoder().decode([String].self, from: Data(text.utf8)).map { LabelID($0) }
        } catch {
            throw LocalStoreError.corruptValue("tasks.label_ids of \(taskID)")
        }
    }

    // MARK: Projects

    static func visibleProjects(_ db: Database) throws -> [Project] {
        try Row.fetchAll(db, sql: "SELECT * FROM projects WHERE deleted_at IS NULL")
            .map(decodeProject)
            .sortedForList()
    }

    static func decodeProject(_ row: Row) -> Project {
        let parentID: String? = row["parent_id"]
        let workspaceID: String? = row["workspace_id"]
        return Project(
            id: ProjectID(row["id"] as String),
            name: row["name"],
            position: row["position"],
            parentID: parentID.map { ProjectID($0) },
            color: row["color"],
            workspaceID: workspaceID.map { WorkspaceID($0) },
            isArchived: row["archived"]
        )
    }

    // MARK: Sections and labels

    /// A section its project's screen shows (`s` is the sections alias): not deleted, and the project not
    /// deleted.
    private static let visibleSection = "s.deleted_at IS NULL AND \(isVisibleProject(of: "s"))"

    /// Visible sections of a project.
    static func sections(_ db: Database, projectID: ProjectID) throws -> [ProjectSection] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM sections s WHERE s.project_id = ? AND \(visibleSection)",
            arguments: [projectID.rawValue]
        ).map(decodeSection).sortedForList()
    }

    /// The project's tasks under its section headings (``SectionGrouping``).
    static func groupedProject(
        _ db: Database, projectID: ProjectID, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [SectionGroup] {
        SectionGrouping.groups(
            of: projectID,
            tasks: try projectTasks(db, id: projectID, includeDetails: includeDetails, unreadable: unreadable),
            sections: try sections(db, projectID: projectID))
    }

    /// ``groupedProject(_:projectID:includeDetails:unreadable:)`` of each of `ids`: one query for all their
    /// tasks, one for the tasks' sync states and one for all their sections, however many projects there
    /// are. Each project seeks its own open tasks, so neither those of the others nor the completed
    /// history are read.
    static func groupedProjects(
        _ db: Database, ids: Set<ProjectID>, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [ProjectID: [SectionGroup]] {
        guard !ids.isEmpty else { return [:] }
        let json = String(decoding: try JSONEncoder().encode(ids.map(\.rawValue)), as: UTF8.self)
        let tasks = Dictionary(
            grouping: try tasks(
                db, from: "json_each(?) ids CROSS JOIN tasks t ON t.project_id = ids.value", where: openProjectTask,
                arguments: [json], includeDetails: includeDetails, unreadable: unreadable),
            by: \.projectID)
        let sections = Dictionary(
            grouping: try Row.fetchAll(
                db,
                sql: """
                    SELECT s.* FROM json_each(?) ids CROSS JOIN sections s ON s.project_id = ids.value
                    WHERE \(visibleSection)
                    """, arguments: [json]
            ).map(decodeSection),
            by: \.projectID)
        return Dictionary(
            uniqueKeysWithValues: ids.map { id in
                (id, SectionGrouping.groups(of: id, tasks: tasks[id] ?? [], sections: sections[id] ?? []))
            })
    }

    static func visibleLabels(_ db: Database) throws -> [TaskLabel] {
        try Row.fetchAll(db, sql: "SELECT * FROM labels WHERE deleted_at IS NULL").map(decodeLabel).sortedForList()
    }

    /// Start with the requested label's members. The task predicates are the same ones
    /// used by the other open lists.
    private static let labelTaskSource = "task_label_membership m CROSS JOIN tasks t ON t.id = m.task_id"

    /// An open task a label's list shows (`t` is the tasks alias). ``labelTasks(_:labelID:)`` lists these and
    /// ``labelCounts(_:)`` counts them, so a label's count and its list agree.
    private static let openLabelTask = "\(openProjectTask) AND \(projectNotArchived)"

    /// Open tasks carrying a visible label.
    static func labelTasks(
        _ db: Database, labelID: LabelID, includeDetails: Bool = true, unreadable: UnreadableTasks? = nil
    ) throws -> [TaskItem] {
        try tasks(db, from: labelTaskSource, where: """
            m.label_id = ? AND \(openLabelTask)
                AND EXISTS (SELECT 1 FROM labels l WHERE l.id = m.label_id AND l.deleted_at IS NULL)
            """, arguments: [labelID.rawValue], includeDetails: includeDetails, unreadable: unreadable
        ).sortedForList()
    }

    /// How many tasks ``labelTasks(_:labelID:)`` lists for each visible label, `0` included: one query,
    /// however many labels there are.
    ///
    /// It starts with the open tasks, so the completed history is not read. The lists leave out a task that
    /// cannot be decoded. Only a label with a task that may be one (``surelyDecodable``) is counted row by row.
    static func labelCounts(_ db: Database, unreadable: UnreadableTasks? = nil) throws -> [LabelID: Int] {
        let visible = try String.fetchAll(db.cachedStatement(sql: "SELECT id FROM labels WHERE deleted_at IS NULL"))
        var counts = Dictionary(visible.map { (LabelID($0), 0) }, uniquingKeysWith: { first, _ in first })
        guard !counts.isEmpty else { return counts }
        var doubtful: [LabelID] = []
        let rows = try Row.fetchCursor(db.cachedStatement(sql: """
            SELECT m.label_id, COUNT(*), COUNT(CASE WHEN (\(surelyDecodable)) IS NOT TRUE THEN 1 END)
            FROM tasks t CROSS JOIN task_label_membership m ON m.task_id = t.id
            WHERE \(openLabelTask)
            GROUP BY m.label_id
            """))
        while let row = try rows.next() {
            let label = LabelID(row[0] as String)
            guard counts[label] != nil else { continue }
            counts[label] = row[1]
            let unsure: Int = row[2]
            if unsure > 0 { doubtful.append(label) }
        }
        for label in doubtful { counts[label] = try decodedLabelCount(db, label, unreadable) }
        return counts
    }

    /// The tasks of one label that can be decoded, counted by decoding them.
    private static func decodedLabelCount(
        _ db: Database, _ label: LabelID, _ unreadable: UnreadableTasks?
    ) throws -> Int {
        let rows = try Row.fetchCursor(
            db.cachedStatement(sql: """
                SELECT \(taskColumns(includeDetails: false)) FROM \(labelTaskSource)
                WHERE m.label_id = ? AND \(openLabelTask)
                """),
            arguments: [label.rawValue])
        var count = 0
        while let row = try rows.next() {
            if try readable(row[0], unreadable, { try decodeTask(row) }) != nil { count += 1 }
        }
        return count
    }

    /// `true` only for a task (`t` is the tasks alias) that ``decodeTask(_:)`` reads as a list row. For anything
    /// unusual it is not, also when the value can be read: an early year, an escape in the label list.
    /// The label list has labels here, so it is JSON (the triggers of `task_label_membership`).
    /// SQLite can preserve hour 24 in `strftime`, but `WallTime` only accepts 00 through 23.
    private static let surelyDecodable = """
        t.label_ids GLOB '[[]"*"]' AND t.label_ids NOT GLOB '*,[^"]*' AND t.label_ids NOT GLOB '*\\*'
            AND json_valid(t.label_ids)
            AND (t.due_date IS NULL OR (\(isDay("t.due_date"))
                AND (t.due_time IS NULL OR (t.due_time < '24:00' AND strftime('%H:%M', t.due_time) IS t.due_time))))
            AND (t.deadline IS NULL OR (\(isDay("t.deadline"))))
            AND (t.start IS NULL OR t.start = 'someday' OR (\(isDay("t.start"))))
            AND (t.day_part IS NULL OR t.day_part IN ('morning', 'afternoon'))
        """

    /// SQLite writes a day back as it was only if it exists: 30 February becomes 1 or 2 March.
    private static func isDay(_ column: String) -> String {
        "\(column) >= '1583' AND date(\(column)) IS \(column)"
    }

    /// The tasks that are not deleted in a section, open and completed (issue #320).
    static func tasks(inSection id: SectionID, _ db: Database) throws -> [TaskItem] {
        try tasks(db, where: "t.deleted_at IS NULL AND t.section_id = ?", arguments: [id.rawValue])
    }

    /// The tasks that are not deleted that carry a label, open and completed (issue #320).
    static func tasks(carryingLabel id: LabelID, _ db: Database) throws -> [TaskItem] {
        try tasks(
            db, from: labelTaskSource, where: "m.label_id = ? AND t.deleted_at IS NULL",
            arguments: [id.rawValue])
    }

    static func decodeSection(_ row: Row) -> ProjectSection {
        let deletedAt: Int64? = row["deleted_at"]
        return ProjectSection(
            id: SectionID(row["id"] as String),
            name: row["name"],
            projectID: ProjectID(row["project_id"] as String),
            position: row["position"],
            color: row["color"],
            deletedAt: deletedAt.map(Date.init(unixMilliseconds:))
        )
    }

    static func decodeLabel(_ row: Row) -> TaskLabel {
        let deletedAt: Int64? = row["deleted_at"]
        let workspaceID: String? = row["workspace_id"]
        return TaskLabel(
            id: LabelID(row["id"] as String),
            name: row["name"],
            color: row["color"],
            position: row["position"],
            deletedAt: deletedAt.map(Date.init(unixMilliseconds:)),
            workspaceID: workspaceID.map { WorkspaceID($0) }
        )
    }

    // MARK: Saved locations and reminders (WP-45)

    static func visiblePlaces(_ db: Database) throws -> [Place] {
        try Row.fetchAll(db, sql: "SELECT * FROM places WHERE deleted_at IS NULL").map(decodePlace).sortedForList()
    }

    static func decodePlace(_ row: Row) -> Place {
        let address: String? = row["address"]
        let geo: String? = row["geo"]
        let createdAt: Int64? = row["created_at"]
        let deletedAt: Int64? = row["deleted_at"]
        return Place(
            id: PlaceID(row["id"] as String),
            name: row["name"],
            address: address,
            geo: geo.flatMap { text in
                // Stored by this client as the wire JSON; a broken column reads as no point.
                (try? JSONDecoder().decode(RawJSON.self, from: Data(text.utf8))).flatMap(PlaceGeo.init(wire:))
            },
            position: row["position"],
            createdAt: createdAt.map(Date.init(unixMilliseconds:)),
            deletedAt: deletedAt.map(Date.init(unixMilliseconds:))
        )
    }

    /// Every reminder of a task, deleted ones included, by creation time and ID.
    static func reminders(_ db: Database, taskID: TaskID) throws -> [Reminder] {
        try Row.fetchAll(db, sql: "SELECT * FROM reminders WHERE task_id = ?", arguments: [taskID.rawValue])
            .map(decodeReminder).sortedForList()
    }

    /// The reminders of a task that are not deleted.
    static func liveReminders(_ db: Database, taskID: TaskID) throws -> [Reminder] {
        try Row.fetchAll(
            db, sql: "SELECT * FROM reminders WHERE task_id = ? AND deleted_at IS NULL", arguments: [taskID.rawValue]
        ).map(decodeReminder).sortedForList()
    }

    /// Every reminder that is not deleted.
    static func liveReminders(_ db: Database) throws -> [Reminder] {
        try Row.fetchAll(db, sql: "SELECT * FROM reminders WHERE deleted_at IS NULL").map(decodeReminder)
    }

    static func decodeReminder(_ row: Row) -> Reminder {
        func date(_ column: String) -> Date? {
            let value: Int64? = row[column]
            return value.map(Date.init(unixMilliseconds:))
        }
        let kind: String? = row["kind"]
        return Reminder(
            id: ReminderID(row["id"] as String),
            taskID: TaskID(row["task_id"] as String),
            kind: kind.map(ReminderKind.init(rawValue:)),
            offsetMinutes: row["offset_minutes"],
            fireAt: date("fire_at"),
            radiusMeters: row["radius_m"],
            deliveredAt: date("delivered_at"),
            dismissedAt: date("dismissed_at"),
            createdAt: date("created_at"),
            deletedAt: date("deleted_at")
        )
    }

    // MARK: Comments (issue #159)

    /// Every comment of a task, deleted ones included, by creation time and ID.
    static func comments(_ db: Database, taskID: TaskID) throws -> [TaskComment] {
        try Row.fetchAll(db, sql: "SELECT * FROM comments WHERE task_id = ?", arguments: [taskID.rawValue])
            .map(decodeComment).sorted(by: TaskComment.storedOrder)
    }

    static func decodeComment(_ row: Row) -> TaskComment {
        func date(_ column: String) -> Date? {
            let value: Int64? = row[column]
            return value.map(Date.init(unixMilliseconds:))
        }
        let parentID: String? = row["parent_id"]
        return TaskComment(
            id: CommentID(row["id"] as String),
            taskID: TaskID(row["task_id"] as String),
            authorID: row["author_id"],
            parentID: parentID.map(CommentID.init(rawValue:)),
            body: row["body"],
            createdAt: date("created_at"),
            editedAt: date("edited_at"),
            deletedAt: date("deleted_at"),
            guestName: row["guest_name"]
        )
    }

    // MARK: Outbox

    static func pendingOps(_ db: Database, filter: PendingOpFilter, limit: Int?) throws -> [PendingOp] {
        var sql = "SELECT * FROM pending_ops"
        var arguments: StatementArguments = []
        switch filter {
        case .sendable:
            sql += " WHERE status = 'pending'"
        case .all:
            break
        case let .command(id):
            sql += " WHERE command_id = ?"
            arguments = [id.rawValue]
        case let .entity(entity):
            sql += " WHERE entity = ? AND entity_id = ?"
            arguments = [entity.kind.rawValue, entity.id]
        }
        sql += " ORDER BY sequence"
        if let limit {
            sql += " LIMIT ?"
            _ = arguments.append(contentsOf: [max(0, limit)])
        }
        return try Row.fetchAll(db, sql: sql, arguments: arguments).map(decodePendingOp)
    }

    /// The command's ops and recorded outcome, read in one transaction (issue #75).
    static func commandRecord(_ db: Database, id: CommandID) throws -> CommandRecord {
        let ops = try pendingOps(db, filter: .command(id), limit: nil)
        let receipt = try WatchCommandReceipt.decode(
            Data.fetchOne(db, sql: "SELECT value FROM sync_meta WHERE key = ?", arguments: [WatchCommandReceipt.key(id)]))
        if let outcome = receipt?.outcome { return CommandRecord(ops: ops, outcome: outcome) }
        let log = try CommandOutcomeLog.decode(
            Data.fetchOne(db, sql: "SELECT value FROM sync_meta WHERE key = ?", arguments: [CommandOutcomeLog.key]))
        return CommandRecord(ops: ops, outcome: log.outcome(of: id))
    }

    static func decodePendingOp(_ row: Row) throws -> PendingOp {
        let commandID: String? = row["command_id"]
        let createdAt: Int64 = row["created_at"]
        return PendingOp(
            id: OpID(row["id"] as String),
            commandID: commandID.map { CommandID($0) },
            entity: EntityRef(kind: EntityKind(rawValue: row["entity"]), id: row["entity_id"]),
            field: row["field"],
            value: row["value"],
            ts: row["ts"],
            device: row["device"],
            sequence: row["sequence"],
            status: try decodeStatus(row["status"], detail: row["status_detail"]),
            attempts: row["attempts"],
            createdAt: Date(unixMilliseconds: createdAt)
        )
    }

    static func encodeStatus(_ status: PendingOpStatus) throws -> (String, String?) {
        switch status {
        case .pending:
            ("pending", nil)
        case let .failed(error):
            ("failed", String(decoding: try JSONEncoder().encode(error), as: UTF8.self))
        case let .rejected(reason):
            ("rejected", reason)
        }
    }

    /// A failed op whose error cannot be read is still a failed op: Retry must find it, and
    /// its task must stay in the lists.
    static func decodeStatus(_ status: String, detail: String?) throws -> PendingOpStatus {
        switch status {
        case "pending":
            return .pending
        case "failed":
            let error = detail.flatMap { try? JSONDecoder().decode(AppError.self, from: Data($0.utf8)) }
            return .failed(error ?? .contract())
        case "rejected":
            return .rejected(reason: detail ?? "")
        default:
            throw LocalStoreError.corruptValue("pending_ops.status \(status)")
        }
    }

    /// Statuses of one task's ops and of its reminders' ops, in outbox order
    /// (``QueryLogic/syncState(from:)``).
    private static func taskStatuses(_ db: Database, id: TaskID) throws -> [PendingOpStatus] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT status, status_detail FROM pending_ops
                WHERE (entity = 'task' AND entity_id = ?)
                   OR (entity = 'reminder' AND entity_id IN (SELECT id FROM reminders WHERE task_id = ?))
                ORDER BY sequence
                """,
            arguments: [id.rawValue, id.rawValue]
        ).map { try decodeStatus($0["status"], detail: $0["status_detail"]) }
    }

    /// Statuses of only these tasks and their reminders. Each branch seeks the existing
    /// entity index; a single JSON parameter supports result sets above SQLite's bind limit.
    private static func taskStatuses(_ db: Database, taskIDs: [TaskID]) throws -> [String: [PendingOpStatus]] {
        let ids = String(decoding: try JSONEncoder().encode(taskIDs.map(\.rawValue)), as: UTF8.self)
        let rows = try Row.fetchCursor(
            db, sql: """
                SELECT ids.value AS task_id, p.status, p.status_detail, p.sequence
                FROM json_each(?1) ids CROSS JOIN pending_ops p ON p.entity = 'task' AND p.entity_id = ids.value
                UNION ALL
                SELECT ids.value, p.status, p.status_detail, p.sequence
                FROM json_each(?1) ids CROSS JOIN reminders r ON r.task_id = ids.value
                CROSS JOIN pending_ops p ON p.entity = 'reminder' AND p.entity_id = r.id
                ORDER BY sequence
                """, arguments: [ids])
        var result: [String: [PendingOpStatus]] = [:]
        while let row = try rows.next() {
            result[row[0] as String, default: []].append(try decodeStatus(row[1], detail: row[2]))
        }
        return result
    }

    /// The counts of ``QueryLogic/summary(of:lastSyncedAt:)``, worked out by SQLite: every
    /// observer runs this after each outbox change, and a long offline queue is thousands of ops.
    static func outboxSummary(_ db: Database) throws -> OutboxSummary {
        guard let row = try Row.fetchOne(db.cachedStatement(sql: outboxCounts)), !(row["isIrregular"] as Bool) else {
            return try decodedOutboxSummary(db)
        }
        return OutboxSummary(
            pendingChangeCount: row["unsent"],
            failedChangeCount: row["failed"],
            rejectedChangeCount: row["rejected"],
            sendableOpCount: row["sendable"],
            lastSyncedAt: try syncCheckpoint(db).lastSyncedAt
        )
    }

    /// ``outboxSummary(_:)`` from decoded rows, for an outbox SQLite would count differently
    /// (``outboxCounts``). Throws for a status that cannot be read.
    static func decodedOutboxSummary(_ db: Database) throws -> OutboxSummary {
        let ops = try Row.fetchAll(db, sql: "SELECT id, command_id, status, status_detail FROM pending_ops")
            .map { row -> (commandID: CommandID?, opID: OpID, status: PendingOpStatus) in
                let commandID: String? = row["command_id"]
                return (
                    commandID.map { CommandID($0) },
                    OpID(row["id"] as String),
                    try decodeStatus(row["status"], detail: row["status_detail"])
                )
            }
        return QueryLogic.summary(of: ops, lastSyncedAt: try syncCheckpoint(db).lastSyncedAt)
    }

    /// One row of outbox counts. Commands are counted in their index; only ops that are not
    /// pending or have no command (the `NULL` group, each a change of its own) are grouped.
    ///
    /// SQLite compares IDs by their bytes, Swift by canonical equivalence. `isIrregular` is
    /// set when that could differ, for any ID that is not printable ASCII text, and for an
    /// unknown status. The IDs are checked joined together, which is cheaper than one by one;
    /// the lengths differ after a NUL, where `GLOB` stops reading.
    static let outboxCounts = """
        SELECT commands.total - others.refusedOnly + others.unsentAlone AS unsent,
            others.failed AS failed, others.rejected AS rejected,
            (SELECT COUNT(status) FROM pending_ops WHERE status = 'pending') AS sendable,
            commands.isIrregular OR others.isIrregular AS isIrregular
        FROM (
            SELECT COUNT(command) AS total,
                COALESCE(MAX(command >= x'') OR \(isIrregularText("group_concat(command, '')")), 0) AS isIrregular
            FROM (SELECT command_id AS command FROM pending_ops WHERE command_id IS NOT NULL GROUP BY command_id)
        ) commands, (
            SELECT COALESCE(SUM(CASE WHEN command IS NULL THEN pending + failed END), 0) AS unsentAlone,
                COALESCE(SUM(CASE WHEN command IS NULL THEN failed ELSE failed > 0 END), 0) AS failed,
                COALESCE(SUM(CASE WHEN command IS NULL THEN rejected ELSE rejected > 0 END), 0) AS rejected,
                COUNT(CASE WHEN command IS NOT NULL AND failed = 0 AND NOT EXISTS (
                    SELECT 1 FROM pending_ops p WHERE p.command_id = command AND p.status = 'pending'
                ) THEN 1 END) AS refusedOnly,
                COALESCE(MAX(pending + failed + rejected <> ops OR hasIrregularID), 0) AS isIrregular
            FROM (
                SELECT command_id AS command, COUNT(status) AS ops,
                    COUNT(CASE WHEN status = 'pending' THEN 1 END) AS pending,
                    COUNT(CASE WHEN status = 'failed' THEN 1 END) AS failed,
                    COUNT(CASE WHEN status = 'rejected' THEN 1 END) AS rejected,
                    command_id IS NULL AND (MAX(id >= x'')
                        OR \(isIrregularText("group_concat(CASE WHEN command_id IS NULL THEN id END, '')"))
                    ) AS hasIrregularID
                FROM pending_ops NOT INDEXED WHERE status <> 'pending' OR command_id IS NULL
                GROUP BY command_id
            )
        ) others
        """

    private static func isIrregularText(_ text: String) -> String {
        "length(\(text)) <> length(CAST(\(text) AS BLOB)) OR \(text) GLOB '*[^ -~]*'"
    }

    // MARK: Registers, sync state, drafts

    static func fieldRegisters(_ db: Database) throws -> [FieldRegister] {
        try Row.fetchAll(db, sql: "SELECT * FROM field_registers")
            .map(decodeRegister)
            .sorted { ($0.entity, $0.field) < ($1.entity, $1.field) }
    }

    static func decodeRegister(_ row: Row) -> FieldRegister {
        FieldRegister(
            entity: EntityRef(kind: EntityKind(rawValue: row["entity"]), id: row["entity_id"]),
            field: row["field"],
            value: row["value"],
            ts: row["ts"],
            device: row["device"]
        )
    }

    static func syncCheckpoint(_ db: Database) throws -> SyncCheckpoint {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM sync_state WHERE singleton = 1") else {
            throw LocalStoreError.corruptValue("sync_state is empty")
        }
        let lastSyncedAt: Int64? = row["last_synced_at"]
        return SyncCheckpoint(
            deviceID: row["device_id"],
            cursor: row["cursor"],
            generation: row["generation"],
            clock: HybridClock(last: row["clock_last"], offset: row["clock_offset"]),
            lastSyncedAt: lastSyncedAt.map(Date.init(unixMilliseconds:))
        )
    }

    static func drafts(_ db: Database) throws -> [Draft] {
        try Row.fetchAll(db, sql: "SELECT * FROM drafts").map { row in
            let createdAt: Int64 = row["created_at"]
            let updatedAt: Int64 = row["updated_at"]
            return Draft(
                id: DraftID(row["id"] as String),
                kind: DraftKind(rawValue: row["kind"]),
                payload: row["payload"],
                createdAt: Date(unixMilliseconds: createdAt),
                updatedAt: Date(unixMilliseconds: updatedAt)
            )
        }.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }
}
