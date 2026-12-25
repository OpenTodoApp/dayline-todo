#if DEBUG && canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The user's explicit discard of queued changes that block encrypted uploads and can only
/// leave the outbox together (issue #81, docs/blocked-upload-recovery.md). The review names
/// every change, only the reviewed group leaves, and nothing is sent, acknowledged or
/// approved. Synthetic data only.
///
/// Unsupported changes use field names the server doesn't have (`future_…`), so that these
/// tests keep their meaning when the transport learns to write more fields.
@Suite("Discarding a group of blocked uploads (issue #81)")
struct BlockedUploadGroupTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let account = SharedIntentAccount(accountID: "home", server: server, user: "user-1")
    private let device = "opentodo-apple:test-device"
    /// In the shared project `s`.
    private let shared: EntityRef = .task("t")
    /// In the personal project `p`, with the reminder `r`.
    private let personal: EntityRef = .task("m")
    private let reminder: EntityRef = .reminder("r")
    private let oversized = String(repeating: "a", count: 52_000)
    private let editTS: Int64 = 1_766_000_000_000
    /// Freshness is measured against the clock, so every time follows it.
    private let base = Date()
    private var edited: Date { base.addingTimeInterval(-40) }
    private var recorded: Date { base.addingTimeInterval(-30) }
    private var downgraded: Date { base.addingTimeInterval(-20) }
    private var observed: Date { base.addingTimeInterval(-10) }

    // MARK: - Fixtures

    /// An encrypted store of `user-1` with the confirmed tasks `t` ("Shared task") in the
    /// shared project `s` and `m` ("Personal task") in `p`, and the confirmed reminder `r`.
    private func makeStore(_ store: (any LocalStore)? = nil, encrypted: Bool = true) async throws -> any LocalStore {
        let store = store ?? InMemoryLocalStore(deviceID: device)
        let confirmed: [(EntityRef, String, JSONValue)] = [
            (.project("p"), "name", .string("Private")), (.project("s"), "name", .string("Team")),
            (shared, "project_id", .string("s")), (shared, "title", .string("Shared task")),
            (shared, "description", .string("Shared notes")), (shared, "created_at", .number(1_000)),
            (personal, "project_id", .string("p")), (personal, "title", .string("Personal task")),
            (personal, "description", .string("Personal notes")), (personal, "created_at", .number(1_000)),
            (personal, "due", .object(["date": .string("2032-03-01")])),
            (reminder, "task_id", .string("m")), (reminder, "kind", .string("absolute")),
            (reminder, "fire_at", .number(1_961_000_000_000)), (reminder, "created_at", .number(1_000)),
        ]
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            if encrypted { try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9, generation: "gen-1"))
            for (entity, field, value) in confirmed {
                try tx.writeFieldRegister(
                    FieldRegister(entity: entity, field: field, value: JSONCoding.encode(value), ts: 1, device: "d"))
            }
            try tx.upsertProject(Project(id: "p", name: "Private"))
            try tx.upsertProject(Project(id: "s", name: "Team"))
            let created = Date(timeIntervalSince1970: 1)
            try tx.upsertTask(
                TaskItem(id: "t", title: "Shared task", notes: "Shared notes", projectID: "s", createdAt: created))
            try tx.upsertTask(
                TaskItem(
                    id: "m", title: "Personal task", notes: "Personal notes",
                    due: .allDay(year: 2032, month: 3, day: 1), projectID: "p", createdAt: created))
            try tx.upsertReminder(
                Reminder(
                    id: "r", taskID: "m", kind: .absolute, fireAt: Date(timeIntervalSince1970: 1_961_000_000),
                    createdAt: created))
        }
        try await apply(role: "editor", to: store)
        return store
    }

    /// Stores the membership of `s` as an applied exchange would.
    private func apply(role: String, owner: String = "owner-1", to store: any LocalStore) async throws {
        try await store.write { tx in
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            let membership = ProjectMembership(projectID: "s", role: ProjectRole(role), ownerID: UserID(owner))
            try tx.setSyncMetadata(JSONCoding.encode([membership]), for: TeamDirectory.key)
        }
    }

    private func observation(role: String, owner: String = "owner-1", at date: Date? = nil) -> MembershipObservation {
        MembershipObservation(
            user: "user-1", memberships: [SyncResponse.Membership(projectId: "s", role: role, ownerId: owner)],
            observedAt: date ?? observed)
    }

    /// Applies the membership and reconciles the ledger with an observation of it at `date`.
    @discardableResult
    private func observe(
        role: String, owner: String = "owner-1", at date: Date, store: any LocalStore
    ) async throws -> SharedIntentLedger.Reconciliation {
        try await apply(role: role, owner: owner, to: store)
        let account = account
        let seen = observation(role: role, owner: owner, at: date)
        return try await store.write { tx in
            try SharedIntentLedger.reconcile(account: account, observation: seen, in: tx)
        }
    }

    private struct Edit {
        var id: String
        var entity: EntityRef
        var field: String
        var value: JSONValue
    }

    /// Queues `edits` as one step of the user. `ts` counts from ``editTS``.
    @discardableResult
    private func queue(
        _ edits: [Edit], ts: Int64 = 0, command: String?, at date: Date? = nil, device: String? = nil,
        in store: any LocalStore
    ) async throws -> [OpID] {
        let device = device ?? self.device
        let createdAt = date ?? edited
        let clock = editTS + ts
        return try await store.write { tx in
            try edits.map { edit in
                try tx.insertPendingOp(
                    PendingOp(
                        id: OpID(edit.id), commandID: command.map { CommandID($0) }, entity: edit.entity,
                        field: edit.field, value: JSONCoding.encode(edit.value), ts: clock, device: device,
                        createdAt: createdAt)
                ).id
            }
        }
    }

    /// Shows `change` in the row of `id`, as queueing it from the app would.
    private func show(
        _ id: TaskID, in store: any LocalStore, _ change: @Sendable (inout TaskItem) -> Void
    ) async throws {
        try await store.write { tx in
            var task = try #require(try tx.task(id))
            change(&task)
            try tx.upsertTask(task)
        }
    }

    private func approve(_ ids: [OpID], at date: Date? = nil, store: any LocalStore) async throws {
        let account = account
        let recorded = date ?? recorded
        try await store.write { tx in
            try SharedIntentLedger.record(ids, in: "s", origin: .shared, account: account, at: recorded, tx: tx)
        }
    }

    /// The request for exactly `ids`, marked as sent as planning does.
    private func plan(_ ids: [OpID], in store: any LocalStore) async throws -> SyncRequest {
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

    private func outbox(_ store: any LocalStore, accountID: String = "home") -> EncryptedOutbox {
        EncryptedOutbox(accountID: accountID, server: Self.server, store: store)
    }

    private func exchange() throws -> EncryptedExchange {
        EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
    }

    private func prepare(
        _ request: SyncRequest, store: any LocalStore, observation: MembershipObservation? = nil
    ) async throws -> BlockedUploadGroup? {
        try await outbox(store).prepareGroupDiscard(
            request, user: "user-1", exchange: try exchange(), observation: observation)
    }

    private func review(_ ticket: BlockedUploadGroup, store: any LocalStore) async throws -> BlockedUploadContent? {
        try await outbox(store).reviewGroup(ticket, user: "user-1", exchange: try exchange())
    }

    private func discard(
        _ ticket: BlockedUploadGroup, store: any LocalStore, accountID: String = "home", user: String = "user-1",
        isCurrent: @Sendable @escaping () -> Bool = { true }
    ) async throws -> Bool {
        try await outbox(store, accountID: accountID).discardGroup(
            ticket, user: user, exchange: try exchange(), isCurrent: isCurrent)
    }

    private func pending(_ store: any LocalStore) async throws -> [OpID] {
        try await store.pendingOps(.all, limit: nil).map(\.id)
    }

    private func intents(_ store: any LocalStore) async throws -> [SharedIntent] {
        let account = account
        return try await store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
    }

    /// Two titles of `t`, both approved, then revoked by a downgrade to viewer.
    private func revokedTitles(_ store: any LocalStore) async throws -> (ids: [OpID], request: SyncRequest) {
        let first = try await queue(
            [Edit(id: "first", entity: shared, field: "title", value: .string("First draft"))], command: "one",
            in: store)
        let second = try await queue(
            [Edit(id: "second", entity: shared, field: "title", value: .string("Second draft"))], ts: 1,
            command: "two", in: store)
        try await show("t", in: store) { $0.title = "Second draft" }
        try await approve(first + second, store: store)
        let request = try await plan(first + second, in: store)
        #expect(try await observe(role: "viewer", at: downgraded, store: store).revoked == 2)
        return (first + second, request)
    }

    /// A copy of `m` in `s`, queued as the command `copy` with the user's consent, and an
    /// ordinary approved edit of it, the command `rename`.
    private func copyToShared(_ store: any LocalStore) async throws -> (copy: [OpID], rename: [OpID]) {
        let entity: EntityRef = .task("copy")
        let copy = try await queue(
            [
                Edit(id: "copy.title", entity: entity, field: "title", value: .string("Personal task")),
                Edit(id: "copy.project", entity: entity, field: "project_id", value: .string("s")),
                Edit(id: "copy.created", entity: entity, field: "created_at", value: .number(1_765_000_000_000)),
            ], command: "copy", in: store)
        let account = account
        let recorded = recorded
        try await store.write { tx in
            let created = Date(timeIntervalSince1970: 1_765_000_000)
            try tx.upsertTask(TaskItem(id: "copy", title: "Renamed", projectID: "s", createdAt: created))
            let consent = DisclosureConsent(
                user: "user-1", projectID: "s", source: ScopeEntity(kind: "task", id: "m"), grantedAt: recorded)
            try SharedIntentLedger.record(
                copy, in: "s", origin: .disclosedPersonal(consent), account: account, at: recorded, tx: tx)
        }
        let rename = try await queue(
            [Edit(id: "rename", entity: entity, field: "title", value: .string("Renamed"))], ts: 1,
            command: "rename", in: store)
        try await approve(rename, store: store)
        return (copy, rename)
    }

    /// A date and its reminder in one command, with a field no version of the server has.
    private func movedDate(_ store: any LocalStore) async throws -> (ids: [OpID], request: SyncRequest) {
        let ids = try await queue(
            [
                Edit(id: "due", entity: personal, field: "due", value: .object(["date": .string("2032-03-15")])),
                Edit(id: "fire", entity: reminder, field: "fire_at", value: .number(1_962_000_000_000)),
                Edit(id: "future", entity: reminder, field: "future_alert", value: .string("gentle")),
            ], command: "move-both", in: store)
        try await show("m", in: store) { $0.due = .allDay(year: 2032, month: 3, day: 15) }
        try await store.write { tx in
            var row = try #require(try tx.reminder("r"))
            row.fireAt = Date(timeIntervalSince1970: 1_962_000_000)
            try tx.upsertReminder(row)
        }
        return (ids, try await plan(ids, in: store))
    }

    // MARK: - What is grouped

    @Test("Repeated edits of a revoked shared title are reviewed and discarded together", arguments: [false, true])
    func repeatedRevokedEdits(onDisk: Bool) async throws {
        let store = try await makeStore(onDisk ? SQLiteLocalStore.inMemory() : nil)
        let (ids, request) = try await revokedTitles(store)
        let viewer = observation(role: "viewer")
        let account = outbox(store)
        let single = try await account.prepareRevokedDiscard(request, user: "user-1", observation: viewer)
        #expect(single == nil, "One of two edits is never offered alone")

        let ticket = try #require(try await prepare(request, store: store, observation: viewer))
        #expect(ticket.reason == .sharingNotApproved)
        #expect(ticket.isShared)
        #expect(ticket.opIDs == ids)
        let content = try #require(try await review(ticket, store: store))
        #expect(content.edits.map { $0.changes.map(\.value) } == [[.string("First draft")], [.string("Second draft")]])
        #expect(content.edits.flatMap(\.changes).allSatisfy { $0.restored == .string("Shared task") })
        #expect(try await pending(store) == ids, "Reviewing changes nothing")
        #expect(try await intents(store).allSatisfy { $0.revokedAt != nil })

        let exchange = try exchange()
        try #require(
            try await account.discardGroup(ticket, user: "user-1", exchange: exchange, isCurrent: { true }))
        #expect(try await pending(store).isEmpty)
        #expect(try await intents(store).isEmpty)
        #expect(try await store.task("t")?.title == "Shared task")
        #expect(try await store.task("t")?.notes == "Shared notes")
        #expect(try await store.searchSnapshot("Shared").map(\.id) == ["t"])
        #expect(try await store.searchSnapshot("draft").isEmpty)
        // Never sent, acknowledged or synced: cursor and registers stay.
        #expect(try await store.syncCheckpoint().cursor == 9)
        #expect(try await store.fieldRegisters().first { $0.entity == shared && $0.field == "title" }?.ts == 1)
        for command in [CommandID("one"), "two"] {
            #expect(try await store.commandRecord(command).outcome == .cancelled)
            #expect(account.wasDiscarded(command), "Undo knows the command is gone")
        }
        let again = try await account.discardGroup(ticket, user: "user-1", exchange: exchange, isCurrent: { true })
        #expect(!again, "A ticket is used once")
    }

    @Test("A command that edited a revoked title and note is never split")
    func revokedCommand() async throws {
        let store = try await makeStore()
        let ids = try await queue(
            [
                Edit(id: "title", entity: shared, field: "title", value: .string("New title")),
                Edit(id: "notes", entity: shared, field: "description", value: .string("New notes")),
            ], command: "both", in: store)
        let other = try await queue(
            [Edit(id: "other", entity: personal, field: "title", value: .string("Later"))], ts: 1, command: "other",
            in: store)
        try await show("t", in: store) {
            $0.title = "New title"
            $0.notes = "New notes"
        }
        try await approve(ids, store: store)
        // Only a part of the command is in the batch.
        let request = try await plan([ids[0]], in: store)
        try await observe(role: "viewer", at: downgraded, store: store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        #expect(ticket.opIDs == ids)
        #expect(try await review(ticket, store: store)?.edits.map(\.changes.count) == [2])
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == other)
        #expect(try await store.task("t")?.title == "Shared task")
        #expect(try await store.task("t")?.notes == "Shared notes")
    }

    @Test("A date and its reminder go together, and every other queued change stays")
    func dateAndReminder() async throws {
        let store = try await makeStore()
        let other = try await queue(
            [Edit(id: "note", entity: personal, field: "description", value: .string("Bring papers"))], ts: -1,
            command: "note", in: store)
        try await show("m", in: store) { $0.notes = "Bring papers" }
        let (ids, _) = try await movedDate(store)
        let request = try await plan(other + ids, in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.reason == .unsupported)
        #expect(!ticket.isShared)
        #expect(ticket.opIDs == ids)
        let changes = try #require(try await review(ticket, store: store)?.edits.first).changes
        #expect(changes.map(\.field) == ["due", "fire_at", "future_alert"])
        #expect(changes.map(\.itemName) == ["Personal task", "Personal task", "Personal task"])
        #expect(changes[0].restored == .object(["date": .string("2032-03-01")]))
        #expect(changes[1].restored == .number(1_961_000_000_000))
        #expect(changes[2].value == .string("gentle"))

        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == other)
        let row = try #require(try await store.task("m"))
        #expect(row.due == .allDay(year: 2032, month: 3, day: 1))
        #expect(row.notes == "Bring papers")
        let fires = try await store.read { try $0.reminder("r")?.fireAt }
        #expect(fires == Date(timeIntervalSince1970: 1_961_000_000))
        // What is left can be sent again.
        let next = try await plan(other, in: store)
        #expect(try await outbox(store).authorizeShared(next, user: "user-1", observation: nil).isAuthorized)
        #expect(try await prepare(next, store: store) == nil)
    }

    @Test("Settings without a command go as they were written, one moment at a time")
    func settingsWithoutCommand() async throws {
        let store = try await makeStore()
        let settings = UserPreferences.entity
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: settings, field: "future_layout", value: JSONCoding.encode("list"), ts: 1, device: "d"))
        }
        let first = try await queue(
            [
                Edit(id: "layout", entity: settings, field: "future_layout", value: .string("board")),
                Edit(id: "sound", entity: settings, field: "future_sound", value: .bool(false)),
            ], command: nil, in: store)
        let later = try await queue(
            [Edit(id: "size", entity: settings, field: "future_size", value: .number(3))], ts: 1, command: nil,
            in: store)
        let task = try await queue(
            [Edit(id: "title", entity: personal, field: "title", value: .string("Edited"))], ts: 2, command: "title",
            in: store)
        try await show("m", in: store) { $0.title = "Edited" }

        let request = try await plan(first + later + task, in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.opIDs == first)
        let edit = try #require(try await review(ticket, store: store)?.edits.first)
        #expect(edit.changes.map(\.kind) == ["user_prefs", "user_prefs"])
        #expect(edit.changes.map(\.restored) == [.string("list"), nil])
        #expect(edit.changes.allSatisfy { !$0.removesItem })
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == later + task)
        #expect(try await store.task("m")?.title == "Edited")

        let next = try #require(try await prepare(try await plan(later + task, in: store), store: store))
        #expect(next.opIDs == later)
        #expect(try await discard(next, store: store))
        #expect(try await pending(store) == task)
    }

    @Test("Repeated oversized notes are offered together, also when the correction is too large")
    func repeatedOversizedNotes() async throws {
        let store = try await makeStore()
        let first = try await queue(
            [Edit(id: "big", entity: personal, field: "description", value: .string(oversized))], command: "big",
            in: store)
        let second = try await queue(
            [Edit(id: "bigger", entity: personal, field: "description", value: .string(oversized + "b"))], ts: 1,
            command: "bigger", in: store)
        let long = oversized + "b"
        try await show("m", in: store) { $0.notes = long }
        let request = try await plan(first + second, in: store)
        let exchange = try exchange()
        #expect(try await outbox(store).prepareDiscard(request, user: "user-1", exchange: exchange) == nil)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.reason == .tooLarge)
        #expect(ticket.opIDs == first + second)
        let changes = try #require(try await review(ticket, store: store)).edits.flatMap(\.changes)
        #expect(changes.map(\.value) == [.string(oversized), .string(long)], "Never shortened")
        #expect(try await discard(ticket, store: store))
        #expect(try await store.task("m")?.notes == "Personal notes")
    }

    #if canImport(Darwin)
    @Test("An upgraded outbox recovers after restart without losing the date and reminder waiting beside it")
    func upgradeAndRestart() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("store.sqlite")
        let ordinary = try SQLiteLocalStore(fileURL: url)
        _ = try await makeStore(ordinary, encrypted: false)
        // Both notes fit before encryption. Neither will fit after sealing.
        let original = try await queue(
            [Edit(id: "first", entity: personal, field: "description", value: .string(oversized))],
            command: "draft", in: ordinary)
        let latest = oversized + " revised"
        let revised = try await queue(
            [Edit(id: "second", entity: personal, field: "description", value: .string(latest))],
            ts: 1, command: "revision", in: ordinary)
        let date = try await queue(
            [
                Edit(id: "date", entity: personal, field: "due", value: .object(["date": .string("2032-03-15")])),
                Edit(id: "alarm", entity: reminder, field: "fire_at", value: .number(1_962_000_000_000)),
            ], ts: 2, command: "move", in: ordinary)
        let title = "Synthetic title after migration"
        let rename = try await queue(
            [Edit(id: "name", entity: personal, field: "title", value: .string(title))],
            ts: 3, command: "rename", in: ordinary)
        try await show("m", in: ordinary) {
            $0.notes = latest
            $0.due = .allDay(year: 2032, month: 3, day: 15)
            $0.title = title
        }
        let fire = Date(timeIntervalSince1970: 1_962_000_000)
        try await ordinary.write { tx in
            var row = try #require(try tx.reminder("r"))
            row.fireAt = fire
            try tx.upsertReminder(row)
        }
        let all = original + revised + date + rename
        try ordinary.closeForUpgrade()

        var key: Data?
        func open(upgrade: Bool) throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: url, accountID: "home", server: Self.server, expectedUser: "user-1", upgradeAccount: upgrade,
                loadKey: { key }, saveKey: { key = $0 })
        }
        let writer = try exchange()
        let migrated = try open(upgrade: true)
        try await outbox(migrated).openPlaceholders(user: "user-1", exchange: writer)
        #expect(try await pending(migrated) == all)
        let first = try await plan(all, in: migrated)
        let old = try #require(try await prepare(first, store: migrated))
        #expect(old.opIDs == original + revised)
        try migrated.closeForUpgrade()

        // Replanning changes the attempts. An earlier review must no longer remove either note.
        let reopened = try open(upgrade: false)
        let retry = try await plan(all, in: reopened)
        #expect(try await discard(old, store: reopened) == false)
        #expect(try await pending(reopened) == all)
        let fresh = try #require(try await prepare(retry, store: reopened))
        let contents = try #require(try await review(fresh, store: reopened))
        #expect(contents.edits.flatMap(\.changes).map(\.value) == [.string(oversized), .string(latest)])
        #expect(try await discard(fresh, store: reopened))
        try reopened.closeForUpgrade()

        let saved = try open(upgrade: false)
        defer { try? saved.closeForUpgrade() }
        #expect(try await pending(saved) == date + rename)
        let task = try #require(try await saved.task("m"))
        #expect(task.notes == "Personal notes")
        #expect(task.title == title)
        #expect(task.due == .allDay(year: 2032, month: 3, day: 15))
        let alarm = try await saved.read { try $0.reminder("r")?.fireAt }
        #expect(alarm == fire)
        let next = try await plan(date + rename, in: saved)
        let approval = try await outbox(saved).authorizeShared(next, user: "user-1", observation: nil)
        try #require(approval.isAuthorized)
        let sent = try writer.sending(next, scope: approval.exchangeScope(for:))
        #expect(sent.ops.map(\.field) == ["due", "fire_at", "title"])
        let sealed = try #require(sent.ops.last)
        #expect(sealed.value != .string(title))
        #expect(try writer.openValue(sealed).value == .string(title))
        #expect(try Data(contentsOf: url).range(of: Data(title.utf8)) == nil)
    }
    #endif

    @Test("A later edit that can be sent stays queued and keeps showing")
    func laterEditStays() async throws {
        let store = try await makeStore()
        let blocked = try await queue(
            [
                Edit(id: "big", entity: personal, field: "title", value: .string(oversized)),
                Edit(id: "notes", entity: personal, field: "description", value: .string("Draft notes")),
            ], command: "big", in: store)
        let later = try await queue(
            [Edit(id: "short", entity: personal, field: "title", value: .string("Short title"))], ts: 1,
            command: "short", in: store)
        try await show("m", in: store) {
            $0.title = "Short title"
            $0.notes = "Draft notes"
        }
        let ticket = try #require(try await prepare(try await plan(blocked, in: store), store: store))
        #expect(ticket.opIDs == blocked)
        let restored = try #require(try await review(ticket, store: store)).edits.flatMap(\.changes).map(\.restored)
        #expect(restored == [.string("Short title"), .string("Personal notes")])
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == later)
        #expect(try await store.task("m")?.title == "Short title")
        #expect(try await store.task("m")?.notes == "Personal notes")
    }

    @Test("An earlier edit of the same field goes too: discarding must not send a replaced text")
    func earlierEditGoes() async throws {
        let store = try await makeStore()
        let earlier = try await queue(
            [Edit(id: "early", entity: personal, field: "title", value: .string("Replaced text"))], command: "early",
            in: store)
        let blocked = try await queue(
            [Edit(id: "big", entity: personal, field: "title", value: .string(oversized))], ts: 1, command: "big",
            in: store)
        let ticket = try #require(try await prepare(try await plan(blocked, in: store), store: store))
        #expect(ticket.opIDs == earlier + blocked)
        #expect(try await review(ticket, store: store)?.edits.count == 2, "The review shows it as well")
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store).isEmpty)
        #expect(try await store.task("m")?.title == "Personal task")
    }

    @Test("An edit approved again after the revocation keeps its place and its approval")
    func newApprovalStays() async throws {
        let store = try await makeStore()
        let revoked = try await queue(
            [
                Edit(id: "old", entity: shared, field: "title", value: .string("Old title")),
                Edit(id: "note", entity: shared, field: "description", value: .string("Old note")),
            ], command: "old", in: store)
        try await approve(revoked, store: store)
        try await observe(role: "viewer", at: downgraded, store: store)
        try await observe(role: "editor", at: base.addingTimeInterval(-18), store: store)
        let written = base.addingTimeInterval(-15)
        let approved = try await queue(
            [Edit(id: "new", entity: shared, field: "title", value: .string("New title"))], ts: 1, command: "new",
            at: written, in: store)
        try await approve(approved, at: written, store: store)
        try await show("t", in: store) {
            $0.title = "New title"
            $0.notes = "Old note"
        }
        let request = try await plan(revoked + approved, in: store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "editor")))
        #expect(ticket.opIDs == revoked)
        let before = try await intents(store).filter { $0.opID == "new" }
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == approved)
        #expect(try await intents(store) == before)
        #expect(before.allSatisfy { $0.revokedAt == nil })
        #expect(try await store.task("t")?.title == "New title")
        #expect(try await store.task("t")?.notes == "Shared notes")
    }

    @Test("A task created offline goes with its later edits and subtasks, as the review says")
    func createdTask() async throws {
        let store = try await makeStore()
        let created: EntityRef = .task("n")
        let child: EntityRef = .task("c")
        var group = try await queue(
            [
                Edit(id: "n.title", entity: created, field: "title", value: .string(oversized)),
                Edit(id: "n.project", entity: created, field: "project_id", value: .string("p")),
                Edit(id: "n.created", entity: created, field: "created_at", value: .number(1_765_000_000_000)),
            ], command: "create", in: store)
        let unrelated = try await queue(
            [Edit(id: "m.notes", entity: personal, field: "description", value: .string("Kept"))], ts: 1,
            command: "kept", in: store)
        group += try await queue(
            [Edit(id: "n.notes", entity: created, field: "description", value: .string("More"))], ts: 2,
            command: "more", in: store)
        group += try await queue(
            [
                Edit(id: "c.title", entity: child, field: "title", value: .string("Step")),
                Edit(id: "c.project", entity: child, field: "project_id", value: .string("p")),
                Edit(id: "c.parent", entity: child, field: "parent_id", value: .string("n")),
                Edit(id: "c.created", entity: child, field: "created_at", value: .number(1_765_000_000_001)),
            ], ts: 3, command: "step", in: store)
        let title = oversized
        try await store.write { tx in
            let now = Date(timeIntervalSince1970: 1_765_000_000)
            try tx.upsertTask(TaskItem(id: "n", title: title, notes: "More", projectID: "p", createdAt: now))
            var step = TaskItem(id: "c", title: "Step", projectID: "p", createdAt: now)
            step.parentID = "n"
            try tx.upsertTask(step)
        }

        let ticket = try #require(try await prepare(try await plan([group[0]], in: store), store: store))
        #expect(ticket.opIDs == group)
        let content = try #require(try await review(ticket, store: store))
        #expect(content.edits.count == 3)
        #expect(content.edits.flatMap(\.changes).allSatisfy { $0.removesItem && $0.restored == nil })
        #expect(try await discard(ticket, store: store))
        #expect(try await store.task("n") == nil)
        #expect(try await store.task("c") == nil)
        #expect(try await pending(store) == unrelated)
        #expect(try await store.task("m") != nil)
    }

    @Test("An offline task's manual order is reviewed with it, even outside the planned batch")
    func createdAndReordered() async throws {
        let store = try await makeStore()
        let created: EntityRef = .task("n")
        let newTask = try await queue(
            [
                Edit(id: "n.title", entity: created, field: "title", value: .string(oversized)),
                Edit(id: "n.project", entity: created, field: "project_id", value: .string("p")),
                Edit(id: "n.created", entity: created, field: "created_at", value: .number(1_765_000_000_000)),
            ], command: "create", in: store)
        let request = try await plan(newTask, in: store)
        let old = try #require(try await prepare(request, store: store))
        let settings = UserPreferences.entity
        let order = try await queue(
            [
                Edit(id: "order", entity: settings, field: "today_manual_order", value: .array([.string("n")])),
                Edit(id: "sort", entity: settings, field: "today_sort_by", value: .string("manual")),
            ], ts: 1, command: nil, in: store)
        let keep = try await queue(
            [Edit(id: "who", entity: settings, field: "today_assignees", value: .string("mine"))],
            ts: 2, command: nil, in: store)
        #expect(try await review(old, store: store) == nil)
        let fresh = try #require(try await prepare(request, store: store))
        #expect(fresh.opIDs == newTask + order)
        let content = try #require(try await review(fresh, store: store))
        #expect(content.edits.last?.changes.map(\.field) == ["today_manual_order", "today_sort_by"])
        #expect(try await discard(fresh, store: store))
        #expect(try await pending(store) == keep)
    }

    @Test("A legacy command spanning two shared projects cannot be approved for discard as one project")
    func twoSharedProjects() async throws {
        let store = try await makeStore()
        try await store.write { tx in
            try SyncMetadata(sharedProjects: ["s", "p"]).write(tx)
            let memberships = [
                ProjectMembership(projectID: "s", role: .editor, ownerID: "owner-1"),
                ProjectMembership(projectID: "p", role: .editor, ownerID: "owner-2"),
            ]
            try tx.setSyncMetadata(JSONCoding.encode(memberships), for: TeamDirectory.key)
        }
        let seen = MembershipObservation(
            user: "user-1",
            memberships: [
                SyncResponse.Membership(projectId: "s", role: "editor", ownerId: "owner-1"),
                SyncResponse.Membership(projectId: "p", role: "editor", ownerId: "owner-2"),
            ], observedAt: observed)
        let ids = try await queue(
            [
                Edit(id: "t.name", entity: shared, field: "title", value: .string("First")),
                Edit(id: "m.name", entity: personal, field: "title", value: .string("Second")),
            ], command: "edit", in: store)
        let request = try await plan(ids, in: store)
        #expect(try await prepare(request, store: store, observation: seen) == nil)
        #expect(try await pending(store) == ids)
    }

    @Test("A value the server restore queued again is neither discarded nor changed")
    func restoredRegisterStays() async throws {
        let store = try await makeStore()
        // The confirmed title once more, with its own clock and device and no command.
        let replayed = try await store.write { tx in
            try tx.insertPendingOp(
                PendingOp(
                    id: "replay", entity: personal, field: "title", value: JSONCoding.encode("Personal task"), ts: 1,
                    device: "d", createdAt: Date())
            ).id
        }
        let blocked = try await queue(
            [
                Edit(id: "big", entity: personal, field: "title", value: .string(oversized)),
                Edit(id: "notes", entity: personal, field: "description", value: .string("Draft")),
            ], command: "big", in: store)
        let ticket = try #require(
            try await prepare(try await plan([replayed] + blocked, in: store), store: store))
        #expect(ticket.opIDs == blocked)
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == [replayed])
        #expect(try await store.task("m")?.title == "Personal task")
    }

    @Test("A shared edit that was never approved is offered only with fresh memberships, and stays unapproved")
    func neverApproved() async throws {
        let store = try await makeStore()
        let ids = try await queue(
            [Edit(id: "title", entity: shared, field: "title", value: .string("Unapproved"))], command: "edit",
            in: store)
        try await show("t", in: store) { $0.title = "Unapproved" }
        let request = try await plan(ids, in: store)
        #expect(try await prepare(request, store: store) == nil)
        let stale = observation(role: "editor", at: base.addingTimeInterval(-400))
        #expect(try await prepare(request, store: store, observation: stale) == nil)
        let fresh = observation(role: "editor")
        let ticket = try #require(try await prepare(request, store: store, observation: fresh))
        #expect(ticket.reason == .sharingNotApproved)
        #expect(try await review(ticket, store: store) != nil)
        #expect(try await intents(store).isEmpty, "A review approves nothing")
        let authorization = try await outbox(store).authorizeShared(request, user: "user-1", observation: fresh)
        #expect(!authorization.isAuthorized)
        #expect(try await discard(ticket, store: store))
        #expect(try await store.task("t")?.title == "Shared task")
    }

    // MARK: - Copies that may have arrived

    @Test("Discarded copies that may have been posted are never copied again", arguments: [false, true])
    func attemptedCopy(onDisk: Bool) async throws {
        let store = try await makeStore(onDisk ? SQLiteLocalStore.inMemory() : nil)
        let (copy, rename) = try await copyToShared(store)
        // The answer to this attempt is lost. Then the user may only read the project.
        let request = try await plan(copy + rename, in: store)
        #expect(try await observe(role: "viewer", at: downgraded, store: store).revoked == 4)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        #expect(ticket.opIDs == copy + rename)

        // A discard that is rolled back refuses nothing.
        let calls = GroupCounter()
        #expect(try await !discard(ticket, store: store, isCurrent: { calls.next() == 0 }))
        #expect(calls.value == 2)
        #expect(try await pending(store) == copy + rename)
        #expect(try await store.pendingOps(.all, limit: nil).allSatisfy { $0.status == .pending })
        #expect(try await store.commandRecord("copy").outcome == nil)

        let account = outbox(store)
        let exchange = try exchange()
        try #require(
            try await account.discardGroup(ticket, user: "user-1", exchange: exchange, isCurrent: { true }))
        #expect(try await pending(store).isEmpty)
        #expect(try await intents(store).isEmpty)
        #expect(try await store.task("copy") == nil)
        #expect(try await store.task("m")?.title == "Personal task")
        // A move between shared projects performs a cancelled command again, a refused one never.
        #expect(try await store.commandRecord("copy").syncState == .rejected(reason: "forbidden"))
        #expect(try await store.commandRecord("rename").syncState == .cancelled, "An ordinary edit")
        for command in [CommandID("copy"), "rename"] {
            #expect(account.wasDiscarded(command), "Undo knows the command is gone")
        }
    }

    @Test(
        "One attempt or an earlier refusal refuses the whole copy, and without either it is cancelled",
        arguments: ["never attempted", "partly attempted", "refused before"], [false, true])
    func otherCopies(_ kind: String, onDisk: Bool) async throws {
        let store = try await makeStore(onDisk ? SQLiteLocalStore.inMemory() : nil)
        let (copy, rename) = try await copyToShared(store)
        if kind == "refused before" {
            // Another part of the command that already left the outbox.
            try await store.write { tx in
                let gone = PendingOp(
                    id: "gone", commandID: "copy", entity: .task("copy-2"), field: "title",
                    value: JSONCoding.encode("Step"), ts: editTS, device: device, createdAt: edited)
                try tx.insertPendingOp(gone)
                try tx.markOpsRejected([OpRejection(opID: gone.id, reason: "forbidden")])
                try tx.removePendingOps([gone.id])
            }
        }
        // The attempted rename leads to the copy, whose own attempts stay as they are.
        let request = try await plan(kind == "partly attempted" ? [copy[0]] : rename, in: store)
        try await observe(role: "viewer", at: downgraded, store: store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        #expect(ticket.opIDs == copy + rename)
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store).isEmpty)
        #expect(try await store.task("copy") == nil)
        let expected: CommandSyncState = kind == "never attempted" ? .cancelled : .rejected(reason: "forbidden")
        #expect(try await store.commandRecord("copy").syncState == expected)
        #expect(try await store.commandRecord("rename").syncState == .cancelled)
    }

    // MARK: - Moves across a sharing boundary

    /// Moves `m` from `p` to `project` as one command and shows it there.
    private func move(_ name: String, to project: ProjectID?, ts: Int64 = 0, in store: any LocalStore) async throws
        -> [OpID]
    {
        let ids = try await queue(
            [
                Edit(
                    id: name + ".project", entity: personal, field: "project_id",
                    value: project.map { .string($0.rawValue) } ?? .null),
                Edit(id: name + ".section", entity: personal, field: "section_id", value: .null),
                Edit(id: name + ".parent", entity: personal, field: "parent_id", value: .null),
            ], ts: ts, command: name, in: store)
        try await show("m", in: store) { $0.projectID = project }
        return ids
    }

    /// Notes the moves as ``plan(_:in:)`` does, through a transport that says when a request leaves.
    private func planUnsent(_ ids: [OpID], in store: any LocalStore) async throws -> SyncRequest {
        try await store.write { tx in
            _ = try UnsentMoves.plan(try ids.compactMap { try tx.pendingOp($0) }, isSubmitted: true, in: tx)
        }
        return try await plan(ids, in: store)
    }

    @Test(
        "A move into a project that is shared by now goes alone, only while it can't have reached the server",
        arguments: [
            "clear", "sent", "earlier version", "no observation", "old observation", "role", "owner", "restore",
            "withheld project", "refused before", "failed", "foreign", "unknown origin",
        ], [false, true])
    func waitingMove(_ kind: String, onDisk: Bool) async throws {
        let store = try await makeStore(onDisk ? SQLiteLocalStore.inMemory() : nil)
        let moved = try await move("move", to: "s", in: store)
        let title = try await queue(
            [Edit(id: "title", entity: personal, field: "title", value: .string("Renamed"))], ts: 1,
            command: "rename", in: store)
        let all = moved + title
        let request =
            kind == "earlier version" ? try await plan(all, in: store) : try await planUnsent(all, in: store)
        var seen: MembershipObservation? = observation(role: "editor")
        switch kind {
        case "sent":
            try await store.write { tx in try UnsentMoves.submit(tx.pendingOps(.all, limit: nil), in: tx) }
        case "no observation": seen = nil
        case "old observation": seen = observation(role: "editor", at: base.addingTimeInterval(-3_600))
        case "role":
            try await apply(role: "gardener", to: store)
            seen = observation(role: "gardener")
        case "owner":
            try await store.write { tx in
                let membership = ProjectMembership(projectID: "s", role: ProjectRole("editor"), ownerID: nil)
                try tx.setSyncMetadata(JSONCoding.encode([membership]), for: TeamDirectory.key)
            }
            seen = MembershipObservation(
                user: "user-1", memberships: [SyncResponse.Membership(projectId: "s", role: "editor", ownerId: nil)],
                observedAt: observed)
        case "restore":
            let record = #"{"arriving":[],"protected":[{"kind":"task","id":"m"}],"returned":[]}"#
            try await store.write { tx in try tx.setSyncMetadata(Data(record.utf8), for: UnplacedItems.key) }
            #expect(try await store.read { try RestoreProtection.unplacedEntities(in: $0) }.contains(personal))
        case "withheld project":
            let record = #"{"isUndecided":false,"isPulling":false,"projects":{"s":{}},"unplaced":[]}"#
            try await store.write { tx in try tx.setSyncMetadata(Data(record.utf8), for: RestoreAccessGuard.key) }
            #expect(try await store.read { try RestoreProtection.protectedEntities(in: $0) } == [.project("s")])
        case "refused before":
            let old = try await queue(
                [Edit(id: "old", entity: personal, field: "project_id", value: .string("s"))], ts: -1,
                command: "old", in: store)
            try await store.write { try $0.setStatus(.rejected(reason: "scope_change"), ofOps: old) }
        case "failed":
            let failed = try await queue(
                [Edit(id: "label", entity: .label("l"), field: "color", value: .string("red"))], command: "move",
                in: store)
            try await store.write { try $0.setStatus(.failed(.offline), ofOps: failed) }
        case "foreign":
            try await queue(
                [Edit(id: "foreign", entity: personal, field: "sector", value: .string("x"))], command: "move",
                device: "opentodo-apple:another", in: store)
        case "unknown origin":
            // The project `m` is in was never confirmed to this store.
            try await store.write { try $0.removeFieldRegisters(of: .project("p")) }
        default: break
        }

        let before = try await store.pendingOps(.all, limit: nil)
        let ticket = try await prepare(request, store: store, observation: seen)
        #expect(ticket?.opIDs == (kind == "clear" ? moved : nil))
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        guard let ticket else { return }

        #expect(ticket.reason == .sharingNotApproved && ticket.isShared)
        let content = try #require(try await review(ticket, store: store))
        #expect(content.edits.map(\.changes).map { $0.map(\.field) } == [["project_id", "section_id", "parent_id"]])
        #expect(content.edits[0].changes[0].names == ["Team"])
        #expect(content.edits[0].changes[0].restoredNames == ["Private"])
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == title)
        #expect(try await store.task("m")?.projectID == "p")
        #expect(try await store.read { try $0.syncMetadata(UnsentMoves.key) } != nil)
        // What stays is sent for the account alone.
        let left = try await plan(title, in: store)
        let scopes = try await EncryptedScopeResolver.resolve(left.ops, owner: "user-1", in: store)
        #expect(left.ops.map { scopes.decision(for: $0) } == [.personal])
    }

    @Test("Anything new about the task, the project or the request makes the review of a move stale")
    func staleMove() async throws {
        let changes: [(String, @Sendable (any LocalStoreTransaction) throws -> Void)] = [
            ("sent", { tx in try UnsentMoves.submit(tx.pendingOps(.all, limit: nil), in: tx) }),
            ("attempt", { tx in try tx.markOpsSent([OpID("move.project")]) }),
            (
                "moved elsewhere",
                { tx in
                    try tx.writeFieldRegister(
                        FieldRegister(
                            entity: .task("m"), field: "project_id", value: JSONCoding.encode("s"), ts: 2, device: "d"))
                }
            ),
            ("private again", { tx in try tx.setSyncMetadata(JSONCoding.encode([Int]()), for: TeamDirectory.key) }),
        ]
        for (name, change) in changes {
            let store = try await makeStore()
            let moved = try await move("move", to: "s", in: store)
            let request = try await planUnsent(moved, in: store)
            let ticket = try #require(
                try await prepare(request, store: store, observation: observation(role: "editor")))
            try await store.write { try change($0) }
            #expect(try await review(ticket, store: store) == nil, "\(name)")
            #expect(try await !discard(ticket, store: store), "\(name)")
            #expect(try await pending(store) == moved, "\(name)")
        }
    }

    @Test("A later move to a private place stays and is sent, an earlier one goes with the blocked move")
    func severalMoves() async throws {
        let store = try await makeStore()
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .project("q"), field: "name", value: JSONCoding.encode("Quiet"), ts: 1, device: "d"))
            try tx.upsertProject(Project(id: "q", name: "Quiet"))
        }
        let earlier = try await move("earlier", to: "q", in: store)
        let blocked = try await move("blocked", to: "s", ts: 1, in: store)
        let later = try await move("later", to: nil, ts: 2, in: store)
        let request = try await planUnsent(earlier + blocked + later, in: store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "editor")))
        #expect(ticket.opIDs == earlier + blocked)
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == later)
        #expect(try await store.task("m")?.projectID == nil)
        let left = try await plan(later, in: store)
        #expect(try await EncryptedScopeResolver.resolve(left.ops, owner: "user-1", in: store).isResolved)
    }

    @Test("What the user did with the task in the shared project afterwards goes with the move")
    func editsAfterMove() async throws {
        let store = try await makeStore()
        try await store.write { tx in
            try tx.upsertSection(ProjectSection(id: "ready", name: "Ready", projectID: "s"))
        }
        let moved = try await queue(
            [Edit(id: "project", entity: personal, field: "project_id", value: .string("s"))], command: "move",
            in: store)
        let section = try await queue(
            [Edit(id: "section", entity: personal, field: "section_id", value: .string("ready"))], ts: 1,
            command: "section", in: store)
        let title = try await queue(
            [Edit(id: "title", entity: personal, field: "title", value: .string("Renamed"))], ts: 2,
            command: "rename", in: store)
        let parent = try await queue(
            [Edit(id: "parent", entity: personal, field: "parent_id", value: .string("t"))], ts: 3, command: "parent",
            in: store)
        let request = try await planUnsent(moved + section + title + parent, in: store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "editor")))
        #expect(ticket.opIDs == moved + section + parent)
        #expect(try await discard(ticket, store: store))
        #expect(try await pending(store) == title)
        let row = try #require(try await store.task("m"))
        #expect(row.projectID == "p" && row.sectionID == nil && row.parentID == nil)
    }

    @Test(
        "A task without a project in the server's log goes back to the Inbox only when no move of it was sent",
        arguments: ["project_id", "parent_id"], [false, true])
    func unfiledTask(field: String, isSent: Bool) async throws {
        let store = try await makeStore()
        let position = #"{"generation":"gen-1","cursor":9,"backfillAck":0}"#
        let record = #"{"arrived":["m"],"isComplete":true,"moved":{},"position":\#(position)}"#
        try await store.write { tx in
            let registers = try tx.fieldRegisters(of: personal).filter { $0.field != "project_id" }
            try tx.removeFieldRegisters(of: personal)
            for register in registers { try tx.writeFieldRegister(register) }
            try tx.setSyncMetadata(Data(record.utf8), for: UnfiledTasks.key)
        }
        #expect(try await store.read { try UnfiledTasks.proven(in: $0) } == ["m"])
        let ids = try await queue(
            [Edit(id: "move", entity: personal, field: field, value: .string(field == "project_id" ? "s" : "t"))],
            command: "move", in: store)
        let request = try await planUnsent(ids, in: store)
        if isSent { try await store.write { tx in try UnsentMoves.submit(tx.pendingOps(.all, limit: nil), in: tx) } }
        let ticket = try await prepare(request, store: store, observation: observation(role: "editor"))
        #expect(ticket?.opIDs == (isSent ? nil : ids))
        guard let ticket else { return }
        #expect(try await discard(ticket, store: store))
        #expect(try await store.task("m")?.parentID == nil)
        #expect(try await store.read { try UnfiledTasks.proven(in: $0) } == ["m"])
    }

    // MARK: - Stale

    @Test(
        "Any change after the review makes it stale, and nothing is discarded",
        arguments: [
            "another attempt", "another edit", "another field", "confirmed value", "row", "role", "approval", "cursor",
            "generation", "not encrypted",
        ])
    func stale(_ change: String) async throws {
        let store = try await makeStore()
        let (ids, request) = try await revokedTitles(store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        switch change {
        case "another attempt":
            _ = try await plan(ids, in: store)
        case "another edit":
            try await queue(
                [Edit(id: "third", entity: shared, field: "title", value: .string("Third"))], ts: 2,
                command: "three", in: store)
        case "another field":
            try await queue(
                [Edit(id: "prio", entity: shared, field: "priority", value: .number(1))], ts: 2, command: "three",
                in: store)
        case "confirmed value":
            try await store.write { tx in
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: shared, field: "title", value: JSONCoding.encode("From the server"), ts: 2,
                        device: "d"))
            }
        case "row":
            try await show("t", in: store) { $0.priority = 1 }
        case "role":
            try await apply(role: "editor", to: store)
        case "approval":
            try await store.write { tx in try tx.setSyncMetadata(nil, for: SharedIntentLedger.key) }
        case "cursor", "generation":
            try await store.write { tx in
                try tx.setSyncCheckpoint(
                    SyncCheckpoint(
                        deviceID: device, cursor: change == "cursor" ? 10 : 9,
                        generation: change == "cursor" ? "gen-1" : "gen-2"))
            }
        default:
            try await store.write { tx in try tx.setSyncMetadata(nil, for: "requires_encrypted_sync") }
        }
        let before = try await pending(store)
        let row = try await store.task("t")
        #expect(try await review(ticket, store: store) == nil)
        #expect(try await !discard(ticket, store: store))
        #expect(try await pending(store) == before)
        #expect(try await store.task("t") == row)
    }

    @Test("Another account, another user or a session that is no longer current discards nothing")
    func otherSession() async throws {
        let store = try await makeStore()
        let (ids, request) = try await revokedTitles(store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        #expect(try await !discard(ticket, store: store, accountID: "other"))
        #expect(try await !discard(ticket, store: store, user: "user-2"))
        #expect(try await !discard(ticket, store: store, isCurrent: { false }))
        // Locked while the transaction ran: everything is rolled back.
        let calls = GroupCounter()
        #expect(try await !discard(ticket, store: store, isCurrent: { calls.next() == 0 }))
        #expect(calls.value == 2)
        #expect(try await pending(store) == ids)
        #expect(try await intents(store).count == 2)
        #expect(try await store.task("t")?.title == "Second draft")
        #expect(try await store.commandRecord("one").outcome == nil)
        #expect(try await discard(ticket, store: store), "The review is still valid")
    }

    @Test("Cancellation just before the commit rolls everything back")
    func cancelledAtCommit() async throws {
        let store = try await makeStore()
        let (ids, request) = try await movedDate(store)
        let ticket = try #require(try await prepare(request, store: store))
        let calls = GroupCounter()
        await #expect(throws: CancellationError.self) {
            _ = try await Task {
                try await discard(ticket, store: store) {
                    if calls.next() == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    return true
                }
            }.value
        }
        #expect(try await pending(store) == ids)
        #expect(try await store.task("m")?.due == .allDay(year: 2032, month: 3, day: 15))
    }

    @Test("An older literal with the reserved prefix is readable before a local discard")
    func literalPrefix() async throws {
        let store = try await makeStore()
        let title = "enc: call Bob"
        let ids = try await queue(
            [Edit(id: "old", entity: personal, field: "title", value: .string(title))], command: "edit", in: store)
        try await show("m", in: store) { $0.title = title }
        let request = try await plan(ids, in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.reason == .unsupported)
        let change = try #require(try await review(ticket, store: store)?.edits.first?.changes.first)
        #expect(change.value == .string(title))
        #expect(change.restored == .string("Personal task"))
        #expect(try await pending(store) == ids)
        #expect(try await discard(ticket, store: store))
        #expect(try await store.task("m")?.title == "Personal task")
        #expect(try await pending(store).isEmpty)
    }

    // MARK: - Not offered

    @Test("A request that can be sent offers nothing")
    func sendable() async throws {
        let store = try await makeStore()
        let ids = try await queue(
            [Edit(id: "title", entity: personal, field: "title", value: .string("Edited"))], command: "edit",
            in: store)
        #expect(try await prepare(try await plan(ids, in: store), store: store) == nil)
    }

    @Test(
        "A group with a refused, failed or foreign change is not offered",
        arguments: ["clear", "refused", "failed", "foreign"])
    func unclearMember(_ kind: String) async throws {
        let store = try await makeStore()
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: .label("l"), field: "name", value: JSONCoding.encode("Old"), ts: 1, device: "d"))
        }
        let blocked = try await queue(
            [Edit(id: "big", entity: personal, field: "title", value: .string(oversized))], command: "edit",
            in: store)
        // On another item: a failed change holds back its own.
        let second = try await queue(
            [Edit(id: "notes", entity: .label("l"), field: "name", value: .string("Label"))], command: "edit",
            device: kind == "foreign" ? "opentodo-apple:another" : nil, in: store)
        try await store.write { tx in
            if kind == "refused" { try tx.setStatus(.rejected(reason: "bad_value"), ofOps: second) }
            if kind == "failed" { try tx.setStatus(.failed(.offline), ofOps: second) }
        }
        let ticket = try await prepare(try await plan(blocked, in: store), store: store)
        #expect(ticket?.opIDs == (kind == "clear" ? blocked + second : nil))
        #expect(try await pending(store) == blocked + second)
    }

    @Test("Shared edits need the project, its owner and a known role", arguments: ["none", "owner", "role"])
    func withoutEvidence(_ kind: String) async throws {
        let store = try await makeStore()
        let (ids, request) = try await revokedTitles(store)
        switch kind {
        case "owner":
            try await observe(role: "editor", owner: "owner-2", at: observed, store: store)
            let seen = observation(role: "editor", owner: "owner-2")
            #expect(try await prepare(request, store: store, observation: seen) == nil)
        case "role":
            try await observe(role: "gardener", at: observed, store: store)
            #expect(try await prepare(request, store: store, observation: observation(role: "gardener")) == nil)
        default:
            #expect(try await prepare(request, store: store) == nil)
        }
        #expect(try await pending(store) == ids)
    }

    @Test(
        "Without a readable value to go back to, nothing is offered",
        arguments: [nil, JSONValue.string("enc:v1:unreadable")])
    func nothingToRestore(_ confirmed: JSONValue?) async throws {
        let store = try await makeStore()
        try await store.write { tx in
            let registers = try tx.fieldRegisters(of: personal).filter { $0.field != "title" }
            try tx.removeFieldRegisters(of: personal)
            for register in registers { try tx.writeFieldRegister(register) }
            if let confirmed {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: personal, field: "title", value: JSONCoding.encode(confirmed), ts: 1, device: "d"))
            }
        }
        let ids = try await queue(
            [
                Edit(id: "big", entity: personal, field: "title", value: .string(oversized)),
                Edit(id: "notes", entity: personal, field: "description", value: .string("Draft")),
            ], command: "edit", in: store)
        #expect(try await prepare(try await plan(ids, in: store), store: store) == nil)
        #expect(try await pending(store) == ids)
    }

    @Test("A plan the outbox no longer holds is refused like every other step")
    func obsoletePlan() async throws {
        let store = try await makeStore()
        let (ids, request) = try await movedDate(store)
        try await store.write { tx in try tx.removePendingOps([ids[0]]) }
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await prepare(request, store: store)
        }
    }

    // MARK: - Privacy

    @Test("Neither the ticket nor the review describes any content")
    func redacted() async throws {
        let store = try await makeStore()
        let (_, request) = try await revokedTitles(store)
        let ticket = try #require(
            try await prepare(request, store: store, observation: observation(role: "viewer")))
        let content = try #require(try await review(ticket, store: store))
        var dumped = ""
        dump(ticket, to: &dumped)
        dump(content, to: &dumped)
        let texts = [dumped, String(describing: ticket), String(reflecting: ticket), "\(content)"]
        for text in texts + [String(reflecting: content)] {
            for secret in ["draft", "Shared task", "Shared notes"] { #expect(!text.contains(secret)) }
        }
    }
}

private final class GroupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    /// The number of earlier calls.
    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }
}
#endif
