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
        await real.close()
    }
}
