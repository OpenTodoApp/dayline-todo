import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Combined Lists and the favorite projects of all signed-in accounts (issues #56 and #57), as
/// a `Section` for a `List` on the Mac and the iPhone. Shows nothing without any of them.
///
/// The rows come from ``ServerFavorites`` on this device, so they also show offline and for
/// accounts that are not open. `open` gets a project that may have gone since: the caller
/// switches the account and checks the project there. No row shows a count or the progress of
/// a project on another server, which this device does not know.
///
/// What can be done with a favorite, a group and the section is in their context menus, which
/// VoiceOver offers as actions, and in ``SidebarEditor``.
///
/// ``SidebarPreferences`` can hide an account's rows or show all rows as one list without
/// the groups. Both only change what is drawn here.
struct ServerFavoritesSection: View {
    private let accounts: [StoredAccount]
    private let workspaces: WorkspaceSwitcherModel?
    private let combinedLists: Binding<Bool>?
    private let onHideCombinedLists: (() -> Void)?
    private let onCustomize: (() -> Void)?
    private let open: (ProjectRef, WorkspaceID?) -> Void
    private let favorites = ServerFavorites.shared
    private let preferences: SidebarPreferences

    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    @Environment(\.serverAccounts) private var serverAccounts
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var naming: FavoriteGroupNaming?

    #if os(iOS)
    /// The smallest side of a control in a row.
    private static let controlSize: CGFloat = 44
    /// Large text wraps, so that both servers of the same project can be told apart.
    private static let nameLines: Int? = nil
    private static let placeLines: Int? = nil
    #else
    private static let controlSize: CGFloat = 24
    /// As the projects below. The tooltip has the whole of it.
    private static let nameLines: Int? = 2
    private static let placeLines: Int? = 1
    #endif

    /// - Parameters:
    ///   - accounts: Every signed-in account, also those whose favorites are hidden.
    ///   - workspaces: The open account's workspaces. With them a row names its server, or
    ///     its workspace, only when opening it changes the one the lists show. Without them
    ///     every row names its server.
    ///   - combinedLists: Opens Combined Lists from a row of its own, unless
    ///     ``SidebarPreferences`` hides it. `nil` where they have another place.
    ///   - onHideCombinedLists: "Hide “Combined Lists”" in that row's menu.
    ///   - onCustomize: "Customize Sidebar…" in the menus.
    init(
        accounts: [StoredAccount], preferences: SidebarPreferences = .shared,
        workspaces: WorkspaceSwitcherModel? = nil, combinedLists: Binding<Bool>? = nil,
        onHideCombinedLists: (() -> Void)? = nil, onCustomize: (() -> Void)? = nil,
        open: @escaping (ProjectRef, WorkspaceID?) -> Void
    ) {
        self.accounts = accounts
        self.preferences = preferences
        self.workspaces = workspaces
        self.combinedLists = combinedLists
        self.onHideCombinedLists = onHideCombinedLists
        self.onCustomize = onCustomize
        self.open = open
    }

    var body: some View {
        let shownAccounts = preferences.favoriteAccounts(in: accounts)
        let rows = favorites.rows(for: shownAccounts)
        let allowsFavorites = shownAccounts.contains(where: favorites.allowsFavorites)
        let showsGroups = isGrouped && allowsFavorites && !favorites.groups.isEmpty
        if showsCombinedLists || !rows.isEmpty || showsGroups {
            Section {
                if showsCombinedLists, let combinedLists { combinedListsRow(combinedLists) }
                if isGrouped {
                    favoriteRows(rows.filter { $0.groupID == nil })
                    ForEach(favorites.groups) { group in
                        groupRow(group)
                        if !group.isCollapsed {
                            favoriteRows(rows.filter { $0.groupID == group.id }, isIndented: true)
                        }
                    }
                } else {
                    favoriteRows(rows)
                }
            } header: {
                header
            }
        }
    }

    /// The flat list shows no groups, so it offers none of their commands.
    private var isGrouped: Bool { preferences.groupsFavorites(for: accounts) }

    private var header: some View {
        Text(ServerFavoritesText.favorites)
            #if os(iOS)
            // As the headings the wide sidebar draws itself. The Mac's are the system's.
            .foregroundStyle(.secondaryTextOnFill)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .contextMenu {
                if isGrouped { newGroupButton(for: nil) }
                customizeButton
            }
            .accessibilityIdentifier("server-favorites-header")
            // On the header, a single view: a modifier of the section applies to every row.
            .namesFavoriteGroup($naming)
    }

    @ViewBuilder private var customizeButton: some View {
        if let onCustomize {
            Button(ServerFavoritesText.customizeSidebarAction, systemImage: "slider.horizontal.3", action: onCustomize)
        }
    }

    // MARK: Combined Lists

    /// Combined Lists leave encrypted accounts out, so an open one has no use for them. A
    /// change of server only dims the row: it would jump away under the pointer otherwise.
    private var showsCombinedLists: Bool {
        guard combinedLists != nil, preferences.showsCombinedLists(for: accounts) else { return false }
        return serverAccounts?.session?.account?.account.encryptionEnabled == false
    }

    private func combinedListsRow(_ presentation: Binding<Bool>) -> some View {
        Button {
            presentation.wrappedValue = true
        } label: {
            Label {
                Text("Combined Lists", tableName: "Servers")
                    .lineLimit(Self.nameLines)
            } icon: {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(sidebarStyle.combinedListsTint)
                    .iconColumn()
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: Self.controlSize, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(serverAccounts?.session?.canShowCombinedLists != true)
        .accessibilityIdentifier("combined-lists")
        .contextMenu {
            if let onHideCombinedLists {
                Button(
                    ServerText.hide(ServerText.combinedLists),
                    systemImage: "eye.slash", action: onHideCombinedLists)
                Divider()
            }
            customizeButton
        }
    }

    // MARK: Groups

    private func groupRow(_ group: ServerFavorites.Group) -> some View {
        Button {
            favorites.toggleGroup(group.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.forward")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(group.isCollapsed ? 0 : expandedAngle))
                    .frame(minWidth: 14)
                    .accessibilityHidden(true)
                Text(verbatim: group.name).fontWeight(.medium)
                Spacer(minLength: 0)
            }
            .frame(minHeight: Self.controlSize)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: group.name))
        .accessibilityValue(group.isCollapsed ? ServerFavoritesText.collapsed : ServerFavoritesText.expanded)
        .accessibilityIdentifier("server-favorites-group-\(group.id.uuidString)")
        .contextMenu {
            Button(ServerFavoritesText.renameGroupAction, systemImage: "pencil") { naming = .rename(group.id) }
            moveButtons(
                isFirst: group.id == favorites.groups.first?.id, isLast: group.id == favorites.groups.last?.id
            ) { up in
                favorites.moveGroup(group.id, up: up)
            }
            Divider()
            Button(ServerFavoritesText.deleteGroup, systemImage: "trash", role: .destructive) {
                favorites.removeGroup(group.id)
            }
            if onCustomize != nil {
                Divider()
                customizeButton
            }
        }
    }

    private var expandedAngle: Double { layoutDirection == .rightToLeft ? -90 : 90 }

    private func newGroupButton(for ref: ProjectRef?) -> some View {
        Button(ServerFavoritesText.newGroupAction, systemImage: "folder.badge.plus") { naming = .new(ref) }
    }

    // MARK: Favorites

    private func favoriteRows(_ rows: [ServerFavorites.Row], isIndented: Bool = false) -> some View {
        let shown = rows.map(\.ref)
        return ForEach(rows) { row in
            favoriteRow(row, shown: shown, isIndented: isIndented)
        }
        .onMove { from, to in
            favorites.move(shown: shown, fromOffsets: from, toOffset: to)
        }
    }

    private func favoriteRow(_ row: ServerFavorites.Row, shown: [ProjectRef], isIndented: Bool) -> some View {
        let place = FavoritePlace(
            row, accounts: accounts, open: serverAccounts?.session?.account?.id, workspaces: workspaces)
        return Button {
            open(row.ref, row.workspace)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(projectName: row.name).lineLimit(Self.nameLines)
                    if let line = place.line {
                        HStack(spacing: 4) {
                            if place.needsSignIn {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(StatusTint(.attention))
                            }
                            line.lineLimit(Self.placeLines).truncationMode(.middle)
                        }
                        .font(.caption)
                        // On the sidebar's gray, where `.secondary` is too light.
                        .foregroundStyle(.secondaryText)
                    }
                }
            } icon: {
                ProjectColorDot(row.color).iconColumn()
            }
            .frame(maxWidth: .infinity, minHeight: Self.controlSize, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.leading, isIndented ? 12 : 0)
        .help(Text(verbatim: place.title))
        // The row can leave out the server. What it says must not depend on that.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: place.title))
        .accessibilityValue(place.needsSignIn ? Text("Sign In Again", tableName: "Servers") : Text(verbatim: ""))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(row.ref, row.workspace) }
        .accessibilityIdentifier("server-favorite-\(row.ref.owner.storageValue)-\(row.ref.value.rawValue)")
        #if os(iOS)
        .swipeActions(edge: .trailing) { removeButton(row) }
        #endif
        // VoiceOver offers these as actions, so reordering needs no drag.
        .contextMenu {
            moveButtons(isFirst: row.ref == shown.first, isLast: row.ref == shown.last) { up in
                favorites.move(row.ref, up: up, shown: shown)
            }
            if isGrouped { groupMenu(row) }
            Divider()
            removeButton(row)
            if onCustomize != nil {
                Divider()
                customizeButton
            }
        }
    }

    private func groupMenu(_ row: ServerFavorites.Row) -> some View {
        Menu(ServerFavoritesText.moveToGroup, systemImage: "folder") {
            if row.groupID != nil {
                Button(ServerFavoritesText.noGroup) { favorites.setGroup(nil, for: row.ref) }
            }
            ForEach(favorites.groups.filter { $0.id != row.groupID }) { group in
                Button {
                    favorites.setGroup(group.id, for: row.ref)
                } label: {
                    Text(verbatim: group.name)
                }
            }
            Divider()
            newGroupButton(for: row.ref)
        }
    }

    private func removeButton(_ row: ServerFavorites.Row) -> some View {
        Button(ServerFavoritesText.remove, systemImage: "star.slash") {
            favorites.remove(row.ref)
        }
    }

    // MARK: Shared parts

    @ViewBuilder
    private func moveButtons(
        isFirst: Bool, isLast: Bool, move: @escaping (_ up: Bool) -> Void
    ) -> some View {
        Button(ServerFavoritesText.moveUp, systemImage: "arrow.up") { move(true) }
            .disabled(isFirst)
        Button(ServerFavoritesText.moveDown, systemImage: "arrow.down") { move(false) }
            .disabled(isLast)
    }
}

/// Where a favorite leads: what its row says below the project's name, and what VoiceOver and
/// the tooltip say in any case.
@MainActor
struct FavoritePlace {
    /// `nil` when the project is on the server and in the workspace that the lists show.
    let line: Text?
    let needsSignIn: Bool
    /// "Garden, Home", with the workspace where that is named.
    let title: String

    /// - Parameters:
    ///   - open: The open account.
    ///   - workspaces: As for ``ServerFavoritesSection``.
    init(
        _ row: ServerFavorites.Row, accounts: [StoredAccount], open: StoredAccount.ID?,
        workspaces: WorkspaceSwitcherModel?
    ) {
        needsSignIn = accounts.contains { row.ref.owner == .account($0.id) && $0.status != .active }
        var workspace: Workspace?
        if let workspaces, let open, row.ref.owner == .account(open) {
            // One workspace, or none known: there is nothing to change to.
            if workspaces.isVisible, let id = row.workspace, id != workspaces.scopeID {
                workspace = workspaces.workspaces.first { $0.id == id }
            }
            line = needsSignIn ? Text(verbatim: row.accountName) : workspace.map { WorkspaceText.name(of: $0) }
        } else {
            line = Text(verbatim: row.accountName)
        }
        let place = workspace.map { WorkspaceText.title(of: $0, on: row.accountName) } ?? row.accountName
        title = StructureNamePresentation.text(.project, row.name) + ", " + place
    }
}

extension SidebarStyle {
    /// Combined Lists' symbol, in step with ``tint(for:)``.
    var combinedListsTint: AnyShapeStyle {
        switch self {
        case .clear: AnyShapeStyle(.accentText)
        case .color: AnyShapeStyle(Color.cyan)
        case .compact: AnyShapeStyle(.secondaryText)
        }
    }
}

// MARK: - Naming a group

/// Which group the name dialog is about.
enum FavoriteGroupNaming: Equatable {
    /// A new group, for a favorite when one was chosen.
    case new(ProjectRef?)
    case rename(UUID)
}

extension View {
    /// The dialog that names a new group of favorites or renames one, for the sidebar and
    /// ``SidebarEditor``.
    func namesFavoriteGroup(_ naming: Binding<FavoriteGroupNaming?>) -> some View {
        modifier(FavoriteGroupNameDialog(naming: naming))
    }
}

private struct FavoriteGroupNameDialog: ViewModifier {
    @Binding var naming: FavoriteGroupNaming?
    @State private var name = ""
    private let favorites = ServerFavorites.shared

    private var isRenaming: Bool {
        if case .rename = naming { return true }
        return false
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: naming) { _, naming in
                switch naming {
                case .new: name = ""
                case let .rename(id): name = favorites.groups.first { $0.id == id }?.name ?? ""
                case nil: break
                }
            }
            .alert(
                isRenaming ? ServerFavoritesText.renameGroup : ServerFavoritesText.newGroup,
                isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
            ) {
                TextField(ServerFavoritesText.groupName, text: $name)
                Button(ServerFavoritesText.cancel, role: .cancel) {}
                Button(ServerFavoritesText.save) { save() }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
    }

    private func save() {
        switch naming {
        case let .new(ref):
            if let group = favorites.addGroup(named: name), let ref { favorites.setGroup(group, for: ref) }
        case let .rename(group):
            favorites.renameGroup(group, to: name)
        case nil:
            break
        }
        naming = nil
    }
}
