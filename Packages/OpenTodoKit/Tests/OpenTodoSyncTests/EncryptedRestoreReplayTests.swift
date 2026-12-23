#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A changed server generation in an encrypted account (issue #81): only registers the
/// encrypted transport can send are queued again, and nothing queued before is touched.
@Suite("Server restore of an encrypted account (issue #81)")
struct EncryptedRestoreReplayTests {
    private static let account = SharedIntentAccount(
        accountID: "home", server: URL(string: "https://todo.example.test")!, user: "user-1")
    private static let now = Date(timeIntervalSince1970: 1_766_000_000)
    private static let inbox = EntityRef.task("inbox")
    private static let own = EntityRef.task("own")
    private static let team = EntityRef.task("team")
    /// What ``seed(_:encrypted:user:known:directory:)`` confirms outside the shared project.
    private static let personal: Set<EntityRef> = [.project("p"), inbox, own, .label("l")]
    private static let shared: Set<EntityRef> = [
        .project("s"), team, .task("team-child"), .section("team-part"), .comment("team-note"),
    ]

    enum Kind: String, CaseIterable, Sendable {
        case inMemory, sqlite
    }

    // MARK: - Fixtures

    private func makeStore(_ kind: Kind) throws -> any LocalStore {
        switch kind {
        case .inMemory: InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
        case .sqlite: try SQLiteLocalStore.inMemory()
        }
    }

    /// Registers the server confirmed under `generation-1`: ``personal`` and ``shared``.
    private func seed(
        _ store: any LocalStore, encrypted: Bool = true, user: String? = "user-1", known: Set<String>? = ["s"],
        directory: [String] = ["s"]
    ) async throws {
        try await store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.cursor = 9
            checkpoint.generation = "generation-1"
            try tx.setSyncCheckpoint(checkpoint)
            if encrypted { try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey) }
            if let user { try tx.setSyncMetadata(Data(user.utf8), for: StoreScopeEvidence.accountUserIDKey) }
            try SyncMetadata(sharedProjects: known).write(tx)
            let memberships = directory.map {
                ProjectMembership(projectID: ProjectID($0), role: .editor, ownerID: "owner-1")
            }
            try tx.setSyncMetadata(JSONCoding.encode(memberships), for: TeamDirectory.key)
            try Self.confirm(.project("p"), ["name": .string("Home")], in: tx)
            try Self.confirm(.label("l"), ["name": .string("Errands")], in: tx)
            try Self.confirm(
                Self.inbox,
                ["title": .string("Dentist"), "project_id": .null, "created_at": .number(1_000)], in: tx)
            try Self.confirm(Self.own, ["title": .string("Paint"), "project_id": .string("p")], in: tx)
            try Self.confirm(.project("s"), ["name": .string("Team")], in: tx)
            try Self.confirm(Self.team, ["title": .string("Team plan"), "project_id": .string("s")], in: tx)
            try Self.confirm(
                .task("team-child"),
                ["title": .string("Team step"), "project_id": .null, "parent_id": .string("team")], in: tx)
            try Self.confirm(
                .section("team-part"), ["name": .string("Team part"), "project_id": .string("s")], in: tx)
            try Self.confirm(
                .comment("team-note"), ["body": .string("Team note"), "task_id": .string("team")], in: tx)
        }
    }

    private static func confirm(
        _ entity: EntityRef, _ fields: [String: JSONValue], in tx: any LocalStoreTransaction
    ) throws {
        for (field, value) in fields {
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: entity, field: field, value: JSONCoding.encode(value), ts: 5, device: "web-device"))
        }
    }

    @discardableResult
    private func enqueue(
        _ entity: EntityRef, _ field: String, _ value: JSONValue, command: CommandID? = nil,
        at date: Date = Self.now, in store: any LocalStore
    ) async throws -> OpID {
        let op = LocalOp(entity: entity, field: field, value: JSONCoding.encode(value))
        try await store.write { tx in _ = try tx.enqueue([op], commandID: command, now: date) }
        return op.id
    }

    /// Applies an answer of the restored server; `memberships` as JSON, `nil` without the key.
    /// `unknown` was sent with the request, and the server does not know its field.
    private func restore(
        _ store: any LocalStore, memberships: String? = #"[{"projectId":"s","role":"editor","ownerId":"owner-1"}]"#,
        unknown: OpID? = nil
    ) async throws {
        var json = #"{"cursor":0,"serverTime":1766000000000,"generation":"generation-2""#
        if let memberships { json += #","memberships":\#(memberships)"# }
        if let unknown { json += #","rejected":[{"id":"\#(unknown.rawValue)","reason":"unknown_field"}]"# }
        let response = try JSONDecoder().decode(SyncResponse.self, from: Data((json + "}").utf8))
        let sent = try await queue(store).filter { $0.id == unknown }
        let result = try await store.write { tx in
            try ExchangeApplier.apply(response, sent: sent, receivedAt: Self.now, in: tx)
        }
        #expect(result.regenerated)
        let checkpoint = try await store.syncCheckpoint()
        #expect(checkpoint.cursor == 0)
        #expect(checkpoint.generation == "generation-2")
    }

    private func queue(_ store: any LocalStore) async throws -> [PendingOp] {
        try await store.pendingOps(.all, limit: nil)
    }

    // MARK: - What is replayed

    @Test("Personal items are replayed whole with their clocks, shared ones not at all", arguments: Kind.allCases)
    func personalOnly(kind: Kind) async throws {
        let store = try makeStore(kind)
        try await seed(store)
        let registers = try await store.fieldRegisters()
        try await restore(store)

        let queued = try await queue(store)
        #expect(Set(queued.map(\.entity)) == Self.personal)
        #expect(Set(queued.map(\.register)) == Set(registers.filter { Self.personal.contains($0.entity) }))
        #expect(queued.allSatisfy { $0.commandID == nil && $0.status == .pending && $0.attempts == 0 })
        // Left out of the outbox only: what the device knows stays.
        #expect(try await store.fieldRegisters() == registers)
    }

    @Test("An account that does not encrypt replays every register", arguments: Kind.allCases)
    func ordinaryAccount(kind: Kind) async throws {
        let store = try makeStore(kind)
        try await seed(store, encrypted: false)
        try await store.write { tx in
            try Self.confirm(Self.inbox, ["recurrence": .string("every day")], in: tx)
            try Self.confirm(.reminder("r"), ["task_id": .string("inbox")], in: tx)
        }
        let registers = try await store.fieldRegisters()
        try await restore(store)
        #expect(try await Set(queue(store).map(\.register)) == Set(registers))
    }

    @Test(
        "One field that cannot be sent keeps its whole task out, and only that task",
        arguments: [
            ("recurrence", JSONValue.string("not a rule")),
            ("series_id", JSONValue.string("enc:v1:bad")),
            ("completed_by", JSONValue.bool(true)),
            ("a_later_field", JSONValue.bool(true)),
            ("description", JSONValue.string("enc:v1:unopened")),
            // Fits as it is, not once sealed.
            ("description", JSONValue.string(String(repeating: "a", count: 52_000))),
        ])
    func unsupportedField(field: String, value: JSONValue) async throws {
        let store = try makeStore(.inMemory)
        try await seed(store)
        try await store.write { tx in try Self.confirm(Self.inbox, [field: value], in: tx) }
        let registers = try await store.fieldRegisters()
        try await restore(store)
        #expect(try await Set(queue(store).map(\.entity)) == Self.personal.subtracting([Self.inbox]))
        #expect(try await store.fieldRegisters() == registers)
    }

    @Test("Personal reminders and preferences replay independently of unsupported notes")
    func unsupportedKinds() async throws {
        let store = try makeStore(.inMemory)
        try await seed(store)
        try await store.write { tx in
            try Self.confirm(.reminder("r"), ["task_id": .string("inbox")], in: tx)
            try Self.confirm(EntityRef(kind: "user_prefs", id: "me"), ["complete_subtasks": .string("keep")], in: tx)
            try Self.confirm(EntityRef(kind: "note", id: "n"), ["title": .string("Page")], in: tx)
        }
        try await restore(store)
        let wanted = Self.personal.union([.reminder("r"), UserPreferences.entity])
        #expect(try await Set(queue(store).map(\.entity)) == wanted)
    }

    // MARK: - Memberships and proof

    enum Listing: String, CaseIterable, Sendable {
        /// Shared until the restore, and no longer.
        case before
        /// Shared until the restore as only the directory still said.
        case beforeInDirectory
        /// Shared since the restore.
        case after
        /// The answer says nothing about memberships.
        case unlisted
    }

    @Test("A project shared before or after the restore is never replayed as personal", arguments: Listing.allCases)
    func changedMemberships(listing: Listing) async throws {
        let store = try makeStore(.inMemory)
        try await seed(
            store, known: listing == .before || listing == .unlisted ? ["s"] : [],
            directory: listing == .after ? [] : ["s"])
        switch listing {
        case .before, .beforeInDirectory: try await restore(store, memberships: "[]")
        case .after: try await restore(store)
        case .unlisted: try await restore(store, memberships: nil)
        }
        let expected = listing == .unlisted ? [Self.inbox, .label("l")] : Self.personal
        #expect(try await Set(queue(store).map(\.entity)) == expected)
    }

    @Test("While sharing is unknown on either side, nothing of any project is replayed", arguments: [true, false])
    func unknownMemberships(isKnownBefore: Bool) async throws {
        let store = try makeStore(.inMemory)
        try await seed(store, known: isKnownBefore ? ["s"] : nil)
        // An entry without its project: it could be any of them.
        try await restore(store, memberships: isKnownBefore ? #"[{"role":"editor"}]"# : "[]")
        #expect(try await Set(queue(store).map(\.entity)) == [Self.inbox, .label("l")])
    }

    @Test("Without the account's recorded user nothing is replayed")
    func unknownUser() async throws {
        let store = try makeStore(.inMemory)
        try await seed(store, user: nil)
        try await restore(store)
        #expect(try await queue(store).isEmpty)
    }

    @Test("A task without a list, or with a move across sharing waiting, is not replayed")
    func unprovenScope() async throws {
        let store = try makeStore(.inMemory)
        try await seed(store)
        try await store.write { tx in try Self.confirm(.task("lost"), ["title": .string("Lost")], in: tx) }
        let move = try await enqueue(Self.own, "project_id", .string("s"), command: .generate(), in: store)
        try await restore(store)
        let queued = try await queue(store)
        #expect(Set(queued.map(\.entity)) == Self.personal)
        #expect(queued.filter { $0.entity == Self.own }.map(\.id) == [move])
    }

    // MARK: - What was queued before

    @Test("Every op queued before the restore stays exactly as it was", arguments: Kind.allCases)
    func queuedOps(kind: Kind) async throws {
        let store = try makeStore(kind)
        try await seed(store)
        try await enqueue(Self.inbox, "title", .string("Dentist at 10"), command: .generate(), in: store)
        // Without a command, as an earlier restore queued them: also what cannot be sent.
        try await enqueue(Self.inbox, "priority", .number(1), in: store)
        try await enqueue(.task("repeats"), "recurrence", .string("every day"), in: store)
        try await enqueue(Self.team, "title", .string("Team plan"), in: store)
        try await enqueue(.reminder("r"), "task_id", .string("inbox"), in: store)
        let refused = try await enqueue(.label("l"), "color", .string("red"), command: .generate(), in: store)
        let failed = try await enqueue(Self.own, "title", .string("Paint it"), command: .generate(), in: store)
        try await store.write { tx in
            try tx.markOpsRejected([OpRejection(opID: refused, reason: "invalid")])
            try tx.markOpsFailed([failed], error: .contract())
        }
        let before = try await queue(store)
        try await restore(store)

        let known = Set(before.map(\.id))
        let after = try await queue(store)
        #expect(after.filter { known.contains($0.id) } == before)
        // The transport sends nothing of a task with a failed op, so replaying it would block.
        let replayed = Set(after.filter { !known.contains($0.id) }.map(\.entity))
        #expect(replayed == Self.personal.subtracting([Self.own]))
    }

    @Test("An edit this very answer refuses as unknown keeps its task out too")
    func unknownField() async throws {
        let store = try makeStore(.inMemory)
        try await seed(store)
        let edit = try await enqueue(Self.own, "priority", .number(1), command: .generate(), in: store)
        try await restore(store, unknown: edit)
        let queued = try await queue(store)
        #expect(queued.first { $0.id == edit }?.status.isFailed == true)
        #expect(queued.filter { $0.entity == Self.own }.map(\.id) == [edit])
        #expect(Set(queued.map(\.entity)) == Self.personal)
    }

    @Test("A task whose edit is only held is replayed, and waits with it")
    func heldOp() async throws {
        let store = try makeStore(.inMemory)
        try await seed(store)
        let edit = try await enqueue(Self.own, "title", .string("Paint it"), command: .generate(), in: store)
        try await store.write { tx in
            let ops = try tx.pendingOps(.all, limit: nil).filter { $0.id == edit }
            try HeldOps.hold(ops, error: .accessExpired, in: tx)
        }
        try await restore(store)
        let replayed = try await queue(store).filter { $0.id != edit }
        #expect(Set(replayed.map(\.entity)) == Self.personal)
        let planned = try await store.write { tx in
            try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
        }
        #expect(Set(planned.sent.map(\.entity)) == Self.personal.subtracting([Self.own]))
    }

    @Test("The marker is the one the discard check reads")
    func marker() {
        #expect(EncryptedRestoreReplay.encryptionMarkerKey == BlockedTextDiscardCheck.encryptionMarkerKey)
    }

    // MARK: - Whole runs

    /// The checks and the sealing of the encrypted account transport, in front of `server`.
    private struct EncryptedServer: MembershipAwareTransport {
        let server: FakeSyncServer
        let clock: TestClock
        let outbox: EncryptedOutbox
        let writer: EncryptedExchange
        let intentAccount = EncryptedRestoreReplayTests.account
        let sessionID = UUID()

        init(_ server: FakeSyncServer, device: Device, key: SymmetricKey) throws {
            self.server = server
            clock = device.clock
            outbox = EncryptedOutbox(
                accountID: intentAccount.accountID, server: intentAccount.server, store: device.store)
            writer = EncryptedExchange(cipher: try EncryptedContent(key: key))
        }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            try await exchange(request, observation: nil, session: sessionID)
        }

        func exchange(
            _ request: SyncRequest, observation: MembershipObservation?, session: UUID
        ) async throws -> SyncResponse {
            let authorization = try await outbox.authorizeShared(
                request, user: intentAccount.user, observation: observation, now: clock.now)
            guard authorization.isAuthorized else {
                if authorization.refused == [.membershipsStale]
                    || authorization.resolution.blocked == [.membershipsUnknown]
                {
                    throw SyncPreflightError.refreshMemberships
                }
                throw EncryptedExchange.Failure.unresolvedScope
            }
            let sealed = try writer.sending(request, scope: authorization.exchangeScope(for:))
            return try writer.receiving(await server.exchange(sealed))
        }
    }

    private func restoredServer(memberships: [JSONValue]) -> FakeSyncServer {
        let server = FakeSyncServer()
        server.update {
            $0.generation = "generation-2"
            $0.membershipObjects = memberships
        }
        return server
    }

    private static let listed = JSONValue.object([
        "projectId": .string("s"), "role": .string("editor"), "ownerId": .string("owner-1"),
    ])

    private func makeDevice(_ kind: Kind) throws -> Device {
        switch kind {
        case .inMemory: Device("opentodo-apple:device-a")
        case .sqlite: try Device(sqlite: "opentodo-apple:device-a")
        }
    }

    @Test("Sync restores repeat rules and reminders, keeping personal titles sealed and shared text local", arguments: Kind.allCases)
    func completes(kind: Kind) async throws {
        let device = try makeDevice(kind)
        try await seed(device.store)
        try await device.store.write { tx in
            try Self.confirm(
                .task("repeats"),
                ["title": .string("Water plants"), "project_id": .null, "recurrence": .string("every day")], in: tx)
            try Self.confirm(.reminder("r"), ["task_id": .string("inbox")], in: tx)
        }
        try await enqueue(
            Self.inbox, "title", .string("Dentist at 10"), command: .generate(), at: device.clock.now,
            in: device.store)
        let server = restoredServer(memberships: [Self.listed])
        let key = SymmetricKey(size: .bits256)
        let engine = device.engine(try EncryptedServer(server, device: device, key: key))

        #expect(await engine.sync().outcome == .completed)
        #expect(try await queue(device.store).isEmpty)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
        #expect(server.ids("task") == ["inbox", "own", "repeats"])
        #expect(server.ids("project") == ["p"])
        #expect(server.ids("label") == ["l"])
        #expect(server.ids("reminder") == ["r"])
        #expect(server.values("task", "repeats")["recurrence"] == .string("every day"))
        for unsent in ["section", "comment"] { #expect(server.ids(unsent).isEmpty) }
        guard case .string(let title)? = server.values("task", "inbox")["title"] else {
            Issue.record("The edit did not reach the server")
            return
        }
        let binding = SyncOp(
            id: "", entity: "task", entityId: "inbox", field: "title", value: .null, ts: 1, device: "")
        #expect(try EncryptedContent(key: key).open(title, for: binding) == "Dentist at 10")
        let wire = String(decoding: JSONCoding.encode(server.requests.flatMap(\.ops)), as: UTF8.self)
        for text in ["Dentist", "Errands", "Team plan", "Team part", "Team note", "Water plants"] {
            #expect(!wire.contains(text))
        }
        // Still on the device, for as long as the server lists the project.
        let registers = try await device.registerValues()
        #expect(registers["task/repeats/recurrence"] == JSONCoding.encode("every day"))
        #expect(registers["task/team/title"] == JSONCoding.encode("Team plan"))
    }

    @Test("A project the restored server no longer shares is purged, and nothing of it is sent")
    func endedSharing() async throws {
        let device = try makeDevice(.inMemory)
        try await seed(device.store)
        let server = restoredServer(memberships: [])
        let engine = device.engine(
            try EncryptedServer(server, device: device, key: SymmetricKey(size: .bits256)))

        #expect(await engine.sync().outcome == .completed)
        #expect(server.ids("task") == ["inbox", "own"])
        #expect(server.ids("project") == ["p"])
        let known = Set(try await device.store.fieldRegisters().map(\.entity))
        #expect(!known.contains(.project("s")))
        #expect(!known.contains(Self.team))
        // The app says so (RestoreAccessLossTests).
        let notice = try await device.store.read { tx in try RestoreAccessLoss.notice(tx) }
        #expect(notice != nil)
    }

    @Test("A shared edit loses its approval with the restore and stays queued, unsent")
    func unapprovedEdit() async throws {
        let device = try makeDevice(.inMemory)
        try await seed(device.store)
        let now = device.clock.now
        let edit = try await enqueue(
            Self.team, "title", .string("Team plan B"), command: .generate(), at: now, in: device.store)
        try await device.store.write { tx in
            try SharedIntentLedger.record(
                [edit], in: "s", origin: .shared, account: Self.account, at: now, tx: tx)
        }
        let server = restoredServer(memberships: [Self.listed])
        let engine = device.engine(
            try EncryptedServer(server, device: device, key: SymmetricKey(size: .bits256)))

        // Twice: neither the replay nor a retry stands in for the user's approval.
        for _ in 0..<2 {
            #expect(await engine.sync().outcome == .transferPaused)
            #expect(server.requests.allSatisfy { $0.ops.isEmpty })
            #expect(server.registers.isEmpty)
            let ledger = try await device.store.read { try SharedIntentLedger.intents(for: Self.account, in: $0) }
            #expect(ledger.map(\.opID) == [edit.rawValue])
            #expect(ledger.first?.revokedAt != nil)
            let queued = try await queue(device.store)
            #expect(queued.filter { Self.shared.contains($0.entity) }.map(\.id) == [edit])
            #expect(queued.first { $0.id == edit }?.status == .pending)
            #expect(Set(queued.map(\.entity)) == Self.personal.union([Self.team]))
        }
    }
}
#endif
