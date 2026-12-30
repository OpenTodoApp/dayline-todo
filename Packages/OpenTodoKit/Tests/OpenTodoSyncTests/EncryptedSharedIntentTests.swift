#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

@Suite("Sharing intent of an encrypted account's outgoing ops (issue #81)")
struct EncryptedSharedIntentTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let account = SharedIntentAccount(accountID: "home", server: server, user: "user-1")
    private let device = "opentodo-apple:test-device"
    /// Edit time; observations and attempts follow it.
    private let edited = Date(timeIntervalSince1970: 1_766_000_000)
    private var observed: Date { edited.addingTimeInterval(10) }
    private var now: Date { edited.addingTimeInterval(20) }

    private struct Member {
        var project: String
        var role: String? = "editor"
        var owner: String? = "owner-1"
    }

    private let team = [Member(project: "s"), Member(project: "s2")]

    // MARK: - Fixtures

    /// A personal project `p` and the shared projects of `members`, all confirmed to the store.
    private func makeStore(_ members: [Member]? = nil) async throws -> InMemoryLocalStore {
        let store = InMemoryLocalStore(deviceID: device)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9))
            for project in ["p", "s", "s2"] {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .project(ProjectID(project)), field: "name", value: JSONCoding.encode(project), ts: 1,
                        device: "d"))
            }
        }
        try await apply(members ?? team, to: store)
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

    private func observation(_ members: [Member]? = nil, at date: Date? = nil, user: String = "user-1")
        -> MembershipObservation
    {
        MembershipObservation(
            user: user,
            memberships: (members ?? team).map {
                SyncResponse.Membership(projectId: $0.project, role: $0.role, ownerId: $0.owner)
            }, observedAt: date ?? observed)
    }

    private func confirm(_ entity: EntityRef, _ field: String, _ value: JSONValue, in store: InMemoryLocalStore)
        async throws
    {
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: entity, field: field, value: JSONCoding.encode(value), ts: 1, device: "d"))
        }
    }

    private struct Change {
        var id: String
        var entity: EntityRef
        var field: String
        var value: JSONValue
    }

    private func change(_ entity: EntityRef, _ field: String, _ value: JSONValue, id: String? = nil) -> Change {
        Change(id: id ?? "\(entity.kind.rawValue).\(entity.id).\(field)", entity: entity, field: field, value: value)
    }

    private func created(_ entity: EntityRef) -> Change {
        change(entity, "created_at", .number(1_766_000_000_000))
    }

    /// Queues `changes` as one command and returns their IDs.
    @discardableResult
    private func enqueue(
        _ changes: [Change], command: String? = "command", at date: Date? = nil, in store: InMemoryLocalStore
    ) async throws -> [OpID] {
        try await store.write { tx in
            try changes.map { change in
                try tx.insertPendingOp(
                    PendingOp(
                        id: OpID(change.id), commandID: command.map { CommandID($0) }, entity: change.entity,
                        field: change.field, value: JSONCoding.encode(change.value), ts: 1_766_000_000_000,
                        device: device, createdAt: date ?? edited)
                ).id
            }
        }
    }

    private func record(
        _ ids: [OpID], in project: String = "s", origin: SharingOrigin = .shared, account: SharedIntentAccount? = nil,
        at date: Date? = nil, defaultReminder: ReminderID? = nil, store: InMemoryLocalStore
    ) async throws {
        let account = account ?? self.account
        let date = date ?? edited
        try await store.write { tx in
            try SharedIntentLedger.record(
                ids, in: project, origin: origin, account: account, at: date, tx: tx, defaultReminder: defaultReminder)
        }
    }

    /// The request the planner would hand to the transport for every queued op: each marked
    /// as sent, as planning does before every attempt.
    private func plan(_ store: InMemoryLocalStore) async throws -> SyncRequest {
        try await store.write { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            try tx.markOpsSent(pending.map(\.id))
            let checkpoint = try tx.syncCheckpoint()
            return SyncRequest(
                device: checkpoint.deviceID, cursor: checkpoint.cursor,
                ops: pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: checkpoint.deviceID) })
        }
    }

    private func authorize(
        _ request: SyncRequest, store: InMemoryLocalStore, observation: MembershipObservation?? = .none,
        accountID: String = "home", now: Date? = nil
    ) async throws -> SharedScopeAuthorization {
        let outbox = EncryptedOutbox(accountID: accountID, server: Self.server, store: store)
        // `.none` observes the default team; `.some(nil)` observes nothing.
        let seen: MembershipObservation? = observation ?? self.observation()
        return try await outbox.authorizeShared(request, user: "user-1", observation: seen, now: now ?? self.now)
    }

    private func intents(_ store: InMemoryLocalStore) async throws -> [SharedIntent] {
        let account = account
        return try await store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
    }

    private func reconcile(
        _ store: InMemoryLocalStore, observation: MembershipObservation?, account: SharedIntentAccount? = nil
    ) async throws -> SharedIntentLedger.Reconciliation {
        let account = account ?? self.account
        return try await store.write { tx in
            try SharedIntentLedger.reconcile(account: account, observation: observation, in: tx)
        }
    }

    private let task: EntityRef = .task("t")
    private func newSharedTask(in project: String = "s", title: String = "For the team") -> [Change] {
        [created(task), change(task, "project_id", .string(project)), change(task, "title", .string(title))]
    }

    // MARK: - Authorized shared content

    @Test("A task written in a shared project goes in plaintext beside sealed personal content")
    func sharedBesidePersonal() async throws {
        let store = try await makeStore()
        let shared = try await enqueue(newSharedTask(), in: store)
        try await record(shared, store: store)
        let mine: EntityRef = .task("mine")
        try await enqueue(
            [created(mine), change(mine, "project_id", .null), change(mine, "title", .string("Secret"))],
            command: "other", in: store)

        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(authorization.isAuthorized)
        #expect(authorization.refusals.isEmpty)

        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        let sent = try exchange.sending(request, scope: authorization.exchangeScope(for:))
        let titles = Dictionary(
            uniqueKeysWithValues: sent.ops.filter { $0.field == "title" }.map { ($0.entityId, $0.value) })
        #expect(titles["t"] == .string("For the team"))
        guard case .string(let sealed) = titles["mine"] else {
            Issue.record("No personal title")
            return
        }
        #expect(sealed.hasPrefix("enc:v1:"))
    }

    @Test("A fully personal request needs no intent and writes no ledger")
    func personalOnly() async throws {
        let store = try await makeStore()
        try await enqueue(
            [created(task), change(task, "project_id", .string("p")), change(task, "title", .string("Mine"))],
            in: store)
        let authorization = try await authorize(try await plan(store), store: store, observation: .some(nil))
        #expect(authorization.isAuthorized)
        #expect(try await store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    // MARK: - Missing evidence

    @Test("The cached directory alone never authorizes plaintext")
    func cachedDirectoryAlone() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        let authorization = try await authorize(request, store: store, observation: .some(nil))
        #expect(!authorization.isAuthorized)
        #expect(authorization.refused == [.membershipsStale])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try exchange.sending(request, scope: authorization.exchangeScope(for:))
        }
    }

    @Test("A shared op without a recorded intent is refused, with the whole request")
    func intentMissing() async throws {
        let store = try await makeStore()
        try await enqueue(newSharedTask(), in: store)
        let mine = EntityRef.task(TaskID(rawValue: "mine"))
        try await enqueue([created(mine), change(mine, "project_id", .null)], command: "other", in: store)
        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(authorization.refused == [.intentMissing])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
    }

    @Test("An unresolved request is refused before any intent is consulted")
    func unresolvedRequest() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let ghost = EntityRef.task(TaskID(rawValue: "ghost"))
        try await enqueue([change(ghost, "title", .string("Unknown"))], command: "other", in: store)
        let authorization = try await authorize(try await plan(store), store: store)
        #expect(authorization.refused == [.scopeUnresolved])
    }

    @Test(
        "Observations that cannot show revocations since the edit are stale",
        arguments: [
            // Observed and attempted, in seconds after the edit.
            ("before the edit", -1.0, 20.0, "user-1"), ("too old", 10.0, 311.0, "user-1"),
            ("from the future", 60.0, 20.0, "user-1"), ("of another user", 10.0, 20.0, "user-2"),
        ])
    func staleObservation(label: String, observedAfter: TimeInterval, attemptedAfter: TimeInterval, user: String)
        async throws
    {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let seen = observation(at: edited.addingTimeInterval(observedAfter), user: user)
        let authorization = try await authorize(
            try await plan(store), store: store, observation: seen, now: edited.addingTimeInterval(attemptedAfter))
        #expect(authorization.refused == [.membershipsStale], "\(label)")
    }

    @Test("An observation within the allowed age is fresh")
    func oldestFreshObservation() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let authorization = try await authorize(
            try await plan(store), store: store, observation: observation(at: edited),
            now: edited.addingTimeInterval(SharedIntentLedger.maximumObservationAge))
        #expect(authorization.isAuthorized)
    }

    @Test("Malformed memberships in the answer are no evidence")
    func malformedObservation() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let seen = MembershipObservation(
            user: "user-1",
            memberships: [
                SyncResponse.Membership(projectId: "s", role: "editor", ownerId: "owner-1"),
                SyncResponse.Membership(projectId: "s", role: "viewer", ownerId: "owner-1"),
            ], observedAt: observed)
        #expect(seen.projects == nil)
        let authorization = try await authorize(try await plan(store), store: store, observation: seen)
        #expect(authorization.refused == [.membershipsStale])
    }

    @Test("An observation the store has not applied is refused")
    func observationDisagrees() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        var authorization = try await authorize(
            request, store: store, observation: observation(team + [Member(project: "s3")]))
        #expect(authorization.refused == [.membershipsDisagree])
        authorization = try await authorize(
            request, store: store,
            observation: observation([Member(project: "s"), Member(project: "s2", role: "admin")]))
        #expect(authorization.refused == [.membershipsDisagree])
    }

    // MARK: - Scope changes across offline retries

    @Test("A personal edit stays blocked after its project becomes shared while it waits")
    func projectSharedWhileQueued() async throws {
        let store = try await makeStore()
        try await confirm(task, "project_id", .string("p"), in: store)
        let ids = try await enqueue([change(task, "title", .string("Private plan"))], at: edited, in: store)
        var request = try await plan(store)
        var authorization = try await authorize(request, store: store, observation: .some(nil))
        #expect(authorization.isAuthorized)
        #expect(authorization.exchangeScope(for: request.ops[0]) == .personal)

        // Offline retry after `p` was shared from the web.
        let shared = team + [Member(project: "p")]
        try await apply(shared, to: store)
        request = try await plan(store)
        authorization = try await authorize(request, store: store, observation: observation(shared))
        #expect(authorization.refused == [.intentMissing])

        // Recording it as written for the team now is refused: it was attempted already.
        let later = edited.addingTimeInterval(30)
        await #expect(throws: SharedIntentLedger.Failure.editTimePassed) {
            try await record(ids, in: "p", at: later, store: store)
        }
        // Only the user's consent can release it.
        let consent = DisclosureConsent(user: "user-1", projectID: "p", source: nil, grantedAt: later)
        try await record(ids, in: "p", origin: .disclosedPersonal(consent), at: later, store: store)
        authorization = try await authorize(
            request, store: store, observation: observation(shared, at: later.addingTimeInterval(1)),
            now: later.addingTimeInterval(2))
        #expect(authorization.isAuthorized)
        #expect(authorization.exchangeScope(for: request.ops[0]) == .shared)
    }

    @Test("Shared intent is not recorded long after the op was queued")
    func editTimeWindow() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), at: edited, in: store)
        await #expect(throws: SharedIntentLedger.Failure.editTimePassed) {
            try await record(ids, at: edited.addingTimeInterval(SharedIntentLedger.editTimeWindow + 1), store: store)
        }
        #expect(try await intents(store).isEmpty)
    }

    @Test("Revoked access between retries blocks, and a new invitation does not revive the intent")
    func revokedBetweenRetries() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        #expect(try await authorize(request, store: store).isAuthorized)

        // The next answer no longer lists `s`: the project now reads as personal here.
        let without = [Member(project: "s2")]
        try await apply(without, to: store)
        var authorization = try await authorize(request, store: store, observation: observation(without))
        #expect(authorization.refused == [.scopeChanged])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
        let reconciled = try await reconcile(store, observation: observation(without))
        #expect(reconciled.revoked == 3)
        #expect(try await intents(store).allSatisfy { $0.revokedAt != nil })

        // Invited again: still refused until the edit is confirmed anew.
        try await apply(team, to: store)
        authorization = try await authorize(
            request, store: store, observation: observation(at: observed.addingTimeInterval(5)))
        #expect(authorization.refused == [.projectRevoked])
    }

    @Test("A queued move to another shared project leaves the intended project ambiguous")
    func movedToAnotherSharedProject() async throws {
        let store = try await makeStore()
        let title = try await enqueue(newSharedTask(), in: store)
        try await record(title, store: store)
        try await enqueue(
            [change(task, "project_id", .string("s2"), id: "move")], command: "move", at: edited, in: store)
        let authorization = try await authorize(try await plan(store), store: store)
        #expect(!authorization.isAuthorized)
        #expect(authorization.refusals["task.t.title"] == .ambiguousProject)
        #expect(authorization.refusals["move"] == .intentMissing)
    }

    @Test("Owner changes and read-only roles refuse; a viewer may still comment")
    func ownerAndRole() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)

        let transferred = [Member(project: "s", owner: "owner-2"), Member(project: "s2")]
        try await apply(transferred, to: store)
        var authorization = try await authorize(request, store: store, observation: observation(transferred))
        #expect(authorization.refused == [.ownerChanged])

        let viewer = [Member(project: "s", role: "viewer"), Member(project: "s2")]
        try await apply(viewer, to: store)
        authorization = try await authorize(request, store: store, observation: observation(viewer))
        #expect(authorization.refused == [.roleInsufficient])

        let commentStore = try await makeStore(viewer)
        try await confirm(task, "project_id", .string("s"), in: commentStore)
        let comment = EntityRef(kind: EntityKind(rawValue: "comment"), id: "c")
        let ids = try await enqueue(
            [created(comment), change(comment, "task_id", .string("t")), change(comment, "body", .string("Thanks"))],
            in: commentStore)
        try await record(ids, store: commentStore)
        authorization = try await authorize(
            try await plan(commentStore), store: commentStore, observation: observation(viewer))
        #expect(authorization.isAuthorized)
    }

    @Test("A downgrade to a read-only role revokes the queued edit, and a later regrant does not revive it")
    func downgradeThenRegrant() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        #expect(try await authorize(request, store: store).isAuthorized)

        let viewer = [Member(project: "s", role: "viewer"), Member(project: "s2")]
        try await apply(viewer, to: store)
        let reconciled = try await reconcile(store, observation: observation(viewer))
        #expect(reconciled == SharedIntentLedger.Reconciliation(dropped: 0, revoked: 3, reset: false))
        #expect(try await intents(store).allSatisfy { $0.revokedAt == JSONCoding.milliseconds(observed) })
        // Reconciling again changes nothing: the revocation keeps its time.
        let again = observation(viewer, at: observed.addingTimeInterval(1))
        #expect(try await reconcile(store, observation: again).revoked == 0)

        // Editor again: still refused until the edit is confirmed anew.
        try await apply(team, to: store)
        let later = observed.addingTimeInterval(5)
        #expect(try await reconcile(store, observation: observation(at: later)).revoked == 0)
        let authorization = try await authorize(request, store: store, observation: observation(at: later))
        #expect(authorization.refused == [.projectRevoked])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
    }

    @Test("Roles that may still write revoke nothing; a viewer keeps comments but loses task edits")
    func permittedWritesKept() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        for role in ["owner", "admin", "editor"] {
            let members = [Member(project: "s", role: role), Member(project: "s2")]
            try await apply(members, to: store)
            #expect(try await reconcile(store, observation: observation(members)).revoked == 0, "\(role)")
            #expect(try await intents(store).allSatisfy { $0.revokedAt == nil }, "\(role)")
        }
        try await apply(team, to: store)
        #expect(try await authorize(try await plan(store), store: store).isAuthorized)

        // A comment and an edit of a task already in `s`, queued as two commands.
        let mixed = try await makeStore()
        try await confirm(task, "project_id", .string("s"), in: mixed)
        let edit = try await enqueue([change(task, "title", .string("Renamed"))], command: "edit", in: mixed)
        try await record(edit, store: mixed)
        let comment = EntityRef(kind: EntityKind(rawValue: "comment"), id: "c")
        let comments = try await enqueue(
            [created(comment), change(comment, "task_id", .string("t")), change(comment, "body", .string("Thanks"))],
            command: "comment", in: mixed)
        try await record(comments, store: mixed)

        let viewer = [Member(project: "s", role: "viewer"), Member(project: "s2")]
        try await apply(viewer, to: mixed)
        #expect(try await reconcile(mixed, observation: observation(viewer)).revoked == 1)
        let revoked = try await intents(mixed).filter { $0.revokedAt != nil }.map(\.opID)
        #expect(revoked == ["task.t.title"])

        try await apply(team, to: mixed)
        let authorization = try await authorize(
            try await plan(mixed), store: mixed, observation: observation(at: observed.addingTimeInterval(5)))
        #expect(authorization.refusals == ["task.t.title": .projectRevoked])
    }

    @Test(
        "Observations that show no definite downgrade revoke nothing",
        arguments: ["malformed", "another user", "before the edit", "no role", "unknown role"])
    func downgradeNotProven(label: String) async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let viewer = [Member(project: "s", role: "viewer"), Member(project: "s2")]
        let seen: MembershipObservation
        switch label {
        case "malformed":
            seen = MembershipObservation(
                user: "user-1",
                memberships: [
                    SyncResponse.Membership(projectId: "s", role: "viewer", ownerId: "owner-1"),
                    SyncResponse.Membership(projectId: "s", role: "viewer", ownerId: "owner-1"),
                ], observedAt: observed)
        case "another user": seen = observation(viewer, user: "user-2")
        case "before the edit": seen = observation(viewer, at: edited.addingTimeInterval(-1))
        case "no role": seen = observation([Member(project: "s", role: nil), Member(project: "s2")])
        default: seen = observation([Member(project: "s", role: "guest"), Member(project: "s2")])
        }
        #expect(try await reconcile(store, observation: seen).revoked == 0, "\(label)")
        #expect(try await intents(store).allSatisfy { $0.revokedAt == nil }, "\(label)")
        let request = try await plan(store)
        // Still never authorized by such an observation.
        #expect(!(try await authorize(request, store: store, observation: seen).isAuthorized), "\(label)")
        // A later valid observation with write access still authorizes the untouched intent.
        #expect(try await authorize(request, store: store).isAuthorized, "\(label)")
    }

    // MARK: - Personal content

    @Test("A copy of personal content into a shared project needs consent for that project")
    func copyFromPersonal() async throws {
        let store = try await makeStore()
        let original = EntityRef.task(TaskID(rawValue: "original"))
        try await confirm(original, "project_id", .string("p"), in: store)
        let copy = EntityRef.task(TaskID(rawValue: "copy"))
        let ids = try await enqueue(
            [
                created(copy), change(copy, "project_id", .string("s")),
                change(copy, "title", .string("Private plan")),
                change(original, "deleted_at", .number(1_766_000_000_000)),
            ], in: store)
        let copied = Array(ids.prefix(3))

        await #expect(throws: SharedIntentLedger.Failure.personalSource) {
            try await record(copied, store: store)
        }
        let source = ScopeEntity(kind: "task", id: "original")
        let elsewhere = DisclosureConsent(user: "user-1", projectID: "s2", source: source, grantedAt: edited)
        await #expect(throws: SharedIntentLedger.Failure.consentInvalid) {
            try await record(copied, origin: .disclosedPersonal(elsewhere), store: store)
        }
        let someoneElse = DisclosureConsent(user: "user-2", projectID: "s", source: source, grantedAt: edited)
        await #expect(throws: SharedIntentLedger.Failure.consentInvalid) {
            try await record(copied, origin: .disclosedPersonal(someoneElse), store: store)
        }
        let afterwards = DisclosureConsent(
            user: "user-1", projectID: "s", source: source, grantedAt: edited.addingTimeInterval(1))
        await #expect(throws: SharedIntentLedger.Failure.consentInvalid) {
            try await record(copied, origin: .disclosedPersonal(afterwards), store: store)
        }
        #expect(try await intents(store).isEmpty)

        let consent = DisclosureConsent(user: "user-1", projectID: "s", source: source, grantedAt: edited)
        try await record(copied, origin: .disclosedPersonal(consent), store: store)
        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(authorization.isAuthorized)
        let scopes = Dictionary(
            uniqueKeysWithValues: request.ops.map { ($0.id, authorization.exchangeScope(for: $0)) })
        #expect(scopes["task.copy.title"] == .shared)
        #expect(scopes["task.original.deleted_at"] == .personal)
    }

    @Test("A subtask created under a shared parent is authorized; one under a personal parent is not recorded")
    func subtask() async throws {
        let store = try await makeStore()
        try await confirm(task, "project_id", .string("s"), in: store)
        let mine = EntityRef.task("mine")
        try await confirm(mine, "project_id", .string("p"), in: store)
        func child(_ id: TaskID, under parent: String) -> [Change] {
            let child = EntityRef.task(id)
            return [
                created(child), change(child, "project_id", .string("s")), change(child, "parent_id", .string(parent)),
                change(child, "title", .string("Sand")),
            ]
        }
        let stray = try await enqueue(child("stray", under: "mine"), command: "stray", in: store)
        await #expect(throws: SharedIntentLedger.Failure.self) { try await record(stray, store: store) }
        #expect(try await intents(store).isEmpty)
        try await store.write { tx in try tx.removePendingOps(stray) }

        let ids = try await enqueue(child("sub", under: "t"), in: store)
        try await record(ids, store: store)
        let authorization = try await authorize(try await plan(store), store: store)
        #expect(authorization.isAuthorized)
    }

    /// Reminders belong to the account, also those of shared tasks. Until the resolver places
    /// them, the whole edit stays refused.
    @Test("A shared date moves the user's own reminder without an approval for it, and nothing else personal")
    func reminderBesideSharedDate() async throws {
        let store = try await makeStore()
        try await confirm(task, "project_id", .string("s"), in: store)
        let reminder = EntityRef.reminder("r")
        try await confirm(reminder, "task_id", .string("t"), in: store)
        let date = change(task, "due", .object(["date": .string("2026-03-13")]))
        let ids = try await enqueue([date, change(reminder, "fire_at", .number(1_773_400_000_000))], in: store)
        let shared = [ids[0]]
        if EncryptedScopeResolver.supportsEntity("reminder") {
            try await record(shared, store: store)
            #expect(try await intents(store).map(\.opID) == shared.map(\.rawValue))
            #expect(try await authorize(try await plan(store), store: store).isAuthorized)
        } else {
            await #expect(throws: SharedIntentLedger.Failure.personalSource) {
                try await record(shared, store: store)
            }
        }

        let mine = EntityRef.task("mine")
        try await confirm(mine, "project_id", .string("p"), in: store)
        let mixed = try await enqueue(
            [change(task, "title", .string("Paint")), change(mine, "title", .string("Secret"))], command: "mixed",
            in: store)
        await #expect(throws: SharedIntentLedger.Failure.personalSource) {
            try await record([mixed[0]], store: store)
        }
    }

    // MARK: - The default reminder beside a shared date

    private let usual: ReminderID = "usual"
    private var dueDate: Change { change(task, "due", .object(["date": .string("2026-03-13")])) }

    /// The shared tasks `t` and `u` and the private task `mine`, all confirmed.
    private func makeTasks() async throws -> InMemoryLocalStore {
        let store = try await makeStore()
        for (id, project) in ["t": "s", "u": "s", "mine": "p"] {
            try await confirm(.task(TaskID(id)), "project_id", .string(project), in: store)
        }
        return store
    }

    /// Every op that creates a reminder with a first due date, `task_id` first.
    private func reminderOps(_ id: ReminderID, of link: JSONValue = .string("t")) -> [Change] {
        let reminder = EntityRef.reminder(id)
        return [
            change(reminder, "task_id", link), change(reminder, "kind", .string("relative")),
            change(reminder, "offset_minutes", .number(-15)), change(reminder, "fire_at", .number(1_773_400_000_000)),
            change(reminder, "delivered_at", .null), change(reminder, "dismissed_at", .null), created(reminder),
            change(reminder, "deleted_at", .null),
        ]
    }

    /// The ops that move a stored reminder between a timed and an all-day default: none names its task.
    private var movedReminder: [Change] {
        reminderOps(usual).filter { !["task_id", "kind", "created_at", "deleted_at"].contains($0.field) }
    }

    /// Stores the default reminder as one of `owner`, as the server confirmed it.
    private func storeReminder(of owner: String, in store: InMemoryLocalStore) async throws {
        try await confirm(.reminder(usual), "task_id", .string(owner), in: store)
        try await store.write { tx in
            try tx.upsertReminder(Reminder(id: usual, taskID: TaskID(owner), kind: .relative, offsetMinutes: 0))
        }
    }

    /// The first of `ids` is refused for the ops beside it, and then nothing of the command may be sent.
    private func expectNoApproval(
        _ ids: [OpID], defaultReminder: ReminderID?, in store: InMemoryLocalStore,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        await #expect(throws: SharedIntentLedger.Failure.personalSource, sourceLocation: sourceLocation) {
            try await record([ids[0]], defaultReminder: defaultReminder, store: store)
        }
        #expect(try await intents(store).isEmpty, sourceLocation: sourceLocation)
        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(request.ops.count == ids.count, sourceLocation: sourceLocation)
        #expect(authorization.refused == [.intentMissing], sourceLocation: sourceLocation)
        #expect(
            request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved },
            sourceLocation: sourceLocation)
    }

    /// The counterpart of every refusal below: without it they could pass for another reason.
    @Test("The default reminder goes along with a shared date, without an approval", arguments: [true, false])
    func defaultReminderStaysPersonal(isNew: Bool) async throws {
        let store = try await makeTasks()
        if !isNew { try await storeReminder(of: "t", in: store) }
        let ids = try await enqueue([dueDate] + (isNew ? reminderOps(usual) : movedReminder), in: store)
        try await record([ids[0]], defaultReminder: usual, store: store)
        #expect(try await intents(store).map(\.opID) == [ids[0].rawValue])

        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(authorization.isAuthorized)
        #expect(request.ops.count == ids.count)
        for op in request.ops {
            let expected: EncryptedExchange.Scope = op.entity == "reminder" ? .personal : .shared
            #expect(authorization.exchangeScope(for: op) == expected, "\(op.entity).\(op.field)")
        }
    }

    @Test(
        "The personal side effects of a shared date cannot target a different task",
        arguments: ["fire_at", "dismissed_at", "delivered_at", "task_id", "kind"])
    func mismatchedDefault(_ field: String) async throws {
        let store = try await makeTasks()
        var changes = [dueDate] + reminderOps(usual)
        if field == "task_id" || field == "kind" {
            changes.append(change(.reminder(usual), field, .string(field == "kind" ? "absolute" : "mine"), id: "extra"))
        } else {
            try await confirm(.reminder("other"), "task_id", .string("mine"), in: store)
            changes.append(change(.reminder("other"), field, .null))
        }
        let ids = try await enqueue(changes, in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    @Test("An op of the default reminder is refused an approval of its own")
    func defaultReminderNeverRecorded() async throws {
        let store = try await makeTasks()
        let ids = try await enqueue([dueDate] + reminderOps(usual), in: store)
        for id in ids.dropFirst() {
            await #expect(throws: SharedIntentLedger.Failure.notShared, "\(id)") {
                try await record([ids[0], id], defaultReminder: usual, store: store)
            }
        }
        #expect(try await intents(store).isEmpty)
    }

    /// `mine`: a reminder of a private task. `t`: another reminder the user set on the shared task.
    @Test(
        "Another reminder in the same command refuses the approval, beside a valid default too",
        arguments: ["mine", "t"], ["task_id", "kind", "offset_minutes", "created_at", "deleted_at"])
    func foreignReminder(owner: String, field: String) async throws {
        let store = try await makeTasks()
        try await confirm(.reminder("r"), "task_id", .string(owner), in: store)
        let foreign = reminderOps("r", of: .string(owner)).filter { $0.field == field }
        try #require(foreign.count == 1)
        let ids = try await enqueue([dueDate] + reminderOps(usual) + foreign, in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    @Test("A reminder is the default only under the ID the caller names", arguments: [nil, "r"] as [String?])
    func unnamedDefaultReminder(named: String?) async throws {
        let store = try await makeTasks()
        let ids = try await enqueue([dueDate] + reminderOps(usual), in: store)
        try await expectNoApproval(ids, defaultReminder: named.map { ReminderID($0) }, in: store)
    }

    @Test(
        "A default reminder with the task_id of another task, or none, refuses the approval",
        arguments: [JSONValue.string("mine"), .string("u"), .null])
    func wrongReminderLink(link: JSONValue) async throws {
        let store = try await makeTasks()
        let ids = try await enqueue([dueDate] + reminderOps(usual, of: link), in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    @Test(
        "A moved default reminder that is stored on another task, or not at all, refuses the approval",
        arguments: ["mine", "u", nil] as [String?])
    func wrongStoredReminder(owner: String?) async throws {
        let store = try await makeTasks()
        if let owner { try await storeReminder(of: owner, in: store) }
        let ids = try await enqueue([dueDate] + movedReminder, in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    @Test(
        "A field no default reminder writes refuses the approval",
        arguments: ["radius_m", "repeat_minutes", "future_alert"])
    func otherReminderField(field: String) async throws {
        let store = try await makeTasks()
        let other = change(.reminder(usual), field, .number(150))
        let ids = try await enqueue([dueDate] + reminderOps(usual) + [other], in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    @Test(
        "A default reminder needs a due date among the approved ops, not just in the command",
        arguments: ["title", "deadline"], [false, true])
    func reminderWithoutApprovedDate(field: String, isDateQueued: Bool) async throws {
        let store = try await makeTasks()
        let edit = change(task, field, .string("2026-03-13"))
        let ids = try await enqueue([edit] + (isDateQueued ? [dueDate] : []) + reminderOps(usual), in: store)
        try await expectNoApproval(ids, defaultReminder: usual, in: store)
    }

    // MARK: - Moves and other projects

    @Test("A project_id move across sharing is never recorded, even with consent")
    func moveAcrossSharing() async throws {
        let store = try await makeStore()
        try await confirm(task, "project_id", .string("p"), in: store)
        let ids = try await enqueue([change(task, "project_id", .string("s"))], in: store)
        await #expect(throws: SharedIntentLedger.Failure.notShared) {
            try await record(ids, store: store)
        }
        let unnamed = DisclosureConsent(user: "user-1", projectID: "s", source: nil, grantedAt: edited)
        await #expect(throws: SharedIntentLedger.Failure.notShared) {
            try await record(ids, origin: .disclosedPersonal(unnamed), store: store)
        }
    }

    @Test("Content that resolves personal or into another project is not recorded")
    func notShared() async throws {
        let store = try await makeStore()
        let personal = try await enqueue(
            [created(task), change(task, "project_id", .string("p"))], in: store)
        await #expect(throws: SharedIntentLedger.Failure.notShared) {
            try await record(personal, store: store)
        }
        let other = EntityRef.task(TaskID(rawValue: "u"))
        let elsewhere = try await enqueue(
            [created(other), change(other, "project_id", .string("s2"))], command: "other", in: store)
        await #expect(throws: SharedIntentLedger.Failure.notShared) {
            try await record(elsewhere, in: "s", store: store)
        }
    }

    // MARK: - Accounts

    @Test("Intents of another account, server or user never authorize")
    func accountChanged() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        let authorization = try await authorize(request, store: store, accountID: "work")
        #expect(authorization.refused == [.accountChanged])

        let elsewhere = SharedIntentAccount(
            accountID: "home", server: URL(string: "https://other.example.test")!, user: "user-1")
        let other = EntityRef.task(TaskID(rawValue: "u"))
        let ids = try await enqueue(
            [created(other), change(other, "project_id", .string("s"))], command: "other", in: store)
        await #expect(throws: SharedIntentLedger.Failure.accountChanged) {
            try await record(ids, account: elsewhere, store: store)
        }
        let stranger = SharedIntentAccount(accountID: "home", server: Self.server, user: "user-2")
        await #expect(throws: SharedIntentLedger.Failure.accountNotProven) {
            try await record(ids, account: stranger, store: store)
        }

        // Reconciling for the account now open drops the other account's intents.
        let reconciled = try await reconcile(store, observation: nil, account: elsewhere)
        #expect(reconciled.dropped == 3)
        #expect(try await store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    @Test("A store bound to another server user refuses the request before any intent")
    func storeUserChanged() async throws {
        let store = try await makeStore()
        try await record(try await enqueue(newSharedTask(), in: store), store: store)
        let request = try await plan(store)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-2".utf8), for: StoreScopeEvidence.accountUserIDKey)
        }
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(request, store: store)
        }
    }

    // MARK: - Duplicate and reused IDs

    @Test("Duplicate op IDs are refused when recording and in the request")
    func duplicateIDs() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        await #expect(throws: SharedIntentLedger.Failure.duplicateOp) {
            try await record([ids[0], ids[0]], store: store)
        }
        try await record(ids, store: store)
        var request = try await plan(store)
        request.ops.append(request.ops[2])
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(request, store: store)
        }
    }

    @Test("An intent never carries over to other content queued under a reused ID")
    func reusedID() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(title: "First"), in: store)
        try await record(ids, store: store)
        // The title op is acknowledged; another one arrives under the same ID before the
        // ledger was reconciled.
        try await store.write { tx in try tx.removePendingOps([ids[2]]) }
        try await enqueue([change(task, "title", .string("Second"))], command: "again", in: store)

        let request = try await plan(store)
        let authorization = try await authorize(request, store: store)
        #expect(authorization.refusals == ["task.t.title": .intentMismatch])
        let consent = DisclosureConsent(user: "user-1", projectID: "s", source: nil, grantedAt: edited)
        await #expect(throws: SharedIntentLedger.Failure.conflictingIntent) {
            try await record([ids[2]], origin: .disclosedPersonal(consent), store: store)
        }

        // Reconciling drops the stale intent; then the new edit can be recorded on its own
        // terms (here: consent, because it was attempted already).
        let reconciled = try await reconcile(store, observation: observation())
        #expect(reconciled.dropped == 1)
        try await record([ids[2]], origin: .disclosedPersonal(consent), store: store)
        #expect(try await authorize(request, store: store).isAuthorized)
    }

    @Test("A server restore revokes every approval even when the owner and role stay the same", arguments: [5.0, -5.0])
    func restoredApproval(offset: TimeInterval) async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        try await record(ids, store: store)
        let request = try await plan(store)
        #expect(try await authorize(request, store: store).isAuthorized)

        let account = account
        let restored = edited.addingTimeInterval(offset)
        let result = try await store.write { tx in
            try SharedIntentLedger.reconcile(account: account, observation: nil, restoredAt: restored, in: tx)
        }
        #expect(result.revoked == ids.count)
        #expect(result.dropped == 0)
        // Planning marked these ops attempted. A fresh response cannot authorize them,
        // and recording them again as new edits must still fail.
        _ = try await reconcile(store, observation: observation())
        await #expect(throws: SharedIntentLedger.Failure.editTimePassed) {
            try await record(ids, at: now, store: store)
        }
        let records = try await intents(store)
        #expect(records.count == ids.count)
        let expected = JSONCoding.milliseconds(max(restored, edited))
        #expect(records.allSatisfy { $0.revokedAt == expected })
        let blocked = try await authorize(request, store: store)
        #expect(blocked.refused == [.projectRevoked])
        #expect(blocked.refusals.count == ids.count)
    }

    @Test("Recording the same intent twice keeps the first one")
    func idempotent() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        try await record(ids, store: store)
        let first = try await intents(store)
        try await record(ids, at: edited.addingTimeInterval(5), store: store)
        #expect(try await intents(store) == first)
        await #expect(throws: SharedIntentLedger.Failure.conflictingIntent) {
            try await record(
                ids, in: "s",
                origin: .disclosedPersonal(
                    DisclosureConsent(user: "user-1", projectID: "s", source: nil, grantedAt: edited)), store: store)
        }
    }

    @Test("Ops never queued are not recorded, and nothing of the command is")
    func notQueued() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        await #expect(throws: SharedIntentLedger.Failure.opNotQueued) {
            try await record(ids + [OpID("missing")], store: store)
        }
        #expect(try await intents(store).isEmpty)
    }

    // MARK: - Ledger upkeep

    @Test("Acknowledged ops leave the ledger, and an empty ledger leaves the store")
    func pruning() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        try await record(ids, store: store)
        try await store.write { tx in try tx.removePendingOps(Array(ids.prefix(2))) }
        var reconciled = try await reconcile(store, observation: nil)
        #expect(reconciled.dropped == 2)
        #expect(try await intents(store).map(\.opID) == ["task.t.title"])
        try await store.write { tx in try tx.removePendingOps([ids[2]]) }
        reconciled = try await reconcile(store, observation: observation())
        #expect(reconciled == SharedIntentLedger.Reconciliation(dropped: 1, revoked: 0, reset: false))
        #expect(try await store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    @Test("An unreadable ledger authorizes nothing shared until it is reset")
    func unreadableLedger() async throws {
        let store = try await makeStore()
        let ids = try await enqueue(newSharedTask(), in: store)
        try await store.write { tx in try tx.setSyncMetadata(Data("{".utf8), for: SharedIntentLedger.key) }
        await #expect(throws: SharedIntentLedger.Failure.ledgerUnreadable) {
            try await record(ids, store: store)
        }
        let authorization = try await authorize(try await plan(store), store: store)
        #expect(authorization.refused == [.intentMissing])
        #expect(try await reconcile(store, observation: nil).reset)
    }

    // MARK: - Resolver

    @Test("The resolver names every shared project an entity leads to")
    func sharedProjects() async throws {
        let store = try await makeStore()
        try await confirm(task, "project_id", .string("s"), in: store)
        let sub = EntityRef.task(TaskID(rawValue: "sub"))
        try await confirm(sub, "parent_id", .string("t"), in: store)
        let ops = [
            SyncOp(
                id: "a", entity: "task", entityId: "sub", field: "title", value: .string("x"), ts: 1, device: device),
            SyncOp(
                id: "b", entity: "task", entityId: "t", field: "project_id", value: .string("s2"), ts: 1, device: device
            ),
        ]
        var resolution = try await EncryptedScopeResolver.resolve(Array(ops.prefix(1)), owner: "user-1", in: store)
        #expect(resolution.decision(for: ScopeEntity(kind: "task", id: "sub")) == .shared)
        #expect(resolution.sharedProjects(for: ScopeEntity(kind: "task", id: "sub")) == ["s"])
        // A move between two shared projects stays shared but reaches both audiences.
        resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-1", in: store)
        #expect(resolution.sharedProjects(for: ScopeEntity(kind: "task", id: "sub")) == ["s", "s2"])
        #expect(resolution.sharedProjects(for: ScopeEntity(kind: "project", id: "p")) == [])
    }
}
#endif
