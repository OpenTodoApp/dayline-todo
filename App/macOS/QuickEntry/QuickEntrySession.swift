#if os(macOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

/// Quick Entry on one open repository: its Quick Add model, the projects it offers, its
/// draft and the undo steps of what it saved. ``QuickEntryController`` ends it with
/// ``invalidate()`` as soon as the app sets another repository (sign-in, sign-out, another
/// account), so nothing of one account is shown, saved or undone in the next, and as soon as
/// an encrypted account is not unlocked any more (issue #81).
@MainActor
final class QuickEntrySession {
    /// Whose Quick Entry this is: the owner and the very repository it was made for.
    let target: IntentTarget
    /// What the form reads besides its model: the When picker's week start and free days.
    var repository: any Repository { target.repository }
    let model: QuickAddModel
    /// The undo and redo steps windows registered for this session's saves. They leave the
    /// windows' undo stacks when the session ends.
    let undoScope = RepositoryUndoScope()

    /// The account's draft store, closed with the session.
    private let store: AccountQuickAddDraftStore
    private let undoHandoff: QuickAddUndoHandoff
    /// Follows the projects and the team (which projects the user may only view).
    private let observation: Task<Void, Never>

    init(target: IntentTarget, draftStore: any QuickAddDraftStore, undoHandoff: QuickAddUndoHandoff) {
        let repository = target.repository
        let store = AccountQuickAddDraftStore(draftStore)
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        let model = QuickAddModel(
            repository: repository, projects: projects, store: store,
            parsing: QuickAddRecognition.parser(for: repository),
            recognitionEnabled: { QuickAddRecognitionPreference.isEnabled() })
        // Issue #334: the panel offers no project the user may only view, as a window's
        // Quick Add (``QuickAddModel/projectOptions``).
        let team = TeamModel(repository: repository)
        // Nor an archived one (issue #418).
        team.projects = projects
        model.team = team
        undoHandoff.collectSaves(of: model)
        self.target = target
        self.store = store
        self.undoHandoff = undoHandoff
        self.model = model
        observation = Task {
            await withDiscardingTaskGroup { group in
                group.addTask { await projects.run() }
                group.addTask { await team.run() }
            }
        }
    }

    /// Whether the task of `model` goes into a shared project. An encrypted account sends such
    /// a task unencrypted, and only after the user confirmed it in one of Dayline's windows
    /// (`SharedDisclosurePrompt`, issue #81): until then the save waits, and without a window
    /// it is refused.
    static func sharesTask(of model: QuickAddModel) -> Bool {
        guard let project = model.projectID, let team = model.team?.team else { return false }
        return team.sharesTasks(of: project, in: model.projects.rows.map(\.project))
    }

    /// Hands the draft to the account's store, now: an ordinary account's file, or the memory
    /// of an encrypted account's session.
    func flushDraft() {
        store.flush()
    }

    /// Ends the session. The draft stays in its own account's store. A save that has not
    /// reached the repository yet finds a blank title and is refused; one that has is
    /// finished there, but is no longer offered for undo.
    func invalidate() {
        guard undoScope.isActive else { return }
        // Closed before the title is cleared, so clearing it never reaches the stored draft.
        store.flush()
        store.close()
        undoScope.invalidate()
        undoHandoff.discardPending()
        model.invalidate()
        observation.cancel()
        // `discard()` does nothing while a save runs; the blank title stops that one too.
        model.title = ""
        model.discard()
    }
}
#endif
