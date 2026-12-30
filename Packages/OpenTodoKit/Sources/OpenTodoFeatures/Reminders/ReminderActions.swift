import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// A button of a reminder notification (issue #27; docs/architecture.md › Reminders).
public enum ReminderNotificationAction: String, CaseIterable, Hashable, Sendable {
    /// Completes the task in the background, as its checkmark in a list does: with its
    /// open subtasks unless the account keeps them (``SubtreeCompletion``).
    case complete = "opentodo.action.complete"
    /// Opens the app on the task, the same as tapping the notification.
    case open = "opentodo.action.open"
    /// Shows the notification again in ten minutes (issue #336, ``ReminderSnoozeChoice``).
    case snoozeTenMinutes = "opentodo.action.snooze-10-minutes"
    /// Shows the notification again in an hour.
    case snoozeOneHour = "opentodo.action.snooze-1-hour"
    /// Shows the notification again tomorrow at 09:00.
    case snoozeTomorrowMorning = "opentodo.action.snooze-tomorrow-morning"
    /// Opens the app and asks before it makes the task due tomorrow (issue #44,
    /// ``ReminderMovePolicy``). It changes the task, unlike ``snoozeTomorrowMorning``.
    case moveToTomorrow = "opentodo.action.move-to-tomorrow"

    /// Whether the button brings the app to the front. Complete and the snoozes run in the
    /// background.
    public var opensApp: Bool { self == .open || self == .moveToTomorrow }

    /// Whether the device has to be unlocked first. Complete changes the user's data, and
    /// the lock screen is discreet by default (docs/architecture.md › Notifications), so a
    /// locked device asks for Face ID or the passcode. Open unlocks anyway. A snooze changes
    /// nothing but the notification on this device (issue #336), so it works on the lock
    /// screen.
    public var requiresUnlock: Bool { snooze == nil }

    /// The snooze this button asks for, or `nil` for the other buttons.
    public var snooze: ReminderSnoozeChoice? {
        switch self {
        case .complete, .open, .moveToTomorrow: nil
        case .snoozeTenMinutes: .tenMinutes
        case .snoozeOneHour: .oneHour
        case .snoozeTomorrowMorning: .tomorrowMorning
        }
    }
}

/// The set of buttons a reminder notification has. The app registers every category once,
/// at launch, before any notification can arrive.
public enum ReminderNotificationCategory: String, CaseIterable, Hashable, Sendable {
    /// Complete, the snoozes and Open.
    case reminder = "opentodo.category.reminder"
    /// Complete, the snoozes, Move to Tomorrow (issue #44) and Open.
    case reminderWithMove = "opentodo.category.reminder.with-move"
    /// The snoozes and Open: this client does not complete the task from the notification
    /// (``ReminderSelection/canComplete(_:from:at:)``), so no button offers it. Until issue
    /// #336 such a reminder had ``openOnly``; one scheduled then keeps it until it fires.
    case reminderWithoutComplete = "opentodo.category.reminder.without-complete"
    /// Only Open: a follow-up (``ReminderFollowUpRequest``, issue #239), which offers no
    /// write and nothing to snooze.
    case openOnly = "opentodo.category.reminder.open-only"

    /// The category for a task that can (or cannot) be completed and moved here. A task that
    /// can be moved does not repeat, so it can be completed too.
    public init(canComplete: Bool, canMoveToTomorrow: Bool = false) {
        guard canComplete else {
            self = .reminderWithoutComplete
            return
        }
        self = canMoveToTomorrow ? .reminderWithMove : .reminder
    }

    /// Keep Complete and Snooze 1 Hour first. Put the confirmed reschedule third
    /// so it is reachable even when only some of the expanded buttons fit (issue #44).
    public var actions: [ReminderNotificationAction] {
        let snoozes: [ReminderNotificationAction] = [.snoozeOneHour, .snoozeTenMinutes, .snoozeTomorrowMorning]
        return switch self {
        case .reminder: [.complete] + snoozes + [.open]
        case .reminderWithMove:
            [.complete, .snoozeOneHour, .moveToTomorrow, .snoozeTenMinutes, .snoozeTomorrowMorning, .open]
        case .reminderWithoutComplete: snoozes + [.open]
        case .openOnly: [.open]
        }
    }
}

/// A notification category the app registers: one of the time reminders'
/// (``ReminderNotificationCategory``), or one of the location reminders' (iPhone only,
/// WP-46): with Done and Dismiss (``LocationNotificationRequest/Action``), or with Open and
/// Dismiss when Done could do nothing (``LocationNotificationRequest/offersDone``, issue #243).
public enum AppNotificationCategory: Hashable, Sendable {
    case reminder(ReminderNotificationCategory)
    /// Done and Dismiss.
    case location
    /// Open and Dismiss, no Done: a location notification whose Done could not complete the
    /// task (a repeating task without a date). Dismiss is the same button as ``location``'s.
    case locationWithoutDone

    public var identifier: String {
        switch self {
        case .reminder(let category): category.rawValue
        case .location: LocationNotificationRequest.categoryIdentifier
        case .locationWithoutDone: LocationNotificationRequest.categoryWithoutDoneIdentifier
        }
    }

    /// The identifiers of the buttons, in the order the system shows them. A location
    /// category's Dismiss is ``LocationNotificationRequest/Action/dismiss`` in both, so the
    /// app performs it the same way; its Open is the time reminders' Open
    /// (``LocationNotificationRequest/opensTask(actionIdentifier:isDefaultAction:)``).
    public var actionIdentifiers: [String] {
        switch self {
        case .reminder(let category): category.actions.map(\.rawValue)
        case .location:
            [LocationNotificationRequest.Action.done.rawValue, LocationNotificationRequest.Action.dismiss.rawValue]
        case .locationWithoutDone:
            [ReminderNotificationAction.open.rawValue, LocationNotificationRequest.Action.dismiss.rawValue]
        }
    }

    /// Every category the app registers, in one call at launch: `setNotificationCategories`
    /// replaces the whole set, so registering one kind on its own would take the other's
    /// buttons away. The time reminders' on every platform; with `locationReminders` (the
    /// iPhone) both of the location reminders' too.
    public static func all(locationReminders: Bool) -> [AppNotificationCategory] {
        let reminders = ReminderNotificationCategory.allCases.map(AppNotificationCategory.reminder)
        return locationReminders ? reminders + [.location, .locationWithoutDone] : reminders
    }
}

/// What the user did with one of this client's reminder notifications, as the app reads it
/// from the system's response.
public struct ReminderNotificationResponse: Hashable, Sendable {
    /// The notification's identifier.
    public var identifier: String
    /// The button; a tap on the notification itself is ``ReminderNotificationAction/open``.
    public var action: ReminderNotificationAction
    /// What the notification carries (``ReminderNotificationRequest/init(userInfo:)``);
    /// `nil` when its user info is not this client's.
    public var request: ReminderNotificationRequest?

    public init(identifier: String, action: ReminderNotificationAction, request: ReminderNotificationRequest?) {
        self.identifier = identifier
        self.action = action
        self.request = request
    }
}

/// What handling a response did.
public enum ReminderResponseOutcome: Hashable, Sendable {
    /// The task is waiting to be shown in the first window (``ReminderTaskRouter``).
    case opened(TaskID)
    /// A window asks whether to move the task to tomorrow (issue #44); nothing was written.
    case reviewingMove(TaskID)
    /// The notification shows again at `until` on this device (issue #336); nothing was
    /// written. If the account closed meanwhile, the snooze waits for it (``HeldSnoozes``), or
    /// is dropped with a sign-out.
    case snoozed(TaskID, until: Date)
    /// The task was completed (with its open subtasks, unless the account keeps them).
    case completed(TaskID)
    /// The task was completed already (elsewhere, or by an earlier tap); nothing written.
    case alreadyCompleted(TaskID)
    /// Nothing happened.
    case ignored(Ignored)

    public enum Ignored: Hashable, Sendable {
        /// Not one of this client's reminder notifications, or its content is unreadable.
        case notReminder
        /// No account is open.
        case signedOut
        /// The app did not say in time which account is open: the account's database could
        /// not be opened, or the account list could not be read before the first unlock
        /// after a restart (finding B-4). Nothing was touched.
        case accountUnavailable
        /// The notification's account is encrypted and not unlocked since the app started (issue
        /// #81): nothing of it was read or written. Open shows the task after the unlock, and
        /// Complete leaves a follow-up (``ReminderFollowUpRequest/Reason/accountLocked``).
        case accountLocked
        /// The notification belongs to another account than the open one, or names none
        /// (a build before issue #27): nothing of the open account is touched.
        case otherAccount
        /// The task is not in the local copy, or deleted.
        case taskGone
        /// Completing the task is a write this client refuses (``CommandError/unsupported(_:_:)``).
        case cannotComplete
        /// A repeating task whose occurrence of the notification is gone: completed,
        /// skipped or moved elsewhere, so the reminder no longer fires at the notification's
        /// time (issue #221), or the server's series stands on a later date already
        /// (`not_an_occurrence`). Completing now would complete another occurrence.
        case occurrenceMoved
        /// A repeating task whose occurrence needs the server, which could not be reached
        /// (issue #221: the client never plans the next date itself). Nothing was written.
        case needsConnection
        /// The completion could not be stored.
        case notStored
        /// Move to Tomorrow no longer fits (issue #44): the reminder was moved, or the task
        /// repeats now, is due after today or is in a project the user may only view. The
        /// task is opened instead.
        case cannotMove
        /// The reminder was deleted, dismissed or moved since its notification was shown, so
        /// there is nothing left to snooze: a moved one reminds at its new time by itself.
        case reminderChanged
    }
}

/// The task a tapped reminder notification asks to show, until a window takes it. Kept
/// across a cold start: the response arrives right after launch, before any window.
@Observable
@MainActor
public final class ReminderTaskRouter {
    public private(set) var pending: TaskRef?
    public var pendingTaskID: TaskID? { pending?.value }
    /// The move to tomorrow a window should ask about (issue #44).
    public private(set) var pendingMove: ReminderMoveReview?
    /// The moves not answered yet, in a window or pending. One that is gone from here (the
    /// account closed, or it was answered in another window) must not be asked any more.
    public private(set) var openMoves: Set<ReminderMoveReview> = []

    public init() {}

    public func open(_ task: TaskRef) {
        pending = task
    }

    /// The front window may have changed since the notification was accepted.
    /// Consume a mismatch too, so it cannot reopen after a later account switch.
    public func take(for owner: RouteOwner) -> TaskID? {
        defer { pending = nil }
        guard let pending, pending.owner == owner else { return nil }
        return pending.value
    }

    /// Asks for `review` in the window in front. It replaces one no window has taken yet.
    func ask(_ review: ReminderMoveReview) {
        if let pendingMove { openMoves.remove(pendingMove) }
        openMoves.insert(review)
        pendingMove = review
    }

    /// The question for a window of `owner`, once. Like ``take(for:)``, a mismatch is dropped.
    public func takeMove(for owner: RouteOwner) -> ReminderMoveReview? {
        guard let review = pendingMove else { return nil }
        pendingMove = nil
        guard review.task.owner == owner else {
            openMoves.remove(review)
            return nil
        }
        return review
    }

    /// The user declined: nothing is written.
    public func cancelMove(_ review: ReminderMoveReview) {
        openMoves.remove(review)
        if pendingMove == review { pendingMove = nil }
    }

    /// The user confirmed `review`: `true` once. Every other question about the same task is
    /// answered with it.
    func confirm(_ review: ReminderMoveReview) -> Bool {
        guard openMoves.contains(review) else { return false }
        openMoves = openMoves.filter { $0.task != review.task }
        if pendingMove?.task == review.task { pendingMove = nil }
        return true
    }

    public func clear() {
        pending = nil
        pendingMove = nil
        openMoves = []
    }
}

/// Acts on a tap or a button of a reminder notification (issue #27).
///
/// - **Account:** each notification names the account that scheduled it. A response is
///   acted on only while that account is open; a notification of another account, or of
///   none (a build before issue #27), changes nothing and opens no task. Nor does one whose
///   identifier is damaged or contradicts its user info (issue #60). One of Dayline 1.0, whose
///   identifier names no account, is acted on by its user info. While signed out nothing is
///   acted on.
/// - **Open** (the button, or a tap on the notification): ``router`` holds the task until a
///   window shows it.
/// - **Complete:** the task as stored now is completed through the Repository's
///   `Command`s, exactly as its checkmark in a list (``SubtreeCompletion``: its open
///   subtasks too, unless the account keeps them), so the change goes into the outbox,
///   syncs, and has its inverse. A task that is completed already, deleted or gone writes
///   nothing. Afterwards the task's other delivered reminders are removed, the pending
///   notifications are rescheduled (the completed task's are dropped) and a sync run is
///   asked for, so the completion leaves the device while the system still lets the app
///   run.
/// - **Snooze** (issue #336): the notification is scheduled again on this device
///   (``SnoozedReminderRequest``) in ten minutes, in an hour or tomorrow at 09:00, counted from
///   the button, while its task is open and its reminder still fires at the notification's
///   time; nothing is written. When the account closes before its data has answered, the
///   coordinator keeps the snooze for the account's return
///   (``ReminderCoordinator/hold(_:)``). It shows the task's title and project only while
///   Show task titles is on now, whatever the notification showed (finding D-2), and is Time
///   Sensitive only while that setting is on (issue #44). With 64
///   notifications pending, the reminder that fires last makes room for it, since the
///   system would drop whichever fires last, possibly the snooze; the schedule is then
///   planned again with the snooze counted (finding D-7). Opening the task (``taskOpened(_:)``, Open or a tap)
///   and completing it remove a pending snoozed notification. Both take their turn after what
///   the coordinator is doing (``ReminderCoordinator/serialized(_:)``): a launch and an account
///   switch take every pending notification away for a moment, a new snooze with them.
/// - **Move to Tomorrow** (issue #44): opens the app, where a window asks first
///   (``ReminderMoveReview``). Only ``confirmMove(_:in:perform:)`` writes, after it has read
///   the task again, through the window's undo coordinator.
/// - **Repeating task:** its current occurrence is completed through the server
///   (``Repository/actOnOccurrence(_:)``, routed from the `complete` command), and only
///   while the notification's reminder still fires at the notification's time; otherwise
///   the occurrence it was about is gone and nothing is written.
/// - **Follow-up (issue #239):** when Complete wrote nothing because the occurrence needs a
///   connection or has moved on, a short notification says so (``ReminderFollowUpRequest``,
///   through ``followUps``); tapping it opens the task (``openFollowUp(identifier:target:)``).
///   Another account, or none, removes the delivered follow-ups.
/// - **Cold start:** a response that arrives before the app has said which account is open
///   (``follow(_:account:sync:)``) waits for it, at most ``accountWait`` (finding B-4): the
///   app says nothing while the account's database cannot be opened, or before the first
///   unlock after a restart, when the account list cannot be read. The button then does
///   nothing (``ReminderResponseOutcome/Ignored/accountUnavailable``) instead of waiting
///   until the system ends the app.
/// - **Another connected account** (issue #60): its data can't be used while the account list
///   can't be read or while an account opens, closes or signs out. A response waits for that
///   too, then for the switch or for its own account's database. All of this shares one
///   ``accountWait``. After every change it is checked again whether the notification's account
///   is still connected and which one is open. A response whose time is up never acts later, and
///   one of an account that is not connected any more doesn't wait.
/// - **Encrypted account** (issue #81): while ``followLocked(_:isDecided:)`` names it, nothing
///   of it is read or written. Open remembers the task until the unlock. A snooze only moves
///   the notification, which the first plan after the unlock checks. Complete says in a
///   follow-up that the account has to be unlocked. Once it is unlocked, Complete writes only
///   what needs no question in a window (``ProtectedReminders``).
@MainActor
public final class ReminderResponseHandler {
    /// Only the app's delegate has this. A standalone handler still accepts one owner only.
    public weak var connectedSession: AccountSession?
    private var backgroundOwner: AccountID?
    private var ownerStillConnected: Bool {
        guard let backgroundOwner else { return true }
        return connectedSession?.connectedReminderAccounts.contains(backgroundOwner) == true
    }
    /// The time of a background button's handler, shared with the one that made it. Until the
    /// button acts, that one decides what happens when its account can't be used.
    private var ownerWait: ResponseWait?
    /// How long a response waits in all until its account can be used (finding B-4).
    /// The system gives a background button about 30 seconds; the rest is for the
    /// completion, its sync run and a follow-up.
    public static let accountWait: Duration = .seconds(10)

    public let router: ReminderTaskRouter
    /// The open account; `nil` while signed out.
    public private(set) var account: AccountID?

    private var repository: (any Repository)?
    private var sync: (@MainActor () async -> Void)?
    private var hasFollowed = false
    /// The open encrypted account that is not unlocked (``followLocked(_:isDecided:)``).
    private var lockedAccount: AccountID?
    /// Why ``lockedAccount`` can't be used, for the follow-up.
    private var lockedReason = ReminderFollowUpRequest.Reason.accountLocked
    /// Stores what one button changes. An account that is not open closes for a switch only after
    /// that (``AccountSession``).
    var storing: @MainActor (@MainActor () async -> Void) async -> Void = { await $0() }
    /// The app has said which account is open, and whether it is unlocked.
    private var isAccountKnown = false
    /// The task to show once ``lockedAccount`` is unlocked: the last one asked for.
    private var opensAfterUnlock: TaskRef?
    /// Counts the changes of ``account``: an account closed and opened again is another
    /// opening, with another repository.
    private var opening = 0
    private var waitingForAccount: [UUID: @MainActor @Sendable () -> Void] = [:]
    /// The snoozes whose task is being read, in the order of their buttons.
    private var snoozeLookups: [(id: UUID, answer: CheckedContinuation<SnoozeLookup, Never>)] = []
    private let center: any ReminderNotificationCenter
    private let serialized: @MainActor (@escaping ReminderCoordinator.Work) async -> Void
    private let reschedule: @MainActor () async -> Void
    private let followUps: (any ReminderFollowUpPoster)?
    private let showsTitles: @MainActor () -> Bool
    private let protectsContent: @MainActor () -> Bool
    private let now: @Sendable () -> Date
    private let calendars: CalendarProvider
    private let sleep: @Sendable (Duration) async throws -> Void
    private var calendar: Calendar { calendars.current }
    private var followUpRemoval: Task<Void, Never>?

    /// - Parameters:
    ///   - center: Where the delivered notifications of a completed task are removed.
    ///   - serialized: Runs a change of the snoozed notifications in turn with the coordinator's
    ///     own (``ReminderCoordinator/serialized(_:)``); by default at once, without one.
    ///   - reschedule: Makes the pending notifications match the local copy
    ///     (``ReminderCoordinator/rescheduleNow()``).
    ///   - followUps: Shows a follow-up when Complete wrote nothing (issue #239); `nil`
    ///     shows none.
    ///   - showsTitles: Whether follow-ups may show the task's title (Show task titles).
    ///   - protectsContent: Whether the open account is encrypted (issue #81): nothing of its
    ///     tasks goes into a notification, and Complete asks nothing.
    ///   - now: The completion time, and the time a snooze counts from.
    ///   - calendar: Pins one calendar (tests); `nil` follows `calendars`.
    ///   - calendars: The calendar of Tomorrow Morning (issue #336), read when a button is
    ///     used: 09:00 where the device is then.
    ///   - sleep: Waits out ``accountWait`` (tests end it at once).
    public init(
        router: ReminderTaskRouter = ReminderTaskRouter(),
        center: any ReminderNotificationCenter,
        serialized: @escaping @MainActor (@escaping ReminderCoordinator.Work) async -> Void = { await $0(nil) },
        reschedule: @escaping @MainActor () async -> Void = {},
        followUps: (any ReminderFollowUpPoster)? = nil,
        showsTitles: @escaping @MainActor () -> Bool = { false },
        protectsContent: @escaping @MainActor () -> Bool = { false },
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.router = router
        self.center = center
        self.serialized = serialized
        self.reschedule = reschedule
        self.followUps = followUps
        self.showsTitles = showsTitles
        self.protectsContent = protectsContent
        self.now = now
        self.calendars = calendar.map { .fixed($0) } ?? calendars
        self.sleep = sleep
    }

    /// The open account and its repository (`nil` while signed out or on fixture data),
    /// and how to start a sync run of it. Another account, or none, forgets a task that
    /// was waiting to be shown and removes the delivered follow-ups (they name the previous
    /// account's tasks); the first call at launch removes none, so a follow-up posted by a
    /// background launch stays.
    public func follow(
        _ repository: (any Repository)?, account: AccountID?, sync: (@MainActor () async -> Void)? = nil
    ) {
        let account = repository == nil ? nil : account
        if account != self.account {
            opening += 1
            // Their data is closed next, and may then never answer.
            let lookups = snoozeLookups
            snoozeLookups = []
            for lookup in lookups { lookup.answer.resume(returning: .closed) }
            router.clear()
        }
        // An unlock keeps what was posted for the account while it was locked.
        if hasFollowed || lockedAccount != nil, account != self.account ?? lockedAccount { removeFollowUps() }
        self.account = account
        self.repository = account == nil ? nil : repository
        self.sync = account == nil ? nil : sync
        lockedAccount = nil
        hasFollowed = true
        if let task = opensAfterUnlock, let account, task.owner == .account(account) { router.open(task) }
        opensAfterUnlock = nil
        accountBecameKnown()
    }

    /// The open account is encrypted and not unlocked (issue #81): its notifications stay, but
    /// nothing of it may be read or written until ``follow(_:account:sync:)`` names it. Another
    /// account that was open before is closed.
    /// - Parameter isDecided: `false` while the server has not said yet whether it is unlocked;
    ///   a response then waits for the answer, at most ``accountWait``.
    public func followLocked(_ account: AccountID, isDecided: Bool) {
        if self.account != nil || lockedAccount.map({ $0 != account }) ?? false { follow(nil, account: nil) }
        lockedAccount = account
        isAccountKnown = false
        if isDecided { accountBecameKnown() }
    }

    private func accountBecameKnown() {
        isAccountKnown = true
        let waiting = waitingForAccount.values
        waitingForAccount = [:]
        for resume in waiting { resume() }
    }

    private func removeFollowUps() {
        guard backgroundOwner == nil, let followUps else { return }
        let connected = connectedSession?.connectedReminderAccounts ?? []
        let previous = followUpRemoval
        followUpRemoval = Task {
            await previous?.value
            await followUps.removeFollowUps(except: connected)
        }
    }

    /// Acts on `response`, of a reminder notification or of a snoozed one
    /// (``SnoozedReminderRequest``, issue #336); returns what it did.
    @discardableResult
    public func handle(_ response: ReminderNotificationResponse) async -> ReminderResponseOutcome {
        guard var request = response.request, request.isIdentified(by: response.identifier) else {
            return .ignored(.notReminder)
        }
        // As of the button. A wait for the account or a slow read must not move the snooze: past
        // midnight, Tomorrow Morning would be a day late.
        let tappedAt = now()
        let tappedCalendar = calendar
        let snoozedUntil = response.action.snooze?.fireDate(after: tappedAt, calendar: tappedCalendar)
        let wait = ownerWait ?? ResponseWait(sleep: sleep)
        defer { wait.finish() }
        if backgroundOwner != nil {
            // The time ran out while its account was opened: whoever waited has answered already.
            guard wait.finish() else { return .ignored(.accountUnavailable) }
        } else if let session = connectedSession, let owner = request.accountID {
            if response.action.opensApp {
                if let refusal = await open(owner, in: session, within: wait) { return .ignored(refusal) }
            } else {
                // Background buttons never change the window's account. A separate handler
                // keeps its lookups, generation and callbacks tied to the original owner.
                let outcome = await handleInactive(response, of: owner, in: session, within: wait) { ownerWait in
                    let handler = ReminderResponseHandler(
                        center: center, serialized: serialized, reschedule: reschedule,
                        followUps: followUps, showsTitles: showsTitles, now: { tappedAt },
                        calendar: tappedCalendar, sleep: sleep)
                    handler.connectedSession = session
                    handler.backgroundOwner = owner
                    handler.ownerWait = ownerWait
                    return handler
                }
                if let outcome { return outcome }
            }
        }
        let isKnown = await accountIsKnown(within: wait)
        wait.finish()
        if let lockedAccount {
            guard request.accountID == lockedAccount else { return .ignored(.otherAccount) }
            return await handleLocked(response.action, of: request, account: lockedAccount, snoozedUntil: snoozedUntil)
        }
        guard isKnown else { return .ignored(.accountUnavailable) }
        guard let account, let repository else { return .ignored(.signedOut) }
        guard request.accountID == account else { return .ignored(.otherAccount) }
        // Nothing an older notification still carries goes into a new one.
        if protectsContent() { request = request.withoutContent() }
        switch response.action {
        case .open:
            let ref = TaskRef(request.taskID, owner: .account(account))
            router.open(ref)
            await taskOpened(ref)
            return .opened(request.taskID)
        case .complete:
            let (outcome, task) = await complete(request, of: account, in: repository)
            await postFollowUp(
                ReminderFollowUpRequest(after: outcome, task: task, showsTitles: showsTitles(), account: account),
                for: account)
            return outcome
        case .snoozeTenMinutes, .snoozeOneHour, .snoozeTomorrowMorning:
            guard let snoozedUntil else { return .ignored(.notReminder) }
            return await snooze(request, until: snoozedUntil, by: response.action.snooze, in: repository)
        case .moveToTomorrow:
            return await askToMove(request, of: account, in: repository)
        }
    }

    /// A background button of `account`, which is connected but not open and can't be used now
    /// (issue #60): it needs a new sign-in, it never said whether it is encrypted, its database
    /// can't be opened, or all that was not ready within ``accountWait``. Nothing of it is read or
    /// written, but the system has taken the notification away: a snooze still comes back, without
    /// a title, and is checked by the next plan that can read the account. Complete says that
    /// nothing was completed.
    func handleUnavailable(
        _ response: ReminderNotificationResponse, of account: AccountID
    ) async -> ReminderResponseOutcome {
        // Whoever made this handler looks first whether it helps to wait (``ownerWait``).
        guard ownerWait == nil else { return .ignored(.accountUnavailable) }
        lockedReason = .accountUnavailable
        followLocked(account, isDecided: true)
        return await handle(response)
    }

    /// A button of `account` while it is not unlocked: nothing of it is read or written.
    private func handleLocked(
        _ action: ReminderNotificationAction, of request: ReminderNotificationRequest, account: AccountID,
        snoozedUntil: Date?
    ) async -> ReminderResponseOutcome {
        switch action {
        case .open, .moveToTomorrow:
            // The move fits only a task that can be read, so it opens the task instead.
            opensAfterUnlock = TaskRef(request.taskID, owner: .account(account))
        case .complete:
            await postFollowUp(
                ReminderFollowUpRequest(
                    reason: lockedReason, taskID: request.taskID, title: nil, accountID: account),
                for: account)
        case .snoozeTenMinutes, .snoozeOneHour, .snoozeTomorrowMorning:
            guard let snoozedUntil else { return .ignored(.notReminder) }
            // Whether the reminder is still right is checked after the unlock (``SnoozeCheck``).
            let snooze = SnoozedReminderRequest(
                reminder: request.withoutContent(), fireAt: snoozedUntil, choice: action.snooze)
            await serialized { [self] coordinator in
                guard ownerStillConnected, (self.account ?? lockedAccount) == account,
                    coordinator?.settings.preferences.isEnabled ?? true
                else { return }
                await makeRoom(for: snooze)
                guard ownerStillConnected else { return }
                let allowed = coordinator?.settings.preferences.allowsTimeSensitive == true
                await center.addSnooze(allowed ? snooze : snooze.withoutTimeSensitive())
            }
            // Unlocked meanwhile: its plan may have been made without the snooze.
            await reschedule()
            return .snoozed(request.taskID, until: snoozedUntil)
        }
        return .ignored(lockedReason == .accountLocked ? .accountLocked : .accountUnavailable)
    }

    /// The user confirmed `review` in a window of `owner` (issue #44). The task is read again,
    /// and `perform` writes the move only while the same account is open and the task, its
    /// reminder and the account's tomorrow are what the user was asked about. Each question is
    /// acted on once. Afterwards the task's delivered reminders and pending snoozes are
    /// removed, since its reminder now fires tomorrow.
    /// - Parameter perform: Stores the command with an Undo (``UndoCoordinator``) and returns
    ///   whether it was stored.
    public func confirmMove(
        _ review: ReminderMoveReview, in owner: RouteOwner, perform: @MainActor (Command) async -> Bool
    ) async -> ReminderMoveOutcome {
        guard router.confirm(review) else { return .alreadyAnswered }
        guard let account, let repository, review.task.owner == .account(account), owner == review.task.owner
        else { return .changed }
        let current = opening
        guard let move = await plannedMove(for: review.request, in: repository), current == opening,
            review.matches(move.task, movedDue: move.due)
        else { return .changed }
        guard await perform(move.command) else { return .notStored }
        await taskOpened(review.task)
        guard current == opening else { return .moved }
        await center.removeDelivered(of: review.task)
        guard current == opening else { return .moved }
        await reschedule()
        return .moved
    }

    /// The task was opened (its detail, or a notification's tap or Open): its pending
    /// snoozed notifications are removed (issue #336), so it does not remind again of a task
    /// the user is looking at.
    public func taskOpened(_ task: TaskRef) async {
        guard let account, task.owner == .account(account) else { return }
        // In turn: a launch that opens the task is still bringing its snoozes back.
        await serialized { [center] _ in
            let identifiers = await center.pendingSnoozes().filter { $0.reminder.taskRef == task }.map(\.identifier)
            guard !identifiers.isEmpty else { return }
            await center.removePending(identifiers)
        }
    }

    /// Whether `session` can't say yet how a response of `owner` is to be handled: the account
    /// list can't be read, or an account opens, closes or signs out.
    /// - Parameter opens: `owner` is to be opened, which has to wait for any other change. In the
    ///   background only an ordinary account has something to wait for: another one can't be used
    ///   while it is not open.
    private static func isUndecided(_ owner: AccountID, in session: AccountSession, opens: Bool) -> Bool {
        if session.isWaitingForAccountStore { return true }
        guard session.connectedReminderAccounts.contains(owner) else { return false }
        if owner == session.account?.id { return session.isOpeningDatabase || session.isChangingServer }
        guard session.isOpeningDatabase || session.isChangingServer || session.isInTransition else { return false }
        return opens
            || session.enrolledAccounts.contains {
                $0.id == owner && $0.status == .active && $0.account.encryptionEnabled == false
            }
    }

    /// Waits while ``isUndecided(_:in:opens:)``; `false` once the time is up. The owner has to be
    /// checked after it: it may have been opened or signed out meanwhile.
    private func settle(
        _ owner: AccountID, in session: AccountSession, opens: Bool, within wait: ResponseWait
    ) async -> Bool {
        while Self.isUndecided(owner, in: session, opens: opens) {
            let isInTime = await wait.wait { resume in
                withObservationTracking {
                    // The problem says when the account list can be read after all.
                    _ = (session.account, session.enrolledAccounts, session.storageProblem)
                    _ = (session.isOpeningDatabase, session.isChangingServer, session.isInTransition)
                } onChange: {
                    // Called before the change; the task runs after it.
                    Task { @MainActor in resume() }
                }
            }
            guard isInTime else { return false }
        }
        return true
    }

    /// Opens `owner` with the ordinary switch, which checks for unsaved drafts and for what the
    /// extensions saved. Its new repository (or its unlock gate) is followed before this returns.
    /// - Returns: why `owner` is not open, or `nil`.
    private func open(
        _ owner: AccountID, in session: AccountSession, within wait: ResponseWait
    ) async -> ReminderResponseOutcome.Ignored? {
        guard await settle(owner, in: session, opens: true, within: wait) else { return .accountUnavailable }
        guard session.connectedReminderAccounts.contains(owner) else { return .otherAccount }
        guard owner != session.account?.id else { return nil }
        let switching = Task { try await session.switchServer(to: owner) }
        let isInTime = await wait.wait { resume in
            Task {
                _ = await switching.result
                resume()
            }
        }
        guard isInTime else {
            // Before the open account has closed, this takes the switch back.
            switching.cancel()
            return .accountUnavailable
        }
        guard await settle(owner, in: session, opens: true, within: wait) else { return .accountUnavailable }
        guard session.connectedReminderAccounts.contains(owner) else { return .otherAccount }
        return owner == session.account?.id ? nil : .accountUnavailable
    }

    /// A background button of `owner`, on its own repository while it is not open.
    /// - Parameter makeHandler: makes the handler for `owner`, with the time it shares.
    /// - Returns: `nil` when `owner` is the open account.
    private func handleInactive(
        _ response: ReminderNotificationResponse, of owner: AccountID, in session: AccountSession,
        within wait: ResponseWait, makeHandler: (ResponseWait?) -> ReminderResponseHandler
    ) async -> ReminderResponseOutcome? {
        while await settle(owner, in: session, opens: false, within: wait) {
            guard session.connectedReminderAccounts.contains(owner) else { return .ignored(.otherAccount) }
            let open = session.account?.id
            guard owner != open else { return nil }
            let handler = makeHandler(wait)
            let handling = Task { await session.handleInactiveReminder(response, owner: owner, with: handler) }
            let isInTime = await wait.wait { resume in
                Task {
                    _ = await handling.value
                    resume()
                }
            }
            guard isInTime else {
                handling.cancel()
                break
            }
            if wait.isActing { return await handling.value }
            // Nothing was done yet. Look again if an account opened, closed or signed out meanwhile.
            guard session.account?.id != open || Self.isUndecided(owner, in: session, opens: false) else { break }
        }
        // Too late, or `owner` can't be used. An account list that can't be read says nothing
        // about it, and an open account that is not ready gets nothing either.
        guard !session.isWaitingForAccountStore, owner != session.account?.id else {
            return .ignored(.accountUnavailable)
        }
        guard session.connectedReminderAccounts.contains(owner) else { return .ignored(.otherAccount) }
        return await makeHandler(nil).handleUnavailable(response, of: owner)
    }

    /// A tap on a follow-up (``ReminderFollowUpRequest``), or its Open: opens its task through
    /// ``router`` only for the account it names. Legacy follow-ups without an account
    /// cannot identify a task safely, even if only one account remains.
    @discardableResult
    public func openFollowUp(
        identifier: String, target: (taskID: TaskID, accountID: AccountID?)?
    ) async -> ReminderResponseOutcome {
        guard ReminderFollowUpRequest.isFollowUpIdentifier(identifier), let target else {
            return .ignored(.notReminder)
        }
        let prefix = ReminderFollowUpRequest.identifierPrefix
        guard let local = AccountNotificationIdentifier.local(identifier, prefix: prefix, of: target.accountID) else {
            return .ignored(.otherAccount)
        }
        guard local == prefix + target.taskID.rawValue else { return .ignored(.notReminder) }
        let owner = target.accountID
        let wait = ResponseWait(sleep: sleep)
        defer { wait.finish() }
        if let owner, let session = connectedSession,
            let refusal = await open(owner, in: session, within: wait)
        {
            return .ignored(refusal)
        }
        return await openTask(target.taskID, of: owner, within: wait)
    }

    /// Shows `followUp` (when there is one) while `account` is still open. Used for Done on
    /// a location notification too (``LocationReminderCoordinator``), so every follow-up
    /// waits for the removal of the previous account's.
    public func postFollowUp(_ followUp: ReminderFollowUpRequest?, for account: AccountID? = nil) async {
        guard let followUp, let followUps else { return }
        await followUpRemoval?.value
        guard ownerStillConnected, let owner = self.account ?? lockedAccount, followUp.accountID == owner,
            account == nil || account == owner
        else { return }
        await followUps.post(followUp)
    }

    /// Open only for the account named by the location notification.
    @discardableResult
    public func openLocationNotification(
        identifier: String, taskID: TaskID?, accountID: AccountID?
    ) async -> ReminderResponseOutcome {
        guard LocationNotificationRequest.isLocationIdentifier(identifier), let taskID else {
            return .ignored(.notReminder)
        }
        let owner = AccountNotificationIdentifier.owner(
            accountID, of: identifier, prefix: LocationNotificationRequest.identifierPrefix)
        return await openTask(taskID, of: owner, within: ResponseWait(sleep: sleep))
    }

    /// A tap on a team notification (issue #159, ``TeamNotificationRequest``): opens its
    /// task through ``router``, only while the account it names is open.
    @discardableResult
    public func openTeamNotification(
        identifier: String, taskID: TaskID?, accountID: AccountID?
    ) async -> ReminderResponseOutcome {
        guard TeamNotificationRequest.isTeamIdentifier(identifier), let taskID else { return .ignored(.notReminder) }
        guard
            let local = AccountNotificationIdentifier.local(
                identifier, prefix: TeamNotificationRequest.identifierPrefix, of: accountID)
        else { return .ignored(.otherAccount) }
        guard TeamNotificationRequest.identifies(taskID, in: local) else { return .ignored(.notReminder) }
        return await openTask(taskID, of: accountID, within: ResponseWait(sleep: sleep))
    }

    // MARK: - Private

    /// Shows `taskID` while `owner` is the open account, or once it is unlocked.
    private func openTask(
        _ taskID: TaskID, of owner: AccountID?, within wait: ResponseWait
    ) async -> ReminderResponseOutcome {
        let isKnown = await accountIsKnown(within: wait)
        wait.finish()
        if let lockedAccount {
            guard owner == lockedAccount else { return .ignored(.otherAccount) }
            opensAfterUnlock = TaskRef(taskID, owner: .account(lockedAccount))
            return .ignored(.accountLocked)
        }
        guard isKnown else { return .ignored(.accountUnavailable) }
        guard let account, repository != nil else { return .ignored(.signedOut) }
        guard owner == account else { return .ignored(.otherAccount) }
        router.open(TaskRef(taskID, owner: .account(account)))
        return .opened(taskID)
    }

    /// Waits until the app has said which account is open (``follow(_:account:sync:)``); `false`
    /// when it did not say in time.
    private func accountIsKnown(within wait: ResponseWait) async -> Bool {
        let id = UUID()
        while !isAccountKnown {
            let isInTime = await wait.wait { waitingForAccount[id] = $0 }
            waitingForAccount[id] = nil
            guard isInTime else { break }
        }
        return isAccountKnown
    }

    /// The outcome, and the task as stored when the button was used (for the follow-up).
    private func complete(
        _ request: ReminderNotificationRequest, of account: AccountID, in repository: any Repository
    ) async -> (ReminderResponseOutcome, TaskItem?) {
        let taskID = request.taskID
        let current = opening
        guard let task = try? await repository.currentTask(taskID), !task.isDeleted else {
            return (.ignored(.taskGone), nil)
        }
        // A restore can have given the ID to another task since the notification was made (issue
        // #81). Asked again in the transaction that writes.
        guard let isAnother = try? await repository.isAnother(request.shown) else {
            return (.ignored(.notStored), nil)
        }
        guard !isAnother else { return (.ignored(.taskGone), nil) }
        return (await complete(task, request: request, of: account, in: repository, opening: current), task)
    }

    private func complete(
        _ task: TaskItem, request: ReminderNotificationRequest, of account: AccountID, in repository: any Repository,
        opening current: Int
    ) async -> ReminderResponseOutcome {
        let taskID = task.id
        if task.isCompleted {
            await afterCompletion(of: taskID, account: account)
            return .alreadyCompleted(taskID)
        }
        if task.isRecurring {
            guard task.canActOnOccurrence else { return .ignored(.cannotComplete) }
            guard await storedReminder(of: request, in: repository)?.kind == .relative else {
                return .ignored(.occurrenceMoved)
            }
        }
        let date = now()
        guard var commands = try? await SubtreeCompletion.commands(completing: task, at: date, repository: repository)
        else { return .ignored(.notStored) }
        if protectsContent() {
            // The notification's buttons were chosen when it was scheduled, and the subtasks have
            // projects of their own. One that would ask in a window stays open, as one that fails.
            let rules = await ProtectedReminders.current(of: repository)
            guard let projects = try? await repository.currentProjects() else { return .ignored(.notStored) }
            let known = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var allowed: [Command] = []
            for command in commands {
                var stored: TaskItem? = task
                if command.taskID != taskID { stored = try? await repository.currentTask(command.taskID) }
                if let stored, rules.completes(stored, projects: known) { allowed.append(command) }
            }
            guard allowed.first?.taskID == taskID else { return .ignored(.cannotComplete) }
            commands = allowed
        }
        // Closed (or another account opened) while the task was read: nothing is written.
        guard current == opening else { return .ignored(.otherAccount) }
        var refusal: ReminderResponseOutcome?
        await storing { refusal = await self.store(commands, completing: task, for: request.shown, in: repository) }
        if let refusal { return refusal }
        await afterCompletion(of: taskID, account: account)
        return .completed(taskID)
    }

    /// Stores the completion of `task` and its subtasks; the outcome when the task's own was not
    /// stored, else `nil`.
    private func store(
        _ commands: [Command], completing task: TaskItem, for shown: ShownTask, in repository: any Repository
    ) async -> ReminderResponseOutcome? {
        // The task first; when it is not stored, none of its subtasks is completed (the
        // same rule as the list's checkmark). A subtask that fails stays open.
        for (index, command) in commands.enumerated() {
            do {
                _ = try await repository.perform(command, for: shown, ifUnchangedSince: nil)
            } catch {
                guard index == 0 else { continue }
                if case CommandError.taskNotFound = error { return .ignored(.taskGone) }
                if case CommandError.unsupported = error { return .ignored(.cannotComplete) }
                // The occurrence was completed or moved on while the button ran (C-3).
                if case CommandError.occurrenceMoved = error { return .ignored(.occurrenceMoved) }
                if task.isRecurring {
                    if let error = error as? AppError, error.isTransient { return .ignored(.needsConnection) }
                    // The server's series stood on a later date already (another device).
                    if let refusal = error as? OpenTodoRefusal, refusal.code == .notAnOccurrence {
                        return .ignored(.occurrenceMoved)
                    }
                }
                return .ignored(.notStored)
            }
        }
        return nil
    }

    /// Asks a window about moving the task of `request` to tomorrow; nothing is written. When
    /// the move no longer fits, the task is opened, so the user sees why.
    private func askToMove(
        _ request: ReminderNotificationRequest, of account: AccountID, in repository: any Repository
    ) async -> ReminderResponseOutcome {
        let current = opening
        let ref = TaskRef(request.taskID, owner: .account(account))
        guard let task = try? await repository.currentTask(request.taskID), !task.isDeleted else {
            return .ignored(.taskGone)
        }
        let move = await plannedMove(for: request, in: repository)
        guard current == opening else { return .ignored(.otherAccount) }
        guard let move else {
            router.open(ref)
            return task.isCompleted ? .alreadyCompleted(request.taskID) : .ignored(.cannotMove)
        }
        router.ask(ReminderMoveReview(task: ref, movedDue: move.due, request: request, stored: move.task))
        return .reviewingMove(request.taskID)
    }

    /// The move `request` asks for, from what is stored now; `nil` when its reminder no longer
    /// fires at the notification's time or the task cannot be moved (``ReminderMovePolicy``).
    private func plannedMove(
        for request: ReminderNotificationRequest, in repository: any Repository
    ) async -> (task: TaskItem, due: Due, command: Command)? {
        let team = await repository.currentTeam()
        guard let reminder = await storedReminder(of: request, in: repository),
            !reminder.isDismissedForCurrentFiring,
            // The last value read, so nothing older than this is judged.
            let task = try? await repository.currentTask(request.taskID),
            // A restore can have given the ID to another task since (issue #81).
            (try? await repository.isAnother(request.shown)) == false
        else { return nil }
        let date = now()
        let policy = ReminderMovePolicy(team: team, dayStartMinutes: repository.dayStartMinutes, calendar: calendar)
        guard let due = policy.movedDue(of: task, from: reminder, at: date),
            // The write checks the row again: a restore can also come after this.
            let command = policy.command(for: task, at: date)?
                .reviewingSchedule(of: task, reminder: reminder, shown: request.shown)
        else { return nil }
        return (task, due, command)
    }

    /// The reminder `request` was made from, while it is stored and fires at the notification's
    /// time. A dismissal blocks snoozing and moving, but does not advance the occurrence.
    private func storedReminder(
        of request: ReminderNotificationRequest, in repository: any Repository
    ) async -> Reminder? {
        let reminders = await Self.first(repository.reminders(of: request.taskID)) ?? []
        return reminders.first { reminder in
            guard reminder.id == request.reminderID, !reminder.isDeleted, let fireAt = reminder.fireAt
            else { return false }
            return Int64((fireAt.timeIntervalSince1970 * 1_000).rounded()) == request.fireAtMilliseconds
        }
    }

    /// What the account's data says about a snooze.
    private enum SnoozeLookup: Sendable {
        /// The task is open and its reminder still fires at the notification's time.
        case current
        /// There is nothing left to snooze.
        case refused(ReminderResponseOutcome)
        /// The account closed first, so nothing is known.
        case closed
    }

    /// Schedules `request` again at `until` (issue #336), while its task is open and its reminder
    /// still fires at the notification's time; nothing is written.
    private func snooze(
        _ request: ReminderNotificationRequest, until: Date, by choice: ReminderSnoozeChoice?,
        in repository: any Repository
    ) async -> ReminderResponseOutcome {
        let current = opening
        let lookup = await lookUp(request, in: repository)
        if case .refused(let outcome) = lookup { return outcome }
        let snooze = SnoozedReminderRequest(reminder: request, fireAt: until, choice: choice)
        // Checked right before the snooze takes its turn: the coordinator hears of a switch
        // together with this handler, so a later one finds the snooze pending and keeps it for
        // its account (``HeldSnoozes``) instead of showing it for another. After an earlier one
        // the notifications are the next account's, so the coordinator keeps it right away.
        if case .current = lookup, current == opening {
            await serialized { [self] coordinator in
                // Turned off meanwhile: the reminders are removed already, and none may follow.
                guard ownerStillConnected, coordinator?.settings.preferences.isEnabled ?? true else { return }
                await makeRoom(for: snooze)
                guard ownerStillConnected else { return }
                let shown = showsTitles() ? snooze : snooze.hidingTask()
                // As the setting is now, too (issue #44). Turned on meanwhile, the reschedule
                // below writes the snooze again, from the reminder as it is stored.
                let allowsTimeSensitive = coordinator?.settings.preferences.allowsTimeSensitive ?? true
                await center.addSnooze(allowsTimeSensitive ? shown : shown.withoutTimeSensitive())
            }
        } else {
            await serialized { coordinator in coordinator?.hold(snooze) }
            // Open again already: its plan may have been made without the snooze.
            guard request.accountID == account else { return .snoozed(request.taskID, until: until) }
        }
        await reschedule()
        return .snoozed(request.taskID, until: until)
    }

    /// Reads whether `request` can still be snoozed, until its account closes. The read is not
    /// part of the coordinator's turn: a query that fails answers only once it succeeds, and
    /// until then a sign-out or turning reminders off could remove nothing.
    private func lookUp(
        _ request: ReminderNotificationRequest, in repository: any Repository
    ) async -> SnoozeLookup {
        let id = UUID()
        let read = Task {
            let answer = await storedState(of: request, in: repository)
            guard let index = snoozeLookups.firstIndex(where: { $0.id == id }) else { return }
            snoozeLookups.remove(at: index).answer.resume(returning: answer)
        }
        // In the list before the read can answer: both run on the main actor, and nothing
        // suspends in between. Whoever takes it out of the list resumes it, so only once.
        let answer: SnoozeLookup = await withCheckedContinuation { continuation in
            snoozeLookups.append((id: id, answer: continuation))
        }
        read.cancel()
        return answer
    }

    private func storedState(
        of request: ReminderNotificationRequest, in repository: any Repository
    ) async -> SnoozeLookup {
        guard let task = try? await repository.currentTask(request.taskID), !task.isDeleted else {
            return .refused(.ignored(.taskGone))
        }
        guard !task.isCompleted else { return .refused(.alreadyCompleted(request.taskID)) }
        guard let reminder = await storedReminder(of: request, in: repository),
            !reminder.isDismissedForCurrentFiring
        else {
            return .refused(.ignored(.reminderChanged))
        }
        return .current
    }

    /// Removes the pending reminders that fire last when `snooze` would make more than the
    /// system keeps (``ReminderSelection/limit``, finding D-7). A snooze that replaces a
    /// pending one needs no room. The reminders come back when a slot frees
    /// (``ReminderCoordinator``).
    private func makeRoom(for snooze: SnoozedReminderRequest) async {
        let pending = await center.pendingReminderSchedule()
        let snoozes = pending.snoozes.filter { $0.identifier != snooze.identifier }.count
        let excess = pending.reminders.count + snoozes + 1 - ReminderSelection.limit
        guard excess > 0 else { return }
        // Unreadable ones first: the scheduler replaces them anyway.
        let latest = pending.reminders.sorted { a, b in
            (a.request?.fireAt ?? .distantFuture) > (b.request?.fireAt ?? .distantFuture)
        }
        await center.removePending(latest.prefix(excess).map(\.identifier))
    }

    private func afterCompletion(of taskID: TaskID, account: AccountID) async {
        let task = TaskRef(taskID, owner: .account(account))
        await taskOpened(task)
        guard self.account == account else { return }
        await center.removeDelivered(of: task)
        guard self.account == account else { return }
        await reschedule()
        guard self.account == account else { return }
        await sync?()
    }

    private static func first<Element: Sendable>(_ stream: AsyncStream<Element>) async -> Element? {
        for await element in stream { return element }
        return nil
    }
}

/// The time one response has for everything that has to happen before it acts: the account list is
/// read, a database opens, a switch or a sign-out ends. ``ReminderResponseHandler/accountWait`` in
/// all, from its first wait on.
@MainActor
private final class ResponseWait {
    private enum State {
        case waiting
        case acting
        case over
    }

    private var state = State.waiting
    private var timer: Task<Void, Never>?
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void) {
        self.sleep = sleep
    }

    /// Everything the response needed was there in time.
    var isActing: Bool { state == .acting }

    /// Returns when what `start` got is called, or when the time is up.
    /// - Returns: `false` once the time is up. Then nothing may be done for the response any more.
    func wait(_ start: (@escaping @MainActor @Sendable () -> Void) -> Void) async -> Bool {
        guard state == .waiting else { return false }
        if timer == nil {
            let sleep = sleep
            // The sleep itself runs off the main actor (a nonisolated closure); only ending the
            // waits comes back to it.
            timer = Task { [weak self] in
                guard (try? await sleep(ReminderResponseHandler.accountWait)) != nil else { return }
                self?.timeIsUp()
            }
        }
        let id = UUID()
        // In the list before anything can end the wait: that happens on the main actor, and
        // nothing suspends in between. Whoever takes it out of the list resumes it, so only once.
        await withCheckedContinuation { continuation in
            waiting[id] = continuation
            start { [weak self] in self?.waiting.removeValue(forKey: id)?.resume() }
        }
        return state != .over
    }

    /// Ends the time: the response acts now, however long that takes, or it is answered.
    /// - Returns: `false` when the time was up before.
    @discardableResult
    func finish() -> Bool {
        if state == .waiting { state = .acting }
        timer?.cancel()
        return state == .acting
    }

    private func timeIsUp() {
        guard state == .waiting else { return }
        state = .over
        let waiting = waiting.values
        self.waiting = [:]
        for continuation in waiting { continuation.resume() }
    }
}

extension ReminderResponseHandler {
    /// Follows the live app's account: its repository and account while one is open, and a
    /// sync run only while it needs no new sign-in (``BackgroundSyncGate``, as the
    /// background refresh). `nil` (fixture data) acts on nothing.
    public func follow(session: AccountSession?) {
        guard let session, let repository = session.repository, let account = session.account?.id else {
            follow(nil, account: nil)
            return
        }
        follow(repository, account: account) { @MainActor in
            // The session's sync is the open account's: never another one's for this button.
            guard session.account?.id == account else { return }
            guard BackgroundSyncGate.mayRun(isAttached: session.sync.isAttached, status: session.account?.status)
            else { return }
            // A notification's action is not the user's sync request: it waits for the
            // server's Retry-After.
            await session.sync.refresh(manual: false)
        }
    }
}

extension SnoozedReminderRequest {
    /// The same snoozed notification for the time titles are off (finding D-2).
    func hidingTask() -> SnoozedReminderRequest { with { $0.hidingTask() } }

    /// The same snoozed notification for the time Time Sensitive is off (issue #44).
    func withoutTimeSensitive() -> SnoozedReminderRequest { with { $0.withoutTimeSensitive() } }
}

extension ReminderNotificationRequest {
    /// The same reminder (identifier, time, task, due time and buttons) without the task's
    /// title and project, as it is written while titles are off (finding D-2).
    func hidingTask() -> ReminderNotificationRequest {
        var hidden = self
        hidden.title = nil
        hidden.project = nil
        return hidden
    }

    /// The same reminder for the time Time Sensitive is off (issue #44).
    func withoutTimeSensitive() -> ReminderNotificationRequest {
        var quiet = self
        quiet.isTimeSensitive = false
        return quiet
    }
}
