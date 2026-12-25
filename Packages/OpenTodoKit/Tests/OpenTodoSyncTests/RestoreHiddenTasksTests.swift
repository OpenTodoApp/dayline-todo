import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Which tasks a delivered notification or a row on the Watch must not name any more after a server
/// restore (issue #81), and which are only missing. Synthetic data only.
@Suite("Tasks a server restore took out of sight (issue #81)")
struct RestoreHiddenTasksTests {
    /// The tasks in ``OwnerSetup``'s `reno`, the trashed one included.
    private static let lost: Set<TaskID> = ["open", "child", "old", "new", "theirs"]
    /// Those, one in a project that stays, and one this account never had.
    private static let asked = lost.union(["chore", "never-seen"])

    private func hidden(_ device: Device, among tasks: Set<TaskID> = asked) async throws -> Set<TaskID> {
        try await device.store.read { tx in try RestoreHiddenTasks.among(tasks, in: tx) }
    }

    @Test("An own project without a proof: all its tasks, also after Dismiss and relaunches", arguments: [false, true])
    func withheld(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite, asks: false)
        // The same IDs in another account, whose server was not restored.
        let other = try await OwnerSetup(sqlite: sqlite, asks: false)
        #expect(try await hidden(setup.device).isEmpty)
        setup.restore()

        await setup.sync()

        #expect(try await hidden(setup.device) == Self.lost)
        #expect(try await hidden(setup.device, among: ["open", "chore"]) == ["open"])
        #expect(try await hidden(setup.device, among: []).isEmpty)
        await other.sync()
        #expect(try await hidden(other.device).isEmpty)

        let notice = try #require(try await setup.notice())
        try await setup.device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }
        await setup.sync()
        #expect(try await hidden(setup.device) == Self.lost)
    }

    @Test("A project that is proven stays, and so does all that names its tasks")
    func proven() async throws {
        let setup = try await OwnerSetup()
        setup.restore()
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(try await hidden(setup.device).isEmpty)
    }

    @Test("Nothing is hidden while the restored server lists no memberships yet", arguments: [false, true])
    func undecided(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite, asks: false)
        setup.restore(memberships: nil)
        for _ in 0..<2 {
            await setup.sync()
            #expect(try await hidden(setup.device).isEmpty)
        }
        #expect(try await setup.restored().withheld.isEmpty)

        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        #expect(try await hidden(setup.device) == Self.lost)
    }

    /// Then the guard has forgotten the project, and only what is kept aside names the old tasks.
    @Test("Under another owner later, the old tasks stay hidden and those shown now do not")
    func otherOwner() async throws {
        let setup = try await OwnerSetup(asks: false)
        let shared = setup.server.backup()
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        #expect(try await hidden(setup.device) == Self.lost)

        setup.server.restore(shared, generation: "generation-3")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.device.store.task("theirs") != nil)
        #expect(try await setup.device.store.task("new") == nil)
        let now = try await hidden(setup.device)
        #expect(now.contains("new"))
        #expect(!now.contains("theirs"))
        #expect(!now.contains("chore"))
    }

    @Test("A former member's tasks: hidden after a restore, not after a revocation", arguments: [false, true])
    func formerMember(isRestored: Bool) async throws {
        let setup = try await OwnerSetup(asks: false)
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await setup.sync()
        if isRestored {
            setup.restore()
        } else {
            setup.server.update { $0.membershipObjects = [] }
        }

        await setup.sync()
        await setup.sync()

        #expect(try await setup.device.store.task("open") == nil)
        #expect(try await hidden(setup.device) == (isRestored ? Self.lost : []))
    }

    @Test("A task the server deleted is not one of them, also when a restore hid others")
    func deleted() async throws {
        let setup = try await OwnerSetup(asks: false)
        setup.restore()
        await setup.sync()
        setup.server.purge("task", "chore")
        await setup.sync()
        #expect(try await setup.device.store.task("chore") == nil)
        #expect(try await hidden(setup.device) == Self.lost)
    }
}
