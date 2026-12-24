#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The open server and workspace, as the account control, the lists and VoiceOver name them,
/// and which other servers wait for a new sign-in.
///
/// A name shows only where there is a choice: the server's with several servers, the
/// workspace's with several workspaces (issue #196). With one of each ``name`` is `nil`, the
/// account button opens Settings directly, and no list says where it is.
struct AccountPlace: Equatable {
    /// The server's name on this device; `nil` with a single server.
    var server: String?
    /// The open workspace; `nil` while the account has fewer than two.
    var workspace: Workspace?
    /// The open account's server address.
    var address: String?
    /// The other servers that need a new sign-in, by their names on this device.
    var needSignIn: [String] = []

    /// The account control opens a menu to switch, rather than Settings.
    var offersMenu: Bool { server != nil || workspace != nil }

    /// "Home", "Home · Team", or "Team" with a single server.
    var name: String? {
        let parts = [server, workspace.map(WorkspaceText.plainName)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The first line of the sidebar's header.
    var title: String? { server ?? workspace.map(WorkspaceText.plainName) }

    /// The line below ``title``: the workspace, or the address when that says more.
    var detail: String? {
        if server != nil, let workspace { return WorkspaceText.plainName(of: workspace) }
        return address == title ? nil : address
    }

    /// Whether `text` and the name fit one line below a title on the narrowest iPhone.
    func leavesRoom(for text: String, at typeSize: DynamicTypeSize) -> Bool {
        guard let name else { return true }
        return typeSize <= .large && text.count + name.count <= Self.lineLength
    }

    private static let lineLength = 38
}

extension AccountPlace {
    /// - Parameter account: The account of the sign-in gate, for launches without a session
    ///   (fixture data).
    @MainActor
    init(account: SignedInAccount?, accounts: AppAccounts?, workspaces: WorkspaceSwitcherModel) {
        let session = accounts?.session
        let enrolled = session?.enrolledAccounts ?? []
        let current = session?.account
        let favorites = ServerFavorites.shared
        if enrolled.count > 1 {
            server = current.map(favorites.displayName(for:))
            needSignIn = enrolled.filter { $0.id != current?.id && $0.status != .active }
                .map(favorites.displayName(for:))
        }
        workspace = workspaces.isVisible ? workspaces.currentWorkspace : nil
        address = (current?.account ?? account)?.server.displayName
    }
}

extension EnvironmentValues {
    /// What a list says about where it is: set by the shell on the lists whose window doesn't
    /// already show it in the sidebar's header.
    @Entry var accountPlace: AccountPlace?

    /// The open server's name for "Sign in again" and the sync status, while several servers
    /// are signed in (``SignInAgainBanner``, ``StatusBannerView``).
    @Entry var accountBannerName: String?
}

extension View {
    /// The line below a list's title: `own`, then the open server and workspace.
    ///
    /// The line is never wrapped, so at the accessibility text sizes the name is a row of the
    /// list instead (``AccountPlaceSection``, ``AccountPlaceLine``).
    ///
    /// - Parameter spoken: What VoiceOver reads for an abbreviated `own`.
    func listSubtitle(_ own: Text? = nil, spoken: Text? = nil) -> some View {
        modifier(ListSubtitle(own: own, spoken: spoken))
    }

    /// A pushed list, or a list of the wide layout's column without a line of its own.
    func namesPlace(_ place: AccountPlace?) -> some View {
        listSubtitle().environment(\.accountPlace, place)
    }

    /// The same for a screen that isn't a task list: at the accessibility text sizes the name
    /// stands above it.
    func namesPlaceAbove(_ place: AccountPlace?) -> some View {
        safeAreaBar(edge: .top) {
            AccountPlaceLine()
                .padding(.horizontal, Spacing.l)
        }
        .namesPlace(place)
    }
}

private struct ListSubtitle: ViewModifier {
    let own: Text?
    let spoken: Text?

    @Environment(\.accountPlace) private var place
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.navigationSubtitle(line)
    }

    private var line: Text {
        let name = typeSize.isAccessibilitySize ? nil : place?.name
        // An empty subtitle shows none.
        guard let name else { return own ?? Text(verbatim: "") }
        guard let own else { return Text(verbatim: name) }
        let line = Text("\(own) · \(name)", tableName: "AccountMenu")
        guard let spoken else { return line }
        return line.accessibilityLabel(Text("\(spoken) · \(name)", tableName: "AccountMenu"))
    }
}

/// The open server and workspace on lines of their own, whole words, at the accessibility
/// text sizes; nothing at the others, where the list's subtitle has them.
struct AccountPlaceLine: View {
    @Environment(\.accountPlace) private var place
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize, let name = place?.name {
            Text(verbatim: name)
                .font(.headline)
                .foregroundStyle(.secondaryText)
                .keepsWordsWhole(name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("account-place")
        }
    }
}

/// ``AccountPlaceLine`` as the first row of a list, which scrolls away with the others.
struct AccountPlaceSection: View {
    @Environment(\.accountPlace) private var place
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize, place?.name != nil {
            Section {
                AccountPlaceLine()
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }
}
#endif
