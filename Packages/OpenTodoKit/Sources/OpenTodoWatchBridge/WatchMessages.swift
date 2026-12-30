import Foundation
import OpenTodoModel

// Messages shared by the iPhone app and the Watch app (docs/architecture.md, "Watch").
// Every message travels inside a versioned ``WatchEnvelope`` (WatchSchema.swift); the
// WatchConnectivity calls themselves live in the apps (App/iOS/WatchLink, Watch/Connectivity).
//
// | Direction      | Mechanism                                       | Message                       |
// |----------------|-------------------------------------------------|-------------------------------|
// | iPhone → Watch | updateApplicationContext (latest wins)          | TodaySnapshot                 |
// | Watch → iPhone | transferUserInfo, plus sendMessage if reachable | WatchCommandBatch (in order)  |
// | iPhone → Watch | transferUserInfo, plus sendMessage if reachable | Ack                           |
// | Watch → iPhone | sendMessage if reachable                        | WatchSnapshotRequest          |
//
// The tasks of an encrypted account use none of these: ProtectedWatchMessages.swift.

/// The latest Today list for the Watch. Kept small: application context has a size
/// limit, so the item count is capped and only the fields the Watch shows are sent.
///
/// Contents: the open Overdue and Today tasks (built on the iPhone, ``Item/isOverdue``
/// from the iPhone's clock), followed by Today's tasks *completed today* with
/// ``Item/isCompleted`` set, so a completed row stays visible instead of vanishing:
/// completions made on the Watch, the iPhone or the Mac (the Repository's "completed
/// today" query, issue #75), the most recent ones when there are more than fit.
///
/// The Watch re-buckets with its own clock (``rebucketed(now:calendar:)``), so a
/// snapshot from before the day turned shows yesterday's Today tasks as overdue. The day
/// turns at the account's day start (``dayStartMinutes``), as on the iPhone.
///
/// The days after it: ``ahead`` holds the tasks that join Today on each of the next days,
/// complete up to ``coveredThrough``, so the list stays right while the iPhone app does not
/// run. Past that day it can only say how old it is (``freshness(now:calendar:)``).
///
/// Which of two snapshots is newer is decided by ``order``, not by the iPhone's clock, which
/// can be corrected backwards; across two series by the clock (``supersedes(_:now:)``).
///
/// The account (issue #149): ``accountKey`` names the account the snapshot is from, and a
/// snapshot with ``signedOut`` says the iPhone app is signed out (``signedOut(at:)``). The
/// Watch drops what it kept for another account when either arrives, unless
/// ``enrolledAccountKeys`` says that account is still signed in on the iPhone: its unsent
/// changes then wait, unseen, until it is open again
/// (``WatchCommandQueue/discardChanges(notFor:enrolled:now:)``).
///
/// Fields added after the first release (``appliedCommandIDs``, ``dayStartMinutes``,
/// ``accountKey``, ``enrolledAccountKeys``, ``signedOut``, ``withheld``, ``protected``, ``ahead``, ``coveredThrough``, ``order``,
/// ``lists``, ``Item/deadline``,
/// ``Item/completedAt``, ``Item/priority``, ``Item/isEvening``, ``Item/start``, ``Item/isRepeating``,
/// ``Item/namesake``) are optional on the wire: an older Watch ignores
/// their keys, and a newer Watch reads a missing key from an older iPhone as `nil`
/// (``WatchSchema``).
public struct TodaySnapshot: Hashable, Sendable, Codable {
    /// The most items a snapshot carries, completed ones included.
    public static let maximumItemCount = 50
    /// The most completed items a snapshot carries.
    public static let maximumCompletedItemCount = 10
    /// The most items of the days after today a snapshot carries (``ahead``).
    public static let maximumAheadItemCount = 50

    /// When the iPhone built this snapshot ("Updated 14:02" on the Watch).
    public var generatedAt: Date
    /// Open overdue items first, then today's, then completed ones; at most
    /// ``maximumItemCount``.
    public var items: [Item]
    /// How many open tasks Today had in total, including those cut off.
    public var totalCount: Int
    /// IDs of Watch commands the iPhone had applied when it built this snapshot (the
    /// most recent ones, at most ``maximumAppliedCommandCount``). The Watch stops
    /// overlaying its own copy of those changes: the snapshot shows their effect, and
    /// anything changed on the iPhone since. Optional on the wire.
    public var appliedCommandIDs: [CommandID]

    /// The most applied command IDs a snapshot carries.
    public static let maximumAppliedCommandCount = 50

    /// The account's day start (`user_prefs.day_start`) in minutes after midnight
    /// (0…360), as the iPhone applies it to its Today list
    /// (`UserPreferences.dayStartMinutes`): a time before it still belongs to the previous
    /// day. `nil` means midnight, which is what an iPhone app from before issue #113
    /// sends (optional on the wire). A value outside 0…360 is read as `nil`.
    public var dayStartMinutes: Int?

    /// The latest day start a snapshot accepts: 06:00, the latest `user_prefs.day_start`.
    public static let maximumDayStartMinutes = 6 * 60

    /// The account the snapshot is from (issue #149): an opaque key the iPhone app uses for
    /// the signed-in account (its random local account ID), never the server address or
    /// the user name. The Watch tags the changes it makes with it, so the iPhone never
    /// applies them to another account. `nil` from an iPhone app from before issue #149,
    /// and in ``signedOut(at:)`` (optional on the wire). An empty key is read as `nil`.
    public var accountKey: String?

    /// The accounts signed in on the iPhone, open or not (issue #60): the same opaque keys as
    /// ``accountKey``, sorted, and nothing else about them. The Watch keeps the unsent changes
    /// of these accounts while another one is open or none is, and drops those of every other
    /// account. Empty: no account is left. `nil` when the iPhone did not say (an app from
    /// before issue #60) or the value cannot be read: the Watch then keeps nothing for an
    /// account that is not open, as before. Set with ``setEnrolledAccounts(_:)``.
    public private(set) var enrolledAccountKeys: [String]?

    /// The most account keys a snapshot carries.
    static let maximumEnrolledAccountCount = 128

    /// `true` when the iPhone app is signed out (``signedOut(at:)``, issue #149): the Watch
    /// shows "Signed out on iPhone", drops the changes it kept (but for the accounts of
    /// ``enrolledAccountKeys``) and takes no new ones.
    /// Encoded only when `true`; missing means signed in, or an older iPhone app.
    public var signedOut: Bool?

    /// `true` while an account is open on the iPhone whose content may not reach the Watch
    /// (issue #81, ``withheld(at:accountKey:)``): locked, not known yet, or encrypted
    /// without an export grant. The snapshot names the account (so the Watch keeps the
    /// changes it holds for it) but carries no tasks and no count; the iPhone takes no
    /// change in meanwhile. Encoded only when `true`; an older Watch shows an empty Today.
    public var withheld: Bool?

    /// `true` in a ``withheld`` snapshot of an encrypted account whose tasks the Watch may ask
    /// for while it is in front (``ProtectedWatchRequest``, issue #81). The Watch keeps nothing of
    /// that account: no tasks, and no change made for it. Encoded only when `true`; an older
    /// Watch ignores it, and without it a Watch never asks. Set with ``setProtected(_:)``.
    public private(set) var protected: Bool?

    /// The open tasks that join Today on a day after the snapshot's, each on its first day,
    /// earliest day first. Kept apart from ``items`` so an older Watch, which knows only
    /// those, shows and counts what it always did. `nil` when there are none, and from an
    /// older iPhone app (optional on the wire).
    public var ahead: [Day]?

    /// The last day this snapshot has every task for. `nil` from an older iPhone app: only
    /// the day it was built on. Tasks left out for size move it back, so a short list is
    /// never taken for a complete one.
    public var coveredThrough: CalendarDay?

    /// Where this snapshot stands among the iPhone's snapshots; `nil` from an older iPhone
    /// app (optional on the wire).
    public var order: Order?

    /// The Inbox, the next seven days and the favorite projects (issue #97, ``WatchLists``).
    /// `nil` from an older iPhone app, while the iPhone does not know them yet, and always
    /// without an open account whose content may reach the Watch (optional on the wire). Set
    /// with ``setLists(_:)``.
    public internal(set) var lists: WatchLists?

    /// The tasks that join Today on one day.
    public struct Day: Hashable, Sendable, Codable {
        public var day: CalendarDay
        public var items: [Item]

        public init(day: CalendarDay, items: [Item]) {
            self.day = day
            self.items = items
        }
    }

    /// The iPhone's running number of a snapshot (``WatchSnapshotSequence``).
    public struct Order: Hashable, Sendable, Codable {
        /// One run of numbers: a new random one when the iPhone could not continue its
        /// count (a new installation). Numbers of different series are not comparable.
        public var series: String
        public var number: Int

        public init(series: String, number: Int) {
            self.series = series
            self.number = number
        }
    }

    public init(
        generatedAt: Date, items: [Item], totalCount: Int? = nil, appliedCommandIDs: [CommandID] = [],
        dayStartMinutes: Int? = nil, accountKey: String? = nil, signedOut: Bool = false, ahead: [Day] = [],
        coveredThrough: CalendarDay? = nil, order: Order? = nil, withheld: Bool = false
    ) {
        self.generatedAt = generatedAt
        self.items = Array(items.prefix(Self.maximumItemCount))
        let openCount = self.items.count { !$0.isCompleted }
        self.totalCount = max(totalCount ?? openCount, openCount)
        self.appliedCommandIDs = Array(appliedCommandIDs.suffix(Self.maximumAppliedCommandCount))
        self.dayStartMinutes = dayStartMinutes.flatMap {
            (0...Self.maximumDayStartMinutes).contains($0) ? $0 : nil
        }
        self.accountKey = accountKey.flatMap { $0.isEmpty ? nil : $0 }
        self.signedOut = signedOut ? true : nil
        self.withheld = withheld && !signedOut ? true : nil
        self.ahead = ahead.isEmpty ? nil : ahead
        self.coveredThrough = coveredThrough
        self.order = order
        while (self.ahead ?? []).reduce(0, { $0 + $1.items.count }) > Self.maximumAheadItemCount {
            dropLastAheadItem()
        }
    }

    /// Names the accounts signed in on the iPhone (``enrolledAccountKeys``). The open account
    /// is always one of them; keys that no command could carry are left out.
    public mutating func setEnrolledAccounts(_ keys: [String]?) {
        guard let keys else {
            enrolledAccountKeys = nil
            return
        }
        let usable = Set(keys).filter { !$0.isEmpty && $0.utf8.count <= WatchSchema.maximumIdentifierBytes }
        var kept = Set(usable.sorted().prefix(Self.maximumEnrolledAccountCount))
        if let accountKey { kept.insert(accountKey) }
        enrolledAccountKeys = kept.sorted()
    }

    /// Adds the lists next to Today. A snapshot that names no account, is signed out or withheld
    /// never carries any.
    public mutating func setLists(_ lists: WatchLists?) {
        self.lists = accountKey == nil || isSignedOut || isWithheld ? nil : lists
    }

    /// Marks a ``withheld`` snapshot as an encrypted account's (``protected``). Any other one
    /// never is.
    public mutating func setProtected(_ isProtected: Bool) {
        protected = isProtected && isWithheld && accountKey != nil ? true : nil
    }

    /// Names in every row of `namesakes` which task it shows (``Item/namesake``). A row that is
    /// older or newer than them stays without: a change made on it is refused then.
    public mutating func setNamesakes(_ namesakes: [TaskID: TaskNamesake]) {
        guard !namesakes.isEmpty else { return }
        for index in items.indices { items[index].setNamesake(from: namesakes) }
        ahead = ahead?.map { day in
            var day = day
            for index in day.items.indices { day.items[index].setNamesake(from: namesakes) }
            return day
        }
        lists?.setNamesakes(namesakes)
    }

    /// Leaves out the last task of the last day ahead; the snapshot is then complete only up
    /// to the day before it. `false` when there is none.
    @discardableResult
    mutating func dropLastAheadItem() -> Bool {
        guard var days = ahead, var last = days.popLast() else { return false }
        if last.items.popLast() != nil {
            let complete = last.day.adding(days: -1)
            coveredThrough = coveredThrough.map { min($0, complete) }
        }
        if !last.items.isEmpty { days.append(last) }
        ahead = days.isEmpty ? nil : days
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, items, totalCount, appliedCommandIDs, dayStartMinutes, accountKey, signedOut
        case ahead, coveredThrough, order, withheld, protected, enrolledAccountKeys, lists
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            items: try container.decode([Item].self, forKey: .items),
            totalCount: try container.decode(Int.self, forKey: .totalCount),
            appliedCommandIDs: try container.decodeIfPresent([CommandID].self, forKey: .appliedCommandIDs) ?? [],
            dayStartMinutes: try container.decodeIfPresent(Int.self, forKey: .dayStartMinutes),
            accountKey: try container.decodeIfPresent(String.self, forKey: .accountKey),
            signedOut: try container.decodeIfPresent(Bool.self, forKey: .signedOut) ?? false,
            ahead: try container.decodeIfPresent([Day].self, forKey: .ahead) ?? [],
            coveredThrough: try container.decodeIfPresent(CalendarDay.self, forKey: .coveredThrough),
            order: try container.decodeIfPresent(Order.self, forKey: .order),
            withheld: try container.decodeIfPresent(Bool.self, forKey: .withheld) ?? false
        )
        setProtected(try container.decodeIfPresent(Bool.self, forKey: .protected) ?? false)
        // One this build cannot read counts as not said: nothing is kept for a closed account.
        setEnrolledAccounts((try? container.decodeIfPresent([String].self, forKey: .enrolledAccountKeys)) ?? nil)
        // Lists this build cannot read never cost it Today.
        setLists((try? container.decodeIfPresent(WatchLists.self, forKey: .lists)) ?? nil)
    }

    /// A snapshot of the iPhone's Today buckets, plus `completed` items (at most
    /// ``maximumCompletedItemCount``; the rest of the room goes to open tasks). The tasks
    /// of ``TodayBuckets/evening``, and the overdue ones that can return there, are marked
    /// ``Item/isEvening``.
    public init(
        generatedAt: Date, buckets: TodayBuckets, completed: [Item] = [], appliedCommandIDs: [CommandID] = [],
        dayStartMinutes: Int? = nil, accountKey: String? = nil, ahead: [Day] = [], coveredThrough: CalendarDay? = nil
    ) {
        let done = completed.prefix(Self.maximumCompletedItemCount).map { item in
            var item = item
            item.isCompleted = true
            return item
        }
        let open = Self.items(of: buckets)
        let items = Array(open.prefix(Self.maximumItemCount - done.count)) + done
        self.init(
            generatedAt: generatedAt, items: items, totalCount: buckets.count, appliedCommandIDs: appliedCommandIDs,
            dayStartMinutes: dayStartMinutes, accountKey: accountKey, ahead: ahead, coveredThrough: coveredThrough)
    }

    /// A snapshot of Today at `now` and of the days after it (``TodayAhead``): the buckets,
    /// what joins on each day, and how far that reaches.
    public init(
        at now: Date, ahead: TodayAhead, calendar: Calendar, completed: [Item] = [],
        appliedCommandIDs: [CommandID] = [], dayStartMinutes: Int? = nil, accountKey: String? = nil
    ) {
        // One account day for Today and the days after it (``DayContext``).
        let context = DayContext(at: now, calendar: calendar, dayStartMinutes: dayStartMinutes ?? 0)
        let accountNow = context.accountTime(now)
        self.init(
            generatedAt: now, buckets: ahead.buckets(now: accountNow, calendar: calendar), completed: completed,
            appliedCommandIDs: appliedCommandIDs, dayStartMinutes: dayStartMinutes, accountKey: accountKey,
            ahead: ahead.joining(after: accountNow, calendar: calendar).map {
                Day(day: $0.day, items: Self.items(of: $0.buckets))
            },
            coveredThrough: ahead.through)
    }

    /// The rows of `buckets` in display order, the evening tasks marked (``Item/isEvening``).
    private static func items(of buckets: TodayBuckets) -> [Item] {
        buckets.overdue.map { Item($0, isOverdue: true) }
            + buckets.today.map { Item($0, isOverdue: false) }
            + buckets.evening.map { Item($0, isOverdue: false, isEvening: true) }
    }

    /// The snapshot of a Watch that has never heard from the iPhone.
    public static let none = TodaySnapshot(generatedAt: .distantPast, items: [])

    /// What the iPhone app sends while it is signed out (issue #149): no tasks, no account,
    /// ``signedOut``. A newer Watch shows "Signed out on iPhone" and drops the previous
    /// account's changes; an older Watch shows an empty Today instead of the previous
    /// account's list.
    public static func signedOut(at date: Date) -> TodaySnapshot {
        TodaySnapshot(generatedAt: date, items: [], signedOut: true)
    }

    /// What the iPhone app sends while the open account's content may not reach the Watch
    /// (issue #81): the account's key, no tasks, no count, ``withheld``. The Watch keeps the
    /// changes it holds for the account and shows neither tasks nor an "Updated" time.
    public static func withheld(at date: Date, accountKey: String) -> TodaySnapshot {
        TodaySnapshot(generatedAt: date, items: [], accountKey: accountKey, withheld: true)
    }

    /// `true` for ``none``: no snapshot from the iPhone has arrived yet.
    public var isPlaceholder: Bool { generatedAt == .distantPast && items.isEmpty && !isSignedOut && !isWithheld }

    /// `true` when the iPhone app is signed out (``signedOut``).
    public var isSignedOut: Bool { signedOut ?? false }

    /// `true` while the iPhone app withholds the open account's content (``withheld``).
    public var isWithheld: Bool { withheld ?? false }

    /// `true` for the withheld snapshot of an encrypted account the Watch may ask about
    /// (``protected``).
    public var isProtected: Bool { protected ?? false }

    /// Which account the iPhone app had open when it built this snapshot.
    public var phoneAccount: WatchPhoneAccount {
        if isSignedOut { return .signedOut }
        if let accountKey { return .account(accountKey) }
        return .unknown
    }

    /// How many open items the snapshot carries.
    public var openItemCount: Int { items.count { !$0.isCompleted } }

    /// Open Today tasks that did not fit ("12 more on iPhone").
    public var hiddenCount: Int { max(0, totalCount - openItemCount) }

    /// `true` when some of Today's tasks did not fit.
    public var isTruncated: Bool { hiddenCount > 0 }

    /// `true` when two snapshots show the same thing (only ``generatedAt`` and ``order`` may
    /// differ).
    public func hasSameContent(as other: TodaySnapshot) -> Bool {
        hasSameToday(as: other) && lists == other.lists
    }

    /// ``hasSameContent(as:)`` but for the ``lists``, which the complications do not show.
    public func hasSameToday(as other: TodaySnapshot) -> Bool {
        items == other.items && totalCount == other.totalCount && appliedCommandIDs == other.appliedCommandIDs
            && dayStartMinutes == other.dayStartMinutes && accountKey == other.accountKey
            && signedOut == other.signedOut && ahead == other.ahead && coveredThrough == other.coveredThrough
            && withheld == other.withheld && protected == other.protected
            && enrolledAccountKeys == other.enrolledAccountKeys
    }

    /// How far a snapshot's build time may lie ahead of the Watch's clock before the Watch
    /// takes it for a time the iPhone's clock was wrong (``supersedes(_:now:)``).
    public static let clockTolerance: TimeInterval = 5 * 60

    /// Whether this snapshot replaces `current` on the Watch at `now` (the Watch's clock).
    ///
    /// - Within one ``Order/series`` the higher number is the newer one, whatever the
    ///   iPhone's clock said when each was built.
    /// - Numbers of different series cannot be compared: the iPhone starts a new series when
    ///   it could not continue its count, and a series it left can still deliver late (a
    ///   queued message, the application context replayed at activation). Such a snapshot,
    ///   the first one with an order (an iPhone app that starts counting) and one without
    ///   (an older iPhone app) are taken only when built no earlier than `current` by the
    ///   iPhone's clock, so the Watch never falls back to an older Today (audit G-6).
    /// - One exception for a numbered snapshot: `current` was built more than
    ///   ``clockTolerance`` after `now`. The iPhone's clock was ahead then and has been
    ///   corrected since; waiting for it to catch up would keep the Watch on that snapshot.
    public func supersedes(_ current: TodaySnapshot, now: Date) -> Bool {
        if let order, let held = current.order, held.series == order.series {
            return order.number > held.number
        }
        if generatedAt >= current.generatedAt { return self != current }
        return order != nil && current.generatedAt.timeIntervalSince(now) > Self.clockTolerance
    }

    /// How far a snapshot can be trusted at a later time.
    public enum Freshness: Hashable, Sendable {
        /// Built on the account's current day.
        case current
        /// Built on an earlier day, but it covers today: the tasks are those the iPhone knew
        /// of then.
        case earlierDay
        /// Today is past what it covers: tasks of today can be missing.
        case outdated
    }

    /// ``Freshness`` at `now` in `calendar`, by the account's days. A snapshot without data of
    /// its own (``none``, signed out) is never old.
    public func freshness(now: Date, calendar: Calendar) -> Freshness {
        guard !isPlaceholder, !isSignedOut, !isWithheld else { return .current }
        let context = dayContext(at: now, in: calendar)
        let (built, today) = (context.day(of: generatedAt), context.today)
        guard today > built else { return .current }
        return today <= (coveredThrough ?? built) ? .earlierDay : .outdated
    }

    // MARK: The account's day

    /// The day start the snapshot carries as the shared rule (``DayStart``; `nil` is
    /// midnight), the rule of the iPhone's Today list (`LiveRepository`).
    public var dayStart: DayStart { DayStart(minutes: dayStartMinutes ?? 0) }

    /// The account's day at `date` in `calendar` by the day start the snapshot carries
    /// (``DayContext``): what the Watch, its complications and the widgets read today, the
    /// day's start and the next one from.
    public func dayContext(at date: Date, in calendar: Calendar) -> DayContext {
        DayContext(at: date, calendar: calendar, dayStart: dayStart)
    }

    /// `date` moved back by the day start on the wall clock (``DayStart/accountTime(_:in:)``):
    /// an instant whose calendar day in `calendar` is the account's day at `date`. With
    /// 04:30, 02:00 on Thursday still belongs to Wednesday.
    public func accountTime(_ date: Date, in calendar: Calendar) -> Date {
        dayStart.accountTime(date, in: calendar)
    }

    /// The account's day at `date` in `calendar` (``DayStart/day(of:in:)``).
    public func accountDay(_ date: Date, in calendar: Calendar) -> CalendarDay {
        dayStart.day(of: date, in: calendar)
    }

    /// When the account's `day` begins: `day` at the day start on the wall clock.
    public func start(of day: CalendarDay, in calendar: Calendar) -> Date? {
        dayStart.start(of: day, in: calendar)
    }

    /// This snapshot as the Watch shows it at `now` in `calendar`, on the account's day (it
    /// turns at ``dayStartMinutes``, at midnight without one):
    /// - overdue is recomputed from each due date and deadline, so once the day turned
    ///   yesterday's Today tasks move to Overdue;
    /// - the tasks of ``ahead`` whose day has come join the list, after the others; those still
    ///   to come stay in ``ahead``;
    /// - open tasks that are not due by today are dropped (only possible after a
    ///   time-zone change);
    /// - completed tasks are kept only on the day they were completed;
    /// - ``Item/isEvening`` and ``Item/priority`` are kept. An evening task that became
    ///   overdue is listed under Overdue, as on the iPhone ("A task in Earlier stays in
    ///   Earlier"), and one that was overdue only by its deadline is in This Evening on the
    ///   day it is due.
    public func rebucketed(now: Date, calendar: Calendar) -> TodaySnapshot {
        let context = dayContext(at: now, in: calendar)
        let (now, today) = (context.accountTime(now), context.today)
        // Tasks that did not fit stay "more on iPhone", whatever joins or leaves below.
        let hidden = hiddenCount
        var result = self
        result.items = items.compactMap { original in
            var item = original
            if let bucket = original.bucket(now: now, calendar: calendar) {
                if bucket == .upcoming, !item.isCompleted { return nil }
                item.isOverdue = bucket == .overdue
            }
            let completedDay = item.completedAt.map { accountDay($0, in: calendar) }
            if item.isCompleted, let completedDay, completedDay != today { return nil }
            return item
        }
        // A repeating task can be listed twice: completed today, and due again tomorrow.
        var listed = Set(result.items.map(\.id))
        var waiting: [Day] = []
        for day in ahead ?? [] {
            var still = day
            still.items = day.items.filter { item in
                guard let bucket = item.bucket(now: now, calendar: calendar), bucket != .upcoming else { return true }
                guard listed.insert(item.id).inserted else { return true }
                var joined = item
                joined.isOverdue = bucket == .overdue
                result.items.append(joined)
                return false
            }
            if !still.items.isEmpty { waiting.append(still) }
        }
        result.ahead = waiting.isEmpty ? nil : waiting
        result.totalCount = hidden + result.openItemCount
        return result
    }

    /// One task row on the Watch.
    public struct Item: Hashable, Sendable, Codable, Identifiable {
        public var id: TaskID
        public var title: String
        /// See ``Due`` (wire format per server-contract.md).
        public var due: Due?
        /// The task's deadline (WP-27b; optional on the wire, so older peers still read
        /// the item). Lets ``TodaySnapshot/rebucketed(now:calendar:)`` keep a task that a
        /// deadline brought into Today.
        public var deadline: CalendarDay?
        /// Overdue is always shown with text on the Watch, never by colour alone.
        public var isOverdue: Bool
        public var isCompleted: Bool
        /// When the task was completed, for completed items (optional on the wire).
        public var completedAt: Date?
        /// The task's priority, 1 (highest) to 4 (``TaskItem/defaultPriority``, "no
        /// priority"), from ``TaskItem/priority`` (issue #113; optional on the wire). `nil`
        /// from an older iPhone; the Watch reads it as 4 (``priorityLevel``).
        public var priority: Int?
        /// `true` when the iPhone lists the task in This Evening (``TodayBuckets/evening``;
        /// issue #113, optional on the wire), and for an overdue task that is planned for the
        /// evening: ``isOverdue`` keeps it in Overdue until its due day comes. `nil` from an
        /// older iPhone, read as `false` (``isInEvening``).
        public var isEvening: Bool?
        /// The task's start day, when it has no due date: "On its start day it appears in
        /// Today". Says when an item of ``TodaySnapshot/ahead`` joins, and that a task without
        /// a date is there because it started. `nil` from an older iPhone (optional on the wire).
        public var start: CalendarDay?
        /// `true` for a repeating task, whose ``due`` is the occurrence the row shows
        /// (``occurrence``): the series keeps its task ID when it moves on, so the ID alone does
        /// not say which one. Encoded only when `true`; `nil` also from an older iPhone (issue
        /// #10, optional on the wire).
        public var isRepeating: Bool?
        /// Set for a task that has the ID of an earlier one since a server restore
        /// (``TaskNamesake/mark``, issue #81). A change made on the row names it, so the iPhone can
        /// tell which of the two is meant. `nil` for every other task, and from an older iPhone.
        public var namesake: String?

        public init(
            id: TaskID,
            title: String,
            due: Due?,
            isOverdue: Bool,
            isCompleted: Bool = false,
            completedAt: Date? = nil,
            deadline: CalendarDay? = nil,
            priority: Int? = nil,
            isEvening: Bool? = nil,
            start: CalendarDay? = nil,
            isRepeating: Bool? = nil
        ) {
            self.id = id
            self.title = title
            self.due = due
            self.deadline = deadline
            self.isOverdue = isOverdue
            self.isCompleted = isCompleted
            self.completedAt = isCompleted ? completedAt : nil
            self.priority = priority
            self.isEvening = isEvening
            self.start = start
            self.isRepeating = isRepeating == true ? true : nil
        }

        /// The row of `task`, with its priority; `isEvening` when the iPhone lists it in
        /// This Evening. An overdue task keeps its own evening mark: with a passed deadline and
        /// a later due date it leaves Overdue again without a new snapshot
        /// (``TodaySnapshot/rebucketed(now:calendar:)``).
        public init(_ task: TaskItem, isOverdue: Bool, isEvening: Bool = false) {
            self.init(
                id: task.id,
                title: task.title,
                due: task.due,
                isOverdue: isOverdue,
                isCompleted: task.isCompleted,
                completedAt: task.completedAt,
                deadline: task.deadline,
                priority: task.priority,
                isEvening: isEvening || (isOverdue && task.evening),
                start: task.due == nil ? task.start?.day : nil,
                isRepeating: task.isRecurring
            )
        }

        /// Sets ``namesake`` when the row shows the task that `namesakes` has under its ID. One set
        /// before stays: the row is of that time.
        package mutating func setNamesake(from namesakes: [TaskID: TaskNamesake]) {
            guard namesake == nil, let found = namesakes[id] else { return }
            var stored = Item(found.task, isOverdue: isOverdue)
            stored.isEvening = isEvening
            stored.completedAt = completedAt
            if stored == self { namesake = found.mark }
        }

        /// The occurrence of a repeating task the row shows: its due date, as in
        /// `TaskItem.currentOccurrence`, but also once it is completed. `nil` for every other task,
        /// and from an iPhone app that does not say which tasks repeat.
        public var occurrence: CalendarDay? { isRepeating == true ? due?.date : nil }

        /// Where the item's own dates put it as an open task (WP-27b: a deadline today keeps a
        /// task in Today, a passed one makes it overdue); `nil` without any date (a started
        /// task from an older iPhone), whose bucket is the iPhone's until the next snapshot.
        package func bucket(now: Date, calendar: Calendar) -> DueBucket? {
            guard due != nil || deadline != nil || start != nil else { return nil }
            let probe = TaskItem(
                id: id, title: "", due: due, deadline: deadline, start: start.map(StartValue.date),
                createdAt: Date(timeIntervalSince1970: 0))
            return TodayBucketing.bucket(for: probe, now: now, calendar: calendar)
        }

        /// The priority the Watch shows: ``priority``, or 4 ("no priority") when the
        /// iPhone sent none; limited to 1…4.
        public var priorityLevel: Int {
            min(max(priority ?? TaskItem.defaultPriority, 1), TaskItem.defaultPriority)
        }

        /// Whether the Watch lists the item under This Evening (unless it is overdue).
        public var isInEvening: Bool { isEvening ?? false }
    }
}

/// Which account the iPhone app has open, as its latest snapshot tells the Watch
/// (issue #149).
public enum WatchPhoneAccount: Hashable, Sendable {
    /// No snapshot yet, or one from an iPhone app from before issue #149: the Watch cannot
    /// tell, and its changes carry no account.
    case unknown
    /// The iPhone app is signed out.
    case signedOut
    /// The account with this opaque key (``TodaySnapshot/accountKey``).
    case account(String)

    /// The key the Watch tags a new change with; `nil` unless an account is known.
    public var key: String? {
        if case let .account(key) = self { return key }
        return nil
    }
}

/// A change made on the Watch, sent to the iPhone. The iPhone turns it into a normal
/// ``Command`` with the same ``id`` and ignores duplicate deliveries by that ID.
///
/// ``accountKey`` (issue #149, optional on the wire) is the account of the snapshot the
/// Watch showed when the change was made. The iPhone applies a change only to that
/// account; one without a key (made before the Watch knew an account, or by a Watch app
/// from before issue #149) goes to the account that is open.
///
/// ``shown`` (issue #10, optional on the wire) is the date of the row the change was made on. A
/// repeating task keeps its ID when it moves on, so without it a change that arrives late could
/// reach the next occurrence, which the user never saw.
public struct WatchCommand: Hashable, Sendable, Codable, Identifiable {
    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case complete
        case uncomplete
        case createFromDictation
    }

    /// The data of a command. Its case always matches ``WatchCommand/kind``.
    public enum Payload: Hashable, Sendable, Codable {
        /// For `complete` and `uncomplete`.
        case task(TaskID)
        /// For `createFromDictation`: the dictated title and the task ID generated on
        /// the Watch, so the Watch can show the new row before the iPhone answers.
        /// The task always goes to Inbox (no project picker on the Watch).
        case dictation(taskID: TaskID, title: String)
    }

    /// The due date the row showed when the user completed or reopened its task.
    public struct Shown: Hashable, Sendable, Codable {
        public var due: CalendarDay
        /// `true` when the row was a repeating task's (``TodaySnapshot/Item/isRepeating``): the
        /// change is then for the occurrence ``due`` only, whatever became of the series. `nil`
        /// when it was not, or the iPhone had not said: the iPhone then looks whether the task
        /// repeats now.
        public var isRepeating: Bool?

        public init(due: CalendarDay, isRepeating: Bool? = nil) {
            self.due = due
            self.isRepeating = isRepeating == true ? true : nil
        }

        /// What `item` shows; `nil` without a due date.
        public init?(_ item: TodaySnapshot.Item) {
            guard let due = item.due?.date else { return nil }
            self.init(due: due, isRepeating: item.isRepeating)
        }
    }

    /// Generated on the Watch, stable across retries. Becomes the Command ID. It names one
    /// delivery to one account: a dictated task the user adds to another account after the
    /// previous one never confirmed it goes there under a new ID, with the same task ID (audit
    /// 2, ``WatchCommandQueue/Change/earlierDeliveries``), so an ack is only ever about one
    /// account's copy.
    public let id: CommandID
    public let kind: Kind
    public let payload: Payload
    /// When the user acted on the Watch (used as the completion and creation time).
    public let issuedAt: Date
    /// The account the change is for (``TodaySnapshot/accountKey``); `nil` when the Watch
    /// knew none. An empty key is read as `nil`.
    public let accountKey: String?
    /// For `createFromDictation` (issue #350, optional on the wire): the date and time the
    /// dictated words name, and the title without them. The payload's title stays the
    /// whole dictated line, so an iPhone app from before this field saves every word as
    /// the title and loses nothing; one that knows it saves this title with this due
    /// date. `nil` when the words name none, and for every other kind.
    public let recognised: WatchDictation.Recognised?
    /// For `complete` and `uncomplete`: what the row showed. `nil` for a task without a due date,
    /// for a change made with a Watch app from before issue #10, and for a dictation.
    public let shown: Shown?
    /// For `complete` and `uncomplete`: ``TodaySnapshot/Item/namesake`` of the row (issue #81,
    /// optional on the wire). `nil` for almost every task, and from a Watch app from before it: the
    /// iPhone then never changes a task that has the ID of an earlier one.
    public let namesake: String?

    private init(
        id: CommandID, kind: Kind, payload: Payload, issuedAt: Date, accountKey: String?,
        recognised: WatchDictation.Recognised? = nil, shown: Shown? = nil, namesake: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.issuedAt = issuedAt
        self.accountKey = accountKey.flatMap { $0.isEmpty ? nil : $0 }
        self.recognised = kind == .createFromDictation ? recognised.flatMap { $0.isUsable ? $0 : nil } : nil
        self.shown = kind == .createFromDictation ? nil : shown
        self.namesake = kind == .createFromDictation ? nil : namesake
    }

    public static func complete(
        _ taskID: TaskID, id: CommandID = .generate(), issuedAt: Date = Date(), accountKey: String? = nil,
        shown: Shown? = nil, namesake: String? = nil
    ) -> WatchCommand {
        WatchCommand(
            id: id, kind: .complete, payload: .task(taskID), issuedAt: issuedAt, accountKey: accountKey, shown: shown,
            namesake: namesake)
    }

    public static func uncomplete(
        _ taskID: TaskID, id: CommandID = .generate(), issuedAt: Date = Date(), accountKey: String? = nil,
        shown: Shown? = nil, namesake: String? = nil
    ) -> WatchCommand {
        WatchCommand(
            id: id, kind: .uncomplete, payload: .task(taskID), issuedAt: issuedAt, accountKey: accountKey, shown: shown,
            namesake: namesake)
    }

    public static func createFromDictation(
        title: String,
        taskID: TaskID = .generate(),
        id: CommandID = .generate(),
        issuedAt: Date = Date(),
        accountKey: String? = nil,
        recognised: WatchDictation.Recognised? = nil
    ) -> WatchCommand {
        WatchCommand(
            id: id,
            kind: .createFromDictation,
            payload: .dictation(taskID: taskID, title: title),
            issuedAt: issuedAt,
            accountKey: accountKey,
            recognised: recognised
        )
    }

    /// The title the dictated task gets: without the words of a recognised date
    /// (``recognised``), else as dictated. `nil` for other kinds.
    public var dictatedTitle: String? {
        guard case let .dictation(_, title) = payload else { return nil }
        return recognised?.title ?? title
    }

    /// Whether the change is about what `item` shows: its task and, when the task repeats, the
    /// same occurrence. A change that names no date goes by the task alone, as before issue #10.
    func concerns(_ item: TodaySnapshot.Item) -> Bool {
        guard taskID == item.id else { return false }
        guard let shown, let occurrence = item.occurrence else { return true }
        return shown.due == occurrence
    }

    /// An unassigned change cannot be applied by any account.
    public func belongs(toAccount key: String) -> Bool { accountKey == key }

    /// The same change for the account `key`, under the command ID `id` (this one's when
    /// `nil`). The task ID, the words and the time stay. Only for a change nobody owned, after
    /// the user said which account it is for (``WatchTodayStore/assign(_:)``; the queue picks
    /// the ID, ``WatchCommandQueue/Change/earlierDeliveries``), and, with `nil` and the same
    /// ID, for an unsent dictation whose account the iPhone left
    /// (``WatchCommandQueue/discardChanges(notFor:enrolled:now:)``).
    func assigned(toAccount key: String?, as id: CommandID? = nil) -> WatchCommand {
        WatchCommand(
            id: id ?? self.id, kind: kind, payload: payload, issuedAt: issuedAt, accountKey: key,
            recognised: recognised, shown: shown, namesake: namesake)
    }

    var fitsWireLimits: Bool {
        guard issuedAt >= .distantPast, issuedAt <= .distantFuture else { return false }
        let ids = [id.rawValue, taskID.rawValue, accountKey ?? "", namesake ?? ""]
        guard ids.allSatisfy({ $0.utf8.count <= WatchSchema.maximumIdentifierBytes }) else { return false }
        if case let .dictation(_, title) = payload { return WatchSchema.permitsTitle(title) }
        return true
    }

    /// The task this command is about.
    public var taskID: TaskID {
        switch payload {
        case let .task(id), let .dictation(id, _): id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, payload, issuedAt, accountKey, recognised, shown, namesake
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(CommandID.self, forKey: .id)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let payload = try container.decode(Payload.self, forKey: .payload)
        let issuedAt = try container.decode(Date.self, forKey: .issuedAt)
        let accountKey = try container.decodeIfPresent(String.self, forKey: .accountKey)
        let matches =
            switch (kind, payload) {
            case (.complete, .task), (.uncomplete, .task), (.createFromDictation, .dictation): true
            default: false
            }
        guard matches else {
            throw DecodingError.dataCorruptedError(
                forKey: .payload,
                in: container,
                debugDescription: "Payload does not match kind \(kind.rawValue)"
            )
        }
        // A recognition this build cannot read is left out: the whole line is the title.
        let recognised = (try? container.decodeIfPresent(WatchDictation.Recognised.self, forKey: .recognised)) ?? nil
        // Not left out when it cannot be read: without its date the change could reach another
        // occurrence, and without its namesake another task.
        let shown = try container.decodeIfPresent(Shown.self, forKey: .shown)
        let namesake = try container.decodeIfPresent(String.self, forKey: .namesake)
        self.init(
            id: id, kind: kind, payload: payload, issuedAt: issuedAt, accountKey: accountKey, recognised: recognised,
            shown: shown, namesake: namesake)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(payload, forKey: .payload)
        try container.encode(issuedAt, forKey: .issuedAt)
        try container.encodeIfPresent(accountKey, forKey: .accountKey)
        try container.encodeIfPresent(recognised, forKey: .recognised)
        try container.encodeIfPresent(shown, forKey: .shown)
        try container.encodeIfPresent(namesake, forKey: .namesake)
    }
}

/// A bounded batch of Watch commands, oldest first. Each batch starts with the oldest
/// eligible unconfirmed command and advances as the iPhone acknowledges commands.
public struct WatchCommandBatch: Hashable, Sendable, Codable {
    public var commands: [WatchCommand]

    public init(_ commands: [WatchCommand]) {
        self.commands = commands
    }

    private enum CodingKeys: CodingKey { case commands }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var payloads = try container.nestedUnkeyedContainer(forKey: .commands)
        var commands: [WatchCommand] = []
        while !payloads.isAtEnd {
            guard commands.count < WatchSchema.maximumCommandCount else {
                throw DecodingError.dataCorrupted(.init(codingPath: payloads.codingPath, debugDescription: "Batch limit"))
            }
            let command = try payloads.decode(WatchCommand.self)
            guard command.fitsWireLimits else {
                throw DecodingError.dataCorrupted(.init(codingPath: payloads.codingPath, debugDescription: "Command limit"))
            }
            commands.append(command)
        }
        self.commands = commands
    }
}

/// The Watch asks for the latest snapshot: its own is from an earlier day, or old. The iPhone
/// answers with a ``TodaySnapshot``, also when nothing changed. An iPhone app from before this
/// message ignores it, so it keeps the schema version (``WatchSchema``).
public struct WatchSnapshotRequest: Hashable, Sendable, Codable {
    /// When the Watch asked, by its clock (diagnostics).
    public var requestedAt: Date

    public init(requestedAt: Date) {
        self.requestedAt = requestedAt
    }
}

/// The iPhone's acknowledgement of a ``WatchCommand``.
///
/// For every command the iPhone sends `received` first, once the command is stored in
/// its Repository, and later at most one final stage: `synced` once the Repository
/// reports the server's confirmation, or `rejected`. `failed` may come in between and
/// be followed by `synced` after a retry on the iPhone. Acks can arrive twice or out of
/// order across channels; the Watch handles that (``WatchCommandQueue/transition(from:on:)``).
public struct Ack: Hashable, Sendable, Codable {
    public enum Stage: String, Hashable, Sendable, Codable, CaseIterable {
        /// The iPhone stored the command ("Sent to iPhone").
        case received
        /// The server confirmed the change ("Synced").
        case synced
        /// Syncing failed; the change is kept on the iPhone ("Not synced").
        case failed
        /// The change was refused for good: by the server, or by the iPhone because it
        /// no longer fits the task (for example the task was deleted). Final.
        case rejected
    }

    /// The ``WatchCommand/id`` this acknowledges.
    public var id: CommandID
    public var stage: Stage
    /// Why syncing failed, for `failed` (for example "Sign in again on iPhone").
    public var failure: AppError?
    /// The reason code of a `rejected` stage (`forbidden`, `invalid`, `not_found`, …).
    public var reason: String?

    public init(id: CommandID, stage: Stage, failure: AppError? = nil, reason: String? = nil) {
        self.id = id
        self.stage = stage
        self.failure = stage == .failed ? failure : nil
        self.reason = stage == .rejected ? reason : nil
    }

    public static func received(_ id: CommandID) -> Ack { Ack(id: id, stage: .received) }
    public static func synced(_ id: CommandID) -> Ack { Ack(id: id, stage: .synced) }
    /// A Watch app from before ``AppError/certificate`` could not decode an ack that names
    /// it and would never learn the outcome, so it goes out as `offline`, which that
    /// failure was called until then.
    public static func failed(_ id: CommandID, _ error: AppError) -> Ack {
        Ack(id: id, stage: .failed, failure: error == .certificate ? .offline : error)
    }
    public static func rejected(_ id: CommandID, reason: String) -> Ack {
        Ack(id: id, stage: .rejected, reason: reason)
    }

    /// The sync state the Watch shows for the acknowledged command.
    /// Before any ack, the Watch shows ``SyncState/savedOnWatch``. A `failed` ack
    /// without a reason is a malformed message and maps to ``AppError/contract(serverVersion:minimumVersion:)``.
    public var syncState: SyncState {
        switch stage {
        case .received: .sentToPhone
        case .synced: .synced
        case .failed: .failed(failure ?? .contract())
        case .rejected: .rejected(reason: reason ?? "")
        }
    }
}

/// Encodes and decodes Watch messages as JSON `Data`, the form carried inside a
/// ``WatchEnvelope``. Both apps must use this coder.
public enum WatchMessageCoder {
    public static func encode<Message: Encodable>(_ message: Message) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(message)
    }

    public static func decode<Message: Decodable>(_ type: Message.Type, from data: Data) throws -> Message {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data)
    }
}
