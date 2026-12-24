import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The last check before an upload (issue #81): what a server restore put out of reach is not in the
/// store any more, and still no request carries a change of it, whoever queued it. Everything else
/// goes as always. Synthetic data only.
@Suite("Nothing of a protected project is uploaded (issue #81)")
struct ProtectedUploadTests {
    private static let null = Data("null".utf8)

    /// A device after a restore from a backup that has nothing: `reno` is kept aside without a proof,
    /// or it was somebody else's and is gone.
    private func afterRestore(isOwner: Bool, sqlite: Bool = false) async throws -> OwnerSetup {
        let setup = try await OwnerSetup(sqlite: sqlite)
        if !isOwner {
            setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
            await setup.sync()
        }
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        try #require(try await setup.present().isEmpty)
        try #require(try await setup.outbox().isEmpty)
        try #require(try await (setup.restored().withheld["reno"] != nil) == isOwner)
        return setup
    }

    private func enqueue(_ ops: [LocalOp], _ setup: OwnerSetup) async throws {
        let now = setup.device.clock.now
        try await setup.device.store.write { tx in _ = try tx.enqueue(ops, commandID: .generate(), now: now) }
    }

    private func outboxIDs(_ setup: OwnerSetup) async throws -> Set<String> {
        Set(try await setup.outbox().map(\.entity.id))
    }

    // MARK: - Known items

    @Test(
        "A change of one field of a protected item stays on the device, and the sync ends",
        arguments: [true, false], [false, true])
    func knownItem(isOwner: Bool, sqlite: Bool) async throws {
        let setup = try await afterRestore(isOwner: isOwner, sqlite: sqlite)
        let access = try #require(try await setup.metadata(RestoreAccessGuard.key))
        let requests = setup.server.requests.count
        // Each a command of its own, as old Undo steps queue them. None names a project.
        let changes: [(entity: EntityRef, field: String, value: Data)] = [
            (.task("open"), "labels", JSONCoding.encode(["errand"])),
            (.task("open"), "due", JSONCoding.encode("2026-03-12")),
            (.task("child"), "title", JSONCoding.encode("Substep, before")),
            (.task("old"), "deleted_at", Self.null),
            (.task("theirs"), "deleted_at", JSONCoding.encode(OwnerSetup.trashedAt)),
            (.section("phase"), "name", JSONCoding.encode("Phase, before")),
            (.section("phase"), "deleted_at", Self.null),
            (.comment("remark"), "body", JSONCoding.encode("Remark, before")),
            (EntityRef(kind: "note", id: "paper"), "title", JSONCoding.encode("Paper, before")),
            (.project("reno"), "name", JSONCoding.encode("Plan, before")),
            (.project("reno"), "deleted_at", Self.null),
        ]
        for change in changes { try await setup.device.op(change.entity, change.field, change.value) }
        let queued = try await setup.outbox().map(\.id)
        try #require(queued.count == changes.count)

        let now = setup.device.clock.now
        let planned = try await setup.device.store.write { tx in
            let hasOps = try ExchangePlan.hasOpsToSend(in: tx)
            let plan = try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: now)
            // The empty first request of a run doesn't take them for waiting either.
            let first = try ExchangePlan.prepare(
                in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: now, isFirst: true)
            return (hasOps: hasOps, sent: plan.sent.count, isProbe: first.isProbe)
        }
        #expect(!planned.hasOps)
        #expect(planned.sent == 0)
        #expect(!planned.isProbe)

        for run in 1...2 {
            let report = await setup.sync()
            #expect(report.outcome == .completed)
            #expect(report.opsSent == 0)
            #expect(setup.server.requests.count == requests + run)
        }
        #expect(setup.sent(after: requests).isEmpty)
        // Neither the changes nor the protection went away.
        #expect(try await setup.outbox().map(\.id) == queued)
        #expect(try await setup.outbox().allSatisfy(\.status.isSendable))
        #expect(try await setup.metadata(RestoreAccessGuard.key) == access)
    }

    @Test("The changes are sent once the project is back, under the IDs they always had", arguments: [true, false])
    func released(isOwner: Bool) async throws {
        let setup = try await afterRestore(isOwner: isOwner)
        try await setup.device.op(.task("open"), "labels", JSONCoding.encode(["errand"]))
        let queued = try #require(try await setup.outbox().first?.id)
        await setup.sync()
        try #require(try await setup.outbox().map(\.id) == [queued])
        let requests = setup.server.requests.count

        if isOwner {
            // This backup has what proves the project to be the account's own.
            setup.restore("generation-3")
        } else {
            setup.server.update {
                $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")]
            }
        }
        let report = await setup.sync()

        #expect(report.outcome == .completed)
        #expect(setup.sent(after: requests).contains { OpID($0.id) == queued })
        #expect(setup.server.values("task", "open")["labels"] == .array([.string("errand")]))
        #expect(try await setup.outbox().isEmpty)
    }

    // MARK: - New items and references

    @Test(
        "What is new in a protected project waits, at any depth. Private changes go in the same run",
        arguments: [true, false], [false, true])
    func newItems(isOwner: Bool, sqlite: Bool) async throws {
        let setup = try await afterRestore(isOwner: isOwner, sqlite: sqlite)
        let requests = setup.server.requests.count
        let device = setup.device

        try await device.createTask("in-project", title: "New", projectID: "reno")
        try await device.createTask("in-section", title: "New", projectID: "home")
        try await device.edit("in-section", .sectionID, JSONCoding.encode("phase"))
        try await device.createTask("below", title: "New")
        try await device.edit("below", .parentID, JSONCoding.encode("open"))
        try await device.createTask("below-below", title: "New")
        try await device.edit("below-below", .parentID, JSONCoding.encode("below"))
        try await device.op(.section("new-phase"), "project_id", JSONCoding.encode("reno"))
        try await device.op(.comment("reply"), "task_id", JSONCoding.encode("open"))
        try await device.op(.comment("reply"), "body", JSONCoding.encode("New"))
        try await device.op(.reminder("bell"), "task_id", JSONCoding.encode("theirs"))
        try await device.op(EntityRef(kind: "note", id: "new-paper"), "project_id", JSONCoding.encode("reno"))
        let waiting = try await outboxIDs(setup)
        try #require(waiting.count == 8)

        try await device.createTask("own", title: "Private", projectID: "home")
        try await device.createTask("own-child", title: "Private")
        try await device.edit("own-child", .parentID, JSONCoding.encode("own"))
        try await device.createTask("inbox", title: "Private")
        try await device.op(.reminder("own-bell"), "task_id", JSONCoding.encode("own"))
        try await device.edit("chore", .title, JSONCoding.encode("Chore, edited"))

        let report = await setup.sync()

        #expect(report.outcome == .completed)
        let sent = setup.sent(after: requests)
        #expect(Set(sent.map(\.entityId)) == ["own", "own-child", "inbox", "own-bell", "chore"])
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(setup.server.values("task", "chore")["title"] == .string("Chore, edited"))
        #expect(try await outboxIDs(setup) == waiting)

        // The rest doesn't keep a later run busy.
        let count = setup.server.requests.count
        #expect(await setup.sync().outcome == .completed)
        #expect(setup.server.requests.count == count + 1)
        #expect(try await outboxIDs(setup) == waiting)
    }

    @Test("A private task on its way into a protected project stays where the server has it", arguments: [true, false])
    func moveIntoProject(isOwner: Bool) async throws {
        let places: [(field: TaskField, value: String)] = [
            (.projectID, "reno"), (.sectionID, "phase"), (.parentID, "open"),
        ]
        for place in places {
            let setup = try await afterRestore(isOwner: isOwner)
            let requests = setup.server.requests.count
            try await setup.device.edit("chore", place.field, JSONCoding.encode(place.value))
            try await setup.device.createTask("own", title: "Private", projectID: "home")

            #expect(await setup.sync().outcome == .completed)

            #expect(Set(setup.sent(after: requests).map(\.entityId)) == ["own"])
            #expect(setup.server.values("task", "chore")["project_id"] == .string("home"))
            #expect(try await outboxIDs(setup) == ["chore"])
        }
    }

    // MARK: - Commands with both

    @Test("The private side of a copy is not deleted while the protected side can't come back")
    func undoneMove() async throws {
        let setup = try await afterRestore(isOwner: true)
        let requests = setup.server.requests.count
        let deleted = JSONCoding.encode(OwnerSetup.trashedAt)
        try await enqueue(
            [
                LocalOp(entity: .task("open"), field: "deleted_at", value: Self.null),
                LocalOp(entity: .task("chore"), field: "deleted_at", value: deleted),
            ], setup)

        #expect(await setup.sync().outcome == .completed)

        #expect(setup.sent(after: requests).isEmpty)
        #expect(try await outboxIDs(setup) == ["open", "chore"])
    }

    @Test("Of a command for several tasks only the protected ones wait", arguments: [true, false])
    func bulk(isDeletion: Bool) async throws {
        let setup = try await afterRestore(isOwner: false)
        let requests = setup.server.requests.count
        let value = isDeletion ? JSONCoding.encode(OwnerSetup.trashedAt) : Self.null
        try await enqueue(
            ["open", "chore"].map { LocalOp(entity: .task(TaskID($0)), field: "deleted_at", value: value) }, setup)

        #expect(await setup.sync().outcome == .completed)

        #expect(setup.sent(after: requests).map(\.entityId) == ["chore"])
        #expect(try await outboxIDs(setup) == ["open"])
    }

    // MARK: - What a restore queues again

    @Test("The account's reminder on a task of a lost project is neither sent nor left waiting")
    func reminderOnLostTask() async throws {
        let setup = try await OwnerSetup()
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        setup.server.write("reminder", "bell", "task_id", .string("open"), ts: 60)
        setup.server.write("reminder", "bell", "fire_at", .number(1_773_300_000_000), ts: 60)
        setup.server.write("reminder", "own-bell", "task_id", .string("chore"), ts: 60)
        await setup.sync()
        let requests = setup.server.requests.count

        for generation in ["generation-2", "generation-3"] {
            setup.server.restore(FakeSyncServer.State(), generation: generation)
            setup.server.update { $0.membershipObjects = [] }

            #expect(await setup.sync().outcome == .completed)

            #expect(!setup.sent(after: requests).contains { $0.entityId == "bell" })
            #expect(setup.mentioned(after: requests).isEmpty)
            #expect(setup.server.ids("reminder") == ["own-bell"])
            #expect(try await setup.outbox().isEmpty)
            // It stays in the store, as before.
            let kept = try await setup.device.store.read { tx in try tx.fieldRegisters(of: .reminder("bell")).count }
            #expect(kept == 2)
        }
    }

    // MARK: - Everybody else

    @Test("The protection is the store's own: another account sends its changes of the same IDs")
    func otherAccount() async throws {
        let setup = try await afterRestore(isOwner: true)
        try await setup.device.op(.task("open"), "labels", JSONCoding.encode(["errand"]))
        let other = try await OwnerSetup(isShared: false)
        try await other.device.op(.task("open"), "labels", JSONCoding.encode(["errand"]))
        let requests = other.server.requests.count

        #expect(await setup.sync().outcome == .completed)
        #expect(await other.sync().outcome == .completed)

        #expect(try await setup.outbox().count == 1)
        #expect(other.sent(after: requests).map(\.entityId) == ["open"])
        #expect(try await other.outbox().isEmpty)
    }

    @Test("Somebody else's project with the ID of a hidden one takes changes as usual")
    func sameIDOfAnother() async throws {
        let setup = try await afterRestore(isOwner: true)
        let hidden = try #require(try await setup.restored().withheld["reno"]?.parts)
        setup.server.write("project", "reno", "name", .string("Plan of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "open", "title", .string("Step of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "open", "project_id", .string("reno"), ts: 60, device: "device-of-b")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await setup.sync()
        try #require(try await setup.device.store.task("open")?.title == "Step of the other")

        try await setup.device.edit("open", .title, JSONCoding.encode("Edited for the other"))
        try await setup.device.createTask("added", title: "For the other", projectID: "reno")
        #expect(await setup.sync().outcome == .completed)

        #expect(setup.server.values("task", "open")["title"] == .string("Edited for the other"))
        #expect(setup.server.values("task", "added")["project_id"] == .string("reno"))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.restored().withheld["reno"]?.parts == hidden)
    }

    @Test("A protection that cannot be read stops the sync instead of sending anything")
    func damagedProtection() async throws {
        let setup = try await afterRestore(isOwner: false)
        try await setup.device.op(.task("open"), "labels", JSONCoding.encode(["errand"]))
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data("{".utf8), for: RestoreAccessGuard.key)
        }
        let requests = setup.server.requests.count

        #expect(await setup.sync().outcome == .localStoreFailure)

        #expect(setup.server.requests.count == requests)
        #expect(try await setup.outbox().count == 1)
    }

    // MARK: - Checked deletions

    #if canImport(CryptoKit)
    @Test("A checked deletion with a protected task waits whole and is not taken for sendable")
    func guardedDeletion() async throws {
        let now = Date(timeIntervalSince1970: 1_766_000_000)
        let store: any LocalStore = InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
        try await store.write { tx in try Self.queueCheckedDeletion(of: ["root", "step"], at: now, in: tx) }

        /// What a request planned now would delete, without keeping the plan.
        func planned() async throws -> Set<String> {
            do {
                try await store.write { tx in
                    let hasOps = try ExchangePlan.hasOpsToSend(in: tx)
                    let plan = try ExchangePlan.prepare(
                        in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: now, pulled: true)
                    #expect(plan.sent.isEmpty == !hasOps)
                    #expect(plan.guardedDeletion == hasOps)
                    throw Planned(entities: Set(plan.sent.map(\.entity.id)))
                }
                return []
            } catch let plan as Planned {
                return plan.entities
            }
        }

        #expect(try await planned() == ["root", "step"])

        try await store.write { tx in
            var access = RestoreAccessGuard()
            access.withhold("gone", contents: [.task("step")])
            try access.write(replacing: RestoreAccessGuard(), in: tx)
        }
        #expect(try await planned().isEmpty)
        #expect(try await store.pendingOps(.all, limit: nil).count == 2)

        try await store.write { tx in try tx.setSyncMetadata(nil, for: RestoreAccessGuard.key) }
        #expect(try await planned() == ["root", "step"])
    }

    /// Ends the transaction, so that nothing of the plan is stored.
    private struct Planned: Error {
        var entities: Set<String>
    }

    /// The approved deletion of `tasks` from the shared project `old-place` after their copy arrived
    /// in `new-place`, compared after a complete pull.
    private static func queueCheckedDeletion(
        of tasks: [String], at now: Date, in tx: any LocalStoreTransaction
    ) throws {
        let account = SharedIntentAccount(
            accountID: "home", server: URL(string: "https://todo.example.test")!, user: "user-1")
        try tx.setSyncMetadata(
            BlockedTextDiscardCheck.encryptionMarkerValue, for: BlockedTextDiscardCheck.encryptionMarkerKey)
        try tx.setSyncMetadata(Data(account.user.utf8), for: StoreScopeEvidence.accountUserIDKey)
        let places: [ProjectID] = ["old-place", "new-place"]
        var metadata = SyncMetadata()
        metadata.sharedProjects = Set(places.map(\.rawValue))
        try metadata.write(tx)
        try tx.setSyncMetadata(
            JSONCoding.encode(places.map { ProjectMembership(projectID: $0, role: .editor, ownerID: "owner-1") }),
            for: TeamDirectory.key)
        try tx.upsertProject(Project(id: "new-place", name: "New place"))
        try tx.upsertTask(TaskItem(id: "copy", title: "Paint", projectID: "new-place", createdAt: now))

        let fields: [(String, Data)] = [
            ("title", JSONCoding.encode("Paint")), ("project_id", JSONCoding.encode("old-place")),
            ("parent_id", null), ("created_at", JSONCoding.encode(1_000)), ("deleted_at", null),
        ]
        let known = tasks.flatMap { task in
            fields.map { field, value in
                ReceivedOp(
                    id: .generate(), entity: .task(TaskID(task)), field: field, value: value, ts: 1,
                    device: "other-device")
            }
        }
        try tx.applyServerChanges(ServerChanges(ops: known, cursor: 1))
        let command = CommandID("move")
        let deletions = tasks.map { FieldWrite(.task, $0, "deleted_at", .date(now), previous: .null) }
        try LocalStructure.apply(deletions, commandID: command, now: now, in: tx)
        try SharedIntentLedger.record(
            tx.pendingOps(.command(command), limit: nil).map(\.id), in: "old-place", origin: .removedFromShared,
            account: account, at: now, tx: tx)
        try GuardedDeletions.record(command, keeping: ["copy"], in: tx)
        try GuardedDeletions.settle(sent: [], complete: true, at: now, in: tx)
    }
    #endif
}
