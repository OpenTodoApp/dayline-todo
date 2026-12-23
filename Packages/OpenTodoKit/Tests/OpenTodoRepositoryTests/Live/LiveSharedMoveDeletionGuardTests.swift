#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing

@testable import OpenTodoRepository
@testable import OpenTodoSync

/// Issue #81: the deletions a move between two shared projects queues can wait, for example
/// while the app is closed. They are sent only right after a pull that changed nothing about
/// what they delete (``GuardedDeletions``). One that may have reached the server is never dropped.
@Suite("LiveRepository: waiting deletions of a move between shared projects")
struct LiveSharedMoveDeletionGuardTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    private static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)

    private static func memberships(
        sourceRole: String = "editor", sourceOwner: String = "u-alex", targetOwner: String = "u-alex",
        withSource: Bool = true
    ) -> [JSONValue] {
        func entry(_ project: String, _ role: String, _ owner: String) -> JSONValue {
            .object(["projectId": .string(project), "role": .string(role), "ownerId": .string(owner)])
        }
        let target = entry("loft", "editor", targetOwner)
        return withSource ? [target, entry("renovation", sourceRole, sourceOwner)] : [target]
    }

    // MARK: - Setup

    /// The checks of the encrypted account's transport in front of the server, without the
    /// sealing, and what can happen to the request that carries deletions.
    private actor Line: MembershipAwareTransport {
        nonisolated let intentAccount = LiveSharedMoveDeletionGuardTests.account
        let sessionID = UUID()
        private let client: OpenTodoClient
        private let outbox: EncryptedOutbox
        private let now: @Sendable () -> Date
        private var beforeDeletion: (@Sendable () async throws -> Void)?
        private var losesAnswer = false

        init(_ h: Harness) {
            let account = LiveSharedMoveDeletionGuardTests.account
            let clock = h.clock
            client = h.client
            outbox = EncryptedOutbox(accountID: account.accountID, server: account.server, store: h.store)
            now = { clock.now }
        }

        /// Runs `event` when the next request with deletions was planned, before it is checked.
        func beforeNextDeletion(_ event: @escaping @Sendable () async throws -> Void) { beforeDeletion = event }

        /// The server takes the next request with deletions, but its answer is lost.
        func loseNextDeletionAnswer() { losesAnswer = true }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            try await exchange(request, observation: nil, session: sessionID)
        }

        func exchange(
            _ request: SyncRequest, observation: MembershipObservation?, session: UUID
        ) async throws -> SyncResponse {
            let deletes = request.ops.contains { $0.field == "deleted_at" && $0.value != .null }
            if deletes, let event = beforeDeletion {
                beforeDeletion = nil
                try await event()
            }
            let authorization = try await outbox.authorizeShared(
                request, user: intentAccount.user, observation: observation, now: now())
            guard authorization.isAuthorized else {
                if authorization.refused == [.membershipsStale] { throw SyncPreflightError.refreshMemberships }
                throw EncryptedExchange.Failure.unresolvedScope
            }
            let response = try await client.exchange(request)
            if deletes, losesAnswer {
                losesAnswer = false
                throw AppError.timeout()
            }
            return response
        }
    }

    private struct Setup {
        let h: Harness
        let line: Line
        let repository: LiveRepository
    }

    /// Opens the account, also again after a restart.
    private static func open(_ h: Harness, batchSize: Int = 500) -> Setup {
        let line = Line(h)
        let session = UUID()
        let repository = LiveRepository(
            store: h.store, transport: line, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, batchSize: batchSize, jitter: { 0.5 }),
            dayChanges: .never, userID: me,
            disclosureGate: SharedDisclosureGate(
                accountID: account.accountID, server: server, user: me.rawValue,
                presenter: LiveSharedProjectMoveTests.Asked(), sessionID: { session }))
        return Setup(h: h, line: line, repository: repository)
    }

    /// In renovation: `theirs` with the subtask `primer` and a reminder. In the Inbox: `mine`.
    private func setUp(_ kind: StoreKind = .inMemory) async throws -> Setup {
        let h = try await Harness(kind, userID: Self.me)
        let server = h.server
        server.update { $0.memberships = Self.memberships() }
        for (index, project) in ["loft", "renovation"].enumerated() {
            server.write("project", project, "name", .string(project.capitalized), ts: 1)
            server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        let created = Fixtures.referenceDate
        server.seed(TaskItem(id: "theirs", title: "Paint", projectID: "renovation", createdAt: created))
        server.seed(
            TaskItem(id: "primer", title: "Primer", projectID: "renovation", parentID: "theirs", createdAt: created))
        for (field, value) in [
            ("title", .string("Call Sam")), ("project_id", .null), ("created_at", .number(1_000)),
        ] as [(String, JSONValue)] {
            server.write("mine", field, value, ts: 1)
        }
        for (field, value) in [
            ("task_id", .string("theirs")), ("kind", .string("absolute")), ("fire_at", .number(2_000)),
            ("created_at", .number(1_000)),
        ] as [(String, JSONValue)] {
            server.write("reminder", "bell", field, value, ts: 1)
        }
        await h.repository.refresh()
        try #require(try await h.task("primer")?.parentID == "theirs")
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        return Self.open(h)
    }

    /// Moves `theirs` to the loft. The originals' deletions wait afterwards.
    /// - Returns: the move and the copy of `theirs`.
    private func move(_ s: Setup) async throws -> (command: CommandID, copy: TaskID) {
        let task = try #require(try await s.h.task("theirs"))
        let command = try #require(Command.move(task, toProject: "loft"))
        try await s.repository.perform(command)
        try #require(sentDeletions(s.h).isEmpty)
        try #require(try await queuedDeletions(s.h) == ["theirs", "primer"])
        try #require(try await guarded(s.h).count == 1)
        return (command.id, try #require(await s.repository.replacement(of: "theirs")))
    }

    /// The deletions sent to the server, in order.
    private func sentDeletions(_ h: Harness) -> [SyncOp] {
        h.server.sentOps.filter { $0.entity == "task" && $0.field == "deleted_at" && $0.value != .null }
    }

    private func queuedDeletions(_ h: Harness) async throws -> Set<String> {
        Set(
            try await h.outbox().filter { $0.field == "deleted_at" && jsonValue($0.value) != .null }
                .map(\.entity.id))
    }

    private func guarded(_ h: Harness) async throws -> [GuardedDeletions.Unit] {
        try await h.store.read { try GuardedDeletions.read($0) }
    }

    /// Nothing waits, and neither the guard nor the ledger keeps anything.
    private func expectNothingLeft(_ h: Harness) async throws {
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.read { try $0.syncMetadata(RevokedMoveCopies.stepsKey) } == nil)
        let record: Data? = try await h.store.read { try $0.syncMetadata(GuardedDeletions.key) }
        #expect(record == nil)
        let intents = try await h.store.read { try SharedIntentLedger.intents(for: Self.account, in: $0) }
        #expect(intents.isEmpty)
    }

    private func isLive(_ id: TaskID, on h: Harness) -> Bool {
        h.server.task(id).map { ($0["deleted_at"] ?? .null) == .null } ?? false
    }

    /// Later than everything this device has written.
    private func later(_ h: Harness) -> Int64 {
        Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 1_000_000
    }

    // MARK: - Unchanged

    @Test("Unchanged originals are deleted after a restart, right after a pull", arguments: StoreKind.allCases)
    func unchanged(kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let copy = try await move(s).copy
        // What is nobody's edit of the task does not count.
        let ts = later(s.h)
        s.h.server.write("reminder", "bell", "delivered_at", .number(Double(ts)), ts: ts)
        s.h.server.write("mine", "title", .string("Call Kim"), ts: ts)
        s.h.clock.advance(by: 10 * 86_400)
        let before = s.h.server.syncCalls.count

        // Both go in one request, whatever the batch size.
        let restarted = Self.open(s.h, batchSize: 1)
        await restarted.repository.refresh()
        #expect(s.h.server.syncCalls.dropFirst(before).map(\.ops.count) == [0, 2])
        #expect(Set(sentDeletions(s.h).map(\.entityId)) == ["theirs", "primer"])
        #expect(!isLive("theirs", on: s.h) && !isLive("primer", on: s.h) && isLive(copy, on: s.h))
        try await expectNothingLeft(s.h)
        #expect(try await s.h.store.read { try StoppedMoves.notice($0) } == nil)

        await restarted.repository.refresh()
        #expect(sentDeletions(s.h).count == 2)
    }

    // MARK: - Changed while they wait

    /// What another device does before the deletions are sent.
    enum Change: CaseIterable {
        case edit, subtask, comment, restoredElsewhere, copyDeleted, copyPurged
    }

    @Test("A change that arrives first drops all deletions and nothing else", arguments: Change.allCases)
    func changed(change: Change) async throws {
        let s = try await setUp()
        let (h, server) = (s.h, s.h.server)
        let copy = try await move(s).copy
        // On the second page, after a change that has nothing to do with the move.
        let ts = later(h)
        server.update { $0.pageSize = 1 }
        server.write("loft", "name", .string("Attic"), ts: ts)
        switch change {
        case .edit: server.write("primer", "title", .string("Two primers"), ts: ts)
        case .subtask:
            server.seed(
                TaskItem(
                    id: "late", title: "Late", projectID: "renovation", parentID: "primer",
                    createdAt: Fixtures.referenceDate))
        case .comment:
            for (field, value) in [
                ("task_id", .string("primer")), ("author_id", .string("u-alex")), ("body", .string("Which one?")),
                ("created_at", .number(Double(ts))),
            ] as [(String, JSONValue)] {
                server.write("comment", "question", field, value, ts: ts)
            }
        case .restoredElsewhere: server.write("primer", "deleted_at", .null, ts: ts)
        case .copyDeleted: server.write(copy, "deleted_at", .number(Double(ts)), ts: ts)
        case .copyPurged: server.purge("task", copy.rawValue)
        }
        // A change of the user's own that waits, too.
        let now = h.clock.now
        try await h.store.write { tx in
            let write = FieldWrite(.task, "mine", "title", .string("Call Kim"), previous: .string("Call Sam"))
            try LocalStructure.apply([write], commandID: .generate(), now: now, in: tx)
        }

        let restarted = Self.open(h)
        await restarted.repository.refresh()
        await restarted.repository.refresh()
        #expect(sentDeletions(h).isEmpty)
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
        #expect(isLive("theirs", on: h) && isLive("primer", on: h))
        #expect(server.task("mine")?["title"] == .string("Call Kim"))
        #expect(restarted.repository.syncEngine.currentActivity.lastError == nil)
        try await expectNothingLeft(h)

        // Both are back here, with what the others did.
        #expect(try await h.task("theirs")?.isDeleted == false)
        let primer = try #require(try await h.task("primer"))
        #expect(!primer.isDeleted && primer.parentID == "theirs")
        switch change {
        case .edit: #expect(primer.title == "Two primers")
        case .subtask: #expect(try await h.task("late")?.isDeleted == false)
        case .comment: #expect(try await h.store.commentsSnapshot(of: "primer").map(\.body) == ["Which one?"])
        case .restoredElsewhere, .copyDeleted, .copyPurged: #expect(primer.title == "Primer")
        }
    }

    /// Why the approval to delete ends.
    enum Loss: CaseIterable { case readOnly, newOwner, projectGone, restored }

    @Test("Lost access or a restored server drops the deletions without blocking sync", arguments: Loss.allCases)
    func approvalLost(loss: Loss) async throws {
        let s = try await setUp()
        let h = s.h
        _ = try await move(s)
        switch loss {
        case .readOnly: h.server.update { $0.memberships = Self.memberships(sourceRole: "viewer") }
        case .newOwner: h.server.update { $0.memberships = Self.memberships(sourceOwner: "u-sam") }
        case .projectGone: h.server.update { $0.memberships = Self.memberships(withSource: false) }
        case .restored: h.server.restoreEmptyBackup(generation: "generation-2")
        }

        let restarted = Self.open(h)
        await restarted.repository.refresh()
        #expect(sentDeletions(h).isEmpty)
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
        #expect(try await queuedDeletions(h).isEmpty)
        #expect(try await guarded(h).isEmpty)
        if loss == .projectGone {
            #expect(try await h.store.read { try PurgedUnsentChanges.count($0) } == 0)
            #expect(try await h.task("theirs") == nil)
            #expect(try await h.task("primer") == nil)
        }
        if loss == .readOnly || loss == .newOwner {
            #expect(try await h.task("theirs")?.isDeleted == false)
            #expect(try await h.task("primer")?.isDeleted == false)
            #expect(restarted.repository.syncEngine.currentActivity.lastError == nil)
            try await expectNothingLeft(h)
        }
        if loss == .restored { #expect(try await h.task("theirs")?.isDeleted == false) }
    }

    // MARK: - On the way

    enum Refusal: CaseIterable, Sendable {
        case localSize, serverSize, invalid
    }

    @Test("An outright refusal never splits or resends part of the tree", arguments: Refusal.allCases)
    func refusedTree(reason: Refusal) async throws {
        let s = try await setUp()
        let h = s.h
        let copy = try await move(s).copy
        await s.line.beforeNextDeletion {
            switch reason {
            case .localSize: throw SyncPreflightError.bodyTooLarge
            case .serverSize: throw OpenTodoRefusal(statusCode: 413, code: .tooLarge)
            case .invalid: throw OpenTodoRefusal(statusCode: 400, code: .invalidOp)
            }
        }
        await s.repository.refresh()
        await Self.open(h).repository.refresh()
        #expect(sentDeletions(h).isEmpty)
        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task("primer")?.isDeleted == false)
        #expect(isLive(copy, on: h))
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
        try await expectNothingLeft(h)
    }

    @Test("A request held up before it left is checked again with a new pull", arguments: [false, true])
    func stoppedBeforeSending(edited: Bool) async throws {
        let s = try await setUp()
        let h = s.h
        _ = try await move(s)
        let ts = later(h)
        // The app is suspended after the request was planned: the ops count as attempted, but
        // the transport refuses to send them with memberships that old.
        await s.line.beforeNextDeletion {
            h.clock.advance(by: 600)
            if edited { h.server.write("theirs", "title", .string("Plaster"), ts: ts) }
        }
        await s.repository.refresh()
        if edited {
            #expect(sentDeletions(h).isEmpty)
            #expect(try await queuedDeletions(h).isEmpty)
        }

        await s.repository.refresh()
        #expect(Set(sentDeletions(h).map(\.entityId)) == (edited ? [] : ["theirs", "primer"]))
        #expect(try await h.task("theirs")?.isDeleted == !edited)
        #expect(try await h.task("theirs")?.title == (edited ? "Plaster" : "Paint"))
        try await expectNothingLeft(h)
    }

    @Test(
        "The replacement project must still be live and have the same owner", arguments: [false, true], [false, true])
    func replacementProject(undo: Bool, transfer: Bool) async throws {
        let s = try await setUp()
        let h = s.h
        let (command, copy) = try await move(s)
        if undo { try await s.repository.undo(command) }
        let before = sentDeletions(h).count
        if transfer {
            h.server.update {
                $0.memberships = undo ? Self.memberships(sourceOwner: "u-sam") : Self.memberships(targetOwner: "u-sam")
            }
        } else {
            let ts = later(h)
            h.server.write("project", undo ? "renovation" : "loft", "deleted_at", .number(Double(ts)), ts: ts)
        }
        await Self.open(h).repository.refresh()
        #expect(sentDeletions(h).count == before)
        #expect(isLive(undo ? copy : "theirs", on: h))
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
        try await expectNothingLeft(h)
    }

    @Test("A rejected token proves non-delivery only for this attempt", arguments: [false, true])
    func refusedToken(afterTimeout: Bool) async throws {
        let s = try await setUp()
        let h = s.h
        _ = try await move(s)
        if afterTimeout {
            await s.line.beforeNextDeletion { throw AppError.timeout() }
            await s.repository.refresh()
        }
        await s.line.beforeNextDeletion {
            throw OpenTodoRefusal(statusCode: 401, code: .unauthorized)
        }
        await s.repository.refresh()
        let unit = try #require(try await guarded(h).first)
        #expect(unit.phase == .waiting)
        #expect((unit.uncertain == true) == afterTimeout)
        h.server.write("theirs", "title", .string("New title"), ts: later(h))
        await Self.open(h).repository.refresh()
        #expect(sentDeletions(h).isEmpty)
        #expect(try await queuedDeletions(h).count == (afterTimeout ? 2 : 0))
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
    }

    @Test("An ambiguous deletion is never retried over an edit", arguments: [false, true], [false, true])
    func editedDuringInterruption(undo: Bool, answerLost: Bool) async throws {
        let s = try await setUp()
        let h = s.h
        let (command, copy) = try await move(s)
        if undo { try await s.repository.undo(command) }
        if answerLost {
            await s.line.loseNextDeletionAnswer()
        } else {
            await s.line.beforeNextDeletion { throw AppError.timeout() }
        }
        await s.repository.refresh()
        let before = sentDeletions(h).count
        #expect(try await guarded(h).map(\.phase) == [.submitted])
        let target: TaskID = undo ? copy : "theirs"
        h.server.write(target, "title", .string("Plaster"), ts: later(h))
        let restarted = Self.open(h)
        await restarted.repository.refresh()
        await restarted.repository.refresh()
        #expect(sentDeletions(h).count == before)
        #expect(isLive(target, on: h) == !answerLost)
        #expect(try await h.store.read { try StoppedMoves.notice($0) } != nil)
        #expect(try await queuedDeletions(h).count == 2)
        let intents = try await h.store.read { try SharedIntentLedger.intents(for: Self.account, in: $0) }
        #expect(intents.count == 2 && intents.allSatisfy { $0.revokedAt != nil })
    }

    @Test("Deletions whose answer was lost are sent again, never dropped")
    func uncertainOutcome() async throws {
        let s = try await setUp()
        let h = s.h
        _ = try await move(s)
        await s.line.loseNextDeletionAnswer()
        await s.repository.refresh()
        let first = sentDeletions(h).map(\.id)
        #expect(first.count == 2)
        #expect(try await queuedDeletions(h) == ["theirs", "primer"])
        #expect(try await guarded(h).map(\.phase) == [.submitted])

        // The server has them, but no pull ever says so. Neither tree changed.
        await Self.open(h).repository.refresh()
        #expect(sentDeletions(h).map(\.id) == first + first)
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(try await h.store.read { try StoppedMoves.notice($0) } == nil)
        #expect(!isLive("theirs", on: h) && !isLive("primer", on: h))
        try await expectNothingLeft(h)
    }

    // MARK: - Undo

    @Test("A copy that is edited before an undo deletes it stays, beside the original")
    func undoKeepsEditedCopy() async throws {
        let s = try await setUp()
        let h = s.h
        let (command, copy) = try await move(s)
        try await s.repository.undo(command)
        // The move's own deletions were sent first. The copies' wait now.
        #expect(Set(sentDeletions(h).map(\.entityId)) == ["theirs", "primer"])
        #expect(try await queuedDeletions(h).contains(copy.rawValue))
        #expect(try await guarded(h).map(\.kept) == [["theirs", "primer"]])

        h.server.write(copy, "title", .string("Plaster"), ts: later(h))
        await Self.open(h).repository.refresh()
        #expect(sentDeletions(h).count == 2)
        #expect(isLive(copy, on: h) && isLive("theirs", on: h) && isLive("primer", on: h))
        #expect(try await h.task(copy)?.title == "Plaster")
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(try await h.task("theirs")?.isDeleted == false)
        try await expectNothingLeft(h)
    }

    @Test("Undo changes nothing when its own sync finds the originals edited")
    func undoAfterDroppedDeletions() async throws {
        let s = try await setUp()
        let h = s.h
        let (command, copy) = try await move(s)
        h.server.write("theirs", "title", .string("Plaster"), ts: later(h))
        await #expect(throws: SharedDisclosureError.changed) { try await s.repository.undo(command) }
        #expect(sentDeletions(h).isEmpty)
        #expect(isLive(copy, on: h) && isLive("theirs", on: h))
        #expect(try await h.task("theirs")?.title == "Plaster")
        #expect(try await h.task("theirs")?.isDeleted == false)
        try await expectNothingLeft(h)
    }
}
#endif
