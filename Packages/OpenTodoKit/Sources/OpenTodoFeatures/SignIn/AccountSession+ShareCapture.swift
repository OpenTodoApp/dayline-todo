import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

// What the share sheet may offer and the app may take in for every enrolled account (issue #60),
// decided by the session: which accounts there are, which one is open and whether that is
// changing. ``ShareCapture`` does the work. Nothing here selects, opens or syncs an account.

/// An account that is not open, whose database may be read and get a share.
struct ClosedShareAccount: Sendable {
    let account: StoredAccount
    let folder: AccountDataFolder
    /// The account's verified ID on its server; the database has to record the same.
    let user: String
}

/// What the share sheet is to be offered now.
enum ShareChoicesUpdate: Hashable, Sendable {
    /// It cannot be told, or an account is just opening or closing: what is published stays. Only
    /// an encrypted account's destinations go meanwhile
    /// (``AccountSession/withholdEncryptedAccounts(in:)``).
    case unchanged
    /// There is no choice between accounts: the share sheet saves to the open one, as with a
    /// single account.
    case withdrawn
    case offered(ShareChoices)
}

extension AccountSession {
    /// Which accounts there are and which one is open, if any, is settled. While it is not,
    /// nothing is published and nothing is stored for an account that is not open: it may be
    /// opening. An open account whose database can't be opened is not settled either.
    private var isSettledForShares: Bool {
        integrationAccounts != nil && !isWaitingForAccountStore && !isChangingServer && !isInTransition
            && !isOpeningDatabase && (account == nil) == (repository == nil)
    }

    /// `stored` as an account that is not open but may be written to; `nil` for the open one, one
    /// that has to sign in again, one that is encrypted or not known to be unencrypted, and while
    /// the open account changes.
    func closedShareAccount(_ stored: StoredAccount) -> ClosedShareAccount? {
        guard isSettledForShares, enrolledAccounts.contains(stored),
            stored.status == .active, stored.account.encryptionEnabled == false,
            let user = stored.account.userID, !user.isEmpty, let folder = closedDataFolder(of: stored.id)
        else { return nil }
        return ClosedShareAccount(account: stored, folder: folder, user: user)
    }

    /// The accounts whose lists the widgets must not get, by the IDs the shared folder uses:
    /// known to be encrypted, or reported as such since their last sign-in
    /// (``StoredAccount/isWithheldFromExtensions``). A reported one stays open as an ordinary
    /// account, so ``contentExposure`` does not say it: its drafts, its outbox and the saves that
    /// wait for it go on as they are until that sign-in.
    public var accountsWithheldFromExtensions: Set<String> {
        Set(enrolledAccounts.filter(\.isWithheldFromExtensions).map(\.id.rawValue))
    }

    /// Takes the Today list of every account that is known to be encrypted, or was reported as
    /// such (``StoredAccount/encryptionReported``), out of the shared folder, and its destinations
    /// out of the share sheet, with their names. Without a choice of destinations the share sheet
    /// saves to the account of that list. It needs no repository and no settled session, because
    /// that account's database may hang while it opens, or never open.
    /// A share sheet that is open already finds its destination gone at Save. The other accounts'
    /// list and destinations stay, and so does everything that waits in the queue.
    ///
    /// A reported account stays out until its server explicitly said to a later sign-in, or after it,
    /// that it is not encrypted (``confirmedUnencrypted``, ``SharedContainer/readmit(_:)``). Both are
    /// tried again with every call. ``takeWidgetReload()`` then says whether a list went.
    ///
    /// The folder can still have an account on record whose report the account list has lost: 1.0 drops
    /// it and writes the account's titles again (issue #61). They go here too, before any server
    /// answers (``SharedContainer/withholdRecorded(_:)``).
    func withholdEncryptedAccounts(in container: SharedContainer) {
        for stored in enrolledAccounts {
            let id = stored.id.rawValue
            if stored.isWithheldFromExtensions {
                let isReported = stored.encryptionReported == true
                if (try? container.withhold(id, untilSignIn: isReported)) == true { needsWidgetReload = true }
            } else if stored.account.encryptionEnabled == false, confirmedUnencrypted.contains(stored.id) {
                _ = try? container.readmit(id)
            } else if (try? container.withholdRecorded(id)) == true {
                needsWidgetReload = true
            }
        }
    }

    /// Whether a list left the shared folder (``withholdEncryptedAccounts(in:)``) and nobody asked
    /// the widgets to read it again yet: `true` once for each time. Whoever takes it asks them.
    public func takeWidgetReload() -> Bool {
        defer { needsWidgetReload = false }
        return needsWidgetReload
    }

    /// The Inboxes of every unencrypted account, and the user's default among them.
    ///
    /// An encrypted account, or one that was reported as such, is left out and never named. While
    /// an encrypted one is open, the share sheet offers it without a name
    /// (``ShareOption/sealed(_:)``). Any other account that cannot be offered now makes the list
    /// incomplete: then no destination is taken for the only one. A default that is lost or can't
    /// be read does the same.
    ///
    /// A single account that is open is only offered with a default, or a lost one: its share must
    /// not go to another workspace, or to this account instead of the one that is gone. While no
    /// account is open, the others are still offered.
    func shareChoices(
        default preference: IntentCaptureDefault, name: @MainActor (StoredAccount) -> String
    ) async -> ShareChoicesUpdate {
        guard integrationAccounts != nil, !isWaitingForAccountStore else { return .unchanged }
        let enrolled = enrolledAccounts
        if enrolled.isEmpty || (enrolled.count == 1 && preference == .ask && account != nil) { return .withdrawn }
        guard isSettledForShares else { return .unchanged }
        let (open, repository) = (account?.id, repository)
        var choices: [ShareChoice] = []
        var isPartial = preference.isMissing
        for stored in enrolled where !stored.isWithheldFromExtensions {
            var server: CombinedServer?
            if stored.id == open {
                if contentExposure == .allowed, let repository {
                    server = await CombinedServer.inboxes(of: repository, account: stored.id)
                }
            } else if let closed = closedShareAccount(stored) {
                server = await CombinedServer.inboxes(of: closed)
            }
            // Another account may be open by now, or this one encrypted.
            guard isSettledForShares, account?.id == open, enrolledAccounts == enrolled,
                self.repository as AnyObject? === repository as AnyObject?
            else { return .unchanged }
            guard let server, !server.isUnavailable else {
                isPartial = true
                continue
            }
            let accountName = name(stored)
            choices += server.sources.map { source in
                ShareChoice(
                    target: ShareTarget(accountID: stored.id.rawValue, workspaceID: source.id.value),
                    accountName: accountName, workspaceName: source.workspace?.name,
                    isUntouchedPersonal: source.workspace?.usesTranslatedDefaultName ?? false)
            }
        }
        var preferred: ShareTarget?
        if case let .inbox(source) = preference, case let .account(id) = source.owner {
            preferred = ShareTarget(accountID: id.rawValue, workspaceID: source.value)
        }
        let offered = ShareChoices(choices: choices, preferred: preferred, mustChoose: isPartial)
        // Only encrypted accounts: nothing to say about them, and nothing to choose.
        return offered.choices.isEmpty && !offered.mustChoose ? .withdrawn : .offered(offered)
    }
}

extension CombinedServer {
    /// The Inboxes of the open account, one for each workspace.
    static func inboxes(of repository: any Repository, account: AccountID) async -> CombinedServer? {
        guard let workspaces = await currentValue(of: repository.workspaces()) else { return nil }
        let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: nil)
        return CombinedServer(
            owner: .account(account), groups: WorkspaceGroup.split([], scope: scope, parents: [:]), live: true)
    }

    /// The Inboxes of an account that is not open, from its last synced copy. The read-only read
    /// of the combined lists, with their checks of the file; `nil` when it fails or the account
    /// never synced, as its workspaces are not known then.
    static func inboxes(of closed: ClosedShareAccount) async -> CombinedServer? {
        // A blank search has no rows: only the account and its workspaces are read.
        let read = try? await cached(
            .search(""), at: closed.folder.database, owner: .account(closed.account.id), user: closed.user)
        guard let server = read?.server, server.lastSyncedAt != nil else { return nil }
        return server
    }
}
