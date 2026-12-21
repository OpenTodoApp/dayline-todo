#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: in an encrypted Debug session a move of a personal task into a shared
/// project is written only after the user confirmed exactly that move, and its copy ops
/// are recorded in the sharing-intent ledger in the same transaction.
@Suite("LiveRepository: confirmed disclosure to shared projects")
struct LiveSharedDisclosureTests {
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

    /// Answers with `answer` and keeps every request it was shown.
    actor Confirmer: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []
        private let answer: @Sendable (SharedDisclosureRequest) async -> Bool

        init(_ answer: @escaping @Sendable (SharedDisclosureRequest) async -> Bool) { self.answer = answer }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            return await answer(request)
        }
    }

    /// The pulled store, and an encrypted-session repository on it with `confirmer`.
    private func session(_ confirmer: Confirmer) async throws -> (Harness, LiveRepository) {
        let h = try await Harness(
            projects: [
                Project(id: "renovation", name: "Renovation", position: 1),
                Project(id: "garden", name: "Garden", position: 2),
            ], userID: Self.me)
        h.server.update { $0.memberships = Self.memberships }
        h.server.seed(
            TaskItem(id: "own", title: "Private dentist visit", projectID: "garden", createdAt: Fixtures.referenceDate))
        h.server.seed(
            TaskItem(id: "theirs", title: "Paint", projectID: "renovation", createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
        }
        let gate = SharedDisclosureGate(
            accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue, presenter: confirmer)
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me,
            disclosureGate: gate)
        return (h, repository)
    }

    private func move(_ h: Harness, _ id: TaskID, to project: ProjectID?) async throws -> Command {
        let task = try #require(try await h.task(id))
        return .move(id: .generate(), taskID: id, from: task.placement, to: TaskPlacement(projectID: project))
    }

    private func intents(_ h: Harness) async throws -> [SharedIntent] {
        try await h.store.read { tx in try SharedIntentLedger.intents(for: Self.account, in: tx) }
    }

    @Test("A declined confirmation writes nothing")
    func declined() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        let command = try await move(h, "own", to: "renovation")

        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("own")?.isDeleted == false)
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .moveTaskAcrossScopes)
        #expect(request.commandID == command.id)
        #expect(request.taskID == "own")
        #expect(request.sourceProjectID == "garden")
        #expect(request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex")
        #expect(request.user == Self.me.rawValue)
        #expect(request.accountID == "home")
        #expect(request.taskCount == 1)
    }

    @Test("A confirmed move records its copy ops, and only those, with the user's consent")
    func confirmed() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let command = try await move(h, "own", to: "renovation")

        try await repository.perform(command)
        let ops = try await h.outbox()
        let copyOps = ops.filter { $0.entity.id != "own" }
        try #require(!copyOps.isEmpty)
        let recorded = try await intents(h)
        #expect(Set(recorded.map(\.opID)) == Set(copyOps.map(\.id.rawValue)))
        #expect(recorded.allSatisfy { $0.projectID == "renovation" && $0.ownerID == "u-alex" })
        for intent in recorded {
            guard case .disclosedPersonal(let consent) = intent.origin else {
                Issue.record("Expected a disclosed personal origin")
                continue
            }
            #expect(consent.user == Self.me.rawValue)
            #expect(consent.projectID == "renovation")
            #expect(consent.source == ScopeEntity(kind: "task", id: "own"))
        }
        #expect(try await h.task("own")?.isDeleted == true)
        #expect(await confirmer.requests.count == 1)
    }

    @Test("Content that changes while the user is asked refuses the move")
    func changedWhileAsked() async throws {
        let holder = HarnessBox()
        let confirmer = Confirmer { _ in
            guard let h = holder.harness else { return true }
            h.server.write("own", "title", .string("Changed elsewhere"), ts: 50)
            await h.repository.refresh()
            return true
        }
        let (h, repository) = try await session(confirmer)
        holder.harness = h
        let command = try await move(h, "own", to: "renovation")

        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A move out of a shared project discloses nothing and asks nothing")
    func outOfShared() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        try await repository.perform(try await move(h, "theirs", to: nil))
        #expect(await confirmer.requests.isEmpty)
        #expect(try await !h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }
}

/// Hands the harness to a confirmer made before it.
private final class HarnessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Harness?
    var harness: Harness? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif
