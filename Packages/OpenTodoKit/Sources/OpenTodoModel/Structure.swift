import Foundation

/// A change to the account's structure (issue #320): projects, sections and labels,
/// created, edited, deleted or moved. Unlike a task ``Command`` it can touch many
/// entities, so it is planned as field writes (``StructurePlanner``) that the repository
/// queues as ordinary ops, in one batch, and undoes by writing the values back.
public struct StructureCommand: Hashable, Sendable {
    public var id: CommandID
    public var intent: StructureIntent

    public init(_ intent: StructureIntent, id: CommandID = .generate()) {
        self.id = id
        self.intent = intent
    }
}

/// What a ``StructureCommand`` does. Every case writes what the OpenTodo web app writes
/// for it (upstream web/src/lib v1.15.0; see ``StructurePlanner``).
public enum StructureIntent: Hashable, Sendable {
    /// A new project, last among its siblings (`parentID` `nil`: at the top level). A
    /// top-level project starts in `workspaceID` (`nil`: the default workspace); a
    /// sub-project follows its parent.
    case createProject(ProjectID, name: String, color: String, parentID: ProjectID?, workspaceID: WorkspaceID?)
    /// A new name and/or colour; one op per changed field.
    case editProject(ProjectID, name: String?, color: String?)
    /// Moves the project to the trash; its direct sub-projects move up a level. A shared
    /// project (its owner only) is deleted for every member: its open tasks and its notes
    /// are first copied into the owner's Inbox and personal notes (issue #334).
    case deleteProject(ProjectID)
    /// A step among the project's siblings.
    case moveProject(ProjectID, ManualOrder.Step)
    /// Archives the project and every sub-project below it that is not archived yet (issue
    /// #418). Nothing else is written: tasks, sections, reminders and the tree stay as they
    /// are.
    case archiveProject(ProjectID)
    /// Restores one archived project. Its sub-projects stay archived until each is restored.
    case unarchiveProject(ProjectID)
    /// A new section, last in its project.
    case createSection(SectionID, projectID: ProjectID, name: String)
    case renameSection(SectionID, name: String)
    /// Deletes the section; its open tasks move to "No section".
    case deleteSection(SectionID)
    case moveSection(SectionID, ManualOrder.Step)
    /// A new label (`color` `nil`: the first palette colour no label uses), in
    /// `workspaceID` (`nil`: the default workspace).
    case createLabel(LabelID, name: String, color: String?, workspaceID: WorkspaceID?)
    case editLabel(LabelID, name: String?, color: String?)
    /// Deletes the label and takes it off every task that carries it.
    case deleteLabel(LabelID)
    case moveLabel(LabelID, ManualOrder.Step)
    /// Moves a task with its subtasks into another sharing scope (issue #334): a shared
    /// project to the Inbox or a personal project, or the other way round. "Who can see an
    /// existing task never changes", so the move is a copy in `placement`'s project plus a
    /// tombstone on every original (upstream web/src/lib/ops.ts v1.15.0,
    /// `moveTaskAcrossScopes`). `placement`'s section and workspace go to the copy of the
    /// task; its parent is not used (a copy across scopes starts at the top level).
    case moveTaskAcrossScopes(TaskID, to: TaskPlacement)
    /// Places a task in the day order Today and Upcoming share (issue #390; upstream
    /// web/src/lib/viewOrderMove.ts v1.15.0, `moveInViewOrder` on `user_prefs`): one
    /// batch on the account's preferences, `today_manual_order` and, on the first move
    /// under another order, `today_sort_by` "position" and `today_sort_dir` "asc"
    /// (``DayOrder/patch(_:shown:moving:to:pins:isOpen:)``). No task is written. `shown`
    /// are the rows of `page` that take part in the order, in display order: Today's
    /// tasks of the day (not Overdue), or the tasks of Upcoming's days. A first move in
    /// Upcoming writes `upcoming_sort_by` and `upcoming_sort_dir` instead; the list is the
    /// same. `pins`: the task was dropped at a line in another day, whose date is written
    /// right before (``DayOrder/patch(_:shown:moving:to:pins:isOpen:)``).
    case placeInDayOrder(
        TaskID, DayOrder.Placement, shown: [TaskID], page: DayOrderPage = .today, pins: Bool = false)

    /// The kind of entity the intent is about, and its ID.
    public var subject: (kind: StructureEntity, id: String) {
        switch self {
        case let .createProject(id, _, _, _, _), let .editProject(id, _, _), let .deleteProject(id),
            let .moveProject(id, _), let .archiveProject(id), let .unarchiveProject(id):
            (.project, id.rawValue)
        case let .createSection(id, _, _), let .renameSection(id, _), let .deleteSection(id), let .moveSection(id, _):
            (.section, id.rawValue)
        case let .createLabel(id, _, _, _), let .editLabel(id, _, _), let .deleteLabel(id), let .moveLabel(id, _):
            (.label, id.rawValue)
        case let .moveTaskAcrossScopes(id, _):
            (.task, id.rawValue)
        case .placeInDayOrder:
            (.userPreferences, DayOrder.preferencesID)
        }
    }
}

/// The entity kinds a structure change writes.
public enum StructureEntity: String, Hashable, Sendable, CaseIterable {
    case project
    case section
    case label
    case task
    /// A standalone note (upstream's `note` entity), which this client does not show; a
    /// shared project's deletion copies and tombstones its notes (issue #334).
    case note
    /// The account's `user_prefs` row: the day order (issue #390).
    case userPreferences = "user_prefs"
    /// A comment. No structure change writes one; the confirmation of a comment on a shared
    /// task lists its fields as writes (issue #81).
    case comment
}

/// A JSON op value of a structure write.
public enum FieldValue: Hashable, Sendable {
    case null
    case bool(Bool)
    /// Unix milliseconds (`created_at`, `deleted_at`).
    case milliseconds(Int64)
    case number(Double)
    case string(String)
    case strings([String])
    /// A value as stored, in wire JSON: what a copy across sharing scopes carries over
    /// unchanged, also for fields this client does not model (issue #334).
    case json(Data)

    public static func date(_ date: Date) -> FieldValue {
        .milliseconds(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }

    public static func optional(_ value: String?) -> FieldValue {
        value.map(FieldValue.string) ?? .null
    }
}

/// One field write of a structure change, with the value it replaces.
public struct FieldWrite: Hashable, Sendable {
    public var entity: StructureEntity
    public var id: String
    public var field: String
    public var value: FieldValue
    /// The value before the write; `nil` for a field of an entity the change creates.
    public var previous: FieldValue?

    public init(_ entity: StructureEntity, _ id: String, _ field: String, _ value: FieldValue, previous: FieldValue?) {
        self.entity = entity
        self.id = id
        self.field = field
        self.value = value
        self.previous = previous
    }
}

/// Why a structure change cannot be made.
public enum StructureError: Error, Hashable, Sendable {
    /// The project, section or label is unknown or deleted.
    case notFound
    /// A project, section or label needs a name.
    case emptyName
    /// A label with this name (ignoring case) already exists in the workspace: "Label
    /// names are unique within a workspace" (upstream web/src/lib/labels.ts v1.15.0).
    case labelExists(LabelID)
    /// The item is already at that edge of its list, or no position fits.
    case cannotMove
    /// The user's role in the shared project does not allow it.
    case notAllowed
    /// The user's role allows it, but this client cannot send it from an encrypted account: it
    /// spans several projects, and at least one of them is shared (issue #81).
    case unsupported
    /// A write would replace an encrypted value or restore one that can't be verified.
    case protectedName
    /// The name the person typed starts with the prefix reserved for encrypted values.
    case reservedName
    /// A task cannot move this way: it is completed, already in that scope, its
    /// destination is unknown, or it carries an encrypted value and would move into a
    /// shared project (issue #334).
    case cannotMoveTask
    /// Undo found nothing to take back.
    case nothingToUndo
}

/// What one user may do with a project, from their role in it (upstream
/// web/src/lib/sharing.ts v1.15.0): a project without a membership is the user's own
/// (`roleOf` reads it as `owner`). Owners and admins edit the project (name, colour,
/// position, sub-projects); only the owner deletes it; everyone but a viewer edits its
/// tasks, which includes its sections.
public struct ProjectRights: Hashable, Sendable {
    /// `owner`, `admin`, `editor` or `viewer`; an open set. `nil`: a personal project.
    public var role: String?
    /// The project is shared (it has a membership).
    public var isShared: Bool

    public init(role: String?, isShared: Bool) {
        self.role = role
        self.isShared = isShared
    }

    /// A personal project.
    public static let personal = ProjectRights(role: nil, isShared: false)

    /// An archived project as the app shows it (issue #418): nothing is changed in it, as
    /// for a viewer.
    public static let archived = ProjectRights(role: "viewer", isShared: false)

    private var effectiveRole: String { role ?? (isShared ? "viewer" : "owner") }

    /// Rename, recolour, reorder, add a sub-project.
    public var canEditProject: Bool { ["owner", "admin"].contains(effectiveRole) }
    /// Archive and restore: "In a shared project, only the owner or an admin can restore it,
    /// the same people who can archive it" (upstream docs/archived-projects.md v1.15.0).
    public var canArchiveProject: Bool { canEditProject }
    /// Move to the trash: the owner only; a shared project is deleted for every member
    /// (issue #334).
    public var canDeleteProject: Bool { effectiveRole == "owner" }
    /// Add, edit, complete, delete and move tasks; `false` for a viewer.
    public var canEditTasks: Bool { effectiveRole != "viewer" }

    /// The rights of `projectID` from the account's memberships (``Team``), the one
    /// source of membership data (issue #334): an unshared project is personal; a shared
    /// one carries the role the last exchange listed.
    public init(_ projectID: ProjectID, in team: Team) {
        if let membership = team.membership(of: projectID) {
            self.init(role: membership.role?.rawValue, isShared: true)
        } else {
            self = .personal
        }
    }

    /// The rights in every shared project of `team`.
    public static func of(_ team: Team) -> [ProjectID: ProjectRights] {
        Dictionary(
            team.memberships.map { ($0.projectID, ProjectRights($0.projectID, in: team)) },
            uniquingKeysWith: { first, _ in first })
    }

    /// Create, rename, reorder and delete sections.
    public var canEditSections: Bool { effectiveRole != "viewer" }
}

/// The colours the web app offers (upstream web/src/ui/tokens/palette.ts v1.15.0,
/// `HUES`, and web/src/lib/ops.ts, `PALETTE`).
public enum StructurePalette {
    /// The twelve label hues, in the web app's order (`LABEL_PALETTE`).
    public static let labelColors: [String] = [
        "#ef4444", "#f97316", "#eab308", "#84cc16", "#22c55e", "#14b8a6",
        "#06b6d4", "#3b82f6", "#6366f1", "#8b5cf6", "#ec4899", "#64748b",
    ]
    /// The eight colours a new project picks from at random when none is chosen.
    public static let projectColors: [String] = [
        "#ef4444", "#f97316", "#eab308", "#22c55e", "#14b8a6", "#3b82f6", "#8b5cf6", "#ec4899",
    ]

    /// A colour for a new project, as the web app picks one (`pickColor`: at random).
    public static func randomProjectColor() -> String {
        projectColors.randomElement() ?? projectColors[0]
    }

    /// The colour of a new label without one: the first hue no live label uses, else
    /// the hue at `now` milliseconds modulo twelve (upstream `createLabel`).
    public static func newLabelColor(used: Set<String>, now: Date) -> String {
        if let free = labelColors.first(where: { !used.contains($0) }) { return free }
        let milliseconds = Int64((now.timeIntervalSince1970 * 1_000).rounded())
        return labelColors[Int(milliseconds % Int64(labelColors.count))]
    }
}
