import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import Testing

/// Favorites across accounts (issues #56 and #57): kept on this device, one account's
/// snapshot at a time, and never for an encrypted or unknown account.
@Suite("Server favorites")
@MainActor
struct ServerFavoritesTests {
    private final class MemoryStore: ServerFavoritesStore {
        struct Failure: Error {}

        private let state: Mutex<(data: Data?, fails: Bool)>

        init(_ text: String? = nil) {
            state = Mutex((text.map { Data($0.utf8) }, false))
        }

        var text: String { state.withLock { $0.data.map { String(decoding: $0, as: UTF8.self) } ?? "" } }

        func setFails(_ fails: Bool) { state.withLock { $0.fails = fails } }

        func load() throws -> Data? {
            try state.withLock { state in
                if state.fails { throw Failure() }
                return state.data
            }
        }

        func save(_ data: Data) throws {
            try state.withLock { state in
                if state.fails { throw Failure() }
                state.data = data
            }
        }
    }

    private static func account(
        _ id: String, name: String? = nil, encrypted: Bool? = false
    ) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: name, tokenName: "token-name", userID: "user-of-\(id)", encryptionEnabled: encrypted),
            signedInAt: Date(timeIntervalSince1970: 0))
    }

    private static func ref(_ project: ProjectID, _ account: StoredAccount) -> ProjectRef {
        ProjectRef(project, owner: .account(account.id))
    }

    private let store = MemoryStore()
    private let home: StoredAccount
    private let work: StoredAccount
    private let kitchen = Project(id: "p1", name: "Kitchen")
    private let garden = Project(id: "p2", name: "Garden")
    private let launch = Project(id: "p1", name: "Launch")

    init() throws {
        home = try Self.account("home")
        work = try Self.account("work")
    }

    /// Kitchen and Garden on Home, then Launch on Work with Kitchen's ID.
    private func filled() -> ServerFavorites {
        let favorites = ServerFavorites(store: store)
        favorites.reconcile(accounts: [home, work])
        favorites.toggle(account: home, project: kitchen, workspace: nil)
        favorites.toggle(account: home, project: garden, workspace: nil)
        favorites.toggle(account: work, project: launch, workspace: "w1")
        return favorites
    }

    private func names(_ favorites: ServerFavorites) -> [String] {
        favorites.rows(for: [home, work]).map(\.name)
    }

    @Test("The same project ID on two servers is two favorites, and both survive a relaunch")
    func duplicateIDs() {
        _ = filled()
        let favorites = ServerFavorites(store: store)
        #expect(names(favorites) == ["Kitchen", "Garden", "Launch"])
        let rows = favorites.rows(for: [home, work])
        #expect(Set(rows.map(\.id)).count == 3)
        #expect(rows.last?.ref == Self.ref("p1", work))
        #expect(rows.last?.workspace == "w1")
        #expect(rows.map(\.accountName) == ["home.example.com", "home.example.com", "work.example.com"])

        favorites.toggle(account: home, project: kitchen, workspace: nil)
        #expect(!favorites.isFavorite(account: home, project: "p1"))
        #expect(favorites.isFavorite(account: work, project: "p1"))
        #expect(names(favorites) == ["Garden", "Launch"])
    }

    @Test("A snapshot refreshes and removes only its own account's favorites")
    func snapshotIsScoped() {
        let favorites = filled()
        let spaces = [Workspace(id: "w0", name: "Personal", isDefault: true), Workspace(id: "w2", name: "House")]
        let parent = Project(id: "p9", name: "Rooms", workspaceID: "w2")
        let renamed = Project(id: "p1", name: "New kitchen", parentID: "p9", color: "#112233")
        favorites.update(account: home, projects: [parent, renamed], workspaces: spaces)

        #expect(names(favorites) == ["New kitchen", "Launch"])
        let row = favorites.rows(for: [home]).first
        #expect(row?.workspace == "w2", "a sub-project is in its root's workspace")
        #expect(row?.color == "#112233")
        #expect(!store.text.contains("Garden"), "the name of a revoked project is deleted")

        favorites.update(account: work, projects: [], workspaces: [])
        #expect(names(favorites) == ["New kitchen"])
    }

    @Test("Invalid project records cannot create a shortcut to the default workspace")
    func invalidParents() {
        let spaces = [Workspace(id: "w0", name: "Home", isDefault: true)]
        var child = kitchen
        child.parentID = "parent"
        let cycle = Project(id: "parent", name: "Cycle", parentID: child.id)
        let foreign = Project(id: "parent", name: "Removed", workspaceID: "gone")
        for projects in [[child], [child, cycle], [child, foreign], [kitchen, kitchen]] {
            let isolated = MemoryStore()
            let favorites = ServerFavorites(store: isolated)
            favorites.reconcile(accounts: [home])
            favorites.toggle(account: home, project: kitchen, workspace: "w0")
            favorites.update(account: home, projects: projects, workspaces: spaces)
            #expect(names(favorites).isEmpty)
            #expect(!isolated.text.contains("Kitchen"))
        }
    }

    @Test("An archived project is hidden and comes back in its place")
    func archived() {
        let favorites = filled()
        var archived = kitchen
        archived.isArchived = true
        favorites.update(account: home, projects: [archived, garden], workspaces: [])
        #expect(names(favorites) == ["Garden", "Launch"])
        favorites.update(account: home, projects: [kitchen, garden], workspaces: [])
        #expect(names(favorites) == ["Kitchen", "Garden", "Launch"])
    }

    @Test("An encrypted or unknown account never has favorites", arguments: [true, nil])
    func encryptedAccount(encrypted: Bool?) throws {
        let locked = try Self.account("home", encrypted: encrypted)

        let empty = ServerFavorites(store: MemoryStore())
        empty.toggle(account: locked, project: kitchen, workspace: nil)
        #expect(empty.rows(for: [locked]).isEmpty)

        let reconciled = filled()
        reconciled.reconcile(accounts: [locked, work])
        #expect(reconciled.rows(for: [locked, work]).map(\.name) == ["Launch"])
        #expect(!store.text.contains("Kitchen"))
        // An older copy of the account cannot bring them back.
        reconciled.toggle(account: home, project: kitchen, workspace: nil)
        #expect(!store.text.contains("Kitchen"))

        let updated = ServerFavorites(store: store)
        updated.toggle(account: home, project: garden, workspace: nil)
        #expect(store.text.contains("Garden"))
        #expect(updated.rows(for: [locked]).isEmpty)
        updated.update(account: locked, projects: [garden], workspaces: [])
        #expect(!store.text.contains("Garden"))
    }

    @Test("A ciphertext name deletes the account's favorites and is never stored")
    func ciphertextName() {
        let favorites = filled()
        let sealed = Project(id: "p3", name: "enc:v1:bm9uY2U")
        favorites.toggle(account: home, project: sealed, workspace: nil)
        #expect(!favorites.isFavorite(account: home, project: "p3"))
        favorites.update(account: home, projects: [kitchen, garden, sealed], workspaces: [])
        #expect(names(favorites) == ["Launch"])
        #expect(!store.text.contains("Kitchen"))
        #expect(!store.text.contains("enc:"))
    }

    @Test("A removed account leaves nothing behind")
    func removedAccount() {
        let favorites = filled()
        favorites.rename(home, to: "Family")
        favorites.reconcile(accounts: [work])
        #expect(names(favorites) == ["Launch"])
        for trace in ["Family", "Kitchen", "Garden", "home"] {
            #expect(!store.text.contains(trace))
        }
    }

    @Test("Only the local account ID identifies an account in the file")
    func storesNoServerData() {
        _ = filled()
        for secret in ["example.com", "https", "user-of-", "token-name"] {
            #expect(!store.text.contains(secret))
        }
    }

    @Test("Account names: this device's, the user's, the server's, and the server when two are the same")
    func accountNames() throws {
        let favorites = ServerFavorites(store: store)
        let first = try Self.account("home", name: "Alex")
        let second = try Self.account("work", name: "Alex")
        #expect(favorites.displayName(for: home) == "home.example.com")
        favorites.reconcile(accounts: [first])
        #expect(favorites.displayName(for: first) == "Alex")
        favorites.reconcile(accounts: [first, second])
        #expect(favorites.displayName(for: first) == "Alex · home.example.com")
        #expect(favorites.localName(for: first) == nil)
        favorites.rename(first, to: "Alex")
        #expect(favorites.displayName(for: first) == "Alex · home.example.com")
        let reloaded = ServerFavorites(store: store)
        reloaded.reconcile(accounts: [first, second])
        #expect(reloaded.localName(for: first) == "Alex")
        #expect(reloaded.displayName(for: first) == "Alex · home.example.com")
        #expect(!store.text.contains("home.example.com"))

        favorites.rename(first, to: "  Family ")
        #expect(favorites.displayName(for: first) == "Family")
        #expect(favorites.displayName(for: second) == "Alex")
        #expect(ServerFavorites(store: store).displayName(for: first) == "Family")
        favorites.rename(first, to: " ")
        #expect(favorites.displayName(for: first) == "Alex · home.example.com")
    }

    @Test("Reordering moves the shown rows and leaves the others in place")
    func reorder() {
        let favorites = filled()
        let homeRows = [Self.ref("p1", home), Self.ref("p2", home)]
        favorites.move(homeRows[1], up: true, shown: homeRows)
        #expect(names(favorites) == ["Garden", "Kitchen", "Launch"])
        // Already first.
        favorites.move(homeRows[1], up: true, shown: [homeRows[1], homeRows[0]])
        #expect(names(favorites) == ["Garden", "Kitchen", "Launch"])

        var all = favorites.rows(for: [home, work]).map(\.ref)
        favorites.move(shown: all, fromOffsets: [0], toOffset: 3)
        #expect(names(favorites) == ["Kitchen", "Launch", "Garden"])

        // Launch is not shown and stays second.
        favorites.move(shown: homeRows, fromOffsets: [0], toOffset: 2)
        #expect(names(favorites) == ["Garden", "Launch", "Kitchen"])

        // A list from before a favorite was removed changes nothing.
        all = favorites.rows(for: [home, work]).map(\.ref)
        favorites.remove(all[0])
        favorites.move(shown: all, fromOffsets: [0], toOffset: 3)
        #expect(names(favorites) == ["Launch", "Kitchen"])
        #expect(ServerFavorites(store: store).rows(for: [home, work]).map(\.name) == ["Launch", "Kitchen"])
    }

    @Test("Groups are named, ordered, collapsed and deleted without losing favorites")
    func groups() throws {
        let favorites = filled()
        #expect(favorites.addGroup(named: "  ") == nil)
        let first = try #require(favorites.addGroup(named: " Soon "))
        let second = try #require(favorites.addGroup(named: "Later"))
        favorites.setGroup(first, for: Self.ref("p1", work))
        favorites.setGroup(UUID(), for: Self.ref("p1", home))
        favorites.toggleGroup(first)
        favorites.moveGroup(second, up: true)
        favorites.moveGroup(second, up: true)
        favorites.renameGroup(second, to: "Someday")
        favorites.renameGroup(second, to: "")

        let reloaded = ServerFavorites(store: store)
        #expect(reloaded.groups.map(\.name) == ["Someday", "Soon"])
        #expect(reloaded.groups.map(\.isCollapsed) == [false, true])
        #expect(reloaded.rows(for: [home, work]).map(\.groupID) == [nil, nil, first])

        reloaded.removeGroup(first)
        #expect(reloaded.groups.map(\.id) == [second])
        #expect(reloaded.rows(for: [home, work]).map(\.groupID) == [nil, nil, nil])
    }

    @Test("A file of a later version is neither read nor overwritten")
    func newerVersion() {
        let text = #"{"version":2,"future":true}"#
        let store = MemoryStore(text)
        let favorites = ServerFavorites(store: store)
        #expect(!favorites.isAvailable)
        favorites.reconcile(accounts: [])
        favorites.toggle(account: home, project: kitchen, workspace: nil)
        #expect(favorites.addGroup(named: "Soon") == nil)
        #expect(favorites.rows(for: [home]).isEmpty)
        #expect(store.text == text)
    }

    @Test("Damaged data starts empty and can be replaced")
    func damaged() {
        let store = MemoryStore("{")
        let favorites = ServerFavorites(store: store)
        #expect(favorites.isAvailable)
        favorites.toggle(account: home, project: kitchen, workspace: nil)
        #expect(ServerFavorites(store: store).rows(for: [home]).map(\.name) == ["Kitchen"])
    }

    @Test("A file that cannot be read yet is read later, and a failed write is repeated")
    func storeFailures() {
        _ = filled()
        store.setFails(true)
        let favorites = ServerFavorites(store: store)
        #expect(!favorites.isAvailable)
        favorites.reconcile(accounts: [home, work])
        #expect(names(favorites).isEmpty)

        store.setFails(false)
        favorites.reconcile(accounts: [home, work])
        #expect(names(favorites) == ["Kitchen", "Garden", "Launch"])

        store.setFails(true)
        favorites.reconcile(accounts: [work])
        #expect(names(favorites) == ["Launch"])
        #expect(store.text.contains("Kitchen"))
        store.setFails(false)
        favorites.reconcile(accounts: [work])
        #expect(!store.text.contains("Kitchen"))
    }

    @Test("The file is created with its folder and read back")
    func file() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = ServerFavoritesFile(fileURL: folder.appendingPathComponent("server-favorites.json"))
        #expect(try file.load() == nil)
        ServerFavorites(store: file).toggle(account: home, project: kitchen, workspace: nil)
        #expect(ServerFavorites(store: file).rows(for: [home]).map(\.name) == ["Kitchen"])
        #expect(!ServerFavorites(store: ServerFavoritesFile(fileURL: nil)).isAvailable)
    }
}
