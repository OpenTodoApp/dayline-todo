#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Whether a queued move ever left the device (issue #81). Only then may the server have it, and
/// only one that never left can be taken back. Synthetic data only.
@Suite("Moves that were planned but never sent (issue #81)")
struct UnsentMovesTests {
    /// The device's side of an encrypted session: it says when a request leaves.
    private final class Session: SubmissionCheckingTransport {
        enum Step: Sendable {
            case answered
            /// The checks before the request end the attempt.
            case refusedBefore
            /// The request leaves and no answer comes.
            case lost
            /// The checks passed. Then the user discards the move in another session on the store.
            case discardedMeanwhile
        }

        struct Seen: Sendable, Equatable {
            var isListed: Bool
            var countsAsMoved: Bool
        }

        let server: EncryptedServer
        let store: any LocalStore
        let step: Step
        /// The records as they are when the request leaves.
        let seen = Mutex<[Seen]>([])

        init(server: EncryptedServer, store: any LocalStore, step: Step) {
            self.server = server
            self.store = store
            self.step = step
        }

        var intentAccount: SharedIntentAccount { server.intentAccount }
        var sessionID: UUID { server.sessionID }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse { try await server.exchange(request) }

        func exchange(_ request: SyncRequest, observation: MembershipObservation?, session: UUID) async throws
            -> SyncResponse
        {
            try await exchange(request, observation: observation, session: session, submission: nil)
        }

        func exchange(
            _ request: SyncRequest, observation: MembershipObservation?, session: UUID, submission: SyncSubmission?
        ) async throws -> SyncResponse {
            guard !request.ops.isEmpty else {
                return try await server.exchange(request, observation: observation, session: session)
            }
            if step == .refusedBefore { throw EncryptedExchange.Failure.unresolvedScope }
            if step == .discardedMeanwhile {
                try await store.write { tx in
                    try tx.removePendingOps(tx.pendingOps(.all, limit: nil).filter(UnsentMoves.isMove).map(\.id))
                }
            }
            try await submission?.submit()
            let now = try await UnsentMovesTests.records(store)
            seen.withLock { $0.append(now) }
            if step == .lost { throw URLError(.networkConnectionLost) }
            return try await server.exchange(request, observation: observation, session: session)
        }
    }

    private let server = FakeSyncServer()
    private let device: Device
    private let key = SymmetricKey(size: .bits256)

    init() throws {
        device = try Device(sqlite: "opentodo-apple:device-a")
    }

    /// An encrypted account with a private project and a task of which the log names no project.
    private func setUp() async throws {
        server.update { $0.membershipObjects = [] }
        server.write("project", "home", "name", .string("Home"), ts: 1)
        server.write("task", "open", "created_at", .number(5), ts: 5)
        server.write("task", "open", "title", .string("Plain"), ts: 5)
        try await device.store.write { tx in
            try tx.setSyncMetadata(Data(EncryptedServer.account.user.utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey)
        }
        _ = try await sync(.answered)
        try await device.edit("open", .projectID, JSONCoding.encode("home"))
    }

    /// One run of a new engine, as after a relaunch.
    private func sync(_ step: Session.Step) async throws -> [Session.Seen] {
        let session = Session(
            server: try EncryptedServer(server, device: device, key: key), store: device.store, step: step)
        _ = await device.engine(session, configuration: .tests).sync()
        return session.seen.withLock { $0 }
    }

    private static func records(_ store: any LocalStore) async throws -> Session.Seen {
        try await store.read { tx in
            let moves = try tx.pendingOps(.all, limit: nil).filter(UnsentMoves.isMove)
            let record = try UnsentMoves.read(tx)
            return Session.Seen(
                isListed: moves.contains { $0.attempts > 0 && record.contains($0) },
                countsAsMoved: try UnfiledTasks.read(tx).moved["open"] != nil)
        }
    }

    @Test("A move stays listed however often a run stops before it is sent, also after a restart")
    func stoppedBefore() async throws {
        try await setUp()
        for _ in 0..<3 {
            #expect(try await sync(.refusedBefore).isEmpty)
            #expect(try await Self.records(device.store) == .init(isListed: true, countsAsMoved: false))
        }
        // The task was never moved, so it is still known to be in the Inbox.
        #expect(try await device.store.read { try UnfiledTasks.proven(in: $0) } == ["open"])
        #expect(try await sync(.answered) == [.init(isListed: false, countsAsMoved: true)])
        #expect(server.values("task", "open")["project_id"] == .string("home"))
        #expect(try await device.store.read { try $0.syncMetadata(UnsentMoves.key) } == nil)
    }

    @Test("The records change before the request leaves, and nothing puts a move back on the list")
    func lost() async throws {
        try await setUp()
        #expect(try await sync(.lost) == [.init(isListed: false, countsAsMoved: true)])
        #expect(try await sync(.refusedBefore).isEmpty)
        #expect(try await Self.records(device.store) == .init(isListed: false, countsAsMoved: true))
        #expect(try await device.store.read { try UnfiledTasks.proven(in: $0) }.isEmpty)
    }

    @Test("A move discarded right before the request leaves is not sent, and the other changes are")
    func discardedMeanwhile() async throws {
        try await setUp()
        try await device.edit("open", .title, JSONCoding.encode("Plain, renamed"))
        #expect(try await sync(.discardedMeanwhile) == [.init(isListed: false, countsAsMoved: false)])
        let sent = server.requests.flatMap(\.ops)
        #expect(sent.map(\.field) == ["title"])
        #expect(server.values("task", "open")["project_id"] == nil)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await device.store.read { try UnfiledTasks.proven(in: $0) } == ["open"])
    }

    @Test(
        "A move planned without the list may have been sent",
        arguments: ["before", "in between", "damaged"])
    func unknown(kind: String) async throws {
        try await setUp()
        if kind != "before" {
            #expect(try await sync(.refusedBefore).isEmpty)
            #expect(try await Self.records(device.store).isListed)
        }
        if kind == "damaged" {
            try await device.store.write { try $0.setSyncMetadata(Data("?".utf8), for: UnsentMoves.key) }
        } else {
            // A version without the list plans it, and may send it.
            try await device.store.write { tx in try tx.markOpsSent(tx.pendingOps(.all, limit: nil).map(\.id)) }
            #expect(try await !Self.records(device.store).isListed)
        }
        #expect(try await sync(.refusedBefore).isEmpty)
        #expect(try await Self.records(device.store) == .init(isListed: false, countsAsMoved: true))
    }

    @Test("A transport that doesn't say when a request leaves proves nothing")
    func uncheckedTransport() async throws {
        try await setUp()
        #expect(try await sync(.refusedBefore).isEmpty)
        #expect(try await Self.records(device.store).isListed)
        try await device.store.write { tx in
            let ops = try tx.pendingOps(.all, limit: nil)
            #expect(try UnsentMoves.plan(ops, isSubmitted: false, in: tx).isEmpty)
        }
        #expect(try await !Self.records(device.store).isListed)
    }
}
#endif
