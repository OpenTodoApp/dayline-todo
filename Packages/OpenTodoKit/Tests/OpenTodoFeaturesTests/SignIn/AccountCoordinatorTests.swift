import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

@MainActor
struct AccountCoordinatorTests {
    @Test func samplesKeepIdenticalIDsSeparate() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        try await waitUntil { servers.allSatisfy { $0.projects.count == 3 && $0.workspaces.count == 2 } }
        let a = servers[0]
        let b = servers[1]
        let ref = ProjectRef("shared", owner: a.id)
        try coordinator.select(b.id, workspace: "team")
        #expect(coordinator.resolve(ref) === a)
        #expect(b.workspace == "team")
        #expect(a.workspace == "default")
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.select(a.id, workspace: "gone") }
        #expect(coordinator.selected == b.id)
        for server in servers {
            var today = server.repository.today().makeAsyncIterator()
            let buckets = try #require(await today.next())
            #expect(buckets.all.map(\.title) == [server === a ? "Alpha · Launch" : "Beta · Plan"])
            var inbox = server.repository.inbox().makeAsyncIterator()
            let entries = try #require(await inbox.next())
            #expect(entries.map(\.title) == (server === a ? ["Alpha · Inbox"] : []))
            var stream = server.repository.project("shared").makeAsyncIterator()
            let tasks = try #require(await stream.next())
            #expect(tasks.first?.id == "one")
            #expect(tasks.first?.title == (server === a ? "Alpha · Launch" : "Beta · Launch"))
        }
        try await coordinator.remove(a.id)
        #expect(coordinator.resolve(ref) == nil)
        #expect(coordinator.resolve(ProjectRef("shared", owner: b.id)) === b)
        await coordinator.close()
        #expect(coordinator.servers.isEmpty)
    }

    @Test("Drop validation follows each account's workspace and rejects a stale target")
    func workspaceDrop() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        try await waitUntil { servers.allSatisfy { $0.workspaces.count == 2 && $0.projects.count == 3 } }
        let a = servers[0]
        let b = servers[1]
        let lists = TaskLists(repository: a.repository, owner: a.id)
        let personal = lists.ref("one")
        let team = lists.ref("two")
        let first = try #require(await lists.droppedTask([personal]))
        try coordinator.select(b.id, workspace: "team")
        #expect(await lists.droppedTask([personal]) == first)
        #expect(await lists.droppedTask([personal, team]) == nil)
        #expect(await lists.droppedTasks([personal, team]).isEmpty)
        #expect(await lists.droppedTasks([personal, TaskRef("one", owner: b.id)]).isEmpty)
        #expect(!(await lists.drop(first, onProject: "planning")))
        try coordinator.select(a.id, workspace: "team")
        #expect(await lists.droppedTask([personal]) == nil)
        let second = try #require(await lists.droppedTask([team]))
        #expect(!(await lists.drop(second, onProject: "shared")))
        #expect(!(await lists.drop(second, onProject: "missing")))
        let repository = try #require(a.repository.base as? FixtureRepository)
        await repository.setArchived(true, of: "planning")
        try await waitUntil { coordinator.resolve(ProjectRef("planning", owner: a.id)) == nil }
        #expect(coordinator.resolve(ProjectRef("planning", owner: b.id)) === b)
        #expect(await lists.droppedTask([team]) == nil)
        #expect(lists.undo.toast == nil)
        for server in servers {
            #expect(try await server.repository.currentTask("one")?.projectID == "shared")
            #expect(try await server.repository.currentTask("two")?.projectID == "planning")
        }
        await coordinator.close()
    }

    @Test("An offline completion and its undo stay with the original account after selection changes")
    func offlineOwnership() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        let a = servers[0]
        let b = servers[1]
        let repositoryA = try #require(a.repository.base as? FixtureRepository)
        let repositoryB = try #require(b.repository.base as? FixtureRepository)
        await repositoryA.setOffline(true)
        await repositoryB.setOffline(true)
        let listsA = TaskLists(repository: a.repository, owner: a.id, toastDuration: .seconds(60))
        let listsB = TaskLists(repository: b.repository, owner: b.id, toastDuration: .seconds(60))
        let storedA = SidebarItem.project("shared").stored(for: a.id)
        let storedB = SidebarItem.project("shared").stored(for: b.id)
        try coordinator.select(b.id)
        for (window, stored, title) in [(listsA, storedA, "Alpha · Launch"), (listsB, storedB, "Beta · Launch")] {
            let item = SidebarItem.restoring(stored, for: window.owner)
            try #require(item.item == .project("shared"))
            var tasks = window.repository.project("shared").makeAsyncIterator()
            let row = try #require(await tasks.next()?.first)
            #expect(row.id == "one")
            #expect(await window.storedTask(row.id)?.title == title)
        }
        let task = try #require(await listsA.storedTask("one"))
        try #require(await listsA.undo.complete(task, at: Date()))
        await listsB.undo.undo()
        #expect(await repositoryA.pendingCommands().map(\.taskID) == ["one"])
        #expect(await repositoryB.pendingCommands().isEmpty)
        #expect(await repositoryA.task("one")?.isCompleted == true)
        #expect(await repositoryB.task("one")?.isCompleted == false)
        await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await coordinator.remove(a.id) }
        #expect(coordinator.selected == b.id)
        await listsA.undo.undo()
        #expect(await repositoryA.pendingCommands().isEmpty)
        #expect(await repositoryA.task("one")?.isCompleted == false)
        try await coordinator.remove(a.id)
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.select(a.id) }
        #expect(SidebarItem.restoring(storedA, for: b.id).outcome == .rejectedOtherOwner)
        #expect(await listsB.droppedTask([listsA.ref("one")]) == nil)
        #expect(await repositoryB.pendingCommands().isEmpty)
        #expect(await repositoryB.task("one")?.isCompleted == false)
        await coordinator.close()
    }

    @Test func renewBackgroundAndRemovalAreIndependent() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let first = TargetLog()
        let second = TargetLog()
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { stored, _, _ in
            let log = stored.account.server == liveServer ? first : second
            return OpenedRepository(repository: FixtureRepository(), sync: log.target)
        }
        let a = signInResult(access: nil)
        let b = signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test"))
        try coordinator.connect(a)
        let owner = try #require(coordinator.selected)
        try coordinator.connect(b)
        let other = try #require(coordinator.selected)
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(a) }
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(b, renewing: owner) }
        #expect(throws: AccountCoordinator.Failure.capacity) {
            try coordinator.connect(signInResult(server: try ServerAddress(parsing: "c.example.test")))
        }
        await coordinator.refresh()
        #expect(first.refreshes == 0 && second.refreshes == 0)
        coordinator.setActive(true)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 1)
        coordinator.setActive(false)
        try coordinator.connect(a, renewing: owner)
        #expect(coordinator.selected == other)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 1)
        try await coordinator.remove(owner)
        #expect(first.cancels == 1 && second.cancels == 0)
        coordinator.setActive(true)
        await coordinator.refresh()
        #expect(first.refreshes == 1 && second.refreshes == 2)
        await coordinator.close()
        #expect(second.cancels == 1)
        #expect(manager.accounts.count == 1)
        #expect(throws: AccountCoordinator.Failure.busy) { try coordinator.connect(a) }
    }
}

extension AccountCoordinatorTests {
    @Test func oneFailedOpenCanRecoverWithoutReplacingItsNeighbour() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let a = try manager.add(signInResult(access: nil)).account
        let b = try manager.add(signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test"))).account
        var fail = true
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { stored, _, _ in
            if stored.id == a.id && fail { throw AccountCoordinator.Failure.storage }
            return OpenedRepository(repository: FixtureRepository())
        }
        let neighbour = try #require(coordinator.servers.first)
        #expect(neighbour.id == .account(b.id))
        let name = try #require(coordinator.unavailable.first)
        #expect(throws: AccountCoordinator.Failure.storage) { try coordinator.retry(name) }
        fail = false
        try coordinator.retry(name)
        #expect(coordinator.servers.count == 2)
        #expect(coordinator.servers.first === neighbour)
        #expect(coordinator.unavailable.isEmpty)
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.retry(name) }
        await coordinator.close()
    }

    @Test func refusesUnconfirmedIdentityAndProtectsUnsentChanges() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        let repository = FixtureRepository()
        let coordinator = try AccountCoordinator(manager: manager, transport: fixture.transport) { _, _, _ in
            OpenedRepository(repository: repository)
        }
        #expect(throws: AccountCoordinator.Failure.identity) { try coordinator.connect(signInResult(userID: nil)) }
        #expect(manager.accounts.isEmpty)
        try coordinator.connect(signInResult(access: nil))
        let owner = try #require(coordinator.selected)
        await repository.setOffline(true)
        try await repository.create(TaskDraft(title: "Unsynced"), taskID: "pending", at: Date())
        await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await coordinator.remove(owner) }
        #expect(coordinator.servers.first?.id == owner)
        #expect(manager.accounts.count == 1)
        await coordinator.close()
    }
}

extension AccountCoordinatorTests {
    @Test func separateDatabasesRetainCollidingTasksAcrossRestart() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        func launch() throws -> AccountCoordinator {
            let manager = AccountManager(
                registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
                transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
            return try AccountCoordinator(manager: manager, transport: fixture.transport) { account, client, url in
                guard let url else { throw AccountCoordinator.Failure.storage }
                return try OpenedRepository.live(databaseAt: url, client: client, userID: account.account.userID)
            }
        }

        let first = try launch()
        try first.connect(signInResult(access: nil))
        try first.connect(signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test")))
        try #require(first.servers.count == 2)
        for server in first.servers {
            try await server.repository.base.create(TaskDraft(title: server.name), taskID: "collision")
        }
        await first.close()
        // The shipping gate must leave both real local outboxes intact.
        let gated = fixture.manager()
        #expect(!gated.isStoreAvailable)
        #expect(gated.accounts.isEmpty)
        #expect(!gated.reloadStore())
        let second = try launch()
        try #require(second.servers.count == 2)
        for server in second.servers {
            var stream = server.repository.base.task("collision").makeAsyncIterator()
            let task = try #require(await stream.next())
            #expect(task?.title == server.name)
            await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await second.remove(server.id) }
        }
        await second.close()
    }
}
