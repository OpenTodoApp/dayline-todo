import OpenTodoFeatures
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension EnvironmentValues {
    /// This window may take what something outside it asks to show: a tapped reminder, a
    /// Spotlight result, Open Today (``SwiftUI/View/tracksRequestWindow()``). `true` outside
    /// a tracked window.
    @Entry var takesRequests = true
    /// Leaves the next request to another window, until the user turns to this one again
    /// (``PassRequestsOn``).
    @Entry var passRequestsOn = PassRequestsOn()
    /// The window around this content (``RequestWindowHost``).
    @Entry fileprivate var requestWindow: UUID?
}

/// Leaves the next request to another window, until the user turns to this one again.
/// Calling it returns `false` when no other window is on screen; the caller then opens one.
///
/// A value that names its window rather than a closure, so SwiftUI can compare it and the
/// views that read it are not invalidated with every update of the environment (audit
/// F-5; a closure in an `@Entry` can't be compared).
struct PassRequestsOn: Hashable {
    /// The window it acts for; `nil` outside a tracked window, where there is no other.
    private let window: UUID?

    init() {
        window = nil
    }

    fileprivate init(window: UUID) {
        self.window = window
    }

    @MainActor func callAsFunction() -> Bool {
        guard let window else { return false }
        return RequestWindows.shared.passOn(from: window)
    }
}

extension View {
    /// Which window takes a request: the one the user worked in last (``WindowOrder``), so
    /// a tapped reminder never changes a window beside or behind it.
    ///
    /// - **iPad:** several windows can be on screen side by side. Only the one in use takes
    ///   a request, and only while it is active. On iPhone this is the only window.
    /// - **Mac:** the window the keyboard and the menu bar act on (`appearsActive`), or the
    ///   one they acted on last while another app, Settings or Quick Entry is in front
    ///   (audit F-5: every window used to take requests, and the first to notice won). With
    ///   no window on screen, one opens (``MacRequestWindowOpener``). This is a window's
    ///   content; ``RequestWindowHost`` follows the window around it.
    func tracksRequestWindow() -> some View {
        modifier(TracksRequestWindow())
    }
}

/// The order of the app's windows, shared by all of them.
@Observable
@MainActor
final class RequestWindows {
    static let shared = RequestWindows()

    private(set) var order = WindowOrder<UUID>()
    /// The content each window shows. The previous account's can
    /// still be fading out: only the latest one takes requests.
    private var contents: [UUID: UUID] = [:]

    func activated(_ window: UUID) {
        guard order.front != window else { return }
        order.activated(window)
    }

    #if os(iOS)
    private var keyboardWindow: UUID?

    /// Two visible scenes can resume in either order. Include both in the fallback
    /// order, but a later scene callback must not displace the one with the keyboard.
    func becameActive(_ window: UUID, focused: Bool) {
        focusChanged(in: window, focused: focused)
        if focused { return }
        var next = order
        next.activated(window)
        if let keyboardWindow { next.activated(keyboardWindow) }
        if next != order { order = next }
    }

    func focusChanged(in window: UUID, focused: Bool) {
        if focused {
            keyboardWindow = window
            activated(window)
        } else if keyboardWindow == window {
            keyboardWindow = nil
        }
    }
    #endif

    func left(_ window: UUID) {
        #if os(iOS)
        if keyboardWindow == window { keyboardWindow = nil }
        #endif
        order.left(window)
    }

    func appeared(_ content: UUID, in window: UUID) { contents[window] = content }

    /// Not when the window shows other content by now.
    func disappeared(_ content: UUID, in window: UUID) {
        if contents[window] == content { contents[window] = nil }
    }

    /// Whether `content` is what the window in front shows.
    func takesRequests(_ content: UUID, in window: UUID) -> Bool {
        order.front == window && contents[window] == content
    }

    /// `window` leaves the next request to the window used before it; `false` when there is
    /// none.
    func passOn(from window: UUID) -> Bool {
        left(window)
        return order.front != nil
    }
}

/// Implements `View.tracksRequestWindow()`.
struct TracksRequestWindow: ViewModifier {
    var windows = RequestWindows.shared
    @State private var id = UUID()
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @Environment(\.requestWindow) private var window

    func body(content: Content) -> some View {
        content
            .environment(\.takesRequests, takesRequests)
            .environment(\.passRequestsOn, window.map { PassRequestsOn(window: $0) } ?? PassRequestsOn())
            .onAppear {
                if let window { windows.appeared(id, in: window) }
            }
            .onDisappear {
                if let window { windows.disappeared(id, in: window) }
            }
    }

    private var takesRequests: Bool {
        #if os(iOS)
        guard scenePhase == .active else { return false }
        #endif
        return window.map { windows.takesRequests(id, in: $0) } ?? true
    }
}

/// Tracks the window outside the account-specific content. Rebuilding the content in a
/// background iPad window must not bring it forward just because its scene is active.
///
/// A change of account rebuilds the content of every window, often while none of them is
/// active (the account was switched or removed in Settings). The window the user worked in
/// last has to be known after that too, or no window takes the next request (issue #54).
struct RequestWindowHost: ViewModifier {
    var windows = RequestWindows.shared
    let window: UUID
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
    /// The window the keyboard and the menu bar act on.
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .environment(\.requestWindow, window)
            #if os(iOS)
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active: windows.becameActive(window, focused: appearsActive)
                case .background: windows.left(window)
                default: break
                }
            }
            .onChange(of: appearsActive) { _, isActive in
                if scenePhase == .active { windows.focusChanged(in: window, focused: isActive) }
            }
            #else
            // A window that goes behind another app stays the one in front of the app's.
            .onChange(of: appearsActive, initial: true) { _, isActive in
                if isActive { windows.activated(window) }
            }
            #endif
            .onDisappear { windows.left(window) }
    }
}

#if os(macOS)
/// Opens a window for what something outside the windows asks to show (a tapped reminder,
/// Open Today, Open Inbox) while no window is on screen: on the Mac the app stays open when
/// its last window closes, and nothing took the request (audit F-5). The new window takes it
/// when it appears. With a window on screen nothing opens: the window in front takes it, or,
/// while the account's database is still opening, its content does once it shows.
///
/// It starts with the app's first main window (``SwiftUI/View/registersMacMainWindow()``),
/// which also gives it the way to open another (`openWindow`). A window that shows only the
/// sign-in, after an account was removed, counts as opened too: once it is closed, the next
/// request opens a window again.
@MainActor
final class MacRequestWindowOpener {
    static let shared = MacRequestWindowOpener(
        router: AppReminders.shared.router, intents: AppIntentBridge.shared,
        hasWindowOnScreen: {
            // Settings and Help count; Quick Entry, menus and popovers can't become main. So
            // does a minimized window, and the windows of the hidden app (⌘H), which clicking
            // a notification shows again: the window in front takes the request, as before,
            // and no second one opens beside it. A closed window stays in `windows`, but
            // neither visible nor minimized.
            NSApp.isHidden || NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
        })

    private let router: ReminderTaskRouter
    private let intents: AppIntentBridge
    private let hasWindowOnScreen: @MainActor () -> Bool
    private var open: (@MainActor () -> Void)?
    /// The intents' request count when last looked at: a higher one is a new request.
    private var requestCount: Int
    /// A window was asked for and hasn't appeared yet.
    private var isOpening = false

    init(router: ReminderTaskRouter, intents: AppIntentBridge, hasWindowOnScreen: @escaping @MainActor () -> Bool) {
        self.router = router
        self.intents = intents
        self.hasWindowOnScreen = hasWindowOnScreen
        requestCount = intents.openRequests.count
    }

    /// A window appeared: from now on, a request that arrives while no window is on screen
    /// calls `open`.
    func start(opening open: @escaping @MainActor () -> Void) {
        let isWatching = self.open != nil
        self.open = open
        isOpening = false
        if !isWatching { watch() }
    }

    private func watch() {
        withObservationTracking {
            _ = router.pendingTaskID
            _ = router.pendingMove
            _ = intents.openRequests.count
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.requestsChanged()
                self?.watch()
            }
        }
    }

    private func requestsChanged() {
        let count = intents.openRequests.count
        let hasRequest = count != requestCount || router.pendingTaskID != nil || router.pendingMove != nil
        requestCount = count
        if hasWindowOnScreen() {
            isOpening = false
            return
        }
        guard hasRequest, !isOpening, let open else { return }
        isOpening = true
        open()
    }
}
#endif
