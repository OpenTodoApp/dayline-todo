#if os(iOS)
import SwiftUI
import UIKit

/// A row of a list whose open menu stays where the user scrolled it to.
///
/// A list updates its visible rows with every change around it, even when a row is the same as
/// before: a badge in the tab bar, or a preference that the system reads again. iOS then makes
/// a row's open menu again, and the menu is back at its first item. At the largest text sizes,
/// or with many servers, the item under the finger was gone. Making the row equatable does not
/// stop this. A host of the row's own does: it hears of the list's updates only while no menu
/// is open.
///
/// What the content observes itself still changes at once, in an open menu as well.
struct SteadyMenuRow<Content: View>: View {
    @ViewBuilder let content: Content
    /// How often the row asked for what it missed while its menu was open.
    @State private var catchUps = 0

    var body: some View {
        // The hidden copy gives the row its height and its separator, as without the host.
        content
            .hidden()
            .overlay { MenuRowHost(content: content, catchUps: catchUps) { catchUps += 1 } }
    }
}

private struct MenuRowHost<Content: View>: UIViewControllerRepresentable {
    let content: Content
    /// Another number makes SwiftUI update the host.
    let catchUps: Int
    let catchUp: () -> Void

    func makeUIViewController(context: Context) -> MenuRowController<Content> {
        MenuRowController(rootView: row(in: context))
    }

    func updateUIViewController(_ controller: MenuRowController<Content>, context: Context) {
        controller.show(row(in: context), catchUp: catchUp)
    }

    private func row(in context: Context) -> HostedMenuRow<Content> {
        HostedMenuRow(content: content, environment: context.environment)
    }
}

/// The content in the list's environment, which a host does not pass on by itself.
private struct HostedMenuRow<Content: View>: View {
    let content: Content
    let environment: EnvironmentValues
    /// The host's own. When VoiceOver starts, the list's value can arrive before the host is ready,
    /// and with that one the row stayed out of VoiceOver's reach.
    @Environment(\.accessibilityEnabled) private var accessibilityEnabled

    var body: some View {
        content.environment(\.self, hosted)
    }

    private var hosted: EnvironmentValues {
        var hosted = environment
        hosted.accessibilityEnabled = accessibilityEnabled
        return hosted
    }
}

private final class MenuRowController<Content: View>: UIHostingController<HostedMenuRow<Content>> {
    private var waiting: Task<Void, Never>?

    override init(rootView: HostedMenuRow<Content>) {
        super.init(rootView: rootView)
        // The list keeps the row clear of the bars.
        safeAreaRegions = []
        view.backgroundColor = .clear
    }

    @available(*, unavailable)
    required dynamic init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// UIKit presents an open menu over the window's content, as it does a sheet. Under a sheet
    /// nobody can open the menu, so the row may wait there too.
    private var isMenuOpen: Bool { viewIfLoaded?.window?.rootViewController?.presentedViewController != nil }

    /// Shows `row`, or calls `catchUp` once the open menu has closed. A row kept until then would
    /// be out of date: SwiftUI reports no further change of an environment that nothing has read.
    func show(_ row: HostedMenuRow<Content>, catchUp: @escaping () -> Void) {
        guard isMenuOpen else {
            rootView = row
            return
        }
        guard waiting == nil else { return }
        waiting = Task { [weak self] in
            // UIKit tells only the menu's own control when it closes.
            while self?.isMenuOpen == true { try? await Task.sleep(for: .milliseconds(200)) }
            guard let self else { return }
            waiting = nil
            catchUp()
        }
    }
}
#endif
