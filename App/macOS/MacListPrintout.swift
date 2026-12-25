#if os(macOS)
import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel

/// The list a window shows, as File › Print prints it (audit F-20; ``TaskPrintout``): its
/// title, its sections with their headings, as the list column has them (``MacTaskListColumn``),
/// and every open subtask under its task, whether or not the window shows it. Search results,
/// Assigned to me, Completed and Filters & Labels print as one list. Reporting, the project
/// overview and the Trash have no tasks to print: Print… is dimmed there.
@MainActor
struct MacListPrintout {
    let lists: TaskLists
    let item: SidebarItem?
    let isSearching: Bool
    /// The open project's list, while a project is selected.
    let project: ProjectSectionsModel?
    /// The open project's completed tasks, while its View › Show Completed is on.
    let projectCompleted: CompletedModel?
    /// The Completed list, while it is selected.
    let completed: CompletedModel?
    /// The rows Filters & Labels shows.
    let filterRows: [TaskItem]
    let now: Date
    let calendar: Calendar
    let locale: Locale

    /// Whether the window's list can be printed.
    static func isPrintable(_ item: SidebarItem?, isSearching: Bool) -> Bool {
        if isSearching { return true }
        switch item {
        case .inbox, .today, .upcoming, .assigned, .filters, .project, .completed: return true
        case .reporting, .projects, .trash, nil: return false
        }
    }

    /// The printout; `nil` for a list without tasks to print.
    func printout() -> TaskPrintout? {
        guard Self.isPrintable(item, isSearching: isSearching) else { return nil }
        if isSearching {
            return TaskPrintout(
                title: text("Search", table: "Mac"), subtitle: "“\(lists.search.trimmedQuery)”",
                sections: [flat(lists.search.results)])
        }
        switch item {
        case .today: return today
        case .inbox:
            return TaskPrintout(
                title: text("Inbox", table: "Mac"), subtitle: nil,
                sections: [section(nil, lists.tree.rows(lists.inbox.tasks, expandingAll: true))])
        case .upcoming: return upcoming
        case .assigned:
            return TaskPrintout(
                title: text("Assigned to me", table: "Teams"), subtitle: nil, sections: [flat(lists.assigned.tasks)])
        case .filters:
            return TaskPrintout(
                title: text("Filters & Labels", table: "Filters"), subtitle: nil, sections: [flat(filterRows)])
        case let .project(id): return projectPrintout(id)
        case .completed:
            return TaskPrintout(
                title: text("Completed", table: "Completed"), subtitle: nil, sections: [flat(completed?.tasks ?? [])])
        case .reporting, .projects, .trash, nil: return nil
        }
    }

    // MARK: - Lists

    /// Overdue, the day's tasks and This Evening, under the day's date.
    private var today: TaskPrintout {
        let model = lists.today
        let ids = Set(model.tasks.map(\.id))
        let sections = model.sections.map { group in
            let heading: String
            switch group.group {
            case .overdue: heading = text("Overdue", table: "Mac")
            case .today: heading = text("Today", table: "Mac")
            case .evening: heading = text("This Evening", table: "Mac")
            }
            return section(heading, lists.dayRows(group.tasks, among: ids, expandingAll: true))
        }
        let day = DayStart(minutes: lists.upcoming.dayStartMinutes).accountTime(now, in: calendar)
        return TaskPrintout(
            title: text("Today", table: "Mac"),
            subtitle: day.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(locale)),
            sections: sections)
    }

    /// The days with tasks, each under its date, then the tasks planned for a week, month or
    /// quarter under their groups.
    private var upcoming: TaskPrintout {
        let model = lists.upcoming
        let ids = model.listedIDs
        var sections = model.sections.map { day in
            section(dayHeading(day.day), lists.dayRows(day.tasks, among: ids, expandingAll: true))
        }
        sections += model.planned.map { group in
            section(
                SectorPresentation.groupName(group.group, locale: locale),
                lists.dayRows(group.tasks + group.waiting, among: ids, expandingAll: true))
        }
        return TaskPrintout(title: text("Upcoming", table: "Mac"), subtitle: nil, sections: sections)
    }

    /// A section's heading: its name, its placeholder when encrypted, "No section" without one.
    private func sectionHeading(_ name: String?) -> String {
        StructureNamePresentation.text(.section, name, locale: locale) ?? text("No section", table: "Projects")
    }

    /// The project's sections, all of them (folded ones too), then its completed tasks while
    /// they are shown. Rows don't repeat the project's name.
    private func projectPrintout(_ id: ProjectID) -> TaskPrintout {
        let name =
            StructureNamePresentation.text(.project, lists.projects.name(for: id), locale: locale)
            ?? text("Project", table: "Mac")
        guard let project, project.projectID == id else {
            return TaskPrintout(title: name, subtitle: nil, sections: [])
        }
        let reserved = project.taskIDs
        var sections = project.sections.map { group in
            section(
                group.showsHeading ? sectionHeading(group.section?.name) : nil,
                lists.tree.rows(group.tasks, reserving: reserved, expandingAll: true), omitting: id)
        }
        if let projectCompleted, projectCompleted.scope == .project(id) {
            sections.append(
                TaskPrintout.Section(
                    heading: text("Completed", table: "Completed"),
                    rows: TaskPrintout.rows(projectCompleted.tasks.map { .init($0) }, context: context(omitting: id))))
        }
        return TaskPrintout(
            title: name,
            subtitle: StructureNamePresentation.text(
                .project, lists.projects.name(for: lists.projects.project(id)?.parentID), locale: locale),
            sections: sections)
    }

    // MARK: - Pieces

    private func section(_ heading: String?, _ rows: [TaskTree.Row], omitting project: ProjectID? = nil)
        -> TaskPrintout.Section
    {
        TaskPrintout.Section(
            heading: heading,
            rows: TaskPrintout.rows(rows.map { .init($0.task, depth: $0.depth) }, context: context(omitting: project)))
    }

    /// A list without sections or outline: search results, Assigned to me, Completed.
    private func flat(_ tasks: [TaskItem]) -> TaskPrintout.Section {
        TaskPrintout.Section(heading: nil, rows: TaskPrintout.rows(tasks.map { .init($0) }, context: context()))
    }

    private func context(omitting project: ProjectID? = nil) -> TaskPrintout.Context {
        TaskPrintout.Context(
            now: now, calendar: calendar, locale: locale, dayStartMinutes: lists.upcoming.dayStartMinutes,
            projectNames: Dictionary(
                lists.projects.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }),
            omittingProject: project)
    }

    /// "Tomorrow, 12 March" or "Friday, 13 March": a printed day says its date in full.
    private func dayHeading(_ day: CalendarDay) -> String {
        guard let date = day.start(in: calendar) else { return "" }
        let full = date.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale))
        guard UpcomingSchedule.title(for: day, today: lists.upcoming.today) == .tomorrow else { return full }
        return text("Tomorrow", table: "Mac") + ", " + date.formatted(.dateTime.day().month(.wide).locale(locale))
    }

    private func text(_ key: String.LocalizationValue, table: String) -> String {
        String(localized: key, table: table, locale: locale)
    }
}
#endif
