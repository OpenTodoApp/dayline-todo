import Foundation
import Observation
import OpenTodoCredentials

/// A row of the ordinary sidebar the user may hide (issue #57). The raw values are stored.
///
/// What must stay in reach has no case, so it can never be hidden: the Inbox, Search, Help,
/// Settings, the workspace and server switchers and Edit Sidebar.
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

/// How this device shows the sidebar when several servers are signed in (issue #57).
///
/// With fewer than two accounts nothing here applies: every query answers with the default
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

    public init(store: any ServerFavoritesStore) {
        self.store = store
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

    /// Whether the sidebar can be customized: several accounts are signed in.
    public static func isOffered(for accounts: [StoredAccount]) -> Bool {
        Set(accounts.map(\.id)).count > 1
    }

    /// The standard rows hidden for these accounts; none with fewer than two.
    public func hiddenRows(for accounts: [StoredAccount]) -> Set<SidebarStandardRow> {
        guard Self.isOffered(for: accounts) else { return [] }
        return Set(settings.hiddenRows.compactMap(SidebarStandardRow.init(rawValue:)))
    }

    /// Whether the sidebar shows `row`. `nil`, the ``SidebarItem/standardRow`` of what cannot
    /// be hidden, always shows.
    public func shows(_ row: SidebarStandardRow?, for accounts: [StoredAccount]) -> Bool {
        guard let row else { return true }
        return !hiddenRows(for: accounts).contains(row)
    }

    /// The accounts whose favorites the sidebar shows.
    public func favoriteAccounts(in accounts: [StoredAccount]) -> [StoredAccount] {
        guard Self.isOffered(for: accounts) else { return accounts }
        return accounts.filter { showsFavorites(of: $0.id) }
    }

    /// Whether the favorites stand in their groups (the default) or in one flat list.
    public func groupsFavorites(for accounts: [StoredAccount]) -> Bool {
        !Self.isOffered(for: accounts) || groupsFavorites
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

    init() {}

    /// Reads stored data. Damaged data gives the defaults, which show everything.
    init(stored data: Data) throws(NewerVersion) {
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > Self.currentVersion {
            throw NewerVersion()
        }
        self = (try? decoder.decode(Self.self, from: data)) ?? Self()
    }
}

/// Keeps nothing: the choices of fixture data, tests and previews last for one launch and
/// never touch the user's own.
public struct TransientSidebarStore: ServerFavoritesStore {
    public init() {}
    public func load() -> Data? { nil }
    public func save(_ data: Data) {}
}
