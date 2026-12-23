#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the upload of a move's copies got no answer, and then the loft, the project they
/// were for, changed. They can be neither sent again nor reviewed. Through the app's own
/// encrypted session, like the rest of the suite.
extension LiveEncryptedProjectMoveTests {
    /// How the upload ended, and what happened to the loft after that.
    struct Loss: Sendable, CustomTestStringConvertible {
        /// The server has the copies. Otherwise the request never arrived.
        var arrived: Bool
        var change: TargetChange

        static let all = [true, false].flatMap { arrived in
            TargetChange.allCases.map { Loss(arrived: arrived, change: $0) }
        }

        var testDescription: String { (arrived ? "answer lost" : "request lost") + ", \(change)" }
    }

    /// What must not change about a queued op. Only the count of attempts may still rise until the
    /// app has learned what happened to the project.
    private struct Queued: Equatable {
        var id: OpID
        var value: Data
        var ts: Int64
        var isPending: Bool

        init(_ op: PendingOp) {
            id = op.id
            value = op.value
            ts = op.ts
            isPending = op.status == .pending
        }
    }

    // MARK: - Setup

    /// Moves `theirs` to the loft. The upload of the copies gets no answer, and they stay queued.
    private func interruptedMove(arrived: Bool, _ s: Setup) async throws -> [PendingOp] {
        s.wire.fail(arrived ? .answerLost : .connectionLost)
        let failure = try await failedMove(s)
        try #require(failure == .incompleteMove)
        s.wire.fail(nil)
        #expect(copies(s).count == (arrived ? 2 : 0))
        let waiting = try await s.h.outbox()
        try #require(Set(waiting.map(\.entity.id)).count == 2)
        #expect(try await notice(s) == nil)
        return waiting
    }

    /// The loft changes, and the next run learns of it.
    private func apply(_ change: TargetChange, _ s: Setup) async throws {
        s.server.update { $0.memberships = change.memberships }
        await s.repository.refresh()
        try await expectApplied(change, s)
    }

    /// The loft is listed with the owner the user confirmed, and this account has `role`.
    private func restoreLoft(role: String, _ s: Setup) {
        s.server.update {
            $0.memberships = [
                Self.membership("loft", owner: "u-alex", role: role), Self.membership("renovation", owner: "u-alex"),
            ]
        }
    }

    private func notice(_ s: Setup) async throws -> StoppedMoveNotice? {
        try await s.h.store.read { tx in try StoppedMoves.notice(tx) }
    }

    /// The sharing records as they are stored.
    private func approvals(_ s: Setup) async throws -> Data? {
        try await s.h.store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) }
    }

    private func intents(_ s: Setup) async throws -> [SharedIntent] {
        let account = s.unlocking.intentAccount
        return try await s.h.store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
    }

    private func copy(of title: String, in ops: [PendingOp]) throws -> TaskID {
        let op = try #require(ops.first { $0.field == "title" && jsonValue($0.value) == .string(title) })
        return TaskID(op.entity.id)
    }

    /// Queues what the user can still do with the copies `root` and `child`, straight in the store:
    /// an edit, a subtask with a reminder, and a move of `child` on to the other shared project.
    private func addWork(root: TaskID, child: TaskID, _ s: Setup) async throws {
        let now = s.h.clock.now
        try await s.h.store.write { tx in
            func created(_ id: String, _ title: String, in project: String, parent: FieldValue) -> [FieldWrite] {
                [
                    FieldWrite(.task, id, "title", .string(title), previous: nil),
                    FieldWrite(.task, id, "project_id", .string(project), previous: nil),
                    FieldWrite(.task, id, "parent_id", parent, previous: nil),
                    FieldWrite(.task, id, "created_at", .milliseconds(JSONCoding.milliseconds(now)), previous: nil),
                ]
            }
            let edit = [FieldWrite(.task, root.rawValue, "title", .string("Two coats"), previous: .string("Paint"))]
            try LocalStructure.apply(edit, commandID: .generate(), now: now, in: tx)
            let subtask = created("varnish", "Varnish", in: "loft", parent: .string(root.rawValue))
            try LocalStructure.apply(subtask, commandID: .generate(), now: now, in: tx)
            let reminder = EntityRef(kind: .reminder, id: "varnish-reminder")
            let fields = [
                LocalOp(entity: reminder, field: "task_id", value: JSONCoding.encode("varnish")),
                LocalOp(entity: reminder, field: "kind", value: JSONCoding.encode("relative")),
                LocalOp(entity: reminder, field: "offset_minutes", value: JSONCoding.encode(10)),
                LocalOp(
                    entity: reminder, field: "created_at", value: JSONCoding.encode(JSONCoding.milliseconds(now))),
            ]
            try LocalStructure.apply(fields, commandID: .generate(), now: now, in: tx)
            let deletion = FieldWrite(
                .task, child.rawValue, "deleted_at", .milliseconds(JSONCoding.milliseconds(now)), previous: .null)
            let movedOn = created("moved-on", "Primer", in: "renovation", parent: .null) + [deletion]
            try LocalStructure.apply(movedOn, commandID: .generate(), now: now, in: tx)
        }
    }

    // MARK: - Tests

    @Test(
        "Copies without an answer hold nothing else back once their project is gone or has a new owner",
        arguments: Loss.all, StoreKind.allCases)
    func copiesOfLostTarget(loss: Loss, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let interrupted = try await interruptedMove(arrived: loss.arrived, s)
        let uploads = s.wire.uploads.count
        try await apply(loss.change, s)

        // Still queued as they were, still approved for nobody else, and only revoked.
        let waiting = try await s.h.outbox()
        #expect(waiting.map(Queued.init) == interrupted.map(Queued.init))
        for id in Set(waiting.map(\.entity.id)) { #expect(try await s.h.task(TaskID(id)) != nil) }
        let records = try #require(try await approvals(s))
        let revoked = try await intents(s)
        #expect(Set(revoked.map(\.opID)) == Set(waiting.map(\.id.rawValue)))
        #expect(revoked.allSatisfy { $0.revokedAt != nil && $0.projectID == "loft" && $0.ownerID == "u-alex" })

        // A private edit made now goes out, and a private task of another device comes in.
        let sealed = try s.content.seal("Buy milk", for: Self.title(of: "milk"), format: .v1)
        s.server.seed(TaskItem(id: "milk", title: sealed, createdAt: s.h.clock.now))
        try await expectPrivateTitleArrivesSealed(s)
        #expect(try await s.h.task("milk")?.title == "Buy milk")

        // Neither run planned the copies, asked about them or guessed what became of them.
        await s.repository.refresh()
        #expect(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(try await s.h.outbox() == waiting)
        #expect(try await approvals(s) == records)
        #expect(s.unlocking.recovery.currentGroup == nil && s.unlocking.recovery.current == nil)
        #expect(copies(s).count == (loss.arrived ? 2 : 0))
        try await expectOriginalsKept(s)
    }

    @Test("The user is told once, and dismissing that drops no copy", arguments: TargetChange.allCases)
    func toldOnce(change: TargetChange) async throws {
        let s = try await setUp(.sqlite)
        _ = try await interruptedMove(arrived: true, s)
        try await apply(change, s)
        let waiting = try await s.h.outbox()
        let told = try #require(try await notice(s))
        await s.repository.refresh()
        #expect(try await notice(s) == told)

        await s.repository.dismissStoppedMoveNotice(told.id)
        try await expectPrivateTitleArrivesSealed(s)
        #expect(try await notice(s) == nil)
        #expect(try await s.h.outbox() == waiting)
    }

    @Test(
        "What the user adds to a copy waits with it and reaches no other project", arguments: Loss.all,
        StoreKind.allCases)
    func laterWorkOnCopies(loss: Loss, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let interrupted = try await interruptedMove(arrived: loss.arrived, s)
        let uploads = s.wire.uploads.count
        try await apply(loss.change, s)
        let root = try copy(of: "Paint", in: interrupted)
        try await addWork(root: root, child: try copy(of: "Primer", in: interrupted), s)
        let waiting = try await s.h.outbox()
        #expect(waiting.count > interrupted.count)

        // The order of Today names a copy. It is the user's own setting and does not wait.
        let order = LocalOp(
            entity: UserPreferences.entity, field: "today_manual_order",
            value: JSONCoding.encode(["errand", root.rawValue]))
        let now = s.h.clock.now
        try await s.h.store.write { tx in
            try LocalStructure.apply([order], commandID: .generate(), now: now, in: tx)
        }
        try await expectPrivateTitleArrivesSealed(s)
        #expect(
            s.server.entity("user_prefs", "me")?["today_manual_order"]
                == .array([.string("errand"), .string(root.rawValue)]))

        #expect(try await s.h.outbox() == waiting)
        let sent = Set(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).map(\.entityId))
        #expect(sent == ["errand", "me"])
        #expect(s.server.task("varnish") == nil && s.server.task("moved-on") == nil)
        #expect(s.server.entity("reminder", "varnish-reminder") == nil)
        try await expectOriginalsKept(s)
    }

    @Test(
        "With the project back under the same owner the copies can be reviewed, and nothing sends them",
        arguments: Loss.all, StoreKind.allCases)
    func reviewAfterReturn(loss: Loss, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        _ = try await interruptedMove(arrived: loss.arrived, s)
        let uploads = s.wire.uploads.count
        try await apply(loss.change, s)
        let waiting = try await s.h.outbox()

        restoreLoft(role: "editor", s)
        await s.repository.refresh()
        let offer = try #require(s.unlocking.recovery.currentGroup)
        #expect(offer.group.isShared)
        #expect(try await s.h.outbox().map(Queued.init) == waiting.map(Queued.init))
        #expect(s.wire.uploads.count == uploads)

        #expect(try await s.unlocking.discardBlockedGroup(offer.id))
        #expect(try await s.h.outbox().isEmpty)
        try await expectPrivateTitleArrivesSealed(s)
        #expect(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(copies(s).count == (loss.arrived ? 2 : 0))
        try await expectOriginalsKept(s)
    }

    @Test("Losing only the right to edit keeps the usual review", arguments: [true, false], StoreKind.allCases)
    func readOnlyTarget(arrived: Bool, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        _ = try await interruptedMove(arrived: arrived, s)
        let uploads = s.wire.uploads.count
        restoreLoft(role: "viewer", s)
        await s.repository.refresh()
        #expect(s.wire.uploads.count == uploads)
        #expect(try await notice(s) == nil)
        let offer = try #require(s.unlocking.recovery.currentGroup)
        #expect(try await s.unlocking.discardBlockedGroup(offer.id))
        #expect(try await s.h.outbox().isEmpty)
        try await expectPrivateTitleArrivesSealed(s)
        try await expectOriginalsKept(s)
    }
}
#endif
