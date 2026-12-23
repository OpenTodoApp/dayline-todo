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
        let ops = try await h.outbox()
        let removed = try #require(ops.first { $0.entity == .task("theirs") && $0.field == "deleted_at" })
        let records = try await intents(h)
        #expect(records.map(\.opID) == [removed.id.rawValue])
        #expect(records.first?.origin == .removedFromShared)
    }
}

extension LiveSharedDisclosureTests {
    private func enableEncryption(_ h: Harness) async throws {
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
    }

    private func editText() -> Command {
        .update(
            id: .generate(), taskID: "theirs",
            changes: TaskChanges(title: .init(old: "Paint", new: "Paint door"), notes: .init(old: nil, new: "Blue")))
    }

    @Test("Only the selected shared task's confirmed text fields receive records")
    func confirmedText() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let command = editText()
        try await repository.perform(command)
        try await repository.perform(command)
        let requests = await confirmer.requests
        try #require(requests.count == 1)
        #expect(requests[0].operation == .editTaskText(notes: "Blue"))
        #expect(requests[0].title == "Paint door")
        #expect(requests[0].destinationName == "Renovation")
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == ["title", "description"])
        let records = try await intents(h)
        #expect(Set(records.map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(records.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" })
    }

    @Test("Undo cancels an unsent text edit locally and redo asks again")
    func cancelLocalText() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("theirs")?.title == "Paint")
        try await repository.undo(undo)
        #expect(await confirmer.requests.count == 2)
        #expect(try await intents(h).count == 2)
    }

    @Test("Undo of an attempted edit asks for a new approval before publishing old text")
    func undoAttemptedText() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        let undo = try await repository.undo(id)
        let requests = await confirmer.requests
        #expect(requests.count == 2)
        #expect(requests.last?.title == "Paint")
        #expect(requests.last?.commandID == undo)
        #expect(try await intents(h).count == 4)
    }

    @Test("Refusing to send the previous text leaves the shared edit and its approval intact")
    func declinedUndoText() async throws {
        let confirmer = Confirmer { $0.title != "Paint" }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        let pending = try await h.outbox()
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(id) }
        }
        #expect(try await h.outbox() == pending)
        #expect(try await intents(h).count == 2)
        #expect(try await h.task("theirs")?.title == "Paint door")
    }

    @Test("Declining a shared text edit leaves both the stored task and outbox alone")
    func declinedText() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let command = editText()
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(try await h.task("theirs")?.title == "Paint")
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A concurrent change supersedes the shared edit while confirmation is open")
    func staleText() async throws {
        let holder = HarnessBox()
        let confirmer = Confirmer { _ in
            guard let h = holder.harness else { return false }
            h.server.write("theirs", "title", .string("New title"), ts: 50)
            await h.repository.refresh()
            return true
        }
        let (h, repository) = try await session(confirmer)
        holder.harness = h
        try await enableEncryption(h)
        let command = editText()
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(try await h.task("theirs")?.title == "New title")
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A ledger failure rolls back the edit and the queued operations together")
    func textRollback() async throws {
        let (h, repository) = try await session(Confirmer { _ in true })
        try await enableEncryption(h)
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data("bad".utf8), for: SharedIntentLedger.key)
        }
        let command = editText()
        await #expect(throws: SharedIntentLedger.Failure.ledgerUnreadable) { try await repository.perform(command) }
        #expect(try await h.task("theirs")?.title == "Paint")
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Personal tasks and ordinary accounts do not acquire text approval; a mixed shared command is refused")
    func noTextAuthorization() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        try await repository.perform(editText())
        try await enableEncryption(h)
        let personal = TaskChanges(title: .init(old: "Private dentist visit", new: "Private"))
        try await repository.perform(.update(id: .generate(), taskID: "own", changes: personal))
        let ops = try await h.outbox()
        let mixed = TaskChanges(title: .init(old: "Paint door", new: "Different"), position: .init(old: 0, new: 5))
        await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
            try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: mixed))
        }
        #expect(try await h.outbox() == ops)
        #expect(try await h.task("theirs")?.title == "Paint door")
        #expect(await confirmer.requests.isEmpty)
        #expect(try await intents(h).isEmpty)
    }
}

extension LiveSharedDisclosureTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    @Test("A mixed update of a shared task asks once and records exactly its fields")
    func confirmedMixedUpdate() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let changes = TaskChanges(
            title: .init(old: "Paint", new: "Paint door"), due: .init(old: nil, new: Due(date: Self.day)),
            priority: .init(old: TaskItem.defaultPriority, new: 3))
        try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        let requests = await confirmer.requests
        try #require(requests.count == 1)
        #expect(requests[0].operation == .editTaskText(notes: nil))
        #expect(Set(requests[0].contentRevision.map(\.field)) == ["title", "due", "priority"])
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == ["title", "due", "priority"])
        #expect(Set(try await intents(h).map(\.opID)) == Set(ops.map(\.id.rawValue)))
    }

    @Test("Undo cancels an unsent mixed update locally")
    func cancelLocalMixedUpdate() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let changes = TaskChanges(
            notes: .init(old: nil, new: "Blue"), priority: .init(old: TaskItem.defaultPriority, new: 3))
        let id = try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("theirs")?.priority == TaskItem.defaultPriority)
    }

    @Test("A new task in a shared project asks with its notes and records every queued op")
    func confirmedCreation() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let task = TaskItem(
            id: "new", title: "Buy primer", notes: "White", projectID: "renovation", createdAt: Fixtures.referenceDate)
        try await repository.perform(.create(id: .generate(), task: task))
        let requests = await confirmer.requests
        try #require(requests.count == 1)
        #expect(requests[0].operation == .createSharedTask(notes: "White"))
        #expect(requests[0].title == "Buy primer")
        #expect(requests[0].destinationProjectID == "renovation")
        #expect(requests[0].contentRevision.allSatisfy { $0.previous == nil && $0.id == "new" })
        let ops = try await h.outbox()
        #expect(!ops.isEmpty)
        #expect(ops.allSatisfy { $0.entity == .task("new") })
        #expect(Set(try await intents(h).map(\.opID)) == Set(ops.map(\.id.rawValue)))
    }

    @Test("Undo of an unsent shared creation removes it locally")
    func undoCreation() async throws {
        let (h, repository) = try await session(Confirmer { _ in true })
        try await enableEncryption(h)
        let task = TaskItem(id: "new", title: "Test", projectID: "renovation", createdAt: Fixtures.referenceDate)
        let id = try await repository.perform(.create(id: .generate(), task: task))
        _ = try await repository.undo(id)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    /// A confirmed shared creation whose ops were handed to the network, with its ops.
    private func attemptedCreation(
        _ h: Harness, _ repository: LiveRepository
    ) async throws -> (CommandID, [PendingOp]) {
        try await enableEncryption(h)
        let task = TaskItem(id: "new", title: "Test", projectID: "renovation", createdAt: Fixtures.referenceDate)
        let id = try await repository.perform(.create(id: .generate(), task: task))
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        return (id, try await h.outbox())
    }

    @Test("Undo of an attempted shared creation queues only a recorded deletion and never asks")
    func undoAttemptedCreation() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (id, created) = try await attemptedCreation(h, repository)
        let before = try await intents(h)

        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        let ops = try await h.outbox()
        let added = ops.filter { !created.map(\.id).contains($0.id) }
        try #require(added.count == 1)
        #expect(added[0].commandID == undo)
        #expect(added[0].entity == .task("new"))
        #expect(added[0].field == "deleted_at")
        let recorded = try await intents(h)
        #expect(recorded.count == before.count + 1)
        let intent = try #require(recorded.first { $0.opID == added[0].id.rawValue })
        #expect(intent.projectID == "renovation")
        #expect(intent.ownerID == "u-alex")
        #expect(intent.origin == .shared)
        #expect(try await h.task("new")?.isDeleted == true)

        // Restoring the task is never silent: its redo asks again (redoAttemptedCreation).
    }

    @Test(
        "Undo of an attempted shared creation fails atomically when the task or account changed",
        arguments: ["title", "notes", "priority", "completed", "project", "deleted", "user", "owner"])
    func staleAttemptedCreation(change: String) async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (id, _) = try await attemptedCreation(h, repository)
        try await h.store.write { tx in
            var task = try #require(try tx.task("new"))
            switch change {
            case "title": task.title = "Renamed elsewhere"
            case "notes": task.notes = "Edited by another member"
            case "priority": task.priority = 1
            case "completed": task.completedAt = Fixtures.referenceDate
            case "project": task.projectID = "garden"
            case "deleted": task.deletedAt = Fixtures.referenceDate
            default: break
            }
            try tx.upsertTask(task)
            if change == "user" { try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key) }
            if change == "owner" {
                var memberships = try TeamDirectory.read(tx)
                try #require(memberships.first?.projectID == "renovation")
                memberships[0].ownerID = "u-sam"
                try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
            }
        }
        let ops = try await h.outbox()
        let recorded = try await intents(h)
        let task = try await h.task("new")

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(try await h.outbox() == ops)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new") == task)
        #expect(await confirmer.requests.count == 1)
    }

    @Test("Declining a shared creation writes nothing")
    func declinedCreation() async throws {
        let (h, repository) = try await session(Confirmer { _ in false })
        try await enableEncryption(h)
        let task = TaskItem(id: "new", title: "Buy primer", projectID: "renovation", createdAt: Fixtures.referenceDate)
        await #expect(throws: SharedDisclosureError.declined) {
            try await repository.perform(.create(id: .generate(), task: task))
        }
        #expect(try await h.task("new") == nil)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("Refuse misplaced shared subtasks and unsupported tasks before enqueueing, including inherited projects")
    func unsupportedCreation() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        // A personal parent in the shared project, and a shared parent without the project.
        let links: [(project: ProjectID?, parent: TaskID)] = [("renovation", "own"), (nil, "theirs")]
        for link in links {
            let child = TaskItem(
                id: "sub", title: "Sand", projectID: link.project, parentID: link.parent,
                createdAt: Fixtures.referenceDate)
            await #expect(throws: CommandError.unsupported(child.id, .readOnlyProject)) {
                try await repository.perform(.create(id: .generate(), task: child))
            }
        }
        #expect(try await h.task("sub") == nil)
        #expect(try await h.outbox().isEmpty)
        let personal = TaskItem(id: "mine", title: "Dentist", projectID: "garden", createdAt: Fixtures.referenceDate)
        try await repository.perform(.create(id: .generate(), task: personal))
        var repeating = TaskItem(
            id: "repeating", title: "Air", due: Due(date: Self.day), projectID: "renovation",
            createdAt: Fixtures.referenceDate)
        repeating.serverFacts.recurrence = "every week"
        let create = Command.create(id: .generate(), task: repeating)
        await #expect(throws: CommandError.unsupported("repeating", .readOnlyProject)) {
            try await repository.perform(create)
        }
        #expect(try await h.task("repeating") == nil)
        #expect(try await h.outbox().allSatisfy { $0.entity == .task("mine") })
        #expect(await confirmer.requests.isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("Completing a shared task asks, and undo of a sent completion asks again")
    func confirmedCompletion() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(
            .complete(id: .generate(), taskID: "theirs", completedAt: Fixtures.referenceDate))
        var requests = await confirmer.requests
        try #require(requests.count == 1)
        #expect(requests[0].contentRevision.map(\.field) == ["completed_at", "completed_by"])
        #expect(requests[0].contentRevision.last?.value == .json(Data("null".utf8)))
        #expect(try await intents(h).count == 2)
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        let undo = try await repository.undo(id)
        requests = await confirmer.requests
        #expect(requests.count == 2)
        #expect(requests.last?.commandID == undo)
        #expect(try await intents(h).count == 4)
        #expect(try await h.task("theirs")?.completedAt == nil)
    }

    @Test("An update whose old values are stale fails before asking")
    func staleMixedUpdate() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let changes = TaskChanges(priority: .init(old: 3, new: 2))
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }
}

extension LiveSharedDisclosureTests {
    /// An attempted confirmed shared creation with notes, taken back by its recorded
    /// deletion: the creation's ID, the deletion's ID and the outbox after the deletion.
    private func undoneAttemptedCreation(
        _ h: Harness, _ repository: LiveRepository, acknowledged: Bool = false
    ) async throws -> (creation: CommandID, deletion: CommandID, ops: [PendingOp]) {
        try await enableEncryption(h)
        let task = TaskItem(
            id: "new", title: "Buy primer", notes: "White", projectID: "renovation",
            createdAt: Fixtures.referenceDate)
        let id = try await repository.perform(.create(id: .generate(), task: task))
        try await h.store.write { tx in
            let ids = try tx.pendingOps(.command(id), limit: nil).map(\.id)
            if acknowledged { try tx.acknowledgeOps(ids) } else { try tx.incrementAttempts(ofOps: ids) }
        }
        let undo = try await repository.undo(id)
        return (id, undo, try await h.outbox())
    }

    @Test("Redo of an undone attempted shared creation asks again with its exact content and records it")
    func redoAttemptedCreation() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, before) = try await undoneAttemptedCreation(h, repository)
        let recordedBefore = try await intents(h)
        // The deletion is still unsent: the redo must not cancel it silently.
        let deleting = try #require(before.first { $0.commandID == deletion })
        #expect(deleting.attempts == 0)

        let redo = try await repository.undo(deletion)
        let requests = await confirmer.requests
        try #require(requests.count == 2)
        let request = requests[1]
        #expect(request.operation == .createSharedTask(notes: "White"))
        #expect(request.title == "Buy primer")
        #expect(request.commandID == redo)
        #expect(request.taskID == "new")
        #expect(request.sourceProjectID == "renovation")
        #expect(request.destinationProjectID == "renovation")
        #expect(request.destinationName == "Renovation")
        #expect(request.ownerID == "u-alex")
        #expect(request.user == Self.me.rawValue)
        #expect(request.accountID == "home")
        #expect(request.taskCount == 1)
        #expect(request.contentRevision.allSatisfy { $0.id == "new" })

        let ops = try await h.outbox()
        #expect(ops.filter { before.map(\.id).contains($0.id) } == before)
        let added = ops.filter { !before.map(\.id).contains($0.id) }
        try #require(!added.isEmpty)
        #expect(added.allSatisfy { $0.commandID == redo && $0.entity == .task("new") })
        #expect(Set(added.map(\.field)) == Set(request.contentRevision.map(\.field)))
        #expect(added.contains { $0.field == "deleted_at" && $0.value == Data("null".utf8) })
        let recorded = try await intents(h)
        #expect(recorded.count == recordedBefore.count + added.count)
        let new = recorded.filter { intent in added.contains { $0.id.rawValue == intent.opID } }
        #expect(new.count == added.count)
        #expect(new.allSatisfy { $0.projectID == "renovation" && $0.ownerID == "u-alex" && $0.origin == .shared })
        let restored = try #require(try await h.task("new"))
        #expect(!restored.isDeleted)
        #expect(restored.title == "Buy primer")
        #expect(restored.notes == "White")

        // A second redo of the same deletion is refused whole (repeated cycles go through
        // the restore's own undo, LiveSharedCreationCycles).
        await #expect(throws: CommandError.alreadyUndone(deletion)) { try await repository.undo(deletion) }
        #expect(try await h.outbox() == ops)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new")?.isDeleted == false)
        #expect(await confirmer.requests.count == 2)
    }

    @Test("Redo of a sent shared creation asks before writing only its restore timestamp")
    func redoAcknowledgedCreation() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, before) = try await undoneAttemptedCreation(h, repository, acknowledged: true)

        let redo = try await repository.undo(deletion)
        let requests = await confirmer.requests
        try #require(requests.count == 2)
        #expect(requests[1].operation == .createSharedTask(notes: "White"))
        #expect(requests[1].contentRevision.map(\.field) == ["deleted_at"])
        #expect(requests[1].contentRevision.first?.previous != nil)
        let added = try await h.outbox().filter { !before.map(\.id).contains($0.id) }
        try #require(added.count == 1)
        #expect(added[0].commandID == redo)
        #expect(added[0].field == "deleted_at")
        #expect(added[0].value == Data("null".utf8))
        #expect(try await intents(h).contains { $0.opID == added[0].id.rawValue && $0.origin == .shared })
        #expect(try await h.task("new")?.isDeleted == false)
    }

    @Test("Declining the redo of an attempted shared creation leaves the unsent deletion and asks again")
    func declinedRedoAttemptedCreation() async throws {
        // Confirms the creation (no previous values), declines every restore.
        let confirmer = Confirmer { request in request.contentRevision.allSatisfy { $0.previous == nil } }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, before) = try await undoneAttemptedCreation(h, repository)
        let recorded = try await intents(h)
        let task = try await h.task("new")

        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(deletion) }
        }
        let requests = await confirmer.requests
        #expect(requests.count == 3)
        #expect(requests.dropFirst().allSatisfy { $0.operation == .createSharedTask(notes: "White") })
        #expect(try await h.outbox() == before)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new") == task)
        #expect(try await h.task("new")?.isDeleted == true)
    }

    @Test(
        "Redo of an attempted shared creation fails before asking when the task, account or queue changed",
        arguments: [
            "title", "notes", "priority", "project", "restored", "deletedAgain", "user", "owner", "encryption", "unrelated",
            "reminder",
        ])
    func staleRedoAttemptedCreation(change: String) async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, _) = try await undoneAttemptedCreation(h, repository)
        try await h.store.write { tx in
            var task = try #require(try tx.task("new"))
            switch change {
            case "title": task.title = "Renamed elsewhere"
            case "notes": task.notes = "Edited by another member"
            case "priority": task.priority = 1
            case "project": task.projectID = "garden"
            case "restored": task.deletedAt = nil
            case "deletedAgain": task.deletedAt = task.deletedAt?.addingTimeInterval(60)
            default: break
            }
            try tx.upsertTask(task)
            switch change {
            case "user": try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
            case "encryption": try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker)
            case "owner":
                var memberships = try TeamDirectory.read(tx)
                try #require(memberships.first?.projectID == "renovation")
                memberships[0].ownerID = "u-sam"
                try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
            case "unrelated":
                try tx.applyLocalChange(
                    LocalChange(
                        commandID: .generate(),
                        ops: [LocalOp(entity: .task("new"), field: "priority", value: JSONCoding.encode(2))],
                        now: Fixtures.referenceDate))
            case "reminder":
                try tx.upsertReminder(
                    Reminder(id: "r-new", taskID: "new", kind: .absolute, fireAt: Fixtures.referenceDate))
            default: break
            }
        }
        let ops = try await h.outbox()
        let recorded = try await intents(h)
        let task = try await h.task("new")

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(deletion) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox() == ops)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new") == task)
    }

    @Test("A change while the redo is being confirmed refuses it in the writing transaction")
    func changedWhileRedoAsked() async throws {
        let holder = HarnessBox()
        let confirmer = Confirmer { request in
            if request.contentRevision.allSatisfy({ $0.previous == nil }) { return true }
            guard let h = holder.harness else { return false }
            try? await h.store.write { tx in
                var task = try #require(try tx.task("new"))
                task.title = "Renamed while asked"
                try tx.upsertTask(task)
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        holder.harness = h
        let (_, deletion, before) = try await undoneAttemptedCreation(h, repository)
        let recorded = try await intents(h)

        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(deletion) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await h.outbox() == before)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new")?.isDeleted == true)
    }

    @Test("A ledger failure rolls back the redo of an attempted shared creation whole")
    func redoRollback() async throws {
        let (h, repository) = try await session(Confirmer { _ in true })
        let (_, deletion, before) = try await undoneAttemptedCreation(h, repository)
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data("bad".utf8), for: SharedIntentLedger.key)
        }
        await #expect(throws: SharedIntentLedger.Failure.ledgerUnreadable) { try await repository.undo(deletion) }
        #expect(try await h.outbox() == before)
        #expect(try await h.task("new")?.isDeleted == true)
    }
}

// MARK: - Repeated undo and redo of a confirmed shared creation

extension LiveSharedDisclosureTests {
    /// The ops `after` holds that `before` does not.
    private func added(_ after: [PendingOp], since before: [PendingOp]) -> [PendingOp] {
        after.filter { op in !before.contains { $0.id == op.id } }
    }

    /// Marks every op of `command` as handed to the network, or as acknowledged.
    private func attempt(_ h: Harness, _ command: CommandID, acknowledged: Bool = false) async throws {
        try await h.store.write { tx in
            let ids = try tx.pendingOps(.command(command), limit: nil).map(\.id)
            if acknowledged { try tx.acknowledgeOps(ids) } else { try tx.incrementAttempts(ofOps: ids) }
        }
    }

    @Test(
        "A confirmed shared creation can be undone and redone repeatedly, each restore confirmed and recorded",
        arguments: [false, true])
    func repeatedCycles(acknowledged: Bool) async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        var (_, deletion, before) = try await undoneAttemptedCreation(h, repository, acknowledged: acknowledged)
        if acknowledged {
            try await attempt(h, deletion, acknowledged: true)
            before = try await h.outbox()
            try #require(before.isEmpty)
        }

        for cycle in 1...3 {
            // Restore: asks again with the exact content and destination, records every op.
            let recordedBefore = try await intents(h)
            let redo = try await repository.undo(deletion)
            let requests = await confirmer.requests
            try #require(requests.count == 1 + cycle)
            let request = try #require(requests.last)
            #expect(request.commandID == redo)
            #expect(request.operation == .createSharedTask(notes: "White"))
            #expect(request.title == "Buy primer")
            #expect(request.destinationProjectID == "renovation")
            #expect(request.ownerID == "u-alex")
            #expect(request.user == Self.me.rawValue)
            #expect(request.accountID == "home")
            if acknowledged { #expect(request.contentRevision.map(\.field) == ["deleted_at"]) }
            var ops = try await h.outbox()
            #expect(ops.filter { op in before.contains { $0.id == op.id } } == before)
            let restored = added(ops, since: before)
            try #require(!restored.isEmpty)
            #expect(restored.allSatisfy { $0.commandID == redo && $0.entity == .task("new") })
            #expect(Set(restored.map(\.field)) == Set(request.contentRevision.map(\.field)))
            var recorded = try await intents(h)
            #expect(recorded.count == recordedBefore.count + restored.count)
            #expect(
                restored.allSatisfy { op in
                    recorded.contains {
                        $0.opID == op.id.rawValue && $0.projectID == "renovation" && $0.ownerID == "u-alex"
                            && $0.origin == .shared
                    }
                })
            #expect(try await h.task("new")?.isDeleted == false)
            #expect(try await h.task("new")?.title == "Buy primer")
            try await attempt(h, redo, acknowledged: acknowledged)

            // Take it back again: one recorded deletion, never a prompt, never cancelling.
            before = try await h.outbox()
            deletion = try await repository.undo(redo)
            #expect(await confirmer.requests.count == 1 + cycle)
            ops = try await h.outbox()
            #expect(ops.filter { op in before.contains { $0.id == op.id } } == before)
            let deleting = added(ops, since: before)
            try #require(deleting.count == 1)
            #expect(deleting[0].commandID == deletion)
            #expect(deleting[0].field == "deleted_at")
            recorded = try await intents(h)
            #expect(recorded.contains { $0.opID == deleting[0].id.rawValue && $0.origin == .shared })
            #expect(try await h.task("new")?.isDeleted == true)
            await #expect(throws: CommandError.alreadyUndone(redo)) { try await repository.undo(redo) }
            try await attempt(h, deletion, acknowledged: acknowledged)
            before = try await h.outbox()
        }
    }

    @Test("Undo of an unsent restore queues a recorded deletion instead of cancelling it, and asks again")
    func unsentRestoreIsNeverCancelled() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, _) = try await undoneAttemptedCreation(h, repository)
        let redo = try await repository.undo(deletion)
        let restoring = try await h.outbox().filter { $0.commandID == redo }
        try #require(!restoring.isEmpty)
        #expect(restoring.allSatisfy { $0.attempts == 0 })

        let again = try await repository.undo(redo)
        let ops = try await h.outbox()
        #expect(ops.filter { $0.commandID == redo } == restoring)
        let deleting = ops.filter { $0.commandID == again }
        try #require(deleting.count == 1)
        #expect(deleting[0].field == "deleted_at")
        #expect(try await intents(h).contains { $0.opID == deleting[0].id.rawValue })
        #expect(await confirmer.requests.count == 2)

        _ = try await repository.undo(again)
        #expect(await confirmer.requests.count == 3)
        #expect(try await h.task("new")?.isDeleted == false)
    }

    @Test("Declining a later restore leaves the deletion, the outbox and the ledger alone and asks again")
    func declinedLaterRestore() async throws {
        let answers = AnswerBox([true, true, false, false])
        let confirmer = Confirmer { _ in answers.next() }
        let (h, repository) = try await session(confirmer)
        let (_, deletion, _) = try await undoneAttemptedCreation(h, repository)
        let redo = try await repository.undo(deletion)
        let again = try await repository.undo(redo)
        let ops = try await h.outbox()
        let recorded = try await intents(h)
        let task = try await h.task("new")

        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(again) }
        }
        #expect(await confirmer.requests.count == 4)
        #expect(try await h.outbox() == ops)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("new") == task)
    }

    @Test(
        "A later deletion or restore refuses an ambiguous or changed state atomically",
        arguments: [
            "rejected", "failed", "subtask", "author", "unrelated", "title", "owner", "user", "encryption",
        ])
    func ambiguousLaterCycle(change: String) async throws {
        for step in ["undoRestore", "redoAgain"] {
            let confirmer = Confirmer { _ in true }
            let (h, repository) = try await session(confirmer)
            let (_, deletion, _) = try await undoneAttemptedCreation(h, repository)
            let redo = try await repository.undo(deletion)
            try await attempt(h, redo)
            var target = redo
            if step == "redoAgain" {
                target = try await repository.undo(redo)
                try await attempt(h, target)
            }
            let asked = await confirmer.requests.count
            try await h.store.write { tx in
                let mine = try tx.pendingOps(.entity(.task("new")), limit: nil)
                switch change {
                case "rejected": try tx.setStatus(.rejected(reason: "forbidden"), ofOps: [mine[0].id])
                case "failed": try tx.setStatus(.failed(.server(statusCode: 500)), ofOps: [mine[0].id])
                case "subtask":
                    try tx.upsertTask(
                        TaskItem(
                            id: "child", title: "Sand", projectID: "renovation", parentID: "new",
                            createdAt: Fixtures.referenceDate))
                case "author": try tx.setTaskAuthor("new", "u-sam")
                case "unrelated":
                    try tx.applyLocalChange(
                        LocalChange(
                            commandID: .generate(),
                            ops: [LocalOp(entity: .task("new"), field: "priority", value: JSONCoding.encode(2))],
                            now: Fixtures.referenceDate))
                case "title":
                    var task = try #require(try tx.task("new"))
                    task.title = "Renamed elsewhere"
                    try tx.upsertTask(task)
                case "owner":
                    var memberships = try TeamDirectory.read(tx)
                    memberships[0].ownerID = "u-sam"
                    try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
                case "user": try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
                case "encryption": try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker)
                default: break
                }
            }
            let ops = try await h.outbox()
            let recorded = try await intents(h)
            let task = try await h.task("new")

            await #expect(throws: SharedDisclosureError.changed, "\(step)") { try await repository.undo(target) }
            #expect(await confirmer.requests.count == asked)
            #expect(try await h.outbox() == ops)
            #expect(try await intents(h) == recorded)
            #expect(try await h.task("new") == task)
        }
    }

    @Test("A ledger failure rolls back a later deletion and a later restore whole")
    func laterCycleRollback() async throws {
        let (h, repository) = try await session(Confirmer { _ in true })
        let (_, deletion, _) = try await undoneAttemptedCreation(h, repository)
        let redo = try await repository.undo(deletion)
        let again = try await repository.undo(redo)
        let ops = try await h.outbox()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data("bad".utf8), for: SharedIntentLedger.key)
        }
        await #expect(throws: SharedIntentLedger.Failure.ledgerUnreadable) { try await repository.undo(again) }
        #expect(try await h.outbox() == ops)
        #expect(try await h.task("new")?.isDeleted == true)
    }
}

/// Hands out answers in order, then `false`.
/// A shared text edit retired locally after it entered the undo history: an explicit discard
/// of a revoked edit (or a size preflight) removes its ops, records it as cancelled and puts
/// the stored text back. Simulated with the store's own primitives, no sync involved.
extension LiveSharedDisclosureTests {
    private func discard(_ h: Harness, _ id: CommandID) async throws {
        try await h.store.write { tx in
            try tx.removePendingOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
            try tx.cancelIfEmpty([id])
            var task = try #require(try tx.task("theirs"))
            task.title = "Paint"
            task.notes = nil
            try tx.upsertTask(task)
        }
    }

    /// Records as many later outcomes as the store keeps, so `id`'s outcome ages out.
    private func ageOutOutcome(_ h: Harness, of id: CommandID) async throws {
        try await h.store.write { tx in
            try tx.cancelIfEmpty(Set((0..<1_000).map { _ in CommandID.generate() }))
        }
        #expect(try await h.store.commandRecord(id) == CommandRecord())
    }

    @Test("Undo of a discarded shared edit is refused before any approval", arguments: [false, true])
    func discardedEditRefusedBeforeAsking(attempted: Bool) async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        if attempted {
            try await h.store.write { tx in
                try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
            }
        }
        try await discard(h, id)
        let recorded = try await intents(h)
        for _ in 0..<2 {
            await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h) == recorded)
        #expect(try await h.task("theirs")?.title == "Paint")
        #expect(try await h.store.commandRecord(id).syncState == .cancelled)
    }

    @Test("A discard while the undo is being approved is refused in the writing transaction")
    func discardedWhileAsked() async throws {
        let holder = DiscardBox()
        let confirmer = Confirmer { request in
            if request.title == "Paint", let h = holder.harness, let id = holder.command {
                try? await h.store.write { tx in
                    try tx.removePendingOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
                    try tx.cancelIfEmpty([id])
                }
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        holder.harness = h
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        holder.command = id
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        let recorded = try await intents(h)

        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await h.outbox().isEmpty, "no inverse was queued")
        #expect(try await intents(h) == recorded)
        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
    }

    @Test("A discarded shared edit whose cancelled outcome aged out is still refused before asking")
    func discardedEditAgedOut() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        try await discard(h, id)
        try await ageOutOutcome(h, of: id)

        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("An acknowledged shared edit whose outcome aged out still asks and queues its inverse")
    func acknowledgedEditAgedOut() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        try await enableEncryption(h)
        let id = try await repository.perform(editText())
        try await h.store.write { tx in
            try tx.acknowledgeOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        try await ageOutOutcome(h, of: id)

        let undo = try await repository.undo(id)
        let requests = await confirmer.requests
        #expect(requests.count == 2)
        #expect(requests.last?.commandID == undo)
        #expect(try await h.outbox().contains { $0.field == "title" && $0.commandID == undo })
        #expect(try await h.task("theirs")?.title == "Paint")
    }

    @Test("Ordinary sessions keep undoing an edit whose outcome reads cancelled")
    func ordinarySessionUnaffected() async throws {
        let confirmer = Confirmer { _ in true }
        let (h, repository) = try await session(confirmer)
        let changes = TaskChanges(title: .init(old: "Private dentist visit", new: "Dentist"))
        let command = Command.update(id: .generate(), taskID: "own", changes: changes)
        let id = try await repository.perform(command)
        try await h.store.write { tx in
            try tx.acknowledgeOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
            try tx.cancelIfEmpty([id])
        }
        let undo = try await repository.undo(id)
        #expect(try await h.outbox().contains { $0.commandID == undo })
        #expect(try await h.task("own")?.title == "Private dentist visit")
        #expect(await confirmer.requests.isEmpty)
    }
}

private final class DiscardBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (harness: Harness?, command: CommandID?) = (nil, nil)
    var harness: Harness? {
        get { lock.withLock { stored.harness } }
        set { lock.withLock { stored.harness = newValue } }
    }
    var command: CommandID? {
        get { lock.withLock { stored.command } }
        set { lock.withLock { stored.command = newValue } }
    }
}

private final class AnswerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Bool]
    init(_ answers: [Bool]) { self.answers = answers }
    func next() -> Bool { lock.withLock { answers.isEmpty ? false : answers.removeFirst() } }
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
