import OpenTodoModel

/// The projects together with what a server restore had kept aside when they were read (issue #81). Two
/// projects of different owners can have the same ID and the same visible values, so a window that
/// lists projects can tell only from ``mark`` that one took the place of another.
public struct ListedProjects: Equatable, Sendable {
    /// As ``Repository/projects()`` has them.
    public var projects: [Project]
    /// ``Repository/restoreMark()`` of the same moment.
    public var mark: RestoreMark

    public init(projects: [Project], mark: RestoreMark) {
        self.projects = projects
        self.mark = mark
    }
}

extension Repository {
    /// For a repository whose server is never restored.
    public func listedProjects() -> AsyncStream<ListedProjects> {
        projects().mapDistinct { ListedProjects(projects: $0, mark: RestoreMark()) }
    }
}
