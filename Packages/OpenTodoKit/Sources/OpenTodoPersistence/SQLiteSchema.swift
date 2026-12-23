import Foundation
import GRDB
import OpenTodoModel

/// Versioned schema migrations of ``SQLiteLocalStore``.
///
/// Rules: a migration that shipped is never edited; changes go into a new migration
/// appended at the end (`v2`, `v3`, …) with a test that migrates a database created
/// by the previous version.
///
/// A migration that only adds indexes is named with ``indexOnlySuffix`` (`v20-index`), so
/// that a version without it still opens the database it wrote (audit A-6): a TestFlight
/// build rolled back keeps working, and SQLite keeps the index up to date while the older
/// version writes. Such a migration runs nothing but `CREATE INDEX`, and each index is not
/// unique, indexes columns only (no expression) and uses SQLite's own collations: an older
/// version cannot write a row that breaks it (`IndexOnlyMigrationTests`). Everything else,
/// a unique index included, is a plain migration, which locks out the versions before it.
/// Builds before the index-only rule refuse even unknown `-index` migrations.
enum SQLiteSchema {
    /// Every migration, in order.
    static let migrationIdentifiers = [
        "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9", "v10", "v11", "v12",
        "v13", "v14", "v15", "v16", "v17", "v18", "v19", "v20-index", "v21",
    ]

    /// The end of the identifier of a migration that only adds indexes (`v20-index`).
    static let indexOnlySuffix = "-index"

    /// `true` when `identifier` names a migration that only adds indexes.
    static func isIndexOnly(_ identifier: String) -> Bool { identifier.hasSuffix(indexOnlySuffix) }

    /// `true` when the database names a migration of a newer version that this version
    /// cannot work with: one it does not know that adds more than indexes.
    static func isSuperseded(_ db: Database, by migrator: DatabaseMigrator) throws -> Bool {
        let known = Set(migrator.migrations)
        return try migrator.appliedIdentifiers(db).contains { !known.contains($0) && !isIndexOnly($0) }
    }

    static func migrator(deviceID: @escaping @Sendable () -> String) -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1)
            try db.execute(
                sql: "INSERT INTO sync_state (singleton, device_id) VALUES (1, ?)",
                arguments: [deviceID()]
            )
        }
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: v3)
        }
        migrator.registerMigration("v4") { db in
            try db.execute(sql: v4)
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: v5)
            try backfillTaskFacts(db)
        }
        migrator.registerMigration("v6") { db in
            try db.execute(sql: v6)
            try backfillPlanningFields(db)
        }
        migrator.registerMigration("v7") { db in
            try db.execute(sql: v7)
            try backfillLocations(db)
        }
        migrator.registerMigration("v8") { db in
            try db.execute(sql: v8)
        }
        migrator.registerMigration("v9") { db in
            try db.execute(sql: v9)
            try backfillDayPartsAndSectors(db)
        }
        migrator.registerMigration("v10") { db in
            try db.execute(sql: v10)
            try backfillWorkspaces(db)
        }
        migrator.registerMigration("v11") { db in
            try db.execute(sql: v11)
            try backfillAssignees(db)
        }
        migrator.registerMigration("v12") { db in
            try db.execute(sql: v12)
            try backfillComments(db)
        }
        migrator.registerMigration("v13") { db in
            try db.execute(sql: "CREATE INDEX reminders_scheduling ON reminders(id) WHERE deleted_at IS NULL")
        }
        migrator.registerMigration("v14") { db in
            try db.execute(sql: """
                CREATE INDEX field_registers_by_kind_field ON field_registers (entity, field, entity_id);
                """)
        }
        migrator.registerMigration("v15") { db in
            try db.execute(sql: """
                CREATE INDEX pending_ops_sendable_by_sequence ON pending_ops (sequence, entity, entity_id)
                    WHERE status = 'pending';
                CREATE INDEX pending_ops_sendable_by_entity ON pending_ops (entity, entity_id)
                    WHERE status = 'pending';
                """)
        }
        migrator.registerMigration("v16") { db in
            try db.execute(sql: taskLabelMembership)
        }
        migrator.registerMigration("v17") { db in
            try db.execute(sql: guardedFTSUpdate)
        }
        migrator.registerMigration("v18") { db in
            try db.execute(sql: v18)
            try backfillArchivedProjects(db)
        }
        migrator.registerMigration("v19") { db in
            try db.execute(sql: v19)
        }
        migrator.registerMigration("v20-index") { db in
            try db.execute(
                sql: """
                    CREATE INDEX tasks_envelope_candidates ON tasks(local_id) WHERE \(v20TaskCandidate);
                    CREATE INDEX projects_envelope_candidates ON projects(id) WHERE \(v20ProjectCandidate);
                    """)
        }
        migrator.registerMigration("v21") { db in
            try db.execute(sql: v21)
            try backfillEstimates(db)
        }
        return migrator
    }

    /// v21 (issue #68): `tasks.estimate_minutes`, a whole number of minutes from 1 to 10,080
    /// or NULL for no estimate, additive only (docs/server-contract.md, "Task fields").
    /// Before v21 the sync engine already kept it as a register without a column, so existing
    /// rows are filled in the same migration: today's timeline is right at the first launch,
    /// without waiting for the server to send the field again.
    static let v21 = """
        ALTER TABLE tasks ADD COLUMN estimate_minutes INTEGER;
        """

    /// Fills the v21 column with the winner of each task's register and its unconfirmed ops,
    /// as the sync engine's row materializer derives it (``SyncedRows/winners(registers:pending:)``,
    /// ``SyncedRows/estimateMinutes(_:)``): earlier versions copied `estimate_minutes` with a
    /// task moved to another sharing scope or restored from the Trash, so the outbox can hold
    /// an op for it. A value that does not decode, or is out of range, is left out and the
    /// column stays NULL; a task without a row changes nothing.
    private static func backfillEstimates(_ db: Database) throws {
        var registers: [EntityRef: [FieldRegister]] = [:]
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM field_registers WHERE entity = 'task' AND field = 'estimate_minutes'")
        for row in rows {
            let register = SQLiteQueries.decodeRegister(row)
            registers[register.entity, default: []].append(register)
        }
        var pending: [EntityRef: [PendingOp]] = [:]
        for op in try SQLiteQueries.pendingOps(db, filter: .all, limit: nil)
        where op.entity.kind == .task && op.field == "estimate_minutes" {
            pending[op.entity, default: []].append(op)
        }
        for entity in Set(registers.keys).union(pending.keys) {
            let winners = SyncedRows.winners(registers: registers[entity] ?? [], pending: pending[entity] ?? [])
            guard let winner = winners["estimate_minutes"],
                let estimate = try? SyncedRows.estimateMinutes(winner.value)
            else { continue }
            try db.execute(
                sql: "UPDATE tasks SET estimate_minutes = ? WHERE id = ?", arguments: [estimate, entity.id])
        }
    }

    /// v20: an inactive account must be checked even outside the search hits. Index
    /// only IDs of possible envelopes. SQLite updates membership on every relevant
    /// write, including a restore or a write by an older app. Keep these predicates
    /// immutable and use a new migration if the envelope format changes.
    static let v20TaskCandidate = """
        deleted_at IS NULL AND (
            title GLOB 'enc:v[0-9]*:*' OR notes GLOB 'enc:v[0-9]*:*' OR location GLOB '"enc:v[0-9]*:*')
        """
    static let v20ProjectCandidate = "deleted_at IS NULL AND name GLOB 'enc:v[0-9]*:*'"

    /// v19: the completed history, which only grows. Both indexes hold exactly the rows of
    /// `SQLiteQueries.completedRow`, so the Completed list reads its page in order and the
    /// counts need no task row (SQLite only takes an index as covering when it also has the
    /// columns of its own condition, hence `deleted_at` and `skipped`). Without them each
    /// commit scanned every completed task. Only indexes: no row is changed.
    static let v19 = """
        CREATE INDEX tasks_completed ON tasks (completed_at DESC, id, project_id, deleted_at, skipped)
            WHERE completed_at IS NOT NULL AND deleted_at IS NULL AND skipped = 0;
        CREATE INDEX tasks_completed_by_project ON tasks (project_id, completed_at DESC, id, deleted_at, skipped)
            WHERE completed_at IS NOT NULL AND deleted_at IS NULL AND skipped = 0;
        """

    /// v18 (issue #418): `projects.archived`, the project's `archived` boolean, additive
    /// only (upstream docs/sync.md v1.15.0, "Schema (v1)"). Before v18 the sync engine
    /// already kept it as a register without a column, so existing rows are filled from the
    /// stored registers in the same migration: archived projects are in their own section
    /// at the first launch, without waiting for the server to send the field again.
    static let v18 = """
        ALTER TABLE projects ADD COLUMN archived INTEGER NOT NULL DEFAULT 0;
        """

    /// Fills the v18 column from the stored registers, decoded as the sync engine's row
    /// materializer decodes them (``SyncedRows/isArchived(_:field:)``). The only op an
    /// earlier version of this client wrote for the field is `archived: false` on a project
    /// it created, which the new column already says, so the outbox is not read. A value
    /// that does not decode is left out and the column stays 0; a register of a project
    /// without a row changes nothing.
    private static func backfillArchivedProjects(_ db: Database) throws {
        let rows = try Row.fetchAll(
            db, sql: "SELECT entity_id, value FROM field_registers WHERE entity = 'project' AND field = 'archived'")
        for row in rows {
            let id: String = row["entity_id"]
            let value: Data = row["value"]
            guard (try? SyncedRows.isArchived(value, field: "project.archived")) == true else { continue }
            try db.execute(sql: "UPDATE projects SET archived = 1 WHERE id = ?", arguments: [id])
        }
    }

    /// v16: a transactional projection of the JSON label list. Labels can arrive after
    /// their tasks, so only the task has a foreign key. The label-first primary key also
    /// deduplicates lists whose JSON contains repeated IDs.
    private static let taskLabelMembership = """
        CREATE TABLE task_label_membership (
            label_id TEXT NOT NULL,
            task_id TEXT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
            PRIMARY KEY (label_id, task_id)
        ) WITHOUT ROWID;
        CREATE INDEX task_label_membership_by_task ON task_label_membership (task_id);
        INSERT OR IGNORE INTO task_label_membership (label_id, task_id)
            SELECT j.value, t.id FROM tasks t, json_each(t.label_ids) j WHERE j.type = 'text';
        CREATE TRIGGER tasks_labels_insert AFTER INSERT ON tasks BEGIN
            INSERT OR IGNORE INTO task_label_membership (label_id, task_id)
                SELECT value, new.id FROM json_each(new.label_ids) WHERE type = 'text';
        END;
        CREATE TRIGGER tasks_labels_update AFTER UPDATE OF label_ids ON tasks
        WHEN new.label_ids IS NOT old.label_ids BEGIN
            DELETE FROM task_label_membership WHERE task_id = old.id;
            INSERT OR IGNORE INTO task_label_membership (label_id, task_id)
                SELECT value, new.id FROM json_each(new.label_ids) WHERE type = 'text';
        END;
        """

    /// v17: the upsert assigns title and notes even on changes to other fields. Leave
    /// the existing FTS document in place when both values are unchanged.
    private static let guardedFTSUpdate = """
        DROP TRIGGER tasks_fts_update;
        CREATE TRIGGER tasks_fts_update AFTER UPDATE OF title, notes ON tasks
        WHEN new.title IS NOT old.title OR new.notes IS NOT old.notes BEGIN
            DELETE FROM tasks_fts WHERE rowid = old.local_id;
            INSERT INTO tasks_fts (rowid, title, notes)
                VALUES (new.local_id, new.title, coalesce(new.notes, ''));
        END;
        """

    /// v11 (issue #159): the task's `assignee_id` (an account ID, or NULL for nobody),
    /// additive only (upstream docs/sync.md v1.15.0, "Schema (v1)": "`assignee_id` (account
    /// id or null)"), with a partial index for Assigned to me (most tasks have none). Before
    /// v11 the sync engine already kept it as a register without a column, so existing rows
    /// are filled in the same migration: Assigned to me and the hidden tasks of others are
    /// right at the first launch.
    static let v11 = """
        ALTER TABLE tasks ADD COLUMN assignee_id TEXT;
        CREATE INDEX tasks_by_assignee ON tasks (assignee_id) WHERE assignee_id IS NOT NULL;
        """

    /// Fills the v11 column with the winner of each task's register and its unconfirmed
    /// ops, as the sync engine's row materializer derives it (``SyncedRows/winners(registers:pending:)``,
    /// ``SyncedRows/assigneeID(_:field:)``): earlier versions wrote `assignee_id` in the undo
    /// of an occurrence action (issue #221), so the outbox can hold an op for it. A value
    /// that does not decode is left out and the column stays NULL; a task without a row
    /// changes nothing.
    private static func backfillAssignees(_ db: Database) throws {
        var registers: [EntityRef: [FieldRegister]] = [:]
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM field_registers WHERE entity = 'task' AND field = 'assignee_id'")
        for row in rows {
            let register = SQLiteQueries.decodeRegister(row)
            registers[register.entity, default: []].append(register)
        }
        var pending: [EntityRef: [PendingOp]] = [:]
        for op in try SQLiteQueries.pendingOps(db, filter: .all, limit: nil)
        where op.entity.kind == .task && op.field == "assignee_id" {
            pending[op.entity, default: []].append(op)
        }
        for entity in Set(registers.keys).union(pending.keys) {
            let winners = SyncedRows.winners(registers: registers[entity] ?? [], pending: pending[entity] ?? [])
            guard let winner = winners["assignee_id"],
                let assignee = try? SyncedRows.assigneeID(winner.value, field: "task.assignee_id")
            else { continue }
            try db.execute(
                sql: "UPDATE tasks SET assignee_id = ? WHERE id = ?", arguments: [assignee.rawValue, entity.id])
        }
    }

    /// v12 (issue #159, comments and team notifications), additive only:
    /// - `comments`: the comments of every task (upstream docs/sync.md v1.15.0, "Schema
    ///   (v1)", `comment`). Before v12 the sync engine already kept comment ops as
    ///   registers without rows, so they are filled from the stored registers in the same
    ///   migration: a task's thread shows at the first launch, without waiting for the
    ///   server to send it again. Times in Unix milliseconds; no foreign key, as for
    ///   reminders: a comment may point at a task this device has not received yet.
    /// - `task_authors`: who created a task, from the `actor` of its pulled `created_at` op
    ///   ("served ops only: the author's account id", docs/sync.md "Operation"), for the
    ///   comment notification on a task the user created. Registers do not keep the actor,
    ///   so it starts empty.
    static let v12 = """
        CREATE TABLE comments (
            id TEXT PRIMARY KEY NOT NULL,
            task_id TEXT NOT NULL,
            author_id TEXT NOT NULL,
            parent_id TEXT,
            body TEXT NOT NULL,
            created_at INTEGER,
            edited_at INTEGER,
            deleted_at INTEGER,
            guest_name TEXT
        );
        CREATE INDEX comments_by_task ON comments (task_id);

        CREATE TABLE task_authors (
            task_id TEXT PRIMARY KEY NOT NULL,
            account_id TEXT NOT NULL
        );
        """

    /// Fills `comments` from the stored registers and the unconfirmed ops (no earlier
    /// version wrote comments, but the outbox is read anyway, as for reminders in v7),
    /// derived exactly as the sync engine's row materializer does
    /// (``SyncedRows/comment(_:current:winners:)``). A comment without a known task or
    /// author has no row.
    private static func backfillComments(_ db: Database) throws {
        let transaction = SQLiteTransaction(db: db, faultInjector: nil)
        var registers: [EntityRef: [FieldRegister]] = [:]
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM field_registers WHERE entity = ? ORDER BY entity_id, field",
            arguments: [EntityKind.comment.rawValue])
        for row in rows {
            let register = SQLiteQueries.decodeRegister(row)
            registers[register.entity, default: []].append(register)
        }
        var pending: [EntityRef: [PendingOp]] = [:]
        for op in try SQLiteQueries.pendingOps(db, filter: .all, limit: nil) where op.entity.kind == .comment {
            pending[op.entity, default: []].append(op)
        }
        for entity in Set(registers.keys).union(pending.keys) {
            let winners = SyncedRows.winners(registers: registers[entity] ?? [], pending: pending[entity] ?? [])
            if let row = SyncedRows.comment(CommentID(entity.id), current: nil, winners: winners).row {
                try transaction.upsertComment(row)
            }
        }
    }

    /// v10 (issue #196): the `workspace_id` of tasks, projects and labels (a workspace ID,
    /// or NULL for the account's default workspace), additive only (upstream docs/sync.md
    /// v1.15.0, "Sharing scopes"). Before v10 the sync engine already kept it as a register
    /// without a column, so existing rows are filled from the stored registers in the same
    /// migration: the workspace switcher partitions the lists at the first launch, without
    /// waiting for the server to send the field again.
    static let v10 = """
        ALTER TABLE tasks ADD COLUMN workspace_id TEXT;
        ALTER TABLE projects ADD COLUMN workspace_id TEXT;
        ALTER TABLE labels ADD COLUMN workspace_id TEXT;
        """

    /// Fills the v10 columns from the stored registers, decoded as the sync engine's row
    /// materializer decodes them (``SyncedRows/workspaceID(_:field:)``). Only
    /// server-confirmed registers exist for the field: no earlier version of this client
    /// wrote it, so the outbox holds no op for it. A value that does not decode is left out
    /// and the column stays NULL; a register of an entity without a row changes nothing.
    private static func backfillWorkspaces(_ db: Database) throws {
        let tables = ["task": "tasks", "project": "projects", "label": "labels"]
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT entity, entity_id, value FROM field_registers
                WHERE field = 'workspace_id' AND entity IN ('task', 'project', 'label')
                """)
        for row in rows {
            let entity: String = row["entity"]
            guard let table = tables[entity] else { continue }
            let id: String = row["entity_id"]
            let value: Data = row["value"]
            // A null value is the default workspace, which the new column already says.
            guard let workspace = try? SyncedRows.workspaceID(value, field: "\(entity).workspace_id") else {
                continue
            }
            // `table` is one of the three fixed table names above.
            try db.execute(
                sql: "UPDATE \(table) SET workspace_id = ? WHERE id = ?", arguments: [workspace.rawValue, id])
        }
    }

    /// v9 (WP-27c, issue #100): the planning fields `day_part` (`"morning"`, `"afternoon"`
    /// or NULL) and `sector` (the period exactly as stored, `"YYYY-Www"`, `"YYYY-MM"` or
    /// `"YYYY-Qn"`, or NULL for none), additive only (upstream docs/api.md v1.15.0, "Task
    /// fields"). Before v9 the sync engine already kept both as registers without columns,
    /// so existing rows are filled from the stored registers in the same migration: the
    /// Inbox (which a sector leaves) and Today's day-part groups are right at the first
    /// launch, without waiting for the server to send those fields again.
    static let v9 = """
        ALTER TABLE tasks ADD COLUMN day_part TEXT;
        ALTER TABLE tasks ADD COLUMN sector TEXT;
        """

    /// Fills the v9 columns from the stored registers, decoded exactly as the sync engine's
    /// row materializer decodes them (``SyncedRows/dayPart(_:)``, ``SyncedRows/sector(_:)``):
    /// an unknown day part reads as none, a sector string is kept as it came, `""` is no
    /// sector. Only server-confirmed registers exist for these fields: no earlier version
    /// of this client wrote them, so the outbox holds no op for them. A value that does
    /// not decode (not a string) is left out and the column stays NULL; a register for a
    /// task without a row changes nothing.
    private static func backfillDayPartsAndSectors(_ db: Database) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT entity_id, field, value FROM field_registers
                WHERE entity = 'task' AND field IN ('day_part', 'sector')
                """)
        for row in rows {
            let id: String = row["entity_id"]
            let value: Data = row["value"]
            let stored: String?
            do {
                switch row["field"] as String {
                case "day_part": stored = try SyncedRows.dayPart(value)?.wireValue
                case "sector": stored = try SyncedRows.sector(value)?.wireValue
                default: continue
                }
            } catch {
                continue
            }
            // `field` is `day_part` or `sector`, the column names.
            let field: String = row["field"]
            try db.execute(sql: "UPDATE tasks SET \(field) = ? WHERE id = ?", arguments: [stored, id])
        }
    }

    /// v8 (issue #136): an index on `tasks.parent_id`, for the task tree reads: a task's
    /// subtasks (``LocalStore/subtasksSnapshot(of:)``), the subtree that completing,
    /// deleting or moving a parent walks level by level. Partial: most tasks have no parent.
    /// Additive only; no data changes.
    static let v8 = """
        CREATE INDEX tasks_by_parent ON tasks (parent_id) WHERE parent_id IS NOT NULL;
        """

    /// v7 (WP-45, issue #92): the task's `location` (its wire value as JSON text, NULL for
    /// none), the saved locations (`places`) and the reminders of every kind (`reminders`),
    /// additive only. Before v7 the sync engine already kept all three as registers without
    /// rows, so they are filled from the stored registers in the same migration: a task's
    /// location and reminders show at the first launch, without waiting for the server to
    /// send them again.
    ///
    /// Columns hold model values, as for sections and labels: times in Unix milliseconds,
    /// `places.geo` and `tasks.location` as the wire JSON (an encrypted or unreadable value
    /// stays exactly as it came, so it is never rewritten). No foreign keys: a reminder may
    /// point at a task this device has not received yet or that was purged.
    static let v7 = """
        ALTER TABLE tasks ADD COLUMN location TEXT;

        CREATE TABLE places (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            address TEXT,
            geo TEXT,
            position REAL NOT NULL,
            created_at INTEGER,
            deleted_at INTEGER
        );

        CREATE TABLE reminders (
            id TEXT PRIMARY KEY NOT NULL,
            task_id TEXT NOT NULL,
            kind TEXT,
            offset_minutes INTEGER,
            fire_at INTEGER,
            radius_m INTEGER,
            delivered_at INTEGER,
            dismissed_at INTEGER,
            created_at INTEGER,
            deleted_at INTEGER
        );
        CREATE INDEX reminders_by_task ON reminders (task_id);
        """

    /// Fills the v7 columns and tables from the stored registers.
    ///
    /// - `tasks.location` and `places`: only server-confirmed registers exist; no earlier
    ///   version of this client wrote them, so the outbox holds no op for them.
    /// - `reminders`: earlier versions wrote the `fire_at` of relative and deadline
    ///   reminders with a due or deadline change (#77, #99), so the winner of each field is
    ///   taken from the register and the unconfirmed ops, exactly as the sync engine's row
    ///   materializer does (refused ops left out).
    ///
    /// A value that does not decode is left out, as the materializer does; a location
    /// register for a task without a row changes nothing.
    private static func backfillLocations(_ db: Database) throws {
        let locations = try Row.fetchAll(
            db, sql: "SELECT entity_id, value FROM field_registers WHERE entity = 'task' AND field = 'location'")
        for row in locations {
            let value: Data = row["value"]
            let location: TaskLocation?
            do {
                location = try SyncedRows.location(value)
            } catch {
                continue
            }
            try db.execute(
                sql: "UPDATE tasks SET location = ? WHERE id = ?",
                arguments: [location?.storageText, row["entity_id"] as String])
        }

        let transaction = SQLiteTransaction(db: db, faultInjector: nil)
        var registers: [EntityRef: [FieldRegister]] = [:]
        for kind in [EntityKind.place, .reminder] {
            let rows = try Row.fetchAll(
                db, sql: "SELECT * FROM field_registers WHERE entity = ? ORDER BY entity_id, field",
                arguments: [kind.rawValue])
            for row in rows {
                let register = SQLiteQueries.decodeRegister(row)
                registers[register.entity, default: []].append(register)
            }
        }
        var pending: [EntityRef: [PendingOp]] = [:]
        for op in try SQLiteQueries.pendingOps(db, filter: .all, limit: nil) where op.entity.kind == .reminder {
            pending[op.entity, default: []].append(op)
        }
        for entity in Set(registers.keys).union(pending.keys) {
            let winners = SyncedRows.winners(registers: registers[entity] ?? [], pending: pending[entity] ?? [])
            switch entity.kind {
            case .place:
                if let row = SyncedRows.place(PlaceID(entity.id), current: nil, winners: winners).row {
                    try transaction.upsertPlace(row)
                }
            case .reminder:
                if let row = SyncedRows.reminder(ReminderID(entity.id), current: nil, winners: winners).row {
                    try transaction.upsertReminder(row)
                }
            default:
                break
            }
        }
    }

    /// v6 (WP-27b, issue #85): the planning fields `deadline` (`"YYYY-MM-DD"` or NULL),
    /// `start` (`"someday"`, `"YYYY-MM-DD"` or NULL) and `evening` (0 or 1), as on the wire
    /// (upstream docs/sync.md v1.15.0, "Schema (v1)"). Before v6 the sync engine already
    /// kept them as registers without columns, so existing rows are filled from the stored
    /// registers in the same migration: Today, Upcoming, the Inbox and the counts are right
    /// at the first launch, without waiting for the server to send those fields again.
    ///
    /// The partial index serves Today's and Upcoming's deadline and start candidates.
    static let v6 = """
        ALTER TABLE tasks ADD COLUMN deadline TEXT;
        ALTER TABLE tasks ADD COLUMN start TEXT;
        ALTER TABLE tasks ADD COLUMN evening INTEGER NOT NULL DEFAULT 0;
        CREATE INDEX tasks_open_by_plan ON tasks (deadline, start)
            WHERE completed_at IS NULL AND deleted_at IS NULL AND (deadline IS NOT NULL OR start IS NOT NULL);
        """

    /// The register field names of the v6 columns (the sync engine's `TaskField` raw values).
    static let planningFields = ["deadline", "start", "evening"]

    /// Fills the v6 columns from the stored registers. Only server-confirmed registers
    /// exist for these fields: no earlier version of this client wrote them, so the
    /// outbox holds no op for them. A value that does not decode is left out and the
    /// column keeps its default (unset, `evening` false), as the sync engine's row
    /// materializer does with a value it cannot read; a register for a task without a
    /// row changes nothing.
    private static func backfillPlanningFields(_ db: Database) throws {
        let placeholders = planningFields.map { _ in "?" }.joined(separator: ", ")
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT entity_id, field, value FROM field_registers
                WHERE entity = 'task' AND field IN (\(placeholders))
                """,
            arguments: StatementArguments(planningFields))
        /// The decoded value (`.some(nil)` for JSON `null`), or `nil` when it does not decode.
        func decoded<T: Decodable>(_ type: T.Type, _ value: Data) -> T?? {
            do {
                return .some(try JSONDecoder().decode(T?.self, from: value))
            } catch {
                return nil
            }
        }
        for row in rows {
            let id: String = row["entity_id"]
            let field: String = row["field"]
            let value: Data = row["value"]
            let stored: (any DatabaseValueConvertible)?
            switch field {
            case "deadline":
                guard let day = decoded(CalendarDay.self, value) else { continue }
                stored = day?.description
            case "start":
                guard let start = decoded(StartValue.self, value) else { continue }
                stored = start?.wireValue
            case "evening":
                guard let evening = decoded(Bool.self, value) else { continue }
                stored = evening ?? false
            default:
                continue
            }
            // `field` is one of `planningFields`, the column names.
            try db.execute(sql: "UPDATE tasks SET \(field) = ? WHERE id = ?", arguments: [stored, id])
        }
    }

    /// v5 (#77, data safety): the server facts of a task that this client reads but never
    /// writes (`TaskServerFacts`): `recurrence`, `series_id`, `occurrence_date`,
    /// `skipped`, and whether `notes_doc` holds a document. They decide which writes the
    /// repository refuses, so existing rows are filled from the stored registers in the
    /// same migration instead of waiting for the next pull.
    static let v5 = """
        ALTER TABLE tasks ADD COLUMN recurrence TEXT;
        ALTER TABLE tasks ADD COLUMN series_id TEXT;
        ALTER TABLE tasks ADD COLUMN occurrence_date TEXT;
        ALTER TABLE tasks ADD COLUMN skipped INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE tasks ADD COLUMN has_note_doc INTEGER NOT NULL DEFAULT 0;
        """

    private static func backfillTaskFacts(_ db: Database) throws {
        let names = TaskFactField.allCases.map(\.rawValue)
        let placeholders = names.map { _ in "?" }.joined(separator: ", ")
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT entity_id, field, value FROM field_registers
                WHERE entity = 'task' AND field IN (\(placeholders))
                """,
            arguments: StatementArguments(names))
        var values: [String: [TaskFactField: Data]] = [:]
        for row in rows {
            guard let field = TaskFactField(rawValue: row["field"]) else { continue }
            values[row["entity_id"], default: [:]][field] = row["value"]
        }
        for (id, fields) in values {
            let facts = TaskServerFacts(values: fields)
            try db.execute(
                sql: """
                    UPDATE tasks SET recurrence = ?, series_id = ?, occurrence_date = ?, skipped = ?,
                        has_note_doc = ?
                    WHERE id = ?
                    """,
                arguments: [
                    facts.recurrence, facts.seriesID?.rawValue, facts.occurrenceDate?.description, facts.isSkipped,
                    facts.hasNoteDocument, id,
                ])
        }
    }

    /// v2 (WP-26): `projects.color`, the server's `color` string as it was sent (format
    /// unknown, see `Project.color`). Existing rows read `NULL` until the next pull.
    static let v2 = """
        ALTER TABLE projects ADD COLUMN color TEXT;
        """

    /// v3 (WP-30): `sync_meta`, small values the sync engine keeps beside `sync_state`
    /// and writes in the same transaction as the cursor: the last applied catch-up page
    /// (`backfillAck`), whether the first copy is complete (`latest_docs`), and the
    /// projects last listed as shared (`memberships`). Values are opaque to the store.
    static let v3 = """
        CREATE TABLE sync_meta (
            key TEXT PRIMARY KEY NOT NULL,
            value BLOB NOT NULL
        ) WITHOUT ROWID;
        """

    /// v4 (WP-27): `sections` and `labels`, the server's rows as they were sent (no wire
    /// mapping: model columns). Tombstones are kept (`deleted_at`), as for tasks. Tasks
    /// keep referencing them by ID (`tasks.section_id`, `tasks.label_ids`); no foreign
    /// keys, because a task may point at a section or label this device has not received
    /// yet or that was purged. Existing data is untouched; both tables start empty and
    /// fill from the sync engine's field registers.
    ///
    /// The partial index serves a project's section headings in list order.
    static let v4 = """
        CREATE TABLE sections (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            project_id TEXT NOT NULL,
            position REAL NOT NULL,
            color TEXT,
            deleted_at INTEGER
        );
        CREATE INDEX sections_by_project ON sections (project_id, position, id)
            WHERE deleted_at IS NULL;

        CREATE TABLE labels (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            color TEXT,
            position REAL NOT NULL,
            deleted_at INTEGER
        );
        """

    /// v1: tasks, projects, pending_ops, field_registers, sync_state, drafts and the
    /// full-text index over task titles and notes.
    ///
    /// - Times are Unix milliseconds (INTEGER), as on the server.
    /// - `tasks.local_id` is a stable integer key for the FTS index; `id` is the
    ///   opaque server ID.
    /// - Partial indexes over open, non-deleted tasks serve Today (by due date) and the
    ///   Project and Inbox lists (by project; the Inbox is `project_id IS NULL`).
    /// - `pending_ops.sequence` is AUTOINCREMENT so the outbox order never reuses a
    ///   value, even after ops were removed.
    static let v1 = """
        CREATE TABLE tasks (
            local_id INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            notes TEXT,
            due_date TEXT,
            due_time TEXT,
            due_tz TEXT,
            priority INTEGER NOT NULL,
            label_ids TEXT NOT NULL DEFAULT '[]',
            completed_at INTEGER,
            deleted_at INTEGER,
            project_id TEXT,
            section_id TEXT,
            parent_id TEXT,
            created_at INTEGER NOT NULL,
            position REAL NOT NULL
        );
        CREATE INDEX tasks_open_by_due ON tasks (due_date)
            WHERE completed_at IS NULL AND deleted_at IS NULL AND due_date IS NOT NULL;
        CREATE INDEX tasks_open_by_project ON tasks (project_id, position, id)
            WHERE completed_at IS NULL AND deleted_at IS NULL;

        CREATE TABLE projects (
            id TEXT PRIMARY KEY NOT NULL,
            name TEXT NOT NULL,
            position REAL NOT NULL,
            parent_id TEXT,
            deleted_at INTEGER
        );

        CREATE TABLE pending_ops (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            command_id TEXT,
            entity TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            field TEXT NOT NULL,
            value BLOB NOT NULL,
            ts INTEGER NOT NULL,
            device TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending'
                CHECK (status IN ('pending', 'failed', 'rejected')),
            status_detail TEXT,
            attempts INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL
        );
        CREATE INDEX pending_ops_by_entity ON pending_ops (entity, entity_id);
        CREATE INDEX pending_ops_by_command ON pending_ops (command_id)
            WHERE command_id IS NOT NULL;

        CREATE TABLE field_registers (
            entity TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            field TEXT NOT NULL,
            value BLOB NOT NULL,
            ts INTEGER NOT NULL,
            device TEXT NOT NULL,
            PRIMARY KEY (entity, entity_id, field)
        ) WITHOUT ROWID;

        CREATE TABLE sync_state (
            singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
            device_id TEXT NOT NULL,
            cursor INTEGER NOT NULL DEFAULT 0,
            generation TEXT,
            clock_last INTEGER NOT NULL DEFAULT 0,
            clock_offset INTEGER NOT NULL DEFAULT 0,
            last_synced_at INTEGER
        );

        CREATE TABLE drafts (
            id TEXT PRIMARY KEY NOT NULL,
            kind TEXT NOT NULL,
            payload BLOB NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE VIRTUAL TABLE tasks_fts USING fts5(
            title, notes, tokenize = 'unicode61 remove_diacritics 2'
        );
        CREATE TRIGGER tasks_fts_insert AFTER INSERT ON tasks BEGIN
            INSERT INTO tasks_fts (rowid, title, notes)
                VALUES (new.local_id, new.title, coalesce(new.notes, ''));
        END;
        CREATE TRIGGER tasks_fts_update AFTER UPDATE OF title, notes ON tasks BEGIN
            DELETE FROM tasks_fts WHERE rowid = old.local_id;
            INSERT INTO tasks_fts (rowid, title, notes)
                VALUES (new.local_id, new.title, coalesce(new.notes, ''));
        END;
        CREATE TRIGGER tasks_fts_delete AFTER DELETE ON tasks BEGIN
            DELETE FROM tasks_fts WHERE rowid = old.local_id;
        END;
        """
}
