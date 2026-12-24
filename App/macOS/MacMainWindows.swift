#if os(macOS)
import AppKit
import SwiftUI

/// The app's main windows (`WindowGroup(id: MacWindow.id)`), whatever they show: the lists,
/// the sign-in or the welcome. Show Welcome and Connect a Server in Settings bring one to the
/// front (``bringFront(of:)``).
///
/// Each main window adds itself with a view inside it (``SwiftUI/View/registersMacMainWindow()``),
/// whose public `NSView.window` is the window. They used to be found by the identifier SwiftUI
/// gives its windows, which is private and may change (audit F-16).
///
/// It also follows the window for requests from outside the app (``RequestWindowHost``): it
/// stays when the account, and with it the window's content, changes.
@MainActor
@Observable
final class MacMainWindows {
    static let shared = MacMainWindows()

    /// More than one main window is open, on screen or not: a switch of the server changes them
    /// all.
    var hasSeveral: Bool { windows.count > 1 }

    /// Each main window, by the ID of its registering view; a closed window's goes with it.
    private var windows: [UUID: () -> NSWindow?] = [:]

    func add(_ id: UUID, window: @escaping () -> NSWindow?) {
        windows[id] = window
    }

    func remove(_ id: UUID) {
        windows[id] = nil
    }

    /// The first of `ordered` that is a main window on screen; `nil` without one.
    /// - Parameter ordered: The app's windows, front to back (`NSApplication.orderedWindows`).
    func front(of ordered: [NSWindow]) -> NSWindow? {
        let main = windows.values.compactMap { $0() }
        return ordered.first { window in window.isVisible && main.contains { $0 === window } }
    }

    /// Brings the main window in front to the front.
    /// - Returns: `false` when no main window is on screen; the caller opens one.
    func bringFront(of ordered: [NSWindow]) -> Bool {
        guard let window = front(of: ordered) else { return false }
        window.makeKeyAndOrderFront(nil)
        return true
    }
}

extension View {
    /// Adds the window to ``MacMainWindows`` and to the windows that can take a request
    /// (``RequestWindows``). At the root of `WindowGroup(id: MacWindow.id)`, outside the
    /// sign-in, the welcome and the account's content, so the window counts whatever it shows.
    func registersMacMainWindow() -> some View {
        modifier(RegistersMacMainWindow())
    }
}

private struct RegistersMacMainWindow: ViewModifier {
    @State private var id = UUID()
    @State private var host = HostWindow()
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .modifier(RequestWindowHost(window: id))
            .background(HostWindowReader(host: host))
            .onAppear {
                let host = host
                MacMainWindows.shared.add(id) { host.window }
                let openWindow = openWindow
                MacRequestWindowOpener.shared.start { openWindow(id: MacWindow.id) }
            }
            .onDisappear { MacMainWindows.shared.remove(id) }
    }
}
#endif
