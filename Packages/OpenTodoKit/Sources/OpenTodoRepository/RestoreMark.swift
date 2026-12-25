import OpenTodoModel
import OpenTodoSync

/// What a server restore had kept aside, and which projects had another owner since one, at one
/// moment (issue #81). A form remembers it with the project its user chose, because the project's ID
/// can be another owner's project by the time the task is written. It holds IDs and hashes only.
public struct RestoreMark: Hashable, Codable, Sendable {
    package var value: RestoreProtection.Mark

    /// Of an unknown time: older than every restore.
    public init() { value = .init() }

    package init(_ value: RestoreProtection.Mark) { self.value = value }

    /// Whether `project` as chosen at `earlier` is kept aside or gone now, also when another project
    /// has its ID. Only the write itself decides (``Repository/create(_:id:chosenAt:isKnown:)``).
    public func keepsAside(_ project: ProjectID, chosenAt earlier: RestoreMark) -> Bool {
        value.keepsAside(project.rawValue, since: earlier.value)
    }

    /// Tells `project` from another one that has its ID since a restore, for a choice outside the app
    /// (a widget set to the project, issue #128). `nil` for almost every project.
    public func namesake(of project: ProjectID) -> String? { value.namesake(of: project.rawValue) }

    /// Whether a server was restored after `earlier`. When the time of `earlier` isn't known, one that took
    /// projects away counts: nothing else tells.
    package func isAfterRestore(since earlier: RestoreMark?) -> Bool {
        guard let earlier, earlier != RestoreMark() else { return value.hasLostProjects }
        return earlier != self
    }

    /// Whether a restore took `project` away and nobody's has the ID yet.
    package func isGone(_ project: ProjectID) -> Bool { value.isGone(project.rawValue) }
}
