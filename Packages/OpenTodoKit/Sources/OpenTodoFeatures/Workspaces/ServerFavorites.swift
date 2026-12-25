import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoModel

/// Favorite projects across the signed-in accounts (issues #56 and #57), with the names
/// this device gives the accounts.
///
/// One account is open at a time. The others' favorites are therefore shown from what the
/// last snapshot of their account said (``update(account:projects:workspaces:)``), also
/// offline: a project's ID, name, colour and workspace. Nothing is synced, and nothing here
/// opens another account's database or asks its server.
///
/// - Every favorite is keyed by the local account ID and the project ID. Two servers may use
///   the same project ID.
/// - Only an account known to be unencrypted (``SignedInAccount/encryptionEnabled`` is
///   `false`) has favorites. For an encrypted account, or one that is not known, nothing is
///   kept, and what was kept is deleted.
/// - Accounts are stored by their opaque local ID: no server address, user ID or credential.
@MainActor
@Observable
public final class ServerFavorites {
    /// The app's favorites, in `<Application Support>/OpenTodo/server-favorites.json`.
    public static let shared: ServerFavorites = {
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if SwitchingFixture.requested {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            return ServerFavorites(store: ServerFavoritesFile(fileURL: file))
        }
        #endif
        let file = (try? LiveAccounts.defaultDirectory())?.appendingPathComponent("server-favorites.json")
        return ServerFavorites(store: ServerFavoritesFile(fileURL: file))
    }()

    /// A named group of favorites on this device.
    public struct Group: Codable, Hashable, Sendable, Identifiable {
        public let id: UUID
        public fileprivate(set) var name: String
        public fileprivate(set) var isCollapsed = false
    }

    /// A favorite as the sidebar shows it.
    public struct Row: Hashable, Sendable, Identifiable {
        /// Its own type, so it never equals the ID of a project's row in the same `List`.
        public struct ID: Hashable, Sendable {
            public let ref: ProjectRef
        }

        public let ref: ProjectRef
        /// The project's workspace when it was last seen; `nil` on a server without any.
        public let workspace: WorkspaceID?
        public let name: String
        public let color: String?
        public let accountName: String
        public let groupID: UUID?
        public var id: ID { ID(ref: ref) }
    }

    private enum Access {
        case ready
        /// The file could not be read (protected before the first unlock). Tried again later.
        case unavailable
        /// A later build wrote the file. It is left as it is.
        case newerVersion
    }

    private var layout = ServerFavoritesLayout()
    private var access = Access.unavailable
    /// The accounts of the last ``reconcile(accounts:)``. In memory only.
    private var known: [StoredAccount] = []
    /// A change that could not be written yet; the next call tries again.
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private let store: any ServerFavoritesStore

    public init(store: any ServerFavoritesStore) {
        self.store = store
        load()
    }

    /// `false` while the stored favorites cannot be read, or were written by a later build.
    /// Changes are ignored then, so nothing stored is overwritten.
    public var isAvailable: Bool { access == .ready }

    // MARK: Accounts

    /// Only the user's local override belongs in the rename field. The generated
    /// server suffix must never become part of a saved name when the field is accepted.
    public func localName(for account: StoredAccount) -> String? {
        layout.accountNames[account.id.rawValue]
    }

    /// Include the server when two local or default names sound the same apart from case.
    public func displayName(for account: StoredAccount) -> String {
        let name = localName(for: account) ?? Self.defaultName(account)
        let server = account.account.server.displayName
        let isShared = known.contains { other in
            guard other.id != account.id else { return false }
            let otherName = localName(for: other) ?? Self.defaultName(other)
            return name.caseInsensitiveCompare(otherName) == .orderedSame
        }
        return isShared && name.caseInsensitiveCompare(server) != .orderedSame ? "\(name) · \(server)" : name
    }

    /// Names the account on this device. A blank name restores the default.
    public func rename(_ account: StoredAccount, to name: String) {
        change { layout in
            layout.accountNames[account.id.rawValue] = Self.trimmed(name)
        }
    }

    /// Whether the account may have favorites: it is known not to use encryption.
    public func allowsFavorites(_ account: StoredAccount) -> Bool {
        guard account.account.encryptionEnabled == false else { return false }
        // The caller's copy can be older than the last account list.
        guard let current = known.first(where: { $0.id == account.id }) else { return true }
        return current.account.encryptionEnabled == false
    }

    /// Deletes what is kept for accounts that are gone, and the favorites of every account
    /// that may not have any.
    ///
    /// - Parameter accounts: Every stored account. Never pass an empty list because the
    ///   account list could not be read (``AccountManager/isStoreAvailable``): it means that
    ///   nobody is signed in.
    public func reconcile(accounts: [StoredAccount]) {
        if known != accounts { known = accounts }
        let stored = Set(accounts.map(\.id))
        let allowed = Set(accounts.filter(allowsFavorites).map(\.id))
        change { layout in
            layout.accountNames = layout.accountNames.filter { stored.contains(AccountID(rawValue: $0.key)) }
            layout.pins.removeAll { !allowed.contains($0.account) }
        }
    }

    /// Unlike a general list, a cross-server favorite must never silently
    /// redirect a missing ancestor or a revoked workspace to the default.
    public static func canOpen(_ project: ProjectID, in workspace: WorkspaceID?, scope: WorkspaceScope) -> Bool {
        guard
            let destination = destination(
                project, projects: Dictionary(grouping: scope.allProjects, by: \.id), workspaces: scope.workspaces)
        else { return false }
        return !destination.archived && destination.workspace == workspace
    }

    /// The workspace `project` is in and whether it is archived, itself or with a project above it.
    /// `nil` when that can't be told for certain.
    nonisolated static func destination(
        _ project: ProjectID, projects: [ProjectID: [Project]], workspaces: [Workspace]
    ) -> (workspace: WorkspaceID?, archived: Bool)? {
        var id = project
        var archived = false
        var visited = Set<ProjectID>()
        while visited.insert(id).inserted {
            guard let matches = projects[id], matches.count == 1, let item = matches.first,
                !EncryptedValue.isEncrypted(item.name)
            else { return nil }
            archived = archived || item.isArchived
            if let parent = item.parentID {
                id = parent
                continue
            }
            if workspaces.isEmpty && item.workspaceID == nil { return (nil, archived) }
            guard let workspace = item.workspaceID ?? workspaces.first(where: \.isDefault)?.id,
                workspaces.contains(where: { $0.id == workspace })
            else { return nil }
            return (workspace, archived)
        }
        return nil
    }

    /// Refreshes the account's favorites. Other accounts are not touched.
    ///
    /// A favorite whose project is missing was deleted or is no longer shared, so it is
    /// removed with its stored name. An archived project's favorite is hidden until the
    /// project is restored.
    ///
    /// - Parameters:
    ///   - projects: All projects of the account, of every workspace, archived ones
    ///     included. Not a filtered, partial or not yet loaded list.
    ///   - workspaces: All workspaces of the account.
    public func update(account: StoredAccount, projects: [Project], workspaces: [Workspace]) {
        // A ciphertext name shows encryption before the stored account says so.
        let isAllowed = allowsFavorites(account) && !projects.contains { EncryptedValue.isEncrypted($0.name) }
        let byID = Dictionary(grouping: projects, by: \.id)
        change { layout in
            layout.pins = layout.pins.compactMap { pin in
                guard pin.account == account.id else { return pin }
                guard isAllowed, var project = byID[pin.project]?.first,
                    let destination = Self.destination(pin.project, projects: byID, workspaces: workspaces)
                else { return nil }
                project.isArchived = destination.archived
                var pin = pin
                pin.show(project, in: destination.workspace)
                return pin
            }
        }
    }

    // MARK: Favorites

    public func isFavorite(account: StoredAccount, project: ProjectID) -> Bool {
        allowsFavorites(account) && layout.pins.contains { $0.account == account.id && $0.project == project }
    }

    /// Adds the project at the end of the favorites, or removes it. Adds nothing for an
    /// account without favorites (``allowsFavorites(_:)``) or an encrypted name.
    public func toggle(account: StoredAccount, project: Project, workspace: WorkspaceID?) {
        let ref = ProjectRef(project.id, owner: .account(account.id))
        guard !layout.pins.contains(where: { $0.ref == ref }) else { return remove(ref) }
        guard allowsFavorites(account), !EncryptedValue.isEncrypted(project.name) else { return }
        change { layout in
            guard !layout.pins.contains(where: { $0.ref == ref }) else { return }
            layout.pins.append(
                ServerFavoritesLayout.Pin(account: account.id, project: project, workspace: workspace))
        }
    }

    /// Removes a favorite, also of an account that is not open.
    public func remove(_ ref: ProjectRef) {
        change { layout in layout.pins.removeAll { $0.ref == ref } }
    }

    /// The favorites of `accounts` in their order. Leaves out archived projects and every
    /// account that may not have favorites.
    public func rows(for accounts: [StoredAccount]) -> [Row] {
        let allowed = Dictionary(
            accounts.filter(allowsFavorites).map { ($0.id, displayName(for: $0)) },
            uniquingKeysWith: { first, _ in first })
        return layout.pins.compactMap { pin in
            guard !pin.isArchived, let accountName = allowed[pin.account] else { return nil }
            return Row(
                ref: pin.ref, workspace: pin.workspace, name: pin.name, color: pin.color,
                accountName: accountName, groupID: pin.groupID)
        }
    }

    /// Moves rows within one displayed list (`onMove`). `shown` is that list; favorites it
    /// leaves out keep their places.
    public func move(shown: [ProjectRef], fromOffsets: IndexSet, toOffset: Int) {
        let target = min(max(toOffset, 0), shown.count)
        let stays = shown.indices.filter { !fromOffsets.contains($0) }
        let order =
            stays.filter { $0 < target }.map { shown[$0] }
            + shown.indices.filter(fromOffsets.contains).map { shown[$0] }
            + stays.filter { $0 >= target }.map { shown[$0] }
        change { layout in
            let pins = Dictionary(layout.pins.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
            let slots = Set(shown)
            // A stale list must neither lose nor repeat a favorite.
            guard slots.count == shown.count, slots.allSatisfy({ pins[$0] != nil }) else { return }
            var next = order.makeIterator()
            layout.pins = layout.pins.map { pin in
                guard slots.contains(pin.ref), let ref = next.next() else { return pin }
                return pins[ref] ?? pin
            }
        }
    }

    /// Moves one row up or down by one place within `shown`.
    public func move(_ ref: ProjectRef, up: Bool, shown: [ProjectRef]) {
        guard let index = shown.firstIndex(of: ref), shown.indices.contains(up ? index - 1 : index + 1) else { return }
        move(shown: shown, fromOffsets: [index], toOffset: up ? index - 1 : index + 2)
    }

    // MARK: Groups

    public var groups: [Group] { layout.groups }

    /// Adds a group at the end; `nil` for a blank name or while nothing can be stored.
    @discardableResult
    public func addGroup(named name: String) -> UUID? {
        guard let name = Self.trimmed(name) else { return nil }
        let group = Group(id: UUID(), name: name)
        change { layout in layout.groups.append(group) }
        return isAvailable ? group.id : nil
    }

    /// Renames a group; a blank name changes nothing.
    public func renameGroup(_ id: UUID, to name: String) {
        guard let name = Self.trimmed(name) else { return }
        changeGroup(id) { $0.name = name }
    }

    public func toggleGroup(_ id: UUID) {
        changeGroup(id) { $0.isCollapsed.toggle() }
    }

    public func moveGroup(_ id: UUID, up: Bool) {
        change { layout in
            guard let index = layout.groups.firstIndex(where: { $0.id == id }) else { return }
            let other = up ? index - 1 : index + 1
            guard layout.groups.indices.contains(other) else { return }
            layout.groups.swapAt(index, other)
        }
    }

    /// Deletes a group. Its favorites stay, without a group.
    public func removeGroup(_ id: UUID) {
        change { layout in
            layout.groups.removeAll { $0.id == id }
            for index in layout.pins.indices where layout.pins[index].groupID == id {
                layout.pins[index].groupID = nil
            }
        }
    }

    /// Puts a favorite in a group, or in none for `nil`.
    public func setGroup(_ group: UUID?, for ref: ProjectRef) {
        change { layout in
            guard group == nil || layout.groups.contains(where: { $0.id == group }),
                let index = layout.pins.firstIndex(where: { $0.ref == ref })
            else { return }
            layout.pins[index].groupID = group
        }
    }

    private func changeGroup(_ id: UUID, _ apply: (inout Group) -> Void) {
        change { layout in
            guard let index = layout.groups.firstIndex(where: { $0.id == id }) else { return }
            apply(&layout.groups[index])
        }
    }

    // MARK: Storage

    private func change(_ apply: (inout ServerFavoritesLayout) -> Void) {
        if access == .unavailable { load() }
        guard access == .ready else { return }
        var next = layout
        apply(&next)
        if next != layout {
            layout = next
            needsSave = true
        }
        guard needsSave else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        do {
            try store.save(encoder.encode(layout))
            needsSave = false
        } catch {
            // Kept in memory; the next change or snapshot writes it.
        }
    }

    private func load() {
        do {
            let data = try store.load()
            layout = try data.map(ServerFavoritesLayout.init(stored:)) ?? ServerFavoritesLayout()
            access = .ready
        } catch is ServerFavoritesLayout.NewerVersion {
            access = .newerVersion
        } catch {
            access = .unavailable
        }
    }

    private static func defaultName(_ account: StoredAccount) -> String {
        account.account.accountName.flatMap(trimmed) ?? account.account.server.displayName
    }

    private static func trimmed(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

/// What ``ServerFavorites`` stores, as versioned JSON.
struct ServerFavoritesLayout: Codable, Hashable {
    static let currentVersion = 1

    /// A later build wrote the data: it is neither read nor overwritten.
    struct NewerVersion: Error {}

    struct Pin: Codable, Hashable {
        let account: AccountID
        let project: ProjectID
        private(set) var workspace: WorkspaceID?
        private(set) var name: String
        private(set) var color: String?
        private(set) var isArchived: Bool
        var groupID: UUID?

        var ref: ProjectRef { ProjectRef(project, owner: .account(account)) }

        init(account: AccountID, project: Project, workspace: WorkspaceID?) {
            self.account = account
            self.project = project.id
            self.workspace = workspace
            name = project.name
            color = project.color
            isArchived = project.isArchived
        }

        mutating func show(_ project: Project, in workspace: WorkspaceID?) {
            self.workspace = workspace
            name = project.name
            color = project.color
            isArchived = project.isArchived
        }
    }

    private struct Header: Decodable {
        var version: Int
    }

    private var version = Self.currentVersion
    /// The names given on this device, by local account ID.
    var accountNames: [String: String] = [:]
    var groups: [ServerFavorites.Group] = []
    /// In the order shown.
    var pins: [Pin] = []

    init() {}

    /// Reads stored data. Damaged data gives an empty layout: favorites can be added again.
    init(stored data: Data) throws(NewerVersion) {
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.version > Self.currentVersion {
            throw NewerVersion()
        }
        self = (try? decoder.decode(Self.self, from: data)) ?? Self()
        // Repeated IDs would break the lists that show them.
        var groupIDs: Set<UUID> = []
        groups = groups.filter { groupIDs.insert($0.id).inserted }
        var refs: Set<ProjectRef> = []
        pins = pins.filter { refs.insert($0.ref).inserted }
        for index in pins.indices {
            if let group = pins[index].groupID, !groupIDs.contains(group) { pins[index].groupID = nil }
        }
    }
}

/// Where ``ServerFavorites`` keeps its data.
public protocol ServerFavoritesStore: Sendable {
    /// `nil` only when nothing is stored. Throws when that cannot be told.
    func load() throws -> Data?
    func save(_ data: Data) throws
}

/// The favorites as a file, written atomically. It holds project names, so it is treated
/// like the account list (``FileAccountRegistry``): on iOS protected until the first unlock,
/// and kept out of backups.
public struct ServerFavoritesFile: ServerFavoritesStore {
    /// The storage directory could not be found.
    public struct Unavailable: Error {}

    private let fileURL: URL?

    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    public func load() throws -> Data? {
        guard let fileURL else { throw Unavailable() }
        do {
            return try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    public func save(_ data: Data) throws {
        guard let fileURL else { throw Unavailable() }
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        try? AccountManager.excludeFromBackupOnDisk(fileURL)
    }
}
