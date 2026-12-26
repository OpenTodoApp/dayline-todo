import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #81: Siri and Shortcuts in an encrypted account, as the app connects it: the policy
/// stays unknown and only the session says that it is unlocked. The intents then change the
/// open account's own repository, and give the system nothing it could keep: no title in a
/// picker, a saved value or a reply. Every bridge is the test's own, never the app's. Invented
/// data in memory only; "MARKER" stands for what must not leave the app.
@Suite("Siri and Shortcuts in an encrypted account (issue #81)")
@MainActor
struct SiriEncryptedSessionTests {
    /// What the session and the device say at the moment.
    @MainActor
    private final class State {
        var unlocked = true
        var deviceLocked = false
        var screenLocked = false
    }

    private let state = State()
    private let bridge = QuickAddIntentBridge()
    private let base = FixtureRepository(
        projects: [
            Project(id: "own", name: "MARKER own", position: 1), Project(id: "team", name: "MARKER team", position: 2),
        ],
        tasks: [
            TaskItem(id: "t1", title: "MARKER one", createdAt: Date(), position: 1),
            TaskItem(id: "t2", title: "MARKER two", createdAt: Date(), position: 2),
            TaskItem(id: "t3", title: "MARKER shared", projectID: "team", createdAt: Date()),
        ])
    private let owner = RouteOwner.account(AccountID(rawValue: "account-a"))

    init() async throws {
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await base.setOffline(true)
        await base.setTeam(Team(me: "me", memberships: [ProjectMembership(projectID: "team", role: .owner)]))
        let state = self.state
        bridge.isDeviceLocked = { state.deviceLocked }
        bridge.isScreenLocked = { state.screenLocked }
        bridge.isInFront = { true }
        bridge.applyPrivacy(.unknown)
        bridge.follow(base, owner: owner)
        let (repository, owner) = (self.base, self.owner)
        // As `AccountSession.isUnlocked(for:)`: the open account's own repository only.
        bridge.isSessionUnlocked = { target in
            state.unlocked && target.owner == owner && target.repository.unscoped as AnyObject === repository
        }
    }

    // MARK: Unlocked

    @Test("Unlocked: Add Task stores in the open account and repeats nothing")
    func addWhileUnlocked() async throws {
        let due = Due.allDay(CalendarDay(year: 2026, month: 12, day: 24))
        let inbox = try await add(due: due)
        let project = try await add(to: "own")
        #expect(await base.pendingCommands().count == 2)
        #expect(project.draft.projectID == "own")
        for added in [inbox, project] {
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Task added.")
        }
        // Also when it is given after the account locked, or after another one opened.
        state.unlocked = false
        #expect(text(AddTaskIntent.answer(for: inbox, through: bridge)) == "Task added.")
        bridge.applyPrivacy(.legacy)
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: .account(AccountID(rawValue: "account-b")))
        #expect(text(AddTaskIntent.answer(for: project, through: bridge)) == "Task added.")
    }

    @Test("Unlocked: Complete Task asks which task and completes that one, once")
    func complete() async throws {
        var offered: [[String]] = []
        let identifier = try await choose { page in
            offered.append(page.rows.map(\.label))
            return .task("t2")
        }
        #expect(offered == [["MARKER one", "MARKER two"]], "Not the task of the shared project")
        #expect(identifier == TaskRef("t2", owner: owner).intentIdentifier)
        let (target, outcome) = try await CompleteTaskIntent.complete(identifier, through: bridge)
        #expect(CompletionReceipt(outcome, owner: target.owner)?.commands.count == 1)
        #expect(!bridge.showsContent(of: target), "So the result and its Reopen button name nothing")
        #expect(await base.task("t2")?.isCompleted == true)
        #expect(await base.task("t1")?.isCompleted == false)
    }

    @Test("More leads to the next page; Cancel, or an answer that names no task, completes nothing")
    func pages() async throws {
        for number in 3..<12 {
            let task = TaskItem(id: TaskID("more\(number)"), title: "MARKER \(number)", createdAt: Date())
            _ = try await base.perform(.create(id: .generate(), task: task))
        }
        let written = await base.pendingCommands().count
        var asked = 0
        await #expect(throws: TaskIntentError.nothingChosen) {
            try await choose { page in
                asked += 1
                return page.hasMore ? .more : nil
            }
        }
        #expect(asked == 2)
        #expect(await base.pendingCommands().count == written)
    }

    @Test("A task a shortcut saved is still confirmed on screen, alone, in every run")
    func savedTask() async throws {
        let saved = TaskRef("t1", owner: owner).intentIdentifier
        var offered: [String] = []
        let identifier = try await choose(saved: saved) { page in
            offered += page.rows.map(\.label)
            return page.rows.first.map { TaskChoicePage.Answer.task($0.id) }
        }
        #expect(offered == ["MARKER one"])
        #expect(identifier == saved)
        await #expect(throws: TaskIntentError.nothingChosen) { try await choose(saved: saved) { _ in nil } }

        // Of another account, or without one: never looked up, nothing is asked.
        let other = TaskRef("t1", owner: .account(AccountID(rawValue: "account-b"))).intentIdentifier
        for identifier in [other, "t1"] {
            await expectRefusal(.taskUnavailable, saved: identifier)
        }
        await expectRefusal(.notFound, saved: TaskRef("gone", owner: owner).intentIdentifier)
        await expectNothingWritten()
    }

    @Test("Shared projects are refused: Dayline would have to ask in a window")
    func sharedProject() async throws {
        await #expect(throws: AddTaskIntentError.notSaved) { try await add(to: "team") }
        let shared = TaskRef("t3", owner: owner).intentIdentifier
        let outcome = try await CompleteTaskIntent.complete(shared, through: bridge).outcome
        #expect(outcome == .asksInApp(title: "MARKER shared"))
        await expectNothingWritten()
    }

    // MARK: Nothing for the system to keep

    @Test("Unlocked or not, pickers list nothing and saved values hold no name")
    func pickers() async {
        let task = TaskRef("t1", owner: owner).intentIdentifier
        let project = ProjectRef("own", owner: owner).intentIdentifier
        for unlocked in [true, false] {
            state.unlocked = unlocked
            let offered = await TaskEntityQuery.choices(from: bridge) { _ in [TaskSummary(id: "t1", title: "MARKER")] }
            #expect(offered.isEmpty)
            #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
            let tasks = await TaskEntityQuery.saved([task, "t1"], from: bridge)
            #expect(tasks.map(\.id) == [task], "Kept, so that the run can ask about it")
            #expect(tasks.allSatisfy { !$0.title.contains("MARKER") && $0.projectName == nil && $0.accountName == nil })
            let projects = await ProjectEntityQuery.saved([project], from: bridge)
            #expect(projects.allSatisfy { !$0.name.contains("MARKER") })
        }
    }

    @Test("An unlocked session opens nothing else for the system: no content and no names")
    func nothingElse() throws {
        let target = try #require(bridge.intentTarget)
        #expect(bridge.allowsWrites(in: target))
        #expect(!bridge.showsContent(of: target))
        #expect(!bridge.mayNameProject(in: target))
        #expect(bridge.accountName(of: target) == nil)
        #expect(!bridge.privacy.allowsWrites(for: owner), "The policy itself stays closed")
        #if os(macOS)
        // Quick Entry is Dayline's own panel and asks the session too (QuickEntryEncryptedSessionTests).
        #expect(QuickEntryController.showsForm(for: target, in: bridge))
        #endif
    }

    // MARK: Refused

    @Test("A locked session, device or Mac screen refuses every write and shows no title")
    func locked() async throws {
        let locks: [@MainActor (State) -> Void] = [
            { $0.unlocked = false }, { $0.deviceLocked = true }, { $0.screenLocked = true },
        ]
        for lock in locks {
            (state.unlocked, state.deviceLocked, state.screenLocked) = (true, false, false)
            lock(state)
            await expectRefusedWrites()
        }
    }

    @Test("A policy that says locked, or names another account, refuses also while the session is unlocked")
    func policyWins() async throws {
        for policy in [IntegrationPrivacy.locked("account-a"), .unencrypted("account-b"), .locked("account-b")] {
            bridge.applyPrivacy(policy)
            await expectRefusedWrites()
        }
        // Without a session nothing says that it is unlocked.
        bridge.applyPrivacy(.unknown)
        bridge.isSessionUnlocked = nil
        await expectRefusedWrites()
    }

    @Test("Another repository of the same account is not the unlocked session's")
    func replacedRepository() async throws {
        let old = try #require(bridge.intentTarget)
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: owner)
        #expect(!bridge.allowsWrites(in: old))
        await expectRefusedWrites()
    }

    @Test("An ordinary account does not ask the session or the Mac's screen")
    func ordinaryAccount() async throws {
        (state.unlocked, state.screenLocked) = (false, true)
        for policy in [IntegrationPrivacy.legacy, .unencrypted("account-a")] {
            bridge.applyPrivacy(policy)
            let added = try await add(to: "team")
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Added “Buy milk” to MARKER team.")
        }
    }

    @Test("Only reported as encrypted: Add Task stores as before and repeats nothing, Complete Task shows no title")
    func reportedAccount() async throws {
        (state.unlocked, state.deviceLocked, state.screenLocked) = (false, true, true)
        bridge.applyPrivacy(.reported("account-a"))
        for project in [nil, "own", "team"] as [ProjectID?] {
            let added = try await add(to: project)
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Task added.")
        }
        #expect(await base.pendingCommands().count == 3)

        (state.deviceLocked, state.screenLocked) = (false, false)
        await expectRefusal(.accountUnavailable, saved: nil)
        await expectRefusal(.accountUnavailable, saved: TaskRef("t1", owner: owner).intentIdentifier)
        #expect(await base.pendingCommands().count == 3)
    }

    // MARK: Changes while an intent runs

    @Test("Launched for a shortcut: it waits until the session is verified, and is refused if it stays locked")
    func coldStart() async throws {
        state.unlocked = false
        var waits = 0
        bridge.waitForSession = { waits += 1 }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add() }
        #expect(waits == 1)

        bridge.waitForSession = { [state] in state.unlocked = true }
        _ = try await add()
        #expect(await base.pendingCommands().count == 1)

        // On a locked device there is nothing to wait for.
        (state.unlocked, state.deviceLocked) = (false, true)
        waits = 0
        bridge.waitForSession = { waits += 1 }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add() }
        #expect(waits == 0)
    }

    @Test("A lock or a switch while the question is open: the answer counts for nothing")
    func changeDuringQuestion() async throws {
        let changes: [@MainActor () -> Void] = [
            { state.unlocked = false }, { state.deviceLocked = true }, { state.screenLocked = true },
            { bridge.applyPrivacy(.locked("account-a")) },
            { bridge.follow(FixtureRepository(projects: [], tasks: []), owner: owner) },
        ]
        for change in changes {
            reset()
            await #expect(throws: TaskIntentError.accountUnavailable) {
                try await choose { _ in
                    change()
                    return .task("t1")
                }
            }
        }
        await expectNothingWritten()
    }

    @Test("A lock while the local copy is read: no title is shown and nothing is written")
    func changeDuringRead() async throws {
        let repository = InterruptedRepository(base) { [state] in state.unlocked = false }
        bridge.follow(repository, owner: owner)
        bridge.isSessionUnlocked = { [state] _ in state.unlocked }
        await expectRefusal(.accountUnavailable, saved: nil)
        state.unlocked = true
        await expectRefusal(.accountUnavailable, saved: TaskRef("t1", owner: owner).intentIdentifier)
        state.unlocked = true
        let task = TaskRef("t1", owner: owner).intentIdentifier
        #expect(try await CompleteTaskIntent.complete(task, through: bridge).outcome == .refused)
        state.unlocked = true
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add(to: "own") }
        await expectNothingWritten()
    }

    @Test("Reported as encrypted while Complete Task reads: it writes nothing, and says the same of every task")
    func reportedDuringRead() async throws {
        let base = FixtureRepository(
            projects: [Project(id: "own", name: "MARKER own")],
            tasks: [
                TaskItem(id: "open", title: "MARKER open", projectID: "own", createdAt: Date()),
                TaskItem(id: "step", title: "MARKER step", projectID: "own", parentID: "open", createdAt: Date()),
                TaskItem(id: "done", title: "MARKER done", completedAt: Date(), createdAt: Date()),
            ])
        await base.setOffline(true)
        var reads = 0
        let repository = InterruptedRepository(base) { [bridge] in
            reads += 1
            bridge.applyPrivacy(.reported("account-a"))
        }
        bridge.follow(repository, owner: owner)
        for id in ["open", "done", "gone"] as [TaskID] {
            let task = TaskRef(id, owner: owner).intentIdentifier
            // The shortcut's task was taken before the report, so nothing was chosen or asked.
            bridge.applyPrivacy(.legacy)
            #expect(try await CompleteTaskIntent.complete(task, through: bridge).outcome == .refused)
            let before = reads
            #expect(before > 0)
            // Reported before it starts: the task is not even looked up.
            await #expect(throws: TaskIntentError.accountUnavailable) {
                try await CompleteTaskIntent.complete(task, through: bridge).outcome
            }
            #expect(reads == before)
        }
        #expect(await base.pendingCommands().isEmpty)

        // Without the report the same task is completed, with its subtask.
        bridge.follow(base, owner: owner)
        bridge.applyPrivacy(.legacy)
        let task = TaskRef("open", owner: owner).intentIdentifier
        let outcome = try await CompleteTaskIntent.complete(task, through: bridge).outcome
        #expect(CompletionReceipt(outcome)?.commands.count == 2)
    }

    @Test("Reported as encrypted once Add Task has stored: its answer repeats nothing, also after a switch")
    func reportedBeforeAnswer() async throws {
        bridge.applyPrivacy(.legacy)
        let added = [try await add(), try await add(to: "own")]
        #expect(added.allSatisfy { !$0.withholdsContent })
        for added in added {
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)).contains("Buy milk"))
        }
        bridge.applyPrivacy(.reported("account-a"))
        for added in added {
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Task added.")
        }
        #expect(await base.pendingCommands().count == 2, "Both stay stored")

        // By now the policy speaks for the next account, and only the account list knows.
        bridge.isReportedAccount = { [owner] in $0 == owner }
        bridge.applyPrivacy(.legacy)
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: .account(AccountID(rawValue: "account-b")))
        for added in added {
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Task added.")
        }
        let next = try await AddTaskIntent.add("Buy milk", to: nil, due: nil, through: bridge)
        #expect(text(AddTaskIntent.answer(for: next, through: bridge)) == "Added “Buy milk” to the Inbox.")
    }

    // MARK: - Helpers

    private func reset() {
        (state.unlocked, state.deviceLocked, state.screenLocked) = (true, false, false)
        bridge.applyPrivacy(.unknown)
        bridge.follow(base, owner: owner)
    }

    private func add(to project: ProjectID? = nil, due: Due? = nil) async throws -> AddTaskIntent.Added {
        let identifier = project.map { ProjectRef($0, owner: owner).intentIdentifier }
        return try await AddTaskIntent.add("Buy milk", to: identifier, due: due, through: bridge)
    }

    @discardableResult
    private func choose(
        saved: String? = nil, ask: @MainActor (TaskChoicePage) async throws -> TaskChoicePage.Answer?
    ) async throws -> String {
        let target = try #require(bridge.intentTarget)
        return try await CompleteTaskIntent.choose(saved: saved, in: target, through: bridge, ask: ask)
    }

    /// Choosing a task fails with `error` before any title is shown.
    private func expectRefusal(
        _ error: TaskIntentError, saved: String?, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await #expect(throws: error, sourceLocation: sourceLocation) {
            try await choose(saved: saved) { _ in
                Issue.record("A title was shown", sourceLocation: sourceLocation)
                return nil
            }
        }
    }

    private func expectRefusedWrites(sourceLocation: SourceLocation = #_sourceLocation) async {
        let task = TaskRef("t1", owner: owner).intentIdentifier
        await #expect(throws: TaskIntentError.accountUnavailable, sourceLocation: sourceLocation) { try await add() }
        await #expect(throws: TaskIntentError.accountUnavailable, sourceLocation: sourceLocation) {
            try await CompleteTaskIntent.complete(task, through: bridge).outcome
        }
        await expectRefusal(.accountUnavailable, saved: nil, sourceLocation: sourceLocation)
        await expectRefusal(.accountUnavailable, saved: task, sourceLocation: sourceLocation)
        await expectNothingWritten(sourceLocation: sourceLocation)
    }

    private func expectNothingWritten(sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(await base.pendingCommands().isEmpty, sourceLocation: sourceLocation)
    }

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }
}
