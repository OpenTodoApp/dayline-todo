#if os(iOS)
import OpenTodoCredentials
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Says that another server or workspace is open. One is open at a time, for every window: the
/// window the user worked in announces it for VoiceOver, and the others, whose lists changed by
/// themselves, show it for a moment. A window in the background shows it when it is back.
@Observable
@MainActor
final class SwitchNotice {
    /// The name of what opened, while the window shows it.
    private(set) var shown: String?

    @ObservationIgnored private var server: String?
    @ObservationIgnored private var workspace: String?
    @ObservationIgnored private var report: Task<Void, Never>?
    @ObservationIgnored private var hiding: Task<Void, Never>?
    /// Whether the user works in this window.
    @ObservationIgnored var isInUse: @MainActor () -> Bool = { true }
    /// Whether someone can see this window.
    @ObservationIgnored var isOnScreen = true {
        didSet { if isOnScreen != oldValue { hideAfterAMoment() } }
    }
    @ObservationIgnored var announce: @MainActor (String) -> Void = { ActionAnnouncement.success($0).post() }
    /// A server that opens in one of its other workspaces changes twice in a row.
    private let settling: Duration
    private let duration: Duration

    init(settling: Duration = .milliseconds(500), duration: Duration = TransientUIDuration.undoForLaunch) {
        self.settling = settling
        self.duration = duration
    }

    func serverChanged(to name: String) {
        server = name
        workspace = nil
        schedule()
    }

    func workspaceChanged(to name: String) {
        workspace = name
        schedule()
    }

    func dismiss() {
        hiding?.cancel()
        shown = nil
    }

    private func schedule() {
        report?.cancel()
        report = Task {
            try? await Task.sleep(for: settling)
            guard !Task.isCancelled else { return }
            let name = [server, workspace].compactMap { $0 }.joined(separator: " · ")
            (server, workspace) = (nil, nil)
            if isInUse() {
                dismiss()
                announce(String(localized: "\(name) opened", table: "AccountMenu"))
            } else {
                shown = name
                hideAfterAMoment()
            }
        }
    }

    /// The moment starts when the window is on screen.
    private func hideAfterAMoment() {
        hiding?.cancel()
        guard shown != nil, isOnScreen else { return }
        hiding = Task {
            try? await Task.sleep(for: duration)
            if !Task.isCancelled { shown = nil }
        }
    }
}

extension EnvironmentValues {
    /// The window's ``SwitchNotice``; `nil` in previews and tests of a single screen.
    @Entry var switchNotice: SwitchNotice?
}

/// Follows the open server for one window, outside the content that a change of server
/// rebuilds, and shows the window's notice.
struct SwitchNoticeHost: ViewModifier {
    let accounts: AppAccounts
    let window: UUID
    var windows = RequestWindows.shared

    @State private var notice = SwitchNotice()
    /// The server that was open last, also while none is after a sign-out.
    @State private var last: AccountID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environment(\.switchNotice, notice)
            .overlay(alignment: .top) {
                if let name = notice.shown {
                    SwitchNoticeView(name: name, dismiss: notice.dismiss)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .default : .snappy, value: notice.shown)
            .onChange(of: scenePhase, initial: true) { _, phase in notice.isOnScreen = phase != .background }
            .onChange(of: accounts.session?.account?.id, initial: true) { _, id in
                notice.isInUse = { [windows, window] in windows.order.front.map { $0 == window } ?? true }
                guard let id else { return }
                if let last, last != id, let account = accounts.session?.account {
                    notice.serverChanged(to: ServerFavorites.shared.displayName(for: account))
                }
                last = id
            }
    }
}

/// "Home is now open. Switching changes all windows.", below the window's top edge. A tap puts
/// it away.
struct SwitchNoticeView: View {
    let name: String
    let dismiss: () -> Void

    var body: some View {
        Button(action: dismiss) {
            Label {
                Text("\(name) is now open. Switching changes all windows.", tableName: "AccountMenu")
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            } icon: {
                Image(systemName: "arrow.left.arrow.right")
                    .foregroundStyle(.accentText)
            }
            .font(.subheadline)
            .foregroundStyle(Color.primary)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        // Opaque: it lies on the window's bar, whose buttons would show through glass.
        .decorationSurface(in: .rect(cornerRadius: Radius.large))
        .frame(maxWidth: 480)
        .padding(.horizontal, Spacing.l)
        .padding(.top, Spacing.s)
        .accessibilityHint(Text("Dismiss", tableName: "Status"))
        .accessibilityIdentifier("switch-notice")
    }
}
#endif
