import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodo

/// Issue #60: Siri and Shortcuts while two accounts hold the same workspace, project and task
/// IDs. What a shortcut stored for one account, or was asked while one was open or opening,
/// never reaches the other: it is refused, and nothing is stored in either. Every bridge is
/// the test's own, never the app's. Invented data in memory only.
@Suite("Siri and Shortcuts with two accounts (issue #60)")
@MainActor
struct SiriTwoAccountTests {
    private let a = Account("A")
    private let b = Account("B")
    private let bridge = QuickAddIntentBridge()

    init() async {
        bridge.isDeviceLocked = { false }
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await a.base.setOffline(true)
        await b.base.setOffline(true)
    }

    // MARK: Saved shortcuts of the other account

    @Test("A project picked in A stores nothing in B: not in its project with the same ID, not in its Inbox")
    func projectOfOtherAccount() async throws {
        open(b)
        await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: a.projectIdentifier) }
        // Stored by an earlier build: nothing says whose it is.
        await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: "p1") }
        await expectNothingWritten()

        open(a)
        let added = try await add(to: a.projectIdentifier)
        #expect(added.target.owner == a.owner)
        #expect(await a.base.pendingCommands().map(\.projectID) == ["p1"])
        #expect(await b.base.pendingCommands().isEmpty)
    }

    /// Add Task's project is optional: a query that drops it lets the shortcut run without one.
    @Test("A saved project keeps its identifier, without a name, when the open account does not have it")
    func savedProjectIsNeverDropped() async throws {
        let missing = ProjectRef("gone", owner: b.owner).intentIdentifier
        let stored = [a.projectIdentifier, "p1", missing, b.projectIdentifier]
        open(b)
        let saved = await ProjectEntityQuery.saved(stored, from: bridge)
        #expect(saved.map(\.id) == stored)
        #expect(saved.last?.name == "Project of B")
        #expect(saved.dropLast().allSatisfy { !$0.name.contains("Project of") })
        for entity in saved.dropLast() {
            await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: entity.id) }
        }
        await expectNothingWritten()
        // The picker still offers the open account's projects only.
        #expect(await ProjectEntityQuery.suggestions(from: bridge).map(\.id) == [b.projectIdentifier])
    }

    @Test("An archived project is refused; the task does not go to the Inbox instead")
    func archivedProject() async {
        open(a)
        await a.base.setArchived(true, of: "p1")
        await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: a.projectIdentifier) }
        await expectNothingWritten()
    }

    @Test("A task picked in A, or stored without its account, completes nothing in B")
    func taskOfOtherAccount() async throws {
        open(b)
        for identifier in [a.taskIdentifier, "t1", ""] {
            await #expect(throws: TaskIntentError.taskUnavailable) {
                try await CompleteTaskIntent.complete(identifier, through: bridge).outcome
            }
        }
        await expectNothingWritten()

        open(a)
        let (target, outcome) = try await CompleteTaskIntent.complete(a.taskIdentifier, through: bridge)
        #expect(target.owner == a.owner)
        #expect(CompletionReceipt(outcome, owner: target.owner)?.owner == a.owner)
        #expect(await a.base.task("t1")?.isCompleted == true)
        #expect(await b.base.pendingCommands().isEmpty)
    }

    /// Both accounts have a workspace `w2`; only A shows it.
    @Test("A task without a project goes into the open account's own chosen workspace")
    func sameWorkspaceIDs() async throws {
        let choices = InMemoryWorkspaceChoiceStore(["a": "w2", "b": "w1"])
        for (account, key, workspace) in [(a, "a", WorkspaceID("w2")), (b, "b", nil)] {
            let scoped = WorkspaceScopedRepository(
                base: account.base, selection: WorkspaceSelection(account: key, store: choices))
            bridge.follow(scoped, owner: account.owner)
            _ = try await add()
            #expect(await account.base.pendingCommands().map(\.createdTask?.workspaceID) == [workspace])
        }
    }

    // MARK: The account's data is still opening

    @Test("Started for a shortcut: it waits for the account's data and then uses it")
    func pendingStartup() async throws {
        startOpening()
        // The system resolves the stored project before the account's data is open.
        let early = try #require(await ProjectEntityQuery.saved([a.projectIdentifier], from: bridge).first)
        #expect(early.id == a.projectIdentifier)

        whileWaiting { finishOpening(a) }
        let added = try await add(to: early.id)
        #expect(added.target.owner == a.owner)
        #expect(added.projectName == "Project of A", "Named as the account has it, not as the early lookup")
    }

    @Test("Another server was chosen while the account was opening: nothing is stored in either")
    func switchDuringStartup() async throws {
        startOpening()
        whileWaiting {
            closePending()
            startOpening()
            finishOpening(b)
        }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add() }
        await expectNothingWritten()

        // Started now, it is meant for B.
        bridge.waitForAccount = nil
        #expect(try await add().target.owner == b.owner)
    }

    @Test("Signed out while the account was opening: Siri asks to sign in")
    func signOutDuringStartup() async {
        startOpening()
        whileWaiting { closePending() }
        await #expect(throws: TaskIntentError.signedOut) { try await add() }
    }

    @Test("A shortcut saved for A that starts while B opens is refused, whatever it names")
    func otherAccountOpens() async {
        startOpening()
        whileWaiting { finishOpening(b) }
        await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: a.projectIdentifier) }
        await #expect(throws: TaskIntentError.taskUnavailable) {
            try await CompleteTaskIntent.complete(a.taskIdentifier, through: bridge).outcome
        }
        await expectNothingWritten()
    }

    // MARK: The account changes while the intent runs

    @Test("B opens while Complete Task reads A's task: nothing is completed")
    func switchWhileCompleting() async throws {
        openInterrupted { open(b) }
        let (target, outcome) = try await CompleteTaskIntent.complete(a.taskIdentifier, through: bridge)
        #expect(outcome == .refused)
        #expect(target.owner == a.owner)
        #expect(!bridge.showsContent(of: target))
        await expectNothingWritten()
    }

    @Test("The account locks while Complete Task reads the task: nothing is completed")
    func lockWhileCompleting() async throws {
        openInterrupted { bridge.applyPrivacy(.locked("account-a")) }
        #expect(try await CompleteTaskIntent.complete(a.taskIdentifier, through: bridge).outcome == .refused)
        await expectNothingWritten()
    }

    @Test("B opens while Add Task looks up A's project: nothing is stored")
    func switchWhileAdding() async {
        openInterrupted { open(b) }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add(to: a.projectIdentifier) }
        await expectNothingWritten()
    }

    @Test("Once B is open, the answer to a task added in A names no project and no Inbox")
    func answerAfterSwitch() async throws {
        open(a)
        let inbox = try await add()
        let project = try await add(to: a.projectIdentifier)
        #expect(text(AddTaskIntent.answer(for: inbox, through: bridge)) == "Added “Buy milk” to the Inbox.")
        open(b)
        for added in [inbox, project] {
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Added “Buy milk”.")
        }
    }

    @Test("A write in A never starts B's sync")
    func syncAfterSwitch() async throws {
        final class CountingSync: IntentSync {
            let isAttached = true
            let calls = AsyncStream<Void>.makeStream()
            func refresh(manual: Bool) async { calls.continuation.yield() }
        }
        let sync = CountingSync()
        let intents = AppIntentBridge()
        intents.sync = sync
        open(a)
        let target = try #require(bridge.intentTarget)
        open(b)
        intents.syncAfterWrite(to: target, in: bridge)
        open(a)
        intents.syncAfterWrite(to: try #require(bridge.intentTarget), in: bridge)
        // Only the second write asked for one.
        var calls = sync.calls.stream.makeAsyncIterator()
        _ = await calls.next()
        sync.calls.continuation.finish()
        #expect(await calls.next() == nil)
    }

    #if os(iOS)
    @Test("New Task asked for in A never opens Quick Add on B")
    func quickAddRequest() {
        open(a)
        bridge.requestQuickAdd()
        #expect(bridge.consumeOpenRequest())
        #expect(!bridge.consumeOpenRequest(), "Only one window gets it")

        bridge.requestQuickAdd()
        open(b)
        #expect(!bridge.consumeOpenRequest())

        // The same account opened again, and one still opening at launch: it is kept.
        bridge.requestQuickAdd()
        bridge.follow(nil)
        open(b)
        #expect(bridge.consumeOpenRequest())
        bridge.follow(nil)
        startOpening()
        bridge.requestQuickAdd()
        finishOpening(a)
        #expect(bridge.consumeOpenRequest())
    }
    #endif

    // MARK: - Helpers

    /// An account whose IDs are the same as the other's.
    private struct Account {
        let owner: RouteOwner
        let base: FixtureRepository
        let taskIdentifier: String
        let projectIdentifier: String

        init(_ name: String) {
            owner = .account(AccountID(rawValue: "account-\(name.lowercased())"))
            base = FixtureRepository(
                projects: [Project(id: "p1", name: "Project of \(name)")],
                tasks: [TaskItem(id: "t1", title: "Task of \(name)", projectID: "p1", createdAt: Date())],
                workspaces: [
                    Workspace(id: "w1", name: "First", isDefault: true),
                    Workspace(id: "w2", name: "Second"),
                ])
            taskIdentifier = TaskRef("t1", owner: owner).intentIdentifier
            projectIdentifier = ProjectRef("p1", owner: owner).intentIdentifier
        }
    }

    private func open(_ account: Account) {
        bridge.follow(account.base, owner: account.owner)
    }

    /// Opens A on a repository that runs `change` when an intent reads from it.
    private func openInterrupted(_ change: @escaping @MainActor () -> Void) {
        bridge.follow(InterruptedRepository(a.base, change), owner: a.owner)
    }

    /// As `AppAccounts` reports a launch or a switch: no repository, and the data is pending.
    private func startOpening() {
        bridge.isAccountDataPending = { true }
        bridge.follow(nil)
    }

    private func finishOpening(_ account: Account) {
        bridge.isAccountDataPending = { false }
        open(account)
    }

    /// `AccountSession` closes an account whose data was still opening: nothing is pending.
    private func closePending() {
        bridge.isAccountDataPending = { false }
        bridge.follow(nil, owner: .demo)
    }

    /// Runs `change` once, while the next intent waits for the account's data.
    private func whileWaiting(_ change: @escaping @MainActor () -> Void) {
        var change: (@MainActor () -> Void)? = change
        bridge.waitForAccount = {
            change?()
            change = nil
        }
    }

    @discardableResult
    private func add(to project: String? = nil) async throws -> AddTaskIntent.Added {
        try await AddTaskIntent.add("Buy milk", to: project, due: nil, through: bridge)
    }

    private func expectNothingWritten(sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(await a.base.pendingCommands().isEmpty, sourceLocation: sourceLocation)
        #expect(await b.base.pendingCommands().isEmpty, sourceLocation: sourceLocation)
    }

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }
}

extension Command {
    /// The task a `create` stores.
    fileprivate var createdTask: TaskItem? {
        if case let .create(_, task) = self { task } else { nil }
    }

    fileprivate var projectID: ProjectID? { createdTask?.projectID }
}

/// `base`, whose first read runs `change` before it answers: the account changes while an
/// intent waits for the local copy.
final class InterruptedRepository: Repository {
    private let base: FixtureRepository
    private let replaced: Set<ProjectID>
    /// Tells the tasks that have the ID of an earlier one since a restore from that one. A test hands an
    /// ID over in the middle of a read.
    let marks: Mutex<[TaskID: String]>
    private let change: @MainActor () -> Void
    /// What a server restore has kept aside by now.
    let mark = Mutex(RestoreMark())

    /// - Parameters:
    ///   - replaced: Projects that another owner has since a server restore.
    ///   - marks: What tells the tasks that have the ID of an earlier one since a restore from that one.
    init(
        _ base: FixtureRepository, replaced: Set<ProjectID> = [], marks: [TaskID: String] = [:],
        _ change: @escaping @MainActor () -> Void = {}
    ) {
        self.base = base
        self.replaced = replaced
        self.marks = Mutex(marks)
        self.change = change
    }

    /// Refuses a replaced project unless the caller knows that it was chosen since, as the account's
    /// own repository does.
    func create(
        _ task: TaskItem, id: CommandID, chosenAt mark: RestoreMark, isKnown: Bool
    ) async throws -> CommandID {
        if let project = task.projectID, replaced.contains(project), mark == RestoreMark() {
            throw CommandError.unsupported(task.id, .readOnlyProject)
        }
        return try await base.create(task, id: id, chosenAt: mark, isKnown: isKnown)
    }

    func restoreMark() async throws -> RestoreMark { mark.withLock { $0 } }

    func namesakes() -> AsyncStream<[TaskID: TaskNamesake]> {
        let marks = marks.withLock { $0 }
        return AsyncStream { [base] continuation in
            Task {
                var namesakes: [TaskID: TaskNamesake] = [:]
                for (id, mark) in marks {
                    guard let task = try? await base.currentTask(id) else { continue }
                    namesakes[id] = TaskNamesake(mark: mark, task: task)
                }
                continuation.yield(namesakes)
                continuation.finish()
            }
        }
    }

    func isAnother(_ shown: ShownTask) async throws -> Bool {
        marks.withLock { $0[shown.id] } != shown.namesake
    }

    /// Refuses a change that was made on another task with the ID, as the account's own repository does.
    func perform(
        _ command: Command, for shown: ShownTask, ifUnchangedSince revision: CompletionRevision?
    ) async throws -> Bool {
        if try await isAnother(shown) { throw CommandError.taskNotFound(command.taskID) }
        _ = try await base.perform(command)
        return true
    }

    func perform(_ command: StructureCommand) async throws -> CommandID { try await base.perform(command) }

    /// Refuses what the user began for a replaced project before the restore, as the account's own
    /// repository does.
    func perform(
        _ command: StructureCommand, enteredFor project: ProjectID, at mark: RestoreMark
    ) async throws -> CommandID? {
        if replaced.contains(project), mark == RestoreMark() { return nil }
        return try await base.perform(command)
    }

    func currentTask(_ id: TaskID) async throws -> TaskItem? {
        await change()
        return try await base.currentTask(id)
    }

    func currentProjects() async throws -> [Project] {
        await change()
        return try await base.currentProjects()
    }

    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}
