#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the account control opens: the one place for servers, workspaces, combined lists and
/// Settings, the same in every tab and in the sidebar's header.
///
/// A sheet or an alert can't come from here: the menu is gone by then. The shell shows them
/// (``ShellSheets``), and a server that couldn't open says why over the window
/// (``ServerNavigation``).
///
/// The bar is updated with every change of the lists, and iOS starts an open menu over when its
/// items are made again: it jumps back to the first one. So they are equal while they show the
/// same, and read what changes by itself from ``AccountMenuContent``, not here.
struct AccountMenuItems: View, Equatable {
    let place: AccountPlace
    let workspaces: WorkspaceSwitcherModel
    /// The window's text size. A bar passes a smaller one on, but at the accessibility sizes
    /// every row of the menu names its server.
    let textSize: DynamicTypeSize
    let onShowSettings: () -> Void

    @Environment(\.shellSheets) private var sheets
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.accountMenuContent) private var content
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.place == rhs.place && lhs.workspaces === rhs.workspaces && lhs.textSize == rhs.textSize
    }

    var body: some View {
        ServerSwitcherMenuItems(workspaces: workspaces, content: content?.shown, textSize: textSize)
            .disabled(isChangingServer)
        // Dividers, not sections: a menu's section drops its items' accessibility identifiers.
        if place.server == nil || supportsMultipleWindows {
            Divider()
            if place.server == nil { WorkspaceText.managedInWebApp }
            if supportsMultipleWindows { ServerText.changesAllWindows }
        }
        Divider()
        if let sheets, place.server != nil {
            CombinedListsButton(presentation: Bindable(sheets).showsCombinedLists)
            Divider()
            Button {
                sheets.showSettings(.account)
            } label: {
                Label {
                    ServerText.manageServers
                } icon: {
                    Image(systemName: "server.rack")
                }
            }
            .accessibilityIdentifier("account-manage-servers")
        }
        Button(action: onShowSettings) {
            Label {
                Text("Settings", tableName: "Settings")
            } icon: {
                Image(systemName: "gearshape")
            }
        }
        .accessibilityIdentifier("account-settings")
    }

    private var isChangingServer: Bool {
        guard let session = accounts?.session else { return false }
        return session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn
            || navigation?.isOpeningServer == true
    }
}

extension AccountPlace {
    /// "Home · Team, account and server"; "Account and Settings" where nothing can be switched.
    var controlLabel: Text {
        guard let name else { return Text("Account and Settings", tableName: "Settings") }
        return Text("\(name), account and server", tableName: "AccountMenu")
    }

    /// What needs attention: the open server's sync, then the other servers' sign-ins.
    func controlValue(hasSyncProblem: Bool) -> Text {
        var problems = hasSyncProblem ? [String(localized: "Sync problem", table: "Settings")] : []
        problems += needSignIn.map { String(localized: "\($0): sign in again", table: "AccountMenu") }
        return Text(verbatim: problems.joined(separator: ", "))
    }

    func needsAttention(hasSyncProblem: Bool) -> Bool { hasSyncProblem || !needSignIn.isEmpty }
}

/// The account control at the top trailing edge of every root list (docs/ux-concept.md
/// §3.1, owner decision Q1), as in Apple's own iOS 26 apps. It opens Settings, or with
/// several servers or workspaces the account menu (``AccountMenuItems``). The
/// account's profile picture from the server when it has one (issue #397), else its
/// initial when the server named the account, otherwise a person symbol; an orange dot
/// (and words for VoiceOver) when syncing, or another server's sign-in, needs attention.
struct AccountToolbarItem: ToolbarContent {
    let account: SignedInAccount?
    let hasSyncProblem: Bool
    var place = AccountPlace()
    /// Whose workspaces the menu lists.
    var workspaces: WorkspaceSwitcherModel?
    /// The window's text size, for the menu (``AccountMenuItems/textSize``).
    var textSize = DynamicTypeSize.large
    let action: () -> Void

    /// Everything the avatar resolves its look from: accent, light or dark mode,
    /// Increase Contrast, text size, the screen's scale and the account's picture.
    @Environment(\.self) private var environment
    /// Light or dark, read on its own as well, so the item's bitmap is the one of the mode
    /// the bar is in now (issue #380: a bitmap drawn once kept the light accent in dark
    /// mode).
    @Environment(\.colorScheme) private var colorScheme

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            AccountBarButton(
                avatar: avatarImage, hasSyncProblem: hasSyncProblem, place: place, workspaces: workspaces,
                textSize: textSize, action: action
            )
            .redrawnWhenChanged()
        }
        .sharedBackgroundVisibility(.hidden)
    }

    /// ``AccountAvatar`` drawn into a bitmap in the current environment, kept in its own
    /// colours (bar items are otherwise tinted as templates). The padding leaves room
    /// for the dot, which sits just outside the circle. The same look is drawn
    /// once (``AvatarImageCache``).
    @MainActor private var avatarImage: Image {
        var resolved = environment
        resolved.colorScheme = colorScheme
        let picture = resolved.ownAvatarPicture
        let hasDot = place.needsAttention(hasSyncProblem: hasSyncProblem)
        let look = AvatarImageCache.Look(name: account?.accountName, hasSyncProblem: hasDot, in: resolved)
        let image = AvatarImageCache.toolbar.image(for: look, picture: picture?.image) {
            let renderer = ImageRenderer(
                content: AccountAvatar(account: account, hasSyncProblem: hasDot, picture: picture)
                    .padding(2)
                    .environment(\.self, resolved))
            renderer.scale = resolved.displayScale
            return renderer.cgImage
        }
        guard let image else { return Image(systemName: "person.crop.circle.fill") }
        return Image(decorative: image, scale: environment.displayScale).renderingMode(.original)
    }
}

/// The button of ``AccountToolbarItem``.
///
/// The bar is updated with every new count, and a button made again starts its open menu over,
/// whatever ``AccountMenuItems`` compares. `equatable()` comes too late for this just after a
/// launch (`redrawnWhenChanged()`).
private struct AccountBarButton: View, Equatable {
    /// Equal while it is the same bitmap (``AvatarImageCache``).
    let avatar: Image
    let hasSyncProblem: Bool
    let place: AccountPlace
    let workspaces: WorkspaceSwitcherModel?
    let textSize: DynamicTypeSize
    /// Can't be compared; it does the same for as long as the window is open.
    let action: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.avatar == rhs.avatar && lhs.hasSyncProblem == rhs.hasSyncProblem && lhs.place == rhs.place
            && lhs.workspaces === rhs.workspaces && lhs.textSize == rhs.textSize
    }

    var body: some View {
        Group {
            if place.offersMenu, let workspaces {
                Menu {
                    AccountMenuItems(
                        place: place, workspaces: workspaces, textSize: textSize, onShowSettings: action
                    )
                    .equatable()
                } label: {
                    label
                }
                .menuIndicator(.hidden)
            } else {
                Button(action: action) {
                    label
                }
            }
        }
        .accessibilityLabel(place.controlLabel)
        .accessibilityValue(place.controlValue(hasSyncProblem: hasSyncProblem))
        .accessibilityIdentifier("account-button")
    }

    /// A title and an image, not a custom view: where iPhone Duo shows the bars vertically, the
    /// system only draws an item's icon there when it is an image (a custom view stays tappable
    /// but invisible), and an overflow menu shows both (issue #187).
    private var label: some View {
        Label {
            place.name.map { Text(verbatim: $0) } ?? Text("Account and Settings", tableName: "Settings")
        } icon: {
            avatar
        }
    }
}

/// The account control as the header of the wide layout's sidebar: the open server and
/// workspace by name, always in reach above the lists. The list column has no account button
/// while it shows.
///
/// The sidebar is updated with every new count, and a header made again starts its open menu
/// over, whatever ``AccountMenuItems`` compares. SwiftUI skips an unchanged view by itself only
/// once it has worked out how to compare it; on a busy device that comes too late, and strings
/// made again count as new ones. So the sidebar compares headers with `==`.
struct AccountSidebarHeader: View, Equatable {
    let account: SignedInAccount?
    let hasSyncProblem: Bool
    let place: AccountPlace
    let workspaces: WorkspaceSwitcherModel
    let onShowSettings: () -> Void

    @Environment(\.serverNavigation) private var navigation
    @Environment(\.ownAvatarPicture) private var picture
    @Environment(\.dynamicTypeSize) private var typeSize

    /// ``onShowSettings`` can't be compared; it does the same for as long as the window is open.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.account == rhs.account && lhs.hasSyncProblem == rhs.hasSyncProblem && lhs.place == rhs.place
            && lhs.workspaces === rhs.workspaces
    }

    var body: some View {
        Menu {
            AccountMenuItems(
                place: place, workspaces: workspaces, textSize: typeSize, onShowSettings: onShowSettings
            )
            .equatable()
        } label: {
            HStack(spacing: Spacing.m) {
                AccountAvatar(
                    account: account, hasSyncProblem: place.needsAttention(hasSyncProblem: hasSyncProblem),
                    picture: picture, maximumDiameter: 48)
                VStack(alignment: .leading, spacing: 0) {
                    if let title = place.title { line(title, .headline, Color.primary) }
                    if let detail = place.detail { line(detail, .footnote, SecondaryText()) }
                }
                Spacer(minLength: 0)
                if navigation?.isOpeningServer == true {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.accentText)
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(.rect(cornerRadius: Radius.medium))
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .pointerHighlight(cornerRadius: Radius.medium)
        // On the menu's own button. A combined element around it would leave the button, with
        // another name, inside.
        .accessibilityLabel(place.controlLabel)
        .accessibilityValue(place.controlValue(hasSyncProblem: hasSyncProblem))
        // Voice Control: the name as shown (issue #413).
        .accessibilityInputLabels([place.title.map { Text(verbatim: $0) } ?? place.controlLabel])
        .accessibilityIdentifier("account-button")
    }

    /// One line at the ordinary text sizes; whole words on as many as it takes at the
    /// accessibility sizes.
    @ViewBuilder
    private func line(_ text: String, _ font: Font, _ style: some ShapeStyle) -> some View {
        if typeSize.isAccessibilitySize {
            Text(verbatim: text).font(font).foregroundStyle(style).keepsWordsWhole(text)
        } else {
            Text(verbatim: text).font(font).foregroundStyle(style).lineLimit(1)
        }
    }
}

/// The account's profile picture (issue #397), else its initial on the accent (text in
/// ``OnAccent``, so it stays readable in dark mode), or a person symbol (``AvatarCircle``);
/// an orange dot when something needs attention.
struct AccountAvatar: View {
    let account: SignedInAccount?
    let hasSyncProblem: Bool
    /// The account's own picture, decoded; `nil` shows the initial.
    var picture: AvatarPicture?
    var diameter: CGFloat = 32
    /// The largest it grows with the text size.
    var maximumDiameter: CGFloat = .infinity

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var size: CGFloat { min(diameter * scale, maximumDiameter) }

    var body: some View {
        AvatarCircle(picture: picture, name: account?.accountName, size: size, fill: .accent)
            .overlay(alignment: .topTrailing) {
                if hasSyncProblem {
                    Circle()
                        .fill(StatusTint(.attention))
                        .overlay(Circle().stroke(.background, lineWidth: 2))
                        .frame(width: size * 0.36, height: size * 0.36)
                        .offset(x: 2, y: -2)
                }
            }
            .accessibilityHidden(true)
    }
}
#endif
