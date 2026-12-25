import OpenTodoModel
import OpenTodoRepository

/// A project as a window shows it for a task to go to: in a menu, in a sheet or under a drag. The user's
/// choice is about this one, however long the menu was open or the row was highlighted. After a server
/// restore another owner's project can have its ID, and look the same (issue #81).
///
/// Take it from the row that is shown (``ProjectRow/shown``) or, for a view that shows the project in
/// another way, from ``ProjectsModel/shown(_:)`` while the view is built, not when the user acts.
public struct ShownProject: Hashable, Sendable {
    public let id: ProjectID
    /// What the window knew of a restore when it began to list this project.
    let listedAt: RestoreMark

    /// - Parameter listedAt: Without one the project counts as listed before every restore.
    public init(_ id: ProjectID, listedAt: RestoreMark = RestoreMark()) {
        self.id = id
        self.listedAt = listedAt
    }

    /// Whether the ID stands for another project at `mark`.
    func isReplaced(at mark: RestoreMark) -> Bool { mark.keepsAside(id, chosenAt: listedAt) }

    /// The ID is enough: a list has it once.
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
