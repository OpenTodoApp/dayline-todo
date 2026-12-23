import Foundation
import Synchronization
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// `base`, naming the list streams someone opened.
private final class StreamRecordingRepository: Repository {
    let base: FixtureRepository
    private let names = Mutex<Set<String>>([])

    init(_ base: FixtureRepository) {
        self.base = base
    }

    var opened: Set<String> { names.withLock { $0 } }

    private func recorded<Element>(_ name: String, _ stream: AsyncStream<Element>) -> AsyncStream<Element> {
        names.withLock { _ = $0.insert(name) }
        return stream
    }

    func subtaskRows() -> AsyncStream<[TaskItem]> { recorded("subtaskRows", base.subtaskRows()) }
    func todayRows() -> AsyncStream<TodayBuckets> { recorded("todayRows", base.todayRows()) }
    func upcomingRows() -> AsyncStream<[UpcomingDay]> { recorded("upcomingRows", base.upcomingRows()) }
    func inboxRows() -> AsyncStream<[TaskItem]> { recorded("inboxRows", base.inboxRows()) }
    func sidebarCounts() -> AsyncStream<OpenTaskCounts> { recorded("sidebarCounts", base.sidebarCounts()) }
    func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        recorded("completedTaskCounts", base.completedTaskCounts())
    }
    func planned() -> AsyncStream<[TaskItem]> { recorded("planned", base.planned()) }
    func projects() -> AsyncStream<[Project]> { recorded("projects", base.projects()) }
    func labels() -> AsyncStream<[TaskLabel]> { recorded("labels", base.labels()) }
    func team() -> AsyncStream<Team> { recorded("team", base.team()) }
    func assignedToMe() -> AsyncStream<[TaskItem]> { recorded("assignedToMe", base.assignedToMe()) }
    func status() -> AsyncStream<RepositoryStatus> { recorded("status", base.status()) }
    func weekStart() -> AsyncStream<WeekStart> { recorded("weekStart", base.weekStart()) }
    func appLinks() -> AsyncStream<AppLinkSettings> { recorded("appLinks", base.appLinks()) }

    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// A task's own window on iPad shows one task's detail, so its lists observe what the
/// detail, its sheets and the completion feedback read, not every list of the shell
/// (audit E-7: each task window ran all of the shell's observations).
@Suite("The lists of a task's own window")
@MainActor
struct TaskWindowListsTests {
    /// What the detail and its sheets read: the sync status, the projects, the labels, the
    /// team, the week start, the apps its links may open; and Today and the Inbox for the
    /// completion feedback.
    private static let detail: Set<String> = [
        "status", "projects", "labels", "team", "weekStart", "appLinks", "todayRows", "inboxRows",
    ]
    /// The shell's lists, outlines and counts.
    private static let shell: Set<String> = [
        "subtaskRows", "upcomingRows", "planned", "sidebarCounts", "completedTaskCounts", "assignedToMe",
    ]

    private static func lists() -> (TaskLists, StreamRecordingRepository) {
        let data = Fixtures.sample(.english)
        let repository = StreamRecordingRepository(
            FixtureRepository(
                projects: data.projects, tasks: data.tasks, labels: data.labels, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate }, weekStart: .saturday))
        let lists = TaskLists(
            repository: repository, now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
        return (lists, repository)
    }

    @Test("A task's window observes what its detail reads, and none of the shell's lists")
    func taskWindow() async {
        let (lists, repository) = Self.lists()
        let run = Task { await lists.runForTaskWindow() }
        defer { run.cancel() }

        #expect(await eventually { Self.detail.isSubset(of: repository.opened) }, "\(repository.opened)")
        #expect(await eventually { lists.projects.hasLoaded && !lists.labels.labels.isEmpty })
        // The detail's dates count weeks from the account's first weekday.
        #expect(await eventually { lists.upcoming.firstWeekday == 7 })
        // Give a stream the shell would open the time to be asked for.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(repository.opened.isDisjoint(with: Self.shell), "\(repository.opened.intersection(Self.shell))")
    }

    @Test("The shell's lists observe them all")
    func shell() async {
        let (lists, repository) = Self.lists()
        let run = Task { await lists.run() }
        defer { run.cancel() }

        let all = Self.detail.union(Self.shell)
        #expect(await eventually { all.isSubset(of: repository.opened) }, "\(all.subtracting(repository.opened))")
    }
}
