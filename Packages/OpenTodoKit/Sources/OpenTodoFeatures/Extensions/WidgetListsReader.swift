import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge

/// The open account's lists as a widget can show them (issue #128, ``SharedWidgetLists``), read with
/// the queries of the app's own lists:
/// - the Inbox of every workspace, by ``WorkspaceScope`` as the windows filter it;
/// - every project that is not archived, in the order of its screen (its sections one after the other),
///   all of them read at once where the repository can. One whose place can't be told for certain is left
///   out (``ServerFavorites``' rule);
/// - without the tasks the lists hide because they are assigned to someone else
///   (``OthersTasksFilter``).
///
/// Every workspace counts, not only the one chosen on this device: a widget stays with its list when
/// the user switches.
enum WidgetListsReader {
    /// - Parameters:
    ///   - repository: the account's own repository, not one scoped to a workspace.
    ///   - shown: the lists that widgets show now; they get the most rows.
    ///   - workspaceName: a workspace's name as the app shows it.
    /// - Returns: `nil` when the lists kept changing while they were read, or the repository closed.
    static func read(
        _ repository: any Repository, account: SharedAccount, shown: Set<WidgetListPlace>, dayStartMinutes: Int?,
        calendar: Calendar, now: @Sendable () -> Date, workspaceName: @Sendable (Workspace) -> String
    ) async -> SharedWidgetLists? {
        for _ in 0..<3 {
            guard !Task.isCancelled, let listed = await first(of: repository.listedProjects()),
                let workspaces = await first(of: repository.workspaces()),
                let namesakes = await first(of: repository.namesakes())
            else { return nil }
            let filter = await OthersTasksFilter.current(of: repository)
            let source = Source(repository: repository, listed: listed, workspaces: workspaces, filter: filter)
            let moment = now()
            guard let rows = await source.rows() else { return nil }
            // One project can have taken another one's ID between two of these reads (issue #81).
            guard await first(of: repository.listedProjects()) == listed,
                await first(of: repository.workspaces()) == workspaces
            else { continue }
            let limit = SharedWidgetLists.rowCount(forEachOf: rows.count)
            let context = DayContext(at: moment, calendar: calendar, dayStartMinutes: dayStartMinutes ?? 0)
            return SharedWidgetLists(
                account: account, generatedAt: moment, day: context.today, dayStartMinutes: dayStartMinutes,
                workspaces: source.workspaces.map { .init(id: $0.id, name: workspaceName($0)) },
                lists: rows.map { row in
                    row.list(
                        limit: shown.contains(row.place) ? SharedWidgetLists.maximumRowCount : limit,
                        namesakes: namesakes)
                })
        }
        return nil
    }

    private static func first<Value: Sendable>(of values: AsyncStream<Value>) async -> Value? {
        for await value in values { return value }
        return nil
    }

    private struct Rows {
        var place: WidgetListPlace
        var name: String?
        var parentName: String?
        var workspace: WorkspaceID?
        var tasks: [TaskItem]

        func list(limit: Int, namesakes: [TaskID: TaskNamesake]) -> SharedWidgetLists.List {
            let tasks = self.tasks.prefix(limit)
            return SharedWidgetLists.List(
                place: place, name: name, parentName: parentName, workspace: workspace,
                items: tasks.map { task in
                    // Whether it is overdue is up to the day the widget draws it on.
                    var item = TodaySnapshot.Item(task, isOverdue: false)
                    item.setNamesake(from: namesakes)
                    return item
                },
                openCount: self.tasks.count,
                notCompletableTaskIDs: tasks.filter { $0.isRecurring || !$0.canChangeCompletion }.map(\.id))
        }
    }

    private struct Source {
        let repository: any Repository
        let listed: ListedProjects
        /// Those the widget's settings tell apart, in the switcher's order; empty with one or none.
        let workspaces: [Workspace]
        private let all: [Workspace]
        private var isPartitioned: Bool { all.count > 1 }
        private let filter: OthersTasksFilter

        init(repository: any Repository, listed: ListedProjects, workspaces: [Workspace], filter: OthersTasksFilter) {
            self.repository = repository
            self.listed = listed
            all = workspaces
            self.filter = filter
            self.workspaces =
                workspaces.count > 1
                ? workspaces.sortedForSwitcher().filter { !EncryptedValue.isEncrypted($0.name) } : []
        }

        func rows() async -> [Rows]? {
            guard let inboxes = await inboxes(), let projects = await projects() else { return nil }
            guard isPartitioned else { return inboxes + projects }
            // By workspace, so what is left out of a very long list is the end of the last ones.
            return workspaces.flatMap { workspace in
                (inboxes + projects).filter { $0.workspace == workspace.id }
            }
        }

        private func inboxes() async -> [Rows]? {
            guard let tasks = await first(of: repository.inboxRows()) else { return nil }
            guard isPartitioned else { return [Rows(place: .inbox(nil), tasks: filter.visible(tasks))] }
            let resolver = ParentResolver(base: repository)
            var rows: [Rows] = []
            for workspace in workspaces {
                let scope = WorkspaceScope(workspaces: all, projects: listed.projects, chosen: workspace.id)
                let parents = await resolver.parents(of: tasks, in: scope)
                rows.append(
                    Rows(
                        place: .inbox(workspace.isDefault ? nil : workspace.id), workspace: workspace.id,
                        tasks: filter.visible(scope.tasks(tasks, parents: parents))))
            }
            return rows
        }

        private func projects() async -> [Rows]? {
            let byID = Dictionary(grouping: listed.projects, by: \.id)
            var shown: [(project: Project, workspace: WorkspaceID?)] = []
            for project in ProjectsModel.hierarchy(of: listed.projects.active).map(\.project) {
                guard shown.count < SharedWidgetLists.maximumListCount,
                    let destination = ServerFavorites.destination(project.id, projects: byID, workspaces: all),
                    !destination.archived
                else { continue }
                shown.append((project, destination.workspace))
            }
            guard let groups = await groups(of: shown.map(\.project.id)) else { return nil }
            return shown.map { project, workspace in
                Rows(
                    place: .project(project.id, namesake: listed.mark.namesake(of: project.id)),
                    name: project.name, parentName: project.parentID.flatMap { byID[$0]?.first?.name },
                    workspace: isPartitioned ? workspace : nil,
                    tasks: filter.visible((groups[project.id] ?? []).flatMap(\.tasks)))
            }
        }

        /// The rows of each of `projects` as its screen has them.
        ///
        /// The live repository on SQLite reads them all together (`LiveRepository.groupedRowsSnapshot`),
        /// with the same few queries however many projects there are. Where the repository cannot do that,
        /// and when that read failed, each is read on its own: the lists' own streams wait until the
        /// database can be read again.
        private func groups(of projects: [ProjectID]) async -> [ProjectID: [SectionGroup]]? {
            guard !projects.isEmpty else { return [:] }
            if let together = (repository.unscoped as? LiveRepository)?.groupedRowsSnapshot {
                if let groups = await first(of: together(Set(projects))) { return groups }
                guard !Task.isCancelled else { return nil }
            }
            var groups: [ProjectID: [SectionGroup]] = [:]
            for project in projects {
                guard let rows = await first(of: repository.groupedProjectRows(project)) else { return nil }
                groups[project] = rows
            }
            return groups
        }
    }
}
