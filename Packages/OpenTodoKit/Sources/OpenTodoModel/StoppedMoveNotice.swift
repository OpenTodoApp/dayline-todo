import Foundation

/// A move or Undo between shared projects may be incomplete (issue #81).
/// Check both projects and the Trash. An earlier submission may have succeeded.
/// The notice contains no task or project details.
public struct StoppedMoveNotice: Hashable, Sendable, Identifiable {
    /// Another one for every further stop, so dismissing a notice never hides a later one.
    public var id: UUID

    public init(id: UUID) {
        self.id = id
    }
}
