import OpenTodoFeatures
import OpenTodoRepository
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

@main
struct OpenTodoApp: App {
    #if os(macOS)
    /// Handles the Dock menu and waits for pending edits on quit.
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    #elseif os(iOS)
    /// Writes the Home Screen quick actions and gives the scenes their delegate, which
    /// receives them (WP-24).
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    #endif
    /// The accounts, the sign-in gate, the repository and the sync triggers for this launch
    /// (``AppLaunchMode``): the live account by default (the sign-in flow without one),
    /// fixture data in UI tests and Debug demos (`--fixtures`).
    @State private var accounts: AppAccounts
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // For Instruments and the performance tests (issue #414): no data, only intervals.
        LaunchSignpost.begin()
        // Hosted tests start their own local StoreKit session before accessing the store.
        if NSClassFromString("XCTestCase") == nil {
            DaylineTips.shared.observeTransactions()
        }
        let accounts = LaunchSignpost.interval("LaunchAccounts") { AppAccounts.make() }
        _accounts = State(initialValue: accounts)
        #if os(iOS)
        // UI tests (they always launch with `--fixtures`) run without UIKit animations:
        // sheets, pushes and the keyboard appear at once, so XCUITest waits less for the
        // app to settle (issue #151). Never in a live launch; only Debug builds have test modes.
        if accounts.mode != .live, ProcessInfo.processInfo.arguments.contains("--fixtures") {
            UIView.setAnimationsEnabled(false)
        }
        #endif
        // Before any window exists: the system can launch the app in the background for an
        // App Intent or a Watch command (WP-32), which then reach the account's repository.
        LaunchSignpost.interval("LaunchConnect") { accounts.connect() }
        #if DEBUG && os(macOS)
        // Quick Entry is outside the windows and takes its tasks from the bridge.
        if let recovery = QuickAddRecoveryFixture.repository { QuickAddIntentBridge.shared.follow(recovery) }
        #endif
        // Add Task says which account it uses while several are signed in (issue #60).
        if let session = accounts.session {
            QuickAddIntentBridge.shared.nameAccounts(of: session)
            QuickAddIntentBridge.shared.followCaptureDefault(of: session, views: accounts.serverViews)
            // Siri and Shortcuts use an encrypted account while it is unlocked (issue #81).
            QuickAddIntentBridge.shared.followEncryption(of: session)
            #if os(iOS)
            PhoneWatchLink.shared.followEncryption(of: session)
            #endif
        }
        // Unsaved text in the task details goes to disk at the same moments; the Mac's Quit
        // and the way to the background also save it (`AppTaskEdits`).
        // Quick Add and the Mac's Quick Entry write their drafts at most twice a second
        // (WP-61, issue #253); what is still only in memory is written before the app ends.
        // Leaving the foreground writes it too (`AppAccounts.scenePhaseChanged`), which covers
        // the iPhone's app switcher; on the Mac, so does resigning active (another app comes
        // forward while a window stays visible).
        #if os(iOS)
        let notifications = [UIApplication.willTerminateNotification]
        #elseif os(macOS)
        let notifications = [NSApplication.willTerminateNotification, NSApplication.didResignActiveNotification]
        #endif
        for name in notifications {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    AppQuickAddDraft.flush()
                    AppTaskEdits.shared.record()
                }
            }
        }
        #if os(iOS)
        // The system can launch the app in the background before the first unlock after a
        // restart (a background refresh, a Watch command): the account list and the Keychain
        // cannot be read then. They are read again as soon as the device is unlocked, so
        // the account is there before the app is opened (issue #387).
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { accounts.recoverSignIn() }
        }
        #endif
    }

    var body: some Scene {
        // The ID lets File › New Window open another window on the Mac (MacWindow.id).
        WindowGroup(id: "main") {
            RootView()
                .modifier(AccountWindow(accounts: accounts, scenePhase: scenePhase))
                .mainWindowRoot()
        }
        #if os(iOS)
        // The iPad's menu bar and keyboard shortcuts. An iPhone has the shell's own.
        .commands {
            if PadCommands.isAvailable { PadCommands() }
        }
        #endif
        #if os(macOS)
        .defaultSize(width: 1_100, height: 700)
        .commands {
            MacCommands()
            MacRefreshCommand(refresh: accounts.refresh)
            MacHelpCommands()
        }
        #endif
        #if os(iOS)
        // One task beside the lists (iPad): Open in New Window.
        WindowGroup(id: AppWindow.task, for: TaskRef.self) { $ref in
            TaskWindowRootView(ref: ref)
                .modifier(AccountWindow(accounts: accounts, scenePhase: scenePhase))
        }
        #endif
        #if os(macOS)
        // Settings (⌘,) with toolbar tabs (WP-42).
        Settings {
            MacSettingsView(accounts: accounts)
                .environment(\.calendarEvents, AppCalendarEvents.shared)
        }
        // Help › Dayline Help (⌘?).
        MacHelpScene()
        #endif
    }
}

extension View {
    /// The root of a main window. On the Mac, Settings finds it by this to bring it to the
    /// front (``MacMainWindows``, audit F-16).
    fileprivate func mainWindowRoot() -> some View {
        #if os(macOS)
        registersMacMainWindow()
        #else
        self
        #endif
    }
}

/// What every window of the app shares: the open account's data, the sign-in gate and the
/// onboarding.
private struct AccountWindow: ViewModifier {
    #if os(iOS)
    @State private var requestWindow = UUID()
    #endif
    @State private var servers = ServerNavigation()
    let accounts: AppAccounts
    /// The app's phase (active while any scene is), not the window's.
    let scenePhase: ScenePhase

    /// The tasks on disk that Quick Add's recovery tests ask for, shown without accounts as in
    /// a preview.
    private var recoveryFixture: (any Repository)? {
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        return QuickAddRecoveryFixture.repository
        #else
        return nil
        #endif
    }

    func body(content: Content) -> some View {
        content
            .environment(\.repository, recoveryFixture ?? accounts.repository)
            // Whose data that is (issue #54): stored selections, drags and open
            // requests are scoped to it.
            .environment(\.routeOwner, RouteOwner(accounts))
            .environment(\.repositoryUndoScope, accounts.undoScope)
            .environment(\.taskEditDrafts, accounts.taskEditDrafts)
            .environment(\.syncRefresh, accounts.refresh)
            .environment(\.liveUpdates, accounts.liveUpdates)
            // The device's calendar events in Today and Upcoming (issue #322).
            .environment(\.calendarEvents, AppCalendarEvents.shared)
            .environment(\.commentAccountID, accounts.commentAccountID)
            // The screens build their models from the repository once; a sign-in or
            // sign-out that changes it rebuilds them.
            .id(accounts.repositoryID)
            .signInGate(accounts)
            .environment(\.serverAccounts, recoveryFixture == nil ? accounts : nil)
            .environment(
                \.isEncryptedSession, recoveryFixture == nil && accounts.session?.isEncryptedSession == true)
            .environment(\.serverNavigation, servers)
            .alert(servers.failureMessage, isPresented: Bindable(servers).failed) {}
            .offersServerSignIn(servers, accounts: accounts)
            // The first-run onboarding, and Show Welcome from Settings (issue #193).
            .onboardingGate(accounts.onboarding)
            #if os(iOS)
            // A switch changes every window: the others say so (``SwitchNotice``).
            .modifier(SwitchNoticeHost(accounts: accounts, window: requestWindow))
            // Applies to the main and standalone task windows, outside the repository ID.
            .modifier(RequestWindowHost(window: requestWindow))
            #endif
            // `.foreground` and the poll.
            .onChange(of: scenePhase, initial: true) { _, phase in
                accounts.scenePhaseChanged(phase)
            }
            // For Instruments (issue #414): when the first window showed its content.
            .onAppear { LaunchSignpost.firstWindowAppeared() }
    }
}
