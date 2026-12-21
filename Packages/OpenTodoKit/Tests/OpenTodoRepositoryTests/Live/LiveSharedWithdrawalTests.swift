#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: a move of a shared task out to a personal destination in an encrypted Debug
/// session. Upstream does it as a personal copy plus a tombstone of the shared original:
/// only the tombstones are recorded, as ``SharingOrigin/removedFromShared`` under the source
/// project and owner. The copies stay personal. Undo before sync is local only; once the
/// move may have been sent, the task and its subtasks are restored only after a fresh
/// confirmation, and only the originals' restores are recorded.
@Suite("LiveRepository: moving a task out of a shared project")
struct LiveSharedWithdrawalTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    private static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)
    private static let memberships: [JSONValue] = [
        .object([
            "projectId": .string("renovation"), "role": .string("editor"), "ownerId": .string("u-alex"),
            "members": .array([
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]),
            ]),
        ])
    ]

    /// Records every request; a move out must never ask. ``answer`` decides each one
    /// (confirmed by default) and may change the store while the user is asked.
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [SharedDisclosureRequest] = []
        private var _answer: @Sendable (SharedDisclosureRequest) async -> Bool = { _ in true }
        var all: [SharedDisclosureRequest] { lock.withLock { _all } }
        var answer: @Sendable (SharedDisclosureRequest) async -> Bool {
            get { lock.withLock { _answer } }
            set { lock.withLock { _answer = newValue } }
        }
        fileprivate func add(_ request: SharedDisclosureRequest) { lock.withLock { _all.append(request) } }
    }

    struct Confirmer: SharedDisclosureConfirming {
        let requests: Requests

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.add(request)
            return await requests.answer(request)
        }
    }

    private func session(_ requests: Requests) async throws -> (Harness, LiveRepository) {
        let h = try await Harness(
            projects: [
                Project(id: "renovation", name: "Renovation", position: 1),
                Project(id: "garden", name: "Garden", position: 2),
            ], userID: Self.me)
        h.server.update { $0.memberships = Self.memberships }
        h.server.write("project", "garden", "name", .string("Garden"), ts: 1)
        h.server.seed(
            TaskItem(id: "theirs", title: "Paint", projectID: "renovation", createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        let gate = SharedDisclosureGate(
            accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue,
            presenter: Confirmer(requests: requests))
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me,
            disclosureGate: gate)
        return (h, repository)
    }

    private func moveOut(
        _ h: Harness, _ repository: LiveRepository, to destination: ProjectID? = "garden"
    ) async throws -> (CommandID, TaskID) {
        let task = try #require(try await h.task("theirs"))
        let command = Command.move(
            id: .generate(), taskID: "theirs", from: task.placement, to: TaskPlacement(projectID: destination))
        try await repository.perform(command)
        let copy = try #require(await repository.replacement(of: "theirs"))
        return (command.id, copy)
    }

    private func intents(_ h: Harness) async throws -> [SharedIntent] {
        try await h.store.read { tx in try SharedIntentLedger.intents(for: Self.account, in: tx) }
    }

    private func authorization(_ h: Harness) async throws -> SharedScopeAuthorization {
        let now = h.clock.now
        let observation = MembershipObservation(
            user: Self.me.rawValue,
            memberships: [SyncResponse.Membership(projectId: "renovation", role: "editor", ownerId: "u-alex")],
            observedAt: now)
        return try await h.store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            let device = try tx.syncCheckpoint().deviceID
            let wire = pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: device) }
            let resolution = try EncryptedScopeResolver.resolve(
                wire, owner: Self.me.rawValue, evidence: StoreScopeEvidence(tx, pending: pending))
            #expect(resolution.blocked.isEmpty)
            return try SharedIntentLedger.authorize(
                wire, resolution: resolution, pending: pending, account: Self.account, observation: observation,
                now: now, in: tx)
        }
    }

    @Test(
        "A move out records only the original's tombstone, under the source project and owner",
        arguments: [
            ProjectID?.some("garden"), nil,
        ])
    func recordsTombstone(destination: ProjectID?) async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository, to: destination)

        #expect(requests.all.isEmpty)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(copy)?.projectID == destination)
        let ops = try await h.store.pendingOps(.command(moveID), limit: nil)
        let tombstone = try #require(ops.first { $0.entity.id == "theirs" })
        #expect(tombstone.field == "deleted_at")
        let recorded = try await intents(h)
        #expect(recorded.map(\.opID) == [tombstone.id.rawValue])
        #expect(recorded.first?.origin == .removedFromShared)
        #expect(recorded.first?.projectID == "renovation")
        #expect(recorded.first?.ownerID == "u-alex")
        // The copy is personal: none of its ops is recorded, so it is sealed when sent.
        #expect(!recorded.contains { $0.entity.id == copy.rawValue })
        let authorization = try await authorization(h)
        #expect(authorization.isAuthorized)
        let device = try await h.store.read { tx in try tx.syncCheckpoint().deviceID }
        for op in ops where op.entity.id == copy.rawValue {
            let wire = try #require(OutboxBatchPlanner.wireOp(op, deviceID: device))
            #expect(authorization.exchangeScope(for: wire) == .personal)
        }
    }

    @Test("Undo before sync drops the copy, its ops and the record; redo moves out afresh without asking")
    func undoAndRedoLocally() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)

        let undoID = try await repository.undo(moveID)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task(copy) == nil)

        let redoID = try await repository.undo(undoID)
        let next = try #require(await repository.replacement(of: "theirs"))
        #expect(next != copy)
        #expect(requests.all.isEmpty)
        #expect(try await h.task(next)?.projectID == "garden")
        #expect(try await intents(h).count == 1)
        #expect(try await authorization(h).isAuthorized)

        try await repository.undo(redoID)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    /// Marks every op of `command` as handed to the network.
    private func attempt(_ command: CommandID, _ h: Harness) async throws {
        try await h.store.write { tx in
            let ops = try tx.pendingOps(.command(command), limit: nil)
            try tx.incrementAttempts(ofOps: ops.map(\.id))
        }
    }

    /// Replaces the cached memberships' owner of the renovation project.
    private static func setOwner(_ owner: String, in tx: any LocalStoreTransaction) throws {
        var list = memberships
        list[0] = .object([
            "projectId": .string("renovation"), "role": .string("editor"), "ownerId": .string(owner),
            "members": .array([]),
        ])
        try tx.setSyncMetadata(JSONEncoder().encode(list), for: "memberships")
    }

    @Test("Undo after sync claimed the move restores the original only after a fresh confirmation")
    func undoAfterAttemptRestoresWithConfirmation() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await attempt(moveID, h)
        let before = try await intents(h)

        let restoreID = try await repository.undo(moveID)

        let request = try #require(requests.all.first)
        #expect(requests.all.count == 1)
        #expect(request.operation == .createSharedTask(notes: nil))
        #expect(request.commandID == restoreID)
        #expect(request.taskID == "theirs")
        #expect(request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex")
        #expect(request.title == "Paint")
        #expect(request.taskCount == 1)
        #expect(request.destinationName == "Renovation")
        // Only the original's restore: nothing of the personal copy is shown or sent.
        let restore = try #require(request.contentRevision.first)
        #expect(request.contentRevision.count == 1)
        #expect(restore.id == "theirs" && restore.field == "deleted_at" && restore.value == .null)
        #expect(restore.previous != nil)

        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task(copy)?.isDeleted == true)
        let restoreOps = try await h.store.pendingOps(.command(restoreID), limit: nil)
        let restoreOp = try #require(restoreOps.first)
        #expect(restoreOps.count == 1)
        #expect(restoreOp.entity == .task("theirs") && restoreOp.field == "deleted_at")
        let recorded = try await intents(h)
        let added = recorded.filter { !before.contains($0) }
        #expect(added.map(\.opID) == [restoreOp.id.rawValue])
        #expect(added.first?.origin == .shared)
        #expect(added.first?.projectID == "renovation")
        #expect(added.first?.ownerID == "u-alex")
        #expect(!recorded.contains { $0.entity.id == copy.rawValue })
        let authorization = try await authorization(h)
        #expect(authorization.isAuthorized)
        let device = try await h.store.read { tx in try tx.syncCheckpoint().deviceID }
        let copyOps = try await h.store.pendingOps(.entity(.task(copy)), limit: nil)
        #expect(copyOps.contains { $0.commandID != moveID && $0.field == "deleted_at" })
        for op in copyOps {
            let wire = try #require(OutboxBatchPlanner.wireOp(op, deviceID: device))
            #expect(authorization.exchangeScope(for: wire) == .personal)
        }

        // Redo moves out afresh, without asking: a move out discloses nothing.
        try await repository.undo(restoreID)
        let next = try #require(await repository.replacement(of: "theirs"))
        #expect(next != copy)
        #expect(requests.all.count == 1)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(next)?.projectID == "garden")
        #expect(try await self.authorization(h).isAuthorized)
    }

    @Test("Losing the encryption marker blocks restoration before asking")
    func missingMarker() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await attempt(moveID, h)
        try await h.store.write { try $0.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        let before = try await h.outbox()
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.isEmpty)
        #expect(try await h.outbox() == before)
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(try await h.task("theirs")?.isDeleted == true)
    }

    @Test("A declined restore writes nothing and stays available")
    func restoreDeclined() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await attempt(moveID, h)
        let outbox = try await h.outbox()
        let recorded = try await intents(h)
        requests.answer = { _ in false }

        await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(moveID) }
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)

        requests.answer = { _ in true }
        try await repository.undo(moveID)
        #expect(requests.all.count == 2)
        #expect(try await h.task("theirs")?.isDeleted == false)
    }

    @Test("A restore is refused, writing nothing, when the owner changes while the user is asked")
    func restoreChangedDuringPrompt() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await attempt(moveID, h)
        let outbox = try await h.outbox()
        let recorded = try await intents(h)
        let store = h.store
        requests.answer = { _ in
            (try? await store.write { tx in try Self.setOwner("u-sam", in: tx) }) != nil
        }

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.count == 1)
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
    }

    @Test(
        "A restore is refused before asking when the copy was edited or the owner changed",
        arguments: [true, false])
    func restoreRefusedBeforePrompt(editCopy: Bool) async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await attempt(moveID, h)
        let now = h.clock.now
        try await h.store.write { tx in
            if editCopy {
                try LocalStructure.apply(
                    [
                        FieldWrite(
                            .task, copy.rawValue, "title", .string("Paint, privately"), previous: .string("Paint"))
                    ],
                    commandID: .generate(), now: now, in: tx)
            } else {
                try Self.setOwner("u-sam", in: tx)
            }
        }
        let outbox = try await h.outbox()
        let recorded = try await intents(h)

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.isEmpty)
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
    }

    /// Seeds a subtask of the shared task, moves the tree out and marks the move as sent.
    /// Returns the move, the root's copy and the subtask's copy.
    private func moveTreeOutAndAttempt(
        _ h: Harness, _ repository: LiveRepository
    ) async throws -> (CommandID, TaskID, TaskID) {
        h.server.seed(
            TaskItem(
                id: "child", title: "Sand", projectID: "renovation", parentID: "theirs",
                createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        let (moveID, copy) = try await moveOut(h, repository)
        let childCopy = try #require(
            try await h.store.read { tx in
                try tx.trashTasks(includingLiveChildren: true).first { $0.parentID == copy && !$0.isDeleted }?.id
            })
        try await attempt(moveID, h)
        return (moveID, copy, childCopy)
    }

    @Test("Undo of a sent move of a task with subtasks restores the whole tree after one confirmation")
    func subtreeAfterAttemptRestoresWithConfirmation() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy, childCopy) = try await moveTreeOutAndAttempt(h, repository)
        let before = try await intents(h)

        let restoreID = try await repository.undo(moveID)

        let request = try #require(requests.all.first)
        #expect(requests.all.count == 1)
        #expect(request.operation == .createSharedTask(notes: nil))
        #expect(request.commandID == restoreID)
        #expect(request.taskID == "theirs")
        #expect(request.title == "Paint")
        #expect(request.taskCount == 2)
        #expect(request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex")
        #expect(request.destinationName == "Renovation")
        // Only the originals' restores: nothing of the personal copies is shown or sent.
        #expect(Set(request.contentRevision.map(\.id)) == ["theirs", "child"])
        #expect(
            request.contentRevision.allSatisfy {
                $0.entity == .task && $0.field == "deleted_at" && $0.value == .null && $0.previous != nil
            })

        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task("child")?.isDeleted == false)
        #expect(try await h.task(copy)?.isDeleted == true)
        #expect(try await h.task(childCopy)?.isDeleted == true)
        let restoreOps = try await h.store.pendingOps(.command(restoreID), limit: nil)
        #expect(Set(restoreOps.map(\.entity.id)) == ["theirs", "child"])
        #expect(restoreOps.allSatisfy { $0.field == "deleted_at" })
        let recorded = try await intents(h)
        let added = recorded.filter { !before.contains($0) }
        #expect(Set(added.map(\.opID)) == Set(restoreOps.map(\.id.rawValue)))
        #expect(added.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" && $0.ownerID == "u-alex" })
        #expect(!recorded.contains { [copy.rawValue, childCopy.rawValue].contains($0.entity.id) })
        let authorization = try await authorization(h)
        #expect(authorization.isAuthorized)
        let device = try await h.store.read { tx in try tx.syncCheckpoint().deviceID }
        for id in [copy, childCopy] {
            let ops = try await h.store.pendingOps(.entity(.task(id)), limit: nil)
            #expect(ops.contains { $0.commandID != moveID && $0.field == "deleted_at" })
            for op in ops {
                let wire = try #require(OutboxBatchPlanner.wireOp(op, deviceID: device))
                #expect(authorization.exchangeScope(for: wire) == .personal)
            }
        }

        // Redo moves the tree out afresh, without asking.
        try await repository.undo(restoreID)
        #expect(requests.all.count == 1)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task("child")?.isDeleted == true)
        #expect(try await self.authorization(h).isAuthorized)
    }

    @Test("An extra child under either side blocks the entire restore", arguments: [false, true])
    func unexpectedChild(privateSide: Bool) async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy, _) = try await moveTreeOutAndAttempt(h, repository)
        let child = TaskItem(
            id: "extra", title: "Later change", projectID: privateSide ? nil : "renovation",
            parentID: privateSide ? copy : "theirs", createdAt: Fixtures.referenceDate)
        try await h.store.write { try $0.upsertTask(child) }
        let outbox = try await h.outbox()
        let recorded = try await intents(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.isEmpty)
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
    }

    @Test(
        "A sent subtree is refused before asking when a subtask's copy was edited or trashed",
        arguments: [true, false])
    func subtreeRefusedBeforePrompt(edit: Bool) async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy, childCopy) = try await moveTreeOutAndAttempt(h, repository)
        let now = h.clock.now
        try await h.store.write { tx in
            let write =
                edit
                ? FieldWrite(.task, childCopy.rawValue, "title", .string("Sand, privately"), previous: .string("Sand"))
                : FieldWrite(.task, childCopy.rawValue, "deleted_at", .date(now), previous: .null)
            try LocalStructure.apply([write], commandID: .generate(), now: now, in: tx)
        }
        let outbox = try await h.outbox()
        let recorded = try await intents(h)

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.isEmpty)
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task("child")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
    }

    @Test("A sent subtree is refused, writing nothing, when a subtask's copy changes while the user is asked")
    func subtreeChangedDuringPrompt() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy, childCopy) = try await moveTreeOutAndAttempt(h, repository)
        let outbox = try await h.outbox()
        let recorded = try await intents(h)
        let store = h.store
        let now = h.clock.now
        requests.answer = { _ in
            (try? await store.write { tx in
                try LocalStructure.apply(
                    [FieldWrite(.task, childCopy.rawValue, "title", .string("Sand later"), previous: .string("Sand"))],
                    commandID: .generate(), now: now, in: tx)
            }) != nil
        }

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(requests.all.count == 1)
        #expect(try await h.outbox().count == outbox.count + 1)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task("child")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(try await h.task(childCopy)?.isDeleted == false)
    }

    @Test("A declined subtree restore writes nothing and stays available")
    func subtreeDeclined() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, _, childCopy) = try await moveTreeOutAndAttempt(h, repository)
        let outbox = try await h.outbox()
        let recorded = try await intents(h)
        requests.answer = { _ in false }

        await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(moveID) }
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("child")?.isDeleted == true)
        #expect(try await h.task(childCopy)?.isDeleted == false)

        requests.answer = { _ in true }
        try await repository.undo(moveID)
        #expect(requests.all.count == 2)
        #expect(try await h.task("child")?.isDeleted == false)
        #expect(try await h.task(childCopy)?.isDeleted == true)
    }

    @Test("A redo is refused, writing nothing, once the destination has become shared")
    func redoIntoNowSharedDestination() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, _) = try await moveOut(h, repository)
        let undoID = try await repository.undo(moveID)
        try await h.store.write { tx in
            guard let data = try tx.syncMetadata("memberships") else { throw CancellationError() }
            var list = try JSONDecoder().decode([JSONValue].self, from: data)
            list.append(
                .object([
                    "projectId": .string("garden"), "role": .string("owner"), "ownerId": .string("u-me"),
                    "members": .array([]),
                ]))
            try tx.setSyncMetadata(JSONEncoder().encode(list), for: "memberships")
        }
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undoID) }
        #expect(requests.all.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("theirs")?.isDeleted == false)
    }

    @Test("The removal origin records nothing but task tombstones")
    func onlyTombstones() async throws {
        let requests = Requests()
        let (h, _) = try await session(requests)
        let now = h.clock.now
        let commandID = CommandID.generate()
        let failure = try await h.store.write { tx -> SharedIntentLedger.Failure? in
            try LocalStructure.apply(
                [FieldWrite(.task, "theirs", "title", .string("Paint the hall"), previous: .string("Paint"))],
                commandID: commandID, now: now, in: tx)
            let ops = try tx.pendingOps(.command(commandID), limit: nil).map(\.id)
            do {
                try SharedIntentLedger.record(
                    ops, in: "renovation", origin: .removedFromShared, account: Self.account, at: now, tx: tx)
                return nil
            } catch let failure as SharedIntentLedger.Failure {
                return failure
            }
        }
        #expect(failure == .notTombstone)
        #expect(try await intents(h).isEmpty)
    }
}
#endif
