import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

/// Connects the App Intents of WP-50 (Complete Task, Open Today, Open Inbox) and Spotlight
/// to the running app. The repository the intents use is ``QuickAddIntentBridge``'s, which
/// follows the account; this bridge adds what those intents need besides it:
///
/// - **Open requests:** Open Today, Open Inbox and a task picked in Spotlight ask a window
///   to show a place (``PendingOpenRequests``: the latest wins, one window takes it).
/// - **Spotlight:** the index follows the signed-in live account (``follow(_:)`` from
///   `AppAccounts`): filled with the account's open tasks, cleared at sign-out and before
///   another account's tasks go in. Fixture data is never indexed (issue #185): on it the
///   index is cleared, as at sign-out, while the intents still use the fixtures.
/// - **Privacy (issue #81):** Spotlight holds an account's tasks only while its
///   ``IntegrationPrivacy`` shows lists (``applyPrivacy(_:)``): locked, unknown, reported as
///   encrypted, or encrypted without an export grant clears the index, as at sign-out, and
///   nothing is indexed until the policy allows it again.
/// - **Sending a change made from Siri:** the system may launch the app in the background
///   for an intent and suspend it right after; ``syncAfterWrite()`` asks for a little
///   background time so the change reaches the server.
@Observable
@MainActor
final class AppIntentBridge {
    static let shared = AppIntentBridge()

    /// Requests from intents and Spotlight; windows observe ``PendingOpenRequests/count``.
    private(set) var openRequests = PendingOpenRequests()
    /// The account's sync triggers (`AppAccounts.connect()`); `nil` on fixture data.
    @ObservationIgnored var sync: (any IntentSync)?
    /// Sends what was stored for an account that is not open (`AppAccounts.connect()`, issue #60);
    /// `nil` on fixture data. It checks that account and its repository itself.
    @ObservationIgnored var sendInactive: (@MainActor (IntentTarget) async -> Void)?
    #if os(iOS)
    @ObservationIgnored var backgroundTime = AppBackgroundSync.backgroundTime(named: "Sync after Shortcut")
    @ObservationIgnored private weak var live: LiveRepository?
    #endif
    @ObservationIgnored private let spotlight: SpotlightTaskIndexer
    /// What Spotlight may hold (issue #81); the 1.0 behavior until the account session
    /// connects a policy (`AppIntegrationPrivacy`).
    @ObservationIgnored private(set) var privacy = IntegrationPrivacy.legacy
    @ObservationIgnored private var followed: (repository: (any Repository)?, owner: RouteOwner)?

    /// - Parameter spotlight: Core Spotlight's index; tests pass one of their own.
    init(spotlight: SpotlightTaskIndexer = SpotlightTaskIndexer(index: CoreSpotlightTaskIndex())) {
        self.spotlight = spotlight
    }

    /// The live account's repository, or `nil` while signed out or on fixture data: Spotlight
    /// follows it.
    func follow(_ repository: (any Repository)?, owner: RouteOwner) {
        followed = (repository, owner)
        #if os(iOS)
        // The capture bridge has a workspace wrapper. This bridge follows the
        // underlying account repository, which owns the sync engine.
        live = repository as? LiveRepository
        #endif
        guard case let .account(id) = owner else { return spotlight.follow(nil) }
        // Issue #81: an index the policy does not allow is cleared, as at sign-out.
        guard privacy.showsLists(for: id.rawValue) else { return spotlight.follow(nil) }
        spotlight.follow(repository, owner: owner)
    }

    /// The account session's privacy policy for Spotlight (issue #81). When it stops
    /// allowing the open account's tasks, the index is cleared; when it allows them again,
    /// they are indexed again.
    ///
    /// At a launch nothing is followed until the account's database is open, which can fail. An
    /// account that was reported as encrypted does not wait for that: what an earlier launch may
    /// have left of it goes at once.
    func applyPrivacy(_ privacy: IntegrationPrivacy) {
        let previous = self.privacy
        self.privacy = privacy
        if followed == nil, privacy.encryption == .reported { spotlight.follow(nil) }
        guard let followed, case let .account(id) = followed.owner,
            previous.showsLists(for: id.rawValue) != privacy.showsLists(for: id.rawValue)
        else { return }
        follow(followed.repository, owner: followed.owner)
    }

    /// Asks a window to show `request`. A task names the `owner` whose data it is in
    /// (issue #54); Today and the Inbox need none.
    func request(_ request: OpenRequest, owner: RouteOwner? = nil) {
        openRequests.request(request, owner: owner)
    }

    /// Takes the waiting request, if any, for a window of `owner`. Only one window gets
    /// it; a task of another owner is dropped (``PendingOpenRequests/take(for:)``).
    func takeOpenRequest(for owner: RouteOwner) -> OpenRequest? {
        openRequests.take(for: owner)
    }

    /// Sends what an intent or the share sheet stored in `target`, with background time on
    /// iPhone (issue #60): the open account with its own sync, any other one with the engine of
    /// the repository that took the change (``AccountSession/sendInactiveCapture(_:)``), whether
    /// reminders are on or not. Returns at once.
    ///
    /// The open account's sync is not asked for another one's change, and is not stopped when
    /// that one's grant expires. When accounts were switched during the write, nothing is sent
    /// here: the change stays in its own account's outbox, which the app sends with the next
    /// refresh of the accounts that are not open.
    func syncAfterWrite(to target: IntentTarget, in bridge: QuickAddIntentBridge = .shared) {
        guard !target.isSame(as: bridge.intentTarget) else { return syncAfterWrite() }
        guard let sendInactive else { return }
        #if os(iOS)
        let live = target.repository.unscoped as? LiveRepository
        let flush = BackgroundFlush(
            system: backgroundTime, mayRun: { true }, hasPendingChanges: { true },
            flush: { await sendInactive(target) },
            cancel: { await live?.syncEngine.cancelScheduledRuns() })
        flush.start()
        #else
        Task { await sendInactive(target) }
        #endif
    }

    /// Sends the account's changes now, with background time on iPhone, after an intent
    /// wrote without the app on screen. Returns at once. Not the user's sync request: it
    /// waits for the server's `Retry-After` (``SyncScheduler/refresh(manual:)``).
    func syncAfterWrite() {
        guard let sync, sync.isAttached else { return }
        #if os(iOS)
        let live = live
        // Every write gets its own grant. An expiration releases this caller and
        // stops scheduled work only on the repository that received the write.
        let flush = BackgroundFlush(
            system: backgroundTime, mayRun: { true }, hasPendingChanges: { true },
            flush: { [self] in
                guard self.live === live, self.sync === sync else { return }
                await sync.refresh(manual: false)
            },
            cancel: { await live?.syncEngine.cancelScheduledRuns() })
        flush.start()
        #else
        Task { await sync.refresh(manual: false) }
        #endif
    }
}

/// What ``AppIntentBridge/syncAfterWrite()`` asks of the account's sync: the app's
/// ``SyncScheduler``, or a test's stand-in.
@MainActor
protocol IntentSync: AnyObject {
    /// Whether an account's repository is attached; otherwise there is nothing to send.
    var isAttached: Bool { get }
    /// Sends the changes and fetches the server's. `manual` is the user's own request,
    /// which does not wait for the server's `Retry-After`.
    func refresh(manual: Bool) async
}

extension SyncScheduler: IntentSync {}
