import Foundation
import Observation
import OpenTodoModel
import Synchronization

/// What the onboarding keeps on the device (issue #193): whether it was finished on this
/// install, and whether the user chose the demo data. Per device, not synced, no secrets.
public protocol OnboardingStorage: AnyObject, Sendable {
    var hasCompleted: Bool { get set }
    var usesDemoData: Bool { get set }
}

/// ``OnboardingStorage`` in `UserDefaults`.
public final class UserDefaultsOnboardingStorage: OnboardingStorage, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults

    /// The `UserDefaults` key of ``hasCompleted``.
    public static let completedKey = "DaylineOnboardingCompleted"
    /// The `UserDefaults` key of ``usesDemoData``.
    public static let demoDataKey = "DaylineUsesDemoData"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hasCompleted: Bool {
        get { defaults.bool(forKey: Self.completedKey) }
        set { defaults.set(newValue, forKey: Self.completedKey) }
    }

    public var usesDemoData: Bool {
        get { defaults.bool(forKey: Self.demoDataKey) }
        set { defaults.set(newValue, forKey: Self.demoDataKey) }
    }

    /// Forgets both values (`-OpenTodoResetOnboarding YES`, Debug test modes only).
    public func reset() {
        defaults.removeObject(forKey: Self.completedKey)
        defaults.removeObject(forKey: Self.demoDataKey)
    }
}

/// ``OnboardingStorage`` in memory: tests, and the test modes that don't ask for the
/// onboarding, so a UI test never sees what an earlier one stored.
public final class InMemoryOnboardingStorage: OnboardingStorage {
    private let state: Mutex<(completed: Bool, demo: Bool)>

    public var hasCompleted: Bool {
        get { state.withLock { $0.completed } }
        set { state.withLock { $0.completed = newValue } }
    }

    public var usesDemoData: Bool {
        get { state.withLock { $0.demo } }
        set { state.withLock { $0.demo = newValue } }
    }

    public init(hasCompleted: Bool = false, usesDemoData: Bool = false) {
        state = Mutex((hasCompleted, usesDemoData))
    }
}

/// The first-run onboarding (issue #193, docs/design.md "Onboarding") and what follows
/// from it: whether the onboarding, the sign-in flow or the content is shown while no
/// account is signed in, and the demo data.
///
/// - **First run:** shown once per install (``OnboardingLaunchRule``). Welcome → Connect
///   → either the sign-in flow (``OnboardingAction/connectServer``) or the demo data's
///   page and then the demo (``OnboardingAction/startDemo``). It counts as finished when
///   the user signs in or starts the demo; quitting before that shows it again.
/// - **Sign-in from here** has a Cancel that comes back: to the Connect page during the
///   first run, to the demo data when it was started from the demo (``connectServer()``).
///   Signing in ends the demo.
/// - **Show Welcome** in Settings (``showAgain(isSignedIn:)``): signed in, only the
///   welcome page with Done; otherwise the whole flow.
///
/// The model only decides; the app shows the screens and the repository (fixture data for
/// the demo).
@Observable
@MainActor
public final class OnboardingModel {
    /// What the window shows while this model decides.
    public enum Screen: Equatable, Sendable {
        /// The onboarding's pages.
        case onboarding
        /// The sign-in flow; `cancellable` adds Cancel, which calls ``cancelSignIn()``.
        case signIn(cancellable: Bool)
        /// The lists: of the signed-in account, or the demo data.
        case content
    }

    /// Whether the onboarding's pages are shown.
    public private(set) var isShown: Bool
    /// The pages pushed after the welcome page (a `NavigationStack` path).
    public var path: [OnboardingPage] = []
    /// Whether the pages were opened again from Settings while signed in: only the welcome
    /// page, with Done.
    public private(set) var isShownSignedIn = false
    /// Whether the sign-in flow was opened from the onboarding or the demo, so it can be
    /// cancelled back to it.
    public private(set) var isConnecting = false
    /// Whether the demo data is shown while no account is signed in.
    public private(set) var usesDemoData: Bool

    private let storage: any OnboardingStorage

    /// - Parameters:
    ///   - storage: The stored flag and demo choice.
    ///   - hasStoredAccount: An account is signed in at launch (live data only; fixture
    ///     data's placeholder account doesn't count).
    ///   - isTestMode: Fixture data or the fake sign-in (``AppLaunchMode``).
    ///   - asksForOnboarding: `--onboarding`: the real rule in a test mode.
    public init(
        storage: any OnboardingStorage, hasStoredAccount: Bool, isTestMode: Bool = false,
        asksForOnboarding: Bool = false
    ) {
        self.storage = storage
        switch OnboardingLaunchRule.decide(
            hasCompleted: storage.hasCompleted, hasStoredAccount: hasStoredAccount, isTestMode: isTestMode,
            asksForOnboarding: asksForOnboarding)
        {
        case .show:
            isShown = true
        case .skip:
            isShown = false
        case .skipAndRemember:
            isShown = false
            storage.hasCompleted = true
        }
        // A stored account always wins over the demo; the flag is cleared at sign-in.
        usesDemoData = storage.usesDemoData && !hasStoredAccount
    }

    /// Whether the onboarding was finished on this install.
    public var hasCompleted: Bool { storage.hasCompleted }

    /// The current page: the last pushed one, or the welcome page.
    public var page: OnboardingPage { path.last ?? .welcome }

    /// What to show, given whether an account is signed in.
    public func screen(hasAccount: Bool) -> Screen {
        if isShown { return .onboarding }
        if hasAccount { return .content }
        if usesDemoData, !isConnecting { return .content }
        return .signIn(cancellable: isConnecting)
    }

    /// Whether the content may be shown while no account is signed in (the demo data).
    public var showsContentWithoutAccount: Bool { usesDemoData && !isConnecting }

    /// The actions the buttons of `page` offer, primary first.
    public func actions(on page: OnboardingPage) -> [OnboardingAction] {
        switch page {
        case .welcome: isShownSignedIn ? [.done] : [.continue]
        case .connect: [.connectServer, .tryDemo]
        case .demoReady: [.startDemo]
        }
    }

    /// Carries out a button of the onboarding.
    public func perform(_ action: OnboardingAction) {
        switch action {
        case .continue:
            path = [.connect]
        case .done:
            close()
        case .connectServer:
            // The path stays, so Cancel in the sign-in flow comes back to this page.
            isConnecting = true
            isShown = false
        case .tryDemo:
            path = [.connect, .demoReady]
        case .startDemo:
            usesDemoData = true
            storage.usesDemoData = true
            storage.hasCompleted = true
            isConnecting = false
            close()
        }
    }

    /// Closes the pages without choosing (Done, or Close when opened from Settings).
    public func close() {
        isShown = false
        isShownSignedIn = false
        path = []
    }

    /// Whether the pages can be closed without a choice: only when opened again from
    /// Settings after the first run was finished.
    public var canClose: Bool { isShown && storage.hasCompleted }

    /// Show Welcome in Settings.
    public func showAgain(isSignedIn: Bool) {
        isShownSignedIn = isSignedIn
        isConnecting = false
        path = []
        isShown = true
    }

    /// Connect a Server… while the demo data is shown (Settings): the sign-in flow, with
    /// Cancel back to the demo.
    public func connectServer() {
        guard !isShown else { return }
        isConnecting = true
    }

    /// Whether the sign-in flow offers the demo data (audit I-6): when it shows because no
    /// account is signed in, after a sign-out, not when it was opened from the onboarding or
    /// the demo, whose Cancel goes back there.
    public var offersDemoInSignIn: Bool { !isConnecting && !usesDemoData }

    /// Try the Demo Data in the sign-in flow: the demo data's page, as from the first run's
    /// Connect page; Back goes to that page and Close back to the sign-in flow.
    public func showDemoFromSignIn() {
        guard offersDemoInSignIn, !isShown else { return }
        isShownSignedIn = false
        path = [.connect, .demoReady]
        isShown = true
    }

    /// Cancel in the sign-in flow opened from here: back to the Connect page during the
    /// first run, else back to the demo data.
    public func cancelSignIn() {
        guard isConnecting else { return }
        isConnecting = false
        if !storage.hasCompleted {
            if path.isEmpty { path = [.connect] }
            isShown = true
        }
    }

    /// The signed-in account changed. A sign-in finishes the onboarding and ends the demo;
    /// a sign-out changes nothing here (the sign-in flow follows, as before).
    public func accountChanged(isSignedIn: Bool) {
        guard isSignedIn else { return }
        storage.hasCompleted = true
        storage.usesDemoData = false
        usesDemoData = false
        isConnecting = false
        if isShown, !isShownSignedIn { close() }
    }
}
