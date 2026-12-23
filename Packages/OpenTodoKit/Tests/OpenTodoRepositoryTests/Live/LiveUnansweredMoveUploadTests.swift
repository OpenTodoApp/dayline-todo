#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: an upload that follows a move's copies got no answer, and when Dayline starts again
/// the project it was for has another owner. The server may have the changes, so they are not
/// dropped. The user approved them for the old owner, so they are not sent again either. Through
/// the app's own encrypted session, like the rest of the suite.
extension LiveEncryptedProjectMoveTests {
    /// The upload whose answer is lost. It carries `deleted_at` of both tasks of the tree.
    enum LaterUpload: CaseIterable {
        /// The move deletes the originals.
        case deletion
        /// Undo brings the originals back.
        case undoRestoration
        /// Undo deletes the copies.
        case undoDeletion

        /// The shared project the changed tasks are in.
        var project: String { self == .undoDeletion ? "loft" : "renovation" }
    }

    struct LostUpload: Sendable, CustomTestStringConvertible {
        var upload: LaterUpload
        /// The server has the changes. Otherwise the connection was lost before they arrived.
        var arrived: Bool

        static let all = LaterUpload.allCases.flatMap { upload in
            [true, false].map { LostUpload(upload: upload, arrived: $0) }
        }

        var testDescription: String { "\(upload), " + (arrived ? "answer lost" : "connection lost") }
    }

    // MARK: - Setup

    /// Moves `theirs` to the loft and goes on until `lost` was sent without an answer.
    /// - Returns: the changes it carried. Nothing else waits.
    private func interrupt(_ lost: LostUpload, _ s: Setup) async throws -> [PendingOp] {
        let fault: Wire.Fault = lost.arrived ? .answerLost : .connectionLost
        let command = try await move(s)
        try await s.repository.perform(command)
        let copied = copies(s)
        switch lost.upload {
        case .deletion:
            s.wire.fail(fault)
            await s.repository.refresh()
        case .undoRestoration:
            await s.repository.refresh()
            s.wire.fail(fault)
            await #expect(throws: SharedDisclosureError.incompleteMove) { try await s.repository.undo(command.id) }
        case .undoDeletion:
            await s.repository.refresh()
            try await s.repository.undo(command.id)
            s.wire.fail(fault)
            await s.repository.refresh()
        }
        s.wire.fail(nil)

        // Exactly that upload was sent, and it is still queued.
        let waiting = try await s.h.outbox()
        let tasks = lost.upload == .undoDeletion ? copied : ["theirs", "primer"]
        try #require(waiting.count == 2 && Set(waiting.map(\.entity.id)) == tasks)
        let restores = lost.upload == .undoRestoration
        try #require(waiting.allSatisfy { $0.field == "deleted_at" && (jsonValue($0.value) == .null) == restores })
        try #require(Set(s.wire.uploads.last?.ops.map(\.id) ?? []) == Set(waiting.map(\.id.rawValue)))
        for op in waiting {
            let stored = s.server.register("task", op.entity.id, "deleted_at")
            try #require((stored?.opID == op.id.rawValue) == lost.arrived)
        }
        return waiting
    }

    /// `project` belongs to another member from now on. The user may still edit both projects.
    private func changeOwner(of project: String, _ s: Setup) {
        s.server.update { state in
            state.memberships = ["loft", "renovation"].map {
                Self.membership($0, owner: $0 == project ? "u-sam" : "u-alex")
            }
        }
    }

    private func stoppedMove(_ s: Setup) async throws -> StoppedMoveNotice? {
        try await s.h.store.read { tx in try StoppedMoves.notice(tx) }
    }

    /// `ops` without the count of attempts, which may rise until the app knows the new owner.
    private func withoutAttempts(_ ops: [PendingOp]) -> [PendingOp] {
        ops.map { op in
            var op = op
            op.attempts = 0
            return op
        }
    }

    // MARK: - Tests

    @Test(
        "An uncertain deletion that would hide a later edit needs review after reopening",
        arguments: LostUpload.all.filter { $0.upload != .undoRestoration }, StoreKind.allCases)
    func editedAfterLoss(lost: LostUpload, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let interrupted = try await interrupt(lost, s)
        let uploads = s.wire.uploads.count
        let changed = try #require(interrupted.first?.entity.id)
        let id = TaskID(changed)
        let ts = Int64(s.h.clock.now.timeIntervalSince1970 * 1_000) + 1_000_000
        s.server.write(id, "title", .string("New title"), ts: ts)
        let reopened = try await open(s.h, s.wire)
        await reopened.repository.refresh()
        #expect(try await stoppedMove(reopened) != nil)
        #expect(s.wire.uploads.count == uploads)
        let offer = try #require(reopened.unlocking.recovery.currentGroup)
        #expect(offer.group.isShared)
        #expect(try await reopened.unlocking.discardBlockedGroup(offer.id))
        #expect(try await s.h.outbox().isEmpty)
        try await expectPrivateTitleArrivesSealed(reopened)
        #expect(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(s.server.task(id)?["title"] == .string("New title"))
    }

    @Test(
        "A transfer of the kept project blocks an unanswered deletion even after a clock correction",
        arguments: LostUpload.all.filter { $0.upload != .undoRestoration }, StoreKind.allCases)
    func keptProjectTransferred(lost: LostUpload, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let interrupted = try await interrupt(lost, s)
        let uploads = s.wire.uploads.count
        let onServer = interrupted.map { s.server.task(TaskID($0.entity.id))?["deleted_at"] }
        changeOwner(of: lost.upload == .deletion ? "loft" : "renovation", s)

        // The pull sees the transfer before the clock catches up to the original approval.
        s.h.clock.advance(by: -5)
        let reopened = try await open(s.h, s.wire)
        await reopened.repository.refresh()
        #expect(try await stoppedMove(reopened) != nil)
        #expect(s.wire.uploads.count == uploads)
        #expect(reopened.unlocking.recovery.currentGroup == nil)

        // A fresh observation can now support a local discard, never another send.
        s.h.clock.advance(by: 5)
        await reopened.repository.refresh()
        let offer = try #require(reopened.unlocking.recovery.currentGroup)
        #expect(offer.group.isShared)
        #expect(try await reopened.unlocking.discardBlockedGroup(offer.id))
        #expect(try await s.h.outbox().isEmpty)
        try await expectPrivateTitleArrivesSealed(reopened)
        #expect(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(interrupted.map { s.server.task(TaskID($0.entity.id))?["deleted_at"] } == onServer)
    }

    @Test(
        "A deletion or restore without an answer never goes to a new owner and holds nothing else back",
        arguments: LostUpload.all, StoreKind.allCases)
    func newOwnerAfterLostUpload(lost: LostUpload, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        let interrupted = try await interrupt(lost, s)
        let uploads = s.wire.uploads.count
        let onServer = interrupted.map { s.server.task(TaskID($0.entity.id))?["deleted_at"] }
        #expect(try await stoppedMove(s) == nil)

        // Dayline starts again. Its first pull shows the new owner, and the user is told.
        let project = lost.upload.project
        changeOwner(of: project, s)
        let reopened = try await open(s.h, s.wire)
        await reopened.repository.refresh()
        let owner = try await s.h.store.read { tx in
            try TeamDirectory.read(tx).first { $0.projectID.rawValue == project }?.ownerID
        }
        #expect(owner == "u-sam")
        let told = try await stoppedMove(reopened)
        #expect(told != nil)

        // Unrelated private edits still go out, sealed. The interrupted changes never do.
        try await expectPrivateTitleArrivesSealed(reopened)
        await reopened.repository.refresh()
        #expect(s.wire.uploads.dropFirst(uploads).flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(interrupted.map { s.server.task(TaskID($0.entity.id))?["deleted_at"] } == onServer)

        // They wait unchanged, with the old owner's approval revoked, and the user is told only once.
        let waiting = try await s.h.outbox().filter { $0.entity != .task("errand") }
        #expect(withoutAttempts(waiting) == withoutAttempts(interrupted))
        let account = reopened.unlocking.intentAccount
        let approvals = try await s.h.store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
        #expect(Set(approvals.map(\.opID)) == Set(interrupted.map(\.id.rawValue)))
        #expect(approvals.allSatisfy { $0.revokedAt != nil && $0.projectID == project && $0.ownerID == "u-alex" })
        #expect(try await stoppedMove(reopened) == told)
    }
}
#endif
