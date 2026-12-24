import Foundation

/// The one-time notice about shared projects after the server was restored from a backup and no
/// longer lists them for the account (issue #81).
///
/// It says only what happened: no project, name or number is part of it. Dismissing it ends the
/// notice, never what happens to a project.
public struct RestoreAccessNotice: Hashable, Sendable, Identifiable {
    /// Another one for every further loss, so dismissing a warning never hides a later one.
    public var id: UUID
    /// Projects the account owned are kept on this device, neither shown nor sent nor deleted:
    /// the restored server does not confirm that they still belong to the account.
    public var hasUnconfirmedOwnership: Bool
    /// Projects of others were removed from this device: the account no longer has access.
    public var hasRemovedProjects: Bool

    public init(id: UUID, hasUnconfirmedOwnership: Bool = false, hasRemovedProjects: Bool = true) {
        self.id = id
        self.hasUnconfirmedOwnership = hasUnconfirmedOwnership
        self.hasRemovedProjects = hasRemovedProjects
    }
}
