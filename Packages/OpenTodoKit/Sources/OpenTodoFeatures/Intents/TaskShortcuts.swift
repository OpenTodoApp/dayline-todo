import Foundation
import OpenTodoModel
import OpenTodoRepository

// The parts of the App Intents (Siri, Shortcuts, the Action Button) and of the Spotlight
// index that are not Apple API (WP-50, issue #28): what a task looks like outside the app,
// how the intents find tasks in the local copy, and how Complete Task writes. The intents
// themselves are app code (App/Shared/Intents), because AppIntents is Apple-only.

/// How the task parameter of Complete Task finds tasks: always in the local copy, never on
/// the server (the intents work offline, like the app).
///
/// A task of an archived project is never offered or resolved (issue #418): it is read-only
/// in the app until the project is restored, so a shortcut does not complete it either.
///
/// What is offered carries the mark of a task that has the ID of an earlier one since a server
/// restore (``TaskSummary/namesake``, issue #81), so that the pick stays about that task.
public enum TaskShortcutQuery {
    /// How many tasks the suggestions and a search offer at most.
    public static let limit = 50

    /// The picked tasks, in the order given, open or completed (so Complete Task can
    /// say that one is already done). Unknown, deleted and encrypted tasks are left out,
    /// and so are the tasks of archived projects, in every workspace: a saved shortcut keeps
    /// its task whichever workspace the app shows now. Left out is also a task whose ID stands for
    /// another one since a server restore, and nothing is said about that one (issue #81).
    public static func tasks(for picked: [ShownTask], in repository: any Repository) async -> [TaskSummary] {
        // Asked before the projects and the task are read, and again after them: a restore in between can
        // hand the ID over either way.
        var current: [ShownTask] = []
        var seen: Set<ShownTask> = []
        for shown in picked where seen.insert(shown).inserted {
            if (try? await repository.isAnother(shown)) == false { current.append(shown) }
        }
        let projects = (try? await repository.unscoped.currentProjects()) ?? []
        let names = TaskSummary.projectNames(projects)
        var result: [TaskSummary] = []
        for shown in current {
            guard let task = try? await repository.currentTask(shown.id),
                (try? await repository.isAnother(shown)) == false,
                ProjectDestinations.accepts(task.projectID, in: projects),
                var summary = TaskSummary(task, projectNames: names)
            else { continue }
            summary.namesake = shown.namesake
            result.append(summary)
        }
        return result
    }

    /// Open tasks whose title or notes match `text`, as Search finds them (the summary
    /// still shows only the title). Empty for blank text.
    public static func openTasks(
        matching text: String, in repository: any Repository, limit: Int = limit
    ) async -> [TaskSummary] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let marks = await currentMarks(in: repository)
        let found = await currentValue(of: repository.search(text)) ?? []
        return summaries(
            of: found, limit: limit, projects: (try? await repository.currentProjects()) ?? [], marks: marks)
    }

    /// The tasks offered before anything is typed: Today (Overdue first, as the list shows
    /// it), then the Inbox.
    public static func suggestedTasks(in repository: any Repository, limit: Int = limit) async -> [TaskSummary] {
        let marks = await currentMarks(in: repository)
        let today = await currentValue(of: repository.today())?.all ?? []
        let inbox = await currentValue(of: repository.inbox()) ?? []
        return summaries(
            of: today + inbox, limit: limit, projects: (try? await repository.currentProjects()) ?? [], marks: marks)
    }

    /// The tasks Complete Task offers while it runs in an encrypted account (issue #81), where
    /// the picker names nothing (``TaskChoicePage``): Today and the Inbox first, as in
    /// ``suggestedTasks(in:limit:)``, then what is planned, then the other tasks project by
    /// project. Left out are tasks the intent would refuse: repeating ones, which the server
    /// completes, and those in a shared project (``Team/sharesTasks(of:in:)``).
    public static func completableTasks(in repository: any Repository, limit: Int = limit) async -> [TaskSummary] {
        guard let projects = try? await repository.unscoped.currentProjects() else { return [] }
        let team = await repository.currentTeam()
        let marks = await currentMarks(in: repository)
        func completable(_ tasks: [TaskItem]) -> [TaskItem] {
            tasks.filter { task in
                !task.isRecurring && ProjectDestinations.accepts(task.projectID, in: projects)
                    && !team.sharesTasks(of: task.projectID, in: projects)
            }
        }
        var found = completable(await currentValue(of: repository.today())?.all ?? [])
        found += completable(await currentValue(of: repository.inbox()) ?? [])
        found += completable(await currentValue(of: repository.upcoming())?.flatMap(\.tasks) ?? [])
        found += completable(await currentValue(of: repository.planned()) ?? [])
        // The chosen workspace's projects, as in the app.
        let listed = ((try? await repository.currentProjects()) ?? []).sortedForList()
        for project in listed where !project.isArchived && !team.sharesTasks(of: project.id, in: projects) {
            guard Set(found.lazy.map(\.id)).count < limit else { break }
            found += completable(await currentValue(of: repository.project(project.id)) ?? [])
        }
        return summaries(of: found, limit: limit, projects: projects, marks: marks)
    }

    // MARK: - Helpers

    /// The marks of the tasks that have the ID of an earlier one. Read before the tasks: after a restore
    /// in between, a pick carries an old mark and is refused at worst. The other way round it would
    /// show the earlier task and stand for the next owner's.
    private static func currentMarks(in repository: any Repository) async -> [TaskID: String] {
        (await currentValue(of: repository.namesakes()) ?? [:]).mapValues(\.mark)
    }

    /// The open tasks of `tasks` as summaries, each once, at most `limit`; none of an
    /// archived project.
    private static func summaries(
        of tasks: [TaskItem], limit: Int, projects: [Project], marks: [TaskID: String]
    ) -> [TaskSummary] {
        let names = TaskSummary.projectNames(projects)
        let archived = Set(projects.lazy.filter(\.isArchived).map(\.id))
        var seen: Set<TaskID> = []
        var result: [TaskSummary] = []
        for task in tasks where !task.isCompleted && seen.insert(task.id).inserted {
            guard task.projectID.map({ !archived.contains($0) }) ?? true,
                var summary = TaskSummary(task, projectNames: names)
            else { continue }
            summary.namesake = marks[task.id]
            result.append(summary)
            if result.count == limit { break }
        }
        return result
    }
}

/// The first value of an observable query: the current snapshot.
func currentValue<Element: Sendable>(of stream: AsyncStream<Element>) async -> Element? {
    for await value in stream { return value }
    return nil
}
