import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Why a structure change or an append was not made, as the app shows it.
public enum StructureFailure: Hashable, Sendable, Error {
    /// A name is needed.
    case emptyName
    /// A label with this name exists in the workspace.
    case labelExists(name: String)
    /// The user's role in the shared project does not allow it.
    case notAllowed
    /// The user's role allows it, but this app cannot make it (``StructureError/unsupported``).
    case unsupported
    /// A task cannot move there (issue #334).
    case cannotMoveTask
    /// The item is already at that edge.
    case cannotMove
    /// The project, section, label or task is gone.
    case notFound
    /// The text to add is longer than an append may be.
    case tooLong
    /// The note is end-to-end encrypted, or the name of the project, section or label is
    /// (issue #32): this client can't read it and never writes over it.
    case encrypted
    /// Dayline would read this newly entered name as encrypted on the next launch.
    case reservedName
    /// The change could not be stored on this device.
    case notSaved
    /// The user was asked about a change of a shared project (issue #81), and what it is about
    /// is not what they were asked about any more. Or they began it before a server restore, and
    /// another owner has the project's ID since. Nothing was written.
    case changed
    /// The user was asked about a change of a shared project and said no, or closed the
    /// question. Nothing was written and there is nothing to tell them.
    case declined

    public init(_ error: any Error, labels: [TaskLabel] = []) {
        switch error {
        case let error as StructureError:
            switch error {
            case .notFound, .nothingToUndo: self = .notFound
            case .emptyName: self = .emptyName
            case let .labelExists(id): self = .labelExists(name: labels.first { $0.id == id }?.name ?? "")
            case .cannotMove: self = .cannotMove
            case .notAllowed: self = .notAllowed
            case .unsupported: self = .unsupported
            case .protectedName: self = .encrypted
            case .reservedName: self = .reservedName
            case .cannotMoveTask: self = .cannotMoveTask
            }
        case let error as NoteAppendError:
            switch error {
            case .emptyText: self = .emptyName
            case .tooLong: self = .tooLong
            case .notFound: self = .notFound
            case .encrypted: self = .encrypted
            case .notAllowed: self = .notAllowed
            }
        case let error as SharedDisclosureError:
            switch error {
            case .declined: self = .declined
            case .changed, .inverseUnsupported: self = .changed
            // Task moves report these through WriteFailure. Structure editors never start them.
            case .unreachable, .incompleteMove, .transferPaused: self = .notSaved
            case .unmergedNote: self = .cannotMoveTask
            }
        case is CancellationError:
            self = .declined
        default:
            self = .notSaved
        }
    }
}

/// Creating, editing, deleting and ordering projects, sections and labels (issue #320),
/// with Undo through the window's ``UndoCoordinator``, and the user's rights in shared
/// projects (from ``Repository/team()``) for which actions to offer.
///
/// Every change goes through ``Repository/perform(_:)-(StructureCommand)``: the ops the web
/// app writes, offline too. A change that changes nothing (the same name again) is not
/// performed, so it offers no Undo.
///
/// An end-to-end encrypted name (``EncryptedValue``) is never written over (issue #32): this
/// client can't read it, so a new name would replace a value the user can't see. The app
/// offers no field for it (``canRename(_:)-(Project)``); a rename that reaches this model
/// anyway is refused with ``StructureFailure/encrypted`` and nothing is written. Everything
/// else stays as it is: a new colour, moving, archiving and deleting keep the name as stored,
/// and a readable name is renamed as before.
@Observable
@MainActor
public final class StructureModel {
    /// The user's rights in each shared project; a project not listed is their own.
    public private(set) var rights: [ProjectID: ProjectRights] = [:]
    /// The projects deleted from this window (issue #393). A screen that still shows one
    /// says that it was deleted and where to restore it, instead of guessing that another
    /// device deleted it. A project that came back (Undo, the Trash) is found again, so it
    /// may stay listed here.
    public private(set) var projectsDeletedHere: Set<ProjectID> = []
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let undo: UndoCoordinator
    @ObservationIgnored private let labels: () -> [TaskLabel]
    /// The window's projects: an archived one is not managed here (issue #418).
    public var projects: ProjectsModel?

    public init(repository: any Repository, undo: UndoCoordinator, labels: @escaping () -> [TaskLabel] = { [] }) {
        self.repository = repository
        self.undo = undo
        self.labels = labels
    }

    /// Observes the rights until the calling task is cancelled: the memberships of
    /// ``Repository/team()``, the one source of membership data (issue #334).
    public func run() async {
        for await team in repository.team() {
            let rights = ProjectRights.of(team)
            if rights != self.rights { self.rights = rights }
        }
    }

    /// The user's rights in a project. None in an archived one (issue #418): it is
    /// renamed, given sections or deleted after it was restored (``canRestore(_:)``).
    public func rights(of id: ProjectID) -> ProjectRights {
        if projects?.archivedIDs.contains(id) == true { return .archived }
        return rights[id] ?? .personal
    }

    /// The user's role in a project, archived or not: ``rights(of:)`` without the
    /// read-only state of an archived one.
    private func role(in id: ProjectID) -> ProjectRights { rights[id] ?? .personal }

    /// `true` when the app offers Archive for the project: it is not archived, and it is the
    /// user's own or they are its owner or an admin.
    public func canArchive(_ id: ProjectID) -> Bool { rights(of: id).canArchiveProject }

    /// `true` when the app offers Restore for the project: it is archived, and it is the
    /// user's own or they are its owner or an admin.
    public func canRestore(_ id: ProjectID) -> Bool {
        projects?.archivedIDs.contains(id) == true && role(in: id).canArchiveProject
    }

    /// `true` when archiving the project also archives sub-projects, so the confirmation
    /// says so.
    public func archivesSubprojects(with id: ProjectID) -> Bool {
        StructurePlanner.projectsToArchive(id, in: projects?.projects ?? [], rights: role(in:)).contains { $0.id != id }
    }

    // MARK: What the user begins (issue #81)

    /// The project as this window knows it now. A view takes it when the user begins to enter a name or a
    /// colour of the project, a section of it or a sub-project in it, and passes it on with the change
    /// (`enteredFor`). A menu takes it while it is built, for what it offers and for the confirmation that
    /// it opens (`as`). After a server restore another owner's project can have the ID, and then the change
    /// is refused with ``StructureFailure/changed``. Without one, a change counts as begun now.
    ///
    /// Not ``ProjectsModel/shown(_:)``: that is about the projects this window lists, and a project of
    /// another workspace isn't one of them.
    public func shown(_ id: ProjectID) -> ShownProject {
        // Registers the dependency for observation: a menu is built again when another owner has a project.
        _ = projects?.shown(id)
        // What is entered while nobody has the ID is about the project that had it.
        guard let mark = projects?.mark, !mark.isGone(id) else { return ShownProject(id) }
        return ShownProject(id, listedAt: mark)
    }

    // MARK: Projects

    /// A new project, last among its siblings, in a colour of the web app's palette when
    /// none is chosen.
    /// - Parameter parent: The project `parentID` as the user began (``shown(_:)``).
    @discardableResult
    public func createProject(
        name: String, color: String? = nil, parentID: ProjectID? = nil, id: ProjectID = .generate(),
        enteredFor parent: ShownProject? = nil
    ) async -> StructureFailure? {
        let command = StructureCommand(
            .createProject(
                id, name: name, color: color ?? StructurePalette.randomProjectColor(), parentID: parentID,
                workspaceID: nil))
        return await run(
            command, .project, .added, name: name, enteredFor: parentID.map { parent ?? shown($0) })
    }

    /// A new name and/or colour; nothing when neither changes. The name of a project whose
    /// name is encrypted is not changed: pass its name as it is to change only the colour.
    /// - Parameter shown: The project as the user began (``shown(_:)``).
    @discardableResult
    public func editProject(
        _ project: Project, name: String, color: String?, enteredFor shown: ShownProject? = nil
    ) async -> StructureFailure? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName: String? = trimmed == project.name ? nil : name
        let newColor: String? = color == project.color ? nil : color
        guard newName != nil || newColor != nil else { return nil }
        if newName != nil, !canRename(project) { return .encrypted }
        return await run(
            StructureCommand(.editProject(project.id, name: newName, color: newColor)), .project, .changed,
            name: newName == nil ? project.name : trimmed, enteredFor: shown ?? self.shown(project.id))
    }

    /// - Parameter shown: The project as the user was asked about it (``shown(_:)``).
    @discardableResult
    public func deleteProject(_ project: Project, as shown: ShownProject? = nil) async -> StructureFailure? {
        let failure = await run(
            StructureCommand(.deleteProject(project.id)), .project, .deleted, name: project.name,
            enteredFor: shown ?? self.shown(project.id))
        if failure == nil { projectsDeletedHere.insert(project.id) }
        return failure
    }

    /// - Parameter shown: The project as the menu showed it (``shown(_:)``).
    @discardableResult
    public func moveProject(
        _ project: Project, _ step: ManualOrder.Step, as shown: ShownProject? = nil
    ) async -> StructureFailure? {
        await run(
            StructureCommand(.moveProject(project.id, step)), .project, .moved, name: project.name,
            enteredFor: shown ?? self.shown(project.id))
    }

    /// Archives the project with its sub-projects (issue #418). Undo restores exactly the
    /// projects this archived. Nothing, and no Undo, when it is archived already.
    /// - Parameter shown: The project as the user was asked about it (``shown(_:)``).
    @discardableResult
    public func archiveProject(_ project: Project, as shown: ShownProject? = nil) async -> StructureFailure? {
        if projects?.project(project.id)?.isArchived == true { return nil }
        return await run(
            StructureCommand(.archiveProject(project.id)), .projectArchived(name: project.name),
            enteredFor: shown ?? self.shown(project.id))
    }

    /// Restores one archived project; its sub-projects stay archived. Nothing, and no Undo,
    /// when it is not archived any more (another device restored it).
    /// - Parameter shown: The project as the menu showed it (``shown(_:)``).
    @discardableResult
    public func restoreProject(_ project: Project, as shown: ShownProject? = nil) async -> StructureFailure? {
        if projects?.project(project.id)?.isArchived == false { return nil }
        return await run(
            StructureCommand(.unarchiveProject(project.id)), .projectRestored(name: project.name),
            enteredFor: shown ?? self.shown(project.id))
    }

    // MARK: Sections

    /// - Parameter shown: The project as the user began (``shown(_:)``).
    @discardableResult
    public func createSection(
        in projectID: ProjectID, name: String, id: SectionID = .generate(), enteredFor shown: ShownProject? = nil
    ) async -> StructureFailure? {
        await run(
            StructureCommand(.createSection(id, projectID: projectID, name: name)), .section, .added, name: name,
            enteredFor: shown ?? self.shown(projectID))
    }

    /// A new name; nothing when it is the same. Refused when the section's name is encrypted,
    /// as this window has it or as it is stored now.
    /// - Parameter shown: The section's project as the user began (``shown(_:)``).
    @discardableResult
    public func renameSection(
        _ section: ProjectSection, to name: String, enteredFor shown: ShownProject? = nil
    ) async -> StructureFailure? {
        let shown = shown ?? self.shown(section.projectID)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != section.name else { return nil }
        guard canRename(section), await !isStoredNameEncrypted(of: section) else { return .encrypted }
        return await run(
            StructureCommand(.renameSection(section.id, name: name)), .section, .changed, name: trimmed,
            enteredFor: shown)
    }

    /// - Parameter shown: The section's project as the user was asked (``shown(_:)``).
    @discardableResult
    public func deleteSection(_ section: ProjectSection, as shown: ShownProject? = nil) async -> StructureFailure? {
        await run(
            StructureCommand(.deleteSection(section.id)), .section, .deleted, name: section.name,
            enteredFor: shown ?? self.shown(section.projectID))
    }

    /// - Parameter shown: The section's project as the menu showed it (``shown(_:)``).
    @discardableResult
    public func moveSection(
        _ section: ProjectSection, _ step: ManualOrder.Step, as shown: ShownProject? = nil
    ) async -> StructureFailure? {
        await run(
            StructureCommand(.moveSection(section.id, step)), .section, .moved, name: section.name,
            enteredFor: shown ?? self.shown(section.projectID))
    }

    // MARK: Labels

    @discardableResult
    public func createLabel(name: String, color: String? = nil, id: LabelID = .generate()) async -> StructureFailure? {
        await run(
            StructureCommand(.createLabel(id, name: name, color: color, workspaceID: nil)), .label, .added, name: name)
    }

    /// A new name and/or colour; nothing when neither changes. The name of a label whose name
    /// is encrypted is not changed: pass its name as it is to change only the colour.
    @discardableResult
    public func editLabel(_ label: TaskLabel, name: String, color: String?) async -> StructureFailure? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName: String? = trimmed == label.name ? nil : name
        let newColor: String? = color == label.color ? nil : color
        guard newName != nil || newColor != nil else { return nil }
        if newName != nil, !canRename(label) { return .encrypted }
        return await run(
            StructureCommand(.editLabel(label.id, name: newName, color: newColor)), .label, .changed,
            name: newName == nil ? label.name : trimmed)
    }

    @discardableResult
    public func deleteLabel(_ label: TaskLabel) async -> StructureFailure? {
        await run(StructureCommand(.deleteLabel(label.id)), .label, .deleted, name: label.name)
    }

    @discardableResult
    public func moveLabel(_ label: TaskLabel, _ step: ManualOrder.Step) async -> StructureFailure? {
        await run(StructureCommand(.moveLabel(label.id, step)), .label, .moved, name: label.name)
    }

    // MARK: Refused changes (issue #26)

    /// `true` when the user may enter a change the server refused again: by their current
    /// role in the item's project (``RefusedStructureChange/canCorrect(with:)``), and not a
    /// name over one that is end-to-end encrypted (``protectsName(_:)``, issue #32).
    public func canCorrect(_ change: RefusedStructureChange) -> Bool {
        guard !protectsName(change) else { return false }
        return change.canCorrect(with: change.projectID.map { rights(of: $0) } ?? .personal)
    }

    /// `true` when a refused name can't be entered again here: the item's name (as the
    /// change names it, or as this window has it now) or the name entered is end-to-end
    /// encrypted. A refused colour alone can still be entered again.
    public func protectsName(_ change: RefusedStructureChange) -> Bool {
        guard change.name != nil else { return false }
        if EncryptedValue.isEncrypted(change.currentName) || EncryptedValue.isEncrypted(change.name) { return true }
        return switch change.kind {
        case .project: EncryptedValue.isEncrypted(projects?.project(ProjectID(change.entityID))?.name)
        case .label: EncryptedValue.isEncrypted(labels().first { $0.id == LabelID(change.entityID) }?.name)
        case .section: false
        }
    }

    /// Enters a refused change again, with `name` in place of the refused name (the colour
    /// as it was chosen): a new change with Undo, planned against the user's current role
    /// like any other, so it is refused here when the role no longer allows it. Once it is
    /// queued, the refused one is discarded.
    /// - Parameter shown: The project of the change as the user began (``shown(_:)``).
    /// - Returns: `nil` when it was queued, else why not; the refused change then stays.
    @discardableResult
    public func correct(
        _ change: RefusedStructureChange, name: String, enteredFor shown: ShownProject? = nil
    ) async -> StructureFailure? {
        // A label is in no project.
        let project = change.projectID.map { shown ?? self.shown($0) }
        if protectsName(change) { return .encrypted }
        if change.kind == .section, change.name != nil, let projectID = change.projectID,
            await isStoredNameEncrypted(of: SectionID(change.entityID), in: projectID)
        {
            return .encrypted
        }
        guard canCorrect(change) else { return .notAllowed }
        let newName: String? = change.name == nil ? nil : name
        let command: StructureCommand
        let kind: StructureUndo.Kind
        switch change.kind {
        case .project:
            command = StructureCommand(.editProject(ProjectID(change.entityID), name: newName, color: change.color))
            kind = .project
        case .section:
            command = StructureCommand(.renameSection(SectionID(change.entityID), name: name))
            kind = .section
        case .label:
            command = StructureCommand(.editLabel(LabelID(change.entityID), name: newName, color: change.color))
            kind = .label
        }
        let failure = await run(command, kind, .changed, name: newName ?? change.currentName, enteredFor: project)
        if failure == nil { await repository.dismissRefusedStructureChange(change.id) }
        return failure
    }

    // MARK: Encrypted names (issue #32)

    /// `true` when the project's name can be changed here: it is not end-to-end encrypted,
    /// as `project` has it or as this window has it now. Its colour can be changed either way.
    public func canRename(_ project: Project) -> Bool {
        !EncryptedValue.isEncrypted(project.name)
            && !EncryptedValue.isEncrypted(projects?.project(project.id)?.name)
    }

    /// `true` when the section's name can be changed here: it is not end-to-end encrypted.
    public func canRename(_ section: ProjectSection) -> Bool {
        !EncryptedValue.isEncrypted(section.name)
    }

    /// `true` when the label's name can be changed here: it is not end-to-end encrypted, as
    /// `label` has it or as this window has it now. Its colour can be changed either way.
    public func canRename(_ label: TaskLabel) -> Bool {
        !EncryptedValue.isEncrypted(label.name)
            && !EncryptedValue.isEncrypted(labels().first { $0.id == label.id }?.name)
    }

    /// The section's name as it is stored now is encrypted (another device may have
    /// encrypted it since this window read it).
    private func isStoredNameEncrypted(of section: ProjectSection) async -> Bool {
        await isStoredNameEncrypted(of: section.id, in: section.projectID)
    }

    private func isStoredNameEncrypted(of id: SectionID, in projectID: ProjectID) async -> Bool {
        let stored = try? await repository.currentSections(projectID).first { $0.id == id }
        return EncryptedValue.isEncrypted(stored?.name)
    }

    private func run(
        _ command: StructureCommand, _ kind: StructureUndo.Kind, _ change: StructureUndo.Change, name: String,
        enteredFor project: ShownProject? = nil
    ) async -> StructureFailure? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return await run(command, .structure(StructureUndo(kind, change, name: name)), enteredFor: project)
    }

    private func run(
        _ command: StructureCommand, _ action: UndoAction, enteredFor project: ShownProject? = nil
    ) async -> StructureFailure? {
        guard let error = await undo.perform(command, enteredFor: project, action: action) else { return nil }
        return StructureFailure(error, labels: labels())
    }
}

/// The name of a new section as it is typed, with its project as it was when the user began (issue #81):
/// the field of the Sections editor stays on screen through a server restore.
public struct NewSectionInput: Hashable, Sendable {
    public private(set) var name = ""
    /// ``StructureModel/shown(_:)`` from the first letter on; `nil` while the field is empty.
    public private(set) var project: ShownProject?

    public init() {}

    /// The field has `name` now, and the window has the project as `shown`. Clearing the field ends the
    /// input: what is typed then is a new one.
    public mutating func enter(_ name: String, for shown: ShownProject) {
        self.name = name
        project = name.isEmpty ? nil : project ?? shown
    }
}

/// The text added to one task's note that no device holding its document has folded in
/// yet, and "Add to note" (issue #321).
@Observable
@MainActor
public final class NoteAppendsModel {
    public let taskID: TaskID
    /// The pending appends, oldest first.
    public private(set) var appends: [NoteAppend] = []
    /// The task whose note the user adds to (issue #81).
    @ObservationIgnored private var opened: OpenedTask?
    @ObservationIgnored private let repository: any Repository

    public init(taskID: TaskID, repository: any Repository) {
        self.taskID = taskID
        self.repository = repository
    }

    /// The user is about to type: ``add(_:appendID:)`` then adds to the note of the task that has the
    /// ID now, and not to another one's that has it after a server restore.
    public func open() async {
        opened = try? await repository.openedTask(taskID)
    }

    /// Observes the appends until the calling task is cancelled.
    public func run() async {
        if opened == nil { await open() }
        for await appends in repository.noteAppends(of: taskID) {
            self.appends = appends
        }
    }

    /// Adds `text` at the end of the note (``Repository/appendToNote(on:text:appendID:)``).
    /// - Returns: `nil` when it was queued, else why not.
    @discardableResult
    public func add(_ text: String, appendID: String = NoteAppend.generateID()) async -> StructureFailure? {
        do {
            let opened = if let opened { opened } else { try await repository.openedTask(taskID) }
            try await repository.appendToNote(on: opened, text: text, appendID: appendID)
            return nil
        } catch {
            return StructureFailure(error)
        }
    }
}

/// One project's sections (not deleted) in list order, for the Sections editor (issue
/// #320).
@Observable
@MainActor
public final class ProjectSectionListModel {
    public let projectID: ProjectID
    public private(set) var sections: [ProjectSection] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    @ObservationIgnored private let repository: any Repository

    public init(projectID: ProjectID, repository: any Repository) {
        self.projectID = projectID
        self.repository = repository
    }

    /// Observes the sections until the calling task is cancelled.
    public func run() async {
        for await sections in repository.sections(projectID) {
            self.sections = sections
            hasLoaded = true
        }
    }
}

extension TaskLists {
    /// The sections of one project, for the Sections editor (issue #320).
    public func sectionListModel(_ id: ProjectID) -> ProjectSectionListModel {
        ProjectSectionListModel(projectID: id, repository: repository)
    }
}

extension ManualOrder.Step {
    /// The step for a drag and drop in a list that shows every item (`onMove`): the item
    /// at `source` dropped before the item at `destination`.
    public static func dropped(from source: Int, to destination: Int) -> ManualOrder.Step {
        .index(destination > source ? destination - 1 : destination)
    }

    /// The step for a drag and drop in a list that shows some of the items (one
    /// workspace's labels or projects): next to the shown neighbour, as the web app places
    /// a drop (`{before: id}`, `{after: id}`). `nil` when the item stays where it is.
    public static func dropped(_ ids: [String], from source: Int, to destination: Int) -> ManualOrder.Step? {
        guard ids.indices.contains(source), destination != source, destination != source + 1 else { return nil }
        if destination < ids.count { return .before(ids[destination]) }
        guard let last = ids.last else { return nil }
        return .after(last)
    }
}
