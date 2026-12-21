#if os(iOS)
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import StoreKit
import UIKit

/// The menu that a long press on the app icon opens on iPhone and iPad (Home Screen quick
/// actions, WP-24): Add Task, Today with the number of open tasks, Upcoming, and Report a
/// Problem. What it holds and where each action goes is ``HomeScreenQuickAction``'s
/// (tested in OpenTodoFeatures); this writes the items and follows a tap.
///
/// - **Items:** written as dynamic shortcut items, which iOS keeps between launches. Again
///   whenever the widgets' Today state changes (`AppExtensionLink`) and when the app goes
///   to the background, so Today's number is the Today widget's. Fixture data never writes
///   that state, so the demo shows no number.
/// - **A tap:** reaches the scene it opens or brings forward (``QuickActionSceneDelegate``)
///   and goes the way a tapped widget does: Quick Add through ``QuickAddIntentBridge``,
///   Today and Upcoming through ``AppIntentBridge``, so the window in use shows them (on
///   iPad by the request window's rules). Report a Problem opens the feedback tracker's form
///   in the browser, filled in as Settings › Feedback fills it.
/// - **TestFlight:** iOS adds Send Beta Feedback there, so Report a Problem is left out
///   (``HomeScreenQuickAction/showsFeedback(environment:isDebugBuild:)``).
@MainActor
final class AppQuickActions {
    static let shared = AppQuickActions()

    /// The App Store environment of this install; `nil` until read, and when it can't be.
    private var environment: AppStoreEnvironment?
    /// The items last written, to write only a change.
    private var written: [HomeScreenQuickAction.Item]?
    /// Report a Problem was tapped while the app was not active yet: the browser opens
    /// once it is (a cold start).
    private var opensFeedbackWhenActive = false
    private var isStarted = false
    /// Counts the calls of ``update()``: an update that reads the count while a later one
    /// starts leaves the items to the later one.
    private var updates = 0
    #if DEBUG
    /// Today's number on fixture data, for screenshots of the menu (`--quick-actions-fixture-count`).
    private var fixtureCount: Int?
    #endif

    private init() {}

    /// Writes the items and keeps them up to date; once, at launch.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        update()
        // Leaving for the Home Screen: the number is the widget's at that moment.
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppQuickActions.shared.update() }
        }
        _ = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { AppQuickActions.shared.openFeedbackIfWaiting() }
        }
        Task {
            await readEnvironment()
            #if DEBUG
            await readFixtureCount()
            #endif
            update()
        }
    }

    /// Writes the items as they are now: after the widgets' Today state changed, and on the
    /// way to the background. Today's number is read from the shared folder off the main actor
    /// (audit R7); of several updates under way, only the latest writes.
    func update() {
        updates += 1
        // Replace a cached subtitle immediately, even while widget cleanup is pending.
        guard Self.canShowCount(AppIntegrationPrivacy.current) else {
            publish(count: nil)
            return
        }
        let update = updates
        Task {
            var count = await AppExtensionLink.shared.todayCount()
            guard update == updates else { return }
            #if DEBUG
            count = count ?? fixtureCount
            #endif
            publish(count: Self.canShowCount(AppIntegrationPrivacy.current) ? count : nil)
        }
    }

    static func canShowCount(_ privacy: IntegrationPrivacy) -> Bool {
        // A cached Home Screen count carries no account identifier.
        privacy.showsLists(for: nil)
    }

    private func publish(count: Int?) {
        let items = HomeScreenQuickAction.items(
            todayCount: count,
            showsFeedback: HomeScreenQuickAction.showsFeedback(
                environment: environment, isDebugBuild: Self.isDebugBuild))
        guard items != written else { return }
        written = items
        UIApplication.shared.shortcutItems = items.map { Self.shortcutItem($0) }
    }

    /// Follows a tapped item; `false` for an item the app didn't write.
    @discardableResult
    func perform(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = HomeScreenQuickAction(type: item.type) else { return false }
        switch action.target {
        case .quickAdd:
            QuickAddIntentBridge.shared.requestQuickAdd()
        case let .open(request):
            AppIntentBridge.shared.request(request)
        case .reportProblem:
            opensFeedbackWhenActive = true
            openFeedbackIfWaiting()
        }
        return true
    }

    // MARK: - Items

    /// `bundle`: the app's, or one language's in tests.
    static func shortcutItem(_ item: HomeScreenQuickAction.Item, bundle: Bundle = .main) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: item.action.type, localizedTitle: title(item.action, bundle: bundle),
            localizedSubtitle: subtitle(item, bundle: bundle),
            icon: UIApplicationShortcutIcon(systemImageName: item.action.symbolName))
    }

    /// The names the app gives these lists and actions elsewhere (`HomeScreenQuickActionStringsTests`).
    static func title(_ action: HomeScreenQuickAction, bundle: Bundle = .main) -> String {
        switch action {
        case .addTask: String(localized: "Add Task", table: "QuickActions", bundle: bundle)
        case .today: String(localized: "Today", table: "QuickActions", bundle: bundle)
        case .upcoming: String(localized: "Upcoming", table: "QuickActions", bundle: bundle)
        case .feedback: String(localized: "Report a Problem", table: "QuickActions", bundle: bundle)
        }
    }

    /// "3 tasks" under Today; that Report a Problem leaves the app for GitHub.
    static func subtitle(_ item: HomeScreenQuickAction.Item, bundle: Bundle = .main) -> String? {
        switch item.action {
        case .today: item.count.map { String(localized: "\($0) tasks", table: "QuickActions", bundle: bundle) }
        case .feedback: String(localized: "Opens GitHub in your browser", table: "QuickActions", bundle: bundle)
        case .addTask, .upcoming: nil
        }
    }

    // MARK: - Report a Problem

    private func openFeedbackIfWaiting() {
        guard opensFeedbackWhenActive, UIApplication.shared.applicationState == .active else { return }
        opensFeedbackWhenActive = false
        let device = FeedbackLinks.Device.touchDevice(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        guard let url = FeedbackLinks.reportProblem(app: .current, device: device) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - TestFlight

    private static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Reads which App Store environment signed this install. A Debug build never asks:
    /// it is never TestFlight's. Without an answer (offline at the first launch) Report a
    /// Problem shows, and the next launch asks again.
    private func readEnvironment() async {
        guard !Self.isDebugBuild, let result = try? await AppTransaction.shared else { return }
        let transaction: AppTransaction
        switch result {
        case let .verified(verified): transaction = verified
        case let .unverified(unverified, _): transaction = unverified
        }
        environment =
            switch transaction.environment {
            case .production: .production
            case .sandbox: .sandbox
            case .xcode: .xcode
            default: nil
            }
    }

    // MARK: - Screenshots

    #if DEBUG
    /// With `--quick-actions-fixture-count` on fixture data, Today's number is the fixture
    /// Today's, counted as the live account's is, for screenshots of the menu. Fixture data
    /// never writes the widgets' state, so without it the demo shows no number.
    private func readFixtureCount() async {
        guard ProcessInfo.processInfo.arguments.contains("--quick-actions-fixture-count"),
            let repository = QuickAddIntentBridge.shared.repository,
            let ahead = await SharedTodayFeed.current(of: repository)
        else { return }
        let now = Date()
        let state = SharedTodayPublisher.state(
            account: SharedAccount(id: "fixtures"), ahead: ahead, now: now, calendar: .autoupdatingCurrent,
            dayStartMinutes: nil)
        fixtureCount = HomeScreenQuickAction.todayCount(
            state: state, queued: [], now: now, calendar: .autoupdatingCurrent)
    }
    #endif
}
#endif
