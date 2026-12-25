import Foundation
import OpenTodoModel
import OpenTodoRepository

/// A note that changed under the user's edit (issue #27): another device saved a
/// revision of the same text, or the user undid an earlier save while typing on. Both
/// versions, kept until the user chooses (``TaskDetailModel/noteConflict``); neither
/// replaces the other on its own.
public struct NoteDraftConflict: Hashable, Sendable {
    /// What the user typed and has not saved.
    public var draft: String
    /// The note as it is stored now, such as the other device's revision. Empty when
    /// the note was removed.
    public var storedNotes: String
}

/// What the user chooses for a ``NoteDraftConflict``
/// (``TaskDetailModel/resolveNoteConflict(_:keeping:)``).
public enum NoteDraftVersion: Hashable, Sendable {
    /// The user's draft: saved in place of the stored version, as one undoable change.
    case draft
    /// The stored version: the draft is dropped and the note stays as it is.
    case stored
}

/// What a task detail keeps of a note draft that it must not save on its own (issue #27),
/// so that leaving the detail neither saves nor loses it (``NoteDraftShelf``).
public struct HeldNoteDraft: Hashable, Sendable {
    /// The draft of a ``NoteDraftConflict`` the user has not settled; `nil` without one.
    public var draft: String?
    /// The stored note that ``draft`` was an edit of.
    public var base: String
    /// Text typed into a note that then became read-only
    /// (``TaskDetailModel/unsavedNoteDraft``): it can be copied, not saved.
    public var unsaved: String?
    /// ``TaskEditDraft/withheldKeys`` of the same text, empty for none.
    var withheldKeys: Set<String> = []
}

/// The note drafts that outlive a task detail (issue #27): a draft the detail could not
/// save, because the note changed elsewhere or became read-only, waits here for the next
/// detail of the same task instead of being written over the other version or dropped.
///
/// One per ``TaskLists``, so per window and repository: an account switch rebuilds the
/// lists and nothing crosses to another account. A draft is kept under its task's ID and
/// given back only to a detail that found that task again, so it never shows on another
/// task and not after the task is gone or out of the user's reach. In memory only: what
/// must survive the app ending is in the account's ``TaskEditDraftStore``.
@MainActor
public final class NoteDraftShelf {
    private var drafts: [TaskID: HeldNoteDraft] = [:]

    private let repository: (any Repository)?
    private let editDrafts: TaskEditDraftStore?
    private var observations: [TaskID: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - repository: Where the tasks of the drafts are watched; a draft goes with its task.
    ///   - editDrafts: The same text on the device, which goes with the task too.
    public init(repository: (any Repository)? = nil, editDrafts: TaskEditDraftStore? = nil) {
        self.repository = repository
        self.editDrafts = editDrafts
    }

    deinit {
        for observation in observations.values { observation.cancel() }
    }

    /// What is kept for `taskID`, `nil` for nothing.
    public func draft(of taskID: TaskID) -> HeldNoteDraft? { drafts[taskID] }

    /// Keeps `draft` for `taskID`, or nothing any more (`nil`).
    func hold(_ draft: HeldNoteDraft?, for taskID: TaskID) {
        drafts[taskID] = draft
        guard draft != nil else {
            observations.removeValue(forKey: taskID)?.cancel()
            return
        }
        // The detail stops observing when dismissed. Watch only tasks with a draft
        // so a purge while the window shows another task also removes sensitive text.
        guard let repository, observations[taskID] == nil else { return }
        observations[taskID] = Task { [weak self] in
            for await task in repository.task(taskID) where task == nil {
                let copy = await repository.replacement(of: taskID).flatMap { $0 == taskID ? nil : $0 }
                let reading = await repository.readWithheldKeys(of: copy ?? taskID, isGone: copy == nil)
                guard !Task.isCancelled, let self else { return }
                if reading == .outdated { continue }
                if let copy {
                    var held = drafts[taskID]
                    held?.withheldKeys = reading.keys ?? []
                    if drafts[copy] == nil { hold(held, for: copy) }
                    editDrafts?.move(taskID, to: copy, withheldKeys: reading.keys)
                } else {
                    // The text on the device stays if the project is only kept aside (issue #81).
                    editDrafts?.settle(taskID, withheldKeys: reading.keys, isGone: true)
                }
                hold(nil, for: taskID)
                return
            }
        }
    }
}
