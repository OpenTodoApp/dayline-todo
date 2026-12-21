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

/// "Edit Sidebar…" with its sheet (issue #57), for a row or a bar of the sidebar. Shows
/// nothing with fewer than two accounts.
///
/// It presents the sheet itself, so it does not work inside a `Menu`: there, present
/// ``SidebarEditor`` from a view that stays.
struct SidebarEditButton: View {
    private let accounts: [StoredAccount]
    private let preferences: SidebarPreferences

    @State private var isEditing = false

    #if os(iOS)
    private static let minHeight: CGFloat = 44
    #else
    private static let minHeight: CGFloat = 32
    #endif

    /// - Parameter accounts: Every signed-in account.
    init(accounts: [StoredAccount], preferences: SidebarPreferences = .shared) {
        self.accounts = accounts
        self.preferences = preferences
    }

    var body: some View {
        if SidebarPreferences.isOffered(for: accounts) {
            Button {
                isEditing = true
            } label: {
                Label(ServerFavoritesText.editSidebarAction, systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity, minHeight: Self.minHeight, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sidebar-edit")
            .sheet(isPresented: $isEditing) {
                SidebarEditor(accounts: accounts, preferences: preferences)
            }
            #if os(iOS)
            .coversWindow(while: isEditing)
            #endif
        }
    }
}

/// The sheet that edits ``SidebarPreferences``. Every choice is a labelled switch, applies at
/// once and can be reached with the keyboard.
struct SidebarEditor: View {
    private let accounts: [StoredAccount]
    private let preferences: SidebarPreferences
    private let favorites = ServerFavorites.shared

    @Environment(\.dismiss) private var dismiss

    /// - Parameter accounts: Every signed-in account.
    init(accounts: [StoredAccount], preferences: SidebarPreferences = .shared) {
        self.accounts = accounts
        self.preferences = preferences
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    rows
                    favoritesLayout
                    servers
                    reset
                }
                .disabled(!preferences.isAvailable)
            }
            .formStyle(.grouped)
            .navigationTitle(ServerFavoritesText.editSidebar)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ServerFavoritesText.done) { dismiss() }
                        .accessibilityIdentifier("sidebar-editor-done")
                }
            }
        }
        .onAppear { preferences.loadIfNeeded() }
        #if os(macOS)
        .onExitCommand { dismiss() }
        .frame(minWidth: 430, minHeight: 480)
        #endif
    }

    private var rows: some View {
        Section {
            ForEach(SidebarStandardRow.allCases, id: \.self) { row in
                Toggle(
                    isOn: Binding {
                        preferences.isShown(row)
                    } set: { isShown in
                        preferences.setShown(isShown, row: row)
                    }
                ) {
                    title(of: row)
                }
                .accessibilityIdentifier("sidebar-editor-row-\(row.rawValue)")
            }
        } header: {
            Text(ServerFavoritesText.showInSidebar)
        } footer: {
            Text(ServerFavoritesText.alwaysShown)
        }
    }

    private var favoritesLayout: some View {
        Section {
            Toggle(
                ServerFavoritesText.groupFavorites,
                isOn: Binding {
                    preferences.groupsFavorites
                } set: { groups in
                    preferences.setGroupsFavorites(groups)
                }
            )
            .accessibilityIdentifier("sidebar-editor-groups")
        } header: {
            Text(ServerFavoritesText.favorites)
        } footer: {
            Text(ServerFavoritesText.groupFavoritesNote)
        }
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
                        serverName(of: account)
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

    private var reset: some View {
        Section {
            Button(ServerFavoritesText.resetSidebar) { preferences.reset() }
                .disabled(preferences.isDefault)
                .accessibilityIdentifier("sidebar-editor-reset")
        } footer: {
            Text(ServerFavoritesText.resetNote)
        }
    }

    /// The name, and the server below it unless the name says it: two accounts can have the
    /// same local name.
    private func serverName(of account: StoredAccount) -> some View {
        let name = favorites.displayName(for: account)
        let server = account.account.server.displayName
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: name)
            if !name.contains(server) {
                Text(verbatim: server).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func title(of row: SidebarStandardRow) -> Text {
        switch row {
        case .today: Text("Today")
        case .upcoming: Text("Upcoming")
        case .assigned: TeamText.assignedToMe
        case .filters: FiltersText.title
        case .reporting: ReportingText.title
        case .projects: Text("Projects")
        case .completed: CompletedText.title
        case .trash: Text("Trash", tableName: "Trash")
        }
    }
}
