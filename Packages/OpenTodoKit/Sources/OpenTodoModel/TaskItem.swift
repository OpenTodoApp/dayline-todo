import Foundation

/// A task as the app shows and edits it.
///
/// Fields follow docs/server-contract.md ("Task fields", upstream OpenTodo v1.16.0).
/// Only the fields this client needs for v1 are modelled. The planning fields
/// `deadline`, `start` (Someday or a date) and `evening` are modelled since WP-27b
/// (issue #85), the location (``location``) since WP-45 (issue #92), the part of the day
/// (``dayPart``) and the time sector (``sector``) since WP-27c (issue #100), the assignee
/// (``assigneeID``) since issue #159, the estimate (``estimateMinutes``) since issue #68.
/// Known server fields that are deliberately **not** modelled yet: blocked-by and custom
/// fields. The sync engine keeps them as registers and never writes them. Recurrence
/// bookkeeping and whether the note is a document are read, never written:
/// ``serverFacts`` (issue #77).
///
/// Wire mapping (done by the API layer, WP-20): timestamps are Unix milliseconds as
/// JSON numbers; `notes` is `description`; `labelIDs` is `labels`; snake_case keys.
public struct TaskItem: Identifiable, Hashable, Sendable, Codable {
    /// Opaque ID (server-contract.md "IDs"). New tasks get a client-generated ID.
    public var id: TaskID
    /// `title`. On end-to-end encrypted accounts the server sends an `enc:v1:` string,
    /// which this client cannot decrypt: see ``isTitleEncrypted``; such a title is never
    /// written back.
    public var title: String
    /// The note as Markdown, at most 64 KB. Wire name: `description`. When the note is
    /// a mergeable document (``TaskServerFacts/hasNoteDocument``) this is its Markdown
    /// projection and read-only here (``canEditNotes``).
    public var notes: String?
    /// `due`. See ``Due``.
    public var due: Due?
    /// `priority`: 1 (highest) to 4 (default, shown as "no priority").
    public var priority: Int
    /// `deadline`: "`"YYYY-MM-DD"` (a date that exists, no time or zone) or null; the day
    /// the task must be finished by, separate from the planned `due`" (upstream
    /// docs/sync.md v1.15.0, "Schema (v1)"). "Editing `due` never changes it" (docs/api.md).
    /// A floating calendar date: compared as it is in every zone.
    public var deadline: CalendarDay?
    /// `start`: "null (anytime), `"someday"` (parked) or `"YYYY-MM-DD"`, the day before
    /// which the task is deferred" (docs/sync.md v1.15.0, "Schema (v1)"). See ``StartValue``.
    public var start: StartValue?
    /// `evening`: "boolean, default false: listed under This Evening in Today"
    /// (docs/sync.md v1.15.0); "the task is grouped below the day's tasks in Today; it says
    /// nothing about the time" (docs/api.md, "Task fields").
    public var evening: Bool
    /// `day_part`: Morning, Afternoon or `nil` (Any time). Evening stays ``evening``; the
    /// part the lists read is ``partOfDay``. See ``DayPart``.
    public var dayPart: DayPart?
    /// `sector`: the ISO week, month or quarter the task is planned for without a date, or
    /// `nil`. See ``TimeSector``.
    public var sector: TimeSector?
    /// `estimate_minutes`: how long the task takes, in whole minutes from 1 to 10,080 (a
    /// week), or `nil` for no estimate (issue #68; docs/server-contract.md, "Task fields").
    /// Today's timeline draws a timed task this long (docs/timeline.md). Independent of
    /// ``due``: moving a task keeps its estimate, and an estimate needs no due date.
    /// Metadata, not content: it is not encrypted on an end-to-end encrypted account.
    public var estimateMinutes: Int?
    /// `labels`: label IDs, replaced as a whole on every change.
    public var labelIDs: [LabelID]
    /// `location`: where the task happens, or `nil` for none (WP-45). One whole value:
    /// "one whole-value register like origin, so concurrent locations never mix" (pinned
    /// schema v1.15.0, `Task.location`). Encrypted and unreadable values are kept as they
    /// came and never written back (see ``TaskLocation``). A location that links a saved
    /// location (``TaskLocation/placeID``) is shown with the place's current values:
    /// ``TaskLocation/resolved(with:)``.
    public var location: TaskLocation?
    /// `completed_at`;the task is open exactly when this is `nil`.
    public var completedAt: Date?
    /// `deleted_at`: deletes are tombstones. Lists never show deleted tasks.
    public var deletedAt: Date?
    /// `project_id`; `nil` means no project.
    public var projectID: ProjectID?
    /// `section_id`: a section of the task's project.
    public var sectionID: SectionID?
    /// `parent_id`: the parent task of a subtask (any depth, same project).
    public var parentID: TaskID?
    /// `workspace_id`: the workspace of a task without a project, `nil` for the account's
    /// default workspace (issue #196; upstream docs/sync.md v1.15.0, "Workspaces"). A task
    /// with a project belongs to its project's workspace whatever this says; see
    /// ``WorkspacePartition``.
    public var workspaceID: WorkspaceID?
    /// `assignee_id`: the account the task is assigned to, or `nil` for nobody (issue #159).
    /// "A non-null `task.assignee_id` must name a current member of the task's shared
    /// project, or the author for a task in a personal scope" (upstream docs/sync.md
    /// v1.15.0, "Sharing scopes"). See ``Team``.
    public var assigneeID: UserID?
    /// `created_at`.
    public var createdAt: Date
    /// `position`: manual order. Lists sort by `(position, id)`. New tasks default to
    /// their creation time in milliseconds, so they append.
    public var position: Double
    /// Client-side only, never sent to or received from the server: whether local
    /// changes to this task have reached the server.
    public var syncState: SyncState
    /// Server fields this client reads but never writes: recurrence bookkeeping and
    /// whether the note is a document. They decide which writes are refused
    /// (``unsupportedWrite(for:)``).
    public var serverFacts: TaskServerFacts

    /// The server's default priority ("no priority").
    public static let defaultPriority = 4
    /// The estimates the server takes (``estimateMinutes``): one minute to one week.
    public static let estimateRange = 1...10_080

    /// `minutes` as an estimate, or `nil` when the server would not take it: a value from
    /// elsewhere outside ``estimateRange`` reads as no estimate.
    public static func validEstimate(_ minutes: Int?) -> Int? {
        minutes.flatMap { estimateRange.contains($0) ? $0 : nil }
    }

    public init(
        id: TaskID,
        title: String,
        notes: String? = nil,
        due: Due? = nil,
        priority: Int = TaskItem.defaultPriority,
        deadline: CalendarDay? = nil,
        start: StartValue? = nil,
        evening: Bool = false,
        dayPart: DayPart? = nil,
        sector: TimeSector? = nil,
        estimateMinutes: Int? = nil,
        labelIDs: [LabelID] = [],
        location: TaskLocation? = nil,
        completedAt: Date? = nil,
        deletedAt: Date? = nil,
        projectID: ProjectID? = nil,
        sectionID: SectionID? = nil,
        parentID: TaskID? = nil,
        workspaceID: WorkspaceID? = nil,
        assigneeID: UserID? = nil,
        createdAt: Date,
        position: Double? = nil,
        syncState: SyncState = .synced,
        serverFacts: TaskServerFacts = .none
    ) {
        self.id = id
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.deadline = deadline
        self.start = start
        self.evening = evening
        self.dayPart = dayPart
        self.sector = sector
        self.estimateMinutes = estimateMinutes
        self.labelIDs = labelIDs
        self.location = location
        self.completedAt = completedAt
        self.deletedAt = deletedAt
        self.projectID = projectID
        self.sectionID = sectionID
        self.parentID = parentID
        self.workspaceID = workspaceID
        self.assigneeID = assigneeID
        self.createdAt = createdAt
        self.position = position ?? (createdAt.timeIntervalSince1970 * 1_000).rounded()
        self.syncState = syncState
        self.serverFacts = serverFacts
    }

    /// A new task from a draft, as created on this device.
    public init(draft: TaskDraft, id: TaskID = .generate(), createdAt: Date) {
        self.init(
            id: id,
            title: draft.trimmedTitle,
            notes: draft.notes,
            due: draft.due,
            priority: draft.priority,
            deadline: draft.deadline,
            start: draft.start,
            evening: draft.evening,
            labelIDs: draft.labelIDs,
            projectID: draft.projectID,
            createdAt: createdAt
        )
        // A rule needs a due date (upstream docs/recurrence.md v1.15.0).
        if draft.due != nil { serverFacts.recurrence = draft.recurrence }
    }

    /// `true` when `completedAt` is set.
    public var isCompleted: Bool { completedAt != nil }

    /// `true` when the task is a tombstone.
    public var isDeleted: Bool { deletedAt != nil }

    /// `true` when the task belongs in the Inbox: no project and no plan
    /// (server-contract.md, "Today bucketing"). Upstream docs/today-and-upcoming.md
    /// v1.15.0, "Where planned tasks go": "The Inbox holds tasks with no project and no
    /// plan. A due date, a start date or Someday takes a task out; clear it and the task
    /// comes back. Subtasks leave with their parent. A deadline alone doesn't."
    ///
    /// A time sector takes a task out too (WP-27c): "A task with a sector and no do-on date
    /// is planned. It leaves the Inbox and Anytime" (docs/time-sectors.md v1.15.0, "What a
    /// sector is"). Any sector value counts, also one this client cannot read, as upstream
    /// ("Placed means a project or a schedule (a do-on date, a start date, past or future,
    /// Someday, or a time sector …)", web/src/lib/inbox.ts v1.15.0). A day part does not
    /// take a task out. Subtasks follow their parent; that is left to the list that shows
    /// them.
    public var isInInbox: Bool { projectID == nil && due == nil && start == nil && sector == nil }

    /// Where the task sits in the hierarchy: project, section and parent. (Named
    /// `placement` since WP-45, when ``location`` became where the task happens.)
    public var placement: TaskPlacement {
        get { TaskPlacement(projectID: projectID, sectionID: sectionID, parentID: parentID) }
        set {
            projectID = newValue.projectID
            sectionID = newValue.sectionID
            parentID = newValue.parentID
            if let workspace = newValue.workspace { workspaceID = workspace.id }
            if let position = newValue.position { self.position = position }
        }
    }
}

/// A task's place in the hierarchy (project, section, parent). `nil` project means no
/// project. Not to be confused with ``TaskLocation``, where a task happens.
public struct TaskPlacement: Hashable, Sendable, Codable {
    public var projectID: ProjectID?
    public var sectionID: SectionID?
    public var parentID: TaskID?
    /// The task's own `workspace_id` a move writes with the placement, or `nil` (the usual
    /// case) for a move that leaves it alone. Set when a task leaves its project for the
    /// Inbox of an account with two or more workspaces, so it stays in the workspace it was
    /// in (issue #196; upstream web/src/lib/ops.ts v1.15.0, "keeps the workspace it was
    /// in", #508). ``TaskItem/placement`` never reads it back.
    public var workspace: WorkspaceAssignment?
    /// The task's `position` a move writes with the placement, or `nil` (the usual case) for
    /// a move that leaves it alone. Set when a drag drops a task into another section at a
    /// place (issue #336): "Moving between sections/parents writes `section_id`/`parent_id`
    /// and `position` in one batch with one timestamp" (docs/server-contract.md,
    /// "Ordering"). ``TaskItem/placement`` never reads it back.
    public var position: Double?

    public init(
        projectID: ProjectID? = nil, sectionID: SectionID? = nil, parentID: TaskID? = nil,
        workspace: WorkspaceAssignment? = nil, position: Double? = nil
    ) {
        self.projectID = projectID
        self.sectionID = sectionID
        self.parentID = parentID
        self.workspace = workspace
        self.position = position
    }

    /// No project, no section, no parent.
    public static let none = TaskPlacement()
}

/// The `workspace_id` a move writes (``TaskPlacement/workspace``): a workspace, or `nil`
/// for the account's default workspace (written as null, as upstream does).
public struct WorkspaceAssignment: Hashable, Sendable, Codable {
    public var id: WorkspaceID?

    public init(_ id: WorkspaceID?) {
        self.id = id
    }
}

/// A project (list) of tasks. Fields follow docs/server-contract.md ("Projects").
/// There is no Inbox project: the Inbox is derived (see ``TaskItem/isInInbox``).
/// Not modelled yet: icon, archived, description, status and the rest.
public struct Project: Identifiable, Hashable, Sendable, Codable {
    /// Opaque ID.
    public var id: ProjectID
    /// `name`.
    public var name: String
    /// `position`: lists sort by `(position, id)`.
    public var position: Double
    /// `parent_id`: the parent project of a sub-project (any depth).
    public var parentID: ProjectID?
    /// `color`, exactly as the server sends it, or `nil` when it sends none.
    ///
    /// The pinned schema (v1.15.0) types it as a plain `string` with no format; the
    /// format is **unknown** (question for the server). Sections document a palette
    /// colour as `#rrggbb`, so that is the likely form, but nothing here relies on it:
    /// the value is stored and passed on unchanged, and the UI ignores a value it
    /// cannot parse.
    public var color: String?
    /// `workspace_id`: the workspace of a top-level project, `nil` for the account's
    /// default workspace (issue #196). A sub-project belongs to its root project's
    /// workspace; see ``WorkspacePartition``.
    public var workspaceID: WorkspaceID?
    /// `archived` (a boolean of the project, upstream docs/sync.md v1.15.0, "Schema (v1)";
    /// docs/api.md "Project fields"): the project is hidden without being deleted, "it and
    /// its tasks are kept as they are" (upstream docs/archived-projects.md). Archiving
    /// writes it on every sub-project too; unarchiving one project does not cascade
    /// (docs/sync.md, "Cascades are per-project ops"). Read only here: this client does
    /// not archive or restore (issue #418).
    public var isArchived: Bool

    public init(
        id: ProjectID,
        name: String,
        position: Double = 0,
        parentID: ProjectID? = nil,
        color: String? = nil,
        workspaceID: WorkspaceID? = nil,
        isArchived: Bool = false
    ) {
        self.id = id
        self.name = name
        self.position = position
        self.parentID = parentID
        self.color = color
        self.workspaceID = workspaceID
        self.isArchived = isArchived
    }

    /// A value encoded before `isArchived` existed (another device's app version, a stored
    /// snapshot) reads as not archived.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(ProjectID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        position = try container.decode(Double.self, forKey: .position)
        parentID = try container.decodeIfPresent(ProjectID.self, forKey: .parentID)
        color = try container.decodeIfPresent(String.self, forKey: .color)
        workspaceID = try container.decodeIfPresent(WorkspaceID.self, forKey: .workspaceID)
        isArchived = try container.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
    }
}

/// User input for a task that has not been created yet (Quick Add, Watch dictation,
/// Ramble proposals). Everything except the title is optional.
public struct TaskDraft: Hashable, Sendable, Codable {
    public var title: String
    public var notes: String?
    public var due: Due?
    public var deadline: CalendarDay?
    public var priority: Int
    /// `nil` means no project.
    public var projectID: ProjectID?
    /// `evening`: listed under This Evening in Today (``TaskItem/evening``). Quick Add's
    /// When chip sets it with This Evening (issue #121).
    public var evening: Bool
    /// `start`: `nil` (anytime), Someday or a start day (``TaskItem/start``). Quick Add's
    /// When chip sets Someday (issue #121).
    public var start: StartValue?
    /// `recurrence`: the stored repeat rule (``RepeatRule``), Quick Add's Repeat chip or a
    /// typed repeat phrase (issue #312). Only together with ``due``: a rule needs a due date.
    public var recurrence: String?
    /// `labels`: the labels Quick Add's `@name` words name, in the order typed.
    public var labelIDs: [LabelID]

    public init(
        title: String,
        notes: String? = nil,
        due: Due? = nil,
        deadline: CalendarDay? = nil,
        priority: Int = TaskItem.defaultPriority,
        projectID: ProjectID? = nil,
        evening: Bool = false,
        start: StartValue? = nil,
        recurrence: String? = nil,
        labelIDs: [LabelID] = []
    ) {
        self.title = title
        self.notes = notes
        self.due = due
        self.deadline = deadline
        self.priority = priority
        self.projectID = projectID
        self.evening = evening
        self.start = start
        self.recurrence = recurrence
        self.labelIDs = labelIDs
    }

    private enum CodingKeys: String, CodingKey {
        case title, notes, due, deadline, priority, projectID, evening, start, recurrence, labelIDs
    }

    /// Reads drafts stored before `evening`, `start` and `labelIDs` existed, too (stored
    /// Quick Add drafts, ``Draft`` payloads in the local store).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        due = try container.decodeIfPresent(Due.self, forKey: .due)
        deadline = try container.decodeIfPresent(CalendarDay.self, forKey: .deadline)
        priority = try container.decode(Int.self, forKey: .priority)
        projectID = try container.decodeIfPresent(ProjectID.self, forKey: .projectID)
        evening = try container.decodeIfPresent(Bool.self, forKey: .evening) ?? false
        start = try container.decodeIfPresent(StartValue.self, forKey: .start)
        recurrence = try container.decodeIfPresent(String.self, forKey: .recurrence)
        labelIDs = try container.decodeIfPresent([LabelID].self, forKey: .labelIDs) ?? []
    }

    /// The title with surrounding whitespace removed.
    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A draft can be saved once its title is not blank.
    public var canSave: Bool { !trimmedTitle.isEmpty }
}

extension Array where Element == TaskItem {
    /// Server list order: `(position, id)` ascending (server-contract.md "Ordering").
    public func sortedForList() -> [TaskItem] {
        sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
}

extension Array where Element == Project {
    /// Server list order: `(position, id)` ascending.
    public func sortedForList() -> [Project] {
        sorted { ($0.position, $0.id) < ($1.position, $1.id) }
    }
}

// Archived projects (issue #418). Upstream's rule, web/src/lib/localData.ts v1.15.0: the
// live projects include the archived ones, "so their names, colours and tasks still
// resolve"; "what the sidebar and other browsing lists show" is "neither deleted nor
// archived"; and "pickers and quick add ... leave archived projects out themselves".
extension Sequence where Element == Project {
    /// The projects that are not archived, in this order: what the Projects list and the
    /// sidebars show, and everything a task can be put into (``ProjectDestinations``).
    public var active: [Project] { filter { !$0.isArchived } }

    /// The archived projects, in this order: the collapsed Archived section.
    public var archived: [Project] { filter(\.isArchived) }
}

/// Where a task may be put (issue #418): never into an archived project. One rule for
/// every way of choosing a project: Move to Project and its drag targets, the project
/// pickers of Quick Add and Quick Entry, `#project` in a typed line, the Share extension
/// and the project parameter of the Shortcuts actions.
public enum ProjectDestinations {
    /// The projects of `projects` a task can be created in or moved to, in the same order.
    public static func projects(in projects: some Sequence<Project>) -> [Project] {
        projects.active
    }

    /// `true` when a task may be created in or moved to `id`: no project (the Inbox), or a
    /// project of `projects` that is not archived. An unknown project is not offered.
    public static func accepts(_ id: ProjectID?, in projects: some Sequence<Project>) -> Bool {
        guard let id else { return true }
        return projects.contains { $0.id == id && !$0.isArchived }
    }

    /// `true` unless `id` is an archived project of `projects`: no project, a project that
    /// is not archived, or one this device does not know.
    public static func isActive(_ id: ProjectID?, in projects: some Sequence<Project>) -> Bool {
        guard let id else { return true }
        return !projects.contains { $0.id == id && $0.isArchived }
    }
}
