#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the shell shows over its lists for the account menu, the Projects tab, the sidebar and
/// the iPad's menu bar: Settings, Combined Lists and the sidebar's editor.
///
/// The shell owns them, not the rows and menus that open them: a list can drop a row and its
/// sheet, a menu can't present one, and switching between the tab bar and the sidebar would
/// close it.
@Observable
@MainActor
final class ShellSheets {
    /// Settings, from its first page or with one page open.
    struct Settings: Identifiable {
        let id = UUID()
        var page: SettingsPage?
    }

    var settings: Settings?
    var showsCombinedLists = false
    var editsSidebar = false

    var isPresenting: Bool { settings != nil || showsCombinedLists || editsSidebar }

    func showSettings(_ page: SettingsPage? = nil) {
        settings = Settings(page: page)
    }

    func dismissAll() {
        settings = nil
        showsCombinedLists = false
        editsSidebar = false
    }
}

extension EnvironmentValues {
    /// The shell's sheets; `nil` outside it (previews, a task's own window).
    @Entry var shellSheets: ShellSheets?

    /// The sidebar's editor edits the Projects tab of the tab bar's layout, not a sidebar.
    @Entry var editsProjectsTab = false
}

extension SidebarPreferences {
    /// Combined Lists have a row of their own among the lists: for the user who chose it, and
    /// not while an encrypted account is open, which they leave out.
    func hasCombinedListsRow(in session: AccountSession?) -> Bool {
        guard let session, session.account?.account.encryptionEnabled == false else { return false }
        return showsCombinedLists(for: session.enrolledAccounts)
    }
}

extension View {
    /// The sidebar's editor for every signed-in account.
    func sidebarEditorSheet(isPresented: Binding<Bool>) -> some View {
        modifier(SidebarEditorSheet(isPresented: isPresented))
    }
}

private struct SidebarEditorSheet: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.editsProjectsTab) private var editsProjectsTab

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            SidebarEditor(accounts: accounts?.session?.enrolledAccounts ?? [], compact: editsProjectsTab)
        }
    }
}

/// "Customize Sidebar…", or "Customize Entries…" where the rows are the Projects tab's: for a
/// list's Edit mode and the context menus of the sidebar. Nothing without an account.
struct CustomizeSidebarButton: View {
    @Environment(\.shellSheets) private var sheets
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.editsProjectsTab) private var editsProjectsTab

    var body: some View {
        if let sheets, SidebarPreferences.isOffered(for: accounts?.session?.enrolledAccounts ?? []) {
            Button {
                sheets.editsSidebar = true
            } label: {
                Label {
                    Self.title(editsProjectsTab: editsProjectsTab)
                } icon: {
                    Image(systemName: "slider.horizontal.3")
                }
            }
            .accessibilityIdentifier("sidebar-customize")
        }
    }

    static func title(editsProjectsTab: Bool) -> Text {
        editsProjectsTab
            ? Text("Customize Entries…", tableName: "AccountMenu")
            : Text(ServerFavoritesText.customizeSidebarAction)
    }
}

/// Settings › Appearance: opens the sidebar's editor, over Settings, for every account.
struct SidebarCustomizeRow: View {
    @State private var isEditing = false
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.editsProjectsTab) private var editsProjectsTab

    var body: some View {
        if SidebarPreferences.isOffered(for: accounts?.session?.enrolledAccounts ?? []) {
            Button {
                isEditing = true
            } label: {
                HStack(spacing: Spacing.s) {
                    CustomizeSidebarButton.title(editsProjectsTab: editsProjectsTab)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !SidebarPreferences.shared.isDefault {
                        Text("Customized", tableName: "AccountMenu")
                            .foregroundStyle(.secondaryText)
                    }
                }
                .contentShape(.rect)
            }
            .accessibilityIdentifier("settings-customize-sidebar")
            .sidebarEditorSheet(isPresented: $isEditing)
        }
    }
}
#endif
