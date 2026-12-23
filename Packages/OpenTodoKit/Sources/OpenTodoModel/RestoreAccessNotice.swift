import Foundation

/// The one-time warning that shared projects were removed from this device because the
/// account no longer has access to them after the server was restored from a backup (issue
/// #81).
///
/// It says only that this happened: no project, name or number is part of it.
public struct RestoreAccessNotice: Hashable, Sendable, Identifiable {
    /// Another one for every further loss, so dismissing a warning never hides a later one.
    public var id: UUID

    public init(id: UUID) {
        self.id = id
    }
}
