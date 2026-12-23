#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #81: which queued changes stay out of a request with the copies, deletions or restored
/// originals of a shared move that can be neither sent nor reviewed, and that nothing else does.
/// Synthetic data only.
@Suite("Revoked copies of a shared move (issue #81)")
struct RevokedMoveCopiesTests {
    private static let account = SharedIntentAccount(
        accountID: "home", server: URL(string: "https://todo.example.test")!, user: "user-1")
    private static let now = Date(timeIntervalSince1970: 1_766_000_000)
    private static let move: CommandID = "move"
    private static let copies: Set<EntityRef> = [.task("root-copy"), .task("child-copy")]
    private static let originals: Set<EntityRef> = [.task("root"), .task("child")]
    private static let mine: EntityRef = .task("mine")

    private static let confirmed = ProjectMembership(projectID: "s", role: .editor, ownerID: "owner-1")
    private static let newOwner = ProjectMembership(projectID: "s", role: .editor, ownerID: "owner-2")

    // MARK: - Setup

    /// An encrypted account that is a member of the shared project `s`.
    private func emptyStore() async throws -> any LocalStore {
        let store: any LocalStore = InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
        try await store.write { tx in
            try tx.setSyncMetadata(
                BlockedTextDiscardCheck.encryptionMarkerValue, for: BlockedTextDiscardCheck.encryptionMarkerKey)
            try tx.setSyncMetadata(Data(Self.account.user.utf8), for: StoreScopeEvidence.accountUserIDKey)
        }
        try await list([Self.confirmed], store)
        return store
    }

    /// The approved copies of a move into the shared project `s`, sent once without an answer.
    private func queued(_ move: CommandID = Self.move) async throws -> any LocalStore {
        let store = try await emptyStore()
        try await store.write { tx in
            func copy(_ id: String, _ title: String, parent: FieldValue) -> [FieldWrite] {
                [
                    FieldWrite(.task, id, "title", .string(title), previous: nil),
                    FieldWrite(.task, id, "project_id", .string("s"), previous: nil),
                    FieldWrite(.task, id, "parent_id", parent, previous: nil),
                    FieldWrite(
                        .task, id, "created_at", .milliseconds(JSONCoding.milliseconds(Self.now)), previous: nil),
                ]
            }
            let writes =
                copy("root-copy", "Paint", parent: .null) + copy("child-copy", "Primer", parent: .string("root-copy"))
            try LocalStructure.apply(writes, commandID: move, now: Self.now, in: tx)
            let ops = try tx.pendingOps(.command(move), limit: nil).map(\.id)
            let consent = DisclosureConsent(
                user: Self.account.user, projectID: "s", source: ScopeEntity(kind: "task", id: "root"),
                grantedAt: Self.now)
            try SharedIntentLedger.record(
                ops, in: "s", origin: .disclosedPersonal(consent), account: Self.account, at: Self.now, tx: tx)
            try tx.markOpsSent(ops)
        }
        return store
    }

    /// What ends a move or its undo: the deletion of the originals or the copies, or the
    /// restoration of the originals.
    enum Step: CaseIterable {
        case deletion, restoration
    }

    /// ``originals`` in `s` with an approved `step` of a move, sent once without an answer.
    private func queuedStep(_ step: Step) async throws -> any LocalStore {
        let store = try await emptyStore()
        try await queue(step, of: ["root", "child"], as: Self.move, store)
        try await markSent(Self.move, store)
        return store
    }

    /// Tasks of `s` the server has, and their approved deletion or restoration as `command`.
    private func queue(
        _ step: Step, of tasks: [String], as command: CommandID, isRecorded: Bool = true, _ store: any LocalStore
    ) async throws {
        let (value, previous): (FieldValue, FieldValue) =
            step == .deletion ? (.date(Self.now), .null) : (.null, .date(Self.now))
        let fields: [(name: String, value: FieldValue)] = [
            ("title", .string("Paint")), ("project_id", .string("s")), ("parent_id", .null),
            ("created_at", .milliseconds(1_000)), ("deleted_at", previous),
        ]
        var known: [ReceivedOp] = []
        for task in tasks {
            for field in fields {
                known.append(
                    ReceivedOp(
                        id: .generate(), entity: .task(TaskID(task)), field: field.name,
                        value: LocalStructure.value(field.value), ts: 1, device: "other-device"))
            }
        }
        let confirmed = ServerChanges(ops: known, cursor: 1)
        try await store.write { tx in
            try tx.applyServerChanges(confirmed)
            let writes = tasks.map { FieldWrite(.task, $0, "deleted_at", value, previous: previous) }
            try LocalStructure.apply(writes, commandID: command, now: Self.now, in: tx)
            try SharedIntentLedger.record(
                tx.pendingOps(.command(command), limit: nil).map(\.id), in: "s",
                origin: step == .deletion ? .removedFromShared : .shared, account: Self.account, at: Self.now, tx: tx)
            if isRecorded { try RevokedMoveCopies.recordStep(command, in: tx) }
        }
    }

    private func markSent(_ command: CommandID, _ store: any LocalStore) async throws {
        try await store.write { tx in
            try tx.markOpsSent(tx.pendingOps(.command(command), limit: nil).map(\.id))
        }
    }

    /// Applies an answer with these memberships, as the engine does.
    private func list(_ memberships: [ProjectMembership], _ store: any LocalStore) async throws {
        try await store.write { tx in
            var metadata = try SyncMetadata.read(tx)
            metadata.sharedProjects = Set(memberships.map(\.projectID.rawValue))
            try metadata.write(tx)
            try tx.setSyncMetadata(JSONCoding.encode(memberships), for: TeamDirectory.key)
            let entries = memberships.map {
                SyncResponse.Membership(
                    projectId: $0.projectID.rawValue, role: $0.role?.rawValue, ownerId: $0.ownerID?.rawValue)
            }
            let seen = MembershipObservation(user: Self.account.user, memberships: entries, observedAt: Self.now)
            try SharedIntentLedger.reconcile(account: Self.account, observation: seen, in: tx)
        }
    }

    private static func text(_ entity: EntityRef, _ field: String, _ value: String) -> LocalOp {
        LocalOp(entity: entity, field: field, value: JSONCoding.encode(value))
    }

    private func enqueue(_ ops: [LocalOp], _ command: CommandID, _ store: any LocalStore) async throws {
        try await store.write { tx in _ = try tx.enqueue(ops, commandID: command, now: Self.now) }
    }

    /// The server has these tasks.
    private func confirm(_ tasks: [EntityRef], _ store: any LocalStore) async throws {
        let ops = tasks.map {
            ReceivedOp(
                id: .generate(), entity: $0, field: "title", value: JSONCoding.encode("Known"), ts: 1,
                device: "other-device")
        }
        try await store.write { tx in try tx.applyServerChanges(ServerChanges(ops: ops, cursor: 1)) }
    }

    /// What the next request would change.
    private func planned(_ store: any LocalStore) async throws -> Set<EntityRef> {
        try await store.write { tx in
            let hasOps = try ExchangePlan.hasOpsToSend(in: tx)
            let plan = try ExchangePlan.prepare(in: tx, opLimit: 500, byteLimit: .max, timeZone: .gmt, now: Self.now)
            #expect(plan.sent.isEmpty == !hasOps)
            return Set(plan.sent.map(\.entity))
        }
    }

    private func metadata(_ key: String, _ store: any LocalStore) async throws -> Data? {
        try await store.read { tx in try tx.syncMetadata(key) }
    }

    private func notice(_ store: any LocalStore) async throws -> StoppedMoveNotice? {
        try await store.read { tx in try StoppedMoves.notice(tx) }
    }

    // MARK: - Which copies

    @Test("Only a project that is gone or has another owner keeps the copies back", arguments: [true, false])
    func lostTarget(isGone: Bool) async throws {
        let store = try await queued()
        #expect(try await planned(store) == Self.copies)

        try await list(isGone ? [] : [Self.newOwner], store)
        let waiting = try await store.pendingOps(.all, limit: nil)
        let ledger = try #require(try await metadata(SharedIntentLedger.key, store))
        #expect(try await planned(store).isEmpty)
        try await enqueue([Self.text(Self.mine, "title", "Call")], "private", store)
        #expect(try await planned(store) == [Self.mine])

        // They stay as they were, and so do their approvals.
        #expect(try await store.pendingOps(.command(Self.move), limit: nil) == waiting)
        #expect(try await metadata(SharedIntentLedger.key, store) == ledger)

        // Back under the same owner they are planned again, for the usual review.
        try await list([Self.confirmed], store)
        #expect(try await planned(store) == Self.copies.union([Self.mine]))
    }

    @Test("A role that may no longer edit keeps the usual review")
    func roleDowngrade() async throws {
        let store = try await queued()
        try await list([ProjectMembership(projectID: "s", role: .viewer, ownerID: "owner-1")], store)
        #expect(try await planned(store) == Self.copies)
        #expect(try await notice(store) == nil)
    }

    @Test("A move out of the personal scope is not covered: its command also deletes the original")
    func personalMove() async throws {
        let store = try await queued()
        let deletion = LocalOp(
            entity: Self.mine, field: "deleted_at", value: JSONCoding.encode(JSONCoding.milliseconds(Self.now)))
        try await enqueue([deletion], Self.move, store)
        try await list([], store)
        #expect(try await planned(store) == Self.copies.union([Self.mine]))
        #expect(try await notice(store) == nil)
    }

    enum Doubt: CaseIterable {
        case notEncrypted, anotherUser, noMemberships, membershipsDisagree
    }

    @Test("Any doubt about the account's records leaves the copies in the request", arguments: Doubt.allCases)
    func unprovenLoss(doubt: Doubt) async throws {
        let store = try await queued()
        try await list([], store)
        try await store.write { tx in
            switch doubt {
            case .notEncrypted: try tx.setSyncMetadata(nil, for: BlockedTextDiscardCheck.encryptionMarkerKey)
            case .anotherUser: try tx.setSyncMetadata(Data("user-2".utf8), for: StoreScopeEvidence.accountUserIDKey)
            case .noMemberships, .membershipsDisagree:
                var metadata = try SyncMetadata.read(tx)
                metadata.sharedProjects = doubt == .noMemberships ? nil : ["s"]
                try metadata.write(tx)
            }
        }
        #expect(try await planned(store) == Self.copies)
        #expect(try await notice(store) == nil)
    }

    @Test("A move that still runs keeps its copies in the request until it ends")
    func runningMove() async throws {
        let move = CommandID.generate()
        let store = try await queued(move)
        RevokedMoveCopies.beginMove(move)
        defer { RevokedMoveCopies.endMove(move) }
        try await list([], store)
        #expect(try await planned(store) == Self.copies)
        #expect(try await notice(store) == nil)

        RevokedMoveCopies.endMove(move)
        #expect(try await planned(store).isEmpty)
        #expect(try await notice(store) != nil)
    }

    // MARK: - Deletions and restored originals

    @Test("Another owner keeps a move's deletion or restoration back, and nothing else", arguments: Step.allCases)
    func lostStep(step: Step) async throws {
        let store = try await queuedStep(step)
        #expect(try await planned(store) == Self.originals)
        #expect(try await notice(store) == nil)

        try await list([Self.newOwner], store)
        let waiting = try await store.pendingOps(.all, limit: nil)
        let ledger = try #require(try await metadata(SharedIntentLedger.key, store))
        try await enqueue([Self.text(Self.mine, "title", "Call")], "private", store)
        #expect(try await planned(store) == [Self.mine])
        let told = try #require(try await notice(store))
        #expect(try await planned(store) == [Self.mine])
        #expect(try await notice(store) == told)

        // They stay as they were, and so do their approvals.
        #expect(try await store.pendingOps(.command(Self.move), limit: nil) == waiting)
        #expect(try await metadata(SharedIntentLedger.key, store) == ledger)

        // Back under the same owner they are planned again, for the usual review.
        try await list([Self.confirmed], store)
        #expect(try await planned(store) == Self.originals.union([Self.mine]))
    }

    @Test("A role that may no longer edit keeps the usual review of a step", arguments: Step.allCases)
    func roleDowngradeOfStep(step: Step) async throws {
        let store = try await queuedStep(step)
        try await list([ProjectMembership(projectID: "s", role: .viewer, ownerID: "owner-1")], store)
        #expect(try await planned(store) == Self.originals)
        #expect(try await notice(store) == nil)
    }

    @Test("Any other deletion or restoration of shared tasks is never left out", arguments: Step.allCases)
    func ordinaryChange(step: Step) async throws {
        let store = try await emptyStore()
        try await queue(step, of: ["other"], as: "ordinary", isRecorded: false, store)
        try await list([Self.newOwner], store)
        #expect(try await planned(store) == [.task("other")])
        #expect(try await notice(store) == nil)
    }

    @Test("An ordinary change of the same kind is still sent beside a move's step", arguments: Step.allCases)
    func ordinaryChangeBesideStep(step: Step) async throws {
        let store = try await queuedStep(step)
        try await queue(step, of: ["other"], as: "ordinary", isRecorded: false, store)
        try await list([Self.newOwner], store)
        #expect(try await planned(store) == [.task("other")])
        #expect(try await notice(store) != nil)
    }

    @Test("A step is left out only whole: an op added to its command later is no part of it", arguments: Step.allCases)
    func extendedCommand(step: Step) async throws {
        let store = try await queuedStep(step)
        try await queue(step, of: ["other"], as: "ordinary", isRecorded: false, store)
        try await enqueue([Self.text(.task("other"), "title", "Later")], Self.move, store)
        try await list([Self.newOwner], store)
        #expect(try await planned(store) == Self.originals.union([.task("other")]))
        #expect(try await notice(store) == nil)
    }

    @Test("What refers to a task of a step can go, a command that also changes the task waits")
    func workBesideStep() async throws {
        let store = try await queuedStep(.restoration)
        try await list([Self.newOwner], store)
        try await confirm([.task("bulk")], store)
        let reminder = EntityRef(kind: .reminder, id: "bell")
        try await enqueue([Self.text(reminder, "task_id", "root")], "reminder", store)
        let bulk: [EntityRef] = [.task("root"), .task("bulk")]
        try await enqueue(bulk.map { Self.text($0, "description", "Both") }, "bulk", store)
        #expect(try await planned(store) == [reminder])
    }

    @Test("A deletion that was never submitted is taken back, with one notice")
    func unsentDeletion() async throws {
        let store = try await emptyStore()
        try await queue(.deletion, of: ["root", "child"], as: Self.move, store)
        let destination = ProjectMembership(projectID: "loft", role: .editor, ownerID: "owner-1")
        try await list([Self.confirmed, destination], store)
        try await store.write { tx in
            try tx.upsertTask(TaskItem(id: "copy", title: "Paint", projectID: "loft", createdAt: Self.now))
            try GuardedDeletions.record(Self.move, keeping: ["copy"], in: tx)
        }
        try await list([Self.newOwner, destination], store)
        let isolated = try await store.write { tx in try RevokedMoveCopies.isolate(in: tx) }
        #expect(isolated.isEmpty)
        #expect(try await notice(store) == nil)

        #expect(try await planned(store).isEmpty)
        #expect(try await notice(store) != nil)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await metadata(RevokedMoveCopies.stepsKey, store) == nil)
        #expect(try await metadata(RevokedMoveCopies.key, store) == nil)
    }

    @Test("A step is remembered until the server settled all of it", arguments: Step.allCases)
    func forgottenStep(step: Step) async throws {
        let store = try await queuedStep(step)
        let ops = try await store.pendingOps(.command(Self.move), limit: nil).map(\.id)
        try #require(ops.count == 2)
        try await store.write { tx in
            try tx.applyServerChanges(ServerChanges(acknowledged: [ops[0]], cursor: 1))
        }
        try await list([Self.newOwner], store)
        #expect(try await planned(store).isEmpty)
        #expect(try await notice(store) != nil)
        #expect(try await metadata(RevokedMoveCopies.stepsKey, store) != nil)

        try await store.write { tx in try tx.markOpsRejected([OpRejection(opID: ops[1], reason: "forbidden")]) }
        #expect(try await planned(store).isEmpty)
        #expect(try await metadata(RevokedMoveCopies.stepsKey, store) == nil)
    }

    @Test("Only unsent, approved deletions or restorations are recorded as a step")
    func refusedRecord() async throws {
        func expectRefused(_ store: any LocalStore) async {
            await #expect(throws: RevokedMoveCopies.Failure.notMoveStep) {
                try await store.write { tx in try RevokedMoveCopies.recordStep(Self.move, in: tx) }
            }
        }
        try await expectRefused(emptyStore())
        try await expectRefused(queued())
        try await expectRefused(queuedStep(.deletion))

        let mixed = try await emptyStore()
        try await queue(.deletion, of: ["root"], as: Self.move, isRecorded: false, mixed)
        try await enqueue([Self.text(Self.mine, "title", "Call")], Self.move, mixed)
        await expectRefused(mixed)
        #expect(try await metadata(RevokedMoveCopies.stepsKey, mixed) == nil)
    }

    // MARK: - What waits with them

    @Test("A command that also changes a copy waits whole, with every other change of its items")
    func wholeCommands() async throws {
        let store = try await queued()
        try await list([], store)
        try await confirm([.task("bulk"), .task("other")], store)
        try await enqueue([Self.text(.task("bulk"), "title", "Earlier")], "earlier", store)
        let bulk: [EntityRef] = [.task("root-copy"), .task("bulk")]
        try await enqueue(bulk.map { Self.text($0, "description", "Both") }, "bulk", store)
        try await enqueue([Self.text(.task("other"), "title", "Alone")], "other", store)
        #expect(try await planned(store) == [.task("other")])
    }

    @Test("What refers to a copy or to an item created with one waits. A task the server has holds nothing back")
    func dependentWork() async throws {
        let store = try await queued()
        try await list([], store)
        try await confirm([.task("bulk")], store)
        // A subtask of a copy with its reminder, and a new task from a command that also edits the
        // copy and `bulk`.
        try await enqueue([Self.text(.task("subtask"), "parent_id", "child-copy")], "subtask", store)
        let reminders = ["of-subtask": "subtask", "of-new": "new", "of-bulk": "bulk"]
        for (id, task) in reminders {
            let reminder = EntityRef(kind: .reminder, id: id)
            try await enqueue([Self.text(reminder, "task_id", task)], CommandID(id), store)
        }
        let together: [EntityRef] = [.task("root-copy"), .task("new"), .task("bulk")]
        try await enqueue(together.map { Self.text($0, "description", "All") }, "together", store)
        #expect(try await planned(store) == [EntityRef(kind: .reminder, id: "of-bulk")])
    }

    @Test("The settings never wait, and a command that would hold them back holds back nothing")
    func settings() async throws {
        let store = try await queued()
        try await list([], store)
        func order() -> LocalOp {
            LocalOp(
                entity: UserPreferences.entity, field: "today_manual_order", value: JSONCoding.encode(["root-copy"]))
        }
        try await enqueue([order()], "order", store)
        #expect(try await planned(store) == [UserPreferences.entity])

        try await enqueue([order(), Self.text(.task("root-copy"), "title", "Two coats")], "mixed", store)
        #expect(try await planned(store) == Self.copies.union([UserPreferences.entity]))
    }

    // MARK: - Telling the user

    @Test("The user is told once for a move, however often its project comes and goes")
    func toldOnce() async throws {
        let store = try await queued()
        try await list([], store)
        #expect(try await notice(store) == nil)
        #expect(try await planned(store).isEmpty)
        let told = try #require(try await notice(store))
        #expect(try await planned(store).isEmpty)
        #expect(try await notice(store) == told)

        try await store.write { tx in try StoppedMoves.dismiss(told.id, in: tx) }
        try await list([Self.confirmed], store)
        #expect(try await planned(store) == Self.copies)
        try await list([Self.newOwner], store)
        #expect(try await planned(store).isEmpty)
        #expect(try await notice(store) == nil)

        // Nothing is remembered once the copies left the outbox.
        #expect(try await metadata(RevokedMoveCopies.key, store) != nil)
        try await store.write { tx in
            let ops = try tx.pendingOps(.all, limit: nil).map(\.id)
            try tx.applyServerChanges(ServerChanges(acknowledged: ops, cursor: 1))
        }
        #expect(try await planned(store).isEmpty)
        #expect(try await metadata(RevokedMoveCopies.key, store) == nil)
    }
}
#endif
