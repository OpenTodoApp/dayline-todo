import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A server restore while the device cannot tell whose shared project it was (issue #81): the
/// stored team directory is damaged, incomplete or contradicts itself. Removing the project could
/// delete the owner's only copy, and nothing confirms the ownership either. So it is kept aside,
/// unseen and unsent. A former member's project still goes. Synthetic data only.
@Suite("A restore with an unknown former role (issue #81)")
struct UnknownFormerRoleTests {
    /// What the device last stored about `reno`, and the account it recorded.
    enum Directory: CaseIterable, Sendable {
        case missing, damaged, withoutTheProject
        case ownerWithoutID, withoutRole, unknownRole
        /// The recorded account owns the project and has a member's role in it.
        case memberOfOwn

        var value: Data? {
            switch self {
            case .missing: nil
            case .damaged: Data(#"[{"projectID":"reno","role":"own"#.utf8)
            case .withoutTheProject: JSONCoding.encode([Self.entry("other", role: .owner, owner: "account-a")])
            case .ownerWithoutID: JSONCoding.encode([Self.entry(role: .owner, owner: nil)])
            case .withoutRole: JSONCoding.encode([Self.entry(role: nil, owner: "account-a")])
            case .unknownRole: JSONCoding.encode([Self.entry(role: ProjectRole("steward"), owner: "account-a")])
            case .memberOfOwn: JSONCoding.encode([Self.entry(role: .editor, owner: "account-a")])
            }
        }

        var account: String? { self == .memberOfOwn ? "account-a" : nil }

        static func entry(_ project: String = "reno", role: ProjectRole?, owner: UserID?) -> ProjectMembership {
            ProjectMembership(projectID: ProjectID(project), role: role, ownerID: owner)
        }
    }

    private func store(_ directory: Data?, account: String?, in setup: OwnerSetup) async throws {
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(directory, for: TeamDirectory.key)
            if let account { try tx.setSyncMetadata(Data(account.utf8), for: StoreScopeEvidence.accountUserIDKey) }
        }
    }

    private static let all = OwnerSetup.contents.union(["offline"])

    /// Two changes that only this device has.
    private func change(_ setup: OwnerSetup) async throws {
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.device.createTask("offline", title: "Created offline", projectID: "reno")
    }

    @Test(
        "The project is kept aside whole, with a notice; nothing is sent, asked or deleted",
        arguments: Directory.allCases, [1, 1_000])
    func unknownRole(directory: Directory, pageSize: Int) async throws {
        let setup = try await OwnerSetup()
        try await change(setup)
        try await store(directory.value, account: directory.account, in: setup)
        setup.restore()
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count
        let reads = setup.server.reads.count

        // The second one is a relaunch.
        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.present(Self.all).isEmpty)
        #expect(try await setup.present(["home", "chore"]) == ["home", "chore"])
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        let withheld = try #require(try await setup.restored().withheld["reno"])
        #expect(!withheld.former.isKnown)
        #expect(withheld.parts.count == 1)
        #expect(withheld.changes == 2)
        // The server would name this account as the owner. That is no reason to ask it.
        #expect(setup.server.reads.count == reads)
        let notice = try #require(try await setup.notice())
        #expect(notice.hasUnconfirmedOwnership)
        #expect(!notice.hasRemovedProjects)
    }

    @Test("The same with the database of the app", arguments: [Directory.damaged, .withoutTheProject])
    func unknownRoleInDatabase(directory: Directory) async throws {
        let setup = try await OwnerSetup(sqlite: true)
        try await change(setup)
        try await store(directory.value, account: directory.account, in: setup)
        setup.restore()
        let requests = setup.server.requests.count
        await setup.sync()
        #expect(try await setup.present(Self.all).isEmpty)
        #expect(try await setup.restored().withheld["reno"]?.changes == 2)
        #expect(setup.mentioned(after: requests).isEmpty)
    }

    @Test("Neither Dismiss, a purge marker, a proof nor a listing as the owner ends it", arguments: [1, 1_000])
    func nothingReleasesIt(pageSize: Int) async throws {
        let setup = try await OwnerSetup()
        let shared = setup.server.backup()
        try await change(setup)
        try await store(nil, account: nil, in: setup)
        setup.restore()
        setup.server.update { $0.pageSize = pageSize }
        let requests = setup.server.requests.count
        await setup.sync()
        let kept = try await part(setup)
        let notice = try #require(try await setup.notice())
        try await setup.device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }

        setup.server.purge("project", "reno", withTaskMarkers: true)
        await setup.sync()
        #expect(try await part(setup) == kept)
        #expect(try await setup.present(Self.all).isEmpty)

        // A backup that has it as this account's personal project, with the operation that
        // created it.
        setup.restore("generation-3")
        await setup.sync()
        #expect(try await part(setup) == kept)
        #expect(try await setup.present(Self.all).isEmpty)

        // One that lists it as this account's shared project: only what the server has is shown.
        setup.server.restore(shared, generation: "generation-4")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership()] }
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.device.project("reno")?.name == "Plan")
        #expect(try await setup.device.store.task("offline") == nil)
        #expect(try await part(setup) == kept)
        #expect(try await setup.restored().withheld["reno"]?.former.isKnown == false)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.notice() == nil)
    }

    private func part(_ setup: OwnerSetup) async throws -> Data {
        let parts = try #require(try await setup.restored().withheld["reno"]?.parts)
        #expect(parts.count == 1)
        let part = try #require(parts.first)
        return try #require(try await setup.metadata(part))
    }

    @Test(
        "Listed right after the restore, the device's copy goes aside and none of it into the listed project",
        arguments: ["owner", "editor"], [false, true])
    func listedByRestoredServer(role: String, membershipsLater: Bool) async throws {
        let setup = try await OwnerSetup()
        try await change(setup)
        try await store(Directory.damaged.value, account: nil, in: setup)
        setup.server.restore(setup.server.backup(), generation: "generation-2")
        let requests = setup.server.requests.count
        if membershipsLater {
            setup.server.update { $0.membershipObjects = nil }
            await setup.sync()
        }
        let owner = role == "owner" ? "account-a" : "account-b"
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: role, owner: owner)] }

        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.device.project("reno")?.name == "Plan")
        #expect(try await setup.device.store.task("offline") == nil)
        #expect(setup.mentioned(after: requests).isEmpty)
        #expect(!setup.sent(after: requests).contains { $0.entityId == "offline" })
        #expect(try await setup.restored().withheld["reno"]?.changes == 2)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
    }

    @Test("A purge marker before the memberships are listed sets it aside too")
    func purgedBeforeMemberships() async throws {
        let setup = try await OwnerSetup()
        try await change(setup)
        try await store(Directory.damaged.value, account: nil, in: setup)
        setup.restore(memberships: nil)
        setup.server.purge("project", "reno", withTaskMarkers: true)
        let requests = setup.server.requests.count

        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.present(Self.all).isEmpty)
        #expect(try await setup.restored().withheld["reno"]?.changes == 2)
        #expect(try await setup.notice()?.hasUnconfirmedOwnership == true)
        #expect(setup.mentioned(after: requests).isEmpty)
    }

    // MARK: - Clear cases

    /// Entries that say the project was somebody else's.
    enum Member: CaseIterable, Sendable {
        case admin, editor, viewer
        /// As a server that does not name the owner lists it.
        case editorWithoutOwner
        /// The recorded account is not the owner, whatever the role is.
        case withoutRole, unknownRole

        var entry: ProjectMembership {
            switch self {
            case .admin: Directory.entry(role: .admin, owner: "account-b")
            case .editor: Directory.entry(role: .editor, owner: "account-b")
            case .viewer: Directory.entry(role: .viewer, owner: "account-b")
            case .editorWithoutOwner: Directory.entry(role: .editor, owner: nil)
            case .withoutRole: Directory.entry(role: nil, owner: "account-b")
            case .unknownRole: Directory.entry(role: ProjectRole("steward"), owner: "account-b")
            }
        }
    }

    @Test("A project that was clearly somebody else's still goes", arguments: Member.allCases)
    func formerMember(member: Member) async throws {
        let setup = try await OwnerSetup()
        try await change(setup)
        try await store(JSONCoding.encode([member.entry]), account: "account-a", in: setup)
        setup.restore()
        let requests = setup.server.requests.count

        for _ in 0..<2 { await setup.sync() }

        #expect(try await setup.present(Self.all).isEmpty)
        #expect(try await setup.restored() == RestoredProjects())
        #expect(setup.mentioned(after: requests).isEmpty)
        let notice = try #require(try await setup.notice())
        #expect(notice.hasRemovedProjects)
        #expect(!notice.hasUnconfirmedOwnership)
    }

    // MARK: - The record alone

    private static func listing(role: String = "owner", owner: String?) -> SyncResponse.Membership {
        SyncResponse.Membership(projectId: "reno", role: role, ownerId: owner)
    }

    @Test("An owner without an ID confirms nothing", arguments: ["", nil] as [String?])
    func emptyOwner(owner: String?) {
        var restored = RestoredProjects()
        let decision = restored.restart(
            known: ["reno"], directory: [], anchors: nil, account: nil, memberships: [Self.listing(owner: owner)])
        #expect(decision.withhold == ["reno"])
        let later = restored.settle(
            [Self.listing(owner: owner)], known: [], proven: ["reno"], isComplete: true)
        #expect(later.release.isEmpty)
        #expect(later.separate == ["reno"])
    }

    @Test("Once unknown, a later part whose owner is known does not make it provable")
    func staysUnknown() {
        let directory = [Directory.entry(role: .owner, owner: "account-a")]
        let anchors = ProjectAnchors(generation: "generation-2", operations: ["reno": ["created"]])
        var restored = RestoredProjects()
        _ = restored.restart(known: ["reno"], directory: [], anchors: nil, account: nil, memberships: [])
        // The next backup listed another copy, whose owner is known, and the one after it does not.
        let decision = restored.restart(
            known: ["reno"], directory: directory, anchors: anchors, account: "account-a", memberships: [])
        #expect(decision.withhold == ["reno"])
        #expect(restored.withheld["reno"]?.former == .unknown)
        #expect(restored.unproven(listed: []).isEmpty)
        let later = restored.settle([], known: [], proven: ["reno"], isComplete: true)
        #expect(later.release.isEmpty)
    }

    @Test("A project whose owner is known is still proven and released as before")
    func knownOwner() {
        let directory = [Directory.entry(role: .owner, owner: "account-a")]
        let anchors = ProjectAnchors(generation: "generation-1", operations: ["reno": ["created"]])
        var restored = RestoredProjects()
        _ = restored.restart(known: ["reno"], directory: directory, anchors: anchors, account: nil, memberships: [])
        #expect(
            restored.unproven(listed: [])
                == ["reno": RestoredProjects.Former(owner: "account-a", anchors: ["created"])])
        let page = restored.settle([], known: [], proven: ["reno"], isComplete: false)
        #expect(page.release.isEmpty)
        let last = restored.settle([], known: [], proven: ["reno"], isComplete: true)
        #expect(last.release == ["reno"])
    }
}
