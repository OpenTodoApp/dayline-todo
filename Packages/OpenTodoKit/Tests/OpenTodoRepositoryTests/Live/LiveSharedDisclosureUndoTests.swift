#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: undo and redo of a confirmed move of a personal task into a shared project in
/// an encrypted Debug session. The undo takes the copies back under the move's consent and
/// records their ops in the same transaction; a redo discloses them anew and asks again.
/// Anything declined, stale or changed writes nothing and keeps the history.
@Suite("LiveRepository: undo and redo of a confirmed disclosure")
struct LiveSharedDisclosureUndoTests {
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

    /// Answers moves with `true`, redos with ``Answers/redo``, and keeps every request.
    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _redo = true
        private var _requests: [SharedDisclosureRequest] = []
        /// Runs while a redo is asked, before it is answered.
        private var _whileRedoAsked: (@Sendable () async -> Void)?

        var redo: Bool {
            get { lock.withLock { _redo } }
            set { lock.withLock { _redo = newValue } }
        }
        var requests: [SharedDisclosureRequest] { lock.withLock { _requests } }
        var whileRedoAsked: (@Sendable () async -> Void)? {
            get { lock.withLock { _whileRedoAsked } }
            set { lock.withLock { _whileRedoAsked = newValue } }
        }

        fileprivate func add(_ request: SharedDisclosureRequest) { lock.withLock { _requests.append(request) } }
    }

    struct Confirmer: SharedDisclosureConfirming {
        let answers: Answers

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            answers.add(request)
            guard request.operation == .redoMoveTaskAcrossScopes else { return true }
            if let hook = answers.whileRedoAsked { await hook() }
            return answers.redo
        }
    }

    /// The pulled store, and an encrypted-session repository on it.
    private func session(_ answers: Answers) async throws -> (Harness, LiveRepository) {
        let h = try await Harness(
            projects: [
                Project(id: "renovation", name: "Renovation", position: 1),
                Project(id: "garden", name: "Garden", position: 2),
            ], userID: Self.me)
        h.server.update { $0.memberships = Self.memberships }
        // A local row alone is not proof that the original project is personal.
        h.server.write("project", "garden", "name", .string("Garden"), ts: 1)
        h.server.seed(
            TaskItem(id: "own", title: "Private dentist visit", projectID: "garden", createdAt: Fixtures.referenceDate))
        h.server.seed(
            TaskItem(id: "theirs", title: "Paint", projectID: "renovation", createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
        }
        let gate = SharedDisclosureGate(
            accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue,
            presenter: Confirmer(answers: answers))
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me,
            disclosureGate: gate)
        return (h, repository)
    }

    /// Moves "own" into the shared project, confirmed, and returns the move and the copy.
    private func moveOwn(_ h: Harness, _ repository: LiveRepository, attempted: Bool = true) async throws
        -> (CommandID, TaskID)
    {
        let task = try #require(try await h.task("own"))
        let command = Command.move(
            id: .generate(), taskID: "own", from: task.placement, to: TaskPlacement(projectID: "renovation"))
        try await repository.perform(command)
        let copy = try #require(await repository.replacement(of: "own"))
        if attempted {
            try await h.store.write { tx in
                let ops = try tx.pendingOps(.command(command.id), limit: nil)
                try tx.incrementAttempts(ofOps: ops.map(\.id))
            }
        }
        h.clock.advance(by: 5)
        return (command.id, copy)
    }

    private func intents(_ h: Harness) async throws -> [SharedIntent] {
        try await h.store.read { tx in try SharedIntentLedger.intents(for: Self.account, in: tx) }
    }

    private func ops(_ h: Harness, _ command: CommandID) async throws -> [PendingOp] {
        try await h.store.pendingOps(.command(command), limit: nil)
    }

    /// The ledger's verdict on the whole outbox, with memberships observed now.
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

    private func consent(of intent: SharedIntent) -> DisclosureConsent? {
        guard case .disclosedPersonal(let consent) = intent.origin else { return nil }
        return consent
    }

    /// Replaces the project owner in the cached memberships, as a pull would.
    private static func setOwner(_ owner: String, from previous: String = "u-alex", in store: any LocalStore)
        async throws
    {
        try await store.write { tx in
            guard let data = try tx.syncMetadata("memberships") else { throw CancellationError() }
            let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: previous, with: owner)
            try tx.setSyncMetadata(Data(text.utf8), for: "memberships")
        }
    }

    // MARK: - Undo

    @Test("Undo before sync drops the whole disclosure and redo requires a fresh confirmed copy")
    func neverSent() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository, attempted: false)
        let undoID = try await repository.undo(moveID)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task(copy) == nil)
        #expect(answers.requests.count == 1)
        let redo = try await repository.undo(undoID)
        let next = try #require(await repository.replacement(of: "own"))
        #expect(next != copy)
        #expect(answers.requests.count == 2)
        #expect(answers.requests.last?.commandID == redo)
        #expect(try await authorization(h).isAuthorized)
        try await repository.undo(redo)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(next) == nil)
    }

    @Test("A local undo cannot silently delete an edit on the new copy")
    func dependentEdit() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository, attempted: false)
        let changes = TaskChanges(title: .init(old: "Private dentist visit", new: "Keep me"))
        let edit = try await repository.perform(.update(id: .generate(), taskID: copy, changes: changes))
        let pending = try await h.outbox()
        await #expect(throws: LocalStoreError.commandNotCancellable(moveID)) {
            try await repository.undo(moveID)
        }
        #expect(try await h.outbox() == pending)
        #expect(try await h.task(copy)?.title == "Keep me")
        try await repository.undo(edit)
        try await repository.undo(moveID)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(copy) == nil)
    }

    @Test("Undo takes the copy back without asking and records only its op, under the move's consent")
    func undoWithdraws() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository)
        let moveIntents = try await intents(h)
        let moveConsent = try #require(moveIntents.first.flatMap(consent(of:)))

        let undoID = try await repository.undo(moveID)

        #expect(answers.requests.count == 1)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task(copy)?.isDeleted == true)
        let undoOps = try await ops(h, undoID)
        #expect(Set(undoOps.map(\.entity.id)) == ["own", copy.rawValue])
        let copyOp = try #require(undoOps.first { $0.entity.id == copy.rawValue })
        let recorded = try await intents(h)
        let added = recorded.filter { intent in !moveIntents.contains { $0.opID == intent.opID } }
        #expect(added.map(\.opID) == [copyOp.id.rawValue])
        #expect(added.first.flatMap(consent(of:)) == moveConsent)
        #expect(added.first?.projectID == "renovation")
        #expect(added.first?.ownerID == "u-alex")
        // The original's restore stays personal and unrecorded.
        #expect(!recorded.contains { $0.entity.id == "own" })
        #expect(try await authorization(h).isAuthorized)
        await #expect(throws: CommandError.alreadyUndone(moveID)) { try await repository.undo(moveID) }
    }

    @Test("An owner change since the move refuses the undo, writes nothing and keeps it available")
    func undoWithChangedOwner() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository)
        let outbox = try await h.outbox().map(\.id)
        let recorded = try await intents(h)

        try await Self.setOwner("u-sam", in: h.store)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(moveID) }
        #expect(try await h.outbox().map(\.id) == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("own")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)

        try await Self.setOwner("u-alex", from: "u-sam", in: h.store)
        let undoID = try await repository.undo(moveID)
        #expect(try await !ops(h, undoID).isEmpty)
        #expect(try await h.task("own")?.isDeleted == false)
    }

    @Test("A project that is no longer shared refuses the undo in its transaction and keeps it available")
    func undoAfterLeavingProject() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, _) = try await moveOwn(h, repository)
        let outbox = try await h.outbox().map(\.id)
        let saved = try await h.store.read { tx in try tx.syncMetadata("memberships") }

        try await h.store.write { tx in try tx.setSyncMetadata(JSONCoding.encode([String]()), for: "memberships") }
        await #expect(throws: (any Error).self) { try await repository.undo(moveID) }
        #expect(try await h.outbox().map(\.id) == outbox)
        #expect(try await h.task("own")?.isDeleted == true)

        try await h.store.write { tx in try tx.setSyncMetadata(saved, for: "memberships") }
        try await repository.undo(moveID)
        #expect(try await h.task("own")?.isDeleted == false)
    }

    // MARK: - Redo

    @Test("Redo asks again, and records the copy's op with the new consent; undoing it again asks nothing")
    func redoAsksAgain() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository)
        let undoID = try await repository.undo(moveID)
        h.clock.advance(by: 5)
        let before = try await intents(h)

        let redoID = try await repository.undo(undoID)

        #expect(answers.requests.count == 2)
        let request = try #require(answers.requests.last)
        #expect(request.operation == .redoMoveTaskAcrossScopes)
        #expect(request.commandID == redoID)
        #expect(request.taskID == "own")
        #expect(request.destinationProjectID == "renovation")
        #expect(request.destinationName == "Renovation")
        #expect(request.ownerID == "u-alex")
        #expect(request.title == "Private dentist visit")
        #expect(request.taskCount == 1)
        #expect(request.accountID == "home")
        #expect(try await h.task("own")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
        let redoOps = try await ops(h, redoID)
        #expect(Set(redoOps.map(\.entity.id)) == ["own", copy.rawValue])
        let copyOp = try #require(redoOps.first { $0.entity.id == copy.rawValue })
        let added = try await intents(h).filter { intent in !before.contains { $0.opID == intent.opID } }
        #expect(added.map(\.opID) == [copyOp.id.rawValue])
        let redoConsent = try #require(added.first.flatMap(consent(of:)))
        #expect(redoConsent.grantedAt == JSONCoding.milliseconds(h.clock.now))
        #expect(redoConsent.source == ScopeEntity(kind: "task", id: "own"))
        #expect(redoConsent.projectID == "renovation")
        #expect(try await authorization(h).isAuthorized)

        // Undo of the redo takes the copy back again under the redo's consent, unasked.
        let again = try await repository.undo(redoID)
        #expect(answers.requests.count == 2)
        #expect(try await h.task(copy)?.isDeleted == true)
        let againOp = try #require(try await ops(h, again).first { $0.entity.id == copy.rawValue })
        let againIntent = try #require(try await intents(h).first { $0.opID == againOp.id.rawValue })
        #expect(consent(of: againIntent) == redoConsent)
        #expect(try await authorization(h).isAuthorized)
    }

    @Test("A declined redo writes nothing and stays available")
    func redoDeclined() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository)
        let undoID = try await repository.undo(moveID)
        let outbox = try await h.outbox().map(\.id)
        let recorded = try await intents(h)

        answers.redo = false
        await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(undoID) }
        #expect(try await h.outbox().map(\.id) == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task(copy)?.isDeleted == true)

        answers.redo = true
        try await repository.undo(undoID)
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(answers.requests.count == 3)
    }

    @Test("A copy changed while the redo is asked refuses it; the redo stays available")
    func redoChangedWhileAsked() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, copy) = try await moveOwn(h, repository)
        let undoID = try await repository.undo(moveID)
        let outbox = try await h.outbox().map(\.id)
        let recorded = try await intents(h)
        let store = h.store
        answers.whileRedoAsked = {
            // Another member renames the copy, as a pull would apply it.
            _ = try? await store.write { tx in
                guard var row = try tx.task(copy) else { return }
                row.title = "Renamed by Alex"
                try tx.upsertTask(row)
            }
        }

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undoID) }
        #expect(try await h.outbox().map(\.id) == outbox)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("own")?.isDeleted == false)

        answers.whileRedoAsked = nil
        try await repository.undo(undoID)
        #expect(answers.requests.last?.title == "Renamed by Alex")
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(try await authorization(h).isAuthorized)
    }

    @Test("An owner change while the redo is asked refuses it")
    func redoOwnerChangedWhileAsked() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, _) = try await moveOwn(h, repository)
        let undoID = try await repository.undo(moveID)
        let outbox = try await h.outbox().map(\.id)
        let store = h.store
        answers.whileRedoAsked = { try? await Self.setOwner("u-sam", in: store) }

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undoID) }
        #expect(try await h.outbox().map(\.id) == outbox)
        #expect(try await h.task("own")?.isDeleted == false)
    }

    @Test("A second redo of the same undo while the first is asked is refused")
    func redoTwiceWhileAsked() async throws {
        let answers = Answers()
        let (h, repository) = try await session(answers)
        let (moveID, _) = try await moveOwn(h, repository)
        let undoID = try await repository.undo(moveID)
        let second = SecondAttempt()
        answers.whileRedoAsked = {
            do {
                _ = try await repository.undo(undoID)
                second.result = "written"
            } catch let error as CommandError {
                second.result = error == .alreadyUndone(undoID) ? "alreadyUndone" : "other"
            } catch {
                second.result = "other"
            }
        }

        let redoID = try await repository.undo(undoID)
        #expect(second.result == "alreadyUndone")
        #expect(answers.requests.count == 2)
        #expect(try await ops(h, redoID).count == 2)
        #expect(try await h.task("own")?.isDeleted == true)
    }

    // MARK: - Ordinary accounts

    @Test("Without a disclosure gate, undo and redo of a move into a shared project work as before")
    func ordinaryAccount() async throws {
        let answers = Answers()
        let (h, _) = try await session(answers)
        let repository = h.repository
        let task = try #require(try await h.task("own"))
        let command = Command.move(
            id: .generate(), taskID: "own", from: task.placement, to: TaskPlacement(projectID: "renovation"))
        try await repository.perform(command)
        let copy = try #require(await repository.replacement(of: "own"))

        let undoID = try await repository.undo(command.id)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task(copy)?.isDeleted == true)
        let redoID = try await repository.undo(undoID)
        #expect(try await h.task("own")?.isDeleted == true)
        #expect(try await h.task(copy)?.isDeleted == false)
        #expect(try await !ops(h, redoID).isEmpty)
        #expect(answers.requests.isEmpty)
        #expect(try await intents(h).isEmpty)
    }
}

/// The outcome of a second redo started while the first one is asked.
private final class SecondAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var result: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif
