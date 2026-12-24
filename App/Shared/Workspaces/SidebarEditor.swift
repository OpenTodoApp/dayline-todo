import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension SidebarPreferences {
    /// The app's choices, in `<Application Support>/OpenTodo/sidebar-preferences.json`.
    /// Fixture data, the fake sign-in and tests keep theirs in memory.
    static let shared = SidebarPreferences(store: sharedStore)

    private static var sharedStore: any ServerFavoritesStore {
        guard AppLaunchMode.current == .live, NSClassFromString("XCTestCase") == nil else {
            return TransientSidebarStore()
        }
        return ServerFavoritesFile(
            fileURL: (try? LiveAccounts.defaultDirectory())?.appendingPathComponent("sidebar-preferences.json"))
    }
}

/// The sheet that edits ``SidebarPreferences`` and the groups of favorites: which lists show,
/// on iPhone and iPad also in which order, and with several servers what the favorites show.
///
/// Every choice applies at once and can be reached with the keyboard and with VoiceOver. Reset
/// asks first. It takes back what this sheet chose, never a favorite or a group.
///
/// The Mac keeps the order of its lists: ⌘1 to ⌘4 and the help follow it.
struct SidebarEditor: View {
    private let accounts: [StoredAccount]
    private let preferences: SidebarPreferences
    private let isCompact: Bool
    private let favorites = ServerFavorites.shared

    @Environment(\.dismiss) private var dismiss
    @State private var naming: FavoriteGroupNaming?
    @State private var asksToReset = false

    /// - Parameters:
    ///   - accounts: Every signed-in account.
    ///   - compact: For the iPhone's Projects tab: without Today and Upcoming, which have a
    ///     tab of their own, and with the projects always shown.
    init(accounts: [StoredAccount], preferences: SidebarPreferences = .shared, compact: Bool = false) {
        self.accounts = accounts
        self.preferences = preferences
        isCompact = compact
    }

    var body: some View {
        content
            .namesFavoriteGroup($naming)
            .confirmationDialog(
                ServerFavoritesText.resetQuestion, isPresented: $asksToReset, titleVisibility: .visible
            ) {
                Button(ServerFavoritesText.reset, role: .destructive) { preferences.reset() }
                    .accessibilityIdentifier("sidebar-editor-reset-confirm")
                Button(ServerFavoritesText.cancel, role: .cancel) {}
            } message: {
                Text(ServerFavoritesText.resetNote)
            }
            .onAppear { preferences.loadIfNeeded() }
    }

    private var hasSeveralServers: Bool { SidebarPreferences.hasSeveralServers(accounts) }

    // MARK: The two platforms

    #if os(macOS)
    private var content: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ServerFavoritesText.customizeSidebar)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(ServerFavoritesText.appliesAtOnce)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 4)

            Form {
                Section {
                    Toggle(isOn: .constant(true)) {
                        Text("Inbox")
                        Text(ServerFavoritesText.alwaysShown)
                    }
                    .disabled(true)
                    .accessibilityIdentifier("sidebar-editor-inbox")
                    ForEach(SidebarStandardRow.allCases, id: \.self, content: rowToggle)
                } header: {
                    Text(ServerFavoritesText.lists)
                }
                if hasSeveralServers {
                    Section {
                        combinedListsToggle
                        groupsToggle
                        groupRows
                    } header: {
                        Text(ServerFavoritesText.favorites)
                    }
                    servers
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.checkbox)
            .disabled(!preferences.isAvailable)

            Divider()
            // Outside the form, so both stay in sight however many groups and servers there are.
            HStack {
                resetButton
                Spacer()
                Button(ServerFavoritesText.done) { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("sidebar-editor-done")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .onExitCommand { dismiss() }
        .frame(width: 420)
        .frame(minHeight: 420, idealHeight: hasSeveralServers ? 600 : 530, maxHeight: 720)
    }
    #else
    private var content: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        ForEach(movableRows, id: \.self, content: movableRow)
                            .onMove { from, to in
                                preferences.moveRows(
                                    fromOffsets: from, toOffset: to, for: accounts, compact: isCompact)
                            }
                    } header: {
                        Text(ServerFavoritesText.lists)
                    } footer: {
                        Text(isCompact ? ServerFavoritesText.appliesAtOnce : ServerFavoritesText.inboxStays)
                    }
                    Section {
                        ForEach(pinnedRows, id: \.self, content: rowToggle)
                    } header: {
                        Text(ServerFavoritesText.pinnedToEnd)
                    }
                    if hasSeveralServers {
                        Section {
                            combinedListsToggle
                            groupsToggle
                            groupRows
                        } header: {
                            Text(ServerFavoritesText.favorites)
                        }
                        servers
                    }
                    Section {
                        resetButton
                    } footer: {
                        Text(ServerFavoritesText.resetNote)
                    }
                }
                .disabled(!preferences.isAvailable)
            }
            .toggleStyle(SidebarCheckStyle())
            // The grips show at once: sorting is what the rows are for here.
            .environment(\.editMode, .constant(.active))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ServerFavoritesText.done) { dismiss() }
                        .accessibilityIdentifier("sidebar-editor-done")
                }
            }
        }
    }

    /// The Projects tab is a list of its own, not a sidebar.
    private var title: Text {
        isCompact
            ? Text("Customize Entries", tableName: "AccountMenu") : Text(ServerFavoritesText.customizeSidebar)
    }

    private var movableRows: [SidebarStandardRow] {
        preferences.movableRows(for: accounts, compact: isCompact)
    }

    private var pinnedRows: [SidebarStandardRow] {
        preferences.orderedRows(for: accounts, compact: isCompact).filter(\.isPinnedToEnd)
    }

    /// Its place can be changed by dragging the grip, or with the actions VoiceOver, Switch
    /// Control and a keyboard have.
    private func movableRow(_ row: SidebarStandardRow) -> some View {
        rowToggle(row)
            .contextMenu {
                moveButton(row, up: true)
                moveButton(row, up: false)
            }
            .accessibilityActions {
                moveButton(row, up: true)
                moveButton(row, up: false)
            }
    }

    @ViewBuilder private func moveButton(_ row: SidebarStandardRow, up: Bool) -> some View {
        if preferences.canMoveRow(row, up: up, for: accounts, compact: isCompact) {
            Button(
                up ? ServerFavoritesText.moveUp : ServerFavoritesText.moveDown,
                systemImage: up ? "arrow.up" : "arrow.down"
            ) {
                preferences.moveRow(row, up: up, for: accounts, compact: isCompact)
                AccessibilityNotification.Announcement(place(of: row)).post()
            }
        }
    }

    /// "Projects, 2 of 6", after a move that VoiceOver can't see.
    private func place(of row: SidebarStandardRow) -> String {
        let rows = movableRows
        let position = (rows.firstIndex(of: row) ?? 0) + 1
        return ServerText.place(of: row.name, position: position, count: rows.count)
    }
    #endif

    // MARK: Lists

    private func rowToggle(_ row: SidebarStandardRow) -> some View {
        let canBeHidden = row.canBeHidden(compact: isCompact)
        return Toggle(
            isOn: Binding {
                !canBeHidden || preferences.isShown(row)
            } set: { isShown in
                preferences.setShown(isShown, row: row)
            }
        ) {
            Text(verbatim: row.name)
            if !canBeHidden { Text(ServerFavoritesText.alwaysShown) }
        }
        .disabled(!canBeHidden)
        .accessibilityIdentifier("sidebar-editor-row-\(row.rawValue)")
    }

    // MARK: Favorites

    private var combinedListsToggle: some View {
        Toggle(
            isOn: Binding {
                preferences.showsCombinedLists
            } set: { shows in
                preferences.setShowsCombinedLists(shows)
            }
        ) {
            Text(verbatim: ServerText.combinedLists)
        }
        .accessibilityIdentifier("sidebar-editor-combined-lists")
    }

    private var groupsToggle: some View {
        Toggle(
            isOn: Binding {
                preferences.groupsFavorites
            } set: { groups in
                preferences.setGroupsFavorites(groups)
            }
        ) {
            Text(ServerFavoritesText.groupFavorites)
            Text(ServerFavoritesText.groupFavoritesNote)
        }
        .accessibilityIdentifier("sidebar-editor-groups")
    }

    /// The groups with their commands in sight: elsewhere they are only in a context menu.
    @ViewBuilder private var groupRows: some View {
        if preferences.groupsFavorites {
            ForEach(favorites.groups) { group in
                HStack(spacing: 4) {
                    Text(verbatim: group.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    groupButton(ServerFavoritesText.moveUp, "arrow.up", group) {
                        favorites.moveGroup(group.id, up: true)
                    }
                    .disabled(group.id == favorites.groups.first?.id)
                    groupButton(ServerFavoritesText.moveDown, "arrow.down", group) {
                        favorites.moveGroup(group.id, up: false)
                    }
                    .disabled(group.id == favorites.groups.last?.id)
                    groupButton(ServerFavoritesText.renameGroupAction, "pencil", group) {
                        naming = .rename(group.id)
                    }
                    groupButton(ServerFavoritesText.deleteGroup, "trash", group) {
                        favorites.removeGroup(group.id)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("sidebar-editor-group-\(group.id.uuidString)")
            }
            Button(ServerFavoritesText.newGroupAction, systemImage: "plus") { naming = .new(nil) }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("sidebar-editor-new-group")
        }
    }

    /// The group's name is in the label, because VoiceOver reads the buttons one by one.
    private func groupButton(
        _ title: String, _ symbol: String, _ group: ServerFavorites.Group, action: @escaping () -> Void
    ) -> some View {
        #if os(iOS)
        let side: CGFloat = 44
        #else
        let side: CGFloat = 22
        #endif
        return Button(action: action) {
            Image(systemName: symbol)
                .frame(minWidth: side, minHeight: side)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(Text(verbatim: title + ", " + group.name))
    }

    /// The accounts that may have favorites, by the name this device gives them.
    @ViewBuilder private var servers: some View {
        let offered = accounts.filter(favorites.allowsFavorites)
        if !offered.isEmpty {
            Section {
                ForEach(offered) { account in
                    Toggle(
                        isOn: Binding {
                            preferences.showsFavorites(of: account.id)
                        } set: { shows in
                            preferences.setShowsFavorites(shows, of: account.id)
                        }
                    ) {
                        // The server below the name unless the name says it: two accounts can
                        // have the same local name.
                        let name = favorites.displayName(for: account)
                        let server = account.account.server.displayName
                        Text(verbatim: name)
                        if !name.contains(server) { Text(verbatim: server) }
                    }
                    .accessibilityIdentifier("sidebar-editor-server-\(account.id.rawValue)")
                }
            } header: {
                Text(ServerFavoritesText.showFavoritesFrom)
            } footer: {
                Text(ServerFavoritesText.hiddenFavoritesNote)
            }
        }
    }

    private var resetButton: some View {
        Button(ServerFavoritesText.resetToDefault) { asksToReset = true }
            .disabled(preferences.isDefault || !preferences.isAvailable)
            .accessibilityIdentifier("sidebar-editor-reset")
    }
}

#if os(iOS)
/// A check mark before the title, so the row's end is free for its grip. Assistive technology
/// and the tests get the switch it stands for.
private struct SidebarCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Check(configuration: configuration)
    }

    private struct Check: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            Button {
                configuration.isOn.toggle()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(configuration.isOn ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondary))
                    VStack(alignment: .leading, spacing: 2) { configuration.label }
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 44)
                .opacity(isEnabled ? 1 : 0.5)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.switch)
            }
        }
    }
}
#endif
