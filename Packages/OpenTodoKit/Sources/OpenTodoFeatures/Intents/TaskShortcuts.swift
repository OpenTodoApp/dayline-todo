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
public enum TaskShortcutQuery {
    /// How many tasks the suggestions and a search offer at most.
    public static let limit = 50

    /// The tasks with these IDs, in the order given, open or completed (so Complete Task can
    /// say that one is already done). Unknown, deleted and encrypted tasks are left out,
    /// and so are the tasks of archived projects, in every workspace: a saved shortcut keeps
    /// its task whichever workspace the app shows now.
    public static func tasks(for ids: [TaskID], in repository: any Repository) async -> [TaskSummary] {
        let projects = (try? await repository.unscoped.currentProjects()) ?? []
        let names = TaskSummary.projectNames(projects)
        var result: [TaskSummary] = []
        var seen: Set<TaskID> = []
        for id in ids where seen.insert(id).inserted {
            guard let task = try? await repository.currentTask(id),
                ProjectDestinations.accepts(task.projectID, in: projects),
                let summary = TaskSummary(task, projectNames: names)
            else { continue }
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
        let found = await currentValue(of: repository.search(text)) ?? []
        return summaries(of: found, limit: limit, projects: (try? await repository.currentProjects()) ?? [])
    }

    /// The tasks offered before anything is typed: Today (Overdue first, as the list shows
    /// it), then the Inbox.
    public static func suggestedTasks(in repository: any Repository, limit: Int = limit) async -> [TaskSummary] {
        let today = await currentValue(of: repository.today())?.all ?? []
        let inbox = await currentValue(of: repository.inbox()) ?? []
        return summaries(
            of: today + inbox, limit: limit, projects: (try? await repository.currentProjects()) ?? [])
    }

    // MARK: - Helpers

    /// The open tasks of `tasks` as summaries, each once, at most `limit`; none of an
    /// archived project.
    private static func summaries(of tasks: [TaskItem], limit: Int, projects: [Project]) -> [TaskSummary] {
        let names = TaskSummary.projectNames(projects)
        let archived = Set(projects.lazy.filter(\.isArchived).map(\.id))
        var seen: Set<TaskID> = []
        var result: [TaskSummary] = []
        for task in tasks where !task.isCompleted && seen.insert(task.id).inserted {
            guard task.projectID.map({ !archived.contains($0) }) ?? true,
                let summary = TaskSummary(task, projectNames: names) else { continue }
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
