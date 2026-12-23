import Foundation

/// What ``StructurePlanner`` reads: the stored rows a structure change depends on.
public struct StructureSnapshot: Sendable {
    /// Every project that is not deleted, of every workspace.
    public var projects: [Project]
    /// Every section that is not deleted.
    public var sections: [ProjectSection]
    /// Every label that is not deleted, of every workspace.
    public var labels: [TaskLabel]
    /// Tasks that are not deleted and that the change may rewrite: those in the section
    /// being deleted, or those carrying the label being deleted.
    public var tasks: [TaskItem]
    /// The account's ID and shared projects (issue #334): the user's role in each, and who
    /// may be assigned in a copy's destination.
    public var team: Team
    /// The tasks a copy across sharing scopes reads (issue #334), as stored, deleted ones
    /// included: every task of the shared project being deleted, or the task being moved
    /// across scopes and its subtasks.
    public var taskRecords: [EntityRecord]
    /// The parent of every live task that has one, by task ID (issue #334): a move across
    /// scopes takes the task's subtree along.
    public var taskParents: [String: String]
    /// The standalone notes of the shared project being deleted, as stored (issue #334).
    public var noteRecords: [EntityRecord]
    /// The account's stored day order (issue #390), for ``StructureIntent/placeInDayOrder(_:_:shown:page:pins:)``.
    public var dayOrder: DayOrderSettings
    /// The IDs of ``dayOrder`` whose tasks are open (not completed, not deleted): a move
    /// keeps them in the list while Today does not show them.
    public var openDayOrderTasks: Set<String>

    public init(
        projects: [Project] = [], sections: [ProjectSection] = [], labels: [TaskLabel] = [], tasks: [TaskItem] = [],
        team: Team = .none, taskRecords: [EntityRecord] = [], taskParents: [String: String] = [:],
        noteRecords: [EntityRecord] = [], dayOrder: DayOrderSettings = .none, openDayOrderTasks: Set<String> = []
    ) {
        self.projects = projects
        self.sections = sections
        self.labels = labels
        self.tasks = tasks
        self.team = team
        self.taskRecords = taskRecords
        self.taskParents = taskParents
        self.noteRecords = noteRecords
        self.dayOrder = dayOrder
        self.openDayOrderTasks = openDayOrderTasks
    }

    /// The user's rights in a project, from ``team``.
    public func rights(of id: ProjectID) -> ProjectRights { ProjectRights(id, in: team) }

    /// The user's rights where a task is: its project's, or their own for the Inbox.
    func rights(of id: ProjectID?) -> ProjectRights { id.map { rights(of: $0) } ?? .personal }
}

/// Plans the field writes of a ``StructureIntent``: exactly the ops the OpenTodo web app
/// writes for the same change (upstream web/src/lib v1.15.0), with the values they
/// replace for undo. Pure; the repository reads the ``StructureSnapshot`` and writes the
/// result in one transaction.
///
/// - `createProject` (`ops.ts`, `createProject`): `name` (trimmed), `color`, `position`
///   (now, or one more than the last live sibling under the same parent when that is
///   later), `archived` false, `parent_id`, `created_at`, `deleted_at` null, and
///   `workspace_id` for a top-level project outside the default workspace.
/// - `editProject` (`undoActions.ts`, `projectEditUndoable`): one op per changed field.
/// - `deleteProject` (`ops.ts`, `deleteProject`): each direct live sub-project's
///   `parent_id` becomes the project's own parent, then the project's `deleted_at`. A
///   personal project's tasks are not written: they keep `project_id` and are hidden while
///   the project is in the trash. A shared project (its owner only, issue #334) first gets,
///   in this order: a copy of each open task in the owner's Inbox (``ScopeCopy/tasks``,
///   only the owner stays assigned), a tombstone on each of its live tasks, and for each
///   live note a copy in the owner's personal notes in the project's workspace followed by
///   the note's tombstone; tasks and notes in ID order, as the web app reads them.
/// - `archiveProject` (`ops.ts`, `archiveProject`): `archived` true on the project, then on
///   each live project below it that is not archived, in `descendants` order. A
///   sub-project the user may not archive is left out: the web app writes it and the server
///   refuses it, which ends the same. Restoring writes `archived` false on the one project
///   ("Unarchiving does not cascade", docs/sync.md).
/// - `moveTaskAcrossScopes` (`ops.ts`, `moveTaskAcrossScopes`, `planProjectChange`, issue
///   #334): copies of the task and its subtree in the destination (the task's copy with
///   the placement's section and workspace and `position` now; only members of the
///   destination stay assigned), then a tombstone on each original.
/// - `createSection` (`sections.ts`): `name`, `project_id`, `position` (after the last
///   live section, or now), `created_at`, `deleted_at` null.
/// - `deleteSection` (`sections.ts`, `planDeleteSection`): the section's `deleted_at`,
///   then `section_id` null on each of its open tasks.
/// - `createLabel` (`labels.ts`): `name`, `color`, `position` now, `created_at`,
///   `deleted_at` null, and `workspace_id` outside the default workspace.
/// - `deleteLabel` (`labels.ts`, `planDeleteLabel`): `labels` without it on every task
///   that carries it, then the label's `deleted_at`.
/// - moves (`move.ts`, `sections.ts`, `labels.ts`): ``ManualOrder``, among the live
///   siblings (projects that are not archived, with the same parent in the same workspace; the sections of the
///   project; every live label).
/// - `placeInDayOrder` (`viewOrderMove.ts`, `moveInViewOrder` on `user_prefs`, issue #390):
///   `today_manual_order` and, on the first move under another order, `today_sort_by`
///   "position" and `today_sort_dir` "asc", on the account's preferences (``DayOrder``).
///   Undo writes the stored values back (the web app's undo base: an empty list and
///   empty strings where nothing was stored).
///
/// Protected names (issue #32): a project, section or label name stored end-to-end
/// encrypted (``EncryptedValue``) is kept as it came. This client can neither read nor
/// encrypt it, so a new name over it is refused with ``StructureError/protectedName`` before
/// anything is planned, also when the screen still showed an older plaintext name; the
/// stored value passed back unchanged writes nothing, and changes that write no name (a
/// colour, the order, archiving, deleting) are planned as usual. No name is written in the
/// encrypted envelope either: every client would read it as ciphertext. The repositories
/// check undo and redo the same way, against the names stored when they are written
/// (``FieldWrite/changesProtectedName(from:)``).
public enum StructurePlanner {
    /// - Parameter newID: The ID of each copy across scopes (a lowercase UUID, as the web
    ///   app's `uuid()`).
    public static func plan(
        _ intent: StructureIntent, in snapshot: StructureSnapshot, now: Date,
        newID: () -> String = { TaskID.generate().rawValue }
    ) throws(StructureError) -> [FieldWrite] {
        let nowMillis = FieldValue.date(now)
        let nowNumber = Double(Int64((now.timeIntervalSince1970 * 1_000).rounded()))
        switch intent {
        case let .createProject(id, name, color, parentID, workspaceID):
            let name = try trimmed(name)
            try protect(nil, name)
            let parent = parentID.flatMap { id in snapshot.projects.first { $0.id == id } }
            if let parent, !snapshot.rights(of: parent.id).canEditProject { throw .notAllowed }
            var position = nowNumber
            for sibling in snapshot.projects where sibling.id != id && sibling.parentID == parent?.id {
                if sibling.position >= position { position = sibling.position + 1 }
            }
            let raw = id.rawValue
            var writes: [FieldWrite] = [
                FieldWrite(.project, raw, "name", .string(name), previous: nil),
                FieldWrite(.project, raw, "color", .string(color), previous: nil),
                FieldWrite(.project, raw, "position", .number(position), previous: nil),
                FieldWrite(.project, raw, "archived", .bool(false), previous: nil),
                FieldWrite(.project, raw, "parent_id", .optional(parent?.id.rawValue), previous: nil),
                FieldWrite(.project, raw, "created_at", nowMillis, previous: nil),
                FieldWrite(.project, raw, "deleted_at", .null, previous: nil),
            ]
            if parent == nil, let workspaceID {
                writes.append(FieldWrite(.project, raw, "workspace_id", .string(workspaceID.rawValue), previous: nil))
            }
            return writes

        case let .editProject(id, name, color):
            let project = try live(id, in: snapshot.projects)
            guard snapshot.rights(of: id).canEditProject else { throw .notAllowed }
            var writes: [FieldWrite] = []
            if let name {
                let name = try trimmed(name)
                try protect(project.name, name)
                if name != project.name {
                    writes.append(FieldWrite(.project, id.rawValue, "name", .string(name), previous: .string(project.name)))
                }
            }
            if let color, color != project.color {
                writes.append(
                    FieldWrite(.project, id.rawValue, "color", .string(color), previous: .optional(project.color)))
            }
            return writes

        case let .deleteProject(id):
            let project = try live(id, in: snapshot.projects)
            let rights = snapshot.rights(of: id)
            guard rights.canDeleteProject else { throw .notAllowed }
            var writes: [FieldWrite] = []
            if rights.isShared {
                writes += sharedProjectCopies(project, in: snapshot, now: nowMillis, at: now, newID: newID)
            }
            for child in snapshot.projects.sorted(by: { $0.id < $1.id }) where child.parentID == id && child.id != id {
                let parent = project.parentID == child.id ? nil : project.parentID
                writes.append(
                    FieldWrite(
                        .project, child.id.rawValue, "parent_id", .optional(parent?.rawValue),
                        previous: .optional(child.parentID?.rawValue)))
            }
            writes.append(FieldWrite(.project, id.rawValue, "deleted_at", nowMillis, previous: .null))
            return writes

        case let .moveProject(id, step):
            let project = try live(id, in: snapshot.projects)
            guard snapshot.rights(of: id).canEditProject else { throw .notAllowed }
            let siblings = projectSiblings(of: project, in: snapshot.projects)
            let items = siblings.map {
                ManualOrder.Item(id: $0.id.rawValue, position: $0.position, isWritable: snapshot.rights(of: $0.id).canEditProject)
            }
            return try positions(.project, items, moving: id.rawValue, step, current: siblings.map { ($0.id.rawValue, $0.position) })

        case let .archiveProject(id):
            _ = try live(id, in: snapshot.projects)
            guard snapshot.rights(of: id).canArchiveProject else { throw .notAllowed }
            return projectsToArchive(id, in: snapshot.projects, rights: snapshot.rights(of:)).map { project in
                FieldWrite(.project, project.id.rawValue, "archived", .bool(true), previous: .bool(false))
            }

        case let .unarchiveProject(id):
            let project = try live(id, in: snapshot.projects)
            guard snapshot.rights(of: id).canArchiveProject else { throw .notAllowed }
            guard project.isArchived else { return [] }
            return [FieldWrite(.project, id.rawValue, "archived", .bool(false), previous: .bool(true))]

        case let .createSection(id, projectID, name):
            let name = try trimmed(name)
            try protect(nil, name)
            _ = try live(projectID, in: snapshot.projects)
            guard snapshot.rights(of: projectID).canEditSections else { throw .notAllowed }
            let siblings = snapshot.sections.filter { $0.projectID == projectID }
            let position = ManualOrder.positionAtEnd(
                siblings.map { ManualOrder.Item(id: $0.id.rawValue, position: $0.position) }, except: id.rawValue,
                fallback: nowNumber)
            let raw = id.rawValue
            return [
                FieldWrite(.section, raw, "name", .string(name), previous: nil),
                FieldWrite(.section, raw, "project_id", .string(projectID.rawValue), previous: nil),
                FieldWrite(.section, raw, "position", .number(position), previous: nil),
                FieldWrite(.section, raw, "created_at", nowMillis, previous: nil),
                FieldWrite(.section, raw, "deleted_at", .null, previous: nil),
            ]

        case let .renameSection(id, name):
            let section = try live(id, in: snapshot.sections)
            guard snapshot.rights(of: section.projectID).canEditSections else { throw .notAllowed }
            let name = try trimmed(name)
            try protect(section.name, name)
            guard name != section.name else { return [] }
            return [FieldWrite(.section, id.rawValue, "name", .string(name), previous: .string(section.name))]

        case let .deleteSection(id):
            let section = try live(id, in: snapshot.sections)
            guard snapshot.rights(of: section.projectID).canEditSections else { throw .notAllowed }
            var writes = [FieldWrite(.section, id.rawValue, "deleted_at", nowMillis, previous: .null)]
            for task in snapshot.tasks.sorted(by: { $0.id.rawValue < $1.id.rawValue })
            where task.sectionID == id && !task.isDeleted && !task.isCompleted {
                writes.append(FieldWrite(.task, task.id.rawValue, "section_id", .null, previous: .string(id.rawValue)))
            }
            return writes

        case let .moveSection(id, step):
            let section = try live(id, in: snapshot.sections)
            guard snapshot.rights(of: section.projectID).canEditSections else { throw .notAllowed }
            let siblings = snapshot.sections.filter { $0.projectID == section.projectID }
            return try positions(
                .section, siblings.map { ManualOrder.Item(id: $0.id.rawValue, position: $0.position) },
                moving: id.rawValue, step, current: siblings.map { ($0.id.rawValue, $0.position) })

        case let .createLabel(id, name, color, workspaceID):
            let name = try trimmed(name)
            try protect(nil, name)
            if let existing = sameName(name, workspaceID: workspaceID, except: id, in: snapshot.labels) {
                throw .labelExists(existing.id)
            }
            let color = color ?? StructurePalette.newLabelColor(used: Set(snapshot.labels.compactMap(\.color)), now: now)
            let raw = id.rawValue
            var writes: [FieldWrite] = [
                FieldWrite(.label, raw, "name", .string(name), previous: nil),
                FieldWrite(.label, raw, "color", .string(color), previous: nil),
                FieldWrite(.label, raw, "position", .number(nowNumber), previous: nil),
                FieldWrite(.label, raw, "created_at", nowMillis, previous: nil),
                FieldWrite(.label, raw, "deleted_at", .null, previous: nil),
            ]
            if let workspaceID {
                writes.append(FieldWrite(.label, raw, "workspace_id", .string(workspaceID.rawValue), previous: nil))
            }
            return writes

        case let .editLabel(id, name, color):
            let label = try live(id, in: snapshot.labels)
            var writes: [FieldWrite] = []
            if let name {
                let name = try trimmed(name)
                try protect(label.name, name)
                if let existing = sameName(name, workspaceID: label.workspaceID, except: id, in: snapshot.labels) {
                    throw .labelExists(existing.id)
                }
                if name != label.name {
                    writes.append(FieldWrite(.label, id.rawValue, "name", .string(name), previous: .string(label.name)))
                }
            }
            if let color, color != label.color {
                writes.append(FieldWrite(.label, id.rawValue, "color", .string(color), previous: .optional(label.color)))
            }
            return writes

        case let .deleteLabel(id):
            _ = try live(id, in: snapshot.labels)
            var writes: [FieldWrite] = []
            for task in snapshot.tasks.sorted(by: { $0.id.rawValue < $1.id.rawValue })
            where !task.isDeleted && task.labelIDs.contains(id) {
                writes.append(
                    FieldWrite(
                        .task, task.id.rawValue, "labels", .strings(task.labelIDs.filter { $0 != id }.map(\.rawValue)),
                        previous: .strings(task.labelIDs.map(\.rawValue))))
            }
            writes.append(FieldWrite(.label, id.rawValue, "deleted_at", nowMillis, previous: .null))
            return writes

        case let .moveLabel(id, step):
            _ = try live(id, in: snapshot.labels)
            return try positions(
                .label, snapshot.labels.map { ManualOrder.Item(id: $0.id.rawValue, position: $0.position) },
                moving: id.rawValue, step, current: snapshot.labels.map { ($0.id.rawValue, $0.position) })

        case let .moveTaskAcrossScopes(id, placement):
            return try moveAcrossScopes(id, to: placement, in: snapshot, now: nowMillis, newID: newID)

        case let .placeInDayOrder(id, placement, shown, page, pins):
            // The page's own sort fields; the list is shared.
            let stored = snapshot.dayOrder.page(page)
            guard
                let patch = DayOrder.patch(
                    stored, shown: shown.map(\.rawValue), moving: id.rawValue, to: placement, pins: pins,
                    isOpen: snapshot.openDayOrderTasks.contains)
            else { throw .cannotMove }
            let row = DayOrder.preferencesID
            var writes = [
                FieldWrite(
                    .userPreferences, row, "today_manual_order", .strings(patch.order), previous: .strings(stored.order))
            ]
            if patch.switchesToManual {
                writes.append(
                    FieldWrite(
                        .userPreferences, row, page.sortByField, .string(DayOrderSettings.manualSort),
                        previous: .string(stored.sortBy)))
                writes.append(
                    FieldWrite(
                        .userPreferences, row, page.sortDirectionField, .string(DayOrderSettings.ascending),
                        previous: .string(stored.sortDirection)))
            }
            return writes
        }
    }

    /// The copies and tombstones that come before a shared project's own tombstone
    /// (upstream `deleteProject`, the `shared` branch).
    private static func sharedProjectCopies(
        _ project: Project, in snapshot: StructureSnapshot, now nowMillis: FieldValue, at now: Date,
        newID: () -> String
    ) -> [FieldWrite] {
        let tasks = snapshot.taskRecords
            .filter { $0.decoded("project_id", defaults: ScopeCopy.taskDefaults) as? String == project.id.rawValue }
            .filter { !$0.isDeleted }
            .sorted { $0.id < $1.id }
        let open = tasks.filter { $0.decoded("completed_at", defaults: ScopeCopy.taskDefaults) == nil }
        let assignable = Set(snapshot.team.me.map { [$0] } ?? [])
        var writes = ScopeCopy.tasks(open, into: nil, assignable: assignable, newID: newID).writes
        for task in tasks {
            writes.append(FieldWrite(.task, task.id, "deleted_at", nowMillis, previous: .null))
        }
        let notes = snapshot.noteRecords
            .filter { $0.decoded("project_id", defaults: ScopeCopy.noteDefaults) as? String == project.id.rawValue }
            .filter { !$0.isDeleted }
            .sorted { $0.id < $1.id }
        for note in notes {
            writes += ScopeCopy.note(note, workspaceID: project.workspaceID, now: now, newID: newID)
            writes.append(FieldWrite(.note, note.id, "deleted_at", nowMillis, previous: .null))
        }
        return writes
    }

    /// Upstream `moveTaskAcrossScopes` through `planProjectChange` with a destination in
    /// another sharing scope.
    private static func moveAcrossScopes(
        _ id: TaskID, to placement: TaskPlacement, in snapshot: StructureSnapshot, now nowMillis: FieldValue,
        newID: () -> String
    ) throws(StructureError) -> [FieldWrite] {
        let byID = Dictionary(snapshot.taskRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let task = byID[id.rawValue], !task.isDeleted else { throw .notFound }
        let origin = (task.decoded("project_id", defaults: ScopeCopy.taskDefaults) as? String).map { ProjectID($0) }
        let destination = placement.projectID
        if let destination { _ = try live(destination, in: snapshot.projects) }
        guard origin != destination, snapshot.team.crossesSharing(from: origin, to: destination) else {
            throw .cannotMoveTask
        }
        guard snapshot.rights(of: origin).canEditTasks, snapshot.rights(of: destination).canEditTasks else {
            throw .notAllowed
        }
        let subtree = [task] + descendants(of: id.rawValue, parents: snapshot.taskParents).compactMap { byID[$0] }
        // Shared projects are never encrypted (upstream docs/e2ee.md v1.15.0): the web app
        // copies the text it decrypted, which this client cannot do, so a task with an
        // encrypted value stays where it is rather than put ciphertext before the members.
        if snapshot.team.membership(of: destination) != nil, subtree.contains(where: \.hasEncryptedValue) {
            throw .cannotMoveTask
        }
        let assignable: Set<UserID> =
            if let membership = snapshot.team.membership(of: destination) {
                Set(membership.members.map(\.id))
            } else {
                Set(snapshot.team.me.map { [$0] } ?? [])
            }
        var rest: [(field: String, value: FieldValue)] = []
        if let section = placement.sectionID { rest.append(("section_id", .string(section.rawValue))) }
        if let workspace = placement.workspace { rest.append(("workspace_id", .optional(workspace.id?.rawValue))) }
        rest.append(("position", .number(Double(milliseconds(nowMillis)))))
        var writes = ScopeCopy.tasks(
            subtree, into: destination, assignable: assignable, overrides: [id.rawValue: rest], newID: newID
        ).writes
        for original in subtree {
            writes.append(FieldWrite(.task, original.id, "deleted_at", nowMillis, previous: .null))
        }
        return writes
    }

    /// The projects of `projects` that `project` is ordered among, itself included when it is
    /// active. As the web app's tree: an archived project is in no list, so it is not a neighbour
    /// to step over, and its sub-projects are at the top level.
    package static func projectSiblings(of project: Project, in projects: [Project]) -> [Project] {
        let active = projects.active
        let known = Set(active.map(\.id))
        func parent(of item: Project) -> ProjectID? { item.parentID.flatMap { known.contains($0) ? $0 : nil } }
        return active.filter { item in
            guard parent(of: item) == parent(of: project) else { return false }
            // A project of another workspace is never a neighbour a move steps over.
            return parent(of: project) != nil || item.workspaceID == project.workspaceID
        }
    }

    /// What archiving `id` archives: the project, then every project below it, without the
    /// ones that are archived already or that the user may not archive.
    public static func projectsToArchive(
        _ id: ProjectID, in projects: [Project], rights: (ProjectID) -> ProjectRights
    ) -> [Project] {
        let byID = Dictionary(projects.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        let parents = byID.compactMapValues { $0.parentID?.rawValue }
        return ([id.rawValue] + descendants(of: id.rawValue, parents: parents))
            .compactMap { byID[$0] }
            .filter { !$0.isArchived && rights($0.id).canArchiveProject }
    }

    /// The IDs below `id` (upstream `descendants` in web/src/lib/tree.ts: children by
    /// parent in ID order, depth first from the end, each once, never `id` itself).
    public static func descendants(of id: String, parents: [String: String]) -> [String] {
        var children: [String: [String]] = [:]
        for child in parents.keys.sorted() {
            if let parent = parents[child] { children[parent, default: []].append(child) }
        }
        var out: [String] = []
        var seen: Set<String> = []
        var stack = [id]
        while let next = stack.popLast() {
            for child in children[next] ?? [] where child != id && !seen.contains(child) {
                seen.insert(child)
                out.append(child)
                stack.append(child)
            }
        }
        return out
    }

    private static func milliseconds(_ value: FieldValue) -> Int64 {
        if case let .milliseconds(milliseconds) = value { return milliseconds }
        return 0
    }

    /// The task copies among `writes`, by original: each task that the writes create,
    /// paired in order with each task they tombstone, when there are as many of both (a
    /// move across scopes, issue #334: copies and tombstones in subtree order). Empty for
    /// any other change, a shared project's deletion with completed tasks included.
    public static func taskCopies(in writes: [FieldWrite]) -> [String: String] {
        var created: [String] = []
        var tombstoned: [String] = []
        for write in writes where write.entity == .task {
            if write.previous == nil {
                if !created.contains(write.id) { created.append(write.id) }
            } else if write.field == "deleted_at", write.previous == .null, write.value != .null {
                tombstoned.append(write.id)
            }
        }
        guard !created.isEmpty, created.count == tombstoned.count else { return [:] }
        return Dictionary(zip(tombstoned, created), uniquingKeysWith: { first, _ in first })
    }

    /// The writes that take back `writes`: each field gets its previous value again, in
    /// reverse order; an entity the change created goes to the trash (`deleted_at` now),
    /// which is how the web app takes back a create.
    public static func inverse(of writes: [FieldWrite], now: Date) -> [FieldWrite] {
        writes.reversed().compactMap { write in
            if let previous = write.previous {
                return FieldWrite(write.entity, write.id, write.field, previous, previous: write.value)
            }
            guard write.field == "deleted_at" else { return nil }
            return FieldWrite(write.entity, write.id, "deleted_at", .date(now), previous: write.value)
        }
    }

    private static func trimmed(_ name: String) throws(StructureError) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyName }
        return name
    }

    /// Refuses giving an item whose name is `stored` (`nil`: a new item) the name `name`
    /// when that changes a protected name (issue #32, ``isProtectedNameChange(from:to:)``).
    private static func protect(_ stored: String?, _ name: String) throws(StructureError) {
        guard isProtectedNameChange(from: stored, to: name) else { return }
        throw EncryptedValue.isEncrypted(stored) ? .protectedName : .reservedName
    }

    /// `true` when writing `written` as a name stored as `stored` (`nil`: none) changes a
    /// protected name (issue #32): the two differ and either is end-to-end encrypted
    /// (``EncryptedValue``). Writing over a ciphertext would replace it with text this
    /// client cannot encrypt (or with another ciphertext it cannot check), and writing one
    /// would give a name every client reads as ciphertext. The stored value written again
    /// changes nothing.
    static func isProtectedNameChange(from stored: String?, to written: String?) -> Bool {
        if let stored, written == stored { return false }
        return EncryptedValue.isEncrypted(stored) || EncryptedValue.isEncrypted(written)
    }

    private static func live(_ id: ProjectID, in projects: [Project]) throws(StructureError) -> Project {
        guard let project = projects.first(where: { $0.id == id }) else { throw .notFound }
        return project
    }

    private static func live(_ id: SectionID, in sections: [ProjectSection]) throws(StructureError) -> ProjectSection {
        guard let section = sections.first(where: { $0.id == id && $0.deletedAt == nil }) else { throw .notFound }
        return section
    }

    private static func live(_ id: LabelID, in labels: [TaskLabel]) throws(StructureError) -> TaskLabel {
        guard let label = labels.first(where: { $0.id == id && $0.deletedAt == nil }) else { throw .notFound }
        return label
    }

    /// A live label of the workspace with the same name, ignoring case (upstream
    /// `labelKey`: trimmed, lower-cased).
    private static func sameName(
        _ name: String, workspaceID: WorkspaceID?, except id: LabelID, in labels: [TaskLabel]
    ) -> TaskLabel? {
        let key = name.lowercased()
        return labels.first { label in
            label.id != id && label.deletedAt == nil && label.workspaceID == workspaceID
                && label.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
        }
    }

    private static func positions(
        _ entity: StructureEntity, _ items: [ManualOrder.Item], moving id: String, _ step: ManualOrder.Step,
        current: [(String, Double)]
    ) throws(StructureError) -> [FieldWrite] {
        guard let plan = ManualOrder.plan(items, moving: id, step) else { throw .cannotMove }
        let before = Dictionary(current, uniquingKeysWith: { first, _ in first })
        return plan.map { change in
            FieldWrite(
                entity, change.id, "position", .number(change.position), previous: before[change.id].map(FieldValue.number))
        }
    }
}

extension FieldWrite {
    /// `true` for a write of a project's, section's or label's `name`: the names of the
    /// structure, which end-to-end encryption protects (issue #32).
    package var isStructureName: Bool {
        field == "name" && (entity == .project || entity == .section || entity == .label)
    }

    /// `true` when this write would change a protected name (issue #32): it writes a
    /// project's, section's or label's name other than `stored`, the name stored now (`nil`:
    /// none), and either is end-to-end encrypted (``EncryptedValue``). The repositories ask it
    /// for every structure write in the write transaction, undo and redo included, and refuse
    /// the whole change with ``StructureError/protectedName``. A value that is not a string is a
    /// change of a stored ciphertext.
    package func changesProtectedName(from stored: String?) -> Bool {
        guard isStructureName else { return false }
        let written: String? =
            switch value {
            case let .string(string): string
            case let .json(data): try? JSONDecoder().decode(String.self, from: data)
            case .null, .bool, .milliseconds, .number, .strings: nil
            }
        return StructurePlanner.isProtectedNameChange(from: stored, to: written)
    }
}
