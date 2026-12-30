import Observation
import OpenTodoModel

/// A window's outline. Keep the underlying list queries, counts and manual positions intact.
@MainActor @Observable
public final class TaskTree {
    public struct Row: Identifiable {
        public let task: TaskItem
        public let depth: Int
        public let done: Int
        public let total: Int
        public let expanded: Bool
        public var id: TaskID { task.id }
    }

    private var children: [TaskID: [TaskItem]] = [:]
    private var expanded: Set<TaskID> = []
    /// Counts the states of ``children`` and ``expanded`` (``revision``).
    @ObservationIgnored private var changes = 0
    /// For tests: how often an outline was worked out (``rows(_:reserving:team:expandingAll:)``).
    @ObservationIgnored private(set) var rowsBuilt = 0

    /// Names the outline's state: another value after the subtasks changed or a branch was
    /// opened or closed, so that an outline worked out from it can be kept until then
    /// (``TaskLists/todayOutline``). Read, it follows them as ``rows(_:reserving:team:expandingAll:)`` does.
    var revision: Int {
        _ = (children, expanded)
        return changes
    }

    func update(_ tasks: [TaskItem]) {
        var next: [TaskID: [TaskItem]] = [:]
        for task in tasks {
            if let parent = task.parentID, parent != task.id {
                next[parent, default: []].append(task)
            }
        }
        guard next != children else { return }
        children = next
        changes &+= 1
    }

    public func flatRows(_ tasks: [TaskItem]) -> [Row] {
        tasks.map { Row(task: $0, depth: 0, done: 0, total: 0, expanded: false) }
    }

    public func toggle(_ id: TaskID) {
        if !expanded.insert(id).inserted { expanded.remove(id) }
        changes &+= 1
    }

    /// Keep independently scheduled tasks in their own day/section. Include undated
    /// descendants, even through multiple levels. A missing parent never hides a matching
    /// task; the open subtasks of a completed one are not in the lists to begin with
    /// (issue #136). Walk collapsed branches too to suppress duplicate roots.
    /// `expandingAll` shows every open subtask, whichever branches the window has open,
    /// without opening them there: the Mac's File › Print (audit F-20).
    public func rows(
        _ tasks: [TaskItem], reserving otherGroups: Set<TaskID> = [], team: TeamModel? = nil,
        expandingAll: Bool = false
    ) -> [Row] {
        rowsBuilt += 1
        guard tasks.contains(where: { children[$0.id] != nil }) else { return flatRows(tasks) }
        let local = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var visited = Set<TaskID>()
        var result: [Row] = []
        func descendants(_ task: TaskItem) -> [TaskItem] {
            let all = children[task.id] ?? []
            return (team?.visible(all) ?? all).filter {
                $0.projectID == task.projectID && (local[$0.id] != nil || !otherGroups.contains($0.id))
            }
        }
        var nested = Set<TaskID>()
        var pending = tasks
        while let task = pending.popLast() {
            for child in descendants(task) where !child.isCompleted && nested.insert(child.id).inserted {
                pending.append(child)
            }
        }
        func appendBranch(_ root: TaskItem) {
            var stack = [(root, 0, true)]
            while let (task, depth, visible) = stack.popLast() {
                guard visited.insert(task.id).inserted else { continue }
                let direct = descendants(task)
                let open = expandingAll || expanded.contains(task.id)
                if visible {
                    result.append(
                        Row(
                            task: task, depth: depth, done: direct.filter(\.isCompleted).count,
                            total: direct.count, expanded: open))
                }
                for child in direct.reversed() where !child.isCompleted {
                    stack.append((local[child.id] ?? child, depth + 1, visible && open))
                }
            }
        }
        for task in tasks where !nested.contains(task.id) { appendBranch(task) }
        // A malformed cycle has no root. Show one entry point and visit each ID once.
        for task in tasks where !visited.contains(task.id) { appendBranch(task) }
        return result
    }
}

extension TaskLists {
    public func dayRows(_ tasks: [TaskItem], among all: Set<TaskID>, expandingAll: Bool = false) -> [TaskTree.Row] {
        tree.rows(tasks, reserving: all, team: team, expandingAll: expandingAll)
    }

    public var todayRows: [TaskItem] {
        let ids = Set(today.tasks.map(\.id))
        return today.sections.flatMap { dayRows($0.tasks, among: ids).map(\.task) }
    }

    public var upcomingRows: [TaskItem] {
        let all = upcoming.listedIDs
        let groups = upcoming.sections.map(\.tasks) + upcoming.planned.flatMap { [$0.tasks, $0.waiting] }
        return groups.flatMap { dayRows($0, among: all).map(\.task) }
    }

    /// The Inbox's rows as this window shows them (``InboxModel/outline(in:)``).
    public var inboxRows: [TaskItem] { inbox.outline(in: tree).tasks }
}

extension Array where Element == TaskTree.Row {
    /// Translate a displayed insertion slot back into the query's flat order.
    public func insertionIndex(_ index: Int, in tasks: [TaskItem]) -> Int {
        let ids = Set(tasks.map(\.id))
        guard let next = dropFirst(index).first(where: { ids.contains($0.id) }) else { return tasks.count }
        return tasks.firstIndex { $0.id == next.id } ?? tasks.count
    }
}
