#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// Settings on iPhone (WP-42, docs/ux-concept.md §5): a sheet from the account button,
/// shaped like the system Settings app. The account card opens Account & Server; the
/// pages are pushed; settings that wait for another package are listed under "Coming
/// later", disabled, with their reason. Sign Out (WP-21's question, which names unsent
/// changes) is at the bottom of Account & Server (design review S-2).
struct SettingsSheet: View {
    let account: SignedInAccount?
    let status: StatusModel
    /// `nil` hides Sign Out (no sign-in gate, for example in previews, or the demo data).
    let onSignOut: (@MainActor () -> Void)?
    /// Closes the sheet, then opens the server and its sign-in; `nil` starts it from here.
    var onSignIn: (@MainActor (StoredAccount.ID) -> Void)?
    /// Show Welcome and, on the demo data, Connect a Server (issue #193); `nil` hides them.
    var onboarding: SettingsOnboardingActions?
    /// The page that is open at first, for Manage Servers.
    var start: SettingsPage?

    @Environment(\.repository) private var repository
    @Environment(\.teamModel) private var team

    var body: some View {
        SettingsSheetContent(
            account: account, status: status, onSignOut: onSignOut, onSignIn: onSignIn, onboarding: onboarding,
            start: start, repository: repository
        )
        // Settings shows the account: ask for its picture's version now (issue #397).
        .task { await team?.refreshOwnAvatar() }
    }
}

private struct SettingsSheetContent: View {
    let account: SignedInAccount?
    let status: StatusModel
    let onSignOut: (@MainActor () -> Void)?
    let onSignIn: (@MainActor (StoredAccount.ID) -> Void)?
    let onboarding: SettingsOnboardingActions?

    @State private var model: SettingsModel
    /// The open pages: a Settings page, or Help and its articles.
    @State private var path: NavigationPath
    @Environment(\.dismiss) private var dismiss
    @Environment(\.serverAccounts) private var accounts
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    init(
        account: SignedInAccount?, status: StatusModel, onSignOut: (@MainActor () -> Void)?,
        onSignIn: (@MainActor (StoredAccount.ID) -> Void)?,
        onboarding: SettingsOnboardingActions?, start: SettingsPage?, repository: any Repository
    ) {
        self.account = account
        self.status = status
        self.onSignOut = onSignOut
        self.onSignIn = onSignIn
        self.onboarding = onboarding
        _model = State(initialValue: SettingsModel(repository: repository, platform: .iPhone))
        _path = State(initialValue: start.map { NavigationPath([$0]) } ?? NavigationPath())
    }

    /// The open server's name on this device, while there are several.
    private var serverName: String? {
        guard let session = accounts?.session, session.enrolledAccounts.count > 1 else { return nil }
        return session.account.map(ServerFavorites.shared.displayName(for:))
    }

    private var context: SettingsContext {
        SettingsContext(
            account: account, accountStatus: gate?.signInAgainReason, status: status, model: model,
            signInDiagnostics: gate?.signInDiagnostics, onSignOut: onSignOut, onSignIn: onSignIn,
            onboarding: onboarding)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                // The account card opens Account & Server, where Sign Out is at the
                // bottom (design review S-2: a rare, destructive action stays out of the
                // way). On the demo data (issue #193): what it is and Connect a Server
                // instead.
                if let onboarding, onboarding.isDemo {
                    DemoAccountSection(actions: onboarding)
                } else {
                    Section {
                        NavigationLink(value: SettingsPage.account) {
                            AccountCard(account: account, status: status, serverName: serverName)
                        }
                        .accessibilityIdentifier("settings-page-account")
                    }
                }

                // Apple Watch only with a paired Watch (issue #149).
                let sections = SettingsPage.phoneSections(
                    showsAppleWatch: PhoneWatchLink.shared.status.showsSettingsPage)
                ForEach(sections, id: \.self) { pages in
                    Section {
                        ForEach(pages) { page in
                            NavigationLink(value: page) {
                                Label {
                                    page.title
                                } icon: {
                                    SettingsTile(systemName: page.symbol, color: page.tileColor)
                                }
                            }
                            .accessibilityIdentifier("settings-page-\(page.rawValue)")
                        }
                    }
                }

                // The guides, built in (docs/help/README.md).
                Section {
                    NavigationLink(value: HelpRoute.library) {
                        Label {
                            Text("Help", tableName: "Help")
                        } icon: {
                            SettingsTile(systemName: "questionmark", color: .teal)
                        }
                    }
                    .accessibilityIdentifier("settings-help")
                }

                let comingLater = UnavailableSetting.disabled(on: nil, platform: .iPhone)
                if !comingLater.isEmpty {
                    Section {
                        ForEach(comingLater, id: \.self) { setting in
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    setting.title
                                    setting.reason
                                        .font(.footnote)
                                        .foregroundStyle(.secondaryText)
                                }
                            } icon: {
                                SettingsTile(systemName: setting.symbol, color: .gray)
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isStaticText)
                            .accessibilityIdentifier("settings-unavailable-\(setting.rawValue)")
                        }
                    } header: {
                        Text("Coming later", tableName: "Settings")
                    }
                }
            }
            .navigationTitle(Text("Settings", tableName: "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsPage.self) { page in
                Form {
                    SettingsPageContent(page: page, context: context)
                }
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
                .accessibilityIdentifier("settings-\(page.rawValue)")
                .toolbar { closeButton }
                // The list on the Privacy page (issue #120).
                .task { if page == .privacy { await model.appLinks.run() } }
            }
            .navigationDestination(for: HelpRoute.self) { route in
                HelpScreen(route: route) { path.append($0) }
                    .toolbar { closeButton }
            }
            .toolbar { closeButton }
        }
        .accessibilityIdentifier("settings-sheet")
    }

    /// Closes the sheet from the list and from every page. `dismiss` is this view's,
    /// outside the navigation stack, so it closes the sheet rather than popping a page.
    ///
    /// A plain bar button, not the confirming one: iOS draws a confirming button on the
    /// accent with a white cross, and the bar ignores the label's colour, so on the
    /// lighter dark-mode accents the cross was hard to see (issue #291). Closing confirms
    /// nothing. The system's close label is an image, so the iPhone Duo's vertical bar
    /// shows it.
    private var closeButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) {
                dismiss()
            }
            .accessibilityIdentifier("settings-close")
        }
    }
}

/// The first row: who is signed in where, and how sync is doing. Opens Account & Server.
///
/// At accessibility text sizes (issue #271) the card stacks: a smaller avatar above the
/// text, so the names and the sync line take the row's full width, and "Last synced"
/// above its date. At other sizes the date follows "Last synced" on its line when both
/// fit, else it goes below it (German).
private struct AccountCard: View {
    let account: SignedInAccount?
    let status: StatusModel
    /// With several servers, the open one's name on this device.
    var serverName: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.ownAvatarPicture) private var picture

    private var stacked: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            AccountAvatar(
                account: account, hasSyncProblem: status.banner != nil, picture: picture, diameter: 52,
                maximumDiameter: 80)
            VStack(alignment: .leading, spacing: 2) {
                if let account {
                    let title = serverName ?? account.accountName ?? account.server.displayName
                    ServerNameText(name: title)
                        .font(.title3.weight(.semibold))
                    if title != account.server.displayName {
                        ServerNameText(name: account.server.displayName)
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                } else {
                    Text("Not signed in", tableName: "Settings")
                        .font(.title3.weight(.semibold))
                }
                syncLine
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var syncLine: some View {
        if status.banner != nil {
            SyncLine(symbol: "exclamationmark.icloud", stacked: stacked) {
                Text("Sync problem", tableName: "Settings")
            }
        } else if let date = status.status?.lastSyncedAt {
            SyncLine(symbol: "checkmark.icloud", stacked: stacked) {
                Text("Last synced", tableName: "Settings")
            } detail: {
                SettingsLastSynced(date: date)
            }
        }
    }
}

/// The account card's sync line: its symbol, a title and maybe a detail (the date).
/// Beside each other, the detail below the title when they don't fit on one line; when
/// `stacked`, the symbol inline before the title, so the title wraps on the full width,
/// and the detail below. Not a `Label`: in a list row it takes the list's wide icon
/// column.
private struct SyncLine<Detail: View>: View {
    let symbol: String
    let stacked: Bool
    let title: Text
    let detail: Detail

    init(symbol: String, stacked: Bool, title: () -> Text, @ViewBuilder detail: () -> Detail) {
        self.symbol = symbol
        self.stacked = stacked
        self.title = title()
        self.detail = detail()
    }

    var body: some View {
        if stacked {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(Image(systemName: symbol)) \(title)", tableName: "Settings",
                    comment: "A sync line: its symbol inline before its title, e.g. \"Last synced\".")
                detail
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        title
                        detail
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        detail
                    }
                }
            }
        }
    }
}

extension SyncLine where Detail == EmptyView {
    init(symbol: String, stacked: Bool, title: () -> Text) {
        self.init(symbol: symbol, stacked: stacked, title: title) { EmptyView() }
    }
}

/// A server address (`opentodo.example.com`) that wraps only after a dot or before a
/// port or path, never inside a part of the name: each part is its own text, set like
/// words in a line (issue #271). A part wider than the whole line wraps by itself.
private struct ServerNameText: View {
    let name: String

    var body: some View {
        ServerNameLayout {
            ForEach(Array(Self.parts(of: name).enumerated()), id: \.offset) { _, part in
                Text(verbatim: part)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
    }

    /// `opentodo.example.com:8443/todo` → `opentodo.`, `example.`, `com`, `:8443`, `/todo`.
    static func parts(of name: String) -> [String] {
        var parts: [String] = []
        var current = ""
        for character in name {
            if character == ":" || character == "/", !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current.append(character)
            if character == "." {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}

/// Places the parts of a ``ServerNameText`` side by side, without space between them, and
/// starts a new line with the part that doesn't fit; lines share the first part's
/// baseline spacing (each part is one line of the same font).
private struct ServerNameLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(subviews, width: proposal.width)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for item in line.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(item.size))
                x += item.size.width
            }
            y += line.height
        }
    }

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat?) -> [Line] {
        let limit = width.flatMap { $0.isFinite ? $0 : nil } ?? .infinity
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(.unspecified)
            if size.width > limit {
                // Wider than a whole line: on a line of its own, wrapping.
                size = subviews[index].sizeThatFits(ProposedViewSize(width: limit, height: nil))
            }
            if !line.items.isEmpty, line.width + size.width > limit {
                lines.append(line)
                line = Line()
            }
            line.items.append((index, size))
            line.width += size.width
            line.height = max(line.height, size.height)
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}

#Preview("Settings") {
    let lists = TaskLists(repository: FixtureScenario.failingSync.makeRepository())
    SettingsSheet(account: .placeholder, status: lists.status, onSignOut: {})
        .task { await lists.run() }
        .appAccent()
}

#Preview("Settings, German, dark, Increase Contrast") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    SettingsSheet(account: .placeholder, status: lists.status, onSignOut: {})
        .task { await lists.run() }
        .appAccent()
        .environment(\.locale, Locale(identifier: "de_DE"))
        .previewVariant(PreviewVariant(colorScheme: .dark, increasedContrast: true))
}

#Preview("Settings, German, largest text size") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    SettingsSheet(account: .placeholder, status: lists.status, onSignOut: {})
        .task { await lists.run() }
        .appAccent()
        .environment(\.locale, Locale(identifier: "de_DE"))
        .previewVariant(PreviewVariant(dynamicTypeSize: PreviewVariant.largestTextSize))
}
#endif
