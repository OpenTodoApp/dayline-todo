import Foundation
import OpenTodoFeatures
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Sync while the app is not in front (issue #377; docs/architecture.md, "Background
/// sync"). One for the app's lifetime; it only reports what the system tells it to
/// ``BackgroundSyncLifecycle``, which decides.
///
/// - **iPhone:** asks for the next background runs at launch, when an account opens and
///   on the way to the background, where it also sends the pending changes, if there are
///   any, inside `UIApplication.beginBackgroundTask` (``BackgroundFlush``).
/// - **Accounts that are not open (issue #60):** they have no live stream. When the app
///   becomes active, when an account opens and about every 5 minutes, all of them are refreshed
///   while reminders are scheduled here, else only those with something to send. New tasks that
///   wait for a server to confirm their workspace are tried again then too.
/// - **Mac:** the app keeps running when its last window closes (its app delegate does not
///   say otherwise), and so do the live-updates stream, the network path
///   observer and these two: the 5 min poll and the sync on wake from sleep.
///
/// Nothing here is push: when the app is not running, only iOS's background tasks sync.
@MainActor
final class AppBackgroundSync {
    static let shared = AppBackgroundSync()

    private var lifecycle: BackgroundSyncLifecycle?
    private weak var session: AccountSession?
    private var reminderRefresh: Task<Void, Never>?
    #if os(iOS)
    private var foregroundPoll: Task<Void, Never>?
    #endif

    private init() {}

    /// Once, from `AppAccounts.connect()` (the app's `init()`), after the background tasks
    /// were registered (`AppReminders.connect`). `session` is `nil` on fixture data: then
    /// nothing syncs, and the next run is still asked for (it completes at once).
    func connect(session: AccountSession?) {
        guard lifecycle == nil else { return }
        self.session = session
        #if os(iOS)
        var flush: BackgroundFlush?
        if let session {
            flush = BackgroundFlush(
                system: Self.backgroundTime(named: "Send changes"), session: session,
                before: {
                    // Text that was still being typed, and commands queued by the
                    // extensions (WP-51), go out with the flush.
                    await AppTaskEdits.shared.waitUntilSaved()
                    await AppExtensionLink.shared.takeIn(sendsChanges: false)
                })
        }
        #else
        let flush: BackgroundFlush? = nil
        #endif
        let lifecycle = BackgroundSyncLifecycle(sync: session?.sync, live: session?.live, flush: flush) {
            BackgroundRefreshTask.scheduleNext()
        }
        self.lifecycle = lifecycle
        lifecycle.launched()
        #if os(macOS)
        guard session != nil else { return }
        BackgroundRefreshTask.startPoll { [weak self] in
            lifecycle.pollTimerFired()
            self?.refreshOtherServers()
        }
        // Wake from sleep is posted on the workspace's own notification centre. Never
        // removed: this object lives as long as the app.
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                lifecycle.systemDidWake()
                self?.refreshOtherServers()
            }
        }
        #endif
    }

    /// An account's repository opened (sign-in, another account).
    func accountOpened() {
        lifecycle?.accountOpened()
        refreshOtherServers()
    }

    private func refreshOtherServers() {
        reminderRefresh?.cancel()
        guard let session, session.hasOtherReminderAccounts else { return }
        reminderRefresh = Task {
            await session.waitUntilOpened()
            guard !Task.isCancelled else { return }
            await AppExtensionLink.shared.takeIn()
            guard !Task.isCancelled else { return }
            let reminders = AppReminders.shared.coordinator
            await session.refreshInactiveAccounts(for: reminders.settings)
            guard !Task.isCancelled, reminders.settings.schedulesReminders else { return }
            await reminders.rescheduleNow()
        }
    }

    /// The app's scene phase (`AppAccounts.scenePhaseChanged`).
    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .background { lifecycle?.enteredBackground() }
        if phase == .active { refreshOtherServers() }
        #if os(iOS)
        if phase == .background {
            reminderRefresh?.cancel()
            foregroundPoll?.cancel()
            foregroundPoll = nil
        } else if phase == .active, foregroundPoll == nil, session != nil {
            // Inactive servers have no live stream. Outside the foreground, only the
            // system's budgeted refresh jobs may start these exchanges.
            foregroundPoll = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.refreshOtherServers()
                }
            }
        }
        #endif
    }

    /// After a background run's sync and reminders: the widgets get the Today list as it is
    /// now and reload when it changed, and the Watch gets its snapshot again.
    static func publish() async {
        await AppExtensionLink.shared.publishNow()
        #if os(iOS)
        await PhoneWatchLink.shared.sendTodayNow()
        #endif
    }

    #if os(iOS)
    /// Background time from UIKit. The expiration handler is called on the main thread.
    static func backgroundTime(named name: String) -> BackgroundFlush.System {
        BackgroundFlush.System(
            begin: { expired in
                let identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
                    MainActor.assumeIsolated { expired() }
                }
                return identifier == .invalid ? nil : identifier.rawValue
            },
            end: { rawValue in
                UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: rawValue))
            })
    }
    #endif
}
