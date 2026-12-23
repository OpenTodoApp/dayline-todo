#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// The place of a task inside its shared project (issue #81): its order, and its section and
/// parent. Each command asks for itself. When a move also renumbers neighbours
/// (``ManualOrder``), every neighbour is a task and a question of its own.
///
/// Nothing here takes a task to another project: that is a copy with its own disclosure
/// (``LiveRepository/performDisclosingMove(_:gate:replaying:rewithdrawing:)``).
extension SharedTextApproval {
    /// Whether `command` gives its task another place, alone or with other changes.
    static func isPlacement(_ command: Command) -> Bool {
        switch command {
        case .move: true
        case let .update(_, _, changes): changes.position != nil
        default: false
        }
    }

    /// Whether `changes` give `task` a new position and change nothing else. The sheet shows
    /// one or the other, so an order mixed with content has no approval.
    static func isReorder(_ changes: TaskChanges, of task: TaskItem) -> Bool {
        guard let position = changes.position, changes == TaskChanges(position: position) else { return false }
        return position.old.isFinite && position.new.isFinite && position.old != position.new
            && !task.isTitleEncrypted
    }

    /// Whether a move from `from` to `to` keeps `task` in the project it is stored in and
    /// writes only its section, its parent and its position.
    static func isMoveWithinProject(from: TaskPlacement, to: TaskPlacement, of task: TaskItem) -> Bool {
        guard let project = task.projectID, to.projectID == project, from != to, from.workspace == nil,
            to.workspace == nil, (from.position == nil) == (to.position == nil), to.position?.isFinite ?? true
        else { return false }
        return !task.isTitleEncrypted
    }

    /// Whether `task` still stands where `command` takes it from. A task that anybody placed
    /// elsewhere since is not moved on from there.
    static func startsFrom(_ task: TaskItem, _ command: Command) -> Bool {
        guard case let .move(_, _, from, _) = command else { return false }
        var stored = task.placement
        if from.position != nil { stored.position = task.position }
        return stored == from
    }

    /// Where `change` leaves its task in `project`, or `nil` when it cannot be placed there:
    /// - the project is deleted, archived or not known here,
    /// - the section is deleted, belongs to another project, or has no name to show, or
    /// - a parent, before or after the change, is not known here as a task of the project
    ///   (``sharedParents(of:in:allowingDeleted:tx:)``), or the task would be under itself. A
    ///   parent the task doesn't have yet must also be live. The old one can be in the Trash:
    ///   the task leaves it, or stays.
    static func placement(
        of change: Change, in project: ProjectID, tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest.Placement? {
        let updated = change.updated
        guard let previous = change.previous, previous.projectID == project, updated.projectID == project,
            try tx.projectDeletedAt(project) == nil, let row = try tx.project(project), !row.isArchived,
            let previousParents = try sharedParents(of: previous, in: project, allowingDeleted: true, tx: tx),
            let parents = try sharedParents(
                of: updated, in: project, allowingDeleted: updated.parentID == previous.parentID, tx: tx)
        else { return nil }
        var section: String?
        if let id = updated.sectionID {
            guard let row = try tx.section(id), row.deletedAt == nil, row.projectID == project, !row.name.isEmpty,
                !EncryptedValue.isEncrypted(row.name)
            else { return nil }
            section = row.name
        }
        return SharedDisclosureRequest.Placement(
            isReorder: change.command.kind == .update, sectionID: updated.sectionID, section: section,
            parents: parents, previousParents: previousParents)
    }
}
#endif
