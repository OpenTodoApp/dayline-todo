/// What a task's own detail lists under Subtasks.
///
/// - Of a task that the lists show: its direct subtasks in its project.
/// - Of a completed task, and of an open one below a completed one: every task below it, however
///   deep and in whatever project. Nothing else shows the open ones (``KeptSubtasks``, issue #136).
///
/// Only for showing them. What completes, moves or deletes a task with its subtasks never leaves the
/// task's project and does not read this.
public enum SubtaskChecklist {
    public struct Row: Hashable, Sendable, Identifiable {
        public var task: TaskItem
        /// How far below the task: 0 for a direct subtask.
        public var depth: Int
        /// It is open and in no list, so this row is the way to it.
        public var isKept: Bool

        public init(task: TaskItem, depth: Int = 0, isKept: Bool = false) {
            self.task = task
            self.depth = depth
            self.isKept = isKept
        }

        public var id: TaskID { task.id }
    }

    /// Everything below `root`, which is completed or below a completed task, among `tasks`: each
    /// followed by what is below it, every level in list order. A cycle is followed once.
    package static func rows(below root: TaskID, among tasks: [TaskItem]) -> [Row] {
        let children = Dictionary(grouping: tasks) { $0.parentID }
        func below(_ id: TaskID, depth: Int) -> [Row] {
            (children[id] ?? []).sortedForList().reversed().map {
                Row(task: $0, depth: depth, isKept: !$0.isCompleted)
            }
        }
        var rows: [Row] = []
        var seen: Set<TaskID> = [root]
        var pending = below(root, depth: 0)
        while let row = pending.popLast() {
            guard seen.insert(row.id).inserted else { continue }
            rows.append(row)
            pending += below(row.id, depth: row.depth + 1)
        }
        return rows
    }
}
