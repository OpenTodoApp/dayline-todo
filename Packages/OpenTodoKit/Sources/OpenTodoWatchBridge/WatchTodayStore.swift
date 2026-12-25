import Foundation
import OpenTodoModel

/// Everything the Watch keeps for its Today screen, with the rules for changing it
/// (docs/architecture.md, "Watch"). The Watch app's model wraps one for SwiftUI and
/// hands the ``WatchDelivery`` values it asks for to the WatchConnectivity link; the
/// logic lives here so it is unit-tested on Linux.
///
/// - **Snapshot.** The latest ``TodaySnapshot`` from the iPhone, kept on disk, so a
///   restarted Watch shows the last Today at once (before WatchConnectivity has
///   activated, and also while the iPhone is unreachable or its app not running).
///   Older snapshots are ignored, by the iPhone's running number, not by its clock; one of
///   another series is taken only when it is newer by the iPhone's clock
///   (``TodaySnapshot/supersedes(_:now:)``). ``TodaySnapshot/none`` until the first one arrives
///   ("Waiting for iPhone"). It covers the next days too; when it is of an earlier day, or
///   old, the Watch asks for a new one (``takeSnapshotRequest(isPhoneReachable:)``).
/// - **Changes.** The Watch's own commands in a ``WatchCommandOutbox`` (on disk),
///   moved through the three states by the iPhone's acks.
/// - **Compatibility.** Whether the iPhone app speaks this build's schema, from its
///   latest message (``updateNotice``).
/// - **Day.** The account's day on the Watch's clock: it turns at the day start the
///   snapshot carries (``TodaySnapshot/dayStartMinutes``), at midnight without one.
///   ``refreshDay()`` notices the change, so the list
///   re-buckets without new data.
/// - **Account** (issue #149). The snapshot says which account the iPhone app has open
///   (``TodaySnapshot/phoneAccount``). New changes are tagged with it, none are taken while
///   the iPhone app is signed out, and a snapshot of another account (or "signed out")
///   drops the changes kept for the previous one, so they never reach another account;
///   those never sent are counted for a notice (``discarded``). Unsent changes of an account
///   that is still signed in on the iPhone (``TodaySnapshot/enrolledAccountKeys``, issue #60)
///   wait instead, also across a restart: not shown, not sent and not counted until the
///   iPhone opens that account again. The snapshot itself is
///   replaced, so the previous account's Today is gone too.
/// - **Unassigned captures.** A task dictated before the first snapshot is for no account.
///   It is never sent on its own: once an account is open on the iPhone, the Watch offers to
///   add it there (``assign(_:)``); until then, and instead, the user can delete it
///   (``deleteUnassigned(_:)``).
/// - **Encrypted accounts** (issue #81, ``isProtected``). Everything here is on disk, so nothing
///   of such an account is: its tasks are in a ``ProtectedWatchStore``, and no change made for it
///   is queued. Changes that were waiting before it was encrypted leave one by one through the
///   same live messages (``protectedBacklog``), never through the queued channel.
@MainActor
public final class WatchTodayStore {
    /// The latest snapshot from the iPhone, as received (``content()``
    /// re-buckets it with the Watch's clock).
    public private(set) var snapshot: TodaySnapshot
    /// Whether the iPhone app speaks this build's message schema, from its latest
    /// message. Not stored: the system hands the last application context over again
    /// at every launch.
    public private(set) var phoneCompatibility: WatchPeerCompatibility = .unknown
    /// The account's current day on the Watch (it turns at the snapshot's day start), as of
    /// the last ``refreshDay()`` or new snapshot.
    public private(set) var day: CalendarDay
    /// `false` after the last snapshot save failed (it is still shown, and saved again
    /// with the next snapshot).
    public private(set) var isSnapshotPersisted = true

    public let calendar: Calendar

    private let outbox: WatchCommandOutbox
    private let snapshotStorage: any WatchBridgeStorage
    private let now: () -> Date

    /// Loads the last snapshot from `snapshotStorage` (a missing or damaged file shows
    /// "Waiting for iPhone") and drops changes the Watch no longer needs.
    public init(
        outbox: WatchCommandOutbox,
        snapshotStorage: any WatchBridgeStorage,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { Date() }
    ) {
        self.outbox = outbox
        self.snapshotStorage = snapshotStorage
        self.calendar = calendar
        self.now = now
        self.snapshot = snapshotStorage.loadValue(TodaySnapshot.self) ?? .none
        self.day = snapshot.accountDay(now(), in: calendar)
        outbox.discardChanges(notFor: snapshot.phoneAccount, enrolled: snapshot.enrolledAccountKeys)
        outbox.prune(calendar: calendar, snapshot: snapshot)
    }

    /// The store of the Watch app: queue and snapshot in Application Support
    /// (`watch-outbox.json`, `watch-snapshot.json`). The app also starts when the folder cannot
    /// be found, but nothing is then kept in memory as if saved (audit 3): the folder is looked
    /// up again at every use (``LocatedFileWatchBridgeStorage``), the queue counts as not
    /// readable until then, and a dictated task is not taken (``WatchCaptureRefusal/notSaved``).
    public static func applicationSupport(calendar: Calendar = .autoupdatingCurrent) -> WatchTodayStore {
        let queue = LocatedFileWatchBridgeStorage.applicationSupport(named: "watch-outbox.json")
        let snapshot = LocatedFileWatchBridgeStorage.applicationSupport(named: "watch-snapshot.json")
        return WatchTodayStore(
            outbox: WatchCommandOutbox(storage: queue), snapshotStorage: snapshot, calendar: calendar)
    }

    /// A store that keeps nothing on disk (previews, the prototype, tests).
    public static func inMemory(
        snapshot: TodaySnapshot = .none,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping () -> Date = { Date() }
    ) -> WatchTodayStore {
        let storage = InMemoryWatchBridgeStorage()
        if !snapshot.isPlaceholder { storage.saveValue(snapshot) }
        return WatchTodayStore(
            outbox: .inMemory(now: now), snapshotStorage: storage, calendar: calendar, now: now)
    }

    /// The Watch's changes and their states.
    public var queue: WatchCommandQueue { outbox.queue }

    /// `false` after the last save of the change queue failed.
    public var isQueuePersisted: Bool { outbox.isPersisted }

    /// Tries again to read a change queue that could not be read before (a Watch not unlocked
    /// since it started), so its changes come first and none is for another account. Every
    /// change and wake-up begins with it.
    @discardableResult
    private func recoverQueue() -> Bool {
        guard outbox.retryLoading() else { return false }
        outbox.discardChanges(notFor: phoneAccount, enrolled: snapshot.enrolledAccountKeys)
        outbox.prune(calendar: calendar, snapshot: snapshot)
        return true
    }

    /// The user read the notice about changes that could not be read.
    public func dismissUnreadable() {
        outbox.dismissUnreadable()
    }

    /// What to ask the user to update, if the apps speak different schemas.
    public var updateNotice: WatchUpdateNotice? { phoneCompatibility.updateNotice }

    /// Which account the iPhone app has open, from the latest snapshot.
    public var phoneAccount: WatchPhoneAccount { snapshot.phoneAccount }

    /// Whether the Watch takes new changes: not while the iPhone app is signed out, since
    /// there is no account to send them to (like the iPhone's App Intents, issue #123).
    public var acceptsChanges: Bool { phoneAccount != .signedOut }

    /// Whether the open account is encrypted, so nothing of it may be kept here
    /// (``TodaySnapshot/isProtected``).
    public var isProtected: Bool { snapshot.isProtected }

    /// Changes dropped unsent at a sign-out or account switch, until dismissed.
    public var discarded: WatchDiscardedChanges? { outbox.queue.discarded }

    /// The user read the notice about dropped changes.
    public func dismissDiscarded() {
        outbox.dismissDiscarded()
    }

    // MARK: - Messages from the iPhone

    /// Takes in a message from the iPhone (application context, user info or immediate
    /// message, including the last application context handed over at activation).
    /// Returns `true` when the snapshot or a change's state changed.
    ///
    /// A message of another schema version changes nothing but ``phoneCompatibility``:
    /// the last compatible snapshot stays on screen and the changes stay queued.
    ///
    /// An ack changes only the change whose current delivery it names, and only while that
    /// change is for the account the iPhone app has open. An ack of an account a dictated task
    /// went to before names that delivery's ID, not the current one (audit 2), so it changes
    /// nothing, whatever channel brings it and however late.
    @discardableResult
    public func receive(_ inbound: WatchInbound) -> Bool {
        recoverQueue()
        phoneCompatibility = phoneCompatibility.updated(by: inbound)
        switch inbound {
        case let .snapshot(snapshot): return accept(snapshot)
        case let .ack(ack):
            guard let key = phoneAccount.key,
                queue.changes.contains(where: { $0.id == ack.id && $0.command.belongs(toAccount: key) })
            else { return false }
            return outbox.apply(ack)
        case .commands, .snapshotRequest, .incompatible, .malformed: return false
        }
    }

    /// Replaces the snapshot with a newer one and keeps it on disk. Older ones (a
    /// delayed delivery) are ignored. One of another account, or "signed out", drops the
    /// changes kept for the previous account (issue #149) unless that account is still signed
    /// in on the iPhone (issue #60).
    private func accept(_ newSnapshot: TodaySnapshot) -> Bool {
        guard newSnapshot.supersedes(snapshot, now: now()) else { return false }
        snapshot = newSnapshot
        isSnapshotPersisted = snapshotStorage.saveValue(newSnapshot)
        outbox.discardChanges(notFor: newSnapshot.phoneAccount, enrolled: newSnapshot.enrolledAccountKeys)
        if newSnapshot.isProtected, let key = newSnapshot.accountKey { outbox.removeTakenIn(byAccount: key) }
        // Its day start may differ from the previous one's.
        day = newSnapshot.accountDay(now(), in: calendar)
        // The new snapshot may show the effect of yesterday's changes.
        outbox.prune(calendar: calendar, snapshot: newSnapshot)
        return true
    }

    // MARK: - Changes made on the Watch

    /// Queues completing a task ("Saved on Watch"), for the account the iPhone app has
    /// open. Send it at once with ``delivery(isPhoneReachable:force:)`` (`force: true`).
    /// Returns `false` and queues nothing while the iPhone app is signed out, for a task
    /// that is for no account yet, or for an encrypted account (``isProtected``).
    ///
    /// The change names the date the row showed (``WatchCommand/shown``, issue #10): a repeating
    /// task can move on while the change waits, and the next occurrence is not the one the user
    /// completed. It also says which task the row showed where two have the ID
    /// (``WatchCommand/namesake``, issue #81).
    ///
    /// - Parameter item: the row the user acted on; without one, the row the Watch shows now.
    @discardableResult
    public func complete(_ taskID: TaskID, shown item: TodaySnapshot.Item? = nil) -> Bool {
        let item = item ?? shownItem(taskID)
        return complete(taskID, showing: item.flatMap(WatchCommand.Shown.init), namesake: item?.namesake)
    }

    private func complete(_ taskID: TaskID, showing shown: WatchCommand.Shown?, namesake: String?) -> Bool {
        recoverQueue()
        guard let key = phoneAccount.key, !isProtected, !isUnassigned(taskID) else { return false }
        let command = WatchCommand.complete(
            taskID, issuedAt: now(), accountKey: key, shown: shown, namesake: namesake)
        return outbox.submit(command) != .duplicate
    }

    /// The task's row in Today, else in a list next to it.
    private func shownItem(_ taskID: TaskID) -> TodaySnapshot.Item? {
        content().row(for: taskID)?.item ?? lists()?.lists.lazy.compactMap { $0.row(for: taskID)?.item }.first
    }

    /// Queues completing a task from the Complete button of a reminder notification, when
    /// watchOS hands that button to the Watch app (issue #27). Only for a notification of
    /// the account whose Today this Watch shows (`accountKey`, issue #60: another account
    /// can have a task with the same ID), and only a task it shows open. `false` when
    /// nothing was queued.
    ///
    /// - Parameters:
    ///   - due: the due date the notification names
    ///     (``WatchReminderResponse/due(fromUserInfo:)``). It can be older than the row: a repeating
    ///     task that moved on since is not completed for the date of the notification, and never for
    ///     the next one. It can also be newer, when the Watch missed a snapshot; the iPhone then
    ///     decides.
    ///   - namesake: which task the notification is about
    ///     (``WatchReminderResponse/namesake(fromUserInfo:)``, issue #81), never what the row says:
    ///     another task can have the ID by now. The iPhone then refuses the change.
    @discardableResult
    public func completeFromReminder(
        _ taskID: TaskID, accountKey: String?, due: CalendarDay? = nil, namesake: String? = nil
    ) -> Bool {
        guard WatchReminderResponse.complete(taskID).isAllowed(
            notificationAccount: accountKey, phoneAccount: phoneAccount),
            let row = content().row(for: taskID), !row.isCompleted
        else { return false }
        guard let due else {
            return complete(taskID, showing: WatchCommand.Shown(row.item), namesake: namesake)
        }
        if let occurrence = row.item.occurrence, occurrence > due { return false }
        return complete(
            taskID, showing: WatchCommand.Shown(due: due, isRepeating: row.item.isRepeating), namesake: namesake)
    }

    /// Whether a tap on a notification of `accountKey` may show its task here
    /// (``WatchReminderResponse/isAllowed(notificationAccount:phoneAccount:)``).
    public func opensReminderTask(_ taskID: TaskID, accountKey: String?) -> Bool {
        WatchReminderResponse.open(taskID).isAllowed(notificationAccount: accountKey, phoneAccount: phoneAccount)
    }

    /// Queues the undo of a completion ("Mark as not done"); not while signed out. Names the date
    /// the row showed and which task it was, as ``complete(_:shown:)``.
    @discardableResult
    public func uncomplete(_ taskID: TaskID, shown item: TodaySnapshot.Item? = nil) -> Bool {
        recoverQueue()
        guard let key = phoneAccount.key, !isProtected, !isUnassigned(taskID) else { return false }
        let item = item ?? shownItem(taskID)
        let command = WatchCommand.uncomplete(
            taskID, issuedAt: now(), accountKey: key, shown: item.flatMap(WatchCommand.Shown.init),
            namesake: item?.namesake)
        return outbox.submit(command) != .duplicate
    }

    /// Queues a dictated task for the Inbox, trimmed. Returns `false` and queues
    /// nothing for a blank title, while the iPhone app is signed out, or when it cannot be
    /// saved on the Watch.
    @discardableResult
    public func addFromDictation(_ title: String) -> Bool {
        addFromDictation(WatchDictation(line: title))
    }

    /// What `text` says as a task (issue #350): its title, and the date and time its
    /// words name on the Watch's clock, in the account's day (the snapshot's day start).
    public func dictation(_ text: String) -> WatchDictation {
        WatchDictation(text, now: now(), calendar: calendar, dayStartMinutes: snapshot.dayStartMinutes ?? 0)
    }

    /// Queues a reviewed dictation for the Inbox, with its recognised date and time.
    /// Returns `false` and queues nothing when it is refused (``capture(_:startedFor:)``).
    @discardableResult
    public func addFromDictation(_ dictation: WatchDictation) -> Bool {
        capture(dictation, startedFor: phoneAccount) == nil
    }

    /// Queues a reviewed dictation for the Inbox, or says why it cannot be. `nil` only once the
    /// task is saved on the Watch: it is sent from then on, and survives the app stopping.
    ///
    /// - Parameter account: ``phoneAccount`` when the user began. The task is for that account
    ///   only while it is still the one open. Otherwise it is for none yet and stays on the
    ///   Watch until the user adds it to an account (``WatchTodayContent/assignmentOffer``) or
    ///   deletes it: begun before the Watch knew an account, or for an account the iPhone left
    ///   meanwhile, by a sign-out or a switch (audit G-12; words spoken are never dropped).
    ///   Refused when there was no account from start to end: begun and saved while
    ///   the iPhone app is signed out.
    ///
    /// When the Watch cannot save it (a failed write, a folder that cannot be found, a queue
    /// that cannot be read nor moved aside), nothing is queued or sent and it is refused as
    /// ``WatchCaptureRefusal/notSaved`` (audit 3): the words stay with the user, who can try
    /// again. The next try is the same task, under the same IDs (``unsavedCapture``).
    public func capture(_ dictation: WatchDictation, startedFor account: WatchPhoneAccount) -> WatchCaptureRefusal? {
        recoverQueue()
        if account == .signedOut, !acceptsChanges { return .signedOut }
        let draft = TaskDraft(title: dictation.line)
        guard draft.canSave else { return .blank }
        guard WatchSchema.permitsTitle(draft.trimmedTitle) else { return .tooLong }
        let key = account.key.flatMap { $0 == phoneAccount.key ? $0 : nil }
        // Encrypted since the user began: these words may not be saved here.
        if key != nil, isProtected { return .notSent }
        let id = unsavedCapture ?? WatchCaptureID()
        let command = WatchCommand.createFromDictation(
            title: draft.trimmedTitle, taskID: id.taskID, id: id.commandID, issuedAt: now(), accountKey: key,
            recognised: dictation.recognised)
        switch outbox.submit(command, requiresSaving: true) {
        case .saved, .duplicate:
            // A duplicate is this very task, queued already: saved by a try whose result was
            // not seen, or read back from disk. Never a second change.
            unsavedCapture = nil
            return nil
        case .notSaved, .memoryOnly:
            unsavedCapture = id
            return .notSaved
        }
    }

    /// The IDs of the last dictated task that could not be saved (audit 3). It was never queued
    /// or sent, so the next try takes them again: a retry, with the same or changed words, is the
    /// same task and the same delivery (audit 2). Cleared on success or dismissal.
    private(set) var unsavedCapture: WatchCaptureID?

    /// A new sheet starts a new task, even if the previous write had an uncertain outcome.
    public func endCapture() {
        unsavedCapture = nil
    }

    // MARK: - Unassigned captures

    private func isUnassigned(_ taskID: TaskID) -> Bool {
        queue.unassigned.contains { $0.taskID == taskID }
    }

    /// The user agreed to `offer`: its tasks become changes for that account and are sent like
    /// any other, each under its delivery ID for that account (a new one when it was handed out
    /// for another account before, audit 2; ``WatchCommandQueue/assign(_:toAccount:now:newID:)``).
    /// `false`, and nothing changes, when another account is open by now or none.
    @discardableResult
    public func assign(_ offer: WatchAssignmentOffer) -> Bool {
        guard let key = phoneAccount.key, key == offer.accountKey else { return false }
        return outbox.assign(Set(offer.commandIDs), toAccount: key)
    }

    /// Deletes a task that is for no account yet (``WatchTodayContent/Row/unassignedCommandID``).
    /// `false` when it is not one any more.
    @discardableResult
    public func deleteUnassigned(_ id: CommandID) -> Bool {
        outbox.removeUnassigned(id)
    }

    // MARK: - Encrypted accounts

    /// The oldest change that waited here for the open account when it became encrypted
    /// (``isProtected``), or that the user added to it since (``assign(_:)``). The model sends it
    /// in a ``ProtectedWatchRequest`` and reports the answer to ``settleProtected(_:_:)``.
    public var protectedBacklog: WatchCommand? {
        guard isProtected, let key = phoneAccount.key else { return nil }
        return queue.unconfirmed.first { $0.belongs(toAccount: key) && $0.fitsWireLimits }
    }

    /// What became of ``protectedBacklog``. Stored, or refused: it leaves the Watch; only the
    /// words of a refused dictation stay for the rest of the day ("Not synced").
    public func settleProtected(_ id: CommandID, _ outcome: ProtectedWatchReply.Outcome) {
        switch outcome {
        case .stored:
            outbox.remove(id)
        case .refused:
            if queue.changes.contains(where: { $0.id == id && $0.command.kind == .createFromDictation }) {
                outbox.apply(.rejected(id, reason: "refused"))
            } else {
                outbox.remove(id)
            }
        case .notStored:
            break
        }
    }

    // MARK: - Sending

    /// What to hand to the link now, or `nil` (see
    /// ``WatchCommandQueue/delivery(now:isPhoneReachable:force:policy:)``). Use
    /// `force: true` at launch, when the link becomes ready or the iPhone reachable, and
    /// after a new change; `false` on the periodic wake-up. Nothing for an encrypted account:
    /// the system keeps queued transfers on disk (``protectedBacklog``).
    public func delivery(isPhoneReachable: Bool, force: Bool) -> WatchDelivery? {
        guard let key = phoneAccount.key, !isProtected, phoneCompatibility.updateNotice == nil else { return nil }
        return outbox.delivery(isPhoneReachable: isPhoneReachable, force: force, forAccount: key)
    }

    /// When the Watch last asked for a snapshot.
    private var lastSnapshotRequestAt: Date?
    /// The shortest time between two requests.
    static let snapshotRequestInterval: TimeInterval = 5 * 60
    /// From this age on a snapshot of today is asked for again: the iPhone app may not have
    /// run since.
    static let snapshotRequestAge: TimeInterval = 30 * 60

    /// The request to send to the iPhone now (an immediate message), or `nil`: it is not
    /// reachable, asked a moment ago, or the snapshot is new enough. Returning one counts as
    /// asking. Call it whenever something may be sent, and on every wake-up.
    ///
    /// Never while the iPhone app is signed out: there is no Today to ask for, and the iPhone
    /// sends one by itself (application context) as soon as an account is open. Asking would
    /// only wake it every few minutes (audit G-7). Nor while it withholds the account's
    /// content (issue #81): it sends Today by itself once it may.
    public func takeSnapshotRequest(isPhoneReachable: Bool) -> WatchSnapshotRequest? {
        guard isPhoneReachable, updateNotice == nil, !snapshot.isSignedOut, !snapshot.isWithheld else { return nil }
        let date = now()
        // A clock moved back must not stop the asking for long.
        if let last = lastSnapshotRequestAt, abs(date.timeIntervalSince(last)) < Self.snapshotRequestInterval {
            return nil
        }
        let isNeeded =
            snapshot.isPlaceholder || snapshot.freshness(now: date, calendar: calendar) != .current
            || abs(date.timeIntervalSince(snapshot.generatedAt)) > Self.snapshotRequestAge
        guard isNeeded else { return nil }
        lastSnapshotRequestAt = date
        return WatchSnapshotRequest(requestedAt: date)
    }

    // MARK: - Time

    /// Re-reads the account's day on the Watch's clock. Returns `true` when a new day
    /// began: the list re-buckets (yesterday's Today tasks show as overdue, the new day's
    /// tasks join, yesterday's completions leave) and yesterday's final changes may leave the
    /// queue. Also when a change queue was read that could not be before. Call it on every
    /// wake-up and when the app becomes active.
    @discardableResult
    public func refreshDay() -> Bool {
        let recovered = recoverQueue()
        let current = snapshot.accountDay(now(), in: calendar)
        guard current != day else { return recovered }
        day = current
        outbox.prune(calendar: calendar, snapshot: snapshot)
        return true
    }

    /// When the account's next day starts on the Watch: the next midnight in its calendar
    /// plus the day start the iPhone sent (``TodaySnapshot/dayStartMinutes``; with 04:30,
    /// at 04:30). At midnight when the snapshot has none (an older iPhone app).
    public var nextDayStart: Date {
        snapshot.start(of: day.adding(days: 1), in: calendar) ?? now().addingTimeInterval(3_600)
    }

    /// How long the app may sleep before its next wake-up (``refreshDay()``, then
    /// ``delivery(isPhoneReachable:force:)`` with `force: false`): until a resend or
    /// status query is due or the next day starts, whichever comes first; at least one
    /// second, at most `maximumWait` (so a changed clock or time zone is noticed).
    ///
    /// - Parameter isPhoneReachable: the link's state, as for ``delivery(isPhoneReachable:force:)``.
    ///   A status query goes out only while the iPhone is reachable, so an overdue one must
    ///   not wake the app every second until then.
    public func nextWake(maximumWait: TimeInterval = 60, isPhoneReachable: Bool) -> TimeInterval {
        let date = now()
        let retry = phoneAccount.key.flatMap {
            phoneCompatibility.updateNotice == nil && !isProtected
                ? queue.nextAttemptAt(forAccount: $0, isPhoneReachable: isPhoneReachable, policy: outbox.policy) : nil
        }
        let due = min(retry ?? nextDayStart, nextDayStart)
        return min(maximumWait, max(1, due.timeIntervalSince(date)))
    }

    // MARK: - Reading

    /// What the Today screen shows now: the snapshot re-bucketed with the Watch's clock,
    /// with the Watch's own changes on top.
    public func content() -> WatchTodayContent {
        let date = now()
        return WatchTodayContent(
            snapshot: snapshot.rebucketed(now: date, calendar: calendar), queue: queue,
            freshness: snapshot.freshness(now: date, calendar: calendar), now: date, calendar: calendar)
    }

    /// The lists next to Today (issue #97), with the Watch's own changes on top; `nil` when the
    /// iPhone sent none.
    public func lists() -> WatchListsContent? {
        WatchListsContent(snapshot: snapshot, queue: queue, now: now(), calendar: calendar)
    }
}

/// Why the Watch did not take a dictated task (``WatchTodayStore/capture(_:startedFor:)``).
/// The words stay on screen, so nothing is lost.
public enum WatchCaptureRefusal: Hashable, Sendable {
    /// No words.
    case blank
    /// Longer than a title can be on its way to the iPhone (``WatchSchema/permitsTitle(_:)``).
    case tooLong
    /// The iPhone app was signed out when the user began and still is: there is no account
    /// to add it to.
    case signedOut
    /// The Watch could not save it (audit 3): nothing was queued or sent. The words stay on
    /// screen to try again, change or cancel. Nothing promises them after the app stops.
    case notSaved
    /// For an encrypted account (issue #81), which the Watch keeps nothing for: the iPhone did
    /// not take it. It may be out of reach, locked, or have another account open. The words stay
    /// on screen to try again, and nowhere else.
    case notSent
    /// The iPhone will not take it, however often it is sent (issue #81).
    case refused
}

/// One dictated task across tries to save it (audit 3): the task it creates, the logical
/// capture, and the command ID of its first delivery (audit 2). A retry after a failed save
/// uses both again (``WatchTodayStore/unsavedCapture``).
struct WatchCaptureID: Hashable, Sendable {
    let taskID: TaskID
    let commandID: CommandID

    init(taskID: TaskID = .generate(), commandID: CommandID = .generate()) {
        self.taskID = taskID
        self.commandID = commandID
    }
}
