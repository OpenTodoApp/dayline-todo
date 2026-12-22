import Observation
import OpenTodoCredentials
import OpenTodoModel

/// The workspaces of the signed-in accounts as each one's last snapshot listed them, with
/// their Inbox and Today counts (issue #56). It lets the switcher list the accounts that
/// are not open.
///
/// - In memory only, one per `AppAccounts`. Holds workspaces and counts, never tasks or
///   projects.
/// - Only an enrolled, active account known to be unencrypted
///   (``SignedInAccount/encryptionEnabled`` is `false`) has rows.
/// - Snapshots are kept per account. Two servers may use the same workspace ID.
///
/// A row can be out of date: check the workspace again after opening its account.
@MainActor
@Observable
public final class ServerWorkspaceDirectory {
    /// A workspace as the switcher shows it. Its ID is unique within one account only.
    public struct Row: Identifiable, Hashable, Sendable {
        public let workspace: Workspace
        public let counts: WorkspaceCounts

        public var id: WorkspaceID { workspace.id }
    }

    /// Who a stored account is. The local ID alone does not say so: its server or user can
    /// change underneath it.
    private struct Identity: Hashable {
        let id: AccountID
        let server: ServerAddress
        let userID: String?

        init(_ account: StoredAccount) {
            id = account.id
            server = account.account.server
            userID = account.account.userID.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// The accounts of the last ``reconcile(accounts:)`` that may have rows.
    private var eligible: Set<Identity> = []
    private var snapshots: [Identity: [Row]] = [:]

    public init() {}

    /// Takes over the account list, and forgets every account that is gone, may not have
    /// rows any more, or is now another server or user under the same local ID.
    ///
    /// - Parameter accounts: Every enrolled account. Until the first call none has rows.
    public func reconcile(accounts: [StoredAccount]) {
        // A local ID listed twice does not say which account it is.
        let byID = Dictionary(grouping: accounts, by: \.id)
        let next = Set(accounts.filter { byID[$0.id]?.count == 1 && Self.isEligible($0) }.map(Identity.init))
        if next != eligible { eligible = next }
        let kept = snapshots.filter { next.contains($0.key) }
        if kept.count != snapshots.count { snapshots = kept }
    }

    /// Replaces the account's rows; a workspace missing from the snapshot is gone. Other
    /// accounts are not touched.
    ///
    /// Ignored for an account that is not eligible, or no longer the enrolled one, and for a
    /// snapshot with a malformed or repeated workspace ID: the last good rows stay then. An
    /// encrypted name shows encryption before the stored account says so, and removes them.
    ///
    /// - Parameters:
    ///   - account: The account the snapshot was read from, as it was then.
    ///   - workspaces: All its workspaces in switcher order, which is kept. Not a partial or
    ///     not yet loaded list.
    ///   - counts: The counts by workspace. A missing one is zero, so pass an account's only
    ///     workspace too: ``WorkspaceCounts/counting(inbox:today:in:)`` leaves it out.
    public func update(account: StoredAccount, workspaces: [Workspace], counts: [WorkspaceID: WorkspaceCounts]) {
        let identity = Identity(account)
        guard Self.isEligible(account), eligible.contains(identity) else { return }
        guard !workspaces.contains(where: { EncryptedValue.isEncrypted($0.name) }) else {
            snapshots[identity] = nil
            return
        }
        guard workspaces.allSatisfy(\.id.isWellFormed), Set(workspaces.map(\.id)).count == workspaces.count else {
            return
        }
        let rows = workspaces.map { Row(workspace: $0, counts: counts[$0.id] ?? WorkspaceCounts()) }
        if snapshots[identity] != rows { snapshots[identity] = rows }
    }

    /// The account's workspaces in switcher order. Empty before its first snapshot and for
    /// an account that may not have rows.
    public func rows(for account: StoredAccount) -> [Row] {
        guard Self.isEligible(account) else { return [] }
        return snapshots[Identity(account)] ?? []
    }

    private static func isEligible(_ account: StoredAccount) -> Bool {
        account.status == .active && account.account.encryptionEnabled == false
    }
}
