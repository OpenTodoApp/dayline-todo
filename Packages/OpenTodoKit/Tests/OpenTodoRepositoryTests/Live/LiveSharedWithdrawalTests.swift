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
/// project and owner. The copies stay personal. Undo is local only; once the move may have
/// been sent it is refused whole.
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

    /// Records every request; a move out must never ask.
    final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [SharedDisclosureRequest] = []
        var all: [SharedDisclosureRequest] { lock.withLock { _all } }
        fileprivate func add(_ request: SharedDisclosureRequest) { lock.withLock { _all.append(request) } }
    }

    struct Confirmer: SharedDisclosureConfirming {
        let requests: Requests

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.add(request)
            return true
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

    @Test("Undo after sync claimed the move is refused whole and stays available")
    func undoAfterAttemptRefused() async throws {
        let requests = Requests()
        let (h, repository) = try await session(requests)
        let (moveID, copy) = try await moveOut(h, repository)
        try await h.store.write { tx in
            let ops = try tx.pendingOps(.command(moveID), limit: nil)
            try tx.incrementAttempts(ofOps: ops.map(\.id))
        }
        let outbox = try await h.outbox()
        let recorded = try await intents(h)

        await #expect(throws: SharedDisclosureError.inverseUnsupported) { try await repository.undo(moveID) }
        #expect(try await h.outbox() == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
        await #expect(throws: SharedDisclosureError.inverseUnsupported) { try await repository.undo(moveID) }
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
