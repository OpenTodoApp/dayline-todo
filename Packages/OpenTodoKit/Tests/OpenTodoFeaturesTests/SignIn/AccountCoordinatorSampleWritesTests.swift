import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

@MainActor
struct AccountCoordinatorSampleWritesTests {
    private func ready() async throws -> (AccountCoordinator, AccountCoordinator.Server, AccountCoordinator.Server) {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        try await waitUntil { servers.allSatisfy { $0.projects.count == 3 && $0.workspaces.count == 2 } }
        coordinator.setActive(true)
        return (coordinator, servers[0], servers[1])
    }

    private func fixture(_ server: AccountCoordinator.Server) throws -> FixtureRepository {
        try #require(server.repository.base as? FixtureRepository)
    }

    private func everything(_ server: AccountCoordinator.Server) async throws -> [TaskItem] {
        let repository = try fixture(server)
        var tasks = await repository.inboxSnapshot()
        for project in ["shared", "checklist", "planning"] as [ProjectID] {
            tasks += await repository.projectSnapshot(project)
        }
        return tasks
    }

    @Test("Adds go to the named owner, workspace and project only")
    func addsStayWithTheirOwner() async throws {
        let (coordinator, a, b) = try await ready()
        #expect(coordinator.isSample)
        try await coordinator.addSampleTask(
            title: " Team inbox ", to: Routed("team", owner: a.id), project: nil)
        try await coordinator.addSampleTask(
            title: "Into plan", to: Routed("team", owner: b.id), project: ProjectRef("planning", owner: b.id))
        try await coordinator.addSampleTask(
            title: "Personal", to: Routed(nil, owner: b.id), project: ProjectRef("checklist", owner: b.id))
        let tasksA = try await everything(a)
        let tasksB = try await everything(b)
        let inbox = try #require(tasksA.first { $0.title == "Team inbox" })
        #expect(inbox.workspaceID == "team" && inbox.projectID == nil)
        #expect(!tasksA.contains { $0.title == "Into plan" || $0.title == "Personal" })
        #expect(tasksB.first { $0.title == "Into plan" }?.projectID == "planning")
        #expect(tasksB.first { $0.title == "Personal" }?.projectID == "checklist")
        #expect(!tasksB.contains { $0.title == "Team inbox" })
        await coordinator.close()
    }

    @Test("Wrong owner, wrong workspace or a vanished destination is refused, never broadened")
    func refusesMismatchedDestinations() async throws {
        let (coordinator, a, b) = try await ready()
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(
                title: "x", to: Routed("team", owner: a.id), project: ProjectRef("planning", owner: b.id))
        }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(
                title: "x", to: Routed(nil, owner: a.id), project: ProjectRef("planning", owner: a.id))
        }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(title: "x", to: Routed("gone", owner: a.id), project: nil)
        }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(
                title: "x", to: Routed("team", owner: a.id), project: ProjectRef("missing", owner: a.id))
        }
        try await fixture(a).setArchived(true, of: "planning")
        try await waitUntil { coordinator.resolve(ProjectRef("planning", owner: a.id)) == nil }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(
                title: "x", to: Routed("team", owner: a.id), project: ProjectRef("planning", owner: a.id))
        }
        try await fixture(a).setWorkspaces([Workspace(id: "default", name: "Personal", isDefault: true)])
        try await waitUntil { a.workspaces.count == 1 }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(title: "x", to: Routed("team", owner: a.id), project: nil)
        }
        await #expect(throws: SampleWriteError.emptyTitle) {
            try await coordinator.addSampleTask(title: "  ", to: Routed(nil, owner: a.id), project: nil)
        }
        await #expect(throws: SampleWriteError.missingServer) {
            try await coordinator.addSampleTask(title: "x", to: Routed(nil, owner: .demo), project: nil)
        }
        #expect(!(try await everything(a)).contains { $0.title == "x" })
        #expect(!(try await everything(b)).contains { $0.title == "x" })
        await coordinator.close()
    }

    @Test("A removed workspace cannot redirect a task or project write to the default")
    func staleProjectWorkspace() async throws {
        let (coordinator, a, _) = try await ready()
        let repo = try fixture(a)
        await repo.setWorkspaces([Workspace(id: "default", name: "Personal", isDefault: true)])
        try await waitUntil { a.workspaces.count == 1 }
        await #expect(throws: SampleWriteError.missingDestination) {
            try await coordinator.addSampleTask(
                title: "x", to: Routed("default", owner: a.id), project: ProjectRef("planning", owner: a.id))
        }
        await #expect(throws: SampleWriteError.missingDestination) {
            _ = try await coordinator.completeSampleTask(TaskRef("two", owner: a.id), in: "default")
        }
        #expect(await repo.task("two")?.isCompleted == false)
        #expect(!(await repo.projectSnapshot("planning")).contains { $0.title == "x" })
        await coordinator.close()
    }

    @Test("Colliding task IDs complete and undo on their own account only")
    func collidingCompletions() async throws {
        let (coordinator, a, b) = try await ready()
        await #expect(throws: SampleWriteError.missingTask) {
            _ = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: "team")
        }
        let done = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        #expect(done.owner == a.id)
        #expect(try await fixture(a).task("one")?.isCompleted == true)
        #expect(try await fixture(b).task("one")?.isCompleted == false)
        await #expect(throws: SampleWriteError.alreadyCompleted) {
            _ = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        }
        // The same command routed to the other owner is stale, and changes nothing.
        await #expect(throws: SampleWriteError.staleAction) {
            try await coordinator.undoSampleCompletion(Routed(done.value, owner: b.id))
        }
        #expect(try await fixture(a).task("one")?.isCompleted == true)
        try await coordinator.undoSampleCompletion(done)
        #expect(try await fixture(a).task("one")?.isCompleted == false)
        await #expect(throws: SampleWriteError.staleAction) { try await coordinator.undoSampleCompletion(done) }
        await #expect(throws: SampleWriteError.staleAction) {
            try await coordinator.undoSampleCompletion(Routed(.generate(), owner: a.id))
        }
        await coordinator.close()
    }

    @Test("A completion becomes stale once its account is removed or the coordinator closes")
    func staleAfterRemoval() async throws {
        let (coordinator, a, b) = try await ready()
        let doneA = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        let doneB = try await coordinator.completeSampleTask(TaskRef("two", owner: b.id), in: "team")
        try await coordinator.undoSampleCompletion(doneA)
        let again = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        try await coordinator.undoSampleCompletion(again)
        try await coordinator.remove(a.id)
        await #expect(throws: SampleWriteError.missingServer) {
            _ = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        }
        await coordinator.close()
        await #expect(throws: SampleWriteError.closed) { try await coordinator.undoSampleCompletion(doneB) }
        #expect(try await fixture(b).task("two")?.isCompleted == true)
    }

    @Test("Permission loss refuses capture, edit and both undos without consuming them")
    func deniedWrites() async throws {
        let (coordinator, a, b) = try await ready()
        let repo = try fixture(a)
        let task = TaskRef("one", owner: a.id)
        let renamed = try await coordinator.renameSampleTask(task, in: nil, from: "Alpha · Launch", to: "Ship")
        let done = try await coordinator.completeSampleTask(task, in: nil)
        let before = await repo.pendingCommands()
        await repo.setTeam(Team(me: "user", memberships: [ProjectMembership(projectID: "shared", role: .viewer)]))
        let denied = CommandError.unsupported("one", .readOnlyProject)
        await #expect(throws: denied) { try await coordinator.undoSampleCompletion(done) }
        await #expect(throws: denied) { try await coordinator.undoSampleRename(renamed) }
        await #expect(throws: denied) {
            _ = try await coordinator.renameSampleTask(task, in: nil, from: "Ship", to: "Denied")
        }
        await #expect(throws: CommandError.self) {
            try await coordinator.addSampleTask(
                title: "Denied", to: WorkspaceRef(nil, owner: a.id), project: ProjectRef("shared", owner: a.id))
        }
        #expect(await repo.pendingCommands() == before)
        #expect(await repo.task("one")?.title == "Ship")
        #expect(await repo.task("one")?.isCompleted == true)
        await repo.setTeam(Team(me: "user", memberships: [ProjectMembership(projectID: "shared", role: .editor)]))
        try await coordinator.undoSampleCompletion(done)
        try await coordinator.undoSampleRename(renamed)
        #expect(await repo.task("one")?.title == "Alpha · Launch")
        #expect(await repo.task("one")?.isCompleted == false)
        #expect(try await fixture(b).pendingCommands().isEmpty)
        await coordinator.close()
    }

    @Test("Undo cannot reopen a task completed again elsewhere")
    func staleCompletion() async throws {
        let (coordinator, a, _) = try await ready()
        let repo = try fixture(a)
        let done = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        var changed = try #require(await repo.task("one"))
        changed.completedAt = Date(timeIntervalSince1970: 12345)
        await repo.receiveRevision(changed)
        await #expect(throws: SampleWriteError.staleAction) { try await coordinator.undoSampleCompletion(done) }
        #expect(await repo.task("one")?.completedAt == changed.completedAt)
        await coordinator.close()
    }

    @Test("Colliding task IDs are renamed, trimmed, and undone once on their own account only")
    func collidingRenames() async throws {
        let (coordinator, a, b) = try await ready()
        let (repoA, repoB) = (try fixture(a), try fixture(b))
        let done = try await coordinator.renameSampleTask(
            TaskRef("one", owner: a.id), in: nil, from: "Alpha · Launch", to: "  Ship it \n")
        #expect(done.owner == a.id)
        #expect(await repoA.task("one")?.title == "Ship it")
        #expect(await repoB.task("one")?.title == "Beta · Launch")
        await #expect(throws: SampleWriteError.staleAction) {
            try await coordinator.undoSampleRename(Routed(done.value, owner: b.id))
        }
        await #expect(throws: SampleWriteError.staleAction) {
            try await coordinator.undoSampleCompletion(done)
        }
        #expect(await repoA.task("one")?.title == "Ship it")
        try await coordinator.undoSampleRename(done)
        #expect(await repoA.task("one")?.title == "Alpha · Launch")
        #expect(await repoB.task("one")?.title == "Beta · Launch")
        await #expect(throws: SampleWriteError.staleAction) { try await coordinator.undoSampleRename(done) }
        await coordinator.close()
    }

    @Test("Stale, empty, unchanged and misplaced renames are refused and write nothing")
    func refusedRenames() async throws {
        let (coordinator, a, b) = try await ready()
        let repo = try fixture(a)
        let one = TaskRef("one", owner: a.id)
        let title = "Alpha · Launch"
        await #expect(throws: SampleWriteError.staleTitle) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: "Older", to: "x")
        }
        await #expect(throws: SampleWriteError.staleTitle) {
            _ = try await coordinator.renameSampleTask(
                TaskRef("one", owner: b.id), in: nil, from: title, to: "x")
        }
        await #expect(throws: SampleWriteError.emptyTitle) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: title, to: " \n ")
        }
        await #expect(throws: SampleWriteError.unchangedTitle) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: title, to: " \(title) ")
        }
        await #expect(throws: SampleWriteError.missingTask) {
            _ = try await coordinator.renameSampleTask(one, in: "team", from: title, to: "x")
        }
        await #expect(throws: SampleWriteError.missingDestination) {
            _ = try await coordinator.renameSampleTask(one, in: "gone", from: title, to: "x")
        }
        await #expect(throws: SampleWriteError.missingTask) {
            _ = try await coordinator.renameSampleTask(
                TaskRef("missing", owner: a.id), in: nil, from: title, to: "x")
        }
        await #expect(throws: SampleWriteError.missingServer) {
            _ = try await coordinator.renameSampleTask(
                TaskRef("one", owner: .demo), in: nil, from: title, to: "x")
        }
        #expect(await repo.task("one")?.title == title)
        #expect(try await fixture(b).task("one")?.title == "Beta · Launch")

        let task = try #require(await repo.task("one"))
        try await repo.perform(.delete(task))
        await #expect(throws: SampleWriteError.missingTask) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: title, to: "x")
        }
        await coordinator.close()
    }

    @Test("Undoing a rename never overwrites a later title, a move or a deletion")
    func renameUndoAfterChanges() async throws {
        let (coordinator, a, _) = try await ready()
        let repo = try fixture(a)
        let one = TaskRef("one", owner: a.id)
        let first = try await coordinator.renameSampleTask(one, in: nil, from: "Alpha · Launch", to: "B")
        let second = try await coordinator.renameSampleTask(one, in: nil, from: "B", to: "C")
        let third = try await coordinator.renameSampleTask(one, in: nil, from: "C", to: "B")
        // The title matches again, but newer renames come first.
        await #expect(throws: SampleWriteError.staleTitle) { try await coordinator.undoSampleRename(first) }
        #expect(await repo.task("one")?.title == "B")
        for rename in [third, second, first] { try await coordinator.undoSampleRename(rename) }
        #expect(await repo.task("one")?.title == "Alpha · Launch")

        let rename = try await coordinator.renameSampleTask(one, in: nil, from: "Alpha · Launch", to: "Mine")
        let mine = try #require(await repo.task("one"))
        var edited = mine
        edited.title = "Theirs"
        try await repo.perform(try #require(Command.update(mine, to: edited)))
        await #expect(throws: SampleWriteError.staleTitle) { try await coordinator.undoSampleRename(rename) }
        #expect(await repo.task("one")?.title == "Theirs")

        let two = TaskRef("two", owner: a.id)
        let moved = try await coordinator.renameSampleTask(two, in: "team", from: "Alpha · Plan", to: "Moved")
        let planned = try #require(await repo.task("two"))
        try await repo.perform(try #require(Command.move(planned, toProject: "shared")))
        await #expect(throws: SampleWriteError.missingTask) { try await coordinator.undoSampleRename(moved) }
        #expect(await repo.task("two")?.title == "Moved")

        let three = TaskRef("three", owner: a.id)
        let deleted = try await coordinator.renameSampleTask(three, in: nil, from: "Alpha · Inbox", to: "Gone")
        let inbox = try #require(await repo.task("three"))
        try await repo.perform(.delete(inbox))
        await #expect(throws: SampleWriteError.missingTask) { try await coordinator.undoSampleRename(deleted) }
        #expect(await repo.task("three")?.title == "Gone")
        await coordinator.close()
    }

    @Test("Renames and their undo need an active, attached, idle sample coordinator")
    func renameGuards() async throws {
        let (coordinator, a, b) = try await ready()
        let (repoA, repoB) = (try fixture(a), try fixture(b))
        let one = TaskRef("one", owner: a.id)
        let doneA = try await coordinator.renameSampleTask(one, in: nil, from: "Alpha · Launch", to: "A")
        let doneB = try await coordinator.renameSampleTask(
            TaskRef("one", owner: b.id), in: nil, from: "Beta · Launch", to: "B")

        coordinator.setActive(false)
        await #expect(throws: SampleWriteError.inactive) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: "A", to: "x")
        }
        await #expect(throws: SampleWriteError.inactive) { try await coordinator.undoSampleRename(doneA) }
        coordinator.setActive(true)

        coordinator.sampleWriteRunning = true
        await #expect(throws: SampleWriteError.busy) {
            _ = try await coordinator.renameSampleTask(one, in: nil, from: "A", to: "x")
        }
        await #expect(throws: SampleWriteError.busy) { try await coordinator.undoSampleRename(doneA) }
        coordinator.sampleWriteRunning = false
        #expect(await repoA.task("one")?.title == "A")

        try await coordinator.remove(a.id)
        await #expect(throws: SampleWriteError.missingServer) { try await coordinator.undoSampleRename(doneA) }
        await coordinator.close()
        await #expect(throws: SampleWriteError.closed) { try await coordinator.undoSampleRename(doneB) }
        await #expect(throws: SampleWriteError.closed) {
            _ = try await coordinator.renameSampleTask(
                TaskRef("one", owner: b.id), in: nil, from: "B", to: "x")
        }
        #expect(await repoA.task("one")?.title == "A")
        #expect(await repoB.task("one")?.title == "B")
    }

    @Test("A rename or undo still reading when the screen goes inactive writes nothing")
    func lateRename() async throws {
        let (coordinator, a, _) = try await ready()
        let repo = try fixture(a)
        let one = TaskRef("one", owner: a.id)
        let done = try await coordinator.renameSampleTask(one, in: nil, from: "Alpha · Launch", to: "A")

        let rename = Task { try await coordinator.renameSampleTask(one, in: nil, from: "A", to: "x") }
        while !coordinator.sampleWriteRunning { await Task.yield() }
        coordinator.setActive(false)
        await #expect(throws: SampleWriteError.inactive) { _ = try await rename.value }
        #expect(await repo.task("one")?.title == "A")

        coordinator.setActive(true)
        let undo = Task { try await coordinator.undoSampleRename(done) }
        while !coordinator.sampleWriteRunning { await Task.yield() }
        coordinator.setActive(false)
        await #expect(throws: SampleWriteError.inactive) { try await undo.value }
        #expect(await repo.task("one")?.title == "A")

        // The refused undo was not used up.
        coordinator.setActive(true)
        try await coordinator.undoSampleRename(done)
        #expect(await repo.task("one")?.title == "Alpha · Launch")
        await coordinator.close()
    }

    @Test("Writes need the foreground and a sample coordinator")
    func guards() async throws {
        let (coordinator, a, _) = try await ready()
        coordinator.setActive(false)
        await #expect(throws: SampleWriteError.inactive) {
            try await coordinator.addSampleTask(title: "x", to: Routed(nil, owner: a.id), project: nil)
        }
        await #expect(throws: SampleWriteError.inactive) {
            _ = try await coordinator.completeSampleTask(TaskRef("one", owner: a.id), in: nil)
        }
        await coordinator.close()

        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let stored = try manager.add(signInResult(access: nil)).account
        let real = try AccountCoordinator(manager: manager, transport: fixture.transport) { _, _, _ in
            OpenedRepository(repository: FixtureRepository())
        }
        real.setActive(true)
        #expect(!real.isSample)
        await #expect(throws: SampleWriteError.notSample) {
            try await real.addSampleTask(title: "x", to: Routed(nil, owner: .account(stored.id)), project: nil)
        }
        await #expect(throws: SampleWriteError.notSample) {
            _ = try await real.renameSampleTask(
                TaskRef("one", owner: .account(stored.id)), in: nil, from: "a", to: "b")
        }
        await #expect(throws: SampleWriteError.notSample) {
            try await real.undoSampleRename(Routed(.generate(), owner: .account(stored.id)))
        }
        await real.close()
    }
}
