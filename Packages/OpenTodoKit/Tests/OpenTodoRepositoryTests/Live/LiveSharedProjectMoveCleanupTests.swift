#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: the copies of a move between two shared projects that the encrypted transport
/// held back before it posted anything. They go again when the move ends, because copies for a
/// project the account lost would hold back every later upload. Copies that may have arrived
/// and everything else that waits stay.
@Suite("LiveRepository: unsent copies of a move between shared projects")
struct LiveSharedProjectMoveCleanupTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    private static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)

    /// Checks and seals like the app's session, and lets something happen on the way.
    actor Gate: MembershipAwareTransport {
        typealias Event = @Sendable () async throws -> Void

        nonisolated let intentAccount = LiveSharedProjectMoveCleanupTests.account
        let sessionID = UUID()
        /// The tasks whose creation was planned, sent or not.
        private(set) var planned: Set<TaskID> = []
        private let client: OpenTodoClient
        private let outbox: EncryptedOutbox
        private let cipher: EncryptedExchange
        private let clock: TestClock
        private var beforeCheck: Event?
        private var beforePost: Event?
        private var losesAnswers = false

        init(_ h: Harness) throws {
            let account = LiveSharedProjectMoveCleanupTests.account
            client = h.client
            clock = h.clock
            outbox = EncryptedOutbox(accountID: account.accountID, server: account.server, store: h.store)
            cipher = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        }

        /// Runs `event` once, when the next changes are planned and nothing of them was checked.
        func beforeNextCheck(_ event: @escaping Event) { beforeCheck = event }

        /// Runs `event` once, when the next changes passed the checks and are about to be posted.
        func beforeNextPost(_ event: @escaping Event) { beforePost = event }

        /// From now on the server gets every change, and the answer is lost.
        func loseAnswers() { losesAnswers = true }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            try await exchange(request, observation: nil, session: sessionID)
        }

        func exchange(
            _ request: SyncRequest, observation: MembershipObservation?, session: UUID
        ) async throws -> SyncResponse {
            planned.formUnion(
                request.ops.filter { $0.entity == "task" && $0.field == "created_at" }.map { TaskID($0.entityId) })
            if !request.ops.isEmpty, let event = beforeCheck {
                beforeCheck = nil
                try await event()
            }
            let authorization = try await outbox.authorizeShared(
                request, user: intentAccount.user, observation: observation, now: clock.now)
            guard authorization.isAuthorized else {
                if authorization.refused == [.membershipsStale] { throw SyncPreflightError.refreshMemberships }
                throw EncryptedExchange.Failure.unresolvedScope
            }
            let sealed = try cipher.sending(request, scope: authorization.exchangeScope(for:))
            if !request.ops.isEmpty, let event = beforePost {
                beforePost = nil
                try await event()
            }
            let response = try await client.sync(sealed)
            if losesAnswers, !request.ops.isEmpty { throw AppError.timeout() }
            return try cipher.receiving(response)
        }
    }

    private struct Confirms: SharedDisclosureConfirming {
        func confirm(_ request: SharedDisclosureRequest) async -> Bool { true }
    }

    private struct Setup {
        let h: Harness
        let repository: LiveRepository
        let gate: Gate
    }

    private static func membership(_ project: String, role: String = "editor", owner: String = "u-alex") -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string(role), "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
            ]),
        ])
    }

    private static let bothProjects = [membership("loft"), membership("renovation")]

    /// The shared project renovation holds `theirs` with the subtask `primer`; loft is shared and
    /// empty. `mine` is a private task.
    private func setUp(_ kind: StoreKind = .inMemory, batchSize: Int = 500) async throws -> Setup {
        let h = try await Harness(kind, userID: Self.me)
        h.server.update { $0.memberships = Self.bothProjects }
        for (index, project) in ["loft", "renovation"].enumerated() {
            h.server.write("project", project, "name", .string(project.capitalized), ts: 1)
            h.server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        let created = Fixtures.referenceDate
        h.server.seed(
            TaskItem(id: "theirs", title: "Paint", notes: "Two coats", projectID: "renovation", createdAt: created))
        h.server.seed(
            TaskItem(id: "primer", title: "Primer", projectID: "renovation", parentID: "theirs", createdAt: created))
        h.server.seed(TaskItem(id: "mine", title: "Call", createdAt: created))
        h.server.write("mine", "project_id", .null, ts: 1)
        await h.repository.refresh()
        try #require(try await h.task("primer")?.parentID == "theirs")
        try #require(try await h.task("mine") != nil)
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        let gate = try Gate(h)
        let repository = LiveRepository(
            store: h.store, transport: gate, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, batchSize: batchSize, jitter: { 0.5 }),
            dayChanges: .never, userID: Self.me,
            disclosureGate: SharedDisclosureGate(
                accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue,
                presenter: Confirms(), sessionID: { await gate.sessionID }))
        return Setup(h: h, repository: repository, gate: gate)
    }

    private func move(_ h: Harness) async throws -> Command {
        let task = try #require(try await h.task("theirs"))
        return try #require(Command.move(task, toProject: "loft"))
    }

    /// An edit of the private task, made while the move is on its way.
    private static func editMine(_ h: Harness) async throws {
        let now = h.clock.now
        try await h.store.write { tx in
            let write = FieldWrite(.task, "mine", "title", .string("Call back"), previous: .string("Call"))
            try LocalStructure.apply([write], commandID: .generate(), now: now, in: tx)
        }
    }

    /// The originals are live here and on the server, and nothing ever deletes them.
    private func expectOriginals(_ h: Harness) async throws {
        for id in ["theirs", "primer"] as [TaskID] {
            #expect(try await h.task(id)?.isDeleted == false)
            #expect((h.server.task(id)?["deleted_at"] ?? .null) == .null)
        }
        try await expectNoDeletion(h)
    }

    private func expectNoDeletion(_ h: Harness) async throws {
        #expect(!h.server.sentOps.contains { $0.field == "deleted_at" && $0.value != .null })
        #expect(try await !h.outbox().contains { $0.field == "deleted_at" && jsonValue($0.value) != .null })
    }

    /// Only the private edit waits, and the next sync sends it, sealed.
    private func expectPrivateUploads(_ s: Setup) async throws {
        #expect(try await s.h.outbox().map(\.entity) == [.task("mine")])
        await s.repository.refresh()
        #expect(try await s.h.outbox().isEmpty)
        guard case let .string(sealed)? = s.h.server.task("mine")?["title"] else {
            Issue.record("The private edit did not reach the server")
            return
        }
        #expect(sealed.hasPrefix("enc:"))
    }

    /// What ends the user's right to write the copies while they wait.
    enum Loss: CaseIterable {
        case destinationGone, newOwner, readOnly

        var memberships: [JSONValue] {
            typealias Tests = LiveSharedProjectMoveCleanupTests
            let renovation = Tests.membership("renovation")
            return switch self {
            case .destinationGone: [renovation]
            case .newOwner: [Tests.membership("loft", owner: "u-sam"), renovation]
            case .readOnly: [Tests.membership("loft", role: "viewer"), renovation]
            }
        }
    }

    @Test(
        "Copies held back before they were posted go again and block nothing", arguments: Loss.allCases,
        StoreKind.allCases)
    func withdrawsUnsentCopies(loss: Loss, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let h = s.h
        await s.gate.beforeNextCheck {
            h.server.update { $0.memberships = loss.memberships }
            try await Self.editMine(h)
        }
        let before = h.server.taskIDs
        let command = try await move(h)
        // Access changed. It is not reported as a missing connection.
        await #expect(throws: SharedDisclosureError.changed) { try await s.repository.perform(command) }

        let copies = await s.gate.planned
        #expect(copies.count == 2)
        for copy in copies { #expect(try await h.task(copy) == nil) }
        #expect(h.server.sentOps.isEmpty && h.server.taskIDs == before)
        #expect(await s.repository.replacement(of: "theirs") == nil)
        let intents = try await h.store.read { try SharedIntentLedger.intents(for: Self.account, in: $0) }
        #expect(intents.isEmpty)
        try await expectOriginals(h)
        try await expectPrivateUploads(s)
        #expect(h.server.taskIDs == before)
        try await expectOriginals(h)

        // Nothing happened, so the same move works once access is back.
        guard loss == .newOwner else { return }
        h.server.update { $0.memberships = Self.bothProjects }
        await s.repository.refresh()
        try await s.repository.perform(command)
        #expect(h.server.taskIDs.count == before.count + 2)
    }

    @Test("A split move keeps the copy the server has and drops the one it can never get")
    func dropsTheRemainder() async throws {
        // One task per request.
        let s = try await setUp(batchSize: 1)
        let h = s.h
        await s.gate.beforeNextPost {
            h.server.update { $0.memberships = Loss.newOwner.memberships }
            try await Self.editMine(h)
        }
        let before = h.server.taskIDs
        let command = try await move(h)
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }

        let sent = h.server.taskIDs.subtracting(before)
        #expect(sent.count == 1)
        let unsent = await s.gate.planned.filter { !sent.contains($0.rawValue) }
        #expect(unsent.count == 1)
        for copy in unsent { #expect(try await h.task(copy) == nil) }
        try await expectOriginals(h)
        try await expectPrivateUploads(s)

        // Delivered again, the same command never copies a second time.
        h.server.update { $0.memberships = Self.bothProjects }
        await s.repository.refresh()
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }
        #expect(h.server.taskIDs.subtracting(before) == sent)
        try await expectOriginals(h)
    }

    @Test("Copies that may have reached the server stay queued")
    func keepsCopiesThatMayHaveArrived() async throws {
        let s = try await setUp()
        // The first attempt is held back to read the memberships. The second one is posted.
        await s.gate.loseAnswers()
        let command = try await move(s.h)
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }
        let copies = await s.gate.planned
        #expect(copies.count == 2)
        let waiting = try await s.h.outbox().map(\.entity)
        #expect(Set(waiting) == Set(copies.map { EntityRef.task($0) }))
        for copy in copies { #expect(try await s.h.task(copy) != nil) }
        try await expectOriginals(s.h)
    }

    @Test("Losing the project the task comes from deletes nothing on the server")
    func sourceGone() async throws {
        let s = try await setUp()
        let h = s.h
        await s.gate.beforeNextCheck { h.server.update { $0.memberships = [Self.membership("loft")] } }
        let command = try await move(h)
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }
        await s.repository.refresh()
        #expect(try await h.outbox().isEmpty)
        for id in ["theirs", "primer"] as [TaskID] {
            #expect((h.server.task(id)?["deleted_at"] ?? .null) == .null)
        }
        try await expectNoDeletion(h)
    }
}
#endif
