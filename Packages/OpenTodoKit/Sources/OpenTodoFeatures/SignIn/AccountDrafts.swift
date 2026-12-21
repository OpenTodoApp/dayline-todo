import Foundation
import Observation

/// The drafts of one open account: the Quick Add draft, the Mac's Quick Entry draft and the
/// unsaved task edits (titles, notes, subtasks and comments). ``AccountSession`` opens them
/// with the account's repository and closes them with it.
///
/// Where they are kept follows ``AccountContentExposure`` (issue #81):
///
/// - **Allowed** (every ordinary session): files in the account's ``AccountDataFolder``, as
///   before, so typed text survives the app being ended.
/// - **Restricted** (a Debug session that opts in to encrypted sessions): memory only, for
///   the lifetime of this account's session. Nothing is read from or written to the account's
///   folder, so text typed into an encrypted account never lands on disk in the clear, and a
///   plaintext draft an earlier, ordinary launch left there is neither shown nor overwritten.
///   That file is not deleted either (no destructive migration): it stays for the ordinary
///   session it belongs to, and sign-out still deletes it with the folder.
@MainActor
struct AccountDrafts {
    let quickAdd: AccountQuickAddDraftStore
    let quickEntry: AccountQuickAddDraftStore
    let taskEdits: TaskEditDraftStore

    /// Opens the drafts of the account whose data is in `folder` (`nil`: memory only).
    static func open(in folder: AccountDataFolder?, exposure: AccountContentExposure) -> AccountDrafts {
        switch exposure {
        case .allowed:
            return AccountDrafts(
                quickAdd: AccountQuickAddDraftStore(
                    folder.map { FileQuickAddDraftStore(url: $0.quickAddDraft) } ?? InMemoryQuickAddDraftStore()),
                quickEntry: AccountQuickAddDraftStore(
                    folder.map { FileQuickAddDraftStore(url: $0.quickEntryDraft) } ?? InMemoryQuickAddDraftStore()),
                taskEdits: TaskEditDraftStore(file: folder?.taskEditDrafts))
        case .restricted:
            return AccountDrafts(
                quickAdd: AccountQuickAddDraftStore(SessionQuickAddDraftStore()),
                quickEntry: AccountQuickAddDraftStore(SessionQuickAddDraftStore()),
                taskEdits: .sessionOnly())
        }
    }
}

/// Make the lifetime visible as soon as the user has unsaved text. There is
/// no file to retry and no older draft to discard.
@MainActor
@Observable
private final class SessionQuickAddDraftStore: QuickAddDraftStore {
    private var draft: QuickAddDraft?
    var problem: QuickAddDraftProblem? { draft == nil ? nil : .sessionOnly }

    func load() -> QuickAddDraft? { draft }
    func save(_ draft: QuickAddDraft?) { self.draft = draft }
}
