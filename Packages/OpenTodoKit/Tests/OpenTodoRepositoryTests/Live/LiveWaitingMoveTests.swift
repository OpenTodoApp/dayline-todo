#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a task is moved between two private projects while the device is offline, and one of
/// them is shared before the move is sent. A request of an encrypted account goes whole or not at
/// all, so the move would hold back every other change for good. The user can review and discard it,
/// as long as it never left this device. Through the app's own encrypted session, like the rest of
/// the suite.
extension LiveEncryptedProjectMoveTests {
    /// Where the server has the task `loose`, which the user moves to Home.
    enum Origin: String, CaseIterable, Sendable {
        /// In the Inbox, and the server's log names no project at all.
        case unfiled
        case inbox
        case garden

        var project: ProjectID? { self == .garden ? "garden" : nil }
    }

    // MARK: - Setup

    /// Adds the private projects Home and Garden and the private task `loose`, all sealed.
    private func setUp(_ kind: StoreKind, looseIn project: JSONValue?) async throws -> Setup {
        let s = try await setUp(kind)
        for (index, id) in ["home", "garden"].enumerated() {
            let name = SyncOp(
                id: "op", entity: "project", entityId: id, field: "name", value: .null, ts: 1, device: "other-device")
            s.server.write(
                "project", id, "name", .string(try s.content.seal(id.capitalized, for: name, format: .v1)), ts: 1)
            s.server.write("project", id, "position", .number(Double(index + 3)), ts: 1)
        }
        s.server.write("task", "loose", "created_at", .number(1_773_000_000_000), ts: 5)
        let title = try s.content.seal("Loose ends", for: Self.title(of: "loose"), format: .v1)
        s.server.write("task", "loose", "title", .string(title), ts: 5)
        if let project { s.server.write("task", "loose", "project_id", project, ts: 5) }
        await s.repository.refresh()
        try #require(try await s.h.task("loose")?.title == "Loose ends")
        return s
    }

    private func setUp(_ kind: StoreKind, _ origin: Origin) async throws -> Setup {
        switch origin {
        case .unfiled: try await setUp(kind, looseIn: nil)
        case .inbox: try await setUp(kind, looseIn: .null)
        case .garden: try await setUp(kind, looseIn: .string("garden"))
        }
    }

    /// Another device of the account shares Home. Like OpenTodo, the server refuses to move a task
    /// into or out of it from now on.
    private func shareHome(on server: FakeServer) {
        let isInHome = server.task("loose")?["project_id"] == .string("home")
        server.update {
            $0.memberships =
                ["loft", "renovation"].map { Self.membership($0, owner: "u-alex") }
                + [Self.membership("home", owner: "u-me", role: "owner")]
            $0.refuse = { op in
                guard op.entityId == "loose", op.field == "project_id" else { return nil }
                return (op.value == .string("home")) == isInHome ? nil : "scope_change"
            }
        }
    }

    private func moveLoose(to project: ProjectID?, _ s: Setup) async throws -> Command {
        let task = try #require(try await s.h.task("loose"))
        let command = try #require(Command.move(task, toProject: project))
        try await s.repository.perform(command)
        return command
    }

    private func rename(_ id: TaskID, to title: String, _ s: Setup) async throws {
        let task = try #require(try await s.h.task(id))
        let changes = TaskChanges(title: FieldChange(old: task.title, new: title))
        try await s.repository.perform(.update(id: .generate(), taskID: id, changes: changes))
    }

    /// Changes that have nothing to do with the move: a private title, and one the user may write
    /// into a shared project. The second one makes the session pull before it sends.
    private func editOthers(_ s: Setup) async throws {
        try await rename("errand", to: "Book the dentist soon", s)
        try await rename("theirs", to: "Paint it blue", s)
    }

    private func setNetwork(_ isUp: Bool, _ s: Setup) {
        s.server.update { $0.network = isUp ? .up : .offline }
    }

    private func outbox(_ s: Setup) async throws -> Set<String> {
        Set(try await s.h.outbox().map { "\($0.entity.id).\($0.field)" })
    }

    private func sent(_ s: Setup) -> [SyncOp] { s.wire.uploads.flatMap(\.ops) }

    private func content(_ offer: BlockedEditRecovery.GroupOffer, _ s: Setup) async throws
        -> BlockedGroupReview
    {
        try #require(try await s.unlocking.reviewBlockedGroup(offer.id))
    }

    /// The changes of ``editOthers(_:)`` arrived, the private one sealed.
    private func expectOthersArrived(_ s: Setup) throws {
        #expect(s.server.task("theirs")?["title"] == .string("Paint it blue"))
        let ops = sent(s).filter { $0.entityId == "errand" && $0.field == "title" }
        #expect(!ops.isEmpty)
        try expectSealed(ops, as: "Book the dentist soon", s)
    }

    private func expectSealed(_ ops: [SyncOp], as title: String, _ s: Setup) throws {
        for op in ops {
            guard case .string(let text) = op.value else {
                Issue.record("not a text")
                continue
            }
            #expect(text.hasPrefix("enc:v1:"))
            #expect(try s.content.open(text, for: op) == title)
        }
    }

    // MARK: - Tests

    @Test(
        "A move into a project shared meanwhile can be discarded after a restart, and the rest is sent",
        arguments: Origin.allCases, StoreKind.allCases)
    func projectSharedWhileWaiting(origin: Origin, kind: StoreKind) async throws {
        let first = try await setUp(kind, origin)
        setNetwork(false, first)
        _ = try await moveLoose(to: "home", first)
        try await rename("loose", to: "Loose ends, sorted", first)
        try await editOthers(first)
        await first.repository.refresh()
        shareHome(on: first.server)
        setNetwork(true, first)

        // Nothing is sent, dropped or decided on its own, however often Dayline tries.
        let waiting: Set = [
            "loose.project_id", "loose.section_id", "loose.parent_id", "loose.title", "errand.title", "theirs.title",
        ]
        await first.repository.refresh()
        let s = try await open(first.h, first.wire)
        for _ in 0..<2 { await s.repository.refresh() }
        #expect(sent(s).isEmpty)
        #expect(try await outbox(s) == waiting)
        #expect(try await s.h.task("loose")?.projectID == "home")

        // The review shows the move alone, and what the task goes back to.
        let offer = try #require(s.unlocking.recovery.currentGroup)
        #expect(offer.group.isShared && offer.group.reason == .sharingNotApproved)
        let review = try await content(offer, s)
        let items = review.edits.flatMap(\.items)
        #expect(items.count == 1 && items.first?.name == "Loose ends, sorted" && items.first?.isRemoved == false)
        let moved = try #require(items.first?.changes.first { $0.field == .project })
        #expect(moved.value == .text("Home"))
        #expect(moved.restored == (origin == .garden ? .text("Garden") : .none))
        #expect(!items.flatMap { $0.changes + $0.details }.contains { $0.field == .title })
        #expect(try await outbox(s) == waiting)

        #expect(try await s.unlocking.discardBlockedGroup(offer.id))
        #expect(sent(s).isEmpty)
        #expect(try await outbox(s) == ["loose.title", "errand.title", "theirs.title"])
        #expect(try await s.h.task("loose")?.projectID == origin.project)

        await s.repository.refresh()
        #expect(try await s.h.outbox().isEmpty)
        #expect(s.unlocking.recovery.currentGroup == nil)
        try expectOthersArrived(s)

        // The task still belongs to the account alone. Later changes of it are sent, sealed.
        try expectSealed(sent(s).filter { $0.entityId == "loose" }, as: "Loose ends, sorted", s)
        try await rename("loose", to: "Loose ends, done", s)
        await s.repository.refresh()
        let last = try #require(s.wire.uploads.last).ops
        #expect(last.map(\.entityId) == ["loose"] && last.map(\.field) == ["title"])
        try expectSealed(last, as: "Loose ends, done", s)
        let uploads = s.wire.uploads.count
        let again = try await open(s.h, s.wire)
        await again.repository.refresh()
        #expect(s.wire.uploads.count == uploads)
        #expect(try await again.h.task("loose")?.projectID == origin.project)
        #expect(!sent(s).contains { ["project_id", "section_id", "parent_id"].contains($0.field) })
        #expect(!s.server.syncCalls.contains { $0.rawBody.contains("Loose ends") || $0.rawBody.contains("dentist") })
    }

    @Test(
        "A private title typed after a move out of a project shared meanwhile never reaches its members",
        arguments: StoreKind.allCases)
    func ownProjectSharedWhileWaiting(kind: StoreKind) async throws {
        let s = try await setUp(kind, looseIn: .string("home"))
        setNetwork(false, s)
        _ = try await moveLoose(to: "garden", s)
        try await rename("loose", to: "Surprise party", s)
        try await editOthers(s)
        shareHome(on: s.server)
        setNetwork(true, s)

        for _ in 0..<2 { await s.repository.refresh() }
        #expect(sent(s).isEmpty)
        let move = try #require(s.unlocking.recovery.currentGroup)
        #expect(try await s.unlocking.discardBlockedGroup(move.id))
        #expect(try await s.h.task("loose")?.projectID == "home")

        // Home is shared, and nobody approved the title for it. It gets a review of its own.
        await s.repository.refresh()
        #expect(sent(s).isEmpty)
        let title = try #require(s.unlocking.recovery.currentGroup)
        #expect(try await content(title, s).edits.flatMap(\.items).flatMap(\.changes).map(\.field) == [.title])
        #expect(try await s.unlocking.discardBlockedGroup(title.id))
        await s.repository.refresh()
        try expectOthersArrived(s)
        #expect(try await s.h.outbox().isEmpty)
        #expect(!sent(s).contains { $0.entityId == "loose" })
        #expect(!s.server.syncCalls.contains { $0.rawBody.contains("Surprise") })
    }

    @Test("A subtask made after the move gets a review of its own", arguments: StoreKind.allCases)
    func subtaskOfWaitingMove(kind: StoreKind) async throws {
        let s = try await setUp(kind, .garden)
        setNetwork(false, s)
        _ = try await moveLoose(to: "home", s)
        let subtask = TaskItem(
            id: "knot", title: "Tie the knot", projectID: "home", parentID: "loose", createdAt: s.h.clock.now)
        try await s.repository.perform(.create(id: .generate(), task: subtask))
        try await editOthers(s)
        shareHome(on: s.server)
        setNetwork(true, s)

        for _ in 0..<2 { await s.repository.refresh() }
        let move = try #require(s.unlocking.recovery.currentGroup)
        #expect(try await content(move, s).edits.flatMap(\.items).allSatisfy { $0.name == "Loose ends" })
        #expect(try await s.unlocking.discardBlockedGroup(move.id))
        #expect(try await s.h.task("knot")?.title == "Tie the knot")

        await s.repository.refresh()
        #expect(sent(s).isEmpty)
        let created = try #require(s.unlocking.recovery.currentGroup)
        let item = try #require(try await content(created, s).edits.flatMap(\.items).first)
        #expect(item.isRemoved && item.changes.contains { $0.value == .text("Tie the knot") })
        #expect(try await s.unlocking.discardBlockedGroup(created.id))
        #expect(try await s.h.task("knot") == nil)
        await s.repository.refresh()
        try expectOthersArrived(s)
        #expect(try await s.h.outbox().isEmpty)
        #expect(!sent(s).contains { $0.entityId == "knot" || $0.entityId == "loose" })
    }

    /// The server never sends a device its own changes back. So nothing shows here whether the task is
    /// in the shared project by now, and taking the move back could hide that it is.
    @Test(
        "A move that may have reached the server is never offered",
        arguments: Origin.allCases.flatMap { [($0, false), ($0, true)] }, StoreKind.allCases)
    func sentBeforeSharing(attempt: (origin: Origin, arrived: Bool), kind: StoreKind) async throws {
        let s = try await setUp(kind, attempt.origin)
        _ = try await moveLoose(to: "home", s)
        s.wire.fail(attempt.arrived ? .answerLost : .connectionLost)
        await s.repository.refresh()
        s.wire.fail(nil)
        let uploads = s.wire.uploads.count
        try #require(uploads > 0 && sent(s).contains { $0.field == "project_id" })
        try await editOthers(s)
        shareHome(on: s.server)

        let reopened = try await open(s.h, s.wire)
        for _ in 0..<2 { await reopened.repository.refresh() }
        #expect(s.wire.uploads.count == uploads)
        #expect(reopened.unlocking.recovery.currentGroup == nil)
        #expect(try await outbox(s).isSuperset(of: ["loose.project_id", "errand.title", "theirs.title"]))
        #expect(try await s.h.task("loose")?.projectID == "home")
    }

    /// Nothing says whether a version without the record sent it.
    @Test("A move an earlier version tried to send is never offered", arguments: Origin.allCases, StoreKind.allCases)
    func plannedByEarlierVersion(origin: Origin, kind: StoreKind) async throws {
        let s = try await setUp(kind, origin)
        setNetwork(false, s)
        _ = try await moveLoose(to: "home", s)
        try await editOthers(s)
        shareHome(on: s.server)
        try await s.h.store.write { tx in
            try tx.markOpsSent(tx.pendingOps(.all, limit: nil).map(\.id))
        }
        setNetwork(true, s)
        for _ in 0..<2 { await s.repository.refresh() }
        #expect(sent(s).isEmpty)
        #expect(s.unlocking.recovery.currentGroup == nil)
        #expect(try await outbox(s).contains("loose.project_id"))
    }

    @Test(
        "After a restore the review is made anew, and the restored server never gets the move",
        arguments: StoreKind.allCases)
    func restoredWhileWaiting(kind: StoreKind) async throws {
        let s = try await setUp(kind, .garden)
        setNetwork(false, s)
        _ = try await moveLoose(to: "home", s)
        try await editOthers(s)
        shareHome(on: s.server)
        setNetwork(true, s)
        for _ in 0..<2 { await s.repository.refresh() }
        let before = try #require(s.unlocking.recovery.currentGroup)

        s.server.update { $0.generation = "restored" }
        for _ in 0..<2 { await s.repository.refresh() }
        #expect(sent(s).isEmpty)
        #expect(try await !s.unlocking.discardBlockedGroup(before.id))
        #expect(try await outbox(s).contains("loose.project_id"))

        let offer = try #require(s.unlocking.recovery.currentGroup)
        #expect(try await s.unlocking.discardBlockedGroup(offer.id))
        #expect(try await s.h.task("loose")?.projectID == "garden")
        // A restore also ends the approval of the shared title. That one had a review before.
        await s.repository.refresh()
        let shared = try #require(s.unlocking.recovery.current)
        #expect(try await s.unlocking.discardBlockedEdit(shared.id))
        for _ in 0..<2 { await s.repository.refresh() }
        #expect(try await s.h.outbox().isEmpty)
        #expect(s.server.task("theirs")?["title"] == .string("Paint"))
        // The stored title goes out once more as well, with its older clock.
        let titles = sent(s).filter { $0.entityId == "errand" && $0.field == "title" }
        try expectSealed([try #require(titles.max { $0.ts < $1.ts })], as: "Book the dentist soon", s)
        #expect(!sent(s).contains { $0.entityId == "loose" && $0.value == .string("home") })
        #expect(s.server.task("loose")?["project_id"] == .string("garden"))
        #expect(!s.server.syncCalls.contains { $0.rawBody.contains("Loose ends") || $0.rawBody.contains("dentist") })
    }
}
#endif
