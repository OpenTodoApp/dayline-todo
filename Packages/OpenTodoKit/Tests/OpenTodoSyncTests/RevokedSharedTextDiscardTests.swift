#if DEBUG && canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The user's explicit local discard of one shared title or description edit whose sharing
/// intent a fresh observation revoked after a role downgrade, the project and its owner
/// unchanged (issue #81). Only that op and its intent leave the store, the confirmed value
/// comes back, and nothing is sent, approved or unrevoked. Synthetic data only.
@Suite("Discarding one revoked shared text edit (issue #81)")
struct RevokedSharedTextDiscardTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let account = SharedIntentAccount(accountID: "home", server: server, user: "user-1")
    private let device = "opentodo-apple:test-device"
    private let task: EntityRef = .task("t")
    private let confirmedTitle = "Confirmed title"
    private let confirmedNotes = "Confirmed notes"
    private let editedTitle = "Edited for the team"
    private let editedNotes = "Notes for the team"
    private let editTS: Int64 = 1_766_000_000_000
    /// The discard measures freshness against the clock, so every time follows it.
    private let base = Date()
    private var edited: Date { base.addingTimeInterval(-40) }
    private var recorded: Date { base.addingTimeInterval(-30) }
    private var downgraded: Date { base.addingTimeInterval(-20) }
    private var observed: Date { base.addingTimeInterval(-10) }

    private struct Member {
        var project: String
        var role: String? = "editor"
        var owner: String? = "owner-1"
    }

    private let editors = [Member(project: "s")]
    private let viewers = [Member(project: "s", role: "viewer")]

    // MARK: - Fixtures

    /// An encrypted store of `user-1` with the shared project `s` (editor, owner `owner-1`), a
    /// personal project `p` and task `t` confirmed in `s`, its row showing the queued edits.
    private func makeStore(marked: Bool = true) async throws -> InMemoryLocalStore {
        let store = InMemoryLocalStore(deviceID: device)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            if marked { try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9, generation: "gen-1"))
            for project in ["p", "s"] {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .project(ProjectID(project)), field: "name", value: JSONCoding.encode(project), ts: 1,
                        device: "d"))
            }
            let registers: [(String, Data)] = [
                ("project_id", JSONCoding.encode("s")),
                ("title", JSONCoding.encode(confirmedTitle)),
                ("description", JSONCoding.encode(confirmedNotes)),
                ("created_at", JSONCoding.encode(1_000)),
            ]
            for (field, value) in registers {
                try tx.writeFieldRegister(FieldRegister(entity: task, field: field, value: value, ts: 1, device: "d"))
            }
            try tx.upsertTask(
                TaskItem(
                    id: TaskID("t"), title: editedTitle, notes: editedNotes, projectID: ProjectID("s"),
                    createdAt: Date(timeIntervalSince1970: 1)))
        }
        try await apply(editors, to: store)
        return store
    }

    /// Stores `members` as an applied exchange would (cursor copy and team directory).
    private func apply(_ members: [Member], to store: InMemoryLocalStore) async throws {
        try await store.write { tx in
            try SyncMetadata(sharedProjects: Set(members.map(\.project))).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode(
                    members.map {
                        ProjectMembership(
                            projectID: ProjectID($0.project), role: $0.role.map { ProjectRole($0) },
                            ownerID: $0.owner.map { UserID($0) })
                    }), for: TeamDirectory.key)
        }
    }

    private func observation(_ members: [Member], at date: Date? = nil, user: String = "user-1")
        -> MembershipObservation
    {
        MembershipObservation(
            user: user,
            memberships: members.map {
                SyncResponse.Membership(projectId: $0.project, role: $0.role, ownerId: $0.owner)
            }, observedAt: date ?? observed)
    }

    /// Queues one edit of `task` from this device.
    @discardableResult
    private func enqueue(
        _ id: String, entity: EntityRef? = nil, field: String = "title", _ value: JSONValue, ts: Int64? = nil,
        command: String = "edit", in store: InMemoryLocalStore
    ) async throws -> OpID {
        let entity = entity ?? task
        let device = device
        let createdAt = edited
        return try await store.write { tx in
            try tx.insertPendingOp(
                PendingOp(
                    id: OpID(id), commandID: CommandID(command), entity: entity, field: field,
                    value: JSONCoding.encode(value), ts: ts ?? editTS, device: device, createdAt: createdAt)
            ).id
        }
    }

    private func record(_ ids: [OpID], store: InMemoryLocalStore) async throws {
        let account = account
        let recorded = recorded
        try await store.write { tx in
            try SharedIntentLedger.record(ids, in: "s", origin: .shared, account: account, at: recorded, tx: tx)
        }
    }

    /// The request for exactly `ids`, marked as sent as planning does.
    private func plan(_ ids: [OpID], in store: InMemoryLocalStore) async throws -> SyncRequest {
        try await store.write { tx in
            try tx.markOpsSent(ids)
            let wanted = Set(ids)
            let pending = try tx.pendingOps(.all, limit: nil).filter { wanted.contains($0.id) }
            let checkpoint = try tx.syncCheckpoint()
            return SyncRequest(
                device: checkpoint.deviceID, cursor: checkpoint.cursor,
                ops: pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: checkpoint.deviceID) })
        }
    }

    /// Applies `members` with an observation at `date` and reconciles the ledger with it.
    @discardableResult
    private func observe(_ members: [Member], at date: Date, store: InMemoryLocalStore) async throws
        -> SharedIntentLedger.Reconciliation
    {
        try await apply(members, to: store)
        let account = account
        let seen = observation(members, at: date)
        return try await store.write { tx in
            try SharedIntentLedger.reconcile(account: account, observation: seen, in: tx)
        }
    }

    /// The shared title edit, recorded, planned and revoked by a downgrade to viewer.
    private func revokedTitle(_ store: InMemoryLocalStore) async throws -> (OpID, SyncRequest) {
        let op = try await enqueue("title", .string(editedTitle), in: store)
        try await record([op], store: store)
        let request = try await plan([op], in: store)
        let reconciled = try await observe(viewers, at: downgraded, store: store)
        #expect(reconciled.revoked == 1)
        return (op, request)
    }

    private func outbox(_ store: InMemoryLocalStore, accountID: String = "home") -> EncryptedOutbox {
        EncryptedOutbox(accountID: accountID, server: Self.server, store: store)
    }

    private func exchange() throws -> EncryptedExchange {
        EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
    }

    private func prepare(
        _ request: SyncRequest, store: InMemoryLocalStore, observation: MembershipObservation? = nil,
        user: String = "user-1"
    ) async throws -> BlockedTextDiscard? {
        try await outbox(store).prepareRevokedDiscard(
            request, user: user, observation: observation ?? self.observation(viewers))
    }

    private func discard(
        _ ticket: BlockedTextDiscard, store: InMemoryLocalStore, accountID: String = "home", user: String = "user-1",
        isCurrent: @Sendable @escaping () -> Bool = { true }
    ) async throws -> Bool {
        try await outbox(store, accountID: accountID).discard(
            ticket, user: user, exchange: try exchange(), isCurrent: isCurrent)
    }

    private func pending(_ store: InMemoryLocalStore) async -> [OpID] {
        await store.pendingOps(.all, limit: nil).map(\.id)
    }

    private func intents(_ store: InMemoryLocalStore) async throws -> [SharedIntent] {
        let account = account
        return try await store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
    }

    /// Nothing changed: the op, its revoked intent and the edited row are all still there.
    private func expectUnchanged(_ op: OpID, store: InMemoryLocalStore) async throws {
        #expect(await pending(store) == [op])
        #expect(try await intents(store).map(\.opID) == [op.rawValue])
        #expect(try await intents(store).allSatisfy { $0.revokedAt != nil })
        #expect(await store.task(TaskID("t"))?.title == editedTitle)
    }

    // MARK: - Positive

    @Test("After a downgrade the revoked title is dropped, its intent reconciled and the confirmed title shown")
    func discardsAfterDowngrade() async throws {
        let store = try await makeStore()
        let (_, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.isRevokedShared)
        #expect(ticket.isTitle)
        #expect(ticket.taskID == TaskID("t"))
        #expect(!String(describing: ticket).contains(editedTitle))
        #expect(!String(describing: ticket).contains(confirmedTitle))

        #expect(try await discard(ticket, store: store))
        #expect(await pending(store).isEmpty)
        #expect(try await intents(store).isEmpty)
        let ledger = try await store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) }
        #expect(ledger == nil)
        let row = try #require(await store.task(TaskID("t")))
        #expect(row.title == confirmedTitle)
        #expect(row.notes == editedNotes)
        #expect(row.projectID == ProjectID("s"))
        #expect(await store.searchSnapshot("Confirmed").map(\.id) == [TaskID("t")])
        // Never sent, acknowledged or synced: cursor, registers and memberships stay.
        #expect(await store.syncCheckpoint().cursor == 9)
        #expect(await store.fieldRegisters().first { $0.entity == task && $0.field == "title" }?.ts == 1)
        let directory = try await store.read { tx in try TeamDirectory.read(tx) }
        #expect(directory.map(\.role) == [ProjectRole("viewer")])
        let record = try await store.commandRecord(CommandID("edit"))
        #expect(record.ops.isEmpty)
        #expect(record.outcome == .cancelled)
    }

    @Test("After a regrant the revoked description is still discardable, never re-authorized")
    func discardsAfterRegrant() async throws {
        let store = try await makeStore()
        let op = try await enqueue("notes", field: "description", .string(editedNotes), in: store)
        try await record([op], store: store)
        let request = try await plan([op], in: store)
        try await observe(viewers, at: downgraded, store: store)
        #expect(try await observe(editors, at: observed, store: store).revoked == 0)

        let regranted = observation(editors)
        let authorization = try await outbox(store).authorizeShared(
            request, user: "user-1", observation: regranted)
        #expect(authorization.refused == [.projectRevoked])
        let ticket = try #require(try await prepare(request, store: store, observation: regranted))
        #expect(ticket.isRevokedShared)
        #expect(!ticket.isTitle)
        #expect(try await discard(ticket, store: store))
        #expect(await pending(store).isEmpty)
        #expect(try await intents(store).isEmpty)
        #expect(await store.task(TaskID("t"))?.notes == confirmedNotes)
        #expect(await store.task(TaskID("t"))?.title == editedTitle)
    }

    @Test("Other queued ops and their intents are untouched")
    func othersUntouched() async throws {
        let store = try await makeStore()
        let other: EntityRef = .task("u")
        try await store.write { tx in
            for (field, value) in [("project_id", JSONCoding.encode("s")), ("title", JSONCoding.encode("U"))] {
                try tx.writeFieldRegister(FieldRegister(entity: other, field: field, value: value, ts: 1, device: "d"))
            }
        }
        let (op, request) = try await revokedTitle(store)
        let personal = try await enqueue(
            "label", entity: .label("l"), field: "name", .string("Label"), command: "label", in: store)
        let otherTitle = try await enqueue(
            "u.title", entity: other, field: "title", .string("U2"), command: "other", in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await discard(ticket, store: store))
        #expect(await pending(store) == [personal, otherTitle])
        #expect(!(await pending(store)).contains(op))
    }

    // MARK: - Refused when not a revoked downgrade

    @Test("An intent that was never revoked is not offered")
    func notRevoked() async throws {
        let store = try await makeStore()
        let op = try await enqueue("title", .string(editedTitle), in: store)
        try await record([op], store: store)
        let request = try await plan([op], in: store)
        #expect(try await prepare(request, store: store, observation: observation(editors)) == nil)
        #expect(try await intents(store).allSatisfy { $0.revokedAt == nil })
    }

    @Test("A project no longer listed, or listed with another owner, is not offered")
    func projectOrOwnerChanged() async throws {
        for members in [[Member](), [Member(project: "s", owner: "owner-2")]] {
            let store = try await makeStore()
            let op = try await enqueue("title", .string(editedTitle), in: store)
            try await record([op], store: store)
            let request = try await plan([op], in: store)
            #expect(try await observe(members, at: downgraded, store: store).revoked == 1)
            #expect(try await prepare(request, store: store, observation: observation(members)) == nil)
            try await expectUnchanged(op, store: store)
        }
    }

    @Test("Owner changed after the downgrade, or a role now missing or unknown, is not offered")
    func laterOwnerOrRole() async throws {
        let later: [[Member]] = [
            [Member(project: "s", role: "viewer", owner: "owner-2")],
            [Member(project: "s", role: nil)],
            [Member(project: "s", role: "auditor")],
        ]
        for members in later {
            let store = try await makeStore()
            let (op, request) = try await revokedTitle(store)
            try await observe(members, at: observed, store: store)
            #expect(try await prepare(request, store: store, observation: observation(members)) == nil)
            try await expectUnchanged(op, store: store)
        }
    }

    @Test("A missing intent is not offered")
    func missingIntent() async throws {
        let store = try await makeStore()
        let op = try await enqueue("title", .string(editedTitle), in: store)
        let request = try await plan([op], in: store)
        try await apply(viewers, to: store)
        #expect(try await prepare(request, store: store) == nil)
        #expect(await pending(store) == [op])
    }

    @Test("A stale, other user's, malformed, pre-revocation or unapplied observation is not offered")
    func observationNotUsable() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let duplicate = MembershipObservation(
            user: "user-1",
            memberships: [
                SyncResponse.Membership(projectId: "s", role: "viewer", ownerId: "owner-1"),
                SyncResponse.Membership(projectId: "s", role: "viewer", ownerId: "owner-1"),
            ], observedAt: observed)
        let unusable = [
            observation(viewers, at: base.addingTimeInterval(-SharedIntentLedger.maximumObservationAge - 5)),
            observation(viewers, at: base.addingTimeInterval(600)),
            observation(viewers, user: "user-2"),
            duplicate,
            observation(viewers, at: base.addingTimeInterval(-25)),
            observation(editors),
            observation(viewers + [Member(project: "s2")]),
        ]
        for seen in unusable {
            #expect(try await prepare(request, store: store, observation: seen) == nil)
        }
        try await expectUnchanged(op, store: store)
    }

    @Test("A store without the encryption marker is refused")
    func unmarked() async throws {
        let store = try await makeStore(marked: false)
        let (op, request) = try await revokedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
        try await expectUnchanged(op, store: store)
    }

    @Test("A competing edit of the task or command is refused")
    func competingEdits() async throws {
        for (id, field, command) in [("fix", "title", "fix"), ("priority", "priority", "other"), ("u", "name", "edit")]
        {
            let store = try await makeStore()
            let (op, request) = try await revokedTitle(store)
            let value: JSONValue = field == "priority" ? .number(1) : .string("Other")
            let entity: EntityRef? = field == "name" ? .label("l") : nil
            try await enqueue(id, entity: entity, field: field, value, ts: editTS + 1, command: command, in: store)
            #expect(try await prepare(request, store: store) == nil, "\(id)")
            #expect(await pending(store).contains(op))
        }
    }

    @Test("Separate tasks get separate reviews, even if the first project has changed owner")
    func separateTasks() async throws {
        for changedOwner in [false, true] {
            let store = try await makeStore()
            try await apply(editors + [Member(project: "second")], to: store)
            let other = EntityRef.task("u")
            try await store.write { tx in
                let registers = try tx.fieldRegisters(of: task)
                for register in registers {
                    let value = register.field == "project_id" ? JSONCoding.encode("second") : register.value
                    try tx.writeFieldRegister(
                        FieldRegister(entity: other, field: register.field, value: value, ts: 1, device: "d"))
                }
                try tx.upsertTask(
                    TaskItem(
                        id: "u", title: editedTitle, projectID: "second", createdAt: Date(timeIntervalSince1970: 1)))
            }
            let first = try await enqueue("first", .string(editedTitle), in: store)
            let second = try await enqueue("second", entity: other, .string(editedTitle), command: "other", in: store)
            try await record([first], store: store)
            try await store.write { tx in
                try SharedIntentLedger.record(
                    [second], in: "second", origin: .shared, account: account, at: recorded, tx: tx)
            }
            let request = try await plan([first, second], in: store)
            let members = [
                Member(project: "s", role: "viewer", owner: changedOwner ? "someone-else" : "owner-1"),
                Member(project: "second", role: "viewer"),
            ]
            let seen = observation(members)
            #expect(try await observe(members, at: downgraded, store: store).revoked == 2)
            let ticket = try #require(try await prepare(request, store: store, observation: seen))
            #expect(ticket.taskID == (changedOwner ? TaskID("u") : TaskID("t")))
            #expect(try await discard(ticket, store: store))
            let remaining = changedOwner ? first : second
            #expect(await pending(store) == [remaining])
            let next = try await plan([remaining], in: store)
            let review = try await prepare(next, store: store, observation: seen)
            if changedOwner {
                #expect(review == nil)
            } else {
                let fresh = try #require(review)
                #expect(fresh.taskID == TaskID("u"))
                #expect(try await discard(fresh, store: store))
                #expect(await pending(store).isEmpty)
            }
        }
    }

    @Test("A note can be discarded before a separately revoked title. A replan invalidates the first review")
    func noteBeforeTitle() async throws {
        let store = try await makeStore()
        let note = try await enqueue("notes", field: "description", .string(editedNotes), command: "note", in: store)
        let title = try await enqueue("title", .string(editedTitle), in: store)
        try await record([note, title], store: store)
        let request = try await plan([note, title], in: store)
        try await observe(viewers, at: downgraded, store: store)
        let original = try #require(try await prepare(request, store: store))
        #expect(!original.isTitle)

        // Only the other field's attempt count changes. The row, registers and ledger do not.
        _ = try await plan([title], in: store)
        #expect(try await !discard(original, store: store))
        #expect(await pending(store) == [note, title])
        let fresh = try #require(try await prepare(request, store: store))
        #expect(try await discard(fresh, store: store))
        #expect(await pending(store) == [title])
        #expect(try await intents(store).map(\.opID) == [title.rawValue])
        #expect(await store.task("t")?.title == editedTitle)
        #expect(await store.task("t")?.notes == confirmedNotes)
    }

    @Test("A second field needs its own revoked intent and a separate single-field command")
    func invalidCompanion() async throws {
        for scenario in ["missing", "same field", "third edit", "other command op", "different value"] {
            let store = try await makeStore()
            let title = try await enqueue("title", .string(editedTitle), in: store)
            let other = try await enqueue(
                "other", field: scenario == "same field" ? "title" : "description",
                .string(scenario == "different value" ? "Other" : scenario == "same field" ? editedTitle : editedNotes),
                command: "separate", in: store)
            try await record(scenario == "missing" ? [title] : [title, other], store: store)
            _ = try await plan([title, other], in: store)
            try await observe(viewers, at: downgraded, store: store)
            if scenario == "third edit" {
                try await enqueue("third", .string("Correction"), command: "third", in: store)
            } else if scenario == "other command op" {
                try await enqueue(
                    "extra", entity: .label("l"), field: "name", .string("L"), command: "separate", in: store)
            }
            let request = try await plan([title], in: store)
            #expect(try await prepare(request, store: store) == nil, "\(scenario)")
            #expect(await pending(store).contains(title))
            #expect(await pending(store).contains(other))
        }
    }

    @Test("Two revoked fields in one command cannot be split")
    func twoRevoked() async throws {
        let store = try await makeStore()
        let title = try await enqueue("title", .string(editedTitle), in: store)
        let notes = try await enqueue("notes", field: "description", .string(editedNotes), in: store)
        try await record([title, notes], store: store)
        let request = try await plan([title, notes], in: store)
        #expect(try await observe(viewers, at: downgraded, store: store).revoked == 2)
        #expect(try await prepare(request, store: store) == nil)
        #expect(await pending(store) == [title, notes])
    }

    @Test("Another user or a request the outbox does not hold is refused")
    func wrongUserOrRequest() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await prepare(request, store: store, user: "user-2")
        }
        var obsolete = request
        obsolete.cursor = 8
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await prepare(obsolete, store: store)
        }
        try await expectUnchanged(op, store: store)
    }

    @Test("The oversized discard stays personal: it never offers a revoked shared edit")
    func oversizedPathStaysPersonal() async throws {
        let store = try await makeStore()
        let big = String(repeating: "a", count: 52_000)
        try await store.write { tx in
            var row = try #require(try tx.task(TaskID("t")))
            row.title = big
            try tx.upsertTask(row)
        }
        let op = try await enqueue("title", .string(big), in: store)
        try await record([op], store: store)
        let request = try await plan([op], in: store)
        try await observe(viewers, at: downgraded, store: store)
        #expect(try await outbox(store).prepareDiscard(request, user: "user-1", exchange: try exchange()) == nil)
        #expect(try await prepare(request, store: store) != nil)
    }

    // MARK: - Ticket and transaction

    @Test("A changed ledger after preparing makes the ticket stale")
    func staleLedger() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        let account = account
        let later = JSONCoding.milliseconds(observed) - 1
        try await store.write { tx in
            let data = try #require(try tx.syncMetadata(SharedIntentLedger.key))
            var stored = try JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data)
            #expect(stored.account == account)
            stored.intents[op.rawValue]?.revokedAt = later
            try tx.setSyncMetadata(JSONCoding.encode(stored), for: SharedIntentLedger.key)
        }
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store) == [op])
    }

    @Test("A role change after preparing, seen by the store, makes the ticket stale")
    func staleRole() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await observe(editors, at: base.addingTimeInterval(-5), store: store)
        #expect(try await !discard(ticket, store: store))
        try await expectUnchanged(op, store: store)
    }

    @Test("A competing edit or row change after preparing makes the ticket stale")
    func staleCompetingEdit() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await enqueue("fix", .string("Fixed"), ts: editTS + 1, command: "fix", in: store)
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store).contains(op))

        let second = try await makeStore()
        let (secondOp, secondRequest) = try await revokedTitle(second)
        let secondTicket = try #require(try await prepare(secondRequest, store: second))
        try await second.write { tx in
            var row = try #require(try tx.task(TaskID("t")))
            row.priority = row.priority == 1 ? 2 : 1
            try tx.upsertTask(row)
        }
        #expect(try await !discard(secondTicket, store: second))
        #expect(await pending(second) == [secondOp])
    }

    @Test("A deleted intent or newer confirmation after preparing makes the ticket stale")
    func staleMissing() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await store.write { tx in try tx.setSyncMetadata(nil, for: SharedIntentLedger.key) }
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store) == [op])

        let second = try await makeStore()
        let (secondOp, secondRequest) = try await revokedTitle(second)
        let secondTicket = try #require(try await prepare(secondRequest, store: second))
        try await second.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: task, field: "title", value: JSONCoding.encode("Other"), ts: 2, device: "d"))
        }
        #expect(try await !discard(secondTicket, store: second))
        #expect(await pending(second) == [secondOp])
    }

    @Test("Another account, server user or recorded user never uses the ticket")
    func otherAccount() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await !discard(ticket, store: store, accountID: "work"))
        #expect(try await !discard(ticket, store: store, user: "user-2"))
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-2".utf8), for: StoreScopeEvidence.accountUserIDKey)
        }
        #expect(try await !discard(ticket, store: store, user: "user-2"))
        try await expectUnchanged(op, store: store)
    }

    @Test("A session that is not or no longer current changes nothing")
    func notCurrent() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await !discard(ticket, store: store, isCurrent: { false }))
        let calls = Counter()
        #expect(try await !discard(ticket, store: store, isCurrent: { calls.next() == 0 }))
        #expect(calls.value == 2)
        try await expectUnchanged(op, store: store)
        #expect(try await store.commandRecord(CommandID("edit")).outcome == nil)
    }

    @Test("Cancellation before or just before the commit rolls everything back")
    func cancelled() async throws {
        let store = try await makeStore()
        let (op, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        let calls = Counter()
        await #expect(throws: CancellationError.self) {
            _ = try await Task {
                try await discard(ticket, store: store) {
                    if calls.next() == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    return true
                }
            }.value
        }
        try await expectUnchanged(op, store: store)
        await #expect(throws: CancellationError.self) {
            let pending = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await prepare(request, store: store)
            }
            _ = try await pending.value
        }
    }

    @Test("A ticket is used once")
    func usedOnce() async throws {
        let store = try await makeStore()
        let (_, request) = try await revokedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await discard(ticket, store: store))
        #expect(try await !discard(ticket, store: store))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }
}
#endif
