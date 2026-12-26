import Foundation

/// A task as Siri, Shortcuts and Spotlight show it: its title and the name of its project.
/// Never its notes, labels, dates or anything else.
public struct TaskSummary: Identifiable, Hashable, Sendable {
    public var id: TaskID
    public var title: String
    /// The task's project; `nil` without one (Inbox, or planned without a project), or when
    /// the project is unknown here or its name is encrypted.
    public var projectName: String?
    public var isCompleted: Bool
    /// ``TaskNamesake/mark`` of the task that was offered or picked in Shortcuts (issue #81). `nil` for
    /// almost every task, and always in Spotlight, where a result only opens the task.
    public var namesake: String?
    /// Who the task is assigned to; never shown. Only for leaving out the tasks assigned
    /// to someone else (issue #334).
    package var assigneeID: UserID?

    /// The task that this summary is about, also when another one has its ID later.
    public var shown: ShownTask { ShownTask(id, namesake: namesake) }

    public init(id: TaskID, title: String, projectName: String? = nil, isCompleted: Bool = false) {
        self.id = id
        self.title = title
        self.projectName = projectName
        self.isCompleted = isCompleted
    }

    /// The summary of `task`, its project's name from `projectNames`. `nil` for a task that
    /// must not leave the app this way: deleted, or with an encrypted title (the raw value
    /// is never shown).
    public init?(_ task: TaskItem, projectNames: [ProjectID: String]) {
        guard !task.isDeleted else { return nil }
        self.init(
            visibleTitle: task.title, id: task.id, projectName: task.projectID.flatMap { projectNames[$0] },
            isCompleted: task.isCompleted, assigneeID: task.assigneeID)
    }

    package init?(
        visibleTitle: String, id: TaskID, projectName: String?, isCompleted: Bool = false, assigneeID: UserID? = nil
    ) {
        guard !EncryptedValue.isEncrypted(visibleTitle) else { return nil }
        let title = visibleTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let name = projectName.flatMap { EncryptedValue.isEncrypted($0) ? nil : $0 }
        self.init(id: id, title: title, projectName: name, isCompleted: isCompleted)
        self.assigneeID = assigneeID
    }

    /// Project names by ID for ``init(_:projectNames:)``; encrypted names are left out.
    public static func projectNames(_ projects: [Project]) -> [ProjectID: String] {
        var names: [ProjectID: String] = [:]
        for project in projects where !EncryptedValue.isEncrypted(project.name) {
            names[project.id] = project.name
        }
        return names
    }
}
