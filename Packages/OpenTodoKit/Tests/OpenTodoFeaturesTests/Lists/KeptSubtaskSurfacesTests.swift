import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let account = AccountID(rawValue: "account-a")
private let calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
}()

/// Issue #136: whatever is made of the lists leaves out the open subtasks of a completed task too:
/// the badge, the widgets, the Watch, Shortcuts and notifications planned already. Synthetic data.
@Suite("Open subtasks of a completed task outside the lists", .timeLimit(.minutes(1)))
@MainActor
struct KeptSubtaskSurfacesTests {
    private static let parent = task("parent")
    private static let fireAt = reminderNow.adding(minutes: 90)

    /// Without a date, so in the Inbox; every other task is due today.
    private static let undated: Set<TaskID> = ["child", "idea"]

    private static func task(_ id: TaskID, below parent: TaskID? = nil, project: ProjectID? = nil) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic \(id)",
            due: undated.contains(id) ? nil : .allDay(CalendarDay(reminderNow, in: calendar)), projectID: project,
            parentID: parent, createdAt: reminderNow.adding(days: -1))
    }

    /// `parent` › `child` › `leaf`, `plain` and `idea`, all without a project, each with a reminder.
    private static func repository(keeps: Bool) -> FixtureRepository {
        let tasks = [
            parent, task("child", below: "parent"), task("leaf", below: "child"), task("plain"), task("idea"),
        ]
        return FixtureRepository(
            tasks: tasks, reminders: tasks.map { timeReminder("r-\($0.id)", task: $0.id.rawValue, fireAt: fireAt) },
            calendar: calendar, now: { reminderNow }, keepsOpenSubtasks: keeps)
    }

    /// What the surfaces show, each as the IDs of its tasks.
    private struct Shown: Equatable {
        var badge: Int
        var widget: Set<TaskID>
        var watchInbox: Set<TaskID>
        var suggested: Set<TaskID>
        var found: Set<TaskID>
    }

    private static func shown(_ repository: FixtureRepository) async throws -> Shown {
        let ahead = try #require(await SharedTodayFeed.current(of: repository))
        let state = SharedTodayPublisher.state(
            account: SharedAccount(id: account.rawValue), ahead: ahead, now: reminderNow, calendar: calendar,
            dayStartMinutes: nil)
        var watch = WatchListsFeed.updates(
            of: repository, workspace: AsyncStream { $0.yield(nil) }, favorites: AsyncStream { $0.yield([]) }
        ).makeAsyncIterator()
        return Shown(
            badge: AppBadgeCount.count(await repository.todaySnapshot(), filter: .none),
            widget: Set(state.today.items.filter { !$0.isCompleted }.map(\.id)),
            watchInbox: Set(try #require(await watch.next()).inbox.map(\.id)),
            suggested: Set(await TaskShortcutQuery.suggestedTasks(in: repository).map(\.id)),
            found: Set(await TaskShortcutQuery.openTasks(matching: "synthetic", in: repository).map(\.id)))
    }

    private static func expected(_ ids: Set<TaskID>) -> Shown {
        let today = ids.subtracting(undated)
        return Shown(
            badge: today.count, widget: today, watchInbox: ids.intersection(undated), suggested: ids, found: ids)
    }

    @Test("Badge, widget, Watch and Shortcuts: gone with the parent, back with it", arguments: [false, true])
    func surfaces(keeps: Bool) async throws {
        let repository = Self.repository(keeps: keeps)
        let all: Set<TaskID> = ["parent", "child", "leaf", "plain", "idea"]
        #expect(try await Self.shown(repository) == Self.expected(all))

        let completing = try await repository.perform(.complete(Self.parent, at: reminderNow))
        #expect(try await Self.shown(repository) == Self.expected(["plain", "idea"]))
        // A saved shortcut keeps its task, which is open and can still be completed.
        #expect(await TaskShortcutQuery.tasks(for: ["leaf"], in: repository).map(\.isCompleted) == [false])

        try await repository.undo(completing)
        #expect(try await Self.shown(repository) == Self.expected(all))
    }

    @Test("Notifications planned already leave with the parent and return with it", arguments: [false, true])
    func reminders(keeps: Bool) async throws {
        let repository = Self.repository(keeps: keeps)
        let center = FakeNotificationCenter()
        let coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }),
            settings: ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center))
        func pending() -> Set<TaskID> { Set(center.pendingRequests.map(\.taskID)) }
        coordinator.follow(RepositoryReminderSource(repository: repository), account: account)
        #expect(await eventually { pending() == ["parent", "child", "leaf", "plain", "idea"] })
        // The leaf's reminder was put off by an hour as well.
        let leaf = try #require(center.pendingRequests.first { $0.taskID == "leaf" })
        await center.addSnooze(SnoozedReminderRequest(reminder: leaf, fireAt: Self.fireAt.adding(minutes: 60)))

        let completing = try await repository.perform(.complete(Self.parent, at: reminderNow))
        #expect(await eventually { pending() == ["plain", "idea"] && center.snoozes.isEmpty })

        try await repository.undo(completing)
        #expect(await eventually { pending() == ["parent", "child", "leaf", "plain", "idea"] })
        coordinator.follow(nil)
        await coordinator.waitUntilIdle()
    }

    @Test("A project's count and progress leave them out")
    func projectProgress() async throws {
        let tasks = [
            Self.task("parent", project: "p"), Self.task("child", below: "parent", project: "p"),
            Self.task("plain", project: "p"),
        ]
        let repository = FixtureRepository(
            projects: [Project(id: "p", name: "Synthetic", position: 1)], tasks: tasks, calendar: calendar,
            now: { reminderNow }, keepsOpenSubtasks: true)
        #expect(await repository.openTaskCountsSnapshot().projects["p"] == 3)
        _ = try await repository.perform(.complete(tasks[0], at: reminderNow))
        let counts = await repository.openTaskCountsSnapshot()
        #expect(counts.projects["p"] == 1)
        #expect(counts.completedProjects?["p"] == 1)
    }
}
