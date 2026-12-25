import Foundation
import Observation
import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// A row or detail action can survive a snapshot change with colliding IDs.
struct WatchTaskRoute: Hashable {
    let id: TaskID
    let account: WatchPhoneAccount
    /// The list next to Today it was opened from (issue #97); `nil` from Today.
    var list: WatchListID?
}

/// The Watch Today screen's state for SwiftUI: a ``WatchTodayStore`` (snapshot, change
/// queue, compatibility, day; kept on disk and tested in OpenTodoWatchBridge) and the
/// link to the iPhone. Views read the observed properties and call the actions.
///
/// Sending: the whole unconfirmed queue goes out at launch, when the link becomes ready
/// or the iPhone reachable, and after every new change; ``refresh()`` sends what the
/// resend policy says is due and notices the day change (at the account's day start). When the
/// iPhone opens another account, or shows its content again, that account's unsent changes go
/// out at once: they may have waited for it (issue #60). With every send, a snapshot that has
/// grown old is asked for again.
///
/// Complications: at launch and whenever the snapshot, the queue or the day changes, the
/// ``WatchComplicationWriter`` brings what the complications and the Smart Stack card show
/// up to date (audit G-20); a write that failed is tried again at the next publish without a
/// change, such as the refresh when the app becomes active (audit 6).
///
/// Encrypted accounts (issue #81): the store has nothing of one. While one is open on the iPhone,
/// Today, the lists and every change go through ``protected`` instead.
@Observable
@MainActor
final class WatchTodayModel {
    /// Copies of the store's state, so views observe them.
    private(set) var snapshot: TodaySnapshot
    private(set) var queue: WatchChangeQueue
    private(set) var updateNotice: WatchUpdateNotice?
    /// Event counters observed at the scene root, including after the capture sheet closes.
    private(set) var savedFeedback = 0
    private(set) var failureFeedback = 0
    /// ``day`` of the stored snapshot; a new value re-renders the list re-bucketed when the
    /// day turns.
    private var storedDay: CalendarDay
    private var timeZoneID: String
    /// The tasks of an encrypted account, in memory only; inactive for any other.
    let protected: WatchProtectedModel

    @ObservationIgnored private let store: WatchTodayStore
    @ObservationIgnored private let link: any WatchPhoneLink
    @ObservationIgnored private let announce: @MainActor (ActionAnnouncement) -> Void
    /// `nil` without the Watch's App Group, and in previews and the prototype.
    @ObservationIgnored private let complications: WatchComplicationWriter?

    init(
        store: WatchTodayStore, link: any WatchPhoneLink, complications: WatchComplicationWriter? = nil,
        protectedStore: ProtectedWatchStore? = nil,
        announce: @escaping @MainActor (ActionAnnouncement) -> Void = { $0.post() }
    ) {
        self.store = store
        self.link = link
        self.complications = complications
        self.announce = announce
        snapshot = store.snapshot
        queue = store.queue
        updateNotice = store.updateNotice
        storedDay = store.day
        timeZoneID = store.calendar.timeZone.identifier
        protected = WatchProtectedModel(
            store: protectedStore ?? ProtectedWatchStore(calendar: store.calendar), stored: store, link: link)
        protected.didSettle = { [weak self] in self?.publish() }
        link.inboundHandler = { [weak self] inbound in
            self?.receive(inbound)
        }
        link.reachabilityHandler = { [weak self] _ in
            self?.send(force: true)
            self?.protected.refresh()
        }
        protected.follow(store.snapshot)
        // Anything still unconfirmed (restored from disk) is sent again; the iPhone drops
        // duplicates by command ID.
        send(force: true)
        updateComplications()
    }

    /// A model on an in-memory store (previews, the prototype).
    convenience init(snapshot: TodaySnapshot, link: any WatchPhoneLink, calendar: Calendar = .autoupdatingCurrent) {
        self.init(store: .inMemory(snapshot: snapshot, calendar: calendar), link: link)
    }

    /// The snapshot, re-bucketed with this Watch's clock, with this Watch's changes applied.
    var content: WatchTodayContent {
        // Read the observed copies, so the view updates when any of them changes.
        _ = (snapshot, queue, storedDay, timeZoneID)
        return protected.isActive ? protected.content(over: store.content()) : store.content()
    }

    /// The lists next to Today (issue #97), as ``content``; `nil` when the iPhone sent none.
    var lists: WatchListsContent? {
        _ = (snapshot, queue, storedDay, timeZoneID)
        return protected.isActive ? protected.lists : store.lists()
    }

    /// ``lists`` for ``WatchRoute/valid(_:account:lists:)``: the open screens stay while an
    /// encrypted account's tasks are only not drawn.
    var routeLists: WatchListsContent? { protected.isActive ? protected.openLists : lists }

    /// The account's day on the Watch: it turns at the day start the iPhone sent, else at midnight.
    var day: CalendarDay { protected.day ?? storedDay }

    /// The account's day start; midnight without one.
    var dayStartMinutes: Int {
        (protected.isActive ? protected.dayStartMinutes : snapshot.dayStartMinutes) ?? 0
    }

    /// ``lists`` while they are still those of `scope`: a screen left open for a moment after a
    /// switch shows nothing of another account or workspace.
    func lists(in scope: WatchListScope) -> WatchListsContent? {
        lists.flatMap { WatchListScope(account: phoneAccount, lists: $0) == scope ? $0 : nil }
    }

    /// The row `route` shows now, in the list it was opened from.
    func row(for route: WatchTaskRoute) -> WatchTodayContent.Row? {
        guard route.account == phoneAccount else { return nil }
        guard let list = route.list else { return content.row(for: route.id) }
        return lists?.list(list)?.row(for: route.id)
    }

    /// Whether the iPhone is reachable right now (shown in the footer when it is not).
    var isPhoneReachable: Bool { link.isPhoneReachable }

    /// Whether the Watch takes new changes: not while the iPhone app is signed out
    /// (issue #149), nor while an encrypted account is out of reach. "+" and capture are hidden
    /// then.
    var acceptsChanges: Bool {
        _ = snapshot
        return protected.isActive ? protected.acceptsCapture : store.acceptsChanges
    }

    /// ``acceptsChanges`` for the New Task complication and control.
    var acceptsQuickCapture: Bool { protected.isActive ? protected.acceptsQuickCapture : acceptsChanges }

    /// The user read "2 changes not sent" (changes dropped at a sign-out or account switch).
    func dismissDiscarded() {
        store.dismissDiscarded()
        publish()
    }

    /// The user read the notice about changes that could not be read.
    func dismissUnreadable() {
        store.dismissUnreadable()
        publish()
    }

    /// Which account the iPhone app has open, for a capture that begins now.
    var phoneAccount: WatchPhoneAccount { snapshot.phoneAccount }

    /// The user agreed to add the tasks "Not assigned yet" to the account open on the iPhone.
    func assign(_ offer: WatchAssignmentOffer) {
        if store.assign(offer) {
            savedFeedback += 1
            send(force: true)
        } else {
            // Another account by now: the list shows what is on offer.
            publish()
        }
    }

    /// Deletes a task that is for no account yet.
    func deleteUnassigned(_ id: CommandID) {
        store.deleteUnassigned(id)
        publish()
    }

    var calendar: Calendar { store.calendar }

    /// - Parameter shown: the row the view had drawn. A snapshot can arrive between drawing and the
    ///   tap: a repeating task that moved on meanwhile keeps its ID, and its next occurrence was
    ///   not on screen, so nothing happens (issue #10).
    func setCompletion(of route: WatchTaskRoute, shown: WatchTodayContent.Row? = nil, to completed: Bool) {
        let row = row(for: route)
        if let shown, shown.item.occurrence != row?.item.occurrence { return }
        setCompletion(of: route.id, row: row, to: completed)
    }

    func complete(_ taskID: TaskID) {
        setCompletion(of: taskID, row: content.row(for: taskID), to: true)
    }

    /// The Complete button of a reminder notification, when watchOS hands it to the Watch
    /// app (issue #27): only a task this Watch shows open, of the account the notification
    /// names (issue #60), and of a repeating task only the occurrence of `due`, the date the
    /// notification names. `namesake` says which task it was about (issue #81).
    func completeFromReminder(
        _ taskID: TaskID, accountKey: String?, due: CalendarDay? = nil, namesake: String? = nil
    ) {
        guard store.completeFromReminder(taskID, accountKey: accountKey, due: due, namesake: namesake) else { return }
        send(force: true)
    }

    /// Whether a tapped notification of `accountKey` may show its task here (issue #60).
    func opensReminderTask(_ taskID: TaskID, accountKey: String?) -> Bool {
        store.opensReminderTask(taskID, accountKey: accountKey)
    }

    /// Undo of a completion ("Mark as not done").
    func uncomplete(_ taskID: TaskID) {
        setCompletion(of: taskID, row: content.row(for: taskID), to: false)
    }

    /// The rotor actions of the lists and the detail button report the local result here.
    private func setCompletion(of taskID: TaskID, row: WatchTodayContent.Row?, to isCompleted: Bool) {
        guard let row, row.isCompleted != isCompleted else { return }
        guard !protected.isActive else { return setProtectedCompletion(of: taskID, item: row.item, to: isCompleted) }
        let queued =
            isCompleted ? store.complete(taskID, shown: row.item) : store.uncomplete(taskID, shown: row.item)
        guard queued else { return }
        // The success haptic of an accepted completion, as for a dictated task.
        if isCompleted { savedFeedback += 1 }
        let savedLocally = store.isQueuePersisted
        send(force: true)
        announce(TaskActionFeedback.watchCompletion(
            title: row.item.title, isCompleted: isCompleted, isPersisted: savedLocally || store.isQueuePersisted,
            locale: TaskActionFeedback.appLocale))
    }

    /// A task of an encrypted account (issue #81): changed on the iPhone now or not at all, so
    /// success is only what the iPhone confirmed.
    private func setProtectedCompletion(of taskID: TaskID, item: TodaySnapshot.Item, to isCompleted: Bool) {
        guard let key = phoneAccount.key else { return }
        let shown = WatchCommand.Shown(item)
        let command: WatchCommand =
            isCompleted
            ? .complete(taskID, accountKey: key, shown: shown, namesake: item.namesake)
            : .uncomplete(taskID, accountKey: key, shown: shown, namesake: item.namesake)
        Task {
            let outcome = await protected.perform(command)
            // Another account by now: nothing to say about this one's task.
            guard phoneAccount.key == key else { return }
            switch outcome {
            case .stored:
                if isCompleted { savedFeedback += 1 }
                let text = TaskActionFeedback.completion(
                    title: item.title, isCompleted: isCompleted, locale: TaskActionFeedback.appLocale)
                announce(.success(text))
            case .refused, .notStored:
                failureFeedback += 1
                protected.failure = outcome == .refused ? .refused : .notSent
            }
        }
    }

    /// Adds a dictated task to the Inbox. Returns `false` and does nothing for a
    /// blank title.
    @discardableResult
    func addFromDictation(_ title: String) -> Bool {
        addFromDictation(WatchDictation(line: title))
    }

    /// What the dictated `text` says as a task (issue #350): its title, and the date and
    /// time its words name, read on the Watch. The review page shows it before saving.
    func dictation(_ text: String) -> WatchDictation {
        protected.isActive ? protected.dictation(text) : store.dictation(text)
    }

    /// Adds a reviewed dictation to the Inbox, with its date and time. Returns `false`
    /// and does nothing for a blank line, or when it could not be saved.
    @discardableResult
    func addFromDictation(_ dictation: WatchDictation) -> Bool {
        capture(dictation, startedFor: store.phoneAccount) == nil
    }

    /// Adds a reviewed dictation to the Inbox of the account open when the capture began, or
    /// keeps it "Not assigned yet" without one. Returns why not, when it was refused.
    ///
    /// The success haptic and the send follow only a task saved on the Watch (audit 3). When it
    /// cannot be saved (``WatchCaptureRefusal/notSaved``) nothing was queued or sent: the error
    /// haptic plays, VoiceOver says so, and the review page keeps the words to try again.
    func capture(_ dictation: WatchDictation, startedFor account: WatchPhoneAccount) -> WatchCaptureRefusal? {
        if let refusal = store.capture(dictation, startedFor: account) {
            if refusal == .notSaved {
                failureFeedback += 1
                announce(Self.notSavedAnnouncement)
            }
            publish()
            return refusal
        }
        savedFeedback += 1
        send(force: true)
        return nil
    }

    /// ``capture(_:startedFor:)`` for an encrypted account (issue #81): the iPhone stores the
    /// task at once, or the words stay on the review page and nowhere else.
    func captureProtected(_ dictation: WatchDictation, startedFor account: WatchPhoneAccount) async
        -> WatchCaptureRefusal?
    {
        let refusal = await protected.add(dictation, startedFor: account)
        switch refusal {
        case nil: savedFeedback += 1
        case .notSent?, .refused?: failureFeedback += 1
        default: break
        }
        return refusal
    }

    func endCapture() {
        store.endCapture()
        protected.endCapture()
    }

    /// Whether the app is in front decides whether an encrypted account's tasks may be here.
    func sceneChanged(to phase: ScenePhase) {
        protected.sceneChanged(to: phase)
    }

    /// What VoiceOver says when a dictated task could not be saved: what the review page shows.
    static var notSavedAnnouncement: ActionAnnouncement {
        let title = String(localized: "Not saved")
        let explanation = String(
            localized: "Try again or edit this draft. Closing may lose it.")
        return .failure("\(title). \(explanation)")
    }

    /// Notices a new day (the list re-buckets) and sends whatever the resend policy says
    /// is due. Call it periodically while the app runs and when it becomes active;
    /// returns how long to wait before the next call.
    @discardableResult
    func refresh() -> TimeInterval {
        store.refreshDay()
        send(force: false)
        return store.nextWake(isPhoneReachable: link.isPhoneReachable)
    }

    private func receive(_ inbound: WatchInbound) {
        let before = (
            account: store.phoneAccount, isWithheld: store.snapshot.isWithheld, isProtected: store.isProtected
        )
        let changed = store.receive(inbound)
        if store.phoneAccount != before.account || store.snapshot.isWithheld != before.isWithheld
            || store.isProtected != before.isProtected
        {
            // Nothing while the iPhone would not take it in.
            if !store.snapshot.isWithheld || store.isProtected { sendChanges(force: true) }
        }
        if changed, case let .ack(ack) = inbound, ack.stage == .failed || ack.stage == .rejected {
            failureFeedback += 1
        }
        publish()
    }

    /// Hands the open account's unsent changes to the link. An encrypted account's are not
    /// queued there, and what the link still has is taken back (``protected`` sends them).
    private func sendChanges(force: Bool) {
        guard !store.isProtected else {
            if force { link.cancelQueuedCommands() }
            return
        }
        if let delivery = store.delivery(isPhoneReachable: link.isPhoneReachable, force: force) {
            link.send(delivery)
        }
    }

    private func send(force: Bool) {
        sendChanges(force: force)
        if let request = store.takeSnapshotRequest(isPhoneReachable: link.isPhoneReachable) {
            link.requestSnapshot(request)
        }
        publish()
    }

    /// Copies the store's state into the observed properties (only what changed), and brings
    /// the complications up to date when what they show may have changed. Otherwise a write of
    /// the complications that failed is tried again (audit 6): ``refresh()`` publishes when the
    /// app becomes active and while it runs, and so does every message from the iPhone, also in
    /// the background. With nothing pending that costs nothing.
    private func publish() {
        var changed = false
        if snapshot != store.snapshot {
            // The complications show nothing of the lists next to Today: a change there alone
            // costs them no reload.
            changed = !snapshot.hasSameToday(as: store.snapshot) || snapshot.lists == store.snapshot.lists
            snapshot = store.snapshot
            protected.follow(snapshot)
        }
        if queue != store.queue {
            queue = store.queue
            changed = true
        }
        if updateNotice != store.updateNotice { updateNotice = store.updateNotice }
        // Travelling can change the forecast without changing the account day.
        let zone = store.calendar.timeZone.identifier
        if timeZoneID != zone {
            timeZoneID = zone
            changed = true
        }
        if storedDay != store.day {
            storedDay = store.day
            changed = true
        }
        if changed {
            updateComplications()
        } else {
            complications?.retryPendingWrite()
        }
    }

    private func updateComplications() {
        complications?.update(snapshot: store.snapshot, queue: store.queue, calendar: store.calendar)
    }
}
