import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A project the account had shared, after a server restore from a backup of before the sharing
/// (issue #81): it comes back only with a proof, and is otherwise kept aside whole. Nothing of it
/// is sent before. What the server says afterwards does not end that: ``WithheldProjectProtectionTests``.
/// Synthetic data only.
@Suite("The account's own project after a server restore (issue #81)")
struct RestoredOwnProjectTests {
    /// Reads from `server`, and lets the test do something after each answer.
    private struct Source: ProjectOwnershipSource {
        var server: FakeSyncServer
        var changeMembers: @Sendable (inout ProjectMembersAnswer) -> Void = { _ in }
        var changeHistory: @Sendable (inout ProjectHistoryPage) -> Void = { _ in }
        var afterHistory: @Sendable () -> Void = {}

        func members(of project: ProjectID) async throws -> ProjectMembersAnswer {
            var answer = try await server.members(of: project)
            changeMembers(&answer)
            return answer
        }

        func history(of project: ProjectID, before: Int64?) async throws -> ProjectHistoryPage {
            var page = try await server.history(of: project, before: before)
            changeHistory(&page)
            afterHistory()
            return page
        }
    }

    // MARK: - With a proof

    @Test(
        "Proven: the project stays with everything in it, and the server gets what the backup lacks",
        arguments: [false, true], [1, 1_000])
    func proven(sqlite: Bool, pageSize: Int) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        let before = try await setup.device.registerValues()
        let tasks = try await setup.device.tasks()
        try await setup.device.edit("theirs", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        let queued = try await setup.outbox().map(\.id)
        setup.restore()
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count

        let report = await setup.sync()

        #expect(report.outcome == .completed)
        #expect(try await setup.present() == OwnerSetup.contents)
        let after = try await setup.device.registerValues()
        for (field, value) in before where field != "task/theirs/title" { #expect(after[field] == value, "\(field)") }
        for task in tasks where task.id != "theirs" {
            #expect(try await setup.device.store.task(task.id) == task)
        }
        #expect(try await setup.device.store.task("old")?.deletedAt != nil)
        #expect(try await setup.outbox().isEmpty)
        #expect(serverRegisterValues(setup.server) == after)
        #expect(setup.server.values("task", "theirs")["title"] == .string("Edited offline"))
        #expect(setup.server.values("task", "offline")["title"] == .string("Created offline"))
        // The offline changes went out under the IDs they always had.
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(try await setup.notice() == nil)
        #expect(try await setup.restored().withheld.isEmpty)

        // A new installation gets the same.
        let fresh = Device("opentodo-apple:device-c")
        await fresh.engine(setup.server).sync()
        #expect(try await fresh.registerValues() == after)
    }

    @Test("Before the proof nothing leaves the device, not even with the request that finds the restore")
    func nothingBeforeProof() async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        setup.restore()
        let requests = setup.server.requests.count
        let reads = setup.server.reads.count

        await setup.sync()

        #expect(setup.server.requests[requests].ops.isEmpty)
        #expect(Array(setup.server.reads.dropFirst(reads).prefix(2)) == ["members reno", "history reno"])
        let read = setup.server.state.withLock { $0.requestsBeforeRead[reads + 1] }
        let early = setup.server.requests[..<read].dropFirst(requests).flatMap(\.ops)
        #expect(early.isEmpty)
        // The answer after the proof has to name the same generation first.
        #expect(!setup.server.requests[read].ops.contains { OwnerSetup.contents.contains($0.entityId) })
    }

    @Test("The proof is found on an older page of the history", arguments: [1, 2, 5])
    func historyPages(pageSize: Int) async throws {
        let setup = try await OwnerSetup(isShared: false)
        for ts in Int64(10)...14 { setup.server.write("project", "reno", "color", .string("c\(ts)"), ts: ts) }
        var shared = setup
        shared.backup = setup.server.backup()
        setup.server.update {
            $0.membershipObjects = [OwnerSetup.membership()]
            $0.historyPageSize = pageSize
        }
        await shared.sync()
        #expect(try await shared.anchors()?.operations["reno"]?.count == 1)
        shared.restore()
        let reads = shared.server.reads.count

        await shared.sync()

        #expect(try await shared.present(["reno", "open"]) == ["reno", "open"])
        let asked = shared.server.reads.dropFirst(reads).filter { $0.hasPrefix("history") }
        #expect(asked.count > 1)
        let cursors = asked.compactMap { $0.split(separator: " ").last.flatMap { Int64($0) } }
        #expect(cursors.count == asked.count - 1)
        #expect(zip(cursors, cursors.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test("What the server refuses of a project that came back stays as a refused change")
    func refusedReplay() async throws {
        let setup = try await OwnerSetup()
        setup.restore()
        setup.server.update { state in
            state.refuse = { op in op.entityId == "their-remark" || op.entityId == "theirs" ? "forbidden" : nil }
        }

        await setup.sync()
        await setup.sync()

        #expect(try await setup.present() == OwnerSetup.contents)
        let refused = try await setup.outbox()
        #expect(Set(refused.map(\.entity.id)) == ["their-remark", "theirs"])
        #expect(!refused.contains { !$0.status.isRejected })
        #expect(try await setup.device.store.task("theirs")?.title == "Step of the other")
        // Nobody else's item is created a second time.
        #expect(setup.server.ids("task").isDisjoint(with: ["theirs"]))
    }

    // MARK: - Without one

    enum Doubt: String, CaseIterable, Sendable {
        case notInBackup, noAnchor, sentAgainByAnotherClient, notAsked
        case otherOwner, otherUser, notOwner, anotherMember, groups, answerForAnotherProject
        case historyOfAnotherProject, historyOfAnotherKind, historyGoesInCircles, unreadableAnswer, refusedRoute
    }

    @Test("Without a proof the project is kept aside: not shown, not sent, not deleted", arguments: Doubt.allCases)
    func unproven(doubt: Doubt) async throws {
        let setup = try await OwnerSetup(asks: doubt != .noAnchor && doubt != .notAsked)
        #expect(try await (setup.anchors() == nil) == (doubt == .noAnchor || doubt == .notAsked))
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        if doubt == .notInBackup || doubt == .sentAgainByAnotherClient {
            setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
            setup.server.update { $0.membershipObjects = [] }
        } else {
            setup.restore()
        }
        if doubt == .sentAgainByAnotherClient {
            // The same fields under new operation IDs, in the account of whoever sent them first.
            setup.server.write("project", "reno", "name", .string("Plan"), ts: 2)
            setup.server.write("project", "reno", "created_at", .number(1_773_000_000_000), ts: 2)
        }
        let requests = setup.server.requests.count
        let deleted = setup.server.values("project", "reno")["deleted_at"]

        for _ in 0..<2 { await setup.sync(ownership: source(for: doubt, on: setup.server)) }

        #expect(try await setup.present().isEmpty)
        #expect(try await setup.present(["home", "chore"]) == ["home", "chore"])
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(setup.server.values("project", "reno")["deleted_at"] == deleted)
        let notice = try #require(try await setup.notice())
        #expect(notice.hasUnconfirmedOwnership)
        #expect(!notice.hasRemovedProjects)
        let withheld = try #require(try await setup.restored().withheld["reno"])
        #expect(withheld.changes == 1)
        #expect(withheld.parts.count == 1)
    }

    private func source(for doubt: Doubt, on server: FakeSyncServer) -> (any ProjectOwnershipSource)? {
        var source = Source(server: server)
        switch doubt {
        case .notAsked: return nil
        case .notInBackup, .noAnchor, .sentAgainByAnotherClient: break
        case .otherOwner: source.changeMembers = { $0.ownerId = "account-b" }
        case .otherUser: source.changeMembers = { $0.members = [.init(userId: "account-b", role: "owner")] }
        case .notOwner: source.changeMembers = { $0.role = "editor" }
        case .anotherMember: source.changeMembers = { $0.members.append(.init(userId: "account-b", role: "viewer")) }
        case .groups: source.changeMembers = { $0.hasGrants = true }
        case .answerForAnotherProject: source.changeMembers = { $0.projectId = "home" }
        case .historyOfAnotherProject: source.changeHistory = { $0.id = "home" }
        case .historyOfAnotherKind: source.changeHistory = { $0.entity = "task" }
        case .historyGoesInCircles:
            source.changeHistory = { page in
                page.creationOps = []
                page.before = 7
            }
        case .unreadableAnswer: server.update { $0.readFaults = [AppError.contract()] }
        case .refusedRoute:
            server.update { $0.readFaults = [OpenTodoRefusal(statusCode: 403, code: .forbidden, message: "no")] }
        }
        return source
    }

    @Test("A definite answer is not asked for again in the same launch; a new launch asks")
    func asksOnce() async throws {
        let setup = try await OwnerSetup()
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        let reads = setup.server.reads.count
        let engine = setup.device.engine(setup.server, ownership: setup.server)

        for _ in 0..<3 { await engine.sync() }
        #expect(setup.server.reads.dropFirst(reads) == ["members reno"])

        await setup.sync()
        #expect(setup.server.reads.count == reads + 2)
    }

    @Test(
        "No answer decides nothing: the project waits aside and comes back with the next run that gets one",
        arguments: [
            AppError.offline, .timeout(cfRay: nil), .server(statusCode: 503), .rateLimited(retryAfter: 5),
            .unauthorized,
        ])
    func noAnswer(error: AppError) async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        setup.restore()
        let requests = setup.server.requests.count
        for faults in [[error], [nil, error]] as [[(any Error)?]] {
            setup.server.update { $0.readFaults = faults }
            let report = await setup.sync()
            if case .rateLimited = error { #expect(report.outcome == .stopped(error)) }
            #expect(try await setup.present().isEmpty)
            #expect(setup.mentioned(after: requests).isEmpty)
            #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
        }

        await setup.sync()

        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(try await setup.notice() == nil)
    }

    @Test("A proof from before another restore counts for nothing")
    func restoredDuringProof() async throws {
        let setup = try await OwnerSetup()
        setup.restore()
        await setup.sync(exchanges: 1)
        let requests = setup.server.requests.count
        var source = Source(server: setup.server)
        source.afterHistory = {
            // The next backup does not have the project at all.
            setup.server.restore(FakeSyncServer.State(), generation: "generation-3")
        }

        await setup.sync(ownership: source)
        await setup.sync()

        #expect(try await setup.present().isEmpty)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.restored().withheld["reno"] != nil)
    }

    @Test("The answer after the proof has to name the generation the proof is from", arguments: [true, false])
    func proofIsBoundToGeneration(isCurrent: Bool) async throws {
        let setup = try await OwnerSetup()
        setup.restore()
        await setup.sync(exchanges: 1)
        let checkpoint = try await setup.device.store.syncCheckpoint()
        let answer = try await setup.server.exchange(
            SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: []))
        let proven = ProvenProjects(generation: isCurrent ? "generation-2" : "generation-1", projects: ["reno"])

        try await setup.device.store.write { [now = setup.device.clock.now] tx in
            _ = try ExchangeApplier.apply(answer, sent: [], receivedAt: now, proven: proven, in: tx)
        }

        #expect(try await setup.present(["reno", "open"]) == (isCurrent ? ["reno", "open"] : []))
    }

    // MARK: - What is kept aside

    @Test("Restarts, later pulls, further restores and dismissing change nothing about it", arguments: [false, true])
    func stable(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        let queued = try await setup.outbox().map(\.id)
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        let requests = setup.server.requests.count
        await setup.sync()
        let key = try #require(try await setup.restored().withheld["reno"]?.parts.first)
        let kept = try #require(try await setup.metadata(key))
        let notice = try #require(try await setup.notice())

        try await setup.device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }
        // Another client sends the project again, piece by piece.
        setup.server.write("project", "reno", "name", .string("Plan"), ts: 60)
        setup.server.write("task", "open", "title", .string("Step"), ts: 60)
        setup.server.write("task", "stranger", "title", .string("Step"), ts: 60)
        setup.server.write("task", "stranger", "project_id", .string("reno"), ts: 60)
        for generation in ["generation-2", "generation-3", "generation-4"] {
            let state = setup.server.backup()
            setup.server.restore(state, generation: generation)
            await setup.sync()
            #expect(try await setup.present(OwnerSetup.contents.union(["offline", "stranger"])).isEmpty)
            #expect(try await setup.notice() == nil)
            #expect(try await setup.metadata(key) == kept)
        }
        #expect(setup.mentioned(after: requests).isEmpty)
        let count = try await setup.device.store.read { tx in try RestoreAccessLoss.withheldChangeCount(tx) }
        #expect(count == 2)

        // A later backup has the project of before the sharing: now there is a proof.
        setup.restore("generation-5")
        await setup.sync()
        #expect(try await setup.present(OwnerSetup.contents.union(["offline"])).count == OwnerSetup.contents.count + 1)
        #expect(try await setup.outbox().isEmpty)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(Set(queued).isSubset(of: setup.sent(after: requests).map { OpID($0.id) }))
        #expect(try await setup.metadata(key) == nil)
    }

    @Test("A crash keeps the project either in its place or aside, never neither", arguments: [false, true])
    func crash(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        let before = try await setup.device.registerValues()
        // Without memberships in the first answer, the next one moves the project aside.
        setup.restore(memberships: nil)
        await setup.sync(exchanges: 1)
        #expect(try await setup.present() == OwnerSetup.contents)
        setup.server.update { $0.membershipObjects = [] }

        for step in [WriteStep.serverRowsWritten, .serverPurgesApplied, .serverCursorAdvanced] {
            setup.device.crash(at: step)
            await setup.sync(exchanges: 1)
            #expect(try await setup.present() == OwnerSetup.contents)
            #expect(try await setup.restored().withheld.isEmpty)
        }
        await setup.sync(exchanges: 1)
        #expect(try await setup.present().isEmpty)
        #expect(try await setup.restored().withheld["reno"]?.parts.count == 1)

        for step in [WriteStep.serverRowsWritten, .serverCursorAdvanced] {
            setup.device.crash(at: step)
            await setup.sync()
            #expect(try await setup.present().isEmpty)
            #expect(try await setup.restored().withheld["reno"]?.parts.count == 1)
        }
        await setup.sync()
        #expect(try await setup.device.registerValues() == before)
    }

    @Test("While the restored server lists no memberships, the project is shown and nothing of it is sent")
    func membershipsLater() async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.edit("chore", .title, JSONCoding.encode("Chore, edited"))
        setup.restore(memberships: nil)
        let requests = setup.server.requests.count

        await setup.sync()
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(setup.server.values("task", "chore")["title"] == .string("Chore, edited"))
        #expect(try await setup.notice() == nil)

        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(try await setup.outbox().isEmpty)
    }

    @Test(
        "Unsent moves: each item stays where the server last had it, and nothing is sent early",
        arguments: [false, true])
    func unsentMoves(isProven: Bool) async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("chore", .projectID, JSONCoding.encode("reno"))
        try await setup.device.edit("open", .projectID, JSONCoding.encode("home"))
        if isProven {
            setup.restore()
        } else {
            setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
            setup.server.update { $0.membershipObjects = [] }
        }
        let requests = setup.server.requests.count
        await setup.sync(exchanges: 1)
        #expect(try await setup.present(["chore", "open"]) == ["chore"])
        #expect(try await setup.device.store.task("chore")?.projectID == "home")

        await setup.sync()

        if isProven {
            #expect(try await setup.device.store.task("chore")?.projectID == "reno")
            #expect(try await setup.device.store.task("open")?.projectID == "home")
            #expect(setup.server.values("task", "chore")["project_id"] == .string("reno"))
            #expect(setup.server.values("task", "open")["project_id"] == .string("home"))
        } else {
            #expect(try await setup.device.store.task("chore")?.projectID == "home")
            #expect(setup.mentioned(after: requests).isEmpty)
            #expect(try await setup.restored().withheld["reno"]?.changes == 2)
        }
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("A task that a shortcut or the Watch still puts into the project waits with it")
    func newTaskMeanwhile() async throws {
        let setup = try await OwnerSetup()
        setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        try await setup.device.createTask("later", title: "Created later", projectID: "reno")
        try await setup.device.createTask("elsewhere", title: "Elsewhere", projectID: "home")

        let report = await setup.sync()
        #expect(report.outcome == .completed)
        #expect(setup.server.ids("task").isSuperset(of: ["elsewhere"]))
        #expect(!setup.server.ids("task").contains("later"))

        setup.restore("generation-3")
        await setup.sync()
        #expect(setup.server.values("task", "later")["project_id"] == .string("reno"))
        #expect(try await setup.outbox().isEmpty)
    }

    // MARK: - Listed again

    @Test("Listed as this account's shared project again, it comes back; under another owner only theirs is shown")
    func listedAgain() async throws {
        for owner in ["account-a", "account-b"] {
            let setup = try await OwnerSetup()
            try await setup.device.edit("new", .title, JSONCoding.encode("Edited offline"))
            let shared = setup.server.backup()
            setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
            setup.server.update { $0.membershipObjects = [] }
            await setup.sync()
            #expect(try await setup.present().isEmpty)
            let requests = setup.server.requests.count

            setup.server.restore(shared, generation: "generation-3")
            let isOwner = owner == "account-a"
            setup.server.update {
                $0.membershipObjects = [OwnerSetup.membership(role: isOwner ? "owner" : "editor", owner: owner)]
            }
            await setup.sync()
            await setup.sync()

            if isOwner {
                #expect(try await setup.present() == OwnerSetup.contents)
                #expect(setup.server.values("task", "new")["title"] == .string("Edited offline"))
                #expect(try await setup.outbox().isEmpty)
                #expect(try await setup.notice() == nil)
            } else {
                #expect(try await setup.present(["reno", "theirs"]) == ["reno", "theirs"])
                #expect(setup.mentioned(after: requests).isEmpty)
                #expect(try await setup.restored().withheld["reno"]?.changes == 1)
                #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
            }
        }
    }

    @Test("A project that came back as personal is not published by a later restore that shares it again")
    func sharedByLaterRestore() async throws {
        let setup = try await OwnerSetup()
        let shared = setup.server.backup()
        setup.restore()
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        try await setup.device.edit("open", .title, JSONCoding.encode("Private again"))
        await setup.sync()
        let requests = setup.server.requests.count

        setup.server.restore(shared, generation: "generation-3")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        for _ in 0..<3 { await setup.sync() }

        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(setup.server.values("task", "open")["title"] != .string("Private again"))
        #expect(try await setup.present().isEmpty)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)

        // The account shares a project itself, without a restore: nothing is held back.
        let other = try await OwnerSetup()
        other.restore()
        await other.sync()
        other.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        await other.sync()
        #expect(try await other.present() == OwnerSetup.contents)
        #expect(try await other.restored() == RestoredProjects())
    }

    // MARK: - Projects of others

    @Test("A former member's project goes, and nothing of it is ever sent", arguments: [false, true])
    func formerMember(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await setup.sync()
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
        try await setup.device.edit("chore", .projectID, JSONCoding.encode("reno"))
        setup.restore()
        let requests = setup.server.requests.count

        await setup.sync()
        await setup.sync()

        #expect(try await setup.present(OwnerSetup.contents.union(["offline"])).isEmpty)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        #expect(try await setup.device.store.task("chore")?.projectID == "home")
        #expect(try await setup.restored() == RestoredProjects())
        let notice = try #require(try await setup.notice())
        #expect(notice.hasRemovedProjects)
        #expect(!notice.hasUnconfirmedOwnership)
    }

    @Test("One restore can take both kinds, and one notice says so")
    func bothKinds() async throws {
        let setup = try await OwnerSetup(asks: false)
        setup.server.write("project", "club", "name", .string("Club"), ts: 60)
        setup.server.update {
            $0.membershipObjects = [
                OwnerSetup.membership(), OwnerSetup.membership("club", role: "editor", owner: "account-b"),
            ]
        }
        await setup.sync()
        setup.restore()

        await setup.sync()

        let notice = try #require(try await setup.notice())
        #expect(notice.hasRemovedProjects)
        #expect(notice.hasUnconfirmedOwnership)
        #expect(try await setup.device.project("club") == nil)
        #expect(Set(try await setup.restored().withheld.keys) == ["reno"])
        try await setup.device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }
        #expect(try await setup.notice() == nil)
        #expect(Set(try await setup.restored().withheld.keys) == ["reno"])
    }

    @Test("The recorded account decides whose role it was")
    func anotherAccount() async throws {
        let setup = try await OwnerSetup()
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data("account-b".utf8), for: StoreScopeEvidence.accountUserIDKey)
        }
        setup.restore()
        let requests = setup.server.requests.count

        await setup.sync()

        #expect(try await setup.present().isEmpty)
        #expect(try await setup.restored() == RestoredProjects())
        #expect(setup.mentioned(after: requests).isEmpty)
    }

    // MARK: - An account that encrypts

    @Test("An account that encrypts keeps the project aside, asks nothing and sends nothing of it")
    func encrypted() async throws {
        let setup = try await OwnerSetup()
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey)
        }
        setup.restore()
        let requests = setup.server.requests.count
        let reads = setup.server.reads.count

        for _ in 0..<2 { await setup.sync() }

        #expect(setup.server.reads.count == reads)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.present().isEmpty)
        #expect(try await setup.restored().withheld["reno"]?.parts.count == 1)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
    }

    // MARK: - What a proof needs later

    @Test("The anchors are read once for the account's own shared projects, and only those are kept")
    func anchors() async throws {
        let setup = try await OwnerSetup(asks: false)
        #expect(try await setup.anchors() == nil)

        // An account that shared before this version: the next run reads them.
        let reading = OwnerSetup(copying: setup, asks: true)
        await reading.sync()
        let created = try #require(setup.server.opID("project", "reno", "created_at"))
        #expect(
            try await setup.anchors() == ProjectAnchors(generation: "generation-1", operations: ["reno": [created]]))
        let reads = setup.server.reads
        #expect(reads == ["history reno"])
        await reading.sync()
        #expect(setup.server.reads == reads)

        setup.server.write("project", "club", "name", .string("Club"), ts: 60)
        setup.server.write("project", "club", "created_at", .number(1), ts: 60)
        setup.server.update {
            $0.membershipObjects = [
                OwnerSetup.membership(role: "editor", owner: "account-b"), OwnerSetup.membership("club"),
            ]
        }
        await reading.sync()
        #expect(try await setup.anchors()?.operations.keys.sorted() == ["club"])
        #expect(setup.server.reads == reads + ["history club"])
    }

    @Test("Anchors that may come from a restored server are not kept")
    func anchorsFromRestoredServer() async throws {
        let setup = try await OwnerSetup(asks: false)
        var source = Source(server: setup.server)
        source.afterHistory = {
            guard setup.server.backup().generation == "generation-1" else { return }
            setup.server.restore(setup.server.backup(), generation: "generation-2")
        }

        await setup.sync(ownership: source)

        // Read again under the generation the server has now.
        #expect(try await setup.anchors()?.generation == "generation-2")
        #expect(setup.server.reads == ["history reno", "history reno"])
    }

    @Test("A history that cannot be read keeps nothing and does not disturb the sync")
    func unreadableAnchors() async throws {
        for error in [AppError.offline, .contract(), .rateLimited(retryAfter: 5)] {
            let setup = try await OwnerSetup(asks: false)
            setup.server.update { $0.readFaults = [error] }
            let report = await OwnerSetup(copying: setup, asks: true).sync()
            #expect(report.outcome == .completed)
            #expect(try await setup.anchors() == nil)
        }
    }

    // MARK: - What is stored

    @Test("The decision is stored without content; the content only in the account's own store")
    func storesNoContent() async throws {
        let setup = try await OwnerSetup(asks: false)
        setup.restore()
        await setup.sync()

        for key in [RestoredProjects.key, RestoreAccessLoss.key, RestoreAccessGuard.key] {
            let text = String(decoding: try #require(try await setup.metadata(key)), as: UTF8.self)
            for content in ["Step", "Plan", "Remark", "Paper", "Phase"] { #expect(!text.contains(content), "\(key)") }
        }
    }

    @Test("A record that cannot be read stops the sync instead of sending anything")
    func damagedRecord() async throws {
        let setup = try await OwnerSetup(asks: false)
        setup.restore()
        await setup.sync()
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data("{".utf8), for: RestoredProjects.key)
        }
        let requests = setup.server.requests.count

        let report = await setup.sync()

        #expect(report.outcome == .localStoreFailure)
        #expect(setup.server.requests.count == requests)
    }

    @Test("Content that cannot be read stays aside, although there is a proof")
    func damagedContent() async throws {
        let setup = try await OwnerSetup()
        setup.restore()
        await setup.sync(exchanges: 1)
        let key = try #require(try await setup.restored().withheld["reno"]?.parts.first)
        try await setup.device.store.write { tx in try tx.setSyncMetadata(Data("{".utf8), for: key) }
        let requests = setup.server.requests.count

        await setup.sync()

        #expect(try await setup.present().isEmpty)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(try await setup.metadata(key) == Data("{".utf8))
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
    }
}
