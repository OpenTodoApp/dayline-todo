import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issues #54 and #61: unfinished work on two servers through ``AccountSession`` itself, on the
/// accounts' own SQLite stores. Both servers use the same user, project, task and command IDs.
/// The accounts are invented, nothing syncs and no request leaves the test.
/// `AccountSessionServersTests` covers colliding creations; `MultiServerOfflineTests` covers
/// edits and undo without a session, with both stores open at once.
@MainActor
@Suite("Account session: unfinished work on several servers")
struct AccountSessionServerWorkTests {
    private static let project: ProjectID = "same-project"
    private static let task: TaskID = "same-task"
    private static let edit: CommandID = "same-edit"

    /// The same launches and sign-ins as the session's other server tests.
    private let accounts = AccountSessionServersTests()

    private func live(_ session: AccountSession) throws -> LiveRepository {
        try #require(
            session.repository as? LiveRepository, "Open failed: \(String(describing: session.databaseUnavailable))")
    }

    private func stored(_ repository: any Repository) async throws -> TaskItem {
        try #require(try await repository.currentTask(Self.task))
    }

    private func projectName(_ repository: any Repository) async throws -> String? {
        try await repository.currentProjects().first { $0.id == Self.project }?.name
    }

    /// Creates the shared project ID and, in it, the shared task ID: two unsent changes.
    private func createWork(_ name: String, in repository: any Repository) async throws {
        try await repository.perform(
            StructureCommand(
                .createProject(Self.project, name: name, color: "#22c55e", parentID: nil, workspaceID: nil),
                id: "same-project-creation"))
        try await repository.create(
            TaskDraft(title: name, projectID: Self.project), taskID: Self.task, commandID: "same-creation", at: testNow)
    }

    private func retitle(_ title: String, in repository: any Repository) async throws {
        let current = try await stored(repository)
        var edited = current
        edited.title = title
        let command = try #require(Command.update(current, to: edited, id: Self.edit))
        try await repository.perform(command)
    }

    private func open(_ id: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: id)
        await session.waitUntilOpened()
        try #require(session.account?.id == id)
    }

    /// The first server's account, from its stored sign-in.
    private func launchOnFirstServer() throws -> (session: AccountSession, a: AccountID) {
        let a = accounts.manager().store(AccountSessionServersTests.resultA()).account.id
        return (accounts.launchOnDisk(), a)
    }

    private func addSecondServer(to session: AccountSession) async throws -> AccountID {
        try await session.addServer(AccountSessionServersTests.resultB())
        await session.waitUntilOpened()
        return try #require(session.account?.id)
    }

    @Test("Disabling multiple accounts and retrying leaves both offline queues intact", arguments: [false, true])
    func singleServerRollback(selectFirst: Bool) async throws {
        defer { accounts.cleanUp() }
        let fixture = accounts.fixture
        let file = LiveAccounts.registry(in: fixture.directory).fileURL
        func manager(multiple: Bool) -> AccountManager {
            AccountManager(
                registry: LiveAccounts.registry(in: fixture.directory),
                credentials: fixture.credentials, presenter: nil, transport: fixture.transport,
                dataDirectory: fixture.directory.appendingPathComponent("Accounts", isDirectory: true),
                allowsMultipleAccounts: multiple)
        }

        // Keep only value snapshots across launches. Never inspect a repository retained
        // from the original session when checking what the next session recovered.
        func enqueue(_ name: String, on session: AccountSession) async throws -> [PendingOp] {
            let repository = try live(session)
            try await createWork(name, in: repository)
            try await retitle(name + " edited", in: repository)
            let queue = try await repository.store.pendingOps(.all, limit: nil)
            try #require(!queue.isEmpty)
            return queue
        }
        let first = manager(multiple: true)
        let a = first.store(AccountSessionServersTests.resultA()).account.id
        let b: AccountID
        let alpha: [PendingOp]
        let beta: [PendingOp]
        do {
            let session = accounts.launchOnDisk(using: first)
            await session.waitUntilOpened()
            alpha = try await enqueue("Alpha", on: session)
            b = try await addSecondServer(to: session)
            beta = try await enqueue("Beta", on: session)
            if selectFirst {
                try await open(a, in: session)
                // A selected account alone does not mean its SQLite file reopened.
                let reopened = try live(session)
                #expect(try await reopened.store.pendingOps(.all, limit: nil) == alpha)
            }
        }
        let saved = try Data(contentsOf: file)
        do {
            let disabled = accounts.launchOnDisk(using: manager(multiple: false))
            #expect(disabled.storageNotice == .storeUnavailable)
            await disabled.retryStorage()
            #expect(disabled.storageNotice == .storeUnavailable)
            #expect(disabled.account == nil)
            #expect(disabled.repository == nil)
            #expect(!disabled.canAddServer)
            #expect(try Data(contentsOf: file) == saved)
            #expect(try accounts.token(of: a) == "ot_token-a")
            #expect(try accounts.token(of: b) == "ot_token-b")
        }
        let restored = accounts.launchOnDisk(using: manager(multiple: true))
        await restored.waitUntilOpened()
        try #require(restored.account?.id == (selectFirst ? a : b))
        #expect(restored.enrolledAccounts.map(\.id) == [a, b])
        for (id, name, queue) in [(a, "Alpha", alpha), (b, "Beta", beta)] {
            if restored.account?.id != id { try await open(id, in: restored) }
            let repository = try live(restored)
            #expect(try await stored(repository).title == name + " edited")
            #expect(try await projectName(repository) == name)
            #expect(try await repository.store.pendingOps(.all, limit: nil) == queue)
            #expect(try await repository.commandSyncStateSnapshot(Self.edit) == .pending)
        }
        #expect(fixture.transport.requests.isEmpty)
    }

    @Test("Late undo and edits from a closed server's window change only that server, also after a relaunch")
    func lateActions() async throws {
        defer { accounts.cleanUp() }
        let (session, a) = try launchOnFirstServer()
        let stale = try live(session)
        try await createWork("Alpha", in: stale)
        try await retitle("Alpha edited", in: stale)

        let b = try await addSecondServer(to: session)
        let current = try live(session)
        try await createWork("Beta", in: current)
        try await retitle("Beta edited", in: current)
        let beta = try await stored(current)

        // The window of A acts after B opened. Both servers know this command ID.
        try await stale.undo(Self.edit)
        try await stale.perform(StructureCommand(.editProject(Self.project, name: "Alpha renamed", color: nil)))
        #expect(try await stored(current) == beta)
        #expect(try await projectName(current) == "Beta")
        #expect(try await current.unsentChangeCount() == 3)
        #expect(try await current.commandSyncStateSnapshot(Self.edit) == .pending)

        /// What `session`, with A open, shows of both servers. Leaves B open.
        func check(_ session: AccountSession) async throws {
            let first = try live(session)
            #expect(try await stored(first).title == "Alpha")
            #expect(try await stored(first).projectID == Self.project)
            #expect(try await projectName(first) == "Alpha renamed")
            #expect(try await first.unsentChangeCount() == 3)
            #expect(try await first.commandSyncStateSnapshot(Self.edit) != .pending)
            try await open(b, in: session)
            let second = try live(session)
            #expect(try await stored(second) == beta)
            #expect(try await projectName(second) == "Beta")
            #expect(try await second.unsentChangeCount() == 3)
            #expect(try await second.commandSyncStateSnapshot(Self.edit) == .pending)
        }
        try await open(a, in: session)
        try await check(session)
        try await open(a, in: session)

        let next = accounts.launchOnDisk()
        try #require(next.account?.id == a)
        try await check(next)
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    @Test("Text typed in an open task is kept by the server it was typed on, and never fills the other's same task")
    func typedText() async throws {
        defer { accounts.cleanUp() }
        var runs: [Task<Void, Never>] = []
        defer { for run in runs { run.cancel() } }
        /// The shared task's detail on screen, as a window of the open account shows it.
        func openDetail(_ session: AccountSession) async throws -> TaskDetailModel {
            let drafts = try #require(session.taskEditDrafts)
            let lists = TaskLists(repository: try #require(session.repository), editDrafts: drafts)
            let detail = lists.detailModel(Self.task)
            runs.append(Task { await detail.run() })
            try #require(await eventually { detail.phase == .loaded })
            return detail
        }
        func create(_ title: String, in session: AccountSession) async throws {
            try await live(session).create(
                TaskDraft(title: title), taskID: Self.task, commandID: "same-creation", at: testNow)
        }

        let (session, a) = try launchOnFirstServer()
        try await create("Alpha", in: session)
        let onA = try await openDetail(session)
        onA.titleDraft = "Alpha typed"
        onA.subtaskDraft = "Alpha step"

        let b = try await addSecondServer(to: session)
        try await create("Beta", in: session)
        let onB = try await openDetail(session)
        #expect(onB.titleDraft == "Beta")
        #expect(onB.subtaskDraft.isEmpty)
        onB.titleDraft = "Beta typed"
        onB.subtaskDraft = "Beta step"

        // A's window is still there and saves once more while B is open.
        onA.titleDraft = "Alpha late"
        await onA.commitTitle()
        #expect(try await stored(live(session)).title == "Beta")
        #expect(onB.titleDraft == "Beta typed")

        try await open(a, in: session)
        #expect(try await stored(live(session)).title == "Alpha late")
        #expect(try await live(session).unsentChangeCount() == 3)

        let next = accounts.launchOnDisk()
        try #require(next.account?.id == a)
        let againOnA = try await openDetail(next)
        #expect(await eventually { againOnA.subtaskDraft == "Alpha step" })
        try await open(b, in: next)
        #expect(try await stored(live(next)).title == "Beta typed")
        #expect(try await live(next).unsentChangeCount() == 2)
        let againOnB = try await openDetail(next)
        #expect(await eventually { againOnB.subtaskDraft == "Beta step" })
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    @Test("Each server comes back in its own workspace, although workspace, project and task IDs are the same")
    func workspaces() async throws {
        defer { accounts.cleanUp() }
        let choices = InMemoryWorkspaceChoiceStore()
        /// The open account's lists, scoped as the app does it: the choice is under the account's ID.
        func scoped(_ session: AccountSession) throws -> WorkspaceScopedRepository {
            WorkspaceScopedRepository(
                base: try #require(session.repository),
                selection: WorkspaceSelection(account: try #require(session.account).id.rawValue, store: choices))
        }
        /// The directory that a sync would have left in the account's database.
        func storeWorkspaces(for id: AccountID) async throws {
            let directory = try JSONEncoder().encode([
                Workspace(id: "personal", name: "Personal", isDefault: true), Workspace(id: "side", name: "Side"),
            ])
            let url = try #require(accounts.manager().databaseURL(for: id))
            try await LiveRepository.openStore(at: url).write { tx in
                try tx.setSyncMetadata(directory, for: "workspaces")
            }
        }
        func check(_ session: AccountSession, workspace: WorkspaceID, project: String) async throws {
            let lists = try scoped(session)
            #expect(try await lists.currentScope().current == workspace)
            #expect(try await lists.currentProjects().map(\.name) == [project])
        }

        let (session, a) = try launchOnFirstServer()
        try await storeWorkspaces(for: a)
        let onA = try scoped(session)
        onA.selection.choose("side")
        try await createWork("Alpha", in: onA)
        try await check(session, workspace: "side", project: "Alpha")

        let b = try await addSecondServer(to: session)
        try await storeWorkspaces(for: b)
        try await createWork("Beta", in: scoped(session))
        try await check(session, workspace: "personal", project: "Beta")

        // A choice made late in A's window is A's.
        onA.selection.choose("personal")
        onA.selection.choose("side")
        try await check(session, workspace: "personal", project: "Beta")
        try await open(a, in: session)
        try await check(session, workspace: "side", project: "Alpha")

        let next = accounts.launchOnDisk()
        try #require(next.account?.id == a)
        try await check(next, workspace: "side", project: "Alpha")
        try await open(b, in: next)
        try await check(next, workspace: "personal", project: "Beta")
        #expect(accounts.fixture.transport.requests.isEmpty)
    }
}

extension AccountSessionServerWorkTests {
    @Test("The regular combined list searches two SQLite stores with equal IDs without switching or syncing")
    func combinedServerSearch() async throws {
        defer { accounts.cleanUp() }
        var first = AccountSessionServersTests.resultA()
        var second = AccountSessionServersTests.resultB()
        first.account.encryptionEnabled = false
        second.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account
        let session = accounts.launchOnDisk()
        try await createWork("Workshop Alpha", in: live(session))
        try await session.addServer(second)
        await session.waitUntilOpened()
        let b = try #require(session.account)
        try await createWork("Workshop Beta", in: live(session))
        try #require(session.canShowCombinedLists)

        var cached: CombinedServer?
        await session.followCombinedList(.search("Workshop"), on: a) { cached = $0 }
        let source = try #require(cached?.sources.first)
        #expect(source.id == WorkspaceRef(nil, owner: .account(a.id)))
        #expect(source.tasks.map(\.title) == ["Workshop Alpha"])
        #expect(cached?.isLive == false)
        #expect(session.account?.id == b.id)

        var current: CombinedServer?
        let observation = Task {
            await session.followCombinedList(.search("Workshop"), on: b) { current = $0 }
        }
        defer { observation.cancel() }
        #expect(await eventually { current?.sources.first?.tasks.first?.title == "Workshop Beta" })
        #expect(current?.isLive == true)
        #expect(current?.sources.first?.id == WorkspaceRef(nil, owner: .account(b.id)))
        try await retitle("Workshop revised", in: live(session))
        #expect(await eventually { current?.sources.first?.tasks.first?.title == "Workshop revised" })
        observation.cancel()
        await observation.value
        #expect(try await live(session).unsentChangeCount() == 3)
        #expect(source.tasks.first?.title == "Workshop Alpha")

        var changed = a
        changed.account.userID = "another"
        await session.followCombinedList(.inbox, on: changed) { cached = $0 }
        #expect(cached?.isUnavailable == true)
        let relaunched = accounts.launchOnDisk()
        await relaunched.followCombinedList(.search("Workshop"), on: a) { cached = $0 }
        #expect(cached?.sources.first?.tasks.map(\.title) == ["Workshop Alpha"])
        #expect(accounts.fixture.transport.requests.isEmpty)
    }
}

extension AccountSessionServerWorkTests {
    /// Seed the rows a sync would leave behind, without a creation command in either outbox.
    private func seedRow(_ title: String, on account: StoredAccount, list: CombinedTaskList) async throws {
        let today = CalendarDay(Date(), in: .current)
        var row = TaskItem(id: Self.task, title: title, createdAt: testNow)
        switch list {
        case .today: row.due = .allDay(today.adding(days: -1))
        case .upcoming: row.due = .allDay(today.adding(days: 3))
        case .assigned:
            row.projectID = Self.project
            row.assigneeID = "user-1"
        case .inbox, .search: break
        }
        let item = row
        let project = Project(id: Self.project, name: "Shared")
        let store = try LiveRepository.openStore(at: #require(accounts.manager().databaseURL(for: account.id)))
        try await store.write { tx in
            try tx.upsertProject(project)
            try tx.upsertTask(item)
        }
        try store.closeForUpgrade()
    }

    @Test(
        "Opening a cached row, editing, completing and undoing affects only the originating server",
        arguments: [CombinedTaskList.inbox, .today, .upcoming, .assigned, .search("Workshop")])
    func combinedTaskActions(list: CombinedTaskList) async throws {
        defer { accounts.cleanUp() }
        var first = AccountSessionServersTests.resultA()
        var second = AccountSessionServersTests.resultB()
        first.account.encryptionEnabled = false
        second.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account
        let session = accounts.launchOnDisk()
        try await seedRow("Workshop Alpha", on: a, list: list)
        try await session.addServer(second)
        await session.waitUntilOpened()
        let b = try #require(session.account)
        try await seedRow("Workshop Beta", on: b, list: list)
        let untouched = try await stored(live(session))

        var results: [RouteOwner: CombinedServer] = [:]
        let observation = Task {
            await session.followCombinedLists(list, servers: [a, b]) { results[$0] = $1 }
        }
        defer { observation.cancel() }
        try #require(await eventually { results.count == 2 })
        observation.cancel()
        await observation.value
        let alpha = try #require(results[.account(a.id)])
        let beta = try #require(results[.account(b.id)])
        #expect(!alpha.isLive && beta.isLive)
        #expect(beta.sources.first?.tasks.map(\.title) == ["Workshop Beta"])
        let source = try #require(alpha.sources.first)
        #expect(source.tasks.map(\.title) == ["Workshop Alpha"])
        let row = try #require(source.tasks.first)
        try #require(row.id == untouched.id)
        try #require(session.account?.id == b.id)
        guard case let .account(destination) = source.id.owner else {
            Issue.record("A combined row must identify an account")
            return
        }

        // Resolve the row through the newly opened repository, as the detail screen does.
        try await open(destination, in: session)
        let repository = try live(session)
        let lists = TaskLists(repository: repository, owner: source.id.owner)
        let detail = lists.detailModel(row.id)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        try #require(detail.titleDraft == row.title)
        detail.titleDraft = "Workshop revised"
        if list == .assigned {
            // The account loses its editor role while the title field is active. The
            // screen still has the old permissions, so the write itself must check.
            let store = try LiveRepository.openStore(at: #require(accounts.manager().databaseURL(for: a.id)))
            func changeRole(to role: ProjectRole) async throws {
                let membership = ProjectMembership(projectID: Self.project, role: role, ownerID: "other")
                let data = try JSONEncoder().encode([membership])
                try await store.write { try $0.setSyncMetadata(data, for: "memberships") }
            }
            try await changeRole(to: .viewer)
            await detail.commitTitle()
            await detail.toggleCompletion()
            #expect(detail.titleDraft == "Workshop revised")
            #expect(try await stored(repository).title == "Workshop Alpha")
            #expect(try await !stored(repository).isCompleted)
            #expect(try await repository.unsentChangeCount() == 0)
            try await changeRole(to: .editor)
            try store.closeForUpgrade()
        }
        await detail.commitTitle()
        await detail.commitTitle()
        #expect(try await stored(repository).title == "Workshop revised")
        #expect(try await repository.unsentChangeCount() == 1)
        await detail.toggleCompletion()
        #expect(try await stored(repository).isCompleted)
        await lists.undo.undo()
        #expect(try await !stored(repository).isCompleted)
        #expect(try await repository.unsentChangeCount() == 1)
        detailRun.cancel()
        await detailRun.value

        try await open(b.id, in: session)
        let next = accounts.launchOnDisk()
        try #require(next.account?.id == b.id)
        #expect(try await stored(live(next)) == untouched)
        #expect(try await live(next).unsentChangeCount() == 0)
        try await open(a.id, in: next)
        let saved = try await stored(live(next))
        #expect(saved.title == "Workshop revised")
        #expect(!saved.isCompleted)
        #expect(try await live(next).unsentChangeCount() == 1)
        #expect(accounts.fixture.transport.requests.isEmpty)
    }
}
