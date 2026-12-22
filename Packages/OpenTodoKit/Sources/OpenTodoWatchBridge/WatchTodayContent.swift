import Foundation
import OpenTodoModel

// What the Watch's Today screen shows, as pure values: built here (not in the Watch app)
// so it is unit-tested on Linux. The Watch views only turn it into text and symbols.

/// What the due line of a Watch row says. Views turn it into localized text, so the
/// overdue state always has words, never only a colour.
public enum WatchDueSummary: Hashable, Sendable {
    /// Overdue by `days` calendar days (at least 1).
    case overdue(days: Int)
    /// Due today, no time.
    case todayAllDay
    /// Due today at `time`, already converted to the viewer's zone. Views format it
    /// for the user's locale.
    case today(at: Date)
    /// In Today because of its deadline, which is today or passed, not because of its due
    /// date (none, or a later day).
    case deadline(CalendarDay)
    /// No due date, in Today because its start day came.
    case started
    /// No date at all (a task dictated into the Inbox).
    case noDueDate
    /// A task dictated on this Watch, with the date and time its words named
    /// (``WatchDictation/Recognised``). It is not in Today's list yet, so the view says it as
    /// the iPhone's rows do (any day, "Tomorrow, 15:00"), on the account's days.
    case dictated(Due, dayStartMinutes: Int)
    /// In a list next to Today (issue #97) and due on a later day.
    case scheduled(Due, dayStartMinutes: Int)
    /// In a list next to Today and without a due line: it has no date, or only a later start.
    case undated

    /// - Parameter now: already moved back by the account's day start.
    public init(item: TodaySnapshot.Item, now: Date, calendar: Calendar) {
        let today = CalendarDay(now, in: calendar)
        if let deadline = item.deadline, deadline <= today, item.due.map({ $0.local(in: calendar).date > today }) ?? true {
            self = .deadline(deadline)
            return
        }
        guard let due = item.due else {
            self = item.start == nil ? .noDueDate : .started
            return
        }
        if item.isOverdue {
            self = .overdue(days: max(1, TodayBucketing.daysOverdue(due, now: now, calendar: calendar)))
            return
        }
        let local = due.local(in: calendar)
        guard let time = local.time else {
            self = .todayAllDay
            return
        }
        if let date = local.date.instant(at: time, in: calendar) {
            self = .today(at: date)
        } else {
            self = .todayAllDay
        }
    }
}

/// The question whether the tasks dictated before the Watch knew an account go into the one
/// the iPhone app has open now. Answered with ``WatchTodayStore/assign(_:)``, which takes the
/// offer itself: the user agreed to these tasks and this account, to nothing that changed since.
public struct WatchAssignmentOffer: Hashable, Sendable {
    /// The account the iPhone app has open (``TodaySnapshot/accountKey``).
    public var accountKey: String
    /// The changes to add, oldest first.
    public var commandIDs: [CommandID]

    public init(accountKey: String, commandIDs: [CommandID]) {
        self.accountKey = accountKey
        self.commandIDs = commandIDs
    }
}

/// Everything the Watch Today screen shows: the latest snapshot with the Watch's own
/// changes applied on top.
public struct WatchTodayContent: Hashable, Sendable {
    public struct Row: Identifiable, Hashable, Sendable {
        public var item: TodaySnapshot.Item
        public var due: WatchDueSummary
        /// The state of the latest change made on this Watch, or `nil` when the row
        /// shows the snapshot unchanged.
        public var change: SyncState?
        /// The change of a task that is for no account yet ("Not assigned yet",
        /// ``WatchCommandQueue/Change/isUnassigned``): it can be deleted, not completed.
        public var unassignedCommandID: CommandID?
        public var id: TaskID { item.id }
        public var isCompleted: Bool { item.isCompleted }
        /// 1 (highest) to 4 (``TaskItem/defaultPriority``, "no priority"), from the
        /// snapshot (``TodaySnapshot/Item/priorityLevel``; 4 from an older iPhone). Tints
        /// the completion circle and is read by VoiceOver, as on iPhone.
        public var priority: Int { item.priorityLevel }
    }

    public var overdue: [Row]
    /// The day's tasks, without This Evening's.
    public var today: [Row]
    /// This Evening: the day's tasks the iPhone lists there (``TodaySnapshot/Item/isEvening``),
    /// after Today. Empty with an older iPhone, whose evening tasks are in ``today``.
    public var evening: [Row]
    /// Tasks dictated on this Watch (they go to the Inbox, not Today).
    public var addedToInbox: [Row]
    /// Tasks dictated before the Watch knew an account ("Not assigned yet"). They stay on the
    /// Watch until the user adds them (``assignmentOffer``) or deletes them.
    public var unassigned: [Row]
    /// Set while there are ``unassigned`` tasks and the iPhone app has an account open.
    public var assignmentOffer: WatchAssignmentOffer?
    /// When the iPhone built the snapshot ("Updated 14:02").
    public var updatedAt: Date
    /// Whether the snapshot is of today, still covers today, or is too old for it.
    public var freshness: TodaySnapshot.Freshness
    /// Today tasks that did not fit into the snapshot.
    public var hiddenCount: Int
    /// `true` while no snapshot from the iPhone has arrived yet
    /// (``TodaySnapshot/isPlaceholder``): the Watch shows "Waiting for iPhone", not an
    /// empty Today and no "Updated" time.
    public var isWaitingForPhone: Bool
    /// `true` while the iPhone app is signed out (``TodaySnapshot/isSignedOut``, issue
    /// #149): the Watch shows "Signed out on iPhone" instead of Today and takes no changes.
    public var isPhoneSignedOut: Bool
    /// `true` while the iPhone app withholds the open account's content
    /// (``TodaySnapshot/isWithheld``, issue #81): the Watch shows no Today and no "Updated"
    /// time, and asks to open Dayline on the iPhone. Its own changes stay queued.
    public var isPhoneWithheld: Bool
    /// Changes dropped unsent at a sign-out or account switch ("2 changes not sent"),
    /// until the user dismisses the notice.
    public var discarded: WatchDiscardedChanges?
    /// `true` while changes kept on the Watch could not be read
    /// (``WatchCommandQueue/unreadableSince``), until the user dismisses the notice.
    public var hasUnreadableChanges: Bool

    /// `true` when Today has nothing to show (the dictated lists do not count).
    public var isTodayEmpty: Bool { overdue.isEmpty && today.isEmpty && evening.isEmpty }

    public var allRows: [Row] { overdue + today + evening + addedToInbox + unassigned }

    public func row(for id: TaskID) -> Row? {
        allRows.first { $0.id == id }
    }

    /// - Parameters:
    ///   - snapshot: The snapshot as shown now (already re-bucketed with the Watch's clock).
    ///   - freshness: How old the received snapshot is at `now`
    ///     (``TodaySnapshot/freshness(now:calendar:)``).
    ///   - now: The Watch's time. "Overdue for 2 days" counts the account's days (the
    ///     snapshot's ``TodaySnapshot/dayStartMinutes``).
    public init(
        snapshot: TodaySnapshot, queue: WatchCommandQueue, freshness: TodaySnapshot.Freshness = .current, now: Date,
        calendar: Calendar
    ) {
        // Never those that wait for another account (issue #60).
        let queue = queue.visible(to: snapshot.phoneAccount)
        // Changes the snapshot already reflects are not overlaid again: the snapshot is
        // the truth for them (it also carries rows completed from the Watch today). Indexed
        // by task once, so a long queue of dictations costs one pass, not one per row (audit R7).
        let index = queue.index(applied: Set(snapshot.appliedCommandIDs))
        let accountNow = snapshot.accountTime(now, in: calendar)
        let snapshotIDs = Set(snapshot.items.map(\.id))
        func makeRow(_ item: TodaySnapshot.Item) -> Row {
            Self.row(
                item, isCompleted: index.isCompleted(item.id, base: item.isCompleted),
                change: index.latestChange(for: item.id)?.state, isInSnapshot: snapshotIDs.contains(item.id),
                accountNow: accountNow, calendar: calendar)
        }
        // A dictated task's title is without the words of the date they named, so the row
        // shows that date (audit G-8).
        func makeDictatedRow(_ taskID: TaskID, title: String, due: Due?) -> Row {
            var row = makeRow(TodaySnapshot.Item(id: taskID, title: title, due: due, isOverdue: false))
            if let due { row.due = .dictated(due, dayStartMinutes: snapshot.dayStartMinutes ?? 0) }
            return row
        }
        (overdue, today, evening) = Self.sections(of: snapshot.items, makeRow)
        addedToInbox = queue.dictated
            .filter { !snapshotIDs.contains($0.taskID) }
            .map { makeDictatedRow($0.taskID, title: $0.title, due: $0.due) }
        let waiting = queue.unassigned
        unassigned = waiting.map { change in
            var row = makeDictatedRow(
                change.taskID, title: change.command.dictatedTitle ?? "", due: change.command.recognised?.due)
            row.unassignedCommandID = change.id
            return row
        }
        assignmentOffer = snapshot.phoneAccount.key.flatMap { key in
            waiting.isEmpty ? nil : WatchAssignmentOffer(accountKey: key, commandIDs: waiting.map(\.id))
        }
        updatedAt = snapshot.generatedAt
        self.freshness = freshness
        hiddenCount = snapshot.hiddenCount
        isWaitingForPhone = snapshot.isPlaceholder
        isPhoneSignedOut = snapshot.isSignedOut
        isPhoneWithheld = snapshot.isWithheld
        discarded = queue.discarded
        hasUnreadableChanges = queue.unreadableSince != nil
    }

    /// One row of the list: `item` with the Watch's completion over it.
    /// - Parameters:
    ///   - isInSnapshot: the task is one of the snapshot's, not one dictated on this Watch.
    ///   - accountNow: the Watch's time moved back by the account's day start.
    static func row(
        _ item: TodaySnapshot.Item, isCompleted: Bool, change: SyncState?, isInSnapshot: Bool, accountNow: Date,
        calendar: Calendar
    ) -> Row {
        var item = item
        item.isCompleted = isCompleted
        var due = WatchDueSummary(item: item, now: accountNow, calendar: calendar)
        // Without a date only a started task is in Today; an older iPhone app does not
        // send the start day.
        if due == .noDueDate, isInSnapshot { due = .started }
        return Row(item: item, due: due, change: change)
    }

    /// The snapshot's rows under Overdue, Today and This Evening, in its order.
    static func sections(
        of items: [TodaySnapshot.Item], _ row: (TodaySnapshot.Item) -> Row
    ) -> (overdue: [Row], today: [Row], evening: [Row]) {
        (
            items.filter(\.isOverdue).map(row),
            items.filter { !$0.isOverdue && !$0.isInEvening }.map(row),
            items.filter { !$0.isOverdue && $0.isInEvening }.map(row)
        )
    }
}

/// What the Watch asks the user to update when the two apps speak different message
/// schemas (``WatchPeerCompatibility``). Until then, changes stay on the Watch.
public enum WatchUpdateNotice: Hashable, Sendable {
    /// The iPhone app is older: "Update OpenTodo on iPhone".
    case updatePhone
    /// This Watch app is older: "Update OpenTodo on Apple Watch".
    case updateWatch
}

extension WatchPeerCompatibility {
    /// The update the Watch asks for, or `nil` while the iPhone app is compatible (or
    /// has not been heard from).
    public var updateNotice: WatchUpdateNotice? {
        guard case .incompatible = self else { return nil }
        return thisAppNeedsUpdate ? .updateWatch : .updatePhone
    }
}

/// The symbol shown next to a sync state's text. Text comes from the view
/// (Localizable.xcstrings); the symbol never stands alone.
public enum WatchSyncSymbol {
    public static func name(for state: SyncState) -> String {
        switch state {
        case .savedOnWatch: "applewatch"
        case .sentToPhone: "iphone"
        case .synced: "checkmark.icloud"
        case .notSynced: "arrow.triangle.2.circlepath"
        case .failed, .rejected: "exclamationmark.icloud"
        }
    }
}

/// Locale-aware formatting with everything injected, so tests are deterministic.
public enum WatchFormatting {
    /// A short wall-clock time for the user's locale: "14:02" (de), "2:02 PM" (en-US).
    public static func shortTime(
        _ date: Date,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let style = Date.FormatStyle(
            date: .omitted,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: timeZone
        )
        return date.formatted(style)
    }

    /// When the snapshot was made, for "Updated …": only the time on the same day
    /// ("14:02"), the short date and time on an earlier day ("10.03.26, 23:10"), so a
    /// snapshot from yesterday never reads as fresh.
    public static func updatedTime(
        _ date: Date,
        now: Date,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        guard CalendarDay(date, in: calendar) != CalendarDay(now, in: calendar) else {
            return shortTime(date, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        }
        let style = Date.FormatStyle(
            date: .numeric,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone
        )
        return date.formatted(style)
    }
}
