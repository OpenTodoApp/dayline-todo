#if os(iOS)
import OpenTodoFeatures
import SwiftUI
import UIKit

/// What the window's account menu lists. New counts of open tasks wait while a menu is open.
///
/// They change by themselves, with every sync and in every other window. iOS makes an open menu
/// again whenever its items are updated, and the menu is back at its first item: at the largest
/// text sizes, or with many servers, that took away what the user had scrolled to. So the menu
/// observes only this, and not what it is read from. Everything but the counts is always the
/// current one: servers, sign-ins, workspaces and the choice. The menu may start over for those.
@Observable
@MainActor
final class AccountMenuContent {
    /// `nil` until the first ``update(_:)``.
    private(set) var shown: ServerSwitcherContent?

    @ObservationIgnored private var latest: ServerSwitcherContent?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Whether a menu of the window is open.
    @ObservationIgnored var isMenuOpen: @MainActor () -> Bool = { false }
    /// How often it asks whether the menu has closed, while newer counts wait.
    private let interval: Duration

    init(interval: Duration = .milliseconds(200)) {
        self.interval = interval
    }

    func update(_ content: ServerSwitcherContent) {
        latest = content
        guard let shown, isMenuOpen() else { return show(content) }
        show(content.showing(shown.counts))
        guard waiting == nil else { return }
        waiting = Task { [weak self, interval] in
            // UIKit tells only the menu's own control when it closes.
            while self?.isMenuOpen() == true { try? await Task.sleep(for: interval) }
            guard let self else { return }
            waiting = nil
            if let latest { show(latest) }
        }
    }

    private func show(_ content: ServerSwitcherContent) {
        if content != shown { shown = content }
    }
}

extension EnvironmentValues {
    /// The window's ``AccountMenuContent``; `nil` in previews and tests of a single screen, whose
    /// menus read the accounts themselves.
    @Entry var accountMenuContent: AccountMenuContent?
}

extension View {
    /// Keeps the content of this window's account menu, wherever the menu is.
    func keepsAccountMenuContent(for workspaces: WorkspaceSwitcherModel) -> some View {
        modifier(AccountMenuContentKeeper(workspaces: workspaces))
    }
}

private struct AccountMenuContentKeeper: ViewModifier {
    let workspaces: WorkspaceSwitcherModel
    @State private var content = AccountMenuContent()

    func body(content view: Content) -> some View {
        view
            .environment(\.accountMenuContent, content)
            .background { AccountMenuContentReader(content: content, workspaces: workspaces) }
    }
}

/// A view of its own, so that new counts update nothing else of the shell.
private struct AccountMenuContentReader: View {
    let content: AccountMenuContent
    let workspaces: WorkspaceSwitcherModel
    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        MenuWindow(content: content)
            // Enabled, it would compete with the shell's split view for the keyboard: SwiftUI then
            // names UIKit no place to start from, and after the title the arrow keys went to the
            // sidebar instead of the list (``SelectableTaskList``).
            .disabled(true)
            .accessibilityHidden(true)
            .onChange(of: ServerSwitcherContent(accounts: accounts, workspaces: workspaces), initial: true) {
                content.update($1)
            }
    }
}

/// Finds the window. UIKit presents an open menu over the window's content, as it does a sheet.
/// Under a sheet no menu can be opened, so the counts may wait there too.
private struct MenuWindow: UIViewRepresentable {
    let content: AccountMenuContent

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        content.isMenuOpen = { [weak view] in view?.window?.rootViewController?.presentedViewController != nil }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
#endif
