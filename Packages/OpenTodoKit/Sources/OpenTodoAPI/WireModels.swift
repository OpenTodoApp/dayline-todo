import Foundation
import OpenTodoModel

// Wire format of the REST endpoints (docs/server-contract.md, sections 3 and 4): snake_case
// keys, Unix-millisecond timestamps as JSON numbers, `description` for the note, `labels`
// for label IDs. Unknown fields are ignored and unknown values of open enumerations are
// dropped, because within 1.x the server only grows. Only `id` is required in responses.

/// A task as the server sends it. Only the fields the model needs; everything else the
/// server sends is ignored when decoding.
public struct WireTask: Sendable, Hashable, Codable {
    public var id: String
    public var title: String?
    public var description: String?
    public var due: Due?
    public var priority: Int?
    public var labels: [String]?
    public var completedAt: Double?
    public var deletedAt: Double?
    public var projectID: String?
    public var sectionID: String?
    public var parentID: String?
    public var createdAt: Double?
    public var position: Double?
    /// `deadline`: `"YYYY-MM-DD"` or null (server-contract.md §3; WP-27b).
    public var deadline: CalendarDay?
    /// `start`: `null`, `"someday"` or `"YYYY-MM-DD"` (server-contract.md §3; WP-27b).
    public var start: StartValue?
    /// `evening`: boolean; missing reads as `false` (server-contract.md §3; WP-27b).
    public var evening: Bool?
    /// `location` (WP-45): "`{name?, address?, lat?, lon?, place_id?}` … or `null`"
    /// (upstream docs/api.md v1.15.0), or a ciphertext on an encrypted account. A value
    /// this client cannot read is kept as it came (``TaskLocation``).
    public var location: TaskLocation?
    /// `day_part`: `"morning"`, `"afternoon"` or null (server-contract.md §3; WP-27c).
    public var dayPart: DayPart?
    /// `sector`: `"YYYY-Www"`, `"YYYY-MM"`, `"YYYY-Qn"` or null (server-contract.md §3;
    /// WP-27c). `""` reads as no sector.
    public var sector: TimeSector?
    /// `estimate_minutes`: an integer from 1 to 10,080 or null (server-contract.md §3;
    /// issue #68).
    public var estimateMinutes: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, description, due, priority, labels, position, deadline, start, evening, location, sector
        case dayPart = "day_part"
        case estimateMinutes = "estimate_minutes"
        case completedAt = "completed_at"
        case deletedAt = "deleted_at"
        case projectID = "project_id"
        case sectionID = "section_id"
        case parentID = "parent_id"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        due = try c.decodeIfPresent(Due.self, forKey: .due)
        // An open enumeration in practice: a value outside 1...4 (or not an integer) is
        // ignored and reads as the default.
        priority = (try? c.decodeIfPresent(Int.self, forKey: .priority)).flatMap { $0 }
        labels = try c.decodeIfPresent([String].self, forKey: .labels)
        completedAt = try c.decodeIfPresent(Double.self, forKey: .completedAt)
        deletedAt = try c.decodeIfPresent(Double.self, forKey: .deletedAt)
        projectID = try c.decodeIfPresent(String.self, forKey: .projectID)
        sectionID = try c.decodeIfPresent(String.self, forKey: .sectionID)
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt)
        position = try c.decodeIfPresent(Double.self, forKey: .position)
        // The planning fields: a value this client cannot read (a newer server's start
        // value, a malformed date) reads as unset instead of dropping the whole task.
        deadline = (try? c.decodeIfPresent(CalendarDay.self, forKey: .deadline)).flatMap { $0 }
        start = (try? c.decodeIfPresent(StartValue.self, forKey: .start)).flatMap { $0 }
        evening = (try? c.decodeIfPresent(Bool.self, forKey: .evening)).flatMap { $0 }
        // Never fails: an unreadable location is kept as it came.
        location = (try? c.decodeIfPresent(TaskLocation.self, forKey: .location)).flatMap { $0 }
        // WP-27c: an unknown day part reads as none ("an unknown value reads as none",
        // upstream web/src/lib/dayParts.ts v1.15.0); a sector string is kept as sent (see
        // `TimeSector`), `""`, null and a value of another JSON type read as none.
        let dayPartText: String? = try? c.decodeIfPresent(String.self, forKey: .dayPart)
        dayPart = dayPartText.flatMap { DayPart(wireValue: $0) }
        let sectorText: String? = try? c.decodeIfPresent(String.self, forKey: .sector)
        sector = sectorText.flatMap { TimeSector(wireValue: $0) }
        // Issue #68: a value that is not a whole number in the server's range reads as none.
        let estimate: Int? = try? c.decodeIfPresent(Int.self, forKey: .estimateMinutes)
        estimateMinutes = TaskItem.validEstimate(estimate)
    }

    /// The wire form of a model task. `syncState` is client-only and not sent.
    public init(_ task: TaskItem) {
        id = task.id.rawValue
        title = task.title
        description = task.notes ?? ""
        due = task.due
        priority = task.priority
        labels = task.labelIDs.map(\.rawValue)
        completedAt = task.completedAt.map(UnixMilliseconds.from)
        deletedAt = task.deletedAt.map(UnixMilliseconds.from)
        projectID = task.projectID?.rawValue
        sectionID = task.sectionID?.rawValue
        parentID = task.parentID?.rawValue
        createdAt = UnixMilliseconds.from(task.createdAt)
        position = task.position
        deadline = task.deadline
        start = task.start
        evening = task.evening
        location = task.location
        dayPart = task.dayPart
        sector = task.sector
        estimateMinutes = task.estimateMinutes
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(due, forKey: .due)
        try c.encodeIfPresent(priority, forKey: .priority)
        try c.encodeIfPresent(labels, forKey: .labels)
        try c.encode(completedAt, forKey: .completedAt)
        try c.encode(deletedAt, forKey: .deletedAt)
        try c.encode(projectID, forKey: .projectID)
        try c.encode(sectionID, forKey: .sectionID)
        try c.encode(parentID, forKey: .parentID)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encode(deadline, forKey: .deadline)
        try c.encode(start, forKey: .start)
        try c.encodeIfPresent(evening, forKey: .evening)
        try c.encodeIfPresent(location, forKey: .location)
        try c.encode(dayPart, forKey: .dayPart)
        try c.encode(sector, forKey: .sector)
        try c.encode(estimateMinutes, forKey: .estimateMinutes)
    }

    /// The model task. Missing values get the server's defaults: empty title, priority 4,
    /// no labels; an empty `description` means no note; a missing `created_at` reads as the
    /// Unix epoch; a missing `position` falls back to the creation time in milliseconds.
    public func model(syncState: SyncState = .synced) -> TaskItem {
        let priority = priority.flatMap { (1...4).contains($0) ? $0 : nil } ?? TaskItem.defaultPriority
        return TaskItem(
            id: TaskID(id),
            title: title ?? "",
            notes: description.flatMap { $0.isEmpty ? nil : $0 },
            due: due,
            priority: priority,
            deadline: deadline,
            start: start,
            evening: evening ?? false,
            dayPart: dayPart,
            sector: sector,
            estimateMinutes: TaskItem.validEstimate(estimateMinutes),
            labelIDs: (labels ?? []).map { LabelID($0) },
            location: location,
            completedAt: completedAt.map(UnixMilliseconds.date),
            deletedAt: deletedAt.map(UnixMilliseconds.date),
            projectID: projectID.map { ProjectID($0) },
            sectionID: sectionID.map { SectionID($0) },
            parentID: parentID.map { TaskID($0) },
            createdAt: UnixMilliseconds.date(createdAt ?? 0),
            position: position,
            syncState: syncState
        )
    }
}

/// A project as the server sends it (only the fields the model needs).
public struct WireProject: Sendable, Hashable, Codable {
    public var id: String
    public var name: String?
    public var position: Double?
    public var parentID: String?
    public var archived: Bool?
    public var deletedAt: Double?
    /// `color`. The pinned schema (v1.15.0) says only `"color": {"type": "string"}`, with
    /// no format, so the string is kept exactly as sent. A value of another JSON type
    /// reads as `nil` instead of dropping the whole project from the list.
    public var color: String?

    enum CodingKeys: String, CodingKey {
        case id, name, position, archived, color
        case parentID = "parent_id"
        case deletedAt = "deleted_at"
    }

    public init(_ project: Project) {
        id = project.id.rawValue
        name = project.name
        position = project.position
        parentID = project.parentID?.rawValue
        color = project.color
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        position = try c.decodeIfPresent(Double.self, forKey: .position)
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived)
        deletedAt = try c.decodeIfPresent(Double.self, forKey: .deletedAt)
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encode(parentID, forKey: .parentID)
        try c.encodeIfPresent(archived, forKey: .archived)
        try c.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try c.encodeIfPresent(color, forKey: .color)
    }

    public var model: Project {
        Project(
            id: ProjectID(id), name: name ?? "", position: position ?? 0, parentID: parentID.map { ProjectID($0) },
            color: color)
    }
}

/// A section as the server sends it (pinned schema `Section`, v1.15.0):
///
/// ```
/// "Section": { "required": ["id"], "properties": {
///   "id": string, "name": string, "project_id": string, "position": number,
///   "color": string | null, "icon": string | null, "flow_mode": string,
///   "aisle": string | null, "created_at": number, "deleted_at": number | null } }
/// ```
///
/// Decoded: `id`, `name`, `project_id`, `position`, `color`, `created_at`, `deleted_at`;
/// the rest is ignored. `project_id` is **required here** although the schema requires
/// only `id`: a section lives in exactly one project ("project_id never changes after
/// creation") and cannot be shown without it, so an item without one is skipped and
/// reported by the lenient list read like any other malformed item.
public struct WireSection: Sendable, Hashable, Codable {
    public var id: String
    public var name: String?
    public var projectID: String
    public var position: Double?
    /// `color`: "a palette colour (#rrggbb) … or null". Kept as sent; a value of another
    /// JSON type reads as `nil` instead of dropping the section.
    public var color: String?
    public var createdAt: Double?
    public var deletedAt: Double?

    enum CodingKeys: String, CodingKey {
        case id, name, position, color
        case projectID = "project_id"
        case createdAt = "created_at"
        case deletedAt = "deleted_at"
    }

    public init(_ section: ProjectSection) {
        id = section.id.rawValue
        name = section.name
        projectID = section.projectID.rawValue
        position = section.position
        color = section.color
        deletedAt = section.deletedAt.map(UnixMilliseconds.from)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        projectID = try c.decode(String.self, forKey: .projectID)
        position = try c.decodeIfPresent(Double.self, forKey: .position)
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt)
        deletedAt = try c.decodeIfPresent(Double.self, forKey: .deletedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(projectID, forKey: .projectID)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }

    /// The model section. A missing name reads as empty; a missing `position` falls back to
    /// `created_at` (the server's default position is the creation time), then 0.
    public var model: ProjectSection {
        ProjectSection(
            id: SectionID(id), name: name ?? "", projectID: ProjectID(projectID),
            position: position ?? createdAt ?? 0, color: color, deletedAt: deletedAt.map(UnixMilliseconds.date))
    }
}

/// A label as the server sends it (pinned schema `Label`, v1.15.0):
///
/// ```
/// "Label": { "required": ["id"], "properties": {
///   "id": string, "name": string, "color": string, "position": number,
///   "created_at": number, "deleted_at": number | null, "group_by": string,
///   "sort_by": string, "sort_dir": string, "row_layout": string,
///   "manual_order": [string], "workspace_id": string | null } }
/// ```
///
/// Decoded: `id`, `name`, `color`, `position`, `created_at`, `deleted_at`; the label
/// page's display options, `manual_order` and `workspace_id` are ignored.
public struct WireLabel: Sendable, Hashable, Codable {
    public var id: String
    public var name: String?
    /// `color`: a plain `string` with no format in the pinned schema (the example is
    /// `#f59e0b`). Kept as sent; a value of another JSON type reads as `nil` instead of
    /// dropping the label.
    public var color: String?
    public var position: Double?
    public var createdAt: Double?
    public var deletedAt: Double?

    enum CodingKeys: String, CodingKey {
        case id, name, color, position
        case createdAt = "created_at"
        case deletedAt = "deleted_at"
    }

    public init(_ label: TaskLabel) {
        id = label.id.rawValue
        name = label.name
        color = label.color
        position = label.position
        deletedAt = label.deletedAt.map(UnixMilliseconds.from)
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        color = (try? c.decodeIfPresent(String.self, forKey: .color)) ?? nil
        position = try c.decodeIfPresent(Double.self, forKey: .position)
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt)
        deletedAt = try c.decodeIfPresent(Double.self, forKey: .deletedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(color, forKey: .color)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encodeIfPresent(createdAt, forKey: .createdAt)
        try c.encode(deletedAt, forKey: .deletedAt)
    }

    /// The model label. A missing name reads as empty; a missing `position` falls back to
    /// `created_at` (the server's default position is the creation time), then 0.
    public var model: TaskLabel {
        TaskLabel(
            id: LabelID(id), name: name ?? "", color: color, position: position ?? createdAt ?? 0,
            deletedAt: deletedAt.map(UnixMilliseconds.date))
    }
}

/// The body of `POST /api/v1/tasks`. A create cannot carry an ID: the `Idempotency-Key`
/// header makes the server derive one deterministically (server-contract.md, "IDs").
public struct NewTask: Sendable, Hashable, Encodable {
    public var title: String
    public var notes: String?
    public var due: Due?
    public var priority: Int
    public var labelIDs: [LabelID]
    public var projectID: ProjectID?
    public var sectionID: SectionID?
    public var parentID: TaskID?
    public var position: Double?
    /// `deadline`, sent only when set (WP-27b).
    public var deadline: CalendarDay?
    /// `start`, sent only when set (WP-27b).
    public var start: StartValue?
    /// `evening`, sent only when `true` (WP-27b).
    public var evening: Bool
    /// `location`, sent only when set (WP-45).
    public var location: TaskLocation?
    /// `day_part`, sent only when set (WP-27c). "A body that sets `morning` or `afternoon`
    /// without `evening` gets `evening: false` added" (upstream docs/api.md v1.15.0).
    public var dayPart: DayPart?
    /// `sector`, sent only when set (WP-27c), exactly as stored.
    public var sector: TimeSector?
    /// `estimate_minutes`, sent only when set (issue #68).
    public var estimateMinutes: Int?

    public init(
        title: String, notes: String? = nil, due: Due? = nil, priority: Int = TaskItem.defaultPriority,
        labelIDs: [LabelID] = [], projectID: ProjectID? = nil, sectionID: SectionID? = nil,
        parentID: TaskID? = nil, position: Double? = nil, deadline: CalendarDay? = nil,
        start: StartValue? = nil, evening: Bool = false, location: TaskLocation? = nil,
        dayPart: DayPart? = nil, sector: TimeSector? = nil, estimateMinutes: Int? = nil
    ) {
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.labelIDs = labelIDs
        self.projectID = projectID
        self.sectionID = sectionID
        self.parentID = parentID
        self.position = position
        self.deadline = deadline
        self.start = start
        self.evening = evening
        self.location = location
        self.dayPart = dayPart
        self.sector = sector
        self.estimateMinutes = estimateMinutes
    }

    public init(_ draft: TaskDraft) {
        self.init(
            title: draft.trimmedTitle, notes: draft.notes, due: draft.due, priority: draft.priority,
            labelIDs: draft.labelIDs, projectID: draft.projectID, deadline: draft.deadline, start: draft.start,
            evening: draft.evening)
    }

    public init(_ task: TaskItem) {
        self.init(
            title: task.title, notes: task.notes, due: task.due, priority: task.priority,
            labelIDs: task.labelIDs, projectID: task.projectID, sectionID: task.sectionID,
            parentID: task.parentID, position: task.position, deadline: task.deadline, start: task.start,
            evening: task.evening, location: task.location, dayPart: task.dayPart, sector: task.sector,
            estimateMinutes: task.estimateMinutes)
    }

    enum CodingKeys: String, CodingKey {
        case title, description, due, priority, labels, position, deadline, start, evening, location, sector
        case dayPart = "day_part"
        case estimateMinutes = "estimate_minutes"
        case projectID = "project_id"
        case sectionID = "section_id"
        case parentID = "parent_id"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(notes, forKey: .description)
        try c.encodeIfPresent(due, forKey: .due)
        try c.encode(priority, forKey: .priority)
        if !labelIDs.isEmpty { try c.encode(labelIDs.map(\.rawValue), forKey: .labels) }
        try c.encodeIfPresent(projectID?.rawValue, forKey: .projectID)
        try c.encodeIfPresent(sectionID?.rawValue, forKey: .sectionID)
        try c.encodeIfPresent(parentID?.rawValue, forKey: .parentID)
        try c.encodeIfPresent(position, forKey: .position)
        try c.encodeIfPresent(deadline, forKey: .deadline)
        try c.encodeIfPresent(start, forKey: .start)
        if evening { try c.encode(true, forKey: .evening) }
        try c.encodeIfPresent(location, forKey: .location)
        try c.encodeIfPresent(dayPart, forKey: .dayPart)
        try c.encodeIfPresent(sector, forKey: .sector)
        try c.encodeIfPresent(estimateMinutes, forKey: .estimateMinutes)
    }
}

/// One field of a partial update: leave it, set it, or set it to JSON `null`.
public enum PatchField<Value: Sendable & Hashable>: Sendable, Hashable {
    case unchanged
    case set(Value)
    case clear

    /// `.set` for a value, `.clear` for `nil`.
    public init(_ value: Value?) {
        self = value.map { .set($0) } ?? .clear
    }
}

/// The body of `PATCH /api/v1/tasks/{id}`. Only the fields that change are sent; nullable
/// fields can be cleared with an explicit `null`. (The generated client could not do this,
/// see the module documentation.)
public struct TaskPatch: Sendable, Hashable, Encodable {
    public var title: String?
    /// `description`. The server's field is a string, not nullable: `""` removes the note.
    public var notes: String?
    public var due: PatchField<Due> = .unchanged
    public var priority: Int?
    public var labelIDs: [LabelID]?
    /// Complete with a date, reopen with `.clear` (recurring tasks: server-contract.md).
    public var completedAt: PatchField<Date> = .unchanged
    public var projectID: PatchField<ProjectID> = .unchanged
    public var sectionID: PatchField<SectionID> = .unchanged
    public var parentID: PatchField<TaskID> = .unchanged
    public var position: Double?
    /// `deadline` (WP-27b).
    public var deadline: PatchField<CalendarDay> = .unchanged
    /// `start` (WP-27b): exactly what is sent is written; the server does not clear `due`
    /// when parking (upstream docs/api.md v1.15.0, "Task fields").
    public var start: PatchField<StartValue> = .unchanged
    /// `evening` (WP-27b).
    public var evening: Bool?
    /// `location` (WP-45): the whole value, or `null` to remove it.
    public var location: PatchField<TaskLocation> = .unchanged
    /// `day_part` (issue #166): `"morning"`, `"afternoon"` or `null`. Upstream docs/api.md
    /// v1.15.0: "Set a part with both fields (`morning` with `evening: false`, Evening with
    /// `day_part: null`)".
    public var dayPart: PatchField<DayPart> = .unchanged
    /// `sector` (issue #166): a period, or `null` to clear ("`null` or `""` to clear",
    /// docs/api.md v1.15.0). "Written exactly as sent: setting a sector does not clear `due`".
    public var sector: PatchField<TimeSector> = .unchanged
    /// `estimate_minutes` (issue #68): minutes, or `null` for no estimate.
    public var estimateMinutes: PatchField<Int> = .unchanged

    public init(
        title: String? = nil, notes: String? = nil, due: PatchField<Due> = .unchanged, priority: Int? = nil,
        labelIDs: [LabelID]? = nil, completedAt: PatchField<Date> = .unchanged,
        projectID: PatchField<ProjectID> = .unchanged, sectionID: PatchField<SectionID> = .unchanged,
        parentID: PatchField<TaskID> = .unchanged, position: Double? = nil,
        deadline: PatchField<CalendarDay> = .unchanged, start: PatchField<StartValue> = .unchanged,
        evening: Bool? = nil, location: PatchField<TaskLocation> = .unchanged,
        dayPart: PatchField<DayPart> = .unchanged, sector: PatchField<TimeSector> = .unchanged,
        estimateMinutes: PatchField<Int> = .unchanged
    ) {
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.labelIDs = labelIDs
        self.completedAt = completedAt
        self.projectID = projectID
        self.sectionID = sectionID
        self.parentID = parentID
        self.position = position
        self.deadline = deadline
        self.start = start
        self.evening = evening
        self.location = location
        self.dayPart = dayPart
        self.sector = sector
        self.estimateMinutes = estimateMinutes
    }

    /// The new values of a model change set.
    public init(_ changes: TaskChanges) {
        self.init(
            title: changes.title?.new,
            notes: changes.notes.map { $0.new ?? "" },
            due: changes.due.map { PatchField($0.new) } ?? .unchanged,
            priority: changes.priority?.new,
            labelIDs: changes.labelIDs?.new,
            position: changes.position?.new,
            deadline: changes.deadline.map { PatchField($0.new) } ?? .unchanged,
            start: changes.start.map { PatchField($0.new) } ?? .unchanged,
            evening: changes.evening?.new,
            location: changes.location.map { PatchField($0.new) } ?? .unchanged,
            dayPart: changes.dayPart.map { PatchField($0.new) } ?? .unchanged,
            sector: changes.sector.map { PatchField($0.new) } ?? .unchanged,
            estimateMinutes: changes.estimateMinutes.map { PatchField($0.new) } ?? .unchanged
        )
    }

    public var isEmpty: Bool { self == TaskPatch() }

    enum CodingKeys: String, CodingKey {
        case title, description, due, priority, labels, position, deadline, start, evening, location, sector
        case dayPart = "day_part"
        case estimateMinutes = "estimate_minutes"
        case completedAt = "completed_at"
        case projectID = "project_id"
        case sectionID = "section_id"
        case parentID = "parent_id"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(notes, forKey: .description)
        try Self.encode(due, forKey: .due, in: &c) { $0 }
        try c.encodeIfPresent(priority, forKey: .priority)
        try c.encodeIfPresent(labelIDs?.map(\.rawValue), forKey: .labels)
        try Self.encode(completedAt, forKey: .completedAt, in: &c, UnixMilliseconds.from)
        try Self.encode(projectID, forKey: .projectID, in: &c, \.rawValue)
        try Self.encode(sectionID, forKey: .sectionID, in: &c, \.rawValue)
        try Self.encode(parentID, forKey: .parentID, in: &c, \.rawValue)
        try c.encodeIfPresent(position, forKey: .position)
        try Self.encode(deadline, forKey: .deadline, in: &c) { $0 }
        try Self.encode(start, forKey: .start, in: &c) { $0 }
        try c.encodeIfPresent(evening, forKey: .evening)
        try Self.encode(location, forKey: .location, in: &c) { $0 }
        try Self.encode(dayPart, forKey: .dayPart, in: &c, \.wireValue)
        try Self.encode(sector, forKey: .sector, in: &c, \.wireValue)
        try Self.encode(estimateMinutes, forKey: .estimateMinutes, in: &c) { $0 }
    }

    private static func encode<V, W: Encodable>(
        _ field: PatchField<V>, forKey key: CodingKeys, in c: inout KeyedEncodingContainer<CodingKeys>,
        _ transform: (V) -> W
    ) throws {
        switch field {
        case .unchanged: break
        case let .set(value): try c.encode(transform(value), forKey: key)
        case .clear: try c.encodeNil(forKey: key)
        }
    }
}

/// `GET /api/v1/health` (and `/healthz`).
public struct HealthStatus: Sendable, Hashable, Decodable {
    public var status: String
    /// The reported version, as is. Parse with ``ServerVersion/init(parsing:)``.
    public var version: String?
    /// The server offers the official app's sign-in (not used by this client).
    public var appSignIn: Bool?
    public var appSSO: Bool?

    enum CodingKeys: String, CodingKey {
        case status, version
        case appSignIn = "app_sign_in"
        case appSSO = "app_sso"
    }

    public init(status: String, version: String? = nil, appSignIn: Bool? = nil, appSSO: Bool? = nil) {
        self.status = status
        self.version = version
        self.appSignIn = appSignIn
        self.appSSO = appSSO
    }
}

struct TaskList: Decodable { var tasks: LenientArray<WireTask> }
struct ProjectList: Decodable { var projects: LenientArray<WireProject> }
struct SectionList: Decodable { var sections: LenientArray<WireSection> }
struct LabelList: Decodable { var labels: LenientArray<WireLabel> }

/// Unix milliseconds as JSON numbers, the server's timestamp format.
public enum UnixMilliseconds {
    public static func from(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1_000).rounded()
    }

    public static func date(_ milliseconds: Double) -> Date {
        Date(timeIntervalSince1970: milliseconds / 1_000)
    }
}
