import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The favorite projects of all signed-in accounts (issues #56 and #57), as a `Section` for
/// a `List` on the Mac and the iPhone. Shows nothing without favorites and groups.
///
/// Every row names its account. The rows come from ``ServerFavorites`` on this device, so
/// they also show offline and for accounts that are not open. `open` gets a project that may
/// have gone since: the caller switches the account and checks the project there.
struct ServerFavoritesSection: View {
    private let accounts: [StoredAccount]
    private let open: (ProjectRef, WorkspaceID?) -> Void
    private let favorites = ServerFavorites.shared

    @Environment(\.layoutDirection) private var layoutDirection
    @State private var naming: Naming?
    @State private var name = ""

    #if os(iOS)
    /// The smallest side of a control in a row.
    private static let controlSize: CGFloat = 44
    #else
    private static let controlSize: CGFloat = 24
    #endif

    private enum Naming: Equatable {
        /// A new group, for a favorite when one was chosen.
        case new(ProjectRef?)
        case rename(UUID)
    }

    init(accounts: [StoredAccount], open: @escaping (ProjectRef, WorkspaceID?) -> Void) {
        self.accounts = accounts
        self.open = open
    }

    var body: some View {
        let rows = favorites.rows(for: accounts)
        let allowsFavorites = accounts.contains(where: favorites.allowsFavorites)
        if !rows.isEmpty || (allowsFavorites && !favorites.groups.isEmpty) {
            Section {
                favoriteRows(rows.filter { $0.groupID == nil })
                ForEach(favorites.groups) { group in
                    groupRow(group)
                    if !group.isCollapsed {
                        favoriteRows(rows.filter { $0.groupID == group.id })
                    }
                }
            } header: {
                header
            }
        }
    }

    private var header: some View {
        HStack {
            Text(ServerFavoritesText.favorites)
            Spacer(minLength: 0)
            Menu {
                newGroupButton(for: nil)
            } label: {
                menuLabel(ServerFavoritesText.options)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityIdentifier("server-favorites-options")
        }
        // On the header, a single view: a modifier of the section applies to every row.
        .alert(
            isRenaming ? ServerFavoritesText.renameGroup : ServerFavoritesText.newGroup,
            isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
        ) {
            TextField(ServerFavoritesText.groupName, text: $name)
            Button(ServerFavoritesText.cancel, role: .cancel) {}
            Button(ServerFavoritesText.save) { saveName() }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    // MARK: Groups

    private func groupRow(_ group: ServerFavorites.Group) -> some View {
        HStack(spacing: 8) {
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
                    Text(verbatim: group.name).font(.headline)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Self.controlSize)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(group.isCollapsed ? ServerFavoritesText.collapsed : ServerFavoritesText.expanded)
            .accessibilityIdentifier("server-favorites-group-\(group.id.uuidString)")
            Menu {
                Button(ServerFavoritesText.renameGroupAction, systemImage: "pencil") {
                    name = group.name
                    naming = .rename(group.id)
                }
                moveButtons(
                    isFirst: group.id == favorites.groups.first?.id, isLast: group.id == favorites.groups.last?.id
                ) { up in
                    favorites.moveGroup(group.id, up: up)
                }
                Divider()
                Button(ServerFavoritesText.deleteGroup, systemImage: "trash", role: .destructive) {
                    favorites.removeGroup(group.id)
                }
            } label: {
                menuLabel(ServerFavoritesText.groupOptions)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .fixedSize()
            .accessibilityValue(Text(verbatim: group.name))
        }
    }

    private var expandedAngle: Double { layoutDirection == .rightToLeft ? -90 : 90 }

    private var isRenaming: Bool {
        if case .rename = naming { return true }
        return false
    }

    private func newGroupButton(for ref: ProjectRef?) -> some View {
        Button(ServerFavoritesText.newGroupAction, systemImage: "folder.badge.plus") {
            name = ""
            naming = .new(ref)
        }
    }

    private func saveName() {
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

    // MARK: Favorites

    private func favoriteRows(_ rows: [ServerFavorites.Row]) -> some View {
        let shown = rows.map(\.ref)
        return ForEach(rows) { row in
            favoriteRow(row, shown: shown)
        }
        .onMove { from, to in
            favorites.move(shown: shown, fromOffsets: from, toOffset: to)
        }
    }

    private func favoriteRow(_ row: ServerFavorites.Row, shown: [ProjectRef]) -> some View {
        Button {
            open(row.ref, row.workspace)
        } label: {
            HStack(spacing: 8) {
                ProjectColorDot(row.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(projectName: row.name)
                    Text(verbatim: row.accountName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: Self.controlSize)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(projectName: row.name))
        .accessibilityValue(Text(verbatim: row.accountName))
        .accessibilityIdentifier("server-favorite-\(row.ref.owner.storageValue)-\(row.ref.value.rawValue)")
        #if os(iOS)
        .swipeActions(edge: .trailing) { removeButton(row) }
        #endif
        // VoiceOver offers these as actions, so reordering needs no drag.
        .contextMenu {
            moveButtons(isFirst: row.ref == shown.first, isLast: row.ref == shown.last) { up in
                favorites.move(row.ref, up: up, shown: shown)
            }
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
            Divider()
            removeButton(row)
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

    private func menuLabel(_ title: String) -> some View {
        Label(title, systemImage: "ellipsis.circle")
            .labelStyle(.iconOnly)
            .frame(minWidth: Self.controlSize, minHeight: Self.controlSize)
            .contentShape(.rect)
    }
}
