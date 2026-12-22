import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Workspaces of the signed-in servers (issue #56)")
@MainActor
struct ServerWorkspaceDirectoryTests {
    private static func account(
        _ id: String, server: String? = nil, user: String? = "user", encrypted: Bool? = false,
        status: AccountStatus = .active
    ) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(server ?? id).example.com"),
                connectionMode: .tunnelOnly, userID: user, encryptionEnabled: encrypted),
            status: status, signedInAt: Date(timeIntervalSince1970: 0))
    }

    private let directory = ServerWorkspaceDirectory()
    private let home: StoredAccount
    private let work: StoredAccount
    private let personal = Workspace(id: "w1", name: "Personal", isDefault: true)
    private let garden = Workspace(id: "w2", name: "Garden")

    init() throws {
        home = try Self.account("home")
        work = try Self.account("work")
        directory.reconcile(accounts: [home, work])
    }

    private func names(_ account: StoredAccount) -> [String] {
        directory.rows(for: account).map(\.workspace.name)
    }

    @Test("Rows keep the passed order and their counts; a missing count is zero, a stray one is ignored")
    func orderAndCounts() {
        directory.update(
            account: home, workspaces: [garden, personal],
            counts: ["w2": WorkspaceCounts(inbox: 2, today: 1), "other": WorkspaceCounts(inbox: 9)])
        let rows = directory.rows(for: home)
        #expect(rows.map(\.id) == ["w2", "w1"])
        #expect(rows.map(\.workspace) == [garden, personal])
        #expect(rows.map(\.counts) == [WorkspaceCounts(inbox: 2, today: 1), WorkspaceCounts()])
    }

    @Test("Two servers with the same workspace ID stay apart")
    func collidingIDs() {
        directory.update(account: home, workspaces: [personal], counts: ["w1": WorkspaceCounts(inbox: 1)])
        directory.update(
            account: work, workspaces: [Workspace(id: "w1", name: "Office")],
            counts: ["w1": WorkspaceCounts(inbox: 5)])
        #expect(names(home) == ["Personal"])
        #expect(names(work) == ["Office"])
        #expect(directory.rows(for: home).map(\.counts.inbox) == [1])

        directory.update(account: work, workspaces: [], counts: [:])
        #expect(names(home) == ["Personal"])
        #expect(names(work).isEmpty)
    }

    @Test("A new snapshot replaces the last one: a revoked workspace goes, an empty list clears")
    func revokedAccess() {
        directory.update(account: home, workspaces: [personal, garden], counts: ["w2": WorkspaceCounts(today: 3)])
        directory.update(account: home, workspaces: [personal], counts: ["w2": WorkspaceCounts(today: 3)])
        #expect(names(home) == ["Personal"])
        directory.update(account: home, workspaces: [], counts: [:])
        #expect(directory.rows(for: home).isEmpty)
    }

    @Test("Nothing is kept before the account is enrolled")
    func notEnrolled() {
        let directory = ServerWorkspaceDirectory()
        directory.update(account: home, workspaces: [personal], counts: [:])
        directory.reconcile(accounts: [home])
        #expect(directory.rows(for: home).isEmpty)
    }

    @Test("A removed account is forgotten, its late snapshot is ignored, and enrolling again starts empty")
    func removedAccount() {
        directory.update(account: home, workspaces: [personal], counts: [:])
        directory.update(account: work, workspaces: [garden], counts: [:])
        directory.reconcile(accounts: [work])
        directory.update(account: home, workspaces: [personal], counts: [:])
        #expect(names(home).isEmpty)
        #expect(names(work) == ["Garden"])
        directory.reconcile(accounts: [home, work])
        #expect(names(home).isEmpty)
        #expect(names(work) == ["Garden"])
    }

    @Test(
        "An account that is encrypted, unknown or signed out has no rows",
        arguments: [
            (true, AccountStatus.active), (nil, .active), (false, .accessExpired), (false, .tokenRejected),
        ] as [(Bool?, AccountStatus)])
    func ineligible(encrypted: Bool?, status: AccountStatus) throws {
        directory.update(account: home, workspaces: [personal], counts: [:])
        let changed = try Self.account("home", encrypted: encrypted, status: status)
        // The caller's copy can be newer than the last account list.
        #expect(names(changed).isEmpty)

        directory.reconcile(accounts: [changed, work])
        #expect(names(home).isEmpty)
        directory.update(account: home, workspaces: [personal], counts: [:])
        directory.update(account: changed, workspaces: [personal], counts: [:])
        #expect(names(home).isEmpty)
        #expect(names(changed).isEmpty)

        directory.reconcile(accounts: [home, work])
        #expect(names(home).isEmpty)
    }

    @Test(
        "Another server or user under the same local ID starts empty and ignores the old one's late snapshot",
        arguments: [("elsewhere", "user"), ("home", "someone-else"), ("home", nil)] as [(String, String?)])
    func changedIdentity(server: String, user: String?) throws {
        directory.update(account: home, workspaces: [personal], counts: [:])
        let changed = try Self.account("home", server: server, user: user)
        #expect(names(changed).isEmpty)

        directory.reconcile(accounts: [changed])
        directory.update(account: home, workspaces: [personal], counts: [:])
        #expect(names(home).isEmpty)
        #expect(names(changed).isEmpty)

        directory.update(account: changed, workspaces: [garden], counts: [:])
        #expect(names(changed) == ["Garden"])
        #expect(names(home).isEmpty)
    }

    @Test("Details other than the server and user do not change who the account is")
    func sameIdentity() {
        directory.update(account: home, workspaces: [personal], counts: [:])
        var renamed = home
        renamed.account.accountName = "New name"
        renamed.account.serverVersion = "2.0"
        directory.reconcile(accounts: [renamed])
        #expect(names(renamed) == ["Personal"])
    }

    @Test("A local ID listed twice has no rows")
    func ambiguousAccount() throws {
        directory.update(account: home, workspaces: [personal], counts: [:])
        directory.reconcile(accounts: [home, try Self.account("home", user: "someone-else")])
        #expect(names(home).isEmpty)
    }

    @Test(
        "A snapshot with a malformed or repeated ID is ignored as a whole",
        arguments: [["w2", ""], ["w2", "not an id"], ["w2", "w2"]] as [[WorkspaceID]])
    func malformedSnapshot(ids: [WorkspaceID]) {
        let workspaces = ids.map { Workspace(id: $0, name: "New") }
        directory.update(account: home, workspaces: workspaces, counts: [:])
        #expect(names(home).isEmpty)

        directory.update(account: home, workspaces: [personal], counts: ["w1": WorkspaceCounts(inbox: 1)])
        directory.update(account: home, workspaces: workspaces, counts: [:])
        #expect(names(home) == ["Personal"])
        #expect(directory.rows(for: home).map(\.counts.inbox) == [1])
    }

    @Test("An encrypted name removes the account's rows and leaves the others")
    func encryptedName() {
        directory.update(account: home, workspaces: [personal], counts: [:])
        directory.update(account: work, workspaces: [garden], counts: [:])
        directory.update(
            account: home, workspaces: [personal, Workspace(id: "w2", name: "enc:v1:abc")], counts: [:])
        #expect(names(home).isEmpty)
        #expect(names(work) == ["Garden"])
    }
}
