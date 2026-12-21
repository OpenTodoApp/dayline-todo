import Foundation
import OpenTodoModel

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

        public init(
            today: AsyncStream<TodayAhead>, completedToday: AsyncStream<[TaskItem]>?,
            statusChanges: AsyncStream<Void>
        ) {
            self.today = today
            self.completedToday = completedToday
            self.statusChanges = statusChanges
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

    private let transport: any WatchTransport
    private let calendar: Calendar
    private let timing: PhoneWatchBridge.Timing
    private let sequence: WatchSnapshotSequence
    private let now: @Sendable () -> Date
    private var running: Task<Void, Never>?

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

    /// `account` is open: Watch messages go to its bridge from now on, and its Today goes to
    /// the Watch. A previous account's bridge is closed first.
    public func open(_ account: Account, feeds: Feeds) {
        closeBridge()
        let bridge = PhoneWatchBridge(
            transport: transport, storage: account.storage, port: account.port, accountKey: account.key,
            calendar: calendar, timing: timing, sequence: sequence, now: now)
        self.bridge = bridge
        state = .open(accountKey: account.key)
        running = Task {
            await bridge.run(
                today: feeds.today, completedToday: feeds.completedToday, statusChanges: feeds.statusChanges)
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
    public func withhold(accountKey: String) {
        if case let .withheld(key, _) = state, key == accountKey { return }
        closeBridge()
        let date = now()
        state = .withheld(accountKey: accountKey, since: date)
        publishWithheld(accountKey: accountKey, at: date)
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
        snapshot.order = sequence.next()
        guard let envelope = try? WatchEnvelope.snapshot(snapshot) else { return nil }
        let handoff = transport.updateLatest(envelope)
        if isRequested, transport.isReachable { transport.sendNow(envelope) }
        return handoff
    }

    private func closeBridge() {
        running?.cancel()
        running = nil
        bridge?.close()
        bridge = nil
    }

    @discardableResult
    private func publishSignedOut(at date: Date, isRequested: Bool = false) -> WatchHandoff? {
        var snapshot = TodaySnapshot.signedOut(at: date)
        snapshot.order = sequence.next()
        guard let envelope = try? WatchEnvelope.snapshot(snapshot) else { return nil }
        let handoff = transport.updateLatest(envelope)
        if isRequested, transport.isReachable { transport.sendNow(envelope) }
        return handoff
    }
}
