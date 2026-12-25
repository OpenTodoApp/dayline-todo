import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing

@testable import OpenTodoSync

/// A project of somebody else that has another owner after a server restore, under the same IDs
/// (issue #81): what the sync keeps to tell the two apart, and what it does not send. How waiting
/// changes are refused is in `LiveRestoreFormerMemberActionTests`. Synthetic data only.
@Suite("Somebody else's project under another owner after a server restore (issue #81)")
struct FormerSharesTests {
    /// The tasks of `reno` on this device.
    private static let tasks: Set<String> = ["open", "child", "old", "new", "theirs"]

    /// ``OwnerSetup``, with `reno` shared by `owner` and this account as its editor.
    private func makeMember(owner: String? = "account-b", sqlite: Bool = false) async throws -> OwnerSetup {
        let setup = try await OwnerSetup(sqlite: sqlite)
        list(owner, on: setup)
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        return setup
    }

    /// - Parameter owner: `nil` for a listing that doesn't name one.
    private func list(_ owner: String?, on setup: OwnerSetup) {
        var entry: [String: JSONValue] = ["projectId": .string("reno"), "role": .string("editor")]
        entry["ownerId"] = owner.map { .string($0) }
        setup.server.update { $0.membershipObjects = [.object(entry)] }
    }

    /// The restored server has what another device sent it: `reno`, its task `open` and an older title.
    private func restore(_ setup: OwnerSetup, generation: String = "generation-2", copied: Bool = true) {
        setup.server.restore(FakeSyncServer.State(), generation: generation)
        setup.server.update { $0.membershipObjects = [] }
        guard copied else { return }
        copy(setup)
    }

    private func copy(_ setup: OwnerSetup) {
        setup.server.write("project", "reno", "name", .string("Plan"), ts: 2, device: "device-of-c")
        setup.server.write("task", "open", "title", .string("Step open"), ts: 3, device: "device-of-c")
        setup.server.write("task", "open", "project_id", .string("reno"), ts: 3, device: "device-of-c")
    }

    private func shares(_ setup: OwnerSetup) async throws -> FormerShares {
        try await setup.device.store.read { try FormerShares.read($0) }
    }

    private func marks(_ setup: OwnerSetup) async throws -> [TaskID: String] {
        try await setup.device.store.read { try WithheldTasks.marks(in: $0) }
    }

    /// Which shared projects are listed when.
    enum Listing: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case withTheRestore, afterIt, afterALaterRestore
        /// The first answers list no memberships at all.
        case unknownAtFirst
        var testDescription: String { rawValue }
    }

    private func bringUnderAnother(_ setup: OwnerSetup, _ listing: Listing, owner: String? = "account-c") async throws {
        let isCopied = listing == .withTheRestore || listing == .unknownAtFirst
        restore(setup, copied: isCopied)
        if listing == .unknownAtFirst { setup.server.update { $0.membershipObjects = nil } }
        if listing != .withTheRestore {
            await setup.sync()
            #expect(try await setup.present().isEmpty == !isCopied)
        }
        if listing == .afterALaterRestore {
            restore(setup, generation: "generation-3", copied: false)
            await setup.sync()
            #expect(try await setup.present().isEmpty)
        }
        // The server sends the content with the access.
        if !isCopied { copy(setup) }
        list(owner, on: setup)
        await setup.sync()
    }

    // MARK: - Telling them apart

    @Test(
        "Under another owner the earlier tasks' IDs have a mark, and nothing else has one",
        arguments: Listing.allCases, [1_000, 1])
    func anotherOwner(listing: Listing, pageSize: Int) async throws {
        let setup = try await makeMember(sqlite: pageSize == 1)
        setup.server.update { $0.pageSize = pageSize }
        #expect(try await shares(setup) == FormerShares())
        try await bringUnderAnother(setup, listing)

        let marks = try await marks(setup)
        #expect(Set(marks.keys.map(\.rawValue)) == Self.tasks)
        #expect(Set(marks.values).count == 1)
        #expect(try await shares(setup).shares.isEmpty)
        // Neither more syncs nor a relaunch change it, and a new task of that owner has none.
        setup.server.write("task", "fresh", "title", .string("Step fresh"), ts: 60, device: "device-of-c")
        setup.server.write("task", "fresh", "project_id", .string("reno"), ts: 60, device: "device-of-c")
        for _ in 0..<2 { await setup.sync() }
        #expect(try await self.marks(setup) == marks)
        #expect(try await setup.device.store.task("fresh") != nil)
        // Only what is in the store is shown with it.
        let namesakes = try await setup.device.store.read { try WithheldTasks.namesakes(in: $0) }
        #expect(Set(namesakes.keys) == ["open"])
    }

    /// What an open screen and the text typed there compare (``WithheldTasks/keys(of:in:)``).
    @Test("The keys of the earlier tasks' IDs change with the owner and nothing else", arguments: [false, true])
    func keys(sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        let keys = { (task: TaskID) in try await setup.device.store.read { try WithheldTasks.keys(of: task, in: $0) } }
        #expect(try await keys("open").isEmpty)
        try await bringUnderAnother(setup, .afterIt)
        let second = try await keys("open")
        #expect(second.count == 1)
        for task in Self.tasks { #expect(try await keys(TaskID(task)) == second, "\(task)") }
        for task in ["chore", "stranger", "reno"] as [TaskID] { #expect(try await keys(task).isEmpty, "\(task)") }

        // Another restore, first under the same owner and then under a third one.
        for (generation, owner) in [("generation-3", "account-c"), ("generation-4", "account-d")] {
            restore(setup, generation: generation)
            list(owner, on: setup)
            await setup.sync()
            await setup.sync()
            #expect(try await setup.device.store.task("open") != nil)
            #expect(try await keys("open").count == 1)
            #expect(try await (keys("open") == second) == (owner == "account-c"), "\(owner)")
        }
    }

    @Test("Under the same owner nothing has a mark", arguments: Listing.allCases)
    func sameOwner(listing: Listing) async throws {
        let setup = try await makeMember()
        try await bringUnderAnother(setup, listing, owner: "account-b")
        #expect(try await marks(setup).isEmpty)
        #expect(try await setup.metadata(FormerShares.key) == nil)
    }

    /// Nothing is removed then: only the waiting changes from outside the app are refused.
    @Test("An owner that was or is not named is not taken for the same one", arguments: [true, false])
    func unknownOwner(before: Bool) async throws {
        let setup = try await makeMember(owner: before ? "account-b" : nil)
        try await setup.device.edit("theirs", .title, JSONCoding.encode("Not sent yet"))
        restore(setup)
        list(before ? nil : "account-b", on: setup)
        await setup.sync()
        #expect(Set(try await marks(setup).keys.map(\.rawValue)) == Self.tasks)
        #expect(try await setup.device.store.task("theirs")?.title == "Not sent yet")
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("An owner that changes without a restore changes nothing", arguments: [false, true])
    func transfer(endsAccess: Bool) async throws {
        let setup = try await makeMember()
        if endsAccess {
            setup.server.update { $0.membershipObjects = [] }
            await setup.sync()
            #expect(try await setup.device.store.task("open") == nil)
            #expect(try await shares(setup).shares["reno"]?.isRestored == false)
        }
        list("account-c", on: setup)
        await setup.sync()
        #expect(try await marks(setup).isEmpty)
        #expect(try await setup.metadata(FormerShares.key) == nil)

        // The owner that counts for the next restore is the last one.
        restore(setup)
        list("account-c", on: setup)
        await setup.sync()
        #expect(try await marks(setup).isEmpty)
    }

    @Test("Every further owner has another mark, and the same one keeps it")
    func furtherOwners() async throws {
        let setup = try await makeMember()
        var seen: [String: String] = [:]
        for (index, owner) in ["account-c", "account-c", "account-d", "account-b", "account-c"].enumerated() {
            restore(setup, generation: "generation-\(index + 2)", copied: index.isMultiple(of: 2))
            if index.isMultiple(of: 2) { await setup.sync() }
            copy(setup)
            list(owner, on: setup)
            await setup.sync()
            let mark = try #require(try await marks(setup)["open"])
            if let earlier = seen[owner] { #expect(mark == earlier, "\(owner)") }
            #expect(seen.filter { $0.value == mark }.keys.allSatisfy { $0 == owner })
            seen[owner] = mark
        }
        #expect(seen.count == 3)
    }

    @Test("What is kept is IDs and a hash: no account, name or title")
    func whatIsKept() async throws {
        let setup = try await makeMember()
        restore(setup)
        await setup.sync()
        let open = try #require(try await setup.metadata(FormerShares.key))
        #expect(try await shares(setup).shares["reno"]?.tasks == Self.tasks)
        list("account-c", on: setup)
        await setup.sync()
        let decided = try #require(try await setup.metadata(FormerShares.key))
        let remembered = try JSONCoding.encode(await mark(setup))
        #expect(String(decoding: remembered, as: UTF8.self).contains("reno"))
        for text in [open, decided, remembered].map({ String(decoding: $0, as: UTF8.self) }) {
            for word in ["account-", "Step", "Plan", "Remark", "paper", "phase"] {
                #expect(!text.contains(word), "\(word)")
            }
        }
    }

    @Test("A record that cannot be read stops the sync and the comparison")
    func damaged() async throws {
        let setup = try await makeMember()
        try await bringUnderAnother(setup, .afterIt)
        try await setup.device.store.write { try $0.setSyncMetadata(Data("[".utf8), for: FormerShares.key) }
        let damaged = LocalStoreError.corruptValue("sync_meta.\(FormerShares.key)")
        await #expect(throws: damaged) { try await marks(setup) }
        await #expect(throws: damaged) { try await mark(setup) }
        await #expect(throws: damaged) { try await protected(since: .init(), on: setup) }
        await setup.sync()
        #expect(try await setup.metadata(FormerShares.key) == Data("[".utf8), "Not started again without the marks")
    }

    // MARK: - Answers that arrive late

    /// Another engine on the same store is done with `meanwhile` before this one gets its answer
    /// (``SyncEngine``, "An overtaken answer").
    private func syncOvertaken(_ setup: OwnerSetup, meanwhile: @escaping @Sendable () async throws -> Void) async {
        let late = OvertakenTransport(setup.server, answers: .before, meanwhile: meanwhile)
        await setup.device.engine(late, configuration: .tests).sync()
    }

    /// Nothing in the log says that the project has another owner now: both answers have the same cursor.
    @Test("A late answer that names the former owner doesn't make the project another one", arguments: [false, true])
    func lateFormerOwner(sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        await syncOvertaken(setup) { () async throws -> Void in
            list("account-c", on: setup)
            await setup.sync()
        }
        restore(setup)
        list("account-c", on: setup)
        await setup.sync()
        #expect(try await marks(setup).isEmpty)
        #expect(try await setup.device.store.task("theirs") != nil)
    }

    @Test(
        "What is kept of a project whose access ended outlasts a late answer that lists it",
        arguments: [false, true])
    func lateAccess(sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        await syncOvertaken(setup) { () async throws -> Void in
            setup.server.update { $0.membershipObjects = [] }
            await setup.sync()
            #expect(try await shares(setup).shares["reno"]?.tasks == Self.tasks)
        }
        #expect(try await shares(setup).shares["reno"]?.tasks == Self.tasks)

        restore(setup, copied: false)
        await setup.sync()
        copy(setup)
        list("account-c", on: setup)
        await setup.sync()
        #expect(Set(try await marks(setup).keys.map(\.rawValue)) == Self.tasks)
    }

    @Test("After a late answer from before the restore the other owner still gets nothing", arguments: [false, true])
    func lateFormerGeneration(sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        try await setup.device.edit("theirs", .title, JSONCoding.encode("Not sent yet"))
        let requests = setup.server.requests.count
        await syncOvertaken(setup) { () async throws -> Void in
            restore(setup)
            list("account-c", on: setup)
            await setup.sync()
        }
        await setup.sync()
        // The first request left before the restore.
        #expect(setup.mentioned(after: requests + 1).isEmpty)
        #expect(Set(try await marks(setup).keys.map(\.rawValue)) == Self.tasks)
        #expect(try await setup.present() == ["reno", "open"])
        #expect(try await setup.outbox().isEmpty)
    }

    // MARK: - What waits in the app

    /// What an open form or a step of the undo history remembers (``RestoreProtection/Mark``).
    private func mark(_ setup: OwnerSetup) async throws -> RestoreProtection.Mark {
        try await setup.device.store.read { try RestoreProtection.mark(in: $0) }
    }

    private func protected(
        since mark: RestoreProtection.Mark, retrying: Bool = false, on setup: OwnerSetup
    ) async throws -> Set<EntityRef> {
        try await setup.device.store.read {
            try retrying
                ? RestoreProtection.protectedEntities(retrying: mark, in: $0)
                : RestoreProtection.protectedEntities(since: mark, in: $0)
        }
    }

    /// The earlier project, with its tasks.
    private static let earlier = Set(tasks.map { EntityRef(kind: .task, id: $0) })
        .union([EntityRef(kind: .project, id: "reno")])

    @Test(
        "A change from before the other owner does not reach the project or a task it had, a newer one does",
        arguments: Listing.allCases, [false, true])
    func earlierChange(listing: Listing, sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        let old = try await mark(setup)
        #expect(try await protected(since: old, on: setup).isEmpty)
        try await bringUnderAnother(setup, listing)
        let new = try await mark(setup)

        for retrying in [false, true] {
            #expect(try await protected(since: old, retrying: retrying, on: setup) == Self.earlier)
            #expect(try await protected(since: .init(), retrying: retrying, on: setup) == Self.earlier)
            #expect(try await protected(since: new, retrying: retrying, on: setup).isEmpty)
        }
        #expect(new.keepsAside("reno", since: old))
        // A widget set to it before is not set to the other owner's project (issue #128).
        #expect(new.namesake(of: "reno") != nil)
        #expect(old.namesake(of: "reno") != new.namesake(of: "reno"))
        #expect(new.keepsAside("reno", since: .init()))
        #expect(!new.keepsAside("reno", since: new))
        #expect(!new.keepsAside("chore", since: old))
        // It is an ordinary shared project for the sync.
        #expect(try await setup.device.store.read { try RestoreProtection.protectedEntities(in: $0) }.isEmpty)
        for _ in 0..<2 { await setup.sync() }
        #expect(try await mark(setup) == new)
    }

    @Test(
        "Under the same owner, and after a transfer without a restore, an earlier change goes on",
        arguments: [false, true])
    func sameProject(isTransferred: Bool) async throws {
        let setup = try await makeMember()
        let old = try await mark(setup)
        if isTransferred {
            list("account-c", on: setup)
            await setup.sync()
        } else {
            try await bringUnderAnother(setup, .afterIt, owner: "account-b")
        }
        #expect(try await protected(since: old, on: setup).isEmpty)
        #expect(try await !mark(setup).keepsAside("reno", since: old))
    }

    @Test("After every further restore only a change for the owner who has it still reaches the project")
    func furtherChanges() async throws {
        let setup = try await makeMember()
        var made: [(owner: String, mark: RestoreProtection.Mark)] = [("account-b", try await mark(setup))]
        for (index, owner) in ["account-c", "account-c", "account-d", "account-c"].enumerated() {
            restore(setup, generation: "generation-\(index + 2)", copied: index.isMultiple(of: 2))
            if index.isMultiple(of: 2) { await setup.sync() }
            copy(setup)
            list(owner, on: setup)
            await setup.sync()
            let now = try await mark(setup)
            // Since the last time that another owner got it.
            let current = made.reversed().prefix { $0.owner == owner }.count
            for (position, change) in made.enumerated() {
                let isCurrent = position >= made.count - current
                #expect(now.keepsAside("reno", since: change.mark) == !isCurrent, "\(index) \(position)")
                let protected = try await protected(since: change.mark, on: setup)
                #expect(protected.contains(EntityRef(kind: .project, id: "reno")) == !isCurrent)
                #expect(protected.contains(EntityRef(kind: .task, id: "open")) == !isCurrent)
            }
            made.append((owner, now))
        }
    }

    @Test("A project without a task is told apart as well, until the account's own is back")
    func projectAlone() throws {
        let listed = try JSONDecoder().decode(
            SyncResponse.Membership.self,
            from: Data(#"{"projectId":"reno","role":"editor","ownerId":"account-c"}"#.utf8))
        var former = FormerShares()
        former.leave("reno", .init(owner: FormerShares.owner("account-b", of: "reno"), tasks: [], isRestored: false))
        former.restart()
        former.enter("reno", as: listed, generation: "generation-2")
        #expect(former.marks.isEmpty)
        #expect(former.entities(takenOverSince: nil) == [EntityRef(kind: .project, id: "reno")])
        let known = former.takeovers
        #expect(former.entities(takenOverSince: known).isEmpty)
        former.release("reno", tasks: [])
        #expect(former.entities(takenOverSince: nil).isEmpty)
        // It still counts, so that what comes later is new to a change that knew it.
        former.leave("den", .init(owner: nil, tasks: ["paint"], isRestored: true))
        former.enter("den", as: listed, generation: "generation-3")
        #expect(
            former.entities(takenOverSince: known) == [
                EntityRef(kind: .project, id: "den"), EntityRef(kind: .task, id: "paint"),
            ])
        // A change that knew others than these is of an unknown time.
        #expect(former.entities(takenOverSince: [.init(project: "x", mark: "y")]).count == 2)
    }

    /// A draft of Quick Add outlives an update of the app.
    @Test("What an earlier version stored can be read, and is older than every other owner")
    func earlierVersion() async throws {
        let setup = try await makeMember()
        try await bringUnderAnother(setup, .afterIt)
        let new = try await mark(setup)
        var stored = try #require(
            JSONSerialization.jsonObject(with: JSONCoding.encode(new)) as? [String: Any])
        #expect(stored.removeValue(forKey: "takeovers") != nil)
        let old = try JSONDecoder().decode(
            RestoreProtection.Mark.self, from: JSONSerialization.data(withJSONObject: stored))
        #expect(new.keepsAside("reno", since: old))
        #expect(try await protected(since: old, on: setup) == Self.earlier)

        let kept = try #require(try await setup.metadata(FormerShares.key))
        var record = try #require(JSONSerialization.jsonObject(with: kept) as? [String: Any])
        #expect(record.removeValue(forKey: "takeovers") != nil)
        let former = try JSONDecoder().decode(
            FormerShares.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(former.marks == (try await shares(setup)).marks)
        #expect(former.entities(takenOverSince: nil).isEmpty)
    }

    // MARK: - What is sent

    /// The same as when the first answer had not listed it: what the device had was the earlier
    /// owner's project.
    @Test(
        "The first answer lists it under another owner: the earlier copy goes, and nothing of it is sent",
        arguments: [false, true])
    func replacedAtOnce(sqlite: Bool) async throws {
        let setup = try await makeMember(sqlite: sqlite)
        try await setup.device.edit("open", .title, JSONCoding.encode("Not sent yet"))
        try await setup.device.createTask("draft", title: "Step draft", projectID: "reno")
        try await setup.device.edit("chore", .title, JSONCoding.encode("Private and not sent yet"))
        let requests = setup.server.requests.count
        restore(setup)
        list("account-c", on: setup)
        await setup.sync()

        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "draft" })
        #expect(setup.sent(after: requests).contains { $0.entityId == "chore" })
        #expect(try await setup.outbox().isEmpty)
        // The server's project is shown, with what it has.
        #expect(try await setup.present() == ["reno", "open"])
        #expect(try await setup.device.store.task("open")?.title == "Step open")
        #expect(try await setup.device.store.task("draft") == nil)
        // The project is listed, so there is no warning. What was not sent is counted.
        #expect(try await setup.notice() == nil)
        #expect(try await setup.device.store.read { try PurgedUnsentChanges.count($0) } > 0)

        // It is an ordinary shared project from then on.
        try await setup.device.edit("open", .title, JSONCoding.encode("A new title"))
        await setup.sync()
        #expect(setup.server.values("task", "open")["title"] == .string("A new title"))
    }

    @Test("An account that encrypts tells them apart too, and sends nothing of the earlier project")
    func encrypted() async throws {
        let setup = try await makeMember()
        try await setup.device.store.write {
            try $0.setSyncMetadata(Data("1".utf8), for: EncryptedRestoreReplay.encryptionMarkerKey)
        }
        let requests = setup.server.requests.count
        restore(setup)
        list("account-c", on: setup)
        await setup.sync()
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(Set(try await marks(setup).keys.map(\.rawValue)) == Self.tasks)
        #expect(try await setup.present() == ["reno", "open"])
    }

    // MARK: - The account's own project

    /// The backup is from before the account gave the project away.
    @Test("A project that is the account's own again stays as it is, with what was not sent yet")
    func ownAgain() async throws {
        let setup = try await makeMember()
        try await setup.device.edit("open", .title, JSONCoding.encode("Not sent yet"))
        restore(setup)
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(setup.server.values("task", "open")["title"] == .string("Not sent yet"))
        #expect(try await marks(setup).isEmpty)
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("When the account's own project is back, its tasks have no mark of the owners in between")
    func ownProjectReturns() async throws {
        let setup = try await OwnerSetup()
        let old = try await mark(setup)
        let shared = setup.server.backup()
        for (index, owner) in ["account-c", "account-d"].enumerated() {
            restore(setup, generation: "generation-\(index + 2)")
            list(owner, on: setup)
            await setup.sync()
            #expect(try await marks(setup)["open"] != nil)
        }
        setup.server.restore(shared, generation: "generation-9")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.present() == OwnerSetup.contents)
        #expect(try await marks(setup).isEmpty)
        for change in [old, .init()] {
            #expect(try await protected(since: change, on: setup).isEmpty)
            #expect(try await !mark(setup).keepsAside("reno", since: change))
        }
    }
}
