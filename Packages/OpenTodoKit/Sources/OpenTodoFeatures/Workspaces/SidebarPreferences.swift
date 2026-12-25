import Foundation
import Observation
import OpenTodoCredentials

/// A row of the ordinary sidebar the user may hide (issue #57). The raw values are stored.
///
/// What must stay in reach has no case, so it can never be hidden: the Inbox, Search, Help,
/// Settings, the workspace and server switchers and Customize Sidebar. The cases stand in the
/// default order.
public enum SidebarStandardRow: String, CaseIterable, Hashable, Sendable {
    case today
    case upcoming
    case assigned
    case filters
    case reporting
    /// The project overview with the account's projects below it.
    case projects
    case completed
    case trash

    /// Completed and the Trash stay below everything else, in every order.
    public var isPinnedToEnd: Bool { self == .completed || self == .trash }

    /// Whether the iPhone's Projects tab shows the row. Today and Upcoming are tabs of their own.
    public var isInCompactList: Bool { self != .today && self != .upcoming }

    /// Whether the user may hide the row. The iPhone's Projects tab always shows the projects.
    public func canBeHidden(compact: Bool) -> Bool { !(compact && self == .projects) }
}

extension SidebarItem {
    /// The row the user may hide; `nil` for the Inbox and for a single project.
    public var standardRow: SidebarStandardRow? {
        switch self {
        case .inbox, .project: nil
        case .today: .today
        case .upcoming: .upcoming
        case .assigned: .assigned
        case .filters: .filters
        case .reporting: .reporting
        case .projects: .projects
        case .completed: .completed
        case .trash: .trash
        }
    }
}

extension WideSidebarItem {
    /// The row the user may hide; `nil` for the Inbox, Search, a single project and a label.
    public var standardRow: SidebarStandardRow? {
        switch self {
        case .inbox, .search, .project, .label: nil
        case .today: .today
        case .upcoming: .upcoming
        case .assigned: .assigned
        case .filters: .filters
        case .reporting: .reporting
        case .projects: .projects
        case .completed: .completed
        case .trash: .trash
        }
    }
}

/// How this device shows the sidebar (issue #57): which lists it has, in which order, and what
/// of Favorites it shows.
///
/// The lists follow the choices as soon as an account is signed in. What is about Favorites and
/// Combined Lists needs several servers: with one, those queries answer with the default
/// presentation, and the stored choices wait until there are several again.
///
/// Only the presentation is kept. Favorites, groups and their order stay in
/// ``ServerFavorites``, which this never changes. Accounts are stored by their opaque local
/// ID: no name, server address or content. Nothing is synced.
@MainActor
@Observable
public final class SidebarPreferences {
    private enum Access {
        case ready
        /// The file could not be read (protected before the first unlock). Tried again later.
        case unavailable
        /// A later build wrote the file. It is left as it is.
        case newerVersion
    }

    private var settings = SidebarSettings()
    private var access = Access.unavailable
    /// A change that could not be written yet; the next call tries again.
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private let store: any ServerFavoritesStore
    /// Whether Combined Lists has a row until the user chooses: on the Mac, where nothing else in
    /// the window shows them. The iPhone and iPad have them in the account menu.
    private let combinedListsByDefault: Bool

    /// - Parameter combinedListsByDefault: `nil` for the platform's default.
    public init(store: any ServerFavoritesStore, combinedListsByDefault: Bool? = nil) {
        self.store = store
        #if os(macOS)
        self.combinedListsByDefault = combinedListsByDefault ?? true
        #else
        self.combinedListsByDefault = combinedListsByDefault ?? false
        #endif
        load()
    }

    /// `false` while the stored choices cannot be read, or were written by a later build. The
    /// sidebar has its default presentation then, and changes are ignored.
    public var isAvailable: Bool { access == .ready }

    /// Whether every choice is the default one.
    public var isDefault: Bool { settings == SidebarSettings() }

    /// Tries again to read choices that could not be read before.
    public func loadIfNeeded() {
        if access == .unavailable { load() }
    }

    // MARK: What the sidebar shows

    /// Whether the sidebar can be customized: an account is signed in.
    public static func isOffered(for accounts: [StoredAccount]) -> Bool {
        !accounts.isEmpty
    }

    /// Whether there is anything to switch between, which Favorites and Combined Lists need.
    public static func hasSeveralServers(_ accounts: [StoredAccount]) -> Bool {
        Set(accounts.map(\.id)).count > 1
    }

    /// The standard rows hidden for these accounts; none without an account.
    public func hiddenRows(for accounts: [StoredAccount]) -> Set<SidebarStandardRow> {
        guard Self.isOffered(for: accounts) else { return [] }
        return Set(settings.hiddenRows.compactMap(SidebarStandardRow.init(rawValue:)))
    }

    /// Whether the sidebar shows `row`. `nil`, the ``SidebarItem/standardRow`` of what cannot
    /// be hidden, always shows.
    ///
    /// - Parameter compact: For the iPhone's Projects tab, which always shows the projects.
    public func shows(_ row: SidebarStandardRow?, for accounts: [StoredAccount], compact: Bool = false) -> Bool {
        guard let row, row.canBeHidden(compact: compact) else { return true }
        return !hiddenRows(for: accounts).contains(row)
    }

    /// Every standard row in the order chosen on this device, the hidden ones included: ask
    /// ``shows(_:for:compact:)`` which of them to draw. Completed and the Trash are always last.
    ///
    /// The Mac's sidebar has a fixed order and does not ask.
    ///
    /// - Parameter compact: Only the rows of the iPhone's Projects tab, in the same order.
    public func orderedRows(for accounts: [StoredAccount], compact: Bool) -> [SidebarStandardRow] {
        let rows = Self.isOffered(for: accounts) ? settings.orderedRows : SidebarStandardRow.allCases
        return compact ? rows.filter(\.isInCompactList) : rows
    }

    /// Whether Combined Lists has a row of its own. Never with a single server: there is nothing
    /// to combine.
    public func showsCombinedLists(for accounts: [StoredAccount]) -> Bool {
        Self.hasSeveralServers(accounts) && showsCombinedLists
    }

    /// The accounts whose favorites the sidebar shows.
    public func favoriteAccounts(in accounts: [StoredAccount]) -> [StoredAccount] {
        guard Self.hasSeveralServers(accounts) else { return accounts }
        return accounts.filter { showsFavorites(of: $0.id) }
    }

    /// Whether the favorites stand in their groups (the default) or in one flat list.
    public func groupsFavorites(for accounts: [StoredAccount]) -> Bool {
        !Self.hasSeveralServers(accounts) || groupsFavorites
    }

    // MARK: The choices

    /// The stored choice, whatever the number of accounts.
    public func isShown(_ row: SidebarStandardRow) -> Bool {
        !settings.hiddenRows.contains(row.rawValue)
    }

    public func setShown(_ isShown: Bool, row: SidebarStandardRow) {
        change { settings in
            let others = settings.hiddenRows.subtracting([row.rawValue])
            settings.hiddenRows = isShown ? others : others.union([row.rawValue])
        }
    }

    /// The rows the user may move, in their order: all but Completed and the Trash.
    public func movableRows(for accounts: [StoredAccount], compact: Bool) -> [SidebarStandardRow] {
        orderedRows(for: accounts, compact: compact).filter { !$0.isPinnedToEnd }
    }

    /// Moves rows within ``movableRows(for:compact:)`` (`onMove`). In the compact list the rows it
    /// leaves out keep their places.
    public func moveRows(
        fromOffsets: IndexSet, toOffset: Int, for accounts: [StoredAccount], compact: Bool
    ) {
        let shown = movableRows(for: accounts, compact: compact)
        let target = min(max(toOffset, 0), shown.count)
        let stays = shown.indices.filter { !fromOffsets.contains($0) }
        var order =
            (stays.filter { $0 < target }.map { shown[$0] }
            + shown.indices.filter(fromOffsets.contains).map { shown[$0] }
            + stays.filter { $0 >= target }.map { shown[$0] }).makeIterator()
        let slots = Set(shown)
        change { settings in
            settings.orderedRows = settings.orderedRows.map { slots.contains($0) ? order.next() ?? $0 : $0 }
        }
    }

    /// Moves one row up or down by one place, for the keyboard and assistive technology.
    public func moveRow(_ row: SidebarStandardRow, up: Bool, for accounts: [StoredAccount], compact: Bool) {
        guard canMoveRow(row, up: up, for: accounts, compact: compact),
            let index = movableRows(for: accounts, compact: compact).firstIndex(of: row)
        else { return }
        moveRows(fromOffsets: [index], toOffset: up ? index - 1 : index + 2, for: accounts, compact: compact)
    }

    public func canMoveRow(
        _ row: SidebarStandardRow, up: Bool, for accounts: [StoredAccount], compact: Bool
    ) -> Bool {
        let rows = movableRows(for: accounts, compact: compact)
        guard let index = rows.firstIndex(of: row) else { return false }
        return rows.indices.contains(up ? index - 1 : index + 1)
    }

    /// The stored choice, whatever the number of accounts.
    public var showsCombinedLists: Bool { settings.showsCombinedLists ?? combinedListsByDefault }

    /// Shows or hides the row. The lists themselves stay in reach, and their saved views stay.
    public func setShowsCombinedLists(_ shows: Bool) {
        // The default is not stored, so Reset has nothing to do after it.
        change { [combinedListsByDefault] in
            $0.showsCombinedLists = shows == combinedListsByDefault ? nil : shows
        }
    }

    /// The stored choice, whatever the number of accounts.
    public func showsFavorites(of account: AccountID) -> Bool {
        !settings.accountsWithoutFavorites.contains(account)
    }

    /// Shows or hides an account's rows in Favorites. The favorites themselves stay.
    public func setShowsFavorites(_ shows: Bool, of account: AccountID) {
        change { settings in
            let others = settings.accountsWithoutFavorites.subtracting([account])
            settings.accountsWithoutFavorites = shows ? others : others.union([account])
        }
    }

    /// The stored choice, whatever the number of accounts.
    public var groupsFavorites: Bool { settings.groupsFavorites }

    /// Switches between groups and one flat list. Groups, memberships and order stay.
    public func setGroupsFavorites(_ groups: Bool) {
        change { $0.groupsFavorites = groups }
    }

    /// Restores the default presentation. Favorites and groups stay.
    public func reset() {
        change { $0 = SidebarSettings() }
    }

    /// Forgets the choices for accounts that are gone.
    ///
    /// - Parameter accounts: Every stored account, as for ``ServerFavorites/reconcile(accounts:)``:
    ///   never an empty list because the account list could not be read.
    public func reconcile(accounts: [StoredAccount]) {
        let stored = Set(accounts.map(\.id))
        change { $0.accountsWithoutFavorites.formIntersection(stored) }
    }

    // MARK: Storage

    private func change(_ apply: (inout SidebarSettings) -> Void) {
        loadIfNeeded()
        guard access == .ready else { return }
        var next = settings
        apply(&next)
        if next != settings {
            settings = next
            needsSave = true
        }
        guard needsSave else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            try store.save(encoder.encode(settings))
            needsSave = false
        } catch {
            // Kept in memory; the next change writes it.
        }
    }

    private func load() {
        do {
            settings = try store.load().map(SidebarSettings.init(stored:)) ?? SidebarSettings()
            access = .ready
        } catch is SidebarSettings.NewerVersion {
            access = .newerVersion
        } catch {
            access = .unavailable
        }
    }
}

/// What ``SidebarPreferences`` stores, as versioned JSON.
struct SidebarSettings: Codable, Hashable {
    static let currentVersion = 1

    /// A later build wrote the data: it is neither read nor overwritten.
    struct NewerVersion: Error {}

    private struct Header: Decodable {
        var version: Int
    }

    private var version = Self.currentVersion
    /// Raw values of ``SidebarStandardRow``. One this build does not know is kept and ignored.
    var hiddenRows: Set<String> = []
    var accountsWithoutFavorites: Set<AccountID> = []
    var groupsFavorites = true
    // Added in 1.1 without a new version: an earlier build reads the file as before.
    /// `nil` until the user chooses otherwise than the platform.
    var showsCombinedLists: Bool?
    /// Raw values of ``SidebarStandardRow`` in the user's order; `nil` for the default order. One
    /// this build does not know is kept and ignored.
    private var rowOrder: [String]?

    init() {}

    /// Reads stored data. Damaged data gives the defaults, which show everything.
    init(stored data: Data) throws(NewerVersion) {
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > Self.currentVersion {
            throw NewerVersion()
        }
        self = (try? decoder.decode(Self.self, from: data)) ?? Self()
    }

    /// One choice that cannot be read must not take the others with it.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hiddenRows = (try? values.decode(Set<String>.self, forKey: .hiddenRows)) ?? []
        accountsWithoutFavorites =
            (try? values.decode(Set<AccountID>.self, forKey: .accountsWithoutFavorites)) ?? []
        groupsFavorites = (try? values.decode(Bool.self, forKey: .groupsFavorites)) ?? true
        showsCombinedLists = try? values.decode(Bool.self, forKey: .showsCombinedLists)
        rowOrder = try? values.decode([String].self, forKey: .rowOrder)
    }

    /// Every row once. A row the stored order does not name stands where the default has it: behind
    /// the row that comes before it there.
    var orderedRows: [SidebarStandardRow] {
        get {
            guard let rowOrder else { return SidebarStandardRow.allCases }
            var seen: Set<SidebarStandardRow> = []
            var rows = rowOrder.compactMap(SidebarStandardRow.init(rawValue:)).filter { seen.insert($0).inserted }
            for (index, row) in SidebarStandardRow.allCases.enumerated() where !seen.contains(row) {
                let before = SidebarStandardRow.allCases[..<index].last.flatMap(rows.firstIndex(of:))
                rows.insert(row, at: before.map { $0 + 1 } ?? 0)
            }
            return rows.filter { !$0.isPinnedToEnd } + SidebarStandardRow.allCases.filter(\.isPinnedToEnd)
        }
        set {
            let unknown = (rowOrder ?? []).filter { SidebarStandardRow(rawValue: $0) == nil }
            rowOrder =
                newValue == SidebarStandardRow.allCases && unknown.isEmpty
                ? nil : newValue.map(\.rawValue) + unknown
        }
    }
}

/// Keeps nothing: the choices of fixture data, tests and previews last for one launch and
/// never touch the user's own.
public struct TransientSidebarStore: ServerFavoritesStore {
    public init() {}
    public func load() -> Data? { nil }
    public func save(_ data: Data) {}
}
