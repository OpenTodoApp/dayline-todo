#if canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization
import Testing

@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a move between two shared projects through the app's own encrypted session.
///
/// ``LiveSharedProjectMoveTests`` syncs over an ordinary transport. The encrypted one sends a
/// shared change only after it pulled the current memberships in the same run, and sends a
/// request whole or not at all. So a target that changed is found after the copies were queued
/// but before they left the device, and copies that can never be sent would hold back every
/// later change. Only the server's answers are synthetic here.
@Suite("LiveRepository: moving a task between shared projects in an encrypted session", .serialized)
struct LiveEncryptedProjectMoveTests {
    private static let me: UserID = "u-me"
    private static let owner = AccountID(rawValue: "home")
    private static let originals: Set<String> = ["theirs", "primer"]
    private static let privateTitle = "Book the dentist"
    private static let newPrivateTitle = "Book the dentist for Friday"

    static func membership(_ project: String, owner: String, role: String = "editor") -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string(role), "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string(owner), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
            ]),
        ])
    }

    /// What happens to the loft, the project the task is moved to.
    enum TargetChange: CaseIterable {
        case gone
        case newOwner

        /// The loft's owner in the answers from then on.
        var owner: UserID? { self == .gone ? nil : "u-sam" }

        var memberships: [JSONValue] {
            let kept = [LiveEncryptedProjectMoveTests.membership("renovation", owner: "u-alex")]
            guard let owner else { return kept }
            return kept + [LiveEncryptedProjectMoveTests.membership("loft", owner: owner.rawValue)]
        }
    }

    // MARK: - Setup

    private struct Approving: SharedDisclosureConfirming {
        func confirm(_ request: SharedDisclosureRequest) async -> Bool { true }
    }

    /// ``FakeServer`` with what it doesn't know of an encrypted account: the profile and the key
    /// record. Records every request that carries changes, and lets a test change or break
    /// something at an exact point of the move.
    final class Wire: HTTPTransport {
        /// One request with changes, whether or not it arrived.
        struct Upload: Sendable {
            var ops: [SyncOp]
            /// The tasks whose deletion was already queued then.
            var queuedDeletions: Set<String>
        }

        enum Fault: Sendable {
            /// The request never arrives. The app can't tell that from a lost answer.
            case connectionLost
            /// The server applies the request, and the answer is lost.
            case answerLost
        }

        private struct State {
            var uploads: [Upload] = []
            var fault: Fault?
            var blockDeletionProfile = false
            var refusedProfiles = 0
            var beforeUpload: (@Sendable (FakeServer) -> Void)?
            var withUpload: (@Sendable (FakeServer) -> Void)?
        }

        private struct Body: Decodable {
            var ops: [SyncOp]
        }

        // Invented, and the same as in the other tests of the encrypted session.
        private static let profile =
            #"{"user":{"id":"u-me","name":"Robin"},"encryption":{"enabled":true,"keyVersion":2}}"#
        private static let keyRecord = """
            {"keys":{"version":2,"kdf":1,"iterations":600000,"salt":"EBESExQVFhcYGRobHB0eHw",
            "wrappedByPassphrase":"jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
            "wrappedByRecovery":"LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw"}}
            """

        private let server: FakeServer
        private let store: any LocalStore
        private let state = Mutex(State())

        init(server: FakeServer, store: any LocalStore) {
            self.server = server
            self.store = store
        }

        var uploads: [Upload] { state.withLock { $0.uploads } }

        func blockDeletionProfile(_ block: Bool) { state.withLock { $0.blockDeletionProfile = block } }
        var refusedProfiles: Int { state.withLock { $0.refusedProfiles } }

        /// Every upload ends with `fault` from now on.
        func fail(_ fault: Fault?) { state.withLock { $0.fault = fault } }

        /// Runs `event` once: with the first request that finds changes in the outbox. That is
        /// the check of the account before the memberships are pulled, so nothing was sent yet.
        func beforeUpload(_ event: @escaping @Sendable (FakeServer) -> Void) {
            state.withLock { $0.beforeUpload = event }
        }

        /// Runs `event` once: when the server gets the first upload. It still applies it, and
        /// its answer already shows what `event` did.
        func withUpload(_ event: @escaping @Sendable (FakeServer) -> Void) {
            state.withLock { $0.withUpload = event }
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let queued = try await store.pendingOps(.all, limit: nil)
            if !queued.isEmpty {
                let event = state.withLock { state in
                    defer { state.beforeUpload = nil }
                    return state.beforeUpload
                }
                event?(server)
            }
            switch request.url.path {
            case "/api/v1/me":
                if queued.contains(where: { $0.field == "deleted_at" && $0.attempts > 0 }),
                    state.withLock({ state in
                        guard state.blockDeletionProfile else { return false }
                        state.refusedProfiles += 1
                        return true
                    })
                {
                    throw URLError(.notConnectedToInternet)
                }
                return try answer(request, Self.profile)
            case "/api/v1/encryption/keys": return try answer(request, Self.keyRecord)
            case "/api/v1/sync": return try await sync(request, queued: queued)
            default: return try await server.send(request)
            }
        }

        private func sync(_ request: HTTPRequest, queued: [PendingOp]) async throws -> HTTPResponse {
            let ops = try JSONDecoder().decode(Body.self, from: request.body ?? Data()).ops
            guard !ops.isEmpty else { return try await server.send(request) }
            let deletions = queued.filter { $0.field == "deleted_at" && jsonValue($0.value) != .null }
            let upload = Upload(ops: ops, queuedDeletions: Set(deletions.map(\.entity.id)))
            let (event, fault) = state.withLock { state in
                defer { state.withUpload = nil }
                state.uploads.append(upload)
                return (state.withUpload, state.fault)
            }
            event?(server)
            switch fault {
            case nil: return try await server.send(request)
            case .connectionLost: throw URLError(.networkConnectionLost)
            case .answerLost:
                _ = try await server.send(request)
                throw URLError(.timedOut)
            }
        }

        private func answer(_ request: HTTPRequest, _ body: String) throws -> HTTPResponse {
            guard server.state.withLock({ $0.network == .up }) else { throw URLError(.notConnectedToInternet) }
            return HTTPResponse(
                statusCode: 200, headers: ["content-type": "application/json"], body: Data(body.utf8),
                url: request.url)
        }
    }

    struct Setup {
        let h: Harness
        let wire: Wire
        let repository: LiveRepository
        /// Offers the review of changes the session can't send.
        let unlocking: EncryptedAccountTransport
        /// The account's content, with the key the session unlocked.
        let content: EncryptedContent

        var server: FakeServer { h.server }
    }

    static func title(of id: TaskID) -> SyncOp {
        SyncOp(
            id: "op", entity: "task", entityId: id.rawValue, field: "title", value: .null, ts: 1,
            device: "other-device")
    }

    /// An unlocked encrypted account, pulled once. The shared project renovation holds `theirs`
    /// with the subtask `primer`, the shared project loft is empty, and `errand` is a private
    /// task in the Inbox with a sealed title.
    func setUp(_ kind: StoreKind) async throws -> Setup {
        let h = try await Harness(kind, userID: Self.me)
        // The session measures how old the memberships are with the device's clock.
        h.clock.advance(by: Date().timeIntervalSince(h.clock.now) - 1)
        let now = h.clock.now
        h.server.update {
            $0.healthVersion = "1.25.1"
            $0.serverTime = Int64(now.timeIntervalSince1970 * 1_000)
            $0.memberships = ["loft", "renovation"].map { Self.membership($0, owner: "u-alex") }
        }

        let s = try await open(h, Wire(server: h.server, store: h.store))
        for (index, project) in ["loft", "renovation"].enumerated() {
            h.server.write("project", project, "name", .string(project.capitalized), ts: 1)
            h.server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        let created = Fixtures.referenceDate
        h.server.seed(TaskItem(id: "theirs", title: "Paint", projectID: "renovation", createdAt: created))
        h.server.seed(
            TaskItem(id: "primer", title: "Primer", projectID: "renovation", parentID: "theirs", createdAt: created))
        let sealed = try s.content.seal(Self.privateTitle, for: Self.title(of: "errand"), format: .v1)
        h.server.seed(TaskItem(id: "errand", title: sealed, createdAt: created))
        await s.repository.refresh()
        try #require(try await h.task("primer")?.parentID == "theirs")
        try #require(try await h.task("errand")?.title == Self.privateTitle)
        return s
    }

    /// Opens the account on the store of `h` and unlocks it. A session can't use the key of an
    /// earlier one, so a second call is a relaunch: only the store, `wire` and the server stay.
    func open(_ h: Harness, _ wire: Wire) async throws -> Setup {
        let now = h.clock.now
        let address = try ServerAddress(parsing: "opentodo.example.com")
        let client = OpenTodoClient(
            server: try #require(ServerConfiguration(baseURL: address.url)), transport: wire,
            auth: OpenTodoTokenAuth(token: "ot_test_token_not_real"),
            environment: ClientEnvironment(now: { now }, jitter: { 0.5 }, sleep: { _ in }))
        let account = StoredAccount(
            id: Self.owner,
            account: SignedInAccount(
                server: address, connectionMode: .tunnelOnly, userID: Self.me.rawValue, encryptionEnabled: true),
            signedInAt: now)
        let credentials = InMemoryCredentialStore()
        var made: EncryptedSessionTransport?
        let repository = try LiveRepository.accountBound(
            store: h.store, accountID: Self.owner.rawValue, client: client, userID: Self.me,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), clock: h.clock.clock,
            confirmDisclosure: Approving()
        ) { database in
            let session = try EncryptedSessionTransport(
                account: account, client: client, credentials: credentials, database: database)
            made = session
            return session
        }
        let unlocking = try #require(made?.unlocking)
        try await unlocking.unlock(.recovery("QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"))
        let content = try EncryptedContent(key: Self.contentKey(in: credentials))
        return Setup(h: h, wire: wire, repository: repository, unlocking: unlocking, content: content)
    }

    /// The key the unlocked session stored, to seal and open like another device of the account.
    private static func contentKey(in credentials: InMemoryCredentialStore) throws -> SymmetricKey {
        struct Saved: Decodable {
            var key: Data
        }
        let item = try #require(try credentials.credential(.contentKey, for: owner))
        let data = try #require(Data(base64Encoded: item.value))
        return SymmetricKey(data: try JSONDecoder().decode(Saved.self, from: data).key)
    }

    func move(_ s: Setup) async throws -> Command {
        let task = try #require(try await s.h.task("theirs"))
        return try #require(Command.move(task, toProject: "loft"))
    }

    /// Moves `theirs`, which has to fail, and returns why.
    func failedMove(_ s: Setup) async throws -> SharedDisclosureError? {
        let command = try await move(s)
        return await #expect(throws: SharedDisclosureError.self) { try await s.repository.perform(command) }
    }

    /// The tasks in the loft on the server.
    func copies(_ s: Setup) -> Set<String> {
        s.server.taskIDs.filter { s.server.task(TaskID($0))?["project_id"] == .string("loft") }
    }

    // MARK: - Expectations

    /// Both originals are as before, here and on the server, and no change of one was ever sent
    /// or waits to be.
    func expectOriginalsKept(_ s: Setup) async throws {
        for (id, title) in [("theirs", "Paint"), ("primer", "Primer")] as [(TaskID, String)] {
            let here = try #require(try await s.h.task(id))
            #expect(here.title == title && !here.isDeleted && here.projectID == "renovation")
            let there = try #require(s.server.task(id))
            #expect(there["title"] == .string(title) && there["project_id"] == .string("renovation"))
            #expect((there["deleted_at"] ?? .null) == .null)
        }
        #expect(!s.wire.uploads.flatMap(\.ops).contains { Self.originals.contains($0.entityId) })
        #expect(try await !s.h.outbox().contains { Self.originals.contains($0.entity.id) })
    }

    /// Copies that are still queued or reached the server were announced: only
    /// ``SharedDisclosureError/incompleteMove`` says that the task may be in both projects.
    private func expectAnnounced(_ failure: SharedDisclosureError?, _ s: Setup) async throws {
        guard failure != .incompleteMove else { return }
        #expect(copies(s).isEmpty)
        #expect(try await s.h.outbox().isEmpty)
    }

    /// The pull applied `change`: a project that is gone is purged here.
    func expectApplied(_ change: TargetChange, _ s: Setup) async throws {
        let (listed, owner, isStored) = try await s.h.store.read { tx in
            let loft = try TeamDirectory.read(tx).first { $0.projectID == "loft" }
            return (loft != nil, loft?.ownerID, try tx.project("loft") != nil)
        }
        #expect(listed == (change != .gone) && isStored == (change != .gone))
        #expect(owner == change.owner)
    }

    /// Renames the private task and syncs once: the title arrives, sealed with the account's key.
    func expectPrivateTitleArrivesSealed(_ s: Setup) async throws {
        let changes = TaskChanges(title: FieldChange(old: Self.privateTitle, new: Self.newPrivateTitle))
        try await s.repository.perform(.update(id: .generate(), taskID: "errand", changes: changes))
        await s.repository.refresh()
        var stored = ""
        if case let .string(text)? = s.server.task("errand")?["title"] { stored = text }
        #expect(stored.hasPrefix("enc:v1:"))
        #expect((try? s.content.open(stored, for: Self.title(of: "errand"))) == Self.newPrivateTitle)
        #expect(try await !s.h.outbox().contains { $0.entity == .task("errand") })
        // Both titles start with this one.
        #expect(!s.server.syncCalls.contains { $0.rawBody.contains(Self.privateTitle) })
    }

    // MARK: - Tests

    @Test("A failed profile check leaves the deletion guarded on the next pull", arguments: StoreKind.allCases)
    func interruptedBeforeDeletion(kind: StoreKind) async throws {
        let s = try await setUp(kind)
        try await s.repository.perform(try await move(s))
        s.wire.blockDeletionProfile(true)
        await s.repository.refresh()
        #expect(s.wire.refusedProfiles > 0)
        #expect(s.wire.uploads.count == 1)
        let ts = Int64(s.h.clock.now.timeIntervalSince1970 * 1_000) + 10_000
        s.server.write("theirs", "title", .string("New title"), ts: ts)
        s.wire.blockDeletionProfile(false)
        await s.repository.refresh()
        let live = try #require(try await s.h.task("theirs"))
        #expect(!live.isDeleted && live.title == "New title")
        #expect(s.wire.uploads.count == 1)
        #expect(try await s.h.outbox().isEmpty)
        try await expectPrivateTitleArrivesSealed(s)
    }

    @Test("The originals are deleted in an upload of their own, after the copies", arguments: StoreKind.allCases)
    func acceptedCopiesBeforeDeletion(kind: StoreKind) async throws {
        let s = try await setUp(kind)
        try await s.repository.perform(try await move(s))

        // The shared copies went out readable, and no deletion was even queued then.
        let root = try #require(await s.repository.replacement(of: "theirs"))
        let child = try #require(await s.repository.replacement(of: "primer"))
        #expect(s.wire.uploads.count == 1)
        let copied = try #require(s.wire.uploads.first)
        #expect(Set(copied.ops.map(\.entityId)) == [root.rawValue, child.rawValue])
        #expect(copied.queuedDeletions.isEmpty)
        #expect(copies(s) == [root.rawValue, child.rawValue])
        #expect(s.server.task(root)?["title"] == .string("Paint"))
        #expect(s.server.task(child)?["title"] == .string("Primer"))
        #expect(s.server.task(child)?["parent_id"] == .string(root.rawValue))

        // The deletions wait now, and nothing else does.
        let waiting = try await s.h.outbox()
        #expect(Set(waiting.map(\.entity.id)) == Self.originals)
        #expect(waiting.allSatisfy { $0.field == "deleted_at" && jsonValue($0.value) != .null })
        for id in Self.originals {
            #expect((s.server.task(TaskID(id))?["deleted_at"] ?? .null) == .null)
        }

        await s.repository.refresh()
        #expect(s.wire.uploads.count == 2)
        #expect(Set(s.wire.uploads.last?.ops.map(\.id) ?? []) == Set(waiting.map(\.id.rawValue)))
        #expect(try await s.h.outbox().isEmpty)
        for id in Self.originals {
            #expect((s.server.task(TaskID(id))?["deleted_at"] ?? .null) != .null)
        }
        for id in [root, child] {
            #expect((s.server.task(id)?["deleted_at"] ?? .null) == .null)
        }

        // Each upload of shared changes follows a pull of the memberships.
        let calls = s.server.syncCalls
        for (index, call) in calls.enumerated() where !call.ops.isEmpty {
            #expect(index > 0 && calls[index - 1].ops.isEmpty)
        }
    }

    /// The memberships that the copies wait for show the change, so no copy ever leaves the
    /// device. Copies that can never be sent must not hold back the private title.
    @Test(
        "A target that changed before the upload gets nothing, and a later private title still goes out",
        arguments: TargetChange.allCases, StoreKind.allCases)
    func targetChangesBeforeUpload(change: TargetChange, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        s.wire.beforeUpload { $0.update { $0.memberships = change.memberships } }

        let failure = try await failedMove(s)
        #expect(s.wire.uploads.isEmpty)
        try await expectApplied(change, s)
        try await expectOriginalsKept(s)
        try await expectAnnounced(failure, s)

        try await expectPrivateTitleArrivesSealed(s)
        #expect(s.wire.uploads.flatMap(\.ops).allSatisfy { $0.entityId == "errand" })
        #expect(copies(s).isEmpty)
        try await expectOriginalsKept(s)
    }

    /// The copies were accepted, but the same answer shows that the target changed.
    @Test(
        "A target that changes with the accepted copies keeps the originals",
        arguments: TargetChange.allCases, StoreKind.allCases)
    func targetChangesWithAnswer(change: TargetChange, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        s.wire.withUpload { $0.update { $0.memberships = change.memberships } }

        let failure = try await failedMove(s)
        #expect(failure == .incompleteMove)
        #expect(s.wire.uploads.count == 1)
        #expect(copies(s).count == 2)
        try await expectApplied(change, s)
        if change == .gone {
            // This device's own writes are acknowledged but never echoed back as pulled ops.
            for id in copies(s) {
                let task = TaskID(id)
                #expect(try await s.h.task(task) == nil)
                let fields = try await s.h.store.read { try $0.fieldRegisters(of: .task(task)) }
                #expect(fields.isEmpty)
            }
        }
        try await expectOriginalsKept(s)

        try await expectPrivateTitleArrivesSealed(s)
        #expect(copies(s).count == 2)
        try await expectOriginalsKept(s)
    }

    @Test("A connection lost before the upload keeps the originals", arguments: StoreKind.allCases)
    func offlineBeforeUpload(kind: StoreKind) async throws {
        let s = try await setUp(kind)
        s.wire.beforeUpload { $0.update { $0.network = .offline } }

        let failure = try await failedMove(s)
        #expect(s.wire.uploads.isEmpty)
        try await expectOriginalsKept(s)
        try await expectAnnounced(failure, s)

        s.server.update { $0.network = .up }
        try await expectPrivateTitleArrivesSealed(s)
        // The profile check failed before submission. No copy can arrive on a later sync.
        #expect(failure != .incompleteMove)
        #expect(copies(s).isEmpty)
        try await expectOriginalsKept(s)
    }

    /// The app can't know whether the server has the copies. They may be neither dropped
    /// without a word nor created again: the same operations go out once more.
    @Test(
        "Copies whose upload got no answer stay queued and are sent again, never a second time as new ones",
        arguments: [false, true], StoreKind.allCases)
    func interruptedUpload(arrived: Bool, kind: StoreKind) async throws {
        let s = try await setUp(kind)
        s.wire.fail(arrived ? .answerLost : .connectionLost)

        let failure = try await failedMove(s)
        #expect(failure == .incompleteMove)
        let interrupted = Set(try #require(s.wire.uploads.first).ops.map(\.id))
        #expect(try await Set(s.h.outbox().map(\.id.rawValue)) == interrupted)
        #expect(copies(s).count == (arrived ? 2 : 0))
        try await expectOriginalsKept(s)

        s.wire.fail(nil)
        let earlier = s.wire.uploads.count
        try await expectPrivateTitleArrivesSealed(s)
        let sentAgain = Set(s.wire.uploads.dropFirst(earlier).flatMap(\.ops).map(\.id))
        #expect(interrupted.isSubset(of: sentAgain))
        #expect(copies(s).count == 2)
        #expect(try await s.h.outbox().isEmpty)
        try await expectOriginalsKept(s)
    }
}
#endif
