import Foundation
import OpenTodoModel
import Synchronization

/// The iPhone's side of the Watch link as the signed-in account changes (issue #149): one
/// ``PhoneWatchBridge`` per open account, and the signed-out state in between.
///
/// The app reports every change of the account (`AccountSession.onRepositoryChange`:
/// opened at sign-in, `nil` at sign-out and before another account opens, issue #123):
/// ``open(_:feeds:)`` and ``signOut()``. The Watch follows:
/// - **Sign-out.** The account's bridge is closed (nothing of it reaches the Watch any
///   more) and the signed-out snapshot goes out (``TodaySnapshot/signedOut(at:)``): the
///   Watch drops the account's Today and every change it kept, says "Signed out on
///   iPhone" and takes no new changes. Watch commands are not taken in meanwhile; a Watch
///   that still sends some is told again that the iPhone is signed out.
/// - **Another account.** Its bridge publishes snapshots with its own key
///   (``TodaySnapshot/accountKey``); the Watch drops what it kept for the previous key, and
///   the bridge never performs a command tagged with another key.
/// - **Withheld (issue #81).** The account is open, but its content may not reach the Watch
///   (``withhold(accountKey:)``): its bridge is closed and the withheld snapshot goes out
///   (``TodaySnapshot/withheld(at:accountKey:)``), with the account's key and no tasks. The
///   Watch keeps the changes it holds for the account and shows no Today; the iPhone takes
///   none of them in meanwhile and answers with the withheld snapshot again. Opening the
///   account again (``open(_:feeds:)``) publishes its Today and takes them in.
/// - **Encrypted (issue #81).** The account stays withheld, unlocked or not. With a
///   ``ProtectedWatchAccess/Port`` the withheld snapshot says so (``TodaySnapshot/isProtected``),
///   and a Watch app in front may ask for the tasks (``answer(_:with:)``) while the account is
///   unlocked. Nothing of them goes through the application context or a queued transfer.
///
/// **Several accounts (issue #60).** ``accountsChanged(enrolled:selected:)`` says which accounts
/// are signed in and which one the app shows. Every snapshot then names them
/// (``TodaySnapshot/enrolledAccountKeys``), and the Watch keeps the unsent changes of each of
/// them until its account is open again. On the way from one to another the Watch gets the
/// withheld snapshot of the selected one, not the signed-out one: no task shows, and nobody
/// signed out. An account that leaves the list is signed out for the Watch, open or not.
/// Without that call (`nil`) every closed account counts as signed out.
///
/// Both steps are synchronous on the main actor, in the order the app reports them, so the
/// latest application context always describes the account that is open now.
@MainActor
public final class PhoneWatchAccountLink {
    /// An open account, as its bridge needs it.
    public struct Account: Sendable {
        /// The account's opaque key on the wire (its random local ID): never the server
        /// address or the user name.
        public var key: String
        /// The account's ledger of Watch commands (in its data folder).
        public var storage: any WatchBridgeStorage
        /// The account's Repository.
        public var port: PhoneWatchBridge.Port

        public init(key: String, storage: any WatchBridgeStorage, port: PhoneWatchBridge.Port) {
            self.key = key
            self.storage = storage
            self.port = port
        }
    }

    /// The Repository's streams a bridge publishes from (``PhoneWatchBridge/run(today:completedToday:statusChanges:)``).
    public struct Feeds: Sendable {
        /// Today and the days after it (`Repository.todayAhead(days:)`).
        public var today: AsyncStream<TodayAhead>
        public var completedToday: AsyncStream<[TaskItem]>?
        public var statusChanges: AsyncStream<Void>
        /// The lists next to Today (issue #97); `nil`: the Watch shows Today only.
        public var lists: AsyncStream<WatchListSource>?

        public init(
            today: AsyncStream<TodayAhead>, completedToday: AsyncStream<[TaskItem]>?,
            statusChanges: AsyncStream<Void>, lists: AsyncStream<WatchListSource>? = nil
        ) {
            self.today = today
            self.completedToday = completedToday
            self.statusChanges = statusChanges
            self.lists = lists
        }
    }

    /// What the link is doing.
    public enum State: Hashable, Sendable {
        /// Not told about an account yet.
        case idle
        /// Serving the account with this key.
        case open(accountKey: String)
        /// The iPhone app is signed out, since this time.
        case signedOut(since: Date)
        /// The account with this key is open, but its content stays on the iPhone (issue
        /// #81), since this time.
        case withheld(accountKey: String, since: Date)
    }

    public private(set) var state: State = .idle
    /// The open account's bridge; `nil` while signed out.
    public private(set) var bridge: PhoneWatchBridge?
    /// The withheld account's answers to a Watch that asks; `nil` unless it is encrypted
    /// (``withhold(accountKey:protected:)``).
    public private(set) var protectedAccess: ProtectedWatchAccess?

    private let transport: any WatchTransport
    private let calendar: Calendar
    private let timing: PhoneWatchBridge.Timing
    private let sequence: WatchSnapshotSequence
    private let now: @Sendable () -> Date
    private var running: Task<Void, Never>?
    /// The accounts signed in, as last told; read by the bridge for every snapshot.
    private let enrolled = EnrolledAccounts()
    /// The account the app shows, open or not; one of ``enrolled``.
    private var selected: String?

    /// The keys of the accounts signed in, shared with the bridge's actor.
    private final class EnrolledAccounts: Sendable {
        private let state = Mutex<[String]?>(nil)
        var keys: [String]? { state.withLock { $0 } }

        /// Replaces the keys. `false` when they are the same.
        func replace(with keys: [String]) -> Bool {
            state.withLock { current in
                guard current != keys else { return false }
                current = keys
                return true
            }
        }
    }

    /// - Parameter sequence: the app's running numbers, shared by the snapshots of every
    ///   account and the signed-out one.
    public init(
        transport: any WatchTransport,
        calendar: Calendar = .autoupdatingCurrent,
        timing: PhoneWatchBridge.Timing = PhoneWatchBridge.Timing(),
        sequence: WatchSnapshotSequence = WatchSnapshotSequence(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.calendar = calendar
        self.timing = timing
        self.sequence = sequence
        self.now = now
    }

    /// The accounts signed in on the iPhone, and the one the app shows (issue #60). Call it with
    /// every change of either, before ``open(_:feeds:)`` and ``accountClosed()``:
    /// - before the first of those it is only noted;
    /// - the account served now is no longer `selected`, or no longer `enrolled`: its bridge
    ///   closes at once, and the Watch gets the withheld snapshot of the selected one, or the
    ///   signed-out one when none is;
    /// - only the other accounts changed: the current state goes out again, so the Watch drops
    ///   what it kept for one that was removed.
    ///
    /// - Parameters:
    ///   - enrolled: the opaque keys of all accounts signed in, ``Account/key``. Without those
    ///     whose removal has begun. Only when the list could be read: a list that is not known
    ///     must not be passed as empty, the Watch would drop everything.
    ///   - selected: the key of the account the app shows or is about to open; `nil` for none.
    ///     One that is not `enrolled` counts as none.
    public func accountsChanged(enrolled keys: [String], selected key: String?) {
        let keys = Set(keys).sorted()
        let hasChanged = enrolled.replace(with: keys)
        selected = key.flatMap { keys.contains($0) ? $0 : nil }
        switch state {
        case .idle:
            break
        case let .open(current) where current == selected:
            guard hasChanged, let bridge else { return }
            Task { await bridge.republish() }
        case let .withheld(current, since) where current == selected:
            if hasChanged { publishWithheld(accountKey: current, at: since) }
        case let .signedOut(since) where selected == nil:
            if hasChanged { publishSignedOut(at: since) }
        case .open, .withheld, .signedOut:
            closeAccount()
        }
    }

    /// The app closed the open account's repository, or starts without one. The Watch gets the
    /// withheld snapshot of the selected account (``accountsChanged(enrolled:selected:)``) while
    /// that one is still to open, and otherwise the signed-out one. Nothing more goes out when
    /// ``accountsChanged(enrolled:selected:)`` said so already.
    public func accountClosed() {
        if selected == nil, case .signedOut = state { return }
        closeAccount()
    }

    private func closeAccount() {
        if let selected { withhold(accountKey: selected) } else { signOut() }
    }

    /// `account` is open: Watch messages go to its bridge from now on, and its Today goes to
    /// the Watch. A previous account's bridge is closed first.
    public func open(_ account: Account, feeds: Feeds) {
        closeBridge()
        let bridge = PhoneWatchBridge(
            transport: transport, storage: account.storage, port: account.port, accountKey: account.key,
            calendar: calendar, timing: timing, sequence: sequence, enrolledAccounts: { [enrolled] in enrolled.keys },
            now: now)
        self.bridge = bridge
        state = .open(accountKey: account.key)
        running = Task {
            await bridge.run(
                today: feeds.today, completedToday: feeds.completedToday, statusChanges: feeds.statusChanges,
                lists: feeds.lists)
        }
    }

    /// The iPhone app is signed out (or about to open another account): the open account's
    /// bridge is closed, then the signed-out snapshot goes to the Watch.
    public func signOut() {
        closeBridge()
        let date = now()
        state = .signedOut(since: date)
        publishSignedOut(at: date)
        // After the signed-out snapshot, which the Watch takes as the newest of the old
        // series: the next snapshots start a series of their own.
        sequence.restart()
    }

    /// The account with `accountKey` stays open, but nothing of its content may reach the
    /// Watch now (issue #81): its bridge (or another account's) is closed, so nothing more
    /// is published or taken in, and the withheld snapshot replaces its Today on the Watch.
    /// Withholding the same account again changes nothing (``republish()`` sends it again).
    ///
    /// - Parameter port: for an open encrypted account, what a Watch app in front may ask for
    ///   (``answer(_:with:)``). A new one, or none, ends what the Watch got through the last.
    public func withhold(accountKey: String, protected port: ProtectedWatchAccess.Port? = nil) {
        if port == nil, protectedAccess == nil, case let .withheld(key, _) = state, key == accountKey { return }
        closeBridge()
        let date = now()
        state = .withheld(accountKey: accountKey, since: date)
        protectedAccess = port.map {
            ProtectedWatchAccess(accountKey: accountKey, port: $0, transport: transport, calendar: calendar, now: now)
        }
        publishWithheld(accountKey: accountKey, at: date)
    }

    /// Answers a Watch that asks for the tasks of an encrypted account (issue #81), as the reply
    /// to its message. `send` is called once, on the main actor; not at all for a message that
    /// is no such question.
    ///
    /// A message can start the app: while the account it names is still opening, this waits a
    /// few seconds for it. For any other account the answer is
    /// ``ProtectedWatchReply/Refusal/otherAccount``, and the current state goes out again, since
    /// the Watch does not have it.
    public func answer(_ envelope: WatchEnvelope, with send: @escaping @MainActor (WatchEnvelope) -> Void) async {
        guard case let .request(request) = envelope.protectedMessage else { return }
        let reply: @MainActor (ProtectedWatchReply) -> Void = { reply in
            // Without its content the reply still says what became of the change.
            let withoutContent = ProtectedWatchReply(request, refusal: .unavailable, outcome: reply.outcome)
            let answer =
                (try? WatchEnvelope.protected(.reply(reply)))
                ?? (try? WatchEnvelope.protected(.reply(withoutContent)))
            if let answer { send(answer) }
        }
        for _ in 0..<50 where protectedAccess == nil && mayOpen(request.accountKey) {
            do { try await timing.sleep(0.1) } catch { break }
        }
        if let protectedAccess, protectedAccess.accountKey == request.accountKey {
            await protectedAccess.answer(request, send: reply)
        } else if protectedAccess == nil, mayOpen(request.accountKey) {
            reply(ProtectedWatchReply(request, refusal: .checking))
        } else {
            reply(ProtectedWatchReply(request, refusal: .otherAccount))
            await republish()
        }
    }

    /// Whether the account with `key` can still open: nothing is known yet, or it is the one that
    /// is withheld until its data is there.
    private func mayOpen(_ key: String) -> Bool {
        switch state {
        case .idle: true
        case let .withheld(current, _): current == key
        case .open, .signedOut: false
        }
    }

    /// A message from the Watch. While signed out, commands are not taken in (the Watch
    /// keeps nothing for a signed-out iPhone) and the signed-out snapshot goes out again.
    /// While withheld, commands are not taken in either (the Watch keeps them for the
    /// account) and the withheld snapshot goes out again.
    public func receive(_ envelope: WatchEnvelope) async {
        switch state {
        case .open:
            await bridge?.receive(envelope)
        case let .withheld(accountKey, since):
            switch envelope.decode() {
            case .incompatible, .commands:
                publishWithheld(accountKey: accountKey, at: since)
            case .snapshotRequest:
                publishWithheld(accountKey: accountKey, at: since, isRequested: true)
            case .ack, .malformed, .snapshot:
                break
            }
        case let .signedOut(since):
            switch envelope.decode() {
            case .incompatible, .commands:
                publishSignedOut(at: since)
            case .snapshotRequest:
                publishSignedOut(at: since, isRequested: true)
            case .ack, .malformed, .snapshot:
                break
            }
        case .idle:
            break
        }
    }

    /// Sends the current state to the Watch again, even if unchanged: "Send Today Now", the
    /// session activated, another Watch paired or the Watch app installed.
    ///
    /// Returns what became of it (``PhoneWatchBridge/republish()``): only ``WatchHandoff/accepted``
    /// went to WatchConnectivity, so only then may Send Today Now say it was sent (audit G-9).
    /// `nil` when nothing went out now: no account yet, or no Today of the open one yet.
    @discardableResult
    public func republish() async -> WatchHandoff? {
        switch state {
        case .open: await bridge?.republish()
        case let .signedOut(since): publishSignedOut(at: since)
        case let .withheld(accountKey, since): publishWithheld(accountKey: accountKey, at: since)
        case .idle: nil
        }
    }

    /// When the open account's Today was last handed to WatchConnectivity; `nil` while
    /// signed out and before the first snapshot.
    public func todaySentAt() async -> Date? {
        await bridge?.lastSentAt
    }

    @discardableResult
    private func publishWithheld(accountKey: String, at date: Date, isRequested: Bool = false) -> WatchHandoff? {
        var snapshot = TodaySnapshot.withheld(at: date, accountKey: accountKey)
        snapshot.setProtected(protectedAccess != nil)
        snapshot.setEnrolledAccounts(enrolled.keys)
        snapshot.order = sequence.next()
        guard let envelope = try? WatchEnvelope.snapshot(snapshot) else { return nil }
        let handoff = transport.updateLatest(envelope)
        if isRequested, transport.isReachable { transport.sendNow(envelope) }
        return handoff
    }

    /// Ends what the Watch gets of the account served so far, encrypted or not.
    private func closeBridge() {
        protectedAccess?.close()
        protectedAccess = nil
        running?.cancel()
        running = nil
        bridge?.close()
        bridge = nil
    }

    @discardableResult
    private func publishSignedOut(at date: Date, isRequested: Bool = false) -> WatchHandoff? {
        var snapshot = TodaySnapshot.signedOut(at: date)
        snapshot.setEnrolledAccounts(enrolled.keys)
        snapshot.order = sequence.next()
        guard let envelope = try? WatchEnvelope.snapshot(snapshot) else { return nil }
        let handoff = transport.updateLatest(envelope)
        if isRequested, transport.isReachable { transport.sendNow(envelope) }
        return handoff
    }
}
