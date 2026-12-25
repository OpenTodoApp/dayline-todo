import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The owner's decision about a project that this account owned last and that a server restore left
/// without a proof (issue #81): it is kept on the device, not sent and not deleted, for good. So
/// neither a purge marker nor a membership of somebody else's project with the same ID ends it, and
/// what the server has under that ID stays apart from it. Synthetic data only.
@Suite("A withheld project outlives purge markers and other memberships (issue #81)")
struct WithheldProjectProtectionTests {
    /// What is kept aside of `reno`, as it is stored.
    private func stock(_ setup: OwnerSetup) async throws -> [Data] {
        var parts: [Data] = []
        for key in try await setup.restored().withheld["reno"]?.parts ?? [] {
            parts.append(try #require(try await setup.metadata(key)))
        }
        return parts
    }

    /// How many changes the notice of issue #299 calls lost.
    private func lostChanges(_ setup: OwnerSetup) async throws -> Int {
        try await setup.device.store.read { tx in try PurgedUnsentChanges.count(tx) }
    }

    /// The restored server has nothing of the account, and nothing proves a project.
    private func restoreEmpty(_ setup: OwnerSetup) {
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
    }

    // MARK: - Purge markers

    @Test(
        "Markers for parts and for the whole project delete nothing of it, also after Dismiss and relaunches",
        arguments: [false, true], [1, 1_000])
    func purgedLater(sqlite: Bool, pageSize: Int) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        let queued = try await setup.outbox().map(\.id)
        restoreEmpty(setup)
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count
        await setup.sync()
        let kept = try await stock(setup)
        #expect(kept.count == 1)
        let notice = try #require(try await setup.notice())

        setup.server.purge("task", "open")
        await setup.sync()
        #expect(try await stock(setup) == kept)
        #expect(try await setup.notice() == notice)
        try await setup.device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }
        for (kind, id) in [("section", "phase"), ("comment", "remark"), ("project", "reno")] {
            setup.server.purge(kind, id)
            // Two relaunches: the second one has seen the marker before.
            for _ in 0..<2 { await setup.sync() }
            #expect(try await stock(setup) == kept, "\(kind)")
            #expect(try await setup.notice() == nil)
            #expect(try await setup.present(OwnerSetup.contents.union(["offline"])).isEmpty)
        }
        let count = try await setup.device.store.read { tx in try RestoreAccessLoss.withheldChangeCount(tx) }
        #expect(count == 2)
        #expect(try await lostChanges(setup) == 0)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })

        // A backup from before the markers has the project, and proves it.
        setup.restore("generation-3")
        await setup.sync()
        let all = OwnerSetup.contents.union(["offline"])
        #expect(try await setup.present(all) == all)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.restored().withheld.isEmpty)
    }

    @Test(
        "A marker in the pull after the restore sets the project aside instead of deleting it",
        arguments: [1, 1_000], [false, true])
    func purgedInPull(pageSize: Int, listsMemberships: Bool) async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        setup.restore(memberships: listsMemberships ? [] : nil)
        setup.server.purge("project", "reno", withTaskMarkers: true)
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count

        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.present().isEmpty)
        #expect(try await setup.present(["home", "chore"]) == ["home", "chore"])
        #expect(try await stock(setup).count == 1)
        #expect(try await setup.restored().withheld["reno"]?.changes == 1)
        #expect(try await lostChanges(setup) == 0)
        #expect(setup.mentioned(after: requests).isEmpty)
        let notice = try #require(try await setup.notice())
        #expect(notice.hasUnconfirmedOwnership)
        #expect(!notice.hasRemovedProjects)

        setup.restore("generation-3")
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
    }

    @Test(
        "Before the memberships are listed, a marker for one part keeps the whole project aside",
        arguments: [("task", "old"), ("section", "phase"), ("comment", "remark")])
    func partPurgedBeforeMemberships(kind: String, id: String) async throws {
        let setup = try await OwnerSetup()
        setup.restore(memberships: nil)
        setup.server.purge(kind, id)
        let requests = setup.server.requests.count

        await setup.sync()
        #expect(try await setup.present().isEmpty)
        #expect(try await stock(setup).count == 1)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
        #expect(setup.mentioned(after: requests).isEmpty)

        // Once the server names this account as the owner, the deletion is an ordinary one.
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents.subtracting([id]))
        #expect(setup.server.values(kind, id).isEmpty)
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.restored() == RestoredProjects())
    }

    /// Reads from `server` and deletes the project once its history was read.
    private struct PurgingSource: ProjectOwnershipSource {
        var server: FakeSyncServer

        func members(of project: ProjectID) async throws -> ProjectMembersAnswer {
            try await server.members(of: project)
        }

        func history(of project: ProjectID, before: Int64?) async throws -> ProjectHistoryPage {
            let page = try await server.history(of: project, before: before)
            server.purge("project", project.rawValue, withTaskMarkers: true)
            return page
        }
    }

    @Test("A marker on any page after the proof voids it", arguments: [1, 3, 1_000])
    func purgedAfterProof(pageSize: Int) async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        setup.restore()
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count
        let reads = setup.server.reads.count
        var configuration = SyncEngineConfiguration.tests
        configuration.maximumExchangesPerRun = 10_000

        await setup.sync(ownership: PurgingSource(server: setup.server), configuration: configuration)
        #expect(Array(setup.server.reads.dropFirst(reads)) == ["members reno", "history reno"])
        await setup.sync()

        #expect(try await setup.present().isEmpty)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await stock(setup).count == 1)
        #expect(try await setup.restored().withheld["reno"]?.changes == 1)
        #expect(try await lostChanges(setup) == 0)

        setup.restore("generation-3")
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
    }

    enum Before: CaseIterable, Sendable { case noRestore, provenPersonal, listedAsShared }

    @Test("A confirmed project that the server deletes goes as ever", arguments: Before.allCases)
    func ordinaryDeletion(before: Before) async throws {
        let setup = try await OwnerSetup()
        switch before {
        case .noRestore: break
        case .provenPersonal: setup.restore()
        case .listedAsShared: setup.server.restore(setup.server.backup(), generation: "generation-2")
        }
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)

        setup.server.purge("project", "reno", withTaskMarkers: true)
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()

        #expect(try await setup.present(["reno", "open", "old", "new", "theirs"]).isEmpty)
        #expect(try await setup.restored() == RestoredProjects())
        #expect(try await setup.notice() == nil)
    }

    // MARK: - Memberships that prove nothing

    enum Listing: CaseIterable, Sendable {
        case editorOfAnother, viewerOfAnother, viewerOfOwn

        var membership: JSONValue {
            switch self {
            case .editorOfAnother: OwnerSetup.membership(role: "editor", owner: "account-b")
            case .viewerOfAnother: OwnerSetup.membership(role: "viewer", owner: "account-b")
            case .viewerOfOwn: OwnerSetup.membership(role: "viewer", owner: "account-a")
            }
        }
    }

    @Test(
        "Listed with another owner or role, only the server's project is shown, and nothing of the old one is sent",
        arguments: Listing.allCases, [false, true])
    func listedForAnother(listing: Listing, membershipsLater: Bool) async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        try await setup.device.edit("chore", .projectID, JSONCoding.encode("reno"))
        let queued = try await setup.outbox().map(\.id)
        let shared = setup.server.backup()
        setup.server.restore(shared, generation: "generation-2")
        setup.server.write("task", "foreign", "title", .string("Step of the owner"), ts: 60, device: "device-of-b")
        setup.server.write("task", "foreign", "project_id", .string("reno"), ts: 60, device: "device-of-b")
        setup.server.write("section", "foreign-phase", "name", .string("Phase"), ts: 60, device: "device-of-b")
        setup.server.write("section", "foreign-phase", "project_id", .string("reno"), ts: 60, device: "device-of-b")
        let requests = setup.server.requests.count
        if membershipsLater {
            setup.server.update { $0.membershipObjects = nil }
            await setup.sync()
        }
        setup.server.update { $0.membershipObjects = [listing.membership] }

        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.device.project("reno")?.name == "Plan")
        #expect(try await setup.device.store.task("foreign")?.projectID == "reno")
        #expect(try await setup.device.store.task("open")?.title == "Step open")
        #expect(try await setup.device.store.task("offline") == nil)
        #expect(try await setup.device.store.task("chore")?.projectID == "home")
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        #expect(try await setup.outbox().isEmpty)
        let kept = try await stock(setup)
        #expect(kept.count == 1)
        #expect(try await setup.restored().withheld["reno"]?.changes == 3)
        let notice = try #require(try await setup.notice())
        #expect(notice.hasUnconfirmedOwnership)
        #expect(!notice.hasRemovedProjects)

        // The access to that project ends: it goes whole, what is kept aside doesn't. Under this
        // generation the ID stands for another project, so nothing is asked about it either.
        let reads = setup.server.reads.count
        setup.server.update { $0.membershipObjects = [] }
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.present(OwnerSetup.contents.union(["foreign", "foreign-phase"])).isEmpty)
        #expect(try await stock(setup) == kept)
        #expect(try await setup.notice() == notice)
        #expect(setup.server.reads.count == reads)
        #expect(setup.mentioned(after: requests).isEmpty)

        // The next backup lists it as this account's own again.
        setup.server.restore(shared, generation: "generation-3")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        await setup.sync()
        let all = OwnerSetup.contents.union(["offline"])
        #expect(try await setup.present(all) == all)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(setup.server.values("task", "chore")["project_id"] == .string("reno"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.notice() == nil)
    }

    @Test("What waits for the withheld project is not sent to somebody else's with the same ID")
    func waitingChanges() async throws {
        let setup = try await OwnerSetup()
        restoreEmpty(setup)
        await setup.sync()
        try await setup.device.createTask("later", title: "Created later", projectID: "reno")
        let queued = try await setup.outbox().map(\.id)
        setup.server.write("project", "reno", "name", .string("Plan of the other"), ts: 60, device: "device-of-b")
        setup.server.update { $0.membershipObjects = [Listing.editorOfAnother.membership] }
        let requests = setup.server.requests.count

        await setup.sync()
        #expect(try await setup.device.project("reno")?.name == "Plan of the other")
        #expect(try await setup.device.store.task("later") == nil)
        #expect(try await setup.outbox().isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "later" })
        #expect(try await stock(setup).count == 2)
        #expect(try await setup.restored().withheld["reno"]?.changes == 1)

        // What the user adds to the project that is shown goes there.
        try await setup.device.createTask("theirs-now", title: "For the other", projectID: "reno")
        await setup.sync()
        #expect(setup.server.values("task", "theirs-now")["project_id"] == .string("reno"))

        // With the proof the waiting task goes to the account's own project, the other one doesn't.
        setup.restore("generation-3")
        for _ in 0..<2 { await setup.sync() }
        let all = OwnerSetup.contents.union(["later"])
        #expect(try await setup.present(all.union(["theirs-now"])) == all)
        #expect(setup.server.values("task", "later")["project_id"] == .string("reno"))
        #expect(!setup.server.ids("task").contains("theirs-now"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
    }

    @Test(
        "After a deletion or another owner, only a further restore brings the project back",
        arguments: [false, true])
    func onlyAnotherRestore(isPurged: Bool) async throws {
        let setup = try await OwnerSetup()
        let shared = setup.server.backup()
        restoreEmpty(setup)
        await setup.sync()
        let kept = try await stock(setup)
        try await setup.device.createTask("later", title: "Created later", projectID: "reno")
        let requests = setup.server.requests.count
        if isPurged {
            setup.server.purge("project", "reno")
        } else {
            setup.server.write("project", "reno", "name", .string("Plan of the other"), ts: 60, device: "device-of-b")
            setup.server.update { $0.membershipObjects = [Listing.editorOfAnother.membership] }
        }
        await setup.sync()

        // Under the same generation a listing as the owner is about the other project.
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        for _ in 0..<2 { await setup.sync() }
        #expect(try await stock(setup).first == kept.first)
        // The task that waited for the old project is aside with it now.
        #expect(try await stock(setup).count == 2)
        #expect(try await setup.outbox().isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "later" })
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)

        setup.server.restore(shared, generation: "generation-3")
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "later")["project_id"] == .string("reno"))
        #expect(try await setup.restored().withheld.isEmpty)
        #expect(try await setup.notice() == nil)
    }

    // MARK: - Parts

    @Test("A task that another device moves into the withheld project is kept with its unsent changes")
    func joinedTask() async throws {
        let setup = try await OwnerSetup()
        restoreEmpty(setup)
        await setup.sync()
        let kept = try await stock(setup)
        try await setup.device.edit("chore", .title, JSONCoding.encode("Chore, edited"))
        let queued = try await setup.outbox().map(\.id)
        let requests = setup.server.requests.count
        setup.server.write("task", "chore", "project_id", .string("reno"), ts: 60)

        await setup.sync()
        #expect(try await setup.present(["home", "chore"]) == ["home"])
        #expect(try await lostChanges(setup) == 0)
        #expect(try await setup.outbox().isEmpty)
        #expect(setup.sent(after: requests).isEmpty)
        #expect(try await stock(setup).count == 2)
        #expect(try await stock(setup).first == kept.first)
        #expect(try await setup.restored().withheld["reno"]?.changes == 1)

        setup.restore("generation-3")
        await setup.sync()
        #expect(try await setup.present(["home", "chore"]) == ["home", "chore"])
        #expect(setup.server.values("task", "chore")["title"] == .string("Chore, edited"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
    }
}
