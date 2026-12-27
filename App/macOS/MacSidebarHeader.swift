#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the sidebar can start in its window: the header's menu, the lists' context menus and
/// the menu bar lead to the same sheets.
struct MacSidebarActions {
    /// `nil` while no server can be added.
    var addServer: (() -> Void)?
    /// `nil` without an account, whose lists could be chosen.
    var customize: (() -> Void)?
    /// Settings › Account.
    var manageServers: () -> Void = {}
}

/// What the header says. A value, so that a test can ask for it.
struct MacSidebarHeaderText: Equatable {
    let title: String
    let subtitle: String?
    /// The servers whose sign-in stopped working, the open one included.
    let serversNeedingSignIn: [String]
    let isSwitching: Bool

    /// `nil` with one server and one workspace: there is nothing to choose, and the lists
    /// start at the top.
    ///
    /// - Parameters:
    ///   - opening: The server this window is opening.
    ///   - workspace: The one the lists show.
    ///   - offersWorkspaces: The open server has several.
    @MainActor
    init?(
        servers: [StoredAccount], current: StoredAccount?, opening: StoredAccount.ID? = nil, workspace: Workspace?,
        offersWorkspaces: Bool, isOffline: Bool, favorites: ServerFavorites = .shared
    ) {
        let hasSeveralServers = SidebarPreferences.hasSeveralServers(servers)
        guard hasSeveralServers || offersWorkspaces else { return nil }
        serversNeedingSignIn = servers.filter { $0.status != .active }.map(favorites.displayName)
        if let opening = servers.first(where: { $0.id == opening }) {
            title = ServerText.switching(to: favorites.displayName(for: opening))
            subtitle = nil
            isSwitching = true
            return
        }
        isSwitching = false
        let place: String?
        if hasSeveralServers, let current {
            title = favorites.displayName(for: current)
            place = workspace.map(WorkspaceText.plainName) ?? current.account.server.displayName
        } else {
            guard let workspace else { return nil }
            title = WorkspaceText.plainName(of: workspace)
            place = String(localized: "Workspace", table: "Workspaces")
        }
        // Once, for the whole window: the network is missing for every server.
        let offline = isOffline ? String(localized: "Offline", table: "Settings") : nil
        let parts = [place == title ? nil : place, offline].compactMap { $0 }
        subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// All of it for VoiceOver, with what the orange dot stands for.
    var accessibilityValue: String {
        var parts = [title, subtitle].compactMap { $0 }
        if !serversNeedingSignIn.isEmpty {
            parts.append(ServerText.needSignIn(serversNeedingSignIn.formatted(.list(type: .and))))
        }
        return parts.joined(separator: ", ")
    }
}

/// The top of the sidebar (issue #57): which server and workspace the lists show, whether
/// anything is wrong with a server, and one menu that changes both and leads to everything
/// about servers and the sidebar. It keeps its place while the lists scroll, so Inbox, Today and
/// Upcoming are always at the same height below it.
///
/// Nothing with one server and one workspace. Customize Sidebar… is then in the lists' context
/// menus and in the View menu, Add Server… in the File menu.
struct MacSidebarHeader: View {
    let workspaces: WorkspaceSwitcherModel
    let actions: MacSidebarActions
    var onWorkspaceChange: () -> Void = {}

    /// The hint was closed, or the user has switched servers.
    @AppStorage(MacServerHint.seenKey) private var hintWasSeen = false
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    @State private var renamed: StoredAccount?
    @State private var name = ""

    private var servers: [StoredAccount] { accounts?.session?.enrolledAccounts ?? [] }
    private var current: StoredAccount? { accounts?.session?.account }
    private var hasSeveralServers: Bool { SidebarPreferences.hasSeveralServers(servers) }

    /// Another window's switch, or a sign-in, also keeps the menu closed, and View › Workspaces
    /// (``MacWorkspaceMenu``). Not `isInTransition`: its end is not observed, so the header could
    /// stay dimmed (``MacServerMenu``).
    static func isBusy(_ accounts: AppAccounts?, _ navigation: ServerNavigation?) -> Bool {
        guard let session = accounts?.session else { return false }
        return session.isChangingServer || session.gate.isRenewingSignIn || navigation?.isOpeningServer == true
    }

    var body: some View {
        if let text = MacSidebarHeaderText(
            servers: servers, current: current, opening: navigation?.openingAccount,
            workspace: workspaces.currentWorkspace, offersWorkspaces: workspaces.isVisible,
            isOffline: accounts?.isOffline == true)
        {
            VStack(spacing: 6) {
                menu(text)
                if hasSeveralServers, !hintWasSeen {
                    MacServerHint { hintWasSeen = true }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            // Not `openingAccount`: a quick switch sets and clears it between two updates, and the
            // next account has a header of its own, which starts after that (issue #56).
            .onChange(of: navigation?.hasChosenAnotherServer, initial: true) { _, hasChosen in
                if hasChosen == true { hintWasSeen = true }
            }
        }
    }

    private func menu(_ text: MacSidebarHeaderText) -> some View {
        Menu {
            ServerSwitcherMenuItems(workspaces: workspaces, onWorkspaceChange: onWorkspaceChange)
            if hasSeveralServers {
                if MacMainWindows.shared.hasSeveral {
                    Section { ServerText.changesAllWindows }
                }
            } else {
                Section { WorkspaceText.managedInWebApp }
            }
            Divider()
            if let addServer = actions.addServer {
                Button(action: addServer) { ServerText.addServer }
            }
            if accounts?.session != nil {
                Button(action: actions.manageServers) { ServerText.manageServers }
            }
            if let customize = actions.customize {
                Divider()
                Button(ServerFavoritesText.customizeSidebarAction, action: customize)
            }
        } label: {
            label(text)
                // One label for the whole tile, its texts and the arrows; the menu stays a menu
                // button for assistive technology only while it is not merged itself.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Server and Workspace", tableName: "Servers"))
        }
        .menuStyle(.button)
        // `.borderless` menus lose their title for assistive technology once disabled.
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(Self.isBusy(accounts, navigation))
        .help(Text(verbatim: text.accessibilityValue))
        .accessibilityLabel(Text("Server and Workspace", tableName: "Servers"))
        .accessibilityValue(Text(verbatim: text.accessibilityValue))
        // Voice Control: what is on screen, then what it is.
        .accessibilityInputLabels([
            Text(verbatim: text.title), Text("Server and Workspace", tableName: "Servers"),
        ])
        .accessibilityHint(hasSeveralServers ? ServerText.scope : WorkspaceText.hint)
        .accessibilityIdentifier(hasSeveralServers ? "server-switcher" : "workspace-switcher")
        .contextMenu {
            if hasSeveralServers, let current {
                Button(ServerText.rename(ServerFavorites.shared.displayName(for: current))) {
                    name = ServerFavorites.shared.localName(for: current) ?? ""
                    renamed = current
                }
            }
            if accounts?.session != nil {
                Button(action: actions.manageServers) { ServerText.manageServers }
            }
            if let customize = actions.customize {
                Divider()
                Button(ServerFavoritesText.customizeSidebarAction, action: customize)
            }
        }
        .alert(
            ServerText.nameOnThisDevice,
            isPresented: Binding(get: { renamed != nil }, set: { if !$0 { renamed = nil } }),
            presenting: renamed
        ) { server in
            TextField(
                text: $name, prompt: Text(verbatim: server.account.accountName ?? server.account.server.displayName)
            ) {
                Text("Server Name", tableName: "Servers")
            }
            Button(ServerFavoritesText.cancel, role: .cancel) {}
            Button(ServerFavoritesText.save) { ServerFavorites.shared.rename(server, to: name) }
        }
    }

    private func label(_ text: MacSidebarHeaderText) -> some View {
        HStack(spacing: 8) {
            tile(text)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: text.title)
                    .font(.headline)
                    .lineLimit(1)
                if let subtitle = text.subtitle {
                    Text(verbatim: subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .frame(minHeight: 30)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .contentShape(.rect(cornerRadius: 9))
    }

    @ViewBuilder private func tile(_ text: MacSidebarHeaderText) -> some View {
        Group {
            if text.isSwitching {
                ProgressView().controlSize(.small)
            } else if hasSeveralServers {
                Image(systemName: "server.rack")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.accentText)
            } else {
                ProjectColorDot(workspaces.currentWorkspace?.color)
            }
        }
        .frame(width: 28, height: 28)
        .background(.tint.opacity(0.14), in: .rect(cornerRadius: 7))
        .overlay(alignment: .topTrailing) {
            if !text.isSwitching, !text.serversNeedingSignIn.isEmpty {
                Circle()
                    .fill(StatusTint(.attention))
                    .frame(width: 8, height: 8)
                    .offset(x: 2, y: -2)
            }
        }
    }
}

/// Shown once below the header, from the second server on: that it is a menu, and that the
/// sidebar's lists are chosen there.
struct MacServerHint: View {
    static let seenKey = "sidebar.serverHintSeen"

    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Switch servers here", tableName: "Servers")
                    .fontWeight(.semibold)
                Text("The end of this menu also has “Customize Sidebar…”.", tableName: "Servers")
                    .foregroundStyle(.secondaryTextOnFill)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("Close Hint", tableName: "Servers"))
            .accessibilityIdentifier("sidebar-server-hint-close")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 6)
        .background(.tint.opacity(0.1), in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-server-hint")
    }
}
#endif
