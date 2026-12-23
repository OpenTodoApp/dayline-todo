import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync

/// The reminder notifications of an unlocked end-to-end encrypted account (issue #81): what is
/// taken out of them, and which buttons they may have.
///
/// A button must be able to finish on its own what it says. Completing a task in a shared
/// project asks in a window first (``SharedDisclosurePrompt``), so the button would wait in the
/// background for an answer nobody sees. A write the encrypted sync cannot send is refused, so
/// its button would do nothing. Such tasks have no Complete, and the app itself is where they
/// are completed. The snoozes and Open are always there: they write nothing.
public struct ProtectedReminders: Sendable {
    /// The account's shared projects; `nil` while nothing is known, which offers no write.
    private let team: Team?
    /// Repeating tasks can be completed (``LiveRepository/completesOccurrences``).
    private let completesOccurrences: Bool
    /// A due date can be moved together with its reminder.
    private let movesReminders: Bool

    init(team: Team?, completesOccurrences: Bool, movesReminders: Bool) {
        self.team = team
        self.completesOccurrences = completesOccurrences
        self.movesReminders = movesReminders
    }

    /// No button writes.
    static let readOnly = ProtectedReminders(team: nil, completesOccurrences: false, movesReminders: false)

    /// What `repository` can do now. Both answers follow the encrypted sync itself, so a button
    /// appears once its write can be sent.
    static func current(of repository: any Repository) async -> ProtectedReminders {
        ProtectedReminders(
            team: await repository.currentTeam(),
            completesOccurrences: (repository as? LiveRepository)?.completesOccurrences ?? false,
            movesReminders: EncryptedScopeResolver.supportsEntity("reminder"))
    }

    /// Whether a button may complete `task` without asking anything.
    /// - Parameter projects: The projects known, to find a shared one further up.
    func completes(_ task: TaskItem, projects: [ProjectID: Project]) -> Bool {
        isPersonal(task, projects: projects) && (!task.isRecurring || completesOccurrences)
    }

    private func isPersonal(_ task: TaskItem, projects: [ProjectID: Project]) -> Bool {
        guard let team else { return false }
        var next = task.projectID
        var visited: Set<ProjectID> = []
        while let id = next, visited.insert(id).inserted {
            if team.isShared(id) { return false }
            next = projects[id]?.parentID
        }
        return true
    }

    /// `request` as it may be scheduled for its task in `snapshot`.
    func request(
        _ request: ReminderNotificationRequest, in snapshot: Snapshot
    ) -> ReminderNotificationRequest {
        var protected = request.withoutContent()
        let task = snapshot.tasks[request.taskID]
        protected.category = category(request.category, for: task, projects: snapshot.projects)
        return protected
    }

    private func category(
        _ category: ReminderNotificationCategory, for task: TaskItem?, projects: [ProjectID: Project]
    ) -> ReminderNotificationCategory {
        switch category {
        case .openOnly, .reminderWithoutComplete: return category
        case .reminder, .reminderWithMove:
            // A task that cannot be read: whether it may be completed is unknown.
            let completes = task.map { self.completes($0, projects: projects) } ?? false
            return ReminderNotificationCategory(
                canComplete: completes, canMoveToTomorrow: category == .reminderWithMove && movesReminders)
        }
    }

    /// The tasks and projects of one plan, by ID.
    struct Snapshot {
        let tasks: [TaskID: TaskItem]
        let projects: [ProjectID: Project]

        init(_ snapshot: ReminderSnapshot) {
            tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
    }
}
