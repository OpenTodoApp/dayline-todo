import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// How the protection of a withheld project ends (issue #81). While it lasts, changes can wait by the
/// ID of an item that is kept aside, without naming a project. When the server lists another project
/// under the same ID, they go aside before anything of that one arrives, and nothing of either ends
/// up in the other. The tests look at every request. Synthetic data only.
@Suite("Nothing that waits for a withheld project reaches another one with its ID (issue #81)")
struct WithheldProjectReleaseTests {
    private static let null = Data("null".utf8)
    private static let own = OwnerSetup.membership()
    private static let another = OwnerSetup.membership(role: "editor", owner: "account-b")

    /// `reno` is kept aside, and the restored server has nothing of it. `shared` is a backup from
    /// before, with the project. `spare` is a private task.
    private func withheld(sqlite: Bool = false) async throws -> (setup: OwnerSetup, shared: FakeSyncServer.State) {
        let setup = try await OwnerSetup(sqlite: sqlite)
        try await setup.device.createTask("spare", title: "Spare", projectID: "home")
        await setup.sync()
        let shared = setup.server.backup()
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        try #require(try await setup.present().isEmpty)
        try #require(try await setup.outbox().isEmpty)
        try #require(try await parts(setup).count == 1)
        return (setup, shared)
    }

    /// Account B has a project with the ID of the withheld one, and this account may edit it.
    /// None of its texts is one that ``OwnerSetup`` uses.
    private func shareAnother(_ setup: OwnerSetup) {
        for (entity, id, field, value) in [
            ("project", "reno", "name", "Plan of the other"),
            ("task", "open", "title", "Step of account B"), ("task", "open", "project_id", "reno"),
            ("section", "phase", "name", "Phase of the other"), ("section", "phase", "project_id", "reno"),
            ("task", "foreign", "title", "Substep of the other"), ("task", "foreign", "parent_id", "open"),
        ] {
            setup.server.write(entity, id, field, .string(value), ts: 60, device: "device-of-b")
        }
        setup.server.update { $0.membershipObjects = [Self.another] }
    }

    /// Changes as old Undo steps queue them, about what is kept aside: none names a project.
    private func queueOldChanges(_ setup: OwnerSetup) async throws -> Set<OpID> {
        let device = setup.device
        let deleted = JSONCoding.encode(OwnerSetup.trashedAt)
        // This one writes a row too.
        try await device.edit("open", .labels, JSONCoding.encode(["errand"]))
        let changes: [(entity: EntityRef, field: String, value: Data)] = [
            (.task("old"), "deleted_at", Self.null),
            (.task("theirs"), "deleted_at", deleted),
            (.section("phase"), "name", JSONCoding.encode("Phase, before")),
            (.comment("remark"), "body", JSONCoding.encode("Remark, before")),
            (EntityRef(kind: "note", id: "paper"), "title", JSONCoding.encode("Paper, before")),
            (.project("reno"), "name", JSONCoding.encode("Plan, before")),
            // New items below it, at any depth.
            (.comment("reply"), "task_id", JSONCoding.encode("open")),
            (.comment("reply"), "body", JSONCoding.encode("Reply, before")),
            (.task("below"), "title", JSONCoding.encode("Below")),
            (.task("below"), "parent_id", JSONCoding.encode("open")),
            (.task("below-below"), "title", JSONCoding.encode("Below that")),
            (.task("below-below"), "parent_id", JSONCoding.encode("below")),
            (.reminder("bell"), "task_id", JSONCoding.encode("theirs")),
        ]
        for change in changes { try await device.op(change.entity, change.field, change.value) }
        // A private task on its way into the project.
        try await device.edit("chore", .sectionID, JSONCoding.encode("phase"))
        // One command that brings an item of the project back and deletes its private copy.
        let now = device.clock.now
        try await device.store.write { tx in
            _ = try tx.enqueue(
                [
                    LocalOp(entity: .task("child"), field: "deleted_at", value: Self.null),
                    LocalOp(entity: .task("spare"), field: "deleted_at", value: deleted),
                ], commandID: .generate(), now: now)
        }
        let queued = try await setup.outbox()
        try #require(queued.count == changes.count + 4)
        return Set(queued.map(\.id))
    }

    // MARK: - What there is

    /// What the tests read of a part that is kept aside (``WithheldProjects``).
    private struct Part: Decodable, Equatable {
        struct Change: Decodable, Equatable { var id: OpID }

        var registers: [FieldRegister]
        var changes: [Change]

        var changeIDs: Set<OpID> { Set(changes.map(\.id)) }
    }

    private func parts(_ setup: OwnerSetup) async throws -> [Part] {
        var parts: [Part] = []
        for key in try await setup.restored().withheld["reno"]?.parts ?? [] {
            let data = try #require(try await setup.metadata(key))
            parts.append(try JSONDecoder().decode(Part.self, from: data))
        }
        return parts
    }

    private func guarded(_ setup: OwnerSetup) async throws -> [String: Set<String>]? {
        try await setup.device.store.read { tx in try RestoreAccessGuard.read(tx).projects["reno"] }
    }

    private func outboxIDs(_ setup: OwnerSetup) async throws -> Set<OpID> {
        Set(try await setup.outbox().map(\.id))
    }

    /// The ops of each request after the first `requests`, as `entity/id/field`.
    private func uploads(_ setup: OwnerSetup, after requests: Int) -> [[String]] {
        setup.server.requests.dropFirst(requests).map { request in
            request.ops.map { op in "\(op.entity)/\(op.entityId)/\(op.field)" }
        }
    }

    // MARK: - Another project under the ID

    @Test(
        "Another owner's project gets nothing that waits by ID, over all pages and relaunches, and takes new changes",
        arguments: [false, true], [1, 1_000])
    func listedForAnother(sqlite: Bool, pageSize: Int) async throws {
        let (setup, _) = try await withheld(sqlite: sqlite)
        let first = try await parts(setup)
        let queued = try await queueOldChanges(setup)
        let commands = Set(try await setup.outbox().compactMap(\.commandID)).count
        // The server confirms a subtask of the other project before it lists that.
        setup.server.write("task", "early", "title", .string("Early one of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "early", "parent_id", .string("open"), ts: 60, device: "device-of-b")
        var requests = setup.server.requests.count
        await setup.sync()
        #expect(uploads(setup, after: requests) == [[]])
        #expect(try await outboxIDs(setup) == queued)

        shareAnother(setup)
        setup.server.update { $0.pageSize = pageSize }
        requests = setup.server.requests.count
        // The first answer lists the project. With small pages its content comes later.
        await setup.sync(exchanges: 1)
        #expect(try await setup.outbox().isEmpty)
        let kept = try await parts(setup)
        #expect(kept.count == 2)
        #expect(kept.first == first.first)
        #expect(kept.last?.changeIDs == queued)
        // Nothing the server has went with them.
        #expect(kept.last?.registers == [])
        // Each a new engine. The second request of a run could carry changes.
        for _ in 0..<8 { await setup.sync(exchanges: 2) }
        await setup.sync()
        #expect(setup.sent(after: requests) == [])
        #expect(try await parts(setup) == kept)
        #expect(try await setup.restored().withheld["reno"]?.changes == commands)

        // What is shown is the server's, without a trace of the old values.
        let store = setup.device.store
        #expect(try await setup.device.project("reno")?.name == "Plan of the other")
        let open = try #require(try await store.task("open"))
        #expect(open.title == "Step of account B")
        #expect(open.projectID == "reno")
        #expect(open.labelIDs.isEmpty)
        let phase = try await store.read { tx in try tx.section("phase") }
        #expect(phase?.name == "Phase of the other")
        #expect(try await store.task("foreign")?.parentID == "open")
        #expect(try await store.task("early")?.parentID == "open")
        let old: Set<String> = [
            "old", "theirs", "child", "new", "remark", "their-remark", "paper", "reply", "below", "below-below", "bell",
        ]
        #expect(try await setup.present(old).isEmpty)
        // The private tasks stay as the server has them.
        #expect(try await store.task("chore")?.projectID == "home")
        #expect(try await store.task("chore")?.sectionID == nil)
        #expect(try await store.task("spare")?.isDeleted == false)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
        let lost = try await store.read { tx in try PurgedUnsentChanges.count(tx) }
        #expect(lost == 0)

        // New changes of the same IDs are about the project that is shown.
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited for the other"))
        try await setup.device.op(.comment("answer"), "task_id", JSONCoding.encode("open"))
        try await setup.device.op(.comment("answer"), "body", JSONCoding.encode("For the other"))
        requests = setup.server.requests.count
        await setup.sync()
        #expect(
            uploads(setup, after: requests) == [
                [], ["task/open/title", "comment/answer/task_id", "comment/answer/body"],
            ])
        #expect(setup.server.values("task", "open")["title"] == .string("Edited for the other"))
        #expect(setup.server.values("task", "open")["labels"] == nil)
        #expect(try await setup.outbox().isEmpty)
        #expect(try await parts(setup) == kept)

        // With a proof the old changes go to the account's own project, and nothing of the other one.
        setup.restore("generation-3")
        requests = setup.server.requests.count
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(queued.isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(setup.server.values("project", "reno")["name"] == .string("Plan, before"))
        #expect(setup.server.values("task", "open")["title"] == .string("Step open, revised"))
        #expect(setup.server.values("task", "open")["labels"] == .array([.string("errand")]))
        #expect(setup.server.values("comment", "reply")["task_id"] == .string("open"))
        #expect(setup.server.values("task", "chore")["section_id"] == .string("phase"))
        #expect(setup.server.ids("task").isDisjoint(with: ["foreign", "early"]))
        #expect(!setup.server.ids("comment").contains("answer"))
        #expect(try await setup.present(["foreign", "early", "answer"]).isEmpty)
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("A crash, a lost answer and the same answer again change nothing more", arguments: [false, true])
    func repeatedAnswer(sqlite: Bool) async throws {
        let (setup, _) = try await withheld(sqlite: sqlite)
        let queued = try await queueOldChanges(setup)
        let access = try #require(try await guarded(setup))
        shareAnother(setup)
        var requests = setup.server.requests.count
        for step in [WriteStep.serverRowsWritten, .serverPurgesApplied, .serverCursorAdvanced] {
            setup.device.crash(at: step)
            await setup.sync(exchanges: 1)
            // Still protected, because they still wait.
            #expect(try await outboxIDs(setup) == queued)
            #expect(try await guarded(setup) == access)
            #expect(try await parts(setup).count == 1)
        }
        setup.server.update { $0.faults = [.lostResponse] }
        await setup.sync(exchanges: 1)
        #expect(try await outboxIDs(setup) == queued)

        let checkpoint = try await setup.device.store.syncCheckpoint()
        let answer = try await setup.server.exchange(
            SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: []))
        let apply = { [store = setup.device.store, now = setup.device.clock.now] in
            try await store.write { tx in
                _ = try ExchangeApplier.apply(answer, sent: [], receivedAt: now, in: tx)
            }
        }
        try await apply()
        #expect(try await setup.outbox().isEmpty)
        let kept = try await parts(setup)
        #expect(kept.count == 2)
        #expect(kept.last?.changeIDs == queued)

        // A new change is not an old one when the answer comes once more.
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited for the other"))
        let new = try await outboxIDs(setup)
        try await apply()
        #expect(try await outboxIDs(setup) == new)
        #expect(try await parts(setup) == kept)
        #expect(try await setup.device.store.task("open")?.title == "Edited for the other")
        #expect(setup.sent(after: requests) == [])

        requests = setup.server.requests.count
        for _ in 0..<2 { await setup.sync() }
        #expect(uploads(setup, after: requests) == [[], ["task/open/title"], []])
        #expect(Set(setup.sent(after: requests).map { OpID($0.id) }) == new)
        #expect(try await parts(setup) == kept)
    }

    @Test("When the other project ends, the old items are protected again, also when it is listed once more")
    func endedAndListedAgain() async throws {
        let (setup, _) = try await withheld()
        shareAnother(setup)
        await setup.sync()
        try #require(try await setup.device.store.task("open")?.title == "Step of account B")
        #expect(try await guarded(setup) == nil)
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        let access = try #require(try await guarded(setup))
        #expect(access["task"] == ["open", "child", "old", "new", "theirs", "foreign"])
        #expect(access["section"] == ["phase"])
        #expect(access["comment"] == ["remark", "their-remark"])
        #expect(access["note"] == ["paper"])

        // The other project never had this one.
        try await setup.device.op(.task("old"), "labels", JSONCoding.encode(["errand"]))
        let queued = try await outboxIDs(setup)
        let requests = setup.server.requests.count
        await setup.sync()
        #expect(uploads(setup, after: requests) == [[]])
        #expect(try await outboxIDs(setup) == queued)

        setup.server.update { $0.membershipObjects = [Self.another] }
        for _ in 0..<2 { await setup.sync() }
        #expect(setup.sent(after: requests) == [])
        #expect(try await setup.outbox().isEmpty)
        let kept = try await parts(setup)
        #expect(kept.count == 2)
        #expect(kept.last?.changeIDs == queued)
        #expect(kept.last?.registers == [])
    }

    // MARK: - Nothing of the other one in the account's own

    @Test("An answer that ends the other project and brings a task of it once more keeps nothing of it aside")
    func otherEndsWithChanges() async throws {
        let (setup, _) = try await withheld()
        shareAnother(setup)
        await setup.sync()
        try #require(try await setup.device.store.task("open")?.title == "Step of account B")
        let kept = try await parts(setup)

        setup.server.write("task", "open", "project_id", .string("reno"), ts: 70, device: "device-of-b")
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()

        #expect(try await parts(setup) == kept)
        #expect(try await setup.present(OwnerSetup.contents.union(["foreign"])).isEmpty)
    }

    @Test(
        "A restore that lists the account's own project again brings it back without anything of the other one",
        arguments: [1, 1_000])
    func ownListedAfterAnother(pageSize: Int) async throws {
        let (setup, shared) = try await withheld()
        shareAnother(setup)
        await setup.sync()
        try #require(try await setup.device.project("reno")?.name == "Plan of the other")

        setup.server.restore(shared, generation: "generation-3")
        setup.server.update {
            $0.membershipObjects = [Self.own]
            $0.pageSize = pageSize
        }
        let requests = setup.server.requests.count
        await setup.sync()

        let values = setup.sent(after: requests).map(\.value)
        for value in ["Plan of the other", "Step of account B", "Phase of the other", "Substep of the other"] {
            #expect(!values.contains(.string(value)))
        }
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(try await setup.present(["foreign"]).isEmpty)
        #expect(try await setup.device.project("reno")?.name == "Plan")
        #expect(try await setup.device.store.task("open")?.title == "Step open, revised")
        #expect(setup.server.values("project", "reno")["name"] == .string("Plan"))
        #expect(try await setup.restored().withheld.isEmpty)
        #expect(try await setup.outbox().isEmpty)
    }

    // MARK: - Before the protection ends

    enum Ending: CaseIterable, Sendable { case comesBack, isAnother, isDeleted }

    @Test(
        "Listed as the account's own, the project stays closed until the last page, whatever comes until then",
        arguments: Ending.allCases)
    func closedUntilLastPage(ending: Ending) async throws {
        let (setup, shared) = try await withheld()
        try await setup.device.op(.task("open"), "labels", JSONCoding.encode(["errand"]))
        let queued = try await outboxIDs(setup)
        setup.server.restore(shared, generation: "generation-3")
        setup.server.update {
            $0.membershipObjects = [Self.own]
            $0.pageSize = 1
        }
        let requests = setup.server.requests.count
        // Two launches that end in the middle of the pull, after the page with the project's name.
        for _ in 0..<2 { await setup.sync(exchanges: 3) }
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.present(OwnerSetup.contents.subtracting(["open"])).isEmpty)
        #expect(try await outboxIDs(setup).isSuperset(of: queued))

        switch ending {
        case .comesBack:
            await setup.sync()
            #expect(try await setup.present() == OwnerSetup.contents)
            #expect(queued.isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
            #expect(setup.server.values("task", "open")["labels"] == .array([.string("errand")]))
            #expect(try await setup.restored().withheld.isEmpty)
            #expect(try await setup.outbox().isEmpty)
            return
        case .isAnother:
            setup.server.update { $0.membershipObjects = [Self.another] }
            await setup.sync()
            // The pages before are read again: they were about a project that was closed.
            #expect(try await setup.device.project("reno")?.name == "Plan")
            #expect(try await setup.device.store.task("open")?.labelIDs.isEmpty == true)
        case .isDeleted:
            setup.server.purge("project", "reno", withTaskMarkers: true)
            setup.server.update { $0.membershipObjects = [] }
            await setup.sync()
            #expect(try await setup.present().isEmpty)
        }
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.outbox().isEmpty)
        #expect(Set(try await parts(setup).dropFirst().flatMap(\.changeIDs)) == queued)
        #expect(try await parts(setup).dropFirst().allSatisfy(\.registers.isEmpty))
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
    }

    enum Touch: CaseIterable, Sendable { case comment, project, taskMarker, projectMarker }

    @Test(
        "What the server sends of a protected item, or a marker for it, takes no waiting change with it",
        arguments: Touch.allCases)
    func touchedWhileWithheld(touch: Touch) async throws {
        let (setup, _) = try await withheld()
        try await setup.device.op(.comment("remark"), "body", JSONCoding.encode("Remark, before"))
        try await setup.device.op(.comment("reply"), "task_id", JSONCoding.encode("open"))
        try await setup.device.op(.comment("reply"), "body", JSONCoding.encode("Reply, before"))
        try await setup.device.op(.project("reno"), "color", JSONCoding.encode("teal"))
        let queued = try await outboxIDs(setup)
        switch touch {
        case .comment: setup.server.write("comment", "remark", "body", .string("Remark, sent again"), ts: 60)
        case .project: setup.server.write("project", "reno", "name", .string("Plan, sent again"), ts: 60)
        case .taskMarker: setup.server.purge("task", "open")
        case .projectMarker: setup.server.purge("project", "reno")
        }
        let requests = setup.server.requests.count

        for _ in 0..<2 { await setup.sync() }

        #expect(setup.sent(after: requests) == [])
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.present(OwnerSetup.contents.union(["reply"])).isEmpty)
        let kept = try await parts(setup)
        #expect(kept.count == 2)
        #expect(kept.last?.changeIDs == queued)
        #expect(kept.last?.registers == [])

        setup.restore("generation-3")
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(queued.isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(setup.server.values("comment", "remark")["body"] == .string("Remark, before"))
        #expect(setup.server.values("comment", "reply")["task_id"] == .string("open"))
        #expect(setup.server.values("project", "reno")["color"] == .string("teal"))
        #expect(try await setup.outbox().isEmpty)
    }
}
