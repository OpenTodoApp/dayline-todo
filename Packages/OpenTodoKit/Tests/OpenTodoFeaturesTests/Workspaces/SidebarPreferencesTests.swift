import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import Testing

/// The sidebar's choices (issue #57): kept on this device, without any name, and without a
/// change to the favorites. Every test has its own store in memory or a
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

    @Test("One account has the chosen lists; what needs several servers returns with the second")
    func singleAccount() {
        let preferences = customized()
        preferences.moveRow(.reporting, up: true, for: [home], compact: false)
        #expect(!SidebarPreferences.isOffered(for: []))
        #expect(SidebarPreferences.isOffered(for: [home]))
        #expect(SidebarPreferences.isOffered(for: both))
        #expect(!SidebarPreferences.hasSeveralServers([]))
        #expect(!SidebarPreferences.hasSeveralServers([home]))
        #expect(!SidebarPreferences.hasSeveralServers([home, home]))
        #expect(SidebarPreferences.hasSeveralServers(both))

        #expect(preferences.hiddenRows(for: [home]) == [.today])
        #expect(!preferences.shows(.today, for: [home]))
        #expect(
            preferences.orderedRows(for: [home], compact: false) == preferences.orderedRows(for: both, compact: false))
        #expect(preferences.orderedRows(for: [home], compact: false) != SidebarStandardRow.allCases)
        // Favorites need several servers.
        #expect(preferences.favoriteAccounts(in: [home]) == [home])
        #expect(preferences.groupsFavorites(for: [home]))
        #expect(preferences.favoriteAccounts(in: both) == [work])
        #expect(!preferences.groupsFavorites(for: both))
        // Without an account, as with the demo data, nothing is changed.
        expectDefaultPresentation(preferences, for: [])
        #expect(preferences.orderedRows(for: [], compact: false) == SidebarStandardRow.allCases)
    }

    // MARK: Combined Lists

    @Test("Combined Lists has a row on the Mac until it is hidden, elsewhere once it is shown")
    func combinedLists() {
        let mac = SidebarPreferences(store: store, combinedListsByDefault: true)
        #expect(mac.showsCombinedLists(for: both))
        #expect(!mac.showsCombinedLists(for: [home]), "nothing to combine")
        #expect(!mac.showsCombinedLists(for: []))
        mac.setShowsCombinedLists(false)
        #expect(!mac.showsCombinedLists(for: both))
        #expect(!mac.isDefault)
        #expect(!SidebarPreferences(store: store, combinedListsByDefault: true).showsCombinedLists(for: both))
        mac.setShowsCombinedLists(true)
        #expect(mac.isDefault, "the default is not a choice Reset has to undo")

        let phone = SidebarPreferences(store: MemoryStore(), combinedListsByDefault: false)
        #expect(!phone.showsCombinedLists(for: both))
        phone.setShowsCombinedLists(true)
        #expect(phone.showsCombinedLists(for: both))
        #expect(!phone.showsCombinedLists(for: [home]))
        phone.reset()
        #expect(!phone.showsCombinedLists(for: both))
        #expect(phone.isDefault)
    }

    @Test("The platform decides the default of Combined Lists")
    func combinedListsPlatform() {
        #if os(macOS)
        #expect(SidebarPreferences(store: store).showsCombinedLists(for: both))
        #else
        #expect(!SidebarPreferences(store: store).showsCombinedLists(for: both))
        #endif
    }

    // MARK: Order

    @Test("Without a choice the rows have the default order, Completed and the Trash last")
    func defaultOrder() {
        let preferences = SidebarPreferences(store: store)
        #expect(preferences.orderedRows(for: both, compact: false) == SidebarStandardRow.allCases)
        #expect(
            preferences.orderedRows(for: both, compact: true)
                == [.assigned, .filters, .reporting, .projects, .completed, .trash])
        #expect(
            preferences.movableRows(for: both, compact: false)
                == [.today, .upcoming, .assigned, .filters, .reporting, .projects])
        #expect(preferences.movableRows(for: both, compact: true) == [.assigned, .filters, .reporting, .projects])
    }

    @Test("Moving a row keeps every row once, survives a relaunch, and moving it back is the default")
    func moveRows() {
        let preferences = SidebarPreferences(store: store)
        preferences.moveRows(fromOffsets: [5], toOffset: 0, for: both, compact: false)
        let order: [SidebarStandardRow] = [
            .projects, .today, .upcoming, .assigned, .filters, .reporting, .completed, .trash,
        ]
        #expect(preferences.orderedRows(for: both, compact: false) == order)
        #expect(!preferences.isDefault)
        #expect(SidebarPreferences(store: store).orderedRows(for: both, compact: false) == order)

        preferences.moveRows(fromOffsets: [0], toOffset: 6, for: both, compact: false)
        #expect(preferences.orderedRows(for: both, compact: false) == SidebarStandardRow.allCases)
        #expect(preferences.isDefault)
        // Out of range, as from a stale list, changes nothing.
        preferences.moveRows(fromOffsets: [17], toOffset: 40, for: both, compact: false)
        #expect(preferences.isDefault)
    }

    @Test("The keyboard's Move Up and Move Down stop at the ends and never pass Completed")
    func moveOneRow() {
        let preferences = SidebarPreferences(store: store)
        #expect(!preferences.canMoveRow(.today, up: true, for: both, compact: false))
        #expect(preferences.canMoveRow(.today, up: false, for: both, compact: false))
        #expect(!preferences.canMoveRow(.projects, up: false, for: both, compact: false))
        for row in [SidebarStandardRow.completed, .trash] {
            #expect(!preferences.canMoveRow(row, up: true, for: both, compact: false))
            #expect(!preferences.canMoveRow(row, up: false, for: both, compact: false))
            preferences.moveRow(row, up: true, for: both, compact: false)
        }
        #expect(preferences.isDefault)
        preferences.moveRow(.projects, up: true, for: both, compact: false)
        #expect(
            preferences.orderedRows(for: both, compact: false)
                == [.today, .upcoming, .assigned, .filters, .projects, .reporting, .completed, .trash])
        preferences.moveRow(.projects, up: false, for: both, compact: false)
        #expect(preferences.isDefault)
    }

    @Test("Sorting on the iPhone keeps the places of the rows its list leaves out")
    func compactOrder() {
        let preferences = SidebarPreferences(store: store)
        preferences.moveRow(.assigned, up: true, for: both, compact: false)
        #expect(
            preferences.orderedRows(for: both, compact: false).prefix(3) == [.today, .assigned, .upcoming])
        #expect(!preferences.canMoveRow(.assigned, up: true, for: both, compact: true))
        preferences.moveRow(.assigned, up: false, for: both, compact: true)
        #expect(
            preferences.orderedRows(for: both, compact: false)
                == [.today, .filters, .upcoming, .assigned, .reporting, .projects, .completed, .trash])
        #expect(
            preferences.orderedRows(for: both, compact: true)
                == [.filters, .assigned, .reporting, .projects, .completed, .trash])
    }

    @Test("A stored order with missing, repeated and unknown rows still has every row once")
    func damagedOrder() {
        let store = MemoryStore(
            """
            {"accountsWithoutFavorites":[],"groupsFavorites":true,"hiddenRows":["trash"],
            "rowOrder":["trash","projects","later","projects","today"],"version":1}
            """)
        let preferences = SidebarPreferences(store: store)
        #expect(
            preferences.orderedRows(for: both, compact: false)
                == [.projects, .today, .upcoming, .assigned, .filters, .reporting, .completed, .trash])
        #expect(preferences.hiddenRows(for: both) == [.trash])
        preferences.moveRow(.projects, up: false, for: both, compact: false)
        #expect(preferences.orderedRows(for: both, compact: false).first == .today)
        #expect(store.text?.contains("later") == true, "a later build's row is kept")
    }

    @Test("The iPhone's Projects tab keeps its projects, and hides everything else that is hidden")
    func compactRows() {
        let preferences = SidebarPreferences(store: store)
        for row in SidebarStandardRow.allCases { preferences.setShown(false, row: row) }
        #expect(!preferences.shows(.projects, for: both))
        #expect(preferences.shows(.projects, for: both, compact: true))
        for row in SidebarStandardRow.allCases where row != .projects {
            #expect(!preferences.shows(row, for: both, compact: true))
        }
    }

    @Test("A file from before the order and Combined Lists were stored keeps its choices")
    func earlierFile() throws {
        let store = MemoryStore(
            """
            {"accountsWithoutFavorites":["home"],"groupsFavorites":false,"hiddenRows":["reporting"],"version":1}
            """)
        let preferences = SidebarPreferences(store: store, combinedListsByDefault: true)
        #expect(preferences.hiddenRows(for: both) == [.reporting])
        #expect(preferences.favoriteAccounts(in: both) == [work])
        #expect(!preferences.groupsFavorites(for: both))
        #expect(preferences.orderedRows(for: both, compact: false) == SidebarStandardRow.allCases)
        #expect(preferences.showsCombinedLists(for: both))
        // The version an earlier build reads, with everything it knows.
        preferences.setShowsCombinedLists(false)
        let stored = try #require(store.text)
        #expect(stored.contains(#""version":1"#))
        #expect(stored.contains(#""hiddenRows":["reporting"]"#))
    }

    @Test("One choice that cannot be read does not take the others with it")
    func partlyDamaged() {
        let store = MemoryStore(
            """
            {"accountsWithoutFavorites":["home"],"groupsFavorites":false,"hiddenRows":["reporting"],
            "rowOrder":"up","showsCombinedLists":7,"version":1}
            """)
        let preferences = SidebarPreferences(store: store, combinedListsByDefault: true)
        #expect(preferences.hiddenRows(for: both) == [.reporting])
        #expect(preferences.favoriteAccounts(in: both) == [work])
        #expect(preferences.orderedRows(for: both, compact: false) == SidebarStandardRow.allCases)
        #expect(preferences.showsCombinedLists(for: both))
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
        #expect(SidebarPreferences.isOffered(for: both), "Customize Sidebar stays")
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

    @Test("Hiding a server, the flat list, sorting and Reset keep favorites, groups and their order")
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

        preferences.moveRow(.filters, up: true, for: both, compact: false)
        preferences.setShowsCombinedLists(!preferences.showsCombinedLists)
        preferences.reset()
        #expect(preferences.isDefault)
        #expect(preferences.orderedRows(for: both, compact: false) == SidebarStandardRow.allCases)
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

/// The texts of Favorites and Customize Sidebar against App/Shared/Workspaces/Servers.xcstrings.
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
