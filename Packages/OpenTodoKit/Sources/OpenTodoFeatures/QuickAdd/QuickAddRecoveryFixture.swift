#if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// Tasks on disk for the UI tests that end the app in the middle of a Quick Add save (issue #59):
/// Quick Add in the iPhone simulator, and Quick Entry on the Mac.
///
/// The fixture repository keeps its tasks in memory, so a relaunch forgets what an interrupted
/// save wrote. This one is the account's own ``LiveRepository`` on a database of its own, with
/// no server behind it. The draft stays in the fixtures' draft file. Database and draft are in
/// `OpenTodo/Fixtures` in Application Support, apart from every account's data.
///
/// Only with `--fixtures`, and one of:
/// - `--quick-add-recovery=interrupt`: starts without tasks. A new task is stored, but whoever
///   saves it never hears so. The Darwin notification ``storedNotification`` says when it is
///   on disk. There is one project, Errands, to choose as another target.
/// - `--quick-add-recovery=interrupt-details`: the same, and Errands has an empty section,
///   Market, and there is a label, home.
/// - `--quick-add-recovery=reopen`: the same database, as the last launch left it.
/// - `--quick-add-recovery=reopen-without-section` and `reopen-without-label`: the same
///   database, but Market or home was deleted meanwhile, as by another device: nothing in the
///   app reads the database before the deletion is in it. Tasks lose what was deleted, too.
@MainActor
public enum QuickAddRecoveryFixture {
    /// Posted once the task of a held save is stored. The UI tests repeat the name.
    nonisolated static let storedNotification = "dayline.fixture.quick-add-stored"

    /// The project of a launch with `interrupt`. The UI tests repeat its ID and name.
    private static let project = StructureCommand(
        .createProject("errands", name: "Errands", color: "#22c55e", parentID: nil, workspaceID: nil))

    /// What `interrupt-details` adds to the project. The UI tests repeat the IDs and names.
    private static let details = [
        StructureCommand(.createSection("market", projectID: "errands", name: "Market")),
        StructureCommand(.createLabel("home", name: "home", color: nil, workspaceID: nil)),
    ]

    private enum Mode: String {
        case interrupt
        case interruptDetails = "interrupt-details"
        case reopen
        case reopenWithoutSection = "reopen-without-section"
        case reopenWithoutLabel = "reopen-without-label"

        /// Starts without tasks and never confirms a new one.
        var interrupts: Bool { self == .interrupt || self == .interruptDetails }
    }

    /// The repository for every window of this launch; `nil` unless a launch argument asks for it.
    public static let repository: (any Repository)? = requested.map { makeRepository($0) }

    private static var requested: Mode? {
        let arguments = ProcessInfo.processInfo.arguments
        let option = "--quick-add-recovery="
        guard arguments.contains("--fixtures"), let argument = arguments.first(where: { $0.hasPrefix(option) })
        else { return nil }
        guard let mode = Mode(rawValue: String(argument.dropFirst(option.count))) else {
            fatalError("Unknown launch argument \(argument)")
        }
        return mode
    }

    /// Stops the launch when the database can't be opened. Sample data in its place would let a
    /// test pass or fail on the wrong tasks.
    private static func makeRepository(_ mode: Mode) -> any Repository {
        let folder = URL.applicationSupportDirectory.appending(path: "OpenTodo/Fixtures/QuickAddRecovery")
        do {
            if mode.interrupts, FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
            guard let url = URL(string: "https://quick-add.example.test"),
                let server = ServerConfiguration(baseURL: url)
            else { fatalError("The Quick Add recovery fixture has no server address") }
            let client = OpenTodoClient(
                server: server, transport: Offline(), auth: OpenTodoTokenAuth(token: OpenTodoAPI.Secret("fixture")),
                retryPolicy: .never)
            let live = try LiveRepository.open(
                databaseAt: folder.appending(path: "db.sqlite"), client: client,
                options: LiveRepository.Options(autoSync: false))
            switch mode {
            case .interrupt: addProject(to: live)
            case .interruptDetails: performAtOnce([project] + details, on: live)
            case .reopen: break
            case .reopenWithoutSection: performAtOnce([StructureCommand(.deleteSection("market"))], on: live)
            case .reopenWithoutLabel: performAtOnce([StructureCommand(.deleteLabel("home"))], on: live)
            }
            return WorkspaceScopedRepository(
                base: mode.interrupts ? UnansweredCreates(base: live) : live,
                selection: WorkspaceSelection(account: "quick-add-recovery", store: InMemoryWorkspaceChoiceStore()))
        } catch {
            fatalError("The Quick Add recovery fixture can't open its database: \(error)")
        }
    }

    /// On the account's repository itself: ``UnansweredCreates`` takes no structure changes.
    private static func addProject(to repository: LiveRepository) {
        Task {
            do {
                try await repository.perform(project)
            } catch {
                fatalError("The Quick Add recovery fixture can't add its project: \(error)")
            }
        }
    }

    /// Returns once `commands` are on disk, so no screen, stored draft or typed word is checked
    /// against the database before. The launch waits for it: the write needs no main actor.
    private static func performAtOnce(_ commands: [StructureCommand], on repository: LiveRepository) {
        let stored = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                for command in commands { try await repository.perform(command) }
            } catch StructureError.notFound {
                // Deleted already: the UI tests start the app again when a launch fails (issue #302).
            } catch {
                fatalError("The Quick Add recovery fixture can't change its database: \(error)")
            }
            stored.signal()
        }
        stored.wait()
    }

    private struct Offline: HTTPTransport {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
    }
}

/// Stores a new task and then never answers: the moment between the write and its confirmation,
/// held until the test ends the app. Everything else is `base`'s.
private struct UnansweredCreates: Repository {
    let base: any Repository

    func perform(_ command: Command) async throws -> CommandID {
        let id = try await base.perform(command)
        guard case .create = command else { return id }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(QuickAddRecoveryFixture.storedNotification as CFString), nil, nil, true)
        // Never resumed. The app ends here.
        await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
        return id
    }

    func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] {
        try await base.completionRevisions(of: ids)
    }
    func currentTask(_ id: TaskID) async throws -> TaskItem? { try await base.currentTask(id) }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func workspaces() -> AsyncStream<[Workspace]> { base.workspaces() }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { try await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        try await base.commandSyncStateSnapshot(id)
    }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
}
#endif
