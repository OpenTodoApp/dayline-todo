import Foundation
import OpenTodoModel

/// The tasks of an encrypted account on the Watch (issue #81, docs/watch-lists.md, "Encrypted
/// accounts"): in memory, for a moment, while the user looks at them.
///
/// ``WatchTodayStore`` keeps an ordinary account's Today in a file. This type has no storage and
/// hands nothing to one: neither the file, nor the queue of changes, nor the complications ever
/// see what is here. It says what to ask the iPhone (``takeRequest(isPhoneReachable:)``) and
/// decides what an answer means:
///
/// - **Whose.** Only for the account the latest snapshot names as encrypted (``follow(_:)``), and
///   only the answer to a question still open. A late, repeated or unasked one is dropped.
/// - **How long.** ``ProtectedWatchReply/Content/validFor`` from the moment of asking, at most
///   ``maximumLifetime``, on a clock that neither a changed time nor sleep can stretch
///   (``expire()``). While the app is in front it asks again before that.
/// - **Cleared** at once, with every open question, when the iPhone is out of reach, locks the
///   account or opens another one, and when the app leaves the screen (``leaveScreen()``).
/// - **Changes** are sent when they are made or not at all. Nothing is queued: what the iPhone
///   did not confirm did not happen, and the user is told.
@MainActor
public final class ProtectedWatchStore {
    /// What the Watch shows for the account.
    public enum State: Hashable, Sendable {
        /// The open account is not encrypted: ``WatchTodayStore`` has its Today.
        case inactive
        /// Asked, or about to ask; nothing to show yet.
        case asking
        /// The tasks are here.
        case open
        case unavailable(Reason)
    }

    public enum Reason: Hashable, Sendable {
        case phoneNotReachable
        /// The iPhone has the account locked, or its sync is paused.
        case locked
        /// No answer in time, another account, or the tasks could not be read.
        case noAnswer
    }

    /// The longest an answer is shown, whatever the iPhone says.
    public static let maximumLifetime: TimeInterval = 60
    /// How old the tasks on screen get before the Watch asks again.
    static let renewalAge: TimeInterval = 30
    /// The first renewal after a change: the iPhone's lists may have been a moment behind.
    static let renewalAgeAfterChange: TimeInterval = 3
    /// How long a question stays open.
    static let answerLimit: TimeInterval = 20
    /// Before the Watch asks again without tasks to show.
    static let checkingDelay: TimeInterval = 3
    static let retryDelay: TimeInterval = 15
    /// The most dictated tasks listed as sent.
    static let maximumAddedCount = 10

    private struct Shown {
        var sessionID: String
        var snapshot: TodaySnapshot
        /// The question it answers.
        var number: Int
        var expiresAt: ContinuousClock.Instant
        var renewsAt: ContinuousClock.Instant
    }

    private struct Question {
        var number: Int
        var command: WatchCommand?
        /// `false` for a change that waited on the Watch: it shows as it did before.
        var isShown: Bool
        var askedAt: ContinuousClock.Instant
    }

    public private(set) var state: State = .inactive
    /// The encrypted account the iPhone has open; `nil` for any other state of the iPhone.
    public private(set) var accountKey: String?
    /// Whether the user has the app in front, wrist raised. Without it nothing is asked for.
    public private(set) var isInFront = false

    private var shown: Shown?
    private var questions: [String: Question] = [:]
    private var lastNumber = 0
    /// Tasks dictated for the account that the iPhone stored, for as long as its tasks show.
    private var added: [WatchCommand] = []
    /// When the Watch may ask again after an answer without tasks.
    private var asksAgainAt: ContinuousClock.Instant?
    /// The last dictated task that was not confirmed, for the next try (``capture(_:startedFor:)``).
    private var unsentCapture: (id: WatchCaptureID, dictation: WatchDictation)?

    private let calendar: Calendar
    private let now: () -> Date
    private let instant: () -> ContinuousClock.Instant

    /// - Parameter instant: the clock answers expire by: it goes on while the Watch sleeps, and
    ///   setting the time does not move it.
    public init(
        calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = { Date() },
        instant: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now }
    ) {
        self.calendar = calendar
        self.now = now
        self.instant = instant
    }

    public var isActive: Bool { accountKey != nil }

    // MARK: What the iPhone and the app say

    /// The latest snapshot from the iPhone. For another account than before, one that is not
    /// encrypted, or none, everything here goes.
    public func follow(_ snapshot: TodaySnapshot) {
        let key = snapshot.isProtected ? snapshot.accountKey : nil
        guard key != accountKey else { return }
        accountKey = key
        clear(key == nil ? .inactive : .asking)
    }

    /// Whether to ask (``isInFront``). With the wrist down the tasks stay in memory until their
    /// time is up, so they are there again when it is raised; the views do not draw them
    /// meanwhile.
    public func setInFront(_ inFront: Bool) {
        isInFront = inFront
    }

    /// The app went to the background: nothing stays, not even in memory.
    public func leaveScreen() {
        isInFront = false
        if isActive { clear(.asking) }
    }

    /// A notice from the iPhone (``ProtectedWatchNotice``).
    public func receive(_ notice: ProtectedWatchNotice) {
        guard notice.accountKey == accountKey else { return }
        switch notice.event {
        case .ended:
            clear(.unavailable(.locked))
            // Closed and opened again, or only locked: the next answer says.
            asksAgainAt = instant().advanced(by: .seconds(Self.checkingDelay))
        case .available:
            if shown == nil { askNow() }
        }
    }

    /// The user wants to try again, or something says that asking helps.
    public func askNow() {
        guard isActive, shown == nil else { return }
        asksAgainAt = nil
        state = .asking
    }

    /// Drops the tasks and every open question: an answer still on its way is not taken any more.
    private func clear(_ next: State) {
        shown = nil
        questions = [:]
        added = []
        asksAgainAt = nil
        state = next
    }

    // MARK: Asking

    /// The question to send now, or `nil`: the app is not in front, one is open already, or the
    /// tasks are new enough. Returning one counts as asking. An unreachable iPhone clears what
    /// is shown.
    public func takeRequest(isPhoneReachable: Bool) -> ProtectedWatchRequest? {
        expire()
        guard isActive else { return nil }
        guard isPhoneReachable else {
            if state != .unavailable(.phoneNotReachable) { clear(.unavailable(.phoneNotReachable)) }
            return nil
        }
        if state == .unavailable(.phoneNotReachable) { askNow() }
        guard isInFront, questions.isEmpty else { return nil }
        if let due = shown?.renewsAt ?? asksAgainAt, instant() < due { return nil }
        return ask(nil, isShown: true)
    }

    /// The question that makes a change: only while the tasks are shown, since it is for what
    /// they show. `nil` otherwise; the change is not kept.
    ///
    /// - Parameter isShown: whether the change shows on its row while it is on its way. Not for
    ///   one of ``WatchTodayStore/protectedBacklog``.
    public func takeRequest(
        for command: WatchCommand, isPhoneReachable: Bool, isShown: Bool = true
    ) -> ProtectedWatchRequest? {
        expire()
        guard isInFront, isPhoneReachable, shown != nil, command.accountKey == accountKey, command.fitsWireLimits
        else { return nil }
        return ask(command, isShown: isShown)
    }

    private func ask(_ command: WatchCommand?, isShown: Bool) -> ProtectedWatchRequest? {
        guard let accountKey else { return nil }
        lastNumber += 1
        let id = UUID().uuidString.lowercased()
        questions[id] = Question(number: lastNumber, command: command, isShown: isShown, askedAt: instant())
        return ProtectedWatchRequest(id: id, accountKey: accountKey, sessionID: shown?.sessionID, command: command)
    }

    /// What to do with a reviewed dictation.
    public enum Capture: Hashable, Sendable {
        /// Send this change (``takeRequest(for:isPhoneReachable:isShown:)``).
        case send(WatchCommand)
        case refused(WatchCaptureRefusal)
    }

    /// The change that adds a reviewed dictation to the Inbox of the account `account`, which was
    /// open when the user began. For no other: these words were spoken for an encrypted account,
    /// so they are not kept for later either, as an ordinary account's are.
    ///
    /// The same words again are the same task, under the same IDs: the iPhone may have stored
    /// them although its answer got lost. Edited words are another task.
    public func capture(_ dictation: WatchDictation, startedFor account: WatchPhoneAccount) -> Capture {
        guard let accountKey, account.key == accountKey else { return .refused(.notSent) }
        let draft = TaskDraft(title: dictation.line)
        guard draft.canSave else { return .refused(.blank) }
        guard WatchSchema.permitsTitle(draft.trimmedTitle) else { return .refused(.tooLong) }
        let id = unsentCapture.flatMap { $0.dictation == dictation ? $0.id : nil } ?? WatchCaptureID()
        unsentCapture = (id, dictation)
        return .send(
            .createFromDictation(
                title: draft.trimmedTitle, taskID: id.taskID, id: id.commandID, issuedAt: now(),
                accountKey: accountKey, recognised: dictation.recognised))
    }

    /// Capture closed, or its task is on the iPhone: the next one is a new task.
    public func endCapture() {
        unsentCapture = nil
    }

    /// Whether a change is on its way.
    public var isChanging: Bool { questions.values.contains { $0.command != nil } }

    // MARK: Answers

    /// Takes in the answer to an open question. Returns what became of its change:
    /// ``ProtectedWatchReply/Outcome/notStored`` also when the answer cannot be used, since then
    /// nobody confirmed it. `nil` for a question without a change.
    ///
    /// - Parameter reply: `nil` when none came: not sent, or not answered in time.
    @discardableResult
    public func receive(_ reply: ProtectedWatchReply?, to request: ProtectedWatchRequest)
        -> ProtectedWatchReply.Outcome?
    {
        let asked = questions.removeValue(forKey: request.id)
        let isAnswer = reply?.requestID == request.id && reply?.accountKey == request.accountKey
        let confirmed = isAnswer ? reply?.outcome : nil
        let outcome: ProtectedWatchReply.Outcome? = request.command == nil ? nil : confirmed ?? .notStored
        // Cleared meanwhile (locked, switched, out of reach, not in front): not shown any more.
        guard let question = asked, request.accountKey == accountKey else { return outcome }
        guard let reply, isAnswer else {
            // The tasks on screen stay until their time is up. What became of a change is asked soon.
            noteWithoutTasks(.noAnswer, after: request.command == nil ? Self.retryDelay : Self.checkingDelay)
            return outcome
        }
        // One asked later was answered already.
        guard question.number > (shown?.number ?? 0) else { return outcome }
        if let content = reply.content, content.snapshot.accountKey == accountKey {
            show(content, for: question, isAfterChange: outcome == .stored)
        } else {
            refuse(reply.refusal ?? .unavailable)
        }
        if shown != nil, outcome == .stored, question.isShown, let command = question.command,
            command.kind == .createFromDictation
        {
            added = (added.filter { $0.taskID != command.taskID } + [command]).suffix(Self.maximumAddedCount)
        }
        return outcome
    }

    private func show(_ content: ProtectedWatchReply.Content, for question: Question, isAfterChange: Bool) {
        let lifetime = min(max(content.validFor, 0), Self.maximumLifetime)
        let expiresAt = question.askedAt.advanced(by: .seconds(lifetime))
        guard instant() < expiresAt else { return noteWithoutTasks(.noAnswer, after: Self.retryDelay) }
        if let shown, shown.sessionID != content.sessionID { added = [] }
        let renewal =
            isAfterChange
            ? instant().advanced(by: .seconds(Self.renewalAgeAfterChange))
            : question.askedAt.advanced(by: .seconds(Self.renewalAge))
        shown = Shown(
            sessionID: content.sessionID, snapshot: content.snapshot, number: question.number, expiresAt: expiresAt,
            renewsAt: min(renewal, expiresAt))
        asksAgainAt = nil
        state = .open
    }

    private func refuse(_ refusal: ProtectedWatchReply.Refusal) {
        // Changes on their way are answered on their own; their rows are gone with the tasks.
        shown = nil
        added = []
        switch refusal {
        case .ended:
            asksAgainAt = nil
            state = .asking
        case .checking:
            noteWithoutTasks(nil, after: Self.checkingDelay)
        case .locked:
            noteWithoutTasks(.locked, after: Self.retryDelay)
        case .otherAccount, .unavailable:
            noteWithoutTasks(.noAnswer, after: Self.retryDelay)
        }
    }

    /// - Parameter reason: `nil` while an answer is still to be expected.
    private func noteWithoutTasks(_ reason: Reason?, after delay: TimeInterval) {
        let next = instant().advanced(by: .seconds(delay))
        guard shown == nil else {
            shown?.renewsAt = next
            return
        }
        asksAgainAt = next
        state = reason.map(State.unavailable) ?? .asking
    }

    // MARK: Time

    /// Drops what may not be shown any more, and questions nobody answered. Returns `true` when
    /// the tasks went.
    @discardableResult
    public func expire() -> Bool {
        let time = instant()
        let limit = Duration.seconds(Self.answerLimit)
        questions = questions.filter { $0.value.askedAt.duration(to: time) < limit }
        guard let expiresAt = shown?.expiresAt, time >= expiresAt else { return false }
        shown = nil
        added = []
        asksAgainAt = nil
        state = .asking
        return true
    }

    /// How long until ``takeRequest(isPhoneReachable:)`` has something to do; `nil` when only an
    /// event can change anything.
    public func nextWake() -> Duration? {
        guard isActive else { return nil }
        let time = instant()
        var due: [ContinuousClock.Instant] = questions.values.map {
            $0.askedAt.advanced(by: .seconds(Self.answerLimit))
        }
        if let shown {
            due.append(shown.expiresAt)
            if isInFront, questions.isEmpty { due.append(shown.renewsAt) }
        } else if isInFront, questions.isEmpty, state != .unavailable(.phoneNotReachable) {
            due.append(asksAgainAt ?? time)
        }
        return due.min().map { max(.milliseconds(50), time.duration(to: $0)) }
    }

    // MARK: Reading

    /// The account's day start; `nil` before the first answer, and when the iPhone sent none.
    public var dayStartMinutes: Int? { shown?.snapshot.dayStartMinutes }

    /// The account's day, while its tasks are shown.
    public var day: CalendarDay? { shown?.snapshot.accountDay(now(), in: calendar) }

    /// What the dictated `text` says as a task, on the account's day
    /// (``WatchTodayStore/dictation(_:)``).
    public func dictation(_ text: String) -> WatchDictation {
        WatchDictation(text, now: now(), calendar: calendar, dayStartMinutes: dayStartMinutes ?? 0)
    }

    /// The Today screen: `stored`, what ``WatchTodayStore`` shows for the withheld account, with
    /// the tasks in place of its empty Today while they are here. Its notices and the tasks "Not
    /// assigned yet", which are of no account, stay. Tasks dictated for the account before it was
    /// encrypted show only together with its other tasks.
    public func content(over stored: WatchTodayContent) -> WatchTodayContent {
        guard let shown else {
            var content = stored
            content.addedToInbox = []
            return content
        }
        let date = now()
        var content = WatchTodayContent(
            snapshot: shown.snapshot.rebucketed(now: date, calendar: calendar), queue: queue,
            freshness: shown.snapshot.freshness(now: date, calendar: calendar), now: date, calendar: calendar)
        content.addedToInbox = stored.addedToInbox + content.addedToInbox
        content.unassigned = stored.unassigned
        content.assignmentOffer = stored.assignmentOffer
        content.discarded = stored.discarded
        content.hasUnreadableChanges = stored.hasUnreadableChanges
        return content
    }

    /// The lists next to Today; `nil` while the tasks are not here.
    public func lists() -> WatchListsContent? {
        shown.flatMap { WatchListsContent(snapshot: $0.snapshot, queue: queue, now: now(), calendar: calendar) }
    }

    /// The changes over the tasks, as the rows show them: on their way ("Waiting to sync"), and
    /// tasks the iPhone stored ("Sent to iPhone"). Made for each reading, never kept.
    private var queue: WatchCommandQueue {
        let sent = added.map { WatchCommandQueue.Change(command: $0, state: .sentToPhone) }
        let onTheWay = questions.values.filter(\.isShown).sorted { $0.number < $1.number }
            .compactMap(\.command)
            .map { WatchCommandQueue.Change(command: $0, state: .notSynced) }
        return WatchCommandQueue(changes: sent + onTheWay)
    }
}
