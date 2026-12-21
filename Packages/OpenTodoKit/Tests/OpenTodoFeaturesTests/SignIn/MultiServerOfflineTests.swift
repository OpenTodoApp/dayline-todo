import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #61: two writable accounts on their own SQLite stores, both offline. Every ID (user,
/// task and command) is the same in both, so only the owning store can tell them apart.
@MainActor
@Suite("Multi-server offline writes")
struct MultiServerOfflineTests {
    private static let task: TaskID = "same-task"
    private static let creation: CommandID = "same-creation"
    private static let sharedEdit: CommandID = "same-edit"

    /// Opens the stored accounts as a launch does. Automatic sync is off and no sync target is
    /// attached, so no run can touch the queues while a test counts them.
    private func launch(_ fixture: AccountFixture) throws -> AccountCoordinator {
        let manager = AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: nil,
            transport: fixture.transport, dataDirectory: fixture.directory, allowsMultipleAccounts: true)
        return try AccountCoordinator(manager: manager, transport: fixture.transport) { stored, client, url in
            guard let url else { throw AccountCoordinator.Failure.storage }
            let user = stored.account.userID
            return OpenedRepository(
                repository: try LiveRepository.open(
                    databaseAt: url, client: client.requiringOrdinaryAccount(userID: user),
                    options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) }))
        }
    }

    /// Signs in to both servers and creates the same task ID, with the same command ID, in each.
    private func enrol(_ fixture: AccountFixture) async throws -> (AccountCoordinator, a: RouteOwner, b: RouteOwner) {
        let coordinator = try launch(fixture)
        try coordinator.connect(signInResult(access: nil))
        let a = try #require(coordinator.selected)
        try coordinator.connect(signInResult(access: nil, server: try ServerAddress(parsing: "b.example.test")))
        let b = try #require(coordinator.selected)
        try #require(a != b)
        for (owner, title) in [(a, "Alpha"), (b, "Beta")] {
            try await live(coordinator, owner).create(
                TaskDraft(title: title), taskID: Self.task, commandID: Self.creation, at: testNow)
        }
        return (coordinator, a, b)
    }

    private func server(_ coordinator: AccountCoordinator, _ owner: RouteOwner) throws -> AccountCoordinator.Server {
        try #require(coordinator.servers.first { $0.id == owner })
    }

    private func live(_ coordinator: AccountCoordinator, _ owner: RouteOwner) throws -> LiveRepository {
        try #require(try server(coordinator, owner).repository.base as? LiveRepository)
    }

    private func stored(_ coordinator: AccountCoordinator, _ owner: RouteOwner) async throws -> TaskItem {
        try #require(try await server(coordinator, owner).repository.currentTask(Self.task))
    }

    private func unsent(_ coordinator: AccountCoordinator, _ owner: RouteOwner) async throws -> Int {
        try await live(coordinator, owner).unsentChangeCount()
    }

    /// Edits the shared task ID through the account's own scoped repository, as a screen does.
    private func edit(
        _ coordinator: AccountCoordinator, _ owner: RouteOwner, id: CommandID = Self.sharedEdit,
        _ change: (inout TaskItem) -> Void
    ) async throws {
        let current = try await stored(coordinator, owner)
        var edited = current
        change(&edited)
        let command = try #require(Command.update(current, to: edited, id: id))
        #expect(try await server(coordinator, owner).repository.perform(command) == id)
    }

    @Test("Edits to one task ID and both queues survive relaunches, and unsent work blocks removal")
    func queuesSurviveRelaunch() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (first, a, b) = try await enrol(fixture)
        // B is selected throughout: a write to A must follow its owner, not the selection.
        try await edit(first, a) { $0.title = "Alpha edited" }
        #expect(try await unsent(first, a) == 2)
        #expect(try await unsent(first, b) == 1)
        #expect(try await stored(first, b).title == "Beta")
        try await edit(first, b) { $0.priority = 3 }
        await first.close()
        #expect(first.servers.isEmpty)

        let second = try launch(fixture)
        try #require(Set(second.servers.map(\.id)) == [a, b])
        let alpha = try await stored(second, a)
        let beta = try await stored(second, b)
        #expect(alpha.title == "Alpha edited")
        #expect(alpha.priority != 3)
        #expect(beta.title == "Beta")
        #expect(beta.priority == 3)
        let selected = second.selected
        for owner in [a, b] {
            #expect(try await unsent(second, owner) == 2)
            for command in [Self.creation, Self.sharedEdit] {
                #expect(try await live(second, owner).commandSyncStateSnapshot(command) == .pending)
            }
            await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await second.remove(owner) }
        }
        // A refused removal leaves both accounts open, selected as before and writable.
        #expect(Set(second.servers.map(\.id)) == [a, b])
        #expect(second.selected == selected)
        #expect(!second.busy)
        try await edit(second, a, id: "after-relaunch") { $0.notes = "Alpha only" }
        await second.close()

        let third = try launch(fixture)
        #expect(try await unsent(third, a) == 3)
        #expect(try await unsent(third, b) == 2)
        #expect(try await stored(third, a).notes == "Alpha only")
        #expect(try await stored(third, b) == beta)
        await third.close()
        #expect(fixture.transport.requests.isEmpty)
    }

    @Test("Undo drains only its own account's queue, which can then be removed without its neighbour")
    func undoStaysWithItsAccount() async throws {
        let fixture = AccountFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (first, a, b) = try await enrol(fixture)
        try await edit(first, a) { $0.title = "Alpha edited" }
        try await edit(first, b) { $0.title = "Beta edited" }
        let beta = try await stored(first, b)

        // Both accounts know this command ID; only A's change is taken back.
        try await server(first, a).repository.undo(Self.sharedEdit)
        #expect(try await stored(first, a).title == "Alpha")
        #expect(try await unsent(first, a) == 1)
        #expect(try await stored(first, b) == beta)
        #expect(try await unsent(first, b) == 2)
        await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await first.remove(a) }

        try await server(first, a).repository.undo(Self.creation)
        #expect(try await unsent(first, a) == 0)
        #expect(try await unsent(first, b) == 2)
        #expect(fixture.transport.requests.isEmpty)
        try await first.remove(a)
        #expect(first.servers.map(\.id) == [b])
        await #expect(throws: AccountCoordinator.Failure.pendingChanges) { try await first.remove(b) }
        await first.close()

        let second = try launch(fixture)
        #expect(second.servers.map(\.id) == [b])
        #expect(try await stored(second, b) == beta)
        #expect(try await unsent(second, b) == 2)
        await second.close()
    }
}
