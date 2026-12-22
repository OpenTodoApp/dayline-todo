import Foundation
import OpenTodoModel

/// What the Watch app leaves in its App Group for its complications and its Smart Stack card
/// (audit G-20; docs/architecture.md, "Watch"): the open count and the next tasks of each of
/// the account's days, made from the latest ``TodaySnapshot`` with the Watch's own changes on
/// top, as the Today list shows them. The complication extension reads nothing else: no
/// account, no server, no change queue.
///
/// - **Days.** One ``Day`` for the account's day the Watch app wrote it on and for each day
///   after it that the iPhone's snapshot covers (``TodaySnapshot/coveredThrough``), each made
///   as the Today list will look at that day's start. The complication's timeline has an entry
///   at every one of those day starts (``entries(now:calendar:)``), at the account's day start
///   (``TodaySnapshot/dayStartMinutes``), so it never shows yesterday's Today after the day
///   turned (the complication's side of audit C-1).
/// - **Only the user's tasks.** The iPhone leaves the tasks assigned to others out of the
///   Watch's snapshot while its lists do (`OthersTasksFilter`), so they are not here either.
/// - **Empty states.** Signed out on the iPhone, or the iPhone shows sample data (the demo,
///   the fixtures): ``Status/signedOut`` or ``Status/demo``, with no days, so no title is kept.
///   Before the first snapshot: ``Status/waitingForPhone``.
/// - **Only newer.** The file follows the Watch's rule for snapshots
///   (``TodaySnapshot/supersedes(_:now:)``, audit G-6): one made from an older snapshot never
///   replaces it (``WatchComplicationFile/update(to:now:)``).
/// - **Written, or tried again.** A write that failed is not taken for done: the Watch app
///   tries it again until it is in place (``WatchComplicationPublisher``, audit 6), so a
///   sign-out that could not be written does not leave the account's titles behind.
public struct WatchComplicationSnapshot: Hashable, Sendable, Codable {
    /// The version of this file's layout. A file of another version reads as none.
    public static let schemaVersion = 1
    /// The most next tasks a day keeps (the rectangular complication shows two or three).
    public static let maximumNextCount = 3
    /// The most tasks due at a time a day keeps for the Smart Stack.
    public static let maximumScheduledCount = 10
    /// The most days a snapshot keeps: today and the days the iPhone sends ahead.
    public static let maximumDayCount = TodayAhead.sharedDays + 1
    /// How long before and after its time a task due at a time is relevant in the Smart Stack.
    public static let relevanceMargin: TimeInterval = 30 * 60

    public enum Status: String, Hashable, Sendable, Codable {
        /// No snapshot from the iPhone yet.
        case waitingForPhone
        /// The iPhone app is signed out.
        case signedOut
        /// The iPhone app shows sample data (``TodaySnapshot/fixturesAccountKey``).
        case demo
        /// The account's tasks.
        case ready
    }

    /// The iPhone snapshot a complication snapshot was made from: what the rule "only newer"
    /// compares.
    public struct Source: Hashable, Sendable, Codable {
        public var generatedAt: Date
        public var order: TodaySnapshot.Order?

        public init(generatedAt: Date, order: TodaySnapshot.Order?) {
            self.generatedAt = generatedAt
            self.order = order
        }

        /// ``TodaySnapshot/supersedes(_:now:)`` for the snapshots these come from.
        func supersedes(_ other: Source, now: Date) -> Bool {
            TodaySnapshot(generatedAt: generatedAt, items: [], order: order)
                .supersedes(TodaySnapshot(generatedAt: other.generatedAt, items: [], order: other.order), now: now)
        }
    }

    /// One open task.
    public struct Item: Hashable, Sendable, Codable, Identifiable {
        public var id: TaskID
        public var title: String
        /// Overdue on the day it is listed for. The complication says so with a symbol and
        /// words, never by colour alone.
        public var isOverdue: Bool
        /// When it is due, for a task due at a time on the day it is listed for; `nil`
        /// otherwise.
        public var dueAt: Date?

        public init(id: TaskID, title: String, isOverdue: Bool, dueAt: Date? = nil) {
            self.id = id
            self.title = title
            self.isOverdue = isOverdue
            self.dueAt = dueAt
        }
    }

    /// What the complications show on one of the account's days.
    public struct Day: Hashable, Sendable, Codable {
        public var day: CalendarDay
        /// The open Overdue, Today and This Evening tasks, those the iPhone left out of its
        /// snapshot for size included, without those completed on the Watch.
        public var openCount: Int
        /// The first open tasks in the order of the Watch's Today list (Overdue, Today, This
        /// Evening), at most ``maximumNextCount``.
        public var next: [Item]
        /// The open tasks due at a time on this day, earliest first, at most
        /// ``maximumScheduledCount``: the Smart Stack's cards (``relevantTasks(now:calendar:)``).
        public var scheduled: [Item]

        public init(day: CalendarDay, openCount: Int, next: [Item], scheduled: [Item]) {
            self.day = day
            self.openCount = openCount
            self.next = next
            self.scheduled = scheduled
        }
    }

    /// What a complication shows at one moment.
    public enum Display: Hashable, Sendable {
        /// Nothing to show: no Today from the iPhone yet, or the one there is too old for
        /// today. "Open Dayline on your iPhone".
        case openPhone
        /// Signed out on the iPhone, or its sample data: "Sign in on your iPhone".
        case signIn
        /// The account's day.
        case day(Day)
    }

    /// One entry of the complication's timeline.
    public struct Entry: Hashable, Sendable {
        /// From when it shows.
        public var date: Date
        public var display: Display

        public init(date: Date, display: Display) {
            self.date = date
            self.display = display
        }
    }

    /// A task due at a time, and when the Smart Stack should offer its card.
    public struct RelevantTask: Hashable, Sendable {
        public var item: Item
        public var dueAt: Date
        /// ``relevanceMargin`` before to ``relevanceMargin`` after ``dueAt``.
        public var interval: DateInterval
    }

    public var version: Int
    public var status: Status
    public var source: Source
    /// The account's day start in minutes after midnight (``TodaySnapshot/dayStartMinutes``);
    /// `nil` is midnight.
    public var dayStartMinutes: Int?
    /// The account's days from the one it was made on, consecutive; empty unless ``status``
    /// is ``Status/ready`` or when the iPhone's snapshot no longer covers that day.
    public var days: [Day]

    /// The complication snapshot of the Today list at `now`.
    /// - Parameters:
    ///   - snapshot: the latest snapshot from the iPhone, as received (``WatchTodayStore/snapshot``).
    ///   - queue: the Watch's own changes (``WatchTodayStore/queue``): a task completed on the
    ///     Watch leaves the count at once.
    ///   - now: the Watch's time.
    public init(snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar) {
        self.init(
            inputs: Inputs(snapshot: snapshot, queue: queue, now: now, calendar: calendar), now: now, calendar: calendar)
    }

    /// The complication snapshot made of `inputs` (audit R7), which were taken at `now` in
    /// `calendar`.
    public init(inputs: Inputs, now: Date, calendar: Calendar) {
        let snapshot = inputs.snapshot
        version = Self.schemaVersion
        source = Source(generatedAt: snapshot.generatedAt, order: snapshot.order)
        dayStartMinutes = snapshot.dayStartMinutes
        // Withheld (issue #81): nothing of the account; the complication asks to open the
        // iPhone, as before the first snapshot.
        if snapshot.isPlaceholder || snapshot.isWithheld {
            status = .waitingForPhone
        } else if snapshot.isSignedOut {
            status = .signedOut
        } else if snapshot.accountKey == TodaySnapshot.fixturesAccountKey {
            status = .demo
        } else {
            status = .ready
        }
        days =
            status == .ready
            ? Self.days(of: snapshot, completions: inputs.completions, now: now, calendar: calendar) : []
    }

    /// Everything a complication snapshot is made of, and nothing else (audit R7): equal inputs
    /// make an equal snapshot, so the Watch app compares these before it makes one
    /// (``WatchComplicationPublisher/publish(_:now:make:)``).
    ///
    /// - The iPhone's snapshot, as received.
    /// - What the Watch's completions and reopens leave of the snapshot's tasks (``completions``).
    ///   Dictated tasks are not in the complications, so neither they nor send counts, retry
    ///   times or acks matter: a resend changes nothing here.
    /// - The account's day at `now`, not the time: the lists re-bucket by day, and a task due at
    ///   a time keeps its time. The clock moving within the day changes nothing; the day turning
    ///   (at the account's day start), or the clock set to another day, does.
    /// - The calendar and its time zone, which say when each day starts and what time a task
    ///   due at a time is due at.
    public struct Inputs: Hashable, Sendable {
        public let snapshot: TodaySnapshot
        /// Per task of the snapshot (Today's and the days ahead), the completion the Watch's own
        /// changes leave it with, where they leave one (``WatchCommandQueue/TaskIndex``).
        public let completions: [TaskID: Bool]
        /// The account's day at the moment they were taken.
        public let day: CalendarDay
        let calendarIdentifier: Calendar.Identifier
        let timeZone: String

        public init(snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar) {
            self.snapshot = snapshot
            // Without the changes that wait for another account (issue #60).
            let index = queue.visible(to: snapshot.phoneAccount).index(applied: Set(snapshot.appliedCommandIDs))
            var completions: [TaskID: Bool] = [:]
            if !index.completions.isEmpty {
                let ids = snapshot.items.map(\.id) + (snapshot.ahead ?? []).flatMap { $0.items.map(\.id) }
                for id in ids {
                    if let completed = index.completions[id] { completions[id] = completed }
                }
            }
            self.completions = completions
            day = snapshot.dayContext(at: now, in: calendar).today
            calendarIdentifier = calendar.identifier
            // The identifier, not the calendar: an autoupdating calendar compares equal to
            // itself after the time zone changed.
            timeZone = calendar.timeZone.identifier
        }
    }

    /// Today's list at `now`, and each later covered day's at its start: the open tasks under
    /// Overdue, Today and This Evening with the Watch's completions over them, as the Today
    /// list shows them (``WatchTodayContent``), without the Watch's dictated tasks, which the
    /// complications do not show (audit R7).
    private static func days(
        of snapshot: TodaySnapshot, completions: [TaskID: Bool], now: Date, calendar: Calendar
    ) -> [Day] {
        let context = snapshot.dayContext(at: now, in: calendar)
        let today = context.today
        let covered = snapshot.coveredThrough ?? context.day(of: snapshot.generatedAt)
        let last = min(covered, today.adding(days: maximumDayCount - 1))
        guard today <= last else { return [] }
        return (0...today.days(until: last)).compactMap { offset -> Day? in
            let day = today.adding(days: offset)
            guard let moment = offset == 0 ? now : context.start(of: day) else { return nil }
            let listed = snapshot.rebucketed(now: moment, calendar: calendar)
            let accountNow = listed.accountTime(moment, in: calendar)
            let sections = WatchTodayContent.sections(of: listed.items) { item in
                WatchTodayContent.row(
                    item, isCompleted: completions[item.id] ?? item.isCompleted, change: nil, isInSnapshot: true,
                    accountNow: accountNow, calendar: calendar)
            }
            let open = (sections.overdue + sections.today + sections.evening).filter { !$0.isCompleted }
            let items = open.map { row -> Item in
                var dueAt: Date?
                if case let .today(at) = row.due { dueAt = at }
                return Item(id: row.id, title: row.item.title, isOverdue: row.item.isOverdue, dueAt: dueAt)
            }
            let scheduled = items.filter { $0.dueAt != nil }
                .sorted { ($0.dueAt ?? .distantFuture) < ($1.dueAt ?? .distantFuture) }
            return Day(
                day: day, openCount: open.count + listed.hiddenCount, next: Array(items.prefix(maximumNextCount)),
                scheduled: Array(scheduled.prefix(maximumScheduledCount)))
        }
    }

    // MARK: - Reading

    /// The account's day at `date` in `calendar` by the day start the snapshot carries.
    public func dayContext(at date: Date, in calendar: Calendar) -> DayContext {
        DayContext(at: date, calendar: calendar, dayStartMinutes: dayStartMinutes ?? 0)
    }

    /// What a complication shows at `date` on the Watch's clock.
    public func display(at date: Date, calendar: Calendar) -> Display {
        switch status {
        case .waitingForPhone: return .openPhone
        case .signedOut, .demo: return .signIn
        case .ready: break
        }
        guard let first = days.first else { return .openPhone }
        let day = dayContext(at: date, in: calendar).today
        // A clock set back before the day it was made on: that day is the best there is.
        if day < first.day { return .day(first) }
        return days.first { $0.day == day }.map(Display.day) ?? .openPhone
    }

    /// The complication's timeline made at `now`: what it shows now, then an entry at the start
    /// of each later day it has (the account's day start), and one at the start of the first day
    /// it does not have, which says to open the iPhone. One entry when there is nothing to show.
    public func entries(now: Date, calendar: Calendar) -> [Entry] {
        let current = Entry(date: now, display: display(at: now, calendar: calendar))
        guard status == .ready, case let .day(shown) = current.display, let last = days.last else { return [current] }
        let context = dayContext(at: now, in: calendar)
        var entries = [current]
        for day in days where day.day > shown.day {
            guard let start = context.start(of: day.day), start > now else { continue }
            entries.append(Entry(date: start, display: .day(day)))
        }
        if let end = context.start(of: last.day.adding(days: 1)), end > now {
            entries.append(Entry(date: end, display: .openPhone))
        }
        return entries
    }

    /// The open tasks due at a time whose card the Smart Stack may still offer at `now`, earliest
    /// first: from ``relevanceMargin`` before their time to as long after it.
    public func relevantTasks(now: Date, calendar: Calendar) -> [RelevantTask] {
        guard status == .ready else { return [] }
        return days.flatMap(\.scheduled).compactMap { item -> RelevantTask? in
            guard let dueAt = item.dueAt else { return nil }
            let interval = DateInterval(
                start: dueAt.addingTimeInterval(-Self.relevanceMargin), end: dueAt.addingTimeInterval(Self.relevanceMargin))
            guard interval.end > now else { return nil }
            return RelevantTask(item: item, dueAt: dueAt, interval: interval)
        }
    }

    /// The task a Smart Stack card was made for, found again by its ID and time: `nil` once it
    /// was completed or moved to another time.
    public func scheduledItem(id: TaskID, dueAt: Date) -> Item? {
        guard status == .ready else { return nil }
        return days.lazy.flatMap(\.scheduled).first { $0.id == id && $0.dueAt == dueAt }
    }

    /// Whether to write this over `stored`: not when it shows the same, and not when `stored`
    /// was made from a newer snapshot by the Watch's rule (``TodaySnapshot/supersedes(_:now:)``).
    /// Made from the same snapshot, it differs by the Watch's own changes or the day, and is
    /// written.
    func replaces(_ stored: WatchComplicationSnapshot?, now: Date) -> Bool {
        guard let stored else { return true }
        guard self != stored else { return false }
        return source.replaces(stored.source, now: now)
    }

    /// Whether it says the iPhone has no account's tasks to show: signed out or its sample data.
    /// Only such a snapshot is written over a file that cannot be read (audit 6): it shows no
    /// one's task, so it can never put an older account's titles back.
    var clearsAccount: Bool { status == .signedOut || status == .demo }
}

extension WatchComplicationSnapshot.Source {
    /// Whether a complication snapshot made from this may follow one made from `other`: made
    /// from the same snapshot (it differs by the Watch's own changes or the day), or from a
    /// newer one (``supersedes(_:now:)``).
    func replaces(_ other: Self, now: Date) -> Bool {
        self == other || supersedes(other, now: now)
    }
}

extension TodaySnapshot {
    /// The account key of the iPhone app's sample data (the fixtures; App/Shared/SignIn,
    /// `AppAccounts`). Its tasks never reach the complications.
    public static let fixturesAccountKey = "fixtures"
}

/// The file of a ``WatchComplicationSnapshot``: the Watch app writes it, the complication
/// extension reads it. In the Watch's App Group folder (`complication.json`).
public struct WatchComplicationFile: Sendable {
    private let storage: any WatchBridgeStorage

    public init(storage: any WatchBridgeStorage) {
        self.storage = storage
    }

    /// The stored snapshot; `nil` when there is none, it cannot be read, does not decode or is
    /// of another version. The complications then show the empty state, never a title.
    public func read() -> WatchComplicationSnapshot? {
        try? stored()
    }

    /// The stored snapshot; `nil` when there is none, it does not decode or is of another
    /// version (it is replaced on the next write). Throws when there is a file that cannot be
    /// read right now (the folder cannot be found, the Watch was not unlocked since it started):
    /// that is not the same as none.
    func stored() throws -> WatchComplicationSnapshot? {
        guard let data = try storage.load() else { return nil }
        guard let stored = try? WatchMessageCoder.decode(WatchComplicationSnapshot.self, from: data),
            stored.version == WatchComplicationSnapshot.schemaVersion
        else { return nil }
        return stored
    }

    /// Writes `snapshot` unless the stored one shows the same or was made from a newer
    /// snapshot (``WatchComplicationSnapshot/replaces(_:now:)``).
    ///
    /// When the file cannot be read, whether it is newer cannot be told: only a snapshot that
    /// clears the account (signed out, sample data) is written then, which never shows anyone's
    /// task; any other fails and is tried again once the file can be read (audit 6).
    /// - Returns: what became of `snapshot`; only ``WatchComplicationWrite/written`` changed the
    ///   file, and only ``WatchComplicationWrite/failed`` leaves something to do.
    @discardableResult
    public func update(to snapshot: WatchComplicationSnapshot, now: Date) -> WatchComplicationWrite {
        let stored: WatchComplicationSnapshot?
        do {
            stored = try self.stored()
        } catch {
            return snapshot.clearsAccount ? save(snapshot) : .failed
        }
        if stored == snapshot { return .unchanged }
        guard snapshot.replaces(stored, now: now) else { return .stale }
        return save(snapshot)
    }

    private func save(_ snapshot: WatchComplicationSnapshot) -> WatchComplicationWrite {
        storage.saveValue(snapshot) ? .written : .failed
    }
}

/// What became of a complication snapshot handed to its file (``WatchComplicationFile/update(to:now:)``)
/// or to the Watch app's ``WatchComplicationPublisher`` (audit 6). Four answers, so a failure is
/// never taken for "nothing to do".
public enum WatchComplicationWrite: Hashable, Sendable {
    /// The file already shows it: nothing was written.
    case unchanged
    /// Written: the complications are to read the file again.
    case written
    /// Not written: saving failed, or the file could not be read to tell that it is not newer.
    /// The file still holds what it held, so it is tried again.
    case failed
    /// Not written, and never will be: it was made from an older snapshot than the file holds,
    /// or than the Watch app already tried to write (a late snapshot of an account that has
    /// signed out since).
    case stale
}

/// Keeps the Watch's complication file in step with the Today list (audit G-20), and makes sure a
/// failed write is not forgotten (audit 6). The Watch app's `WatchComplicationWriter` hands it
/// each complication snapshot it makes; the publisher decides what to do with it:
///
/// - **Confirmed, then remembered.** Only a snapshot the file is known to hold (written, or
///   found there) or known to be older than what it holds counts as done. Handing the same one
///   over again then does nothing: no read, no write, no reload.
/// - **Failed, then pending.** A snapshot that could not be written stays pending. Handing it
///   over again writes it, also when nothing else changed, and so does ``retryPending(now:)``,
///   which the app calls whenever it publishes without a change: when it becomes active, at
///   every refresh and every message from the iPhone.
/// - **Newest generation only.** A snapshot made from an older iPhone snapshot than the newest
///   one handed over is dropped (``WatchComplicationWrite/stale``) without touching the file,
///   whether that newest one was written or is still pending: a late snapshot of account A never
///   takes the place of the sign-out that follows it.
/// - **Reload after success.** When the file changed, and when a pending write was settled,
///   `reload` asks the complications and the Smart Stack to read it again.
/// - **Unchanged inputs, no work** (audit R7). Handed the inputs of a snapshot
///   (``publish(_:now:make:)``), the publisher makes the snapshot only when they differ from
///   those of the snapshot last settled, or while a write is pending: a resend, an ack or a
///   dictated task changes nothing the complications show, and costs no forecast.
@MainActor
public final class WatchComplicationPublisher {
    private let file: WatchComplicationFile
    private let reload: @MainActor () -> Void
    /// The last snapshot that needs no more work: the file holds it, or something newer.
    private var settled: WatchComplicationSnapshot?
    /// What ``settled`` was made of; `nil` when it was handed over made.
    private var settledInputs: WatchComplicationSnapshot.Inputs?
    /// The newest snapshot whose write failed; `nil` when nothing is left to do.
    public private(set) var pending: WatchComplicationSnapshot?
    /// What ``pending`` was made of.
    private var pendingInputs: WatchComplicationSnapshot.Inputs?
    /// What the newest snapshot handed over was made from: older ones are stale.
    private var newest: WatchComplicationSnapshot.Source?

    /// - Parameter reload: asks the complications to read the file again.
    public init(file: WatchComplicationFile, reload: @escaping @MainActor () -> Void) {
        self.file = file
        self.reload = reload
    }

    /// Writes `snapshot`, made at `now`, unless it is what was last confirmed and nothing is
    /// pending, or it was made from an older iPhone snapshot than the newest one handed over.
    @discardableResult
    public func publish(_ snapshot: WatchComplicationSnapshot, now: Date) -> WatchComplicationWrite {
        publish(snapshot, inputs: nil, now: now)
    }

    /// ``publish(_:now:)`` for the snapshot `make` makes of `inputs`, made only when needed
    /// (audit R7): not when `inputs` are those of the snapshot last settled and nothing is
    /// pending, which is ``WatchComplicationWrite/unchanged`` without any work. Equal inputs
    /// make an equal snapshot, so this answers what making it would have. A pending write is
    /// tried again with the snapshot made now, as before.
    @discardableResult
    public func publish(
        _ inputs: WatchComplicationSnapshot.Inputs, now: Date, make: () -> WatchComplicationSnapshot
    ) -> WatchComplicationWrite {
        if pending == nil, inputs == settledInputs { return .unchanged }
        return publish(make(), inputs: inputs, now: now)
    }

    /// Tries again to write the pending snapshot. `nil`, and no work, when nothing is pending.
    @discardableResult
    public func retryPending(now: Date) -> WatchComplicationWrite? {
        guard let pending else { return nil }
        return write(pending, inputs: pendingInputs, now: now)
    }

    private func publish(
        _ snapshot: WatchComplicationSnapshot, inputs: WatchComplicationSnapshot.Inputs?, now: Date
    ) -> WatchComplicationWrite {
        if let newest, !snapshot.source.replaces(newest, now: now) { return .stale }
        if snapshot == settled, pending == nil {
            // Other inputs, the same snapshot (the clock or a change the complications do
            // not show): these inputs are settled too.
            settledInputs = inputs
            return .unchanged
        }
        newest = snapshot.source
        return write(snapshot, inputs: inputs, now: now)
    }

    private func write(
        _ snapshot: WatchComplicationSnapshot, inputs: WatchComplicationSnapshot.Inputs?, now: Date
    ) -> WatchComplicationWrite {
        let outcome = file.update(to: snapshot, now: now)
        if outcome == .failed {
            // Replaces an older pending one: only the newest generation is tried again.
            pending = snapshot
            pendingInputs = inputs
            return outcome
        }
        let settledPending = pending != nil
        settled = snapshot
        settledInputs = inputs
        pending = nil
        pendingInputs = nil
        // After a failure the complications may still show what they read before it, so they
        // read the file again once it is settled, even when this write found it in place.
        if outcome == .written || settledPending { reload() }
        return outcome
    }
}
