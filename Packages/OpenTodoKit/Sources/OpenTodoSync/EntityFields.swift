import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// The task fields this client models, by their op-schema name (upstream docs/sync.md
/// v1.15.0, "Schema (v1)"; server-contract.md, "Task fields"), and the mapping between
/// them and ``TaskItem``.
///
/// Values are the wire JSON of the field: strings, numbers, `null`, `labels` as an
/// array of label IDs, `due` as `{date, time?, tz?}`, timestamps as Unix milliseconds,
/// `deadline` as `"YYYY-MM-DD"` or null, `start` as `"someday"`, `"YYYY-MM-DD"` or null,
/// `evening` as a boolean (WP-27b), `location` as one whole value (WP-45).
/// Every other task field is kept as a register by the sync engine; the recurrence
/// bookkeeping and `notes_doc` are read into ``TaskServerFacts`` (``TaskFactField``) and
/// never written (#77).
///
/// Shared by OpenTodoRepository (commands write these fields) and the sync engine
/// (pulled ops are materialized through them).
package enum TaskField: String, CaseIterable, Hashable, Sendable {
    case title
    /// The note's Markdown. The server's field is a non-nullable string: `""` means no note.
    case description
    case due
    case priority
    case labels
    case completedAt = "completed_at"
    case deletedAt = "deleted_at"
    case projectID = "project_id"
    case sectionID = "section_id"
    case parentID = "parent_id"
    case createdAt = "created_at"
    case position
    /// "`"YYYY-MM-DD"` (a date that exists, no time or zone) or null" (docs/sync.md v1.15.0).
    case deadline
    /// "null (anytime), `"someday"` (parked) or `"YYYY-MM-DD"`" (docs/sync.md v1.15.0).
    case start
    /// "boolean, default false" (docs/sync.md v1.15.0); `null` reads as the default.
    case evening
    /// The task's location (WP-45): "one whole-value register like origin, so concurrent
    /// locations never mix" (pinned schema v1.15.0, `Task.location`), the object
    /// `{name?, address?, lat?, lon?, place_id?}`, a ciphertext string, or null.
    /// docs/sync.md v1.15.0 does not list it in "Schema (v1)"; see ``TaskLocation``.
    case location
    /// `"morning"`, `"afternoon"` or null (WP-27c; upstream docs/api.md v1.15.0, "Task
    /// fields"; op type `day_part` in the recorded v1 surface). Any other value reads as
    /// none: "an unknown value reads as none" (upstream web/src/lib/dayParts.ts v1.15.0).
    case dayPart = "day_part"
    /// A period `"YYYY-Www"`, `"YYYY-MM"` or `"YYYY-Qn"`, or `""`/null for none (WP-27c;
    /// docs/api.md v1.15.0, "Task fields"; "A REST `null` SHALL be stored as empty",
    /// openspec/specs/time-sectors/spec.md). Any non-empty string is kept as it came.
    /// Written as the period or `""` (issue #166, see ``value(of:)``).
    case sector
    /// The workspace of a task without a project, `null` for the default (issue #196;
    /// upstream docs/sync.md v1.15.0, "Sharing scopes"; op type `nullable_string` in the
    /// recorded v1 surface, `ops.task.workspace_id`). A task with a project follows its
    /// project, whatever this says.
    case workspaceID = "workspace_id"
    /// The account the task is assigned to, `null` for nobody (issue #159): "`assignee_id`
    /// (account id or null)" (upstream docs/sync.md v1.15.0, "Schema (v1)"). On a shared
    /// task it must name a current member, in a personal scope the author ("Sharing
    /// scopes"); the server refuses anything else with `not_a_member`.
    case assigneeID = "assignee_id"
    /// How long the task takes in minutes, an integer from 1 to 10,080 or null for no
    /// estimate (issue #68; docs/server-contract.md, "Task fields"). Metadata: it stays
    /// readable on an end-to-end encrypted account.
    case estimateMinutes = "estimate_minutes"

    /// Whether a create of `task` writes this field: every modelled field, but the
    /// planning fields (`deadline`, `start`, `evening`, WP-27b; `day_part`, `sector`,
    /// WP-27c), `location` (WP-45) and `estimate_minutes` (issue #68) only when they are set. A
    /// new task's registers start at the schema defaults ("or null"; `evening` "boolean,
    /// default false", upstream docs/sync.md v1.15.0, "Schema (v1)"; "its `day_part` is
    /// null and no operation is written for it", "its sector is empty and no operation is
    /// written for it", openspec/specs/day-parts and time-sectors, "Default on creation"),
    /// so leaving them out writes the same values with fewer ops.
    package func isWritten(creating task: TaskItem) -> Bool {
        switch self {
        case .deadline: task.deadline != nil
        case .start: task.start != nil
        case .evening: task.evening
        case .location: task.location != nil
        case .dayPart: task.dayPart != nil
        case .sector: task.sector != nil
        // "A task without a project or parent lands in the current workspace's Inbox";
        // the default workspace writes nothing ("null for the default workspace, so devices
        // from before the change and the default by absence agree", upstream
        // web/src/lib/ops.ts and workspaces.ts v1.15.0).
        case .workspaceID: task.workspaceID != nil
        // A new task is unassigned unless the user assigned it ("or null").
        case .assigneeID: task.assigneeID != nil
        case .estimateMinutes: task.estimateMinutes != nil
        default: true
        }
    }

    /// The wire value of this field of `task`.
    package func value(of task: TaskItem) -> Data {
        switch self {
        case .title: JSONCoding.encode(task.title)
        case .description: JSONCoding.encode(task.notes ?? "")
        case .due: JSONCoding.encode(task.due)
        case .priority: JSONCoding.encode(task.priority)
        case .labels: JSONCoding.encode(task.labelIDs.map(\.rawValue))
        case .completedAt: JSONCoding.encode(task.completedAt.map(JSONCoding.milliseconds))
        case .deletedAt: JSONCoding.encode(task.deletedAt.map(JSONCoding.milliseconds))
        case .projectID: JSONCoding.encode(task.projectID?.rawValue)
        case .sectionID: JSONCoding.encode(task.sectionID?.rawValue)
        case .parentID: JSONCoding.encode(task.parentID?.rawValue)
        case .createdAt: JSONCoding.encode(JSONCoding.milliseconds(task.createdAt))
        case .position: JSONCoding.encode(task.position)
        case .deadline: JSONCoding.encode(task.deadline)
        case .start: JSONCoding.encode(task.start)
        case .evening: JSONCoding.encode(task.evening)
        case .location: JSONCoding.encode(task.location)
        case .dayPart: JSONCoding.encode(task.dayPart)
        // No sector is written as `""`, never null: the op schema's sector is `"" (none)
        // or a time sector`, and "checkSector accepts "" or a valid time sector
        // (time-sectors D1); null is refused" (upstream internal/sync/kinds.go v1.15.0); the
        // app clears it with `sector: ''` (web/src/lib/sectorWrites.ts).
        case .sector: JSONCoding.encode(task.sector?.wireValue ?? "")
        case .workspaceID: JSONCoding.encode(task.workspaceID?.rawValue)
        case .assigneeID: JSONCoding.encode(task.assigneeID?.rawValue)
        case .estimateMinutes: JSONCoding.encode(task.estimateMinutes)
        }
    }

    /// Writes `value` (wire JSON) into this field of `task`.
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` when the value does not decode.
    package func apply(_ value: Data, to task: inout TaskItem) throws {
        let name = "task." + rawValue
        switch self {
        case .title: task.title = try JSONCoding.decode(String.self, value, field: name)
        case .description:
            let notes = try JSONCoding.decode(String?.self, value, field: name)
            task.notes = (notes?.isEmpty ?? true) ? nil : notes
        case .due: task.due = try JSONCoding.decode(Due?.self, value, field: name)
        case .priority:
            let priority = try JSONCoding.decode(Int.self, value, field: name)
            task.priority = (1...4).contains(priority) ? priority : TaskItem.defaultPriority
        case .labels:
            task.labelIDs = try JSONCoding.decode([String].self, value, field: name).map { LabelID($0) }
        case .completedAt: task.completedAt = try JSONCoding.decodeDate(value, field: name)
        case .deletedAt: task.deletedAt = try JSONCoding.decodeDate(value, field: name)
        case .projectID:
            task.projectID = try JSONCoding.decode(String?.self, value, field: name).map { ProjectID($0) }
        case .sectionID:
            task.sectionID = try JSONCoding.decode(String?.self, value, field: name).map { SectionID($0) }
        case .parentID:
            task.parentID = try JSONCoding.decode(String?.self, value, field: name).map { TaskID($0) }
        case .createdAt:
            task.createdAt = try JSONCoding.decodeDate(value, field: name) ?? task.createdAt
        case .position: task.position = try JSONCoding.decode(Double.self, value, field: name)
        case .deadline: task.deadline = try JSONCoding.decode(CalendarDay?.self, value, field: name)
        case .start: task.start = try JSONCoding.decode(StartValue?.self, value, field: name)
        case .evening: task.evening = try JSONCoding.decode(Bool?.self, value, field: name) ?? false
        case .location: task.location = try SyncedRows.location(value)
        case .dayPart: task.dayPart = try SyncedRows.dayPart(value)
        case .sector: task.sector = try SyncedRows.sector(value)
        case .workspaceID: task.workspaceID = try SyncedRows.workspaceID(value, field: name)
        case .assigneeID: task.assigneeID = try SyncedRows.assigneeID(value, field: name)
        case .estimateMinutes: task.estimateMinutes = try SyncedRows.estimateMinutes(value)
        }
    }
}

/// The project fields this client models (upstream docs/sync.md v1.15.0, "Schema (v1)":
/// project `name` and `color` strings, `position` number, `parent_id` string or null,
/// `deleted_at` number or null). `deleted_at` is stored as the project's tombstone, not
/// on ``Project``. `color` is kept exactly as sent (WP-26); a value that is not a string
/// reads as no colour. `workspace_id` (issue #196): the workspace of a top-level project,
/// null for the default (`ops.project.workspace_id`, `nullable_string`).
package enum ProjectField: String, CaseIterable, Hashable, Sendable {
    case name
    case color
    case position
    case parentID = "parent_id"
    case deletedAt = "deleted_at"
    case workspaceID = "workspace_id"
    /// `archived` (issue #418; `ops.project.archived`, a boolean, upstream docs/sync.md
    /// v1.15.0, "Schema (v1)"). Read only: this client writes it only as `false` on a new
    /// project (``StructurePlanner``).
    case archived
}

/// The section fields this client models (WP-27; upstream docs/sync.md v1.15.0, "Schema
/// (v1)", and server-contract.md, "Nesting and sections": `section {id, name, project_id
/// (fixed), position, color, icon, flow_mode, aisle, created_at, deleted_at}`). `icon`,
/// `flow_mode` and `aisle` stay registers. `created_at` only feeds the default position.
package enum SectionField: String, CaseIterable, Hashable, Sendable {
    case name
    case projectID = "project_id"
    case position
    case color
    case createdAt = "created_at"
    case deletedAt = "deleted_at"
}

/// The label fields this client models (WP-27; server-contract.md, "Labels": `label {id,
/// name, color, position, created_at, deleted_at, group_by, sort_by, sort_dir, row_layout,
/// manual_order, workspace_id}`). The view settings stay registers. `created_at` only
/// feeds the default position. `workspace_id` (issue #196): null for the default workspace.
package enum LabelField: String, CaseIterable, Hashable, Sendable {
    case name
    case color
    case position
    case createdAt = "created_at"
    case deletedAt = "deleted_at"
    case workspaceID = "workspace_id"
}

/// JSON helpers for op values.
package enum JSONCoding {
    /// Unix milliseconds, the server's timestamp format.
    package static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    package static func date(milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1_000)
    }

    /// The JSON of `value`. Every value used here is encodable, so this cannot fail.
    package static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }

    /// Decodes an op value. `field` names the field in the error, never the value.
    package static func decode<T: Decodable>(_ type: T.Type, _ data: Data, field: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
    }

    package static func decodeDate(_ data: Data, field: String) throws -> Date? {
        try decode(Double?.self, data, field: field).map { date(milliseconds: $0) }
    }
}
