import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import Testing

/// The sidebar's choices for several servers (issue #57): kept on this device, without any
/// name, and without a change to the favorites. Every test has its own store in memory or a
/// temporary file, never the app's.
@Suite("Sidebar preferences")
@MainActor
struct SidebarPreferencesTests {
    private final class MemoryStore: ServerFavoritesStore {
        struct Failure: Error {}

        private let state: Mutex<(data: Data?, fails: Bool)>

        init(_ text: String? = nil) {
            state = Mutex((text.map { Data($0.utf8) }, false))
        }

        var text: String? { state.withLock { $0.data.map { String(decoding: $0, as: UTF8.self) } } }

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

    private static func account(_ id: String) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: "Alex", tokenName: "token-name", userID: "user-of-\(id)", encryptionEnabled: false),
            signedInAt: Date(timeIntervalSince1970: 0))
    }

    private let store = MemoryStore()
    private let home: StoredAccount
    private let work: StoredAccount
    private var both: [StoredAccount] { [home, work] }

    init() throws {
        home = try Self.account("home")
        work = try Self.account("work")
    }

    /// Hides Today and Home's favorites, and shows one flat list.
    private func customized() -> SidebarPreferences {
        let preferences = SidebarPreferences(store: store)
        preferences.setShown(false, row: .today)
        preferences.setShowsFavorites(false, of: home.id)
        preferences.setGroupsFavorites(false)
        return preferences
    }

    private func expectDefaultPresentation(_ preferences: SidebarPreferences, for accounts: [StoredAccount]) {
        #expect(preferences.hiddenRows(for: accounts).isEmpty)
        #expect(SidebarStandardRow.allCases.allSatisfy { preferences.shows($0, for: accounts) })
        #expect(preferences.favoriteAccounts(in: accounts) == accounts)
        #expect(preferences.groupsFavorites(for: accounts))
    }

    @Test("Without a choice everything shows, in groups, and nothing is stored")
    func defaults() {
        let preferences = SidebarPreferences(store: store)
        expectDefaultPresentation(preferences, for: both)
        #expect(preferences.isDefault)
        preferences.reconcile(accounts: both)
        preferences.reset()
        #expect(store.text == nil)
    }

    @Test("One account keeps the default sidebar, and the choices return with the second")
    func singleAccount() {
        let preferences = customized()
        #expect(!SidebarPreferences.isOffered(for: []))
        #expect(!SidebarPreferences.isOffered(for: [home]))
        #expect(!SidebarPreferences.isOffered(for: [home, home]))
        #expect(SidebarPreferences.isOffered(for: both))
        expectDefaultPresentation(preferences, for: [home])
        expectDefaultPresentation(preferences, for: [])
        #expect(preferences.hiddenRows(for: both) == [.today])
    }

    @Test("The choices survive a relaunch")
    func relaunch() {
        _ = customized()
        let preferences = SidebarPreferences(store: store)
        #expect(preferences.hiddenRows(for: both) == [.today])
        #expect(!preferences.shows(.today, for: both))
        #expect(preferences.shows(.upcoming, for: both))
        #expect(preferences.favoriteAccounts(in: both) == [work])
        #expect(!preferences.groupsFavorites(for: both))

        preferences.setShown(true, row: .today)
        preferences.setShowsFavorites(true, of: home.id)
        preferences.setGroupsFavorites(true)
        #expect(SidebarPreferences(store: store).isDefault)
    }

    @Test("The Inbox, Search and single lists show even when every row is hidden")
    func alwaysShown() {
        let preferences = SidebarPreferences(store: store)
        for row in SidebarStandardRow.allCases { preferences.setShown(false, row: row) }
        #expect(preferences.hiddenRows(for: both).count == SidebarStandardRow.allCases.count)
        for item in [SidebarItem.inbox, .project("p1")] {
            #expect(preferences.shows(item.standardRow, for: both))
        }
        for item in [WideSidebarItem.inbox, .search, .project("p1"), .label("l1")] {
            #expect(preferences.shows(item.standardRow, for: both))
        }
        #expect(SidebarPreferences.isOffered(for: both), "Edit Sidebar stays")
    }

    @Test("Both sidebars have every row that can be hidden")
    func rowsOfBothSidebars() {
        let mac: [SidebarItem] = [
            .today, .upcoming, .assigned, .filters, .reporting, .projects, .completed, .trash,
        ]
        let wide: [WideSidebarItem] = [
            .today, .upcoming, .assigned, .filters, .reporting, .projects, .completed, .trash,
        ]
        #expect(mac.compactMap(\.standardRow) == SidebarStandardRow.allCases)
        #expect(wide.compactMap(\.standardRow) == SidebarStandardRow.allCases)
    }

    @Test("A stored Inbox or unknown row hides nothing, and is kept")
    func unknownRows() {
        let store = MemoryStore(
            """
            {"accountsWithoutFavorites":[],"groupsFavorites":true,
            "hiddenRows":["inbox","later","trash"],"version":1}
            """)
        let preferences = SidebarPreferences(store: store)
        #expect(preferences.hiddenRows(for: both) == [.trash])
        preferences.setShown(true, row: .trash)
        #expect(preferences.hiddenRows(for: both).isEmpty)
        #expect(store.text?.contains("later") == true)
    }

    @Test("Hiding a server, the flat list and Reset keep favorites, groups and their order")
    func favoritesStay() throws {
        let favoritesStore = MemoryStore()
        let favorites = ServerFavorites(store: favoritesStore)
        favorites.reconcile(accounts: both)
        favorites.toggle(account: home, project: Project(id: "p1", name: "Kitchen"), workspace: nil)
        favorites.toggle(account: work, project: Project(id: "p1", name: "Launch"), workspace: nil)
        favorites.toggle(account: home, project: Project(id: "p2", name: "Garden"), workspace: nil)
        let group = try #require(favorites.addGroup(named: "Soon"))
        favorites.setGroup(group, for: ProjectRef("p1", owner: .account(home.id)))
        let rows = favorites.rows(for: both)
        let stored = favoritesStore.text

        let preferences = customized()
        #expect(favorites.rows(for: preferences.favoriteAccounts(in: both)).map(\.name) == ["Launch"])
        #expect(favoritesStore.text == stored)

        preferences.reset()
        #expect(favorites.rows(for: preferences.favoriteAccounts(in: both)) == rows)
        #expect(rows.map(\.groupID) == [group, nil, nil])
        #expect(favoritesStore.text == stored)
    }

    @Test("Reset restores and stores the defaults")
    func reset() {
        let preferences = customized()
        #expect(!preferences.isDefault)
        preferences.reset()
        #expect(preferences.isDefault)
        expectDefaultPresentation(SidebarPreferences(store: store), for: both)
    }

    @Test("Only the local account ID is stored, and it goes with the account")
    func storesOnlyIDs() {
        let preferences = customized()
        for trace in ["example.com", "https", "user-of-", "token-name", "Alex"] {
            #expect(store.text?.contains(trace) == false)
        }
        preferences.reconcile(accounts: both)
        #expect(preferences.favoriteAccounts(in: both) == [work])
        preferences.reconcile(accounts: [work])
        #expect(store.text?.contains("home") == false)
        #expect(!preferences.isShown(.today), "the other choices stay")
    }

    @Test("A file of a later version is neither read nor overwritten")
    func newerVersion() {
        let text = #"{"version":2,"future":true}"#
        let store = MemoryStore(text)
        let preferences = SidebarPreferences(store: store)
        #expect(!preferences.isAvailable)
        preferences.setShown(false, row: .today)
        preferences.reconcile(accounts: [])
        preferences.reset()
        expectDefaultPresentation(preferences, for: both)
        #expect(store.text == text)
    }

    @Test("Damaged data shows everything and can be replaced")
    func damaged() {
        let store = MemoryStore("{")
        let preferences = SidebarPreferences(store: store)
        #expect(preferences.isAvailable)
        expectDefaultPresentation(preferences, for: both)
        preferences.setShown(false, row: .trash)
        #expect(SidebarPreferences(store: store).hiddenRows(for: both) == [.trash])
    }

    @Test("A file that cannot be read yet is read later, and a failed write is repeated")
    func storeFailures() {
        _ = customized()
        store.setFails(true)
        let preferences = SidebarPreferences(store: store)
        #expect(!preferences.isAvailable)
        preferences.setShown(false, row: .trash)
        expectDefaultPresentation(preferences, for: both)

        store.setFails(false)
        preferences.loadIfNeeded()
        #expect(preferences.hiddenRows(for: both) == [.today])

        store.setFails(true)
        preferences.setShown(false, row: .trash)
        #expect(preferences.hiddenRows(for: both) == [.today, .trash])
        #expect(store.text?.contains("trash") == false)
        store.setFails(false)
        preferences.reconcile(accounts: both)
        #expect(store.text?.contains("trash") == true)
    }

    @Test("The transient store of fixtures and tests keeps choices for one launch only")
    func transient() {
        let preferences = SidebarPreferences(store: TransientSidebarStore())
        #expect(preferences.isAvailable)
        preferences.setShown(false, row: .today)
        #expect(preferences.hiddenRows(for: both) == [.today])
        #expect(SidebarPreferences(store: TransientSidebarStore()).isDefault)
    }

    @Test("The file is created with its folder and read back")
    func file() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = ServerFavoritesFile(fileURL: folder.appendingPathComponent("sidebar-preferences.json"))
        SidebarPreferences(store: file).setShown(false, row: .today)
        #expect(SidebarPreferences(store: file).hiddenRows(for: both) == [.today])
    }
}

/// The texts of Favorites and Edit Sidebar against App/Shared/Workspaces/Servers.xcstrings.
@Suite("Server favorites strings")
struct ServerFavoritesStringsTests {
    @Test("Every text is in the catalog")
    func keysUsed() throws {
        // Tests/OpenTodoFeaturesTests/Workspaces/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let folder = root.appendingPathComponent("App/Shared/Workspaces")
        let data = try Data(contentsOf: folder.appendingPathComponent("Servers.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let catalog = try #require(json["strings"] as? [String: Any])
        let source = try String(
            contentsOf: folder.appendingPathComponent("ServerFavoritesText.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"localized:\s*"([^"]+)",\s*table: "Servers""#)
        let keys = try pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
            String(source[try #require(Range($0.range(at: 1), in: source))])
        }
        #expect(keys.count == source.components(separatedBy: "static var ").count - 1)
        for key in keys {
            #expect(catalog[key] != nil, "\(key) is in Servers.xcstrings")
        }
    }
}
