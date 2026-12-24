import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

#if canImport(CryptoKit)
import CryptoKit
#endif

@Suite("Scope of an encrypted account's outgoing ops (issue #81)")
struct EncryptedScopeResolverTests {
    /// Evidence as an account's store would answer it.
    private struct Evidence: ScopeEvidence {
        var user: String? = "user-1"
        var shared: Set<String>? = []
        var confirmed: [ScopeEntity: [String: JSONValue]] = [:]
        var queued: [ScopeEntity: [String: [JSONValue]]] = [:]
        var withoutProject: Set<ScopeEntity> = []

        func storeAccountUserID() -> String? { user }
        func sharedProjectIDs() -> Set<String>? { shared }
        func confirmedValue(of entity: ScopeEntity, field: String) -> JSONValue? { confirmed[entity]?[field] }
        func isConfirmed(_ entity: ScopeEntity) -> Bool { confirmed[entity] != nil }
        func queuedValues(of entity: ScopeEntity, field: String) -> [JSONValue] { queued[entity]?[field] ?? [] }
        func isKnownWithoutProject(_ entity: ScopeEntity) -> Bool { withoutProject.contains(entity) }
    }

    private func op(_ entity: String, _ id: String, _ field: String, _ value: JSONValue, opID: String? = nil) -> SyncOp
    {
        SyncOp(
            id: opID ?? "\(entity).\(id).\(field)", entity: entity, entityId: id, field: field, value: value,
            ts: 1_766_000_000_000, device: "opentodo-apple:test")
    }

    private func create(_ entity: String, _ id: String) -> SyncOp {
        op(entity, id, "created_at", .number(1_766_000_000_000))
    }

    private func task(_ id: String) -> ScopeEntity { ScopeEntity(kind: "task", id: id) }
    private func project(_ id: String) -> ScopeEntity { ScopeEntity(kind: "project", id: id) }

    private func resolve(_ ops: [SyncOp], _ evidence: Evidence = Evidence()) throws -> ScopeResolution {
        try EncryptedScopeResolver.resolve(ops, owner: "user-1", evidence: evidence)
    }

    /// A personal project `p` and a shared project `s`, both confirmed to the store.
    private var known: Evidence {
        var evidence = Evidence()
        evidence.shared = ["s"]
        evidence.confirmed[project("p")] = ["name": .string("enc:v1:x")]
        evidence.confirmed[project("s")] = ["name": .string("Team")]
        return evidence
    }

    // MARK: - Account

    @Test(
        "Without the expected server user in the store, nothing resolves",
        arguments: [("user-1", nil), ("user-1", "user-2"), ("", "")] as [(String, String?)])
    func accountNotProven(owner: String, stored: String?) throws {
        var evidence = Evidence()
        evidence.user = stored
        let ops = [create("task", "t"), op("task", "t", "project_id", .null), op("task", "t", "title", .string("x"))]
        let resolution = try EncryptedScopeResolver.resolve(ops, owner: owner, evidence: evidence)
        #expect(!resolution.isResolved)
        #expect(resolution.blocked == [.accountNotProven])
        #expect(ops.allSatisfy { resolution.decision(for: $0) == .blocked(.accountNotProven) })
    }

    // MARK: - Same-batch creation

    @Test("A task created in the same request in the Inbox is personal")
    func newInboxTask() throws {
        let resolution = try resolve([
            create("task", "t"), op("task", "t", "project_id", .null), op("task", "t", "title", .string("Secret")),
        ])
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: task("t")) == .personal)
    }

    @Test("A task and its project created in the same request are personal")
    func newTaskInNewProject() throws {
        let resolution = try resolve([
            create("project", "n"), op("project", "n", "name", .string("Plans")),
            create("task", "t"), op("task", "t", "project_id", .string("n")),
            op("task", "t", "title", .string("Secret")),
        ])
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: project("n")) == .personal)
        #expect(resolution.decision(for: task("t")) == .personal)
    }

    @Test("A new task in a listed shared project is shared")
    func newTaskInSharedProject() throws {
        let resolution = try resolve(
            [create("task", "t"), op("task", "t", "project_id", .string("s")), op("task", "t", "title", .string("x"))],
            known)
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: task("t")) == .shared)
    }

    @Test("A project created in this outbox that memberships already list blocks, with its tasks")
    func newProjectListedAsShared() throws {
        var evidence = Evidence()
        evidence.shared = ["n"]
        let resolution = try resolve(
            [create("project", "n"), create("task", "t"), op("task", "t", "project_id", .string("n"))], evidence)
        #expect(resolution.decision(for: project("n")) == .blocked(.conflictingEvidence))
        #expect(resolution.decision(for: task("t")) == .blocked(.conflictingEvidence))
    }

    // MARK: - Ownership evidence

    @Test("A project neither confirmed, created here nor listed is not proven")
    func unprovenProject() throws {
        let resolution = try resolve(
            [create("task", "t"), op("task", "t", "project_id", .string("ghost"))], known)
        #expect(resolution.decision(for: task("t")) == .blocked(.ownershipNotProven))
    }

    @Test("An edit of a task the store never saw is not proven")
    func unprovenTask() throws {
        let resolution = try resolve([op("task", "t", "title", .string("x"))], known)
        #expect(resolution.decision(for: task("t")) == .blocked(.ownershipNotProven))
    }

    @Test("Before any memberships were applied, no project can be placed; the Inbox still can")
    func membershipsUnknown() throws {
        var evidence = known
        evidence.shared = nil
        evidence.confirmed[task("a")] = ["project_id": .string("p")]
        evidence.confirmed[task("b")] = ["project_id": .null]
        let resolution = try resolve(
            [op("task", "a", "title", .string("x")), op("task", "b", "title", .string("y"))], evidence)
        #expect(resolution.decision(for: task("a")) == .blocked(.membershipsUnknown))
        #expect(resolution.decision(for: task("b")) == .personal)
        #expect(!resolution.isResolved)
    }

    @Test("Labels, saved locations and views are the account's own when proven")
    func accountOwnedKinds() throws {
        var evidence = known
        evidence.confirmed[ScopeEntity(kind: "place", id: "home")] = ["name": .string("enc:v1:x")]
        let resolution = try resolve(
            [
                create("label", "l"), op("label", "l", "name", .string("Errands")),
                op("place", "home", "name", .string("Home")),
                op("view", "v", "name", .string("Mine")),
            ], evidence)
        #expect(resolution.decision(for: ScopeEntity(kind: "label", id: "l")) == .personal)
        #expect(resolution.decision(for: ScopeEntity(kind: "place", id: "home")) == .personal)
        #expect(resolution.decision(for: ScopeEntity(kind: "view", id: "v")) == .blocked(.ownershipNotProven))
    }

    @Test("Kinds without a scope rule block", arguments: ["user_prefs", "time_entry", "note"])
    func unsupportedKinds(kind: String) throws {
        let resolution = try resolve([create(kind, "x")], known)
        #expect(resolution.decision(for: ScopeEntity(kind: kind, id: "x")) == .blocked(.unsupportedEntity))
    }

    // MARK: - Missing, malformed and ambiguous relationships

    @Test("A known task without any project_id register is not guessed into the Inbox")
    func missingProject() throws {
        var evidence = known
        evidence.confirmed[task("t")] = ["title": .string("enc:v1:x")]
        let resolution = try resolve([op("task", "t", "title", .string("x"))], evidence)
        #expect(resolution.decision(for: task("t")) == .blocked(.missingRelationship))
    }

    @Test("A task whose log is known to name no project is in the Inbox, with its subtasks and comments")
    func knownWithoutProject() throws {
        var evidence = known
        evidence.confirmed[task("t")] = ["title": .string("enc:v1:x"), "parent_id": .null]
        evidence.withoutProject = [task("t")]
        let ops = [
            op("task", "t", "title", .string("x")), create("task", "step"), op("task", "step", "project_id", .null),
            op("task", "step", "parent_id", .string("t")), create("comment", "c"),
            op("comment", "c", "task_id", .string("t")),
        ]
        #expect(ops.allSatisfy { (try? resolve(ops, evidence).decision(for: $0)) == .personal })
        // Whatever names a place still decides alone.
        for (value, decision) in [
            (JSONValue.string("s"), ScopeResolution.Decision.shared), (.string("ghost"), .blocked(.ownershipNotProven)),
            (.number(5), .blocked(.malformedRelationship)),
        ] {
            evidence.queued[task("t")] = ["project_id": [value]]
            #expect(try resolve([ops[0]], evidence).decision(for: task("t")) == decision)
        }
    }

    @Test(
        "Relationship values other than null or a well-formed ID block",
        arguments: [JSONValue.string(""), .number(5), .bool(true), .string("has space"), .object([:])])
    func malformed(value: JSONValue) throws {
        let resolution = try resolve([create("task", "t"), op("task", "t", "project_id", value)], known)
        #expect(resolution.decision(for: task("t")) == .blocked(.malformedRelationship))
    }

    @Test(
        "An invalid creation timestamp cannot establish ownership",
        arguments: [JSONValue.object([:]), .string("yesterday"), .number(1.5), .bool(true), .null])
    func malformedCreation(_ value: JSONValue) throws {
        let resolution = try resolve([op("task", "t", "created_at", value), op("task", "t", "project_id", .null)])
        #expect(resolution.blocked == [.ownershipNotProven])
    }

    @Test("Excessive nesting stops before exhausting the stack")
    func deepHierarchy() throws {
        var evidence = known
        for index in 0..<100 {
            evidence.confirmed[task("t" + String(index))] = ["parent_id": .string("t" + String(index + 1))]
        }
        let resolution = try resolve([op("task", "t0", "title", .string("x"))], evidence)
        #expect(resolution.blocked == [.relationshipTooDeep])
    }

    @Test("Sections follow their project, comments their task")
    func sectionsAndComments() throws {
        var evidence = known
        evidence.confirmed[task("mine")] = ["project_id": .string("p")]
        evidence.confirmed[task("ours")] = ["project_id": .string("s")]
        let resolution = try resolve(
            [
                create("section", "a"), op("section", "a", "project_id", .string("p")),
                create("section", "b"), op("section", "b", "project_id", .string("s")),
                create("comment", "c"), op("comment", "c", "task_id", .string("mine")),
                op("comment", "c", "body", .string("note")),
                create("comment", "d"), op("comment", "d", "task_id", .string("ours")),
                create("comment", "e"), op("comment", "e", "body", .string("orphan")),
            ], evidence)
        #expect(resolution.decision(for: ScopeEntity(kind: "section", id: "a")) == .personal)
        #expect(resolution.decision(for: ScopeEntity(kind: "section", id: "b")) == .shared)
        #expect(resolution.decision(for: ScopeEntity(kind: "comment", id: "c")) == .personal)
        #expect(resolution.decision(for: ScopeEntity(kind: "comment", id: "d")) == .shared)
        #expect(resolution.decision(for: ScopeEntity(kind: "comment", id: "e")) == .blocked(.missingRelationship))
    }

    @Test("A subtask follows its parent, also without a project of its own")
    func subtaskFollowsParent() throws {
        var evidence = known
        evidence.confirmed[task("parent")] = ["project_id": .string("s")]
        let resolution = try resolve(
            [
                create("task", "child"), op("task", "child", "parent_id", .string("parent")),
                op("task", "child", "project_id", .null), op("task", "child", "title", .string("x")),
            ], evidence)
        #expect(resolution.decision(for: task("child")) == .shared)
    }

    @Test("Leaving a shared parent for the Inbox crosses scopes")
    func subtaskLeavesSharedParent() throws {
        var evidence = known
        evidence.confirmed[task("parent")] = ["project_id": .string("s")]
        evidence.confirmed[task("child")] = ["parent_id": .string("parent"), "project_id": .null]
        let resolution = try resolve(
            [op("task", "child", "parent_id", .null), op("task", "child", "title", .string("x"))], evidence)
        #expect(resolution.decision(for: task("child")) == .blocked(.crossesScopes))
    }

    @Test("Parent chains that loop block")
    func cycle() throws {
        let resolution = try resolve([
            create("task", "a"), op("task", "a", "parent_id", .string("b")),
            create("task", "b"), op("task", "b", "parent_id", .string("a")),
        ])
        #expect(resolution.decision(for: task("a")) == .blocked(.relationshipCycle))
        #expect(resolution.decision(for: task("b")) == .blocked(.relationshipCycle))
    }

    @Test("A personal project under a shared parent crosses scopes")
    func projectParentAcrossScopes() throws {
        let resolution = try resolve([op("project", "p", "parent_id", .string("s"))], known)
        #expect(resolution.decision(for: project("p")) == .blocked(.crossesScopes))
    }

    // MARK: - Moves

    @Test(
        "A project_id op across sharing blocks in both directions",
        arguments: [("p", "s"), ("s", "p"), ("s", nil)] as [(String, String?)])
    func moveAcrossSharing(from: String, to: String?) throws {
        var evidence = known
        evidence.confirmed[task("t")] = ["project_id": .string(from)]
        let destination: JSONValue = to.map { .string($0) } ?? .null
        let resolution = try resolve(
            [op("task", "t", "project_id", destination), op("task", "t", "title", .string("x"))], evidence)
        #expect(resolution.decision(for: task("t")) == .blocked(.crossesScopes))
        #expect(!resolution.isResolved)
    }

    @Test("A move between two personal projects, or into the Inbox, stays personal")
    func moveWithinPersonalScope() throws {
        var evidence = known
        evidence.confirmed[project("q")] = ["name": .string("Other")]
        evidence.confirmed[task("t")] = ["project_id": .string("p")]
        evidence.confirmed[task("u")] = ["project_id": .string("p")]
        let resolution = try resolve(
            [op("task", "t", "project_id", .string("q")), op("task", "u", "project_id", .null)], evidence)
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: task("t")) == .personal)
        #expect(resolution.decision(for: task("u")) == .personal)
    }

    @Test("The copy and tombstone of a move across sharing resolve each on its own side")
    func copyAndTombstone() throws {
        var evidence = known
        evidence.confirmed[task("original")] = ["project_id": .string("p")]
        let resolution = try resolve(
            [
                create("task", "copy"), op("task", "copy", "project_id", .string("s")),
                op("task", "copy", "title", .string("Plain for the team")),
                op("task", "original", "deleted_at", .number(1_766_000_000_000)),
            ], evidence)
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: task("copy")) == .shared)
        #expect(resolution.decision(for: task("original")) == .personal)
    }

    // MARK: - Queued edits outside the request

    @Test("A queued move outside the request counts as a possible scope")
    func queuedMove() throws {
        var evidence = known
        evidence.confirmed[task("t")] = ["project_id": .string("p")]
        evidence.queued[task("t")] = ["project_id": [.string("s")]]
        let resolution = try resolve([op("task", "t", "title", .string("x"))], evidence)
        #expect(resolution.decision(for: task("t")) == .blocked(.crossesScopes))
    }

    @Test("A queued move of the parent reaches its subtasks")
    func queuedParentMove() throws {
        var evidence = known
        evidence.confirmed[task("parent")] = ["project_id": .string("p")]
        evidence.queued[task("parent")] = ["project_id": [.string("s")]]
        evidence.confirmed[task("child")] = ["parent_id": .string("parent")]
        let resolution = try resolve([op("task", "child", "title", .string("x"))], evidence)
        #expect(resolution.decision(for: task("child")) == .blocked(.crossesScopes))
    }

    @Test("A project whose creation waits in the outbox proves ownership of its new tasks")
    func queuedProjectCreation() throws {
        var evidence = known
        evidence.queued[project("n")] = ["created_at": [.number(1_766_000_000_000)]]
        let resolution = try resolve(
            [create("task", "t"), op("task", "t", "project_id", .string("n"))], evidence)
        #expect(resolution.decision(for: task("t")) == .personal)
    }

    // MARK: - Duplicate IDs and identity

    @Test("Two ops with one ID block both of their entities and the request")
    func duplicateOpIDs() throws {
        let resolution = try resolve([
            create("task", "a"), op("task", "a", "project_id", .null, opID: "same"),
            create("task", "b"), op("task", "b", "project_id", .null, opID: "same"),
            create("task", "c"), op("task", "c", "project_id", .null),
        ])
        #expect(resolution.decision(for: task("a")) == .blocked(.duplicateOpID))
        #expect(resolution.decision(for: task("b")) == .blocked(.duplicateOpID))
        #expect(resolution.decision(for: task("c")) == .personal)
        #expect(!resolution.isResolved)
    }

    @Test("Every op of a blocked entity is blocked")
    func blockedEntityGroup() throws {
        var evidence = known
        evidence.confirmed[task("t")] = ["project_id": .string("p")]
        let ops = [
            op("task", "t", "priority", .number(2)), op("task", "t", "project_id", .string("s")),
            op("task", "t", "title", .string("x")),
        ]
        let resolution = try resolve(ops, evidence)
        #expect(ops.allSatisfy { resolution.decision(for: $0) == .blocked(.crossesScopes) })
    }

    @Test("An op that differs from the one resolved under its ID gets no scope")
    func notInRequest() throws {
        let original = op("task", "t", "title", .string("x"))
        let resolution = try resolve([create("task", "t"), op("task", "t", "project_id", .null), original])
        #expect(resolution.decision(for: original) == .personal)
        var moved = original
        moved.entityId = "u"
        #expect(resolution.decision(for: moved) == .blocked(.notInRequest))
        #expect(resolution.decision(for: op("task", "t", "description", .string("y"))) == .blocked(.notInRequest))
    }

    // MARK: - The account's store

    @Test("Evidence is read from the account's own store")
    func storeEvidence() async throws {
        let store = InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode([ProjectMembership(projectID: "s", role: ProjectRole("editor"))]),
                for: TeamDirectory.key)
            let registers: [(EntityRef, String, String)] = [
                (.project("p"), "name", "Home"), (.task("t"), "project_id", "p"), (.task("u"), "project_id", "s"),
            ]
            for (entity, field, value) in registers {
                try tx.writeFieldRegister(
                    FieldRegister(entity: entity, field: field, value: JSONCoding.encode(value), ts: 1, device: "d"))
            }
        }
        let ops = [op("task", "t", "title", .string("x")), op("task", "u", "title", .string("y"))]

        var resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-1", in: store)
        #expect(resolution.isResolved)
        #expect(resolution.decision(for: task("t")) == .personal)
        #expect(resolution.decision(for: task("u")) == .shared)

        resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-2", in: store)
        #expect(resolution.blocked == [.accountNotProven])

        // A queued move of `t` into the shared project, outside the request.
        try await store.write { tx in
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: OpID("queued-move"), entity: .task("t"), field: "project_id", value: JSONCoding.encode("s"),
                    ts: 2, device: "d", createdAt: Fixtures.referenceDate))
        }
        resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-1", in: store)
        #expect(resolution.decision(for: task("t")) == .blocked(.crossesScopes))

        // Sent with the request, the move still blocks.
        let withMove = [op("task", "t", "project_id", .string("s"), opID: "queued-move")] + ops
        resolution = try await EncryptedScopeResolver.resolve(withMove, owner: "user-1", in: store)
        #expect(resolution.decision(for: task("t")) == .blocked(.crossesScopes))

        // The team directory and the cursor's copy of memberships disagree.
        try await store.write { tx in
            try tx.setSyncMetadata(JSONCoding.encode([ProjectMembership]()), for: TeamDirectory.key)
        }
        resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-1", in: store)
        #expect(resolution.decision(for: task("u")) == .blocked(.membershipsUnknown))
    }

    // MARK: - Encrypted exchange

    #if canImport(CryptoKit)
    @Test("Only known personal metadata is visible on the wire, including after an upgrade")
    func personalMetadata() throws {
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        let plain = [
            op("user_prefs", "me", "complete_subtasks", .string("keep")),
            op("user_prefs", "me", "today_assignees", .string("mine")),
            op("user_prefs", "me", "today_manual_order", .array([.string("x")])),
            create("task", "t"), op("task", "t", "project_id", .null), op("task", "t", "skipped", .bool(true)),
            op("reminder", "r", "task_id", .string("shared-task")),
            op("reminder", "r", "kind", .string("absolute")),
            op("reminder", "r", "fire_at", .number(1000)),
        ]
        let name = op("user_prefs", "me", "priority_name_2", .string("Private priority"))
        let list = op("user_prefs", "me", "app_link_schemes", .string(#"["obsidian:open"]"#))
        let request = SyncRequest(device: "test", cursor: 0, ops: plain + [name, list])
        let resolution = try resolve(request.ops, known)
        #expect(request.ops.allSatisfy { resolution.decision(for: $0) == .personal })
        let sent = try exchange.sending(request) { _ in .personal }
        #expect(Array(sent.ops.dropLast(2)) == plain)
        for (sealed, original) in zip(sent.ops.suffix(2), [name, list]) {
            #expect(sealed.value != original.value)
            #expect(try exchange.openValue(sealed) == original)
        }
        #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try exchange.sending(request) { _ in .shared }
        }
        for bad in [
            op("user_prefs", "me", "future_field", .string("Secret")),
            op("user_prefs", "me", "today_assignees", .string("Secret")),
            op("task", "t", "skipped", .string("Secret")),
            op("reminder", "r", "kind", .string("unrecognized")),
            op("reminder", "r", "fire_at", .string("Secret")),
            op("comment", "c", "mentions", .array([.string("enc:v1:data")])),
            op("task", "x", "estimate_minutes", .number(10081)),
            op("task", "x", "recurrence", .string("Secret")),
        ] {
            #expect(throws: EncryptedExchange.Failure.unsupportedWrite) {
                try exchange.sending(SyncRequest(device: "test", cursor: 0, ops: plain + [bad])) { _ in .personal }
            }
        }
    }

    @Test("A duration travels unsealed in both scopes, only as 1 to 10,080 whole minutes or null")
    func estimates() throws {
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        for scope in [EncryptedExchange.Scope.personal, .shared] {
            for value in [JSONValue.number(1), .number(10_080), .null] {
                let request = SyncRequest(
                    device: "test", cursor: 0, ops: [op("task", "t", "estimate_minutes", value)])
                #expect(try exchange.sending(request) { _ in scope }.ops == request.ops)
            }
            for value in [JSONValue.number(0), .number(-1), .number(10_081), .number(1.5), .string("30"), .bool(true)] {
                let request = SyncRequest(
                    device: "test", cursor: 0, ops: [op("task", "t", "estimate_minutes", value)])
                #expect(throws: EncryptedExchange.Failure.unsupportedWrite) {
                    try exchange.sending(request) { _ in scope }
                }
            }
        }
    }

    @Test("Only typed scheduling defaults can cross back into a personal copy")
    func copyMetadata() throws {
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        let metadata = [
            op("task", "copy", "estimate_minutes", .null), op("task", "copy", "span", .bool(false)),
            op("task", "copy", "recurrence", .string("FREQ=DAILY")), op("task", "copy", "series_id", .null),
            op("task", "copy", "energy", .string("low")), op("task", "copy", "completed_by", .null),
        ]
        let request = SyncRequest(device: "test", cursor: 0, ops: metadata)
        #expect(try exchange.sending(request) { _ in .shared }.ops == metadata)
        let defaults =
            metadata.filter { $0.field != "recurrence" }
            + [op("task", "copy", "recurrence", .null)]
        let personal = SyncRequest(device: "test", cursor: 0, ops: defaults)
        #expect(try exchange.sending(personal) { _ in .personal }.ops == defaults)
        for field in metadata where field.field == "recurrence" {
            let single = SyncRequest(device: "test", cursor: 0, ops: [field])
            #expect(throws: EncryptedExchange.Failure.unsupportedWrite) {
                try exchange.sending(single) { _ in .personal }
            }
        }
        for invalid in [
            op("task", "copy", "span", .string("text")), op("task", "copy", "recurrence", .string("enc:v1:data")),
            op("task", "copy", "future", .null), op("project", "copy", "series_id", .null),
        ] {
            #expect(throws: EncryptedExchange.Failure.unsupportedWrite) {
                try exchange.sending(SyncRequest(device: "test", cursor: 0, ops: [invalid])) { _ in .shared }
            }
        }
    }

    @Test("Only resolved personal content is sealed; one doubt stops the whole request")
    func sealsOnlyResolvedPersonalContent() throws {
        let ops = [
            create("task", "mine"), op("task", "mine", "project_id", .null),
            op("task", "mine", "title", .string("Secret")),
            create("task", "ours"), op("task", "ours", "project_id", .string("s")),
            op("task", "ours", "title", .string("Team")),
        ]
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        let resolution = try resolve(ops, known)
        let request = SyncRequest(device: "opentodo-apple:test", cursor: 0, ops: ops)

        let sent = try exchange.sending(request, scope: resolution.exchangeScope(for:))
        let titles = Dictionary(
            uniqueKeysWithValues: sent.ops.filter { $0.field == "title" }.map { ($0.entityId, $0.value) })
        guard case .string(let sealed) = titles["mine"] else {
            Issue.record("No title")
            return
        }
        #expect(sealed.hasPrefix("enc:v1:"))
        #expect(titles["ours"] == .string("Team"))
        #expect(resolution.isResolved)

        let doubtful = ops + [op("task", "ghost", "title", .string("Leak"))]
        let blocked = try resolve(doubtful, known)
        #expect(!blocked.isResolved)
        #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try exchange.sending(
                SyncRequest(device: "opentodo-apple:test", cursor: 0, ops: doubtful),
                scope: blocked.exchangeScope(for:))
        }
    }
    #endif
}
