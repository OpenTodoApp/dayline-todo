import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Two server restores in a row, the second one before the first pull is complete (issue #81). The
/// first restored server still lists the project as this account's own, the second one is from
/// before the sharing. What proves the project was read before the first restore and stays good
/// until it is read again, but only while every listing names the same owner. Synthetic data only.
@Suite("A second restore before the first pull is complete (issue #81)")
struct SecondRestoreTests {
    private static let all = OwnerSetup.contents.union(["offline"])

    /// An owner with two changes that only this device has, and the ID of the operation that
    /// created the project.
    private func makeSetup(sqlite: Bool = false) async throws -> (setup: OwnerSetup, created: String) {
        let setup = try await OwnerSetup(sqlite: sqlite)
        let created = try #require(setup.server.opID("project", "reno", "created_at"))
        #expect(try await setup.anchors()?.operations == ["reno": [created]])
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        return (setup, created)
    }

    /// The server comes back with everything it has now, the sharing included.
    private func restoreShared(
        _ setup: OwnerSetup, _ generation: String, listing: JSONValue? = OwnerSetup.membership()
    ) {
        setup.server.restore(setup.server.backup(), generation: generation)
        setup.server.update { $0.membershipObjects = listing.map { [$0] } }
    }

    private func checkIsBack(_ setup: OwnerSetup, queued: [OpID], since requests: Int) async throws {
        #expect(try await setup.present(Self.all) == Self.all)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(setup.server.values("task", "offline")["project_id"] == .string("reno"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.restored().withheld.isEmpty)
    }

    private func checkIsAside(_ setup: OwnerSetup, since requests: Int) async throws {
        #expect(try await setup.present(Self.all).isEmpty)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
    }

    // MARK: - Still the account's own

    @Test("One exchange with the first restored server does not cost the proof", arguments: [1, 1_000], [false, true])
    func provenAfterSecondRestore(pageSize: Int, membershipsLater: Bool) async throws {
        let (setup, created) = try await makeSetup()
        let queued = try await setup.outbox().map(\.id)
        let requests = setup.server.requests.count
        let reads = setup.server.reads.count
        restoreShared(setup, "generation-2", listing: membershipsLater ? nil : OwnerSetup.membership())
        setup.server.update { $0.pageSize = pageSize }
        await setup.sync(exchanges: 1)
        if membershipsLater {
            #expect(try await setup.anchors() == nil)
            setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
            await setup.sync(exchanges: 1)
        }
        // The project is confirmed, but its history was not read under this generation.
        #expect(try await setup.restored() == RestoredProjects())
        #expect(setup.server.reads.count == reads)
        let former = RestoredProjects.Former(owner: "account-a", anchors: [created])
        #expect(
            try await setup.anchors()
                == ProjectAnchors(generation: "generation-2", operations: [:], earlier: ["reno": former]))
        #expect(setup.sent(after: requests).isEmpty)

        setup.restore("generation-3")
        await setup.sync()

        #expect(setup.server.reads.dropFirst(reads).starts(with: ["members reno", "history reno"]))
        try await checkIsBack(setup, queued: queued, since: requests)
    }

    @Test("The same after several restores that list it, with the database of the app")
    func manyRestores() async throws {
        let (setup, _) = try await makeSetup(sqlite: true)
        let queued = try await setup.outbox().map(\.id)
        let requests = setup.server.requests.count
        for generation in ["generation-2", "generation-3", "generation-4"] {
            restoreShared(setup, generation)
            await setup.sync(exchanges: 1)
        }
        setup.restore("generation-5")
        await setup.sync()
        try await checkIsBack(setup, queued: queued, since: requests)
    }

    @Test("A project that came back because it is listed again keeps its proof likewise")
    func releasedByListing() async throws {
        let (setup, created) = try await makeSetup()
        let queued = try await setup.outbox().map(\.id)
        let requests = setup.server.requests.count
        let shared = setup.server.backup()
        // Runs that never read a history.
        let quiet = OwnerSetup(copying: setup, asks: false)
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await quiet.sync()
        #expect(try await setup.present(Self.all).isEmpty)

        setup.server.restore(shared, generation: "generation-3")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        await quiet.sync()
        #expect(try await setup.present(Self.all) == Self.all)
        #expect(try await setup.anchors()?.earlier?["reno"]?.anchors == [created])

        setup.restore("generation-4")
        await setup.sync()
        try await checkIsBack(setup, queued: queued, since: requests)
    }

    /// The answer that brings the project back also removes the other one, which had its ID until then.
    /// That is no deletion of the account's own.
    @Test(
        "A project that is listed again after another owner's with its ID keeps its proof for the next restore",
        arguments: [1, 1_000], [false, true])
    func releasedInPlaceOfAnother(pageSize: Int, sqlite: Bool) async throws {
        let (setup, created) = try await makeSetup(sqlite: sqlite)
        let queued = try await setup.outbox().map(\.id)
        let requests = setup.server.requests.count
        let shared = setup.server.backup()
        // Runs that never read a history.
        let quiet = OwnerSetup(copying: setup, asks: false)
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await quiet.sync()
        #expect(try await setup.present(Self.all).isEmpty)

        setup.server.write("project", "reno", "name", .string("Plan of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "foreign", "title", .string("Step of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "foreign", "project_id", .string("reno"), ts: 60, device: "device-of-b")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await quiet.sync()
        #expect(try await setup.device.project("reno")?.name == "Plan of the other")
        #expect(try await setup.anchors() == nil)

        setup.server.restore(shared, generation: "generation-3")
        setup.server.update {
            $0.membershipObjects = [OwnerSetup.membership()]
            $0.pageSize = pageSize
        }
        await quiet.sync()
        #expect(try await setup.present(Self.all.union(["foreign"])) == Self.all)
        #expect(try await setup.device.project("reno")?.name == "Plan")
        let former = RestoredProjects.Former(owner: "account-a", anchors: [created])
        #expect(
            try await setup.anchors()
                == ProjectAnchors(generation: "generation-3", operations: [:], earlier: ["reno": former]))

        setup.restore("generation-4")
        await setup.sync()
        try await checkIsBack(setup, queued: queued, since: requests)
        #expect(try await setup.present(["foreign"]).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "foreign" })
    }

    @Test("A marker for the project gives the proof up, also in the answer that lists it")
    func deletedWhileListed() async throws {
        let (setup, _) = try await makeSetup()
        restoreShared(setup, "generation-2")
        await setup.sync(exchanges: 1)
        #expect(try await setup.anchors()?.earlier != nil)
        setup.server.purge("project", "reno")
        await OwnerSetup(copying: setup, asks: false).sync()
        #expect(try await setup.anchors() == nil)
    }

    @Test("What is read under the first restored server takes the place of what was known before")
    func readAgain() async throws {
        let (setup, created) = try await makeSetup()
        restoreShared(setup, "generation-2")
        await setup.sync()
        #expect(
            try await setup.anchors() == ProjectAnchors(generation: "generation-2", operations: ["reno": [created]]))
    }

    // MARK: - In doubt

    enum Change: CaseIterable, Sendable {
        case editorOfAnother, viewerOfOwn, ownerWithAnotherID, ownerWithoutID

        var membership: JSONValue {
            switch self {
            case .editorOfAnother: OwnerSetup.membership(role: "editor", owner: "account-b")
            case .viewerOfOwn: OwnerSetup.membership(role: "viewer", owner: "account-a")
            case .ownerWithAnotherID: OwnerSetup.membership(owner: "account-b")
            case .ownerWithoutID: .object(["projectId": .string("reno"), "role": .string("owner")])
            }
        }
    }

    @Test("Another owner or role in between ends it for good, also if it is taken back", arguments: Change.allCases)
    func changedInBetween(change: Change) async throws {
        let (setup, _) = try await makeSetup()
        let quiet = OwnerSetup(copying: setup, asks: false)
        restoreShared(setup, "generation-2")
        await setup.sync(exchanges: 1)
        #expect(try await setup.anchors()?.earlier != nil)

        setup.server.update { $0.membershipObjects = [change.membership] }
        await quiet.sync()
        #expect(try await setup.anchors() == nil)
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        await quiet.sync()
        #expect(try await setup.anchors() == nil)

        setup.restore("generation-3")
        let requests = setup.server.requests.count
        for _ in 0..<2 { await setup.sync() }
        try await checkIsAside(setup, since: requests)
        #expect(try await setup.restored().withheld["reno"]?.former.anchors == [])
    }

    @Test("A copy that another client sent to the second restored server is not taken for the project")
    func sentAgain() async throws {
        let (setup, created) = try await makeSetup()
        restoreShared(setup, "generation-2")
        await setup.sync(exchanges: 1)

        setup.server.restore(FakeSyncServer.State(), generation: "generation-3")
        setup.server.write("project", "reno", "name", .string("Plan"), ts: 2)
        setup.server.write("project", "reno", "created_at", .number(1_773_000_000_000), ts: 2)
        setup.server.update { $0.membershipObjects = [] }
        let requests = setup.server.requests.count
        for _ in 0..<2 { await setup.sync() }

        try await checkIsAside(setup, since: requests)
        #expect(try await setup.restored().withheld["reno"]?.former.anchors == [created])
    }

    // MARK: - The record alone

    private static let former = RestoredProjects.Former(owner: "account-a", anchors: ["created"])

    private static func listing(role: String = "owner", owner: String = "account-a") -> SyncResponse.Membership {
        SyncResponse.Membership(projectId: "reno", role: role, ownerId: owner)
    }

    /// What is left of the anchors carried over to `generation-2` once an answer was reviewed.
    private func reviewed(
        _ memberships: [SyncResponse.Membership]?, purged: Set<String> = []
    ) async throws -> ProjectAnchors? {
        let store = InMemoryLocalStore(deviceID: "opentodo-apple:device-a")
        return try await store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.generation = "generation-2"
            try tx.setSyncCheckpoint(checkpoint)
            try ProjectAnchors.restart("generation-2", confirmed: ["reno": Self.former], in: tx)
            try ProjectAnchors.review(memberships, purged: purged, confirmed: [:], in: tx)
            return try ProjectAnchors.read(tx)
        }
    }

    @Test("Each answer either keeps what was carried over or gives it up")
    func review() async throws {
        let kept = ProjectAnchors(generation: "generation-2", operations: [:], earlier: ["reno": Self.former])
        #expect(try await reviewed([Self.listing()]) == kept)
        // It says nothing about owners.
        #expect(try await reviewed(nil) == kept)
        #expect(try await reviewed(nil, purged: ["other"]) == kept)

        #expect(try await reviewed([]) == nil)
        #expect(try await reviewed([Self.listing(role: "admin")]) == nil)
        #expect(try await reviewed([Self.listing(owner: "account-b")]) == nil)
        #expect(try await reviewed([Self.listing()], purged: ["reno"]) == nil)
        #expect(try await reviewed(nil, purged: ["reno"]) == nil)
    }

    @Test("Only the same owner uses it, and only until the history was read again")
    func creations() throws {
        var anchors = ProjectAnchors(generation: "generation-2", operations: [:], earlier: ["reno": Self.former])
        #expect(anchors.creations(of: "reno", owner: "account-a") == ["created"])
        #expect(anchors.creations(of: "reno", owner: "account-b").isEmpty)
        #expect(anchors.creations(of: "other", owner: "account-a").isEmpty)
        // The server had no such operation any more.
        anchors.operations["reno"] = []
        #expect(anchors.creations(of: "reno", owner: "account-a").isEmpty)

        // As the version before wrote it.
        let stored = Data(#"{"generation":"generation-1","operations":{"reno":["created"]}}"#.utf8)
        let older = try JSONDecoder().decode(ProjectAnchors.self, from: stored)
        #expect(older == ProjectAnchors(generation: "generation-1", operations: ["reno": ["created"]]))
    }
}
