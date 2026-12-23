import Foundation

/// The one-time notice that Dayline stopped a move between two shared projects before it
/// deleted the originals (issue #81). The task may then be in both projects.
///
/// It says only that this happened: no task, project or number is part of it.
public struct StoppedMoveNotice: Hashable, Sendable, Identifiable {
    /// Another one for every further stop, so dismissing a notice never hides a later one.
    public var id: UUID

    public init(id: UUID) {
        self.id = id
    }
}
