/// The section chosen by the originating account. Its day start can differ from
/// that of the active account, including when both use the same time zone.
public enum ServerListHeading: Equatable, Sendable {
    case today(TodayGroup)
    case upcoming(CalendarDay)
}

/// Carry the repository's grouping through parent resolution and workspace filtering.
/// Never infer the section again from the due date: a start or deadline alone can
/// put a task in Upcoming, and a deadline can put a future task in Overdue.
package struct ServerListRows: Equatable, Sendable {
    package let tasks: [TaskItem]
    package let sections: [TaskID: ServerListHeading]

    package init(_ tasks: [TaskItem]) {
        self.tasks = tasks
        sections = [:]
    }

    package init(today: TodayBuckets) {
        tasks = today.all
        var sections: [TaskID: ServerListHeading] = [:]
        sections.reserveCapacity(tasks.count)
        for task in today.overdue { sections[task.id] = .today(.overdue) }
        for task in today.today { sections[task.id] = .today(.today) }
        for task in today.evening { sections[task.id] = .today(.evening) }
        self.sections = sections
    }

    package init(upcoming: [UpcomingDay]) {
        var tasks: [TaskItem] = []
        var sections: [TaskID: ServerListHeading] = [:]
        for day in upcoming {
            for task in day.tasks where sections[task.id] == nil {
                tasks.append(task)
                sections[task.id] = .upcoming(day.day)
            }
        }
        self.tasks = tasks
        self.sections = sections
    }
}
