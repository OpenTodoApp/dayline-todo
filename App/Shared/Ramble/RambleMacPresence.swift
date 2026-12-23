#if os(macOS)
import AppKit
import OpenTodoFeatures

/// Tells a Ramble when its user leaves the Mac, so the microphone doesn't stay on (issue #11).
/// SwiftUI's scene phase isn't enough: a Mac's windows stay open while nobody is there.
///
/// AppKit has no notification for the lock screen itself. So a recording ends whenever Dayline is
/// no longer the active app, as behind the lock screen or another app, and on every documented
/// sign that the Mac is left alone.
@MainActor
final class RambleMacPresence {
    /// Posted by the workspace: the Mac or its displays go to sleep, or another user takes over.
    static let leavingWorkspace: [Notification.Name] = [
        NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
        NSWorkspace.sessionDidResignActiveNotification,
    ]

    private let app: NotificationCenter
    private let workspace: NotificationCenter
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// - Parameters:
    ///   - app: Where the app posts; tests pass centers of their own.
    ///   - workspace: Where the workspace posts.
    init(app: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.app = app
        self.workspace = workspace
    }

    /// Follows the Mac for `model` until ``stop()``.
    func follow(_ model: RambleModel, isActive: Bool) {
        stop()
        model.setInFront(isActive)
        for name in Self.leavingWorkspace {
            observe(name, in: workspace) { [weak model] in model?.pause() }
        }
        observe(.NSApplicationProtectedDataWillBecomeUnavailable, in: app) { [weak model] in
            model?.pause()
        }
        observe(NSApplication.didResignActiveNotification, in: app) { [weak model] in model?.setInFront(false) }
        observe(NSApplication.didBecomeActiveNotification, in: app) { [weak model] in model?.setInFront(true) }
    }

    func stop() {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    private func observe(
        _ name: Notification.Name, in center: NotificationCenter, then action: @escaping @MainActor @Sendable () -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }
}
#endif
