#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: a move between two shared projects of an encrypted account copies first and
/// deletes the originals only once the server accepted every copy. Whatever goes wrong in
/// between, no deletion of an original is queued or sent, then or later.
@Suite("LiveRepository: moving a task between shared projects")
struct LiveSharedProjectMoveTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    private static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)

    private static func membership(_ project: String, role: String, owner: String) -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string(role), "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]),
            ]),
        ])
    }

    /// Two projects of a member (renovation and loft), where the user is an editor.
    private static func memberships(
        sourceRole: String = "editor", sourceOwner: String = "u-alex", targetOwner: String = "u-alex"
    ) -> [JSONValue] {
        [
            membership("loft", role: "editor", owner: targetOwner),
            membership("renovation", role: sourceRole, owner: sourceOwner),
        ]
    }

    // MARK: - Setup

    /// Keeps every request and gives ``answer`` to it.
    actor Asked: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []
        private var answer = true

        func decline() { answer = false }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            return answer
        }
    }

    /// The unlocked session. A move reads it before it asks, right before its first write and
    /// again once that write was sent, before anything is deleted. The last two are where the
    /// tests let something else happen.
    actor Session {
        enum Stage: Int {
            case beforeWrite = 2
            case beforeDeletion = 3
        }

        private var id = UUID()
        private var reads = 0
        private var events: [Int: @Sendable () async throws -> Void] = [:]

        /// Runs `event` at `stage` of the next move, undo or redo.
        func at(_ stage: Stage, _ event: @escaping @Sendable () async throws -> Void) {
            events[reads + stage.rawValue] = event
        }

        func lockAndUnlock() { id = UUID() }

        func read() async -> UUID {
            reads += 1
            if let event = events.removeValue(forKey: reads) {
                do { try await event() } catch { Issue.record(error) }
            }
            return id
        }
    }

    private struct Setup {
        let h: Harness
        let repository: LiveRepository
        let asked: Asked
        let session: Session
    }

    private static func repository(_ h: Harness, _ asked: Asked, _ session: Session) -> LiveRepository {
        LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: me,
            disclosureGate: SharedDisclosureGate(
                accountID: account.accountID, server: server, user: me.rawValue, presenter: asked,
                sessionID: { await session.read() }))
    }

    /// In renovation: `theirs` in the section `walls` with the subtask `primer`.
    private func setUp(_ kind: StoreKind = .inMemory) async throws -> Setup {
        let h = try await Harness(kind, userID: Self.me)
        h.server.update { $0.memberships = Self.memberships() }
        for (index, project) in ["loft", "renovation"].enumerated() {
            h.server.write("project", project, "name", .string(project.capitalized), ts: 1)
            h.server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        h.server.write("section", "walls", "name", .string("Walls"), ts: 1)
        h.server.write("section", "walls", "project_id", .string("renovation"), ts: 1)
        h.server.write("section", "walls", "position", .number(1), ts: 1)
        let created = Fixtures.referenceDate
        h.server.seed(
            TaskItem(
                id: "theirs", title: "Paint", notes: "Two coats", projectID: "renovation", sectionID: "walls",
                createdAt: created))
        h.server.seed(
            TaskItem(id: "primer", title: "Primer", projectID: "renovation", parentID: "theirs", createdAt: created))
        await h.repository.refresh()
        try #require(try await h.task("primer")?.parentID == "theirs")
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        let asked = Asked()
        let session = Session()
        return Setup(h: h, repository: Self.repository(h, asked, session), asked: asked, session: session)
    }

    private func move(_ h: Harness, _ id: TaskID = "theirs") async throws -> Command {
        let task = try #require(try await h.task(id))
        return try #require(Command.move(task, toProject: "loft"))
    }

    /// The entities whose deletion was sent to the server, in order.
    private func sentDeletions(_ h: Harness) -> [String] {
        h.server.sentOps.filter { $0.entity == "task" && $0.field == "deleted_at" && $0.value != .null }
            .map(\.entityId)
    }

    private func queuedDeletions(_ h: Harness) async throws -> Set<String> {
        Set(
            try await h.outbox().filter { $0.field == "deleted_at" && jsonValue($0.value) != .null }
                .map(\.entity.id))
    }

    private func isLive(_ id: TaskID, on h: Harness) -> Bool {
        h.server.task(id).map { ($0["deleted_at"] ?? .null) == .null } ?? false
    }

    /// The tasks with `title` in the loft on the server.
    private func copies(_ h: Harness, titled title: String = "Paint") -> Set<String> {
        h.server.taskIDs.filter {
            let task = h.server.task(TaskID($0))
            return task?["title"] == .string(title) && task?["project_id"] == .string("loft")
        }
    }

    /// Edits a task here, past the confirmation a shared edit needs.
    private static func edit(_ id: TaskID, title: String, _ h: Harness) async throws {
        let now = h.clock.now
        try await h.store.write { tx in
            let write = FieldWrite(.task, id.rawValue, "title", .string(title), previous: .string("Paint"))
            try LocalStructure.apply([write], commandID: .generate(), now: now, in: tx)
        }
    }

    // MARK: - Move

    @Test("The originals are deleted only after the server has every copy", arguments: StoreKind.allCases)
    func copiesFirst(kind: StoreKind) async throws {
        let s = try await setUp(kind)
        try await s.repository.perform(try await move(s.h))

        // One question for both projects.
        let request = try #require(await s.asked.requests.first)
        #expect(await s.asked.requests.count == 1)
        #expect(
            request.operation
                == .moveTaskBetweenSharedProjects(
                    from: .init(projectID: "renovation", ownerID: "u-alex", name: "Renovation")))
        #expect(request.destinationProjectID == "loft" && request.destinationName == "Loft")
        #expect(request.ownerID == "u-alex" && request.title == "Paint" && request.taskCount == 2)

        // The copies are on the server. The deletions wait, in a command of their own.
        let root = try #require(await s.repository.replacement(of: "theirs"))
        let child = try #require(await s.repository.replacement(of: "primer"))
        #expect(s.h.server.task(root)?["description"] == .string("Two coats"))
        #expect(s.h.server.task(child)?["project_id"] == .string("loft"))
        #expect(s.h.server.task(child)?["parent_id"] == .string(root.rawValue))
        #expect(sentDeletions(s.h).isEmpty)
        let outbox = try await s.h.outbox()
        #expect(outbox.count == 2)
        #expect(Set(outbox.map(\.commandID)).count == 1)
        #expect(try await queuedDeletions(s.h) == ["theirs", "primer"])
        let intents = try await s.h.store.read { try SharedIntentLedger.intents(for: Self.account, in: $0) }
        let queued = Set(outbox.map(\.id.rawValue))
        #expect(intents.filter { queued.contains($0.opID) }.count == 2)
        for intent in intents where queued.contains(intent.opID) {
            #expect(intent.origin == .removedFromShared)
            #expect(intent.projectID == "renovation" && intent.ownerID == "u-alex")
        }

        await s.repository.refresh()
        #expect(Set(sentDeletions(s.h)) == ["theirs", "primer"])
        #expect(try await s.h.outbox().isEmpty)
        #expect(isLive(root, on: s.h) && isLive(child, on: s.h))
        #expect(!isLive("theirs", on: s.h) && !isLive("primer", on: s.h))
    }

    @Test("A waiting edit of an original is sent before it is copied")
    func pendingEditGoesFirst() async throws {
        let s = try await setUp()
        try await Self.edit("theirs", title: "Paint twice", s.h)
        try await s.repository.perform(try await move(s.h))
        #expect(s.h.server.task("theirs")?["title"] == .string("Paint twice"))
        #expect(copies(s.h, titled: "Paint twice").count == 1)
        #expect(sentDeletions(s.h).isEmpty)
        #expect(try await queuedDeletions(s.h) == ["theirs", "primer"])
    }

    /// Why a move ends before its first write.
    enum Refusal: CaseIterable { case declined, offline, editedElsewhere, editedHere, newOwner, locked, anotherMove }

    @Test("Nothing is written when the move can't start", arguments: Refusal.allCases)
    func refusedBeforeCopying(refusal: Refusal) async throws {
        let s = try await setUp()
        let (h, session, repository) = (s.h, s.session, s.repository)
        let command = try await move(h)
        var expected = SharedDisclosureError.changed
        switch refusal {
        case .declined:
            await s.asked.decline()
            expected = .declined
        case .offline:
            h.server.update { $0.network = .offline }
            expected = .unreachable(.offline)
        case .editedElsewhere:
            // The sync after the answer brings it.
            h.server.write("theirs", "title", .string("Plaster"), ts: 2)
        case .editedHere:
            await session.at(.beforeWrite) { try await Self.edit("theirs", title: "Plaster", h) }
        case .newOwner:
            h.server.update { $0.memberships = Self.memberships(targetOwner: "u-sam") }
        case .locked:
            await session.at(.beforeWrite) { await session.lockAndUnlock() }
        case .anotherMove:
            let other = try await move(h, "primer")
            await session.at(.beforeWrite) {
                await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(other) }
            }
        }

        if refusal == .anotherMove {
            // Only the second one is refused.
            try await repository.perform(command)
            #expect(await s.asked.requests.count == 1)
            #expect(copies(h).count == 1)
            return
        }
        await #expect(throws: expected) { try await repository.perform(command) }
        #expect(await s.asked.requests.count == 1)
        #expect(copies(h).isEmpty && copies(h, titled: "Plaster").isEmpty)
        #expect(await repository.replacement(of: "theirs") == nil)
        #expect(try await h.outbox().allSatisfy { $0.field == "title" })
        #expect(try await h.task("theirs")?.isDeleted == false)

        if refusal == .offline {
            // The same command can be tried again.
            h.server.update { $0.network = .up }
            try await repository.perform(command)
            #expect(copies(h).count == 1)
        }
    }

    @Test("A project the user can't write or the account can't prove refuses before asking")
    func refusedBeforeAsking() async throws {
        let s = try await setUp()
        let command = try await move(s.h)
        try await s.h.store.write { try $0.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        await #expect(throws: SharedDisclosureError.changed) { try await s.repository.perform(command) }
        try await s.h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker) }
        s.h.server.update { $0.memberships = Self.memberships(sourceRole: "viewer") }
        await s.h.repository.refresh()
        await #expect(throws: (any Error).self) { try await s.repository.perform(command) }
        #expect(await s.asked.requests.isEmpty)
        #expect(try await s.h.outbox().isEmpty)
    }

    @Test("An unmerged note on any original stays visible and prevents copying", arguments: ["theirs", "primer"])
    func unmergedNote(id: String) async throws {
        let s = try await setUp()
        s.h.server.write("task", id, "appends.a1", .string("Bring the key"), ts: 4)
        await s.h.repository.refresh()
        let command = try await move(s.h)
        await #expect(throws: SharedDisclosureError.unmergedNote) { try await s.repository.perform(command) }
        #expect(await s.asked.requests.isEmpty)
        #expect(try await s.h.outbox().isEmpty)
        #expect(copies(s.h).isEmpty)
        #expect(sentDeletions(s.h).isEmpty)
        let appends = try await s.h.store.read { try LocalStructure.noteAppends(of: TaskID(id), in: $0) }
        #expect(appends.map(\.text) == ["Bring the key"])
    }

    @Test("A tree too large for one guarded deletion is refused before asking or copying")
    func tooManyDeletions() async throws {
        let s = try await setUp()
        try await s.h.store.write { tx in
            let template = try tx.fieldRegisters(of: .task("primer"))
            // The root and primer already exist. Add 999 more live siblings.
            for index in 1..<OutboxBatchPlanner.serverMaximumOps {
                let id = TaskID("sibling-\(index)")
                for var field in template {
                    field.entity = .task(id)
                    try tx.recordFieldRegister(field)
                }
                try tx.upsertTask(
                    TaskItem(
                        id: id, title: "Primer", projectID: "renovation", parentID: "theirs",
                        createdAt: Fixtures.referenceDate))
            }
        }
        let command = try await move(s.h)
        await #expect(throws: StructureError.cannotMoveTask) { try await s.repository.perform(command) }
        #expect(await s.asked.requests.isEmpty)
        #expect(try await s.h.outbox().isEmpty)
        #expect(copies(s.h).isEmpty)
        #expect(sentDeletions(s.h).isEmpty)
    }

    @Test("Deleting a copy locally before the final check preserves the originals")
    func copyDeletedHere() async throws {
        let s = try await setUp()
        let h = s.h
        await s.session.at(.beforeDeletion) {
            let copied = h.server.taskIDs.first { h.server.task(TaskID($0))?["project_id"] == .string("loft") }
            let id = try #require(copied)
            let now = h.clock.now
            try await h.store.write { tx in
                let deletion = FieldWrite(.task, id, "deleted_at", .date(now), previous: .null)
                try LocalStructure.apply([deletion], commandID: .generate(), now: now, in: tx)
            }
        }
        let command = try await move(h)
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }
        #expect(try await queuedDeletions(h).isDisjoint(with: ["theirs", "primer"]))
        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task("primer")?.isDeleted == false)
        #expect(sentDeletions(h).isEmpty)
    }

    /// What can happen once the copies are queued.
    enum Doubt: CaseIterable {
        case lostAnswers, connectionLost, refusedField, editedElsewhere, newSubtask, newTargetOwner, newSourceOwner
        case sourceReadOnly, targetGone, serverRestored, locked, editedHere
    }

    @Test("Any doubt about the copies keeps the originals, also after a restart", arguments: Doubt.allCases)
    func keepsOriginals(doubt: Doubt) async throws {
        let s = try await setUp()
        let (h, session) = (s.h, s.session)
        let server = h.server
        await session.at(.beforeWrite) {
            switch doubt {
            case .lostAnswers: server.update { $0.dropSyncResponses = 100 }
            case .connectionLost: server.update { $0.network = .offline }
            case .refusedField:
                server.update { $0.refuse = { $0.field == "description" ? "invalid" : nil } }
            case .editedElsewhere: server.write("primer", "title", .string("Two primers"), ts: 2)
            case .newSubtask:
                server.seed(
                    TaskItem(
                        id: "late", title: "Late", projectID: "renovation", parentID: "primer",
                        createdAt: Fixtures.referenceDate))
            case .newTargetOwner: server.update { $0.memberships = Self.memberships(targetOwner: "u-sam") }
            case .newSourceOwner: server.update { $0.memberships = Self.memberships(sourceOwner: "u-sam") }
            case .sourceReadOnly: server.update { $0.memberships = Self.memberships(sourceRole: "viewer") }
            case .targetGone:
                server.update { $0.memberships = [Self.membership("renovation", role: "editor", owner: "u-alex")] }
            case .serverRestored: server.restoreEmptyBackup(generation: "generation-2")
            case .locked, .editedHere: break
            }
        }
        await session.at(.beforeDeletion) {
            switch doubt {
            case .locked: await session.lockAndUnlock()
            case .editedHere: try await Self.edit("theirs", title: "Plaster", h)
            default: break
            }
        }
        let command = try await move(h)
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.perform(command) }
        #expect(await s.repository.replacement(of: "theirs") == nil)
        #expect(try await queuedDeletions(h).isEmpty)

        // The fault is gone, and Dayline starts again: nothing goes on by itself.
        server.update {
            $0.dropSyncResponses = 0
            $0.network = .up
            $0.refuse = { _ in nil }
        }
        let restarted = Self.repository(h, s.asked, session)
        await restarted.refresh()
        await restarted.refresh()
        #expect(sentDeletions(h).isEmpty)
        #expect(try await queuedDeletions(h).isEmpty)
        #expect(try await h.task("theirs")?.isDeleted == false)
        #expect(try await h.task("primer")?.isDeleted == false)
        if doubt != .serverRestored {
            #expect(isLive("theirs", on: h) && isLive("primer", on: h))
            #expect(copies(h).count <= 1)
        }

        // The same command delivered again never copies a second time.
        guard doubt != .targetGone, doubt != .serverRestored else { return }
        let count = server.taskIDs.count
        await #expect(throws: (any Error).self) { try await restarted.perform(command) }
        await restarted.refresh()
        #expect(server.taskIDs.count == count)
        #expect(sentDeletions(h).isEmpty)
    }

    @Test("An answer that is lost once doesn't stop the move")
    func lostAnswerIsAskedForAgain() async throws {
        let s = try await setUp()
        let server = s.h.server
        await s.session.at(.beforeWrite) { server.update { $0.dropSyncResponses = 1 } }
        try await s.repository.perform(try await move(s.h))
        await s.repository.refresh()
        #expect(copies(s.h).count == 1)
        #expect(!isLive("theirs", on: s.h))
    }

    @Test("A waiting deletion is still bound to the source project, its owner and the server's data")
    func waitingDeletionIsChecked() async throws {
        let s = try await setUp()
        try await s.repository.perform(try await move(s.h))
        let now = s.h.clock.now
        @Sendable func observation(sourceOwner: String?) -> MembershipObservation {
            var projects = [SyncResponse.Membership(projectId: "loft", role: "editor", ownerId: "u-alex")]
            if let sourceOwner {
                projects.append(.init(projectId: "renovation", role: "editor", ownerId: sourceOwner))
            }
            return MembershipObservation(user: Self.me.rawValue, memberships: projects, observedAt: now)
        }
        let authorized = try await s.h.store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            let device = try tx.syncCheckpoint().deviceID
            let wire = pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: device) }
            let resolution = try EncryptedScopeResolver.resolve(
                wire, owner: Self.me.rawValue, evidence: StoreScopeEvidence(tx, pending: pending))
            return try SharedIntentLedger.authorize(
                wire, resolution: resolution, pending: pending, account: Self.account,
                observation: observation(sourceOwner: "u-alex"), now: now, in: tx
            ).isAuthorized
        }
        #expect(authorized)

        struct RolledBack: Error {}
        for (owner, restored) in [("u-sam", false), (nil, false), ("u-alex", true)] as [(String?, Bool)] {
            await #expect(throws: RolledBack.self) {
                try await s.h.store.write { tx in
                    try SharedIntentLedger.reconcile(
                        account: Self.account, observation: observation(sourceOwner: owner),
                        restoredAt: restored ? now : nil, in: tx)
                    let left = try SharedIntentLedger.intents(for: Self.account, in: tx)
                    #expect(left.count == 2 && left.allSatisfy { $0.revokedAt != nil })
                    throw RolledBack()
                }
            }
        }
    }

    // MARK: - Undo and redo

    @Test("Undo restores the originals before it deletes the copies, and redo copies again")
    func undoAndRedo() async throws {
        let s = try await setUp()
        let command = try await move(s.h)
        try await s.repository.perform(command)
        let root = try #require(await s.repository.replacement(of: "theirs"))
        let child = try #require(await s.repository.replacement(of: "primer"))

        let undoID = try await s.repository.undo(command.id)
        let request = try #require(await s.asked.requests.last)
        #expect(await s.asked.requests.count == 2)
        #expect(
            request.operation
                == .moveTaskBetweenSharedProjects(from: .init(projectID: "loft", ownerID: "u-alex", name: "Loft")))
        #expect(request.destinationProjectID == "renovation" && request.taskCount == 2)
        // The originals are back on the server. The copies' deletions still wait.
        #expect(isLive("theirs", on: s.h) && isLive("primer", on: s.h))
        #expect(Set(sentDeletions(s.h)) == ["theirs", "primer"])
        #expect(try await queuedDeletions(s.h) == [root.rawValue, child.rawValue])
        #expect(await s.repository.replacement(of: root) == "theirs")
        await #expect(throws: CommandError.alreadyUndone(command.id)) { try await s.repository.undo(command.id) }

        await s.repository.refresh()
        #expect(!isLive(root, on: s.h) && !isLive(child, on: s.h))
        #expect(try await s.h.task("theirs")?.sectionID == "walls")
        #expect(try await s.h.task("primer")?.parentID == "theirs")

        try await s.repository.undo(undoID)
        await s.repository.refresh()
        let next = try #require(await s.repository.replacement(of: "theirs"))
        #expect(await s.asked.requests.count == 3)
        #expect(next != root && isLive(next, on: s.h))
        #expect(!isLive("theirs", on: s.h) && !isLive("primer", on: s.h))
    }

    /// Why an undo ends before its first write.
    enum UndoRefusal: CaseIterable { case declined, copyEdited, copyHasSubtask, originalRestored, newOwner }

    @Test("A refused undo writes nothing and stays available", arguments: UndoRefusal.allCases)
    func undoRefused(refusal: UndoRefusal) async throws {
        let s = try await setUp()
        let (h, server) = (s.h, s.h.server)
        let command = try await move(h)
        try await s.repository.perform(command)
        await s.repository.refresh()
        let root = try #require(await s.repository.replacement(of: "theirs"))
        // Later than everything this device has written.
        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 1_000_000
        switch refusal {
        case .declined: await s.asked.decline()
        case .copyEdited: server.write(root, "title", .string("Plaster"), ts: later)
        case .copyHasSubtask:
            server.seed(
                TaskItem(
                    id: "late", title: "Late", projectID: "loft", parentID: root, createdAt: Fixtures.referenceDate))
        case .originalRestored: server.write("theirs", "deleted_at", .null, ts: later)
        case .newOwner: server.update { $0.memberships = Self.memberships(sourceOwner: "u-sam") }
        }
        let deletions = sentDeletions(h)

        // What another member did arrives with the sync after the answer.
        await #expect(throws: refusal == .declined ? SharedDisclosureError.declined : .changed) {
            try await s.repository.undo(command.id)
        }
        #expect(try await h.outbox().isEmpty)
        #expect(sentDeletions(h) == deletions)
        #expect(isLive(root, on: h))
        #expect(await s.repository.replacement(of: "theirs") == root)
        // Known now, so it is refused without asking.
        if refusal != .declined {
            let asked = await s.asked.requests.count
            await #expect(throws: SharedDisclosureError.changed) { try await s.repository.undo(command.id) }
            #expect(await s.asked.requests.count == asked)
        }
    }

    @Test("An undo that can't prove the originals are back keeps the copies", arguments: [false, true])
    func undoStopsHalfway(refused: Bool) async throws {
        let s = try await setUp()
        let (h, server) = (s.h, s.h.server)
        let command = try await move(h)
        try await s.repository.perform(command)
        let root = try #require(await s.repository.replacement(of: "theirs"))
        await s.session.at(.beforeWrite) {
            server.update { state in
                if refused {
                    state.refuse = { $0.entityId == "primer" ? "forbidden" : nil }
                } else {
                    state.dropSyncResponses = 100
                }
            }
        }
        await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.undo(command.id) }
        server.update {
            $0.dropSyncResponses = 0
            $0.refuse = { _ in nil }
        }
        await s.repository.refresh()
        #expect(isLive(root, on: h))
        #expect(isLive("theirs", on: h))
        #expect(Set(sentDeletions(h)) == ["theirs", "primer"])
        #expect(try await queuedDeletions(h).isEmpty)
        await #expect(throws: CommandError.alreadyUndone(command.id)) { try await s.repository.undo(command.id) }
    }
}
#endif
