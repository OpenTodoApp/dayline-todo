import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
#if os(iOS)
import UIKit
#elseif os(macOS)
import CoreGraphics
#endif

/// What Add Task needs to find and write to an Inbox while several accounts are signed in, or a
/// default was set (issue #60). The target is the open account, `nil` while none is. The app
/// connects the account session and its Combined Lists settings
/// (``QuickAddIntentBridge/followCaptureDefault(of:views:)``).
struct IntentCapture {
    /// The Inboxes there are now; `nil` while there is nothing to choose.
    var options: @MainActor (IntentTarget?, IntentCaptureDefault) async throws -> IntentCaptureOptions?
    /// Default for New Tasks as it is now.
    var preference: @MainActor () -> IntentCaptureDefault
    /// Stores the draft in exactly this Inbox, or throws. The last closure is asked right before.
    var store:
        @MainActor (TaskDraft, IntentInbox, IntentTarget?, @MainActor () -> Bool) async throws -> IntentCaptureReceipt
}

/// Connects the capture App Intents to the running app: the repository they write to,
/// and requests to open Quick Add.
///
/// The repository follows the account (issue #123): the app sets it from `init()`, before
/// any window exists (the system can launch the app in the background for
/// `AddTaskIntent`), and again whenever the account's repository changes (sign-in,
/// sign-out, another account). While signed out there is none, and the intents fail with "You're not
/// signed in" (WP-50) instead of storing a task where it would be lost. On fixture data it is the
/// fixture repository the windows show. The rules are ``FollowedRepository``'s (tested in
/// OpenTodoFeatures).
///
/// Privacy (issue #81): the account session's ``IntegrationPrivacy`` (``applyPrivacy(_:)``)
/// decides what intents may name and change. Entity pickers list nothing and replies name
/// no project or task unless the policy shows the account's lists; a shortcut that writes
/// (``requireWrites(in:)``) is refused while the account is locked or its state unknown.
/// ``IntegrationPrivacy/legacy`` (the default) keeps the 1.0 behavior.
///
/// An encrypted account's policy stays unknown, unlocked or not, so nothing of it is listed
/// or named for the system. An intent the user runs may still change it, on the open account's
/// own repository, while its session is unlocked and so is the device (``allowsWrites(in:)``).
///
/// An account that was reported as encrypted (``IntegrationPrivacy/Encryption/reported``) is named
/// and listed nowhere either. It is still an ordinary one, so Add Task stores for it as before.
/// Complete Task is refused there (``allowsCompletion(in:)``): its question would show titles, and
/// there is no session to unlock.
@Observable
@MainActor
final class QuickAddIntentBridge {
    static let shared = QuickAddIntentBridge()

    @ObservationIgnored private var target = FollowedRepository()
    /// How often an account closed: its repository was closed or replaced by another
    /// account's, or it closed while its data was still opening (``endsAccount(_:owner:)``).
    @ObservationIgnored private var closings = 0
    /// Increases with every request to open Quick Add; windows observe it.
    private(set) var openRequestCount = 0
    /// What was open when Quick Add was asked for; `nil` while no request waits for a window.
    @ObservationIgnored private var pendingOpenRequest: Moment?

    /// What was open when an intent started or asked for Quick Add (``isCurrent(_:)``).
    struct Moment {
        /// The open account's; `nil` while none was open.
        let owner: RouteOwner?
        let closings: Int
    }

    /// The repository capture intents write to; `nil` while signed out.
    var repository: (any Repository)? {
        target.repository
    }

    /// The repository with the owner whose data it holds (issue #60); `nil` while signed
    /// out. A task or project an intent hands to the system names that owner, and an intent
    /// acts on one only while its owner is this target's (``IntentRouting``).
    var intentTarget: IntentTarget? {
        target.target
    }

    /// Waits while the signed-in account's database is still being opened; set by the app on
    /// live data.
    @ObservationIgnored var waitForAccount: (@MainActor () async -> Void)?
    /// Whether an account is signed in whose data can't be reached right now
    /// (`AccountSession.isAccountDataPending`: its database is opening or failed to open, or
    /// the account list could not be read before the first unlock); set by the app on live
    /// data. An intent then says so instead of "not signed in" (``requiredTarget()``).
    @ObservationIgnored var isAccountDataPending: (@MainActor () -> Bool)?
    /// Protected data becoming unavailable is a reason to suppress names. It is not
    /// proof of an unlocked screen when available, especially just after locking.
    @ObservationIgnored var isDeviceLocked: @MainActor () -> Bool = QuickAddIntentBridge.isProtectedDataUnavailable
    /// Whether Dayline is in front, which only an unlocked iPhone or iPad shows
    /// (``mayNameProject(in:)``).
    @ObservationIgnored var isInFront: @MainActor () -> Bool = QuickAddIntentBridge.isAppActive
    /// Whether the Mac's screen is locked or shows another user's session. Asked for an
    /// encrypted account only.
    @ObservationIgnored var isScreenLocked: @MainActor () -> Bool = QuickAddIntentBridge.isMacScreenLocked
    /// Whether a target is the open account's own repository and its encrypted session is
    /// unlocked right now (issue #81); set by the app on live data. Without it, never.
    @ObservationIgnored var isSessionUnlocked: (@MainActor (IntentTarget) -> Bool)?
    /// Waits a moment while the encrypted session has not checked the account yet, as when the
    /// system launches the app for an intent; set by the app on live data.
    @ObservationIgnored var waitForSession: (@MainActor () async -> Void)?
    /// Whether an account was reported as encrypted, also one that is not open any more; set by the
    /// app on live data. Read through ``isReported(_:)``.
    @ObservationIgnored var isReportedAccount: (@MainActor (RouteOwner) -> Bool)?
    /// What an account is called while several are signed in (issue #60); set by the app on
    /// live data. Read through ``accountName(of:)``, which asks first whether it may be shown.
    @ObservationIgnored var accountNames: (@MainActor (RouteOwner) -> IntentAccountName?)?
    /// Where Add Task without a project may store its task while several accounts are signed in
    /// (issue #60); set by the app on live data. Without it, in the open account.
    @ObservationIgnored var capture: IntentCapture?

    /// What intents may show and change (issue #81); the 1.0 behavior until the account
    /// session connects a policy (`AppIntegrationPrivacy`). Read at every query and reply,
    /// so a change applies to the next one.
    @ObservationIgnored private(set) var privacy = IntegrationPrivacy.legacy

    /// The account session's privacy policy for App Intents (issue #81).
    func applyPrivacy(_ privacy: IntegrationPrivacy) {
        self.privacy = privacy
    }

    /// Whether intents may list or name what `target` holds: its tasks and projects in
    /// entity pickers, a title or project name in a reply (issue #81).
    func showsContent(of target: IntentTarget) -> Bool {
        target.isSame(as: intentTarget) && privacy.showsLists(for: target.owner)
    }

    /// Whether nothing of `target`'s account may be kept by the system, or said after the
    /// intent has run (issue #81): the policy does not show its lists.
    func withholdsContent(of target: IntentTarget) -> Bool {
        !privacy.showsLists(for: target.owner)
    }

    /// Whether `target`'s account is encrypted, or not known to be ordinary. Not one that was only
    /// reported as encrypted: it withholds its content too, and takes writes as before.
    func isEncrypted(_ target: IntentTarget) -> Bool {
        !privacy.ignoringReport.showsLists(for: target.owner)
    }

    /// Whether the account of `owner` was only reported as encrypted (issue #81): the open one by the
    /// policy, any other by the account list. A running intent asks this again right before it writes
    /// or answers, because the report can come at any time.
    func isReported(_ owner: RouteOwner) -> Bool {
        privacy.isReported(owner) || isReportedAccount?(owner) == true
    }

    /// Lets the intents use the encrypted account of `session` while it is unlocked
    /// (issue #81). The session is asked at each use, never remembered as unlocked. It also says
    /// which accounts were reported as encrypted.
    func followEncryption(of session: AccountSession) {
        isSessionUnlocked = { [weak session] target in session?.isUnlocked(for: target) == true }
        isReportedAccount = { [weak session] owner in session?.isReportedEncrypted(owner) == true }
        waitForSession = { [weak session] in await session?.waitUntilEncryptionVerified() }
    }

    /// Names the open account of `session` in Add Task while it is not the only one signed in
    /// (issue #60). The accounts and their names are read at each use, so a renamed, added or
    /// removed account counts at once.
    func nameAccounts(of session: AccountSession) {
        accountNames = { [weak session] owner in
            guard let session else { return nil }
            return IntentAccountName(of: owner, among: session.enrolledAccounts, in: .shared)
        }
    }

    /// Lets Add Task without a project follow Default for New Tasks in `views`, whichever account
    /// of `session` is open (issue #60). The setting and the accounts are read at each use, so a
    /// changed default, a removed account or one that became encrypted counts at once.
    func followCaptureDefault(of session: AccountSession, views: ServerViewStore) {
        capture = IntentCapture(
            options: { [weak session] target, preference in
                guard let session else { throw IntentCaptureUnavailable() }
                return try await session.intentDestinations(for: target, preference: preference)
            },
            preference: { [weak views] in
                guard let views else { return .unreadable }
                return IntentCaptureDefault(views)
            },
            store: { [weak session] draft, inbox, target, mayWrite in
                guard let session else { throw IntentCaptureUnavailable() }
                return try await session.store(draft, in: inbox, for: target, mayWrite: mayWrite)
            })
    }

    /// Whether a running intent may ask on screen which Inbox is meant, which names accounts and
    /// workspaces. Immediately after locking, protected data can still be available.
    var mayAskForInbox: Bool { isInFront() && !isDeviceLocked() && !isScreenLocked() }

    /// What an account that is not open is called in the answer to a task stored there, under the
    /// rules for the open account's name (``mayNameProject(in:)``). An encrypted one has no name.
    func closedAccountName(of owner: RouteOwner) -> String? {
        guard mayAskForInbox else { return nil }
        return accountNames?(owner)?.spoken
    }

    /// What the account of `target` is called, or `nil`: with a single account, and wherever
    /// its projects may not be named either (a locked device, an encrypted, locked or unknown
    /// account, one that is not open any more). Ask after the last read, not before it: the
    /// account can change or lock meanwhile.
    func accountName(of target: IntentTarget) -> IntentAccountName? {
        guard !isDeviceLocked(), showsContent(of: target) else { return nil }
        return accountNames?(target.owner)
    }

    /// Throws unless a shortcut may change `target`'s data now (issue #81): never while the
    /// account is locked or its state unknown, and never for a target that is no longer the
    /// open one. "Dayline can't open your tasks right now", as for data that can't be opened.
    func requireWrites(in target: IntentTarget) throws {
        guard allowsWrites(in: target) else { throw TaskIntentError.accountUnavailable }
    }

    /// ``requireWrites(in:)`` as an answer. An intent that reads before it writes asks again
    /// right before the write: the account can change or lock while it reads (issue #60).
    ///
    /// In an encrypted account (``isEncrypted(_:)``) the device has to be unlocked too, and an
    /// unknown policy counts as allowed only while the open account's own session says that it is
    /// unlocked. A policy that says locked, or names another account, always refuses.
    func allowsWrites(in target: IntentTarget) -> Bool {
        guard target.isSame(as: intentTarget) else { return false }
        guard isEncrypted(target) else { return privacy.allowsWrites(for: target.owner) }
        guard !isDeviceLocked(), !isScreenLocked() else { return false }
        return privacy.allowsWrites(for: target.owner)
            || (privacy == .unknown && isSessionUnlocked?(target) == true)
    }

    /// Whether Complete Task may write in `target` now: as ``allowsWrites(in:)``, but not in an
    /// account that was reported as encrypted. That one takes every other write as before.
    func allowsCompletion(in target: IntentTarget) -> Bool {
        allowsWrites(in: target) && !isReported(target.owner)
    }

    /// ``requireWrites(in:)`` for the start of an intent: the system can launch the app for it,
    /// and an encrypted session is only known to be unlocked after its first exchange. Waits
    /// for that, briefly.
    func requireVerifiedWrites(in target: IntentTarget) async throws {
        if withholdsContent(of: target), !allowsWrites(in: target), !isDeviceLocked(), !isScreenLocked() {
            await waitForSession?()
        }
        try requireWrites(in: target)
    }

    /// Throws unless a running intent may show titles of `target`'s encrypted account in a
    /// question on screen: only while it may write there and the session itself is unlocked.
    func requireQuestions(in target: IntentTarget) throws {
        guard allowsCompletion(in: target), isSessionUnlocked?(target) == true else {
            throw TaskIntentError.accountUnavailable
        }
    }

    /// An additional privacy check for entity pickers, independent of intent authentication.
    static func isProtectedDataUnavailable() -> Bool {
        #if os(iOS)
        return !UIApplication.shared.isProtectedDataAvailable
        #else
        return false
        #endif
    }

    /// The Mac has no protected data that says so; the window server knows. Without a session
    /// (nobody is logged in at the screen) it counts as locked. "CGSSessionScreenIsLocked" is
    /// not in the SDK's headers: macOS sets it while the screen is locked and leaves it out
    /// otherwise.
    static func isMacScreenLocked() -> Bool {
        #if os(macOS)
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return true }
        return session["CGSSessionScreenIsLocked"] as? Bool == true
            || session["kCGSSessionOnConsoleKey"] as? Bool != true
        #else
        return false
        #endif
    }

    /// ``intentTarget`` once it is known whether there is one: the system starts the app for
    /// an intent, which then runs while the account's database is still opening. That is not
    /// "signed out".
    ///
    /// An intent never moves on to another account while it waits (issue #60): `nil` when the
    /// account open at its start is not the open one any more, or when one closed meanwhile,
    /// also one whose data was still opening. An account whose database was still opening at
    /// the start is used.
    func readyTarget() async -> IntentTarget? {
        let start = moment
        await waitForAccount?()
        guard let target = intentTarget, isCurrent(start) else { return nil }
        return target
    }

    var moment: Moment { Moment(owner: intentTarget?.owner, closings: closings) }

    /// Whether no account was open at `moment` and none is or was since (issue #60). Add Task may
    /// then still store its task in an account that is signed in but not open. An intent that
    /// started in an account never goes on without it.
    func hasNoOpenAccount(since moment: Moment) -> Bool {
        moment.owner == nil && intentTarget == nil && moment.closings == closings
    }

    /// Whether what was asked at `moment` is still meant for what is open now (issue #60):
    /// the same account, or, when none was open yet, the first one to open since.
    private func isCurrent(_ moment: Moment) -> Bool {
        guard let owner = moment.owner else { return moment.closings == closings }
        return intentTarget?.owner == owner
    }

    /// Queries may suspend while the database opens or the local copy is read. Do not
    /// return names from a previous repository or after protected data became unavailable.
    func visibleEntities<Entity: Sendable>(
        _ load: @MainActor (IntentTarget) async -> [Entity]
    ) async -> [Entity] {
        guard !isDeviceLocked(), let target = await readyTarget(), !isDeviceLocked(), showsContent(of: target)
        else { return [] }
        let items = await load(target)
        // The policy may have changed while the local copy was read (issue #81).
        guard !isDeviceLocked(), target.isSame(as: intentTarget), showsContent(of: target) else { return [] }
        return items
    }

    /// Background Siri can run during the interval between locking and data protection.
    /// Keep spoken replies neutral on iOS unless Dayline itself is in the foreground.
    func mayNameProject(in target: IntentTarget) -> Bool {
        !isDeviceLocked() && showsContent(of: target) && isInFront()
    }

    /// Always on the Mac, where an answer does not depend on the app in front.
    static func isAppActive() -> Bool {
        #if os(iOS)
        return UIApplication.shared.applicationState == .active
        #else
        return true
        #endif
    }

    /// Makes `repository` the one intents use, replacing the previous one: the account's
    /// repository, or `nil` while signed out. `owner` is whose data it holds. Called by the
    /// app.
    func follow(_ repository: (any Repository)?, owner: RouteOwner = .fixtures) {
        if endsAccount(repository, owner: owner) { closings += 1 }
        target.follow(repository, owner: owner)
        onRepositoryChange?()
    }

    /// Whether following `repository` closes the account the intents used or waited for.
    private func endsAccount(_ repository: (any Repository)?, owner: RouteOwner) -> Bool {
        if let open = target.target { return repository == nil || open.owner != owner }
        // None was open. While the signed-in account's data is still opening the app says so
        // more than once, and nothing closed. Told of none with nothing pending, the account
        // that was opening closed (another server was chosen, or it signed out): the next one
        // to open is not the one a waiting intent was started for.
        return repository == nil && isAccountDataPending?() == false
    }

    /// Called every time the app sets the repository (sign-in, sign-out, account switch),
    /// before ``follow(_:owner:)`` returns, so a holder of a model built on the old one ends
    /// it at once (the Mac's Quick Entry panel, `QuickEntryController`).
    @ObservationIgnored var onRepositoryChange: (@MainActor () -> Void)?

    /// A window's repository (`quickAddSheet(_:)`). Used only while the app has not set one
    /// with ``follow(_:)``, which is the case in previews.
    func register(_ repository: any Repository) {
        target.registerWindow(repository)
    }

    /// Asks a window to open Quick Add (`OpenQuickAddIntent`). On the Mac, the Quick
    /// Entry panel opens over the app in front instead, and no window is brought
    /// forward (WP-43, `QuickEntryController`).
    func requestQuickAdd() {
        #if os(macOS)
        QuickEntryController.shared.show(from: .shortcut)
        #else
        pendingOpenRequest = moment
        openRequestCount += 1
        #endif
    }

    /// Takes the pending open request, if any. Only one window gets it. One made while
    /// another account was open is dropped: Quick Add never opens by itself on the next
    /// account (issue #60).
    func consumeOpenRequest() -> Bool {
        defer { pendingOpenRequest = nil }
        return pendingOpenRequest.map(isCurrent) ?? false
    }
}
