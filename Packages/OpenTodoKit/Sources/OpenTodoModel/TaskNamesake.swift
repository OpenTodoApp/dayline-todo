/// A task in the store that has the ID of an earlier one since a server restore (issue #81). For the
/// user these are two tasks. The earlier one was
/// - in the account's own shared project, which has no confirmed owner and is kept aside while
///   another project with the same IDs is listed, or
/// - in somebody else's project, which has another owner now.
///
/// A list outside the app, such as on the Watch or in a widget, sends only the task's ID back when
/// the user completes something. So its row of such a task also gets ``mark``, and the change
/// brings it along (``ShownTask``).
public struct TaskNamesake: Hashable, Sendable {
    /// Which task has the ID now. Opaque, short and without content. It changes with what is kept
    /// aside and with every further restore, or, for somebody else's project, with its owner.
    public var mark: String
    /// The task as stored when the mark was read. A row that shows something else is older or newer.
    public var task: TaskItem

    public init(mark: String, task: TaskItem) {
        self.mark = mark
        self.task = task
    }
}

/// The task that a change from outside the app is about, as its row showed it.
public struct ShownTask: Hashable, Sendable, Codable {
    public var id: TaskID
    /// ``TaskNamesake/mark`` of the row. `nil` for almost every task, and for a change from before
    /// the restore or from a version without the mark. It is then about no namesake.
    public var namesake: String?

    public init(_ id: TaskID, namesake: String? = nil) {
        self.id = id
        self.namesake = namesake
    }
}
