import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

/// What the Today widget shows at one moment: built from the app's latest
/// ``SharedTodayState`` and the commands still waiting in the queue, on the widget's own
/// clock. The logic lives here so it is tested on Linux; the widget only draws it.
///
/// - **Rows:** the open Overdue, Today and This Evening tasks in the app's order,
///   re-bucketed at the account's day start (``TodaySnapshot/rebucketed(now:calendar:)``),
///   so after the day turned without new data yesterday's tasks show as overdue and the new
///   day's tasks join: the app sends a week at a time (``TodaySnapshot/ahead``).
/// - **Age:** ``freshness`` says when the state is of an earlier day ("As of …") or too old
///   to know today's tasks at all.
/// - **Completed in the widget:** a task with a queued completion stays in its place,
///   checked, until the app took the command in and wrote a new state without it, or the
///   day turned. Until then a tap reopens it
///   (``WidgetCompletion/reopen(taskID:namesake:completion:drawnFor:state:queued:at:id:)``). Tasks
///   completed elsewhere are not listed: the widget shows what is left to do.
/// - **States:** ``Status/signedOut`` while the app says no account is signed in;
///   ``Status/notReady`` before the app wrote anything readable (never opened since the
///   widget was installed, or an app of another version); ``Status/withheld`` while the
///   signed-in account's content stays in the app (issue #81, ``SharedTodayState/withheld``).
/// - **Another list** (issue #128): a widget set to the Inbox or a project shows that list the same
///   way (``source``, `WidgetTodayContent+Lists.swift`).
public struct WidgetTodayContent: Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case notReady
        case signedOut
        /// An account is signed in whose content the widget may not show: no rows, no
        /// account, no completion, and at most Today's number (``withheldCount``). The widget
        /// asks to open the app.
        case withheld
        case ready
        /// Only for a widget set to a list (``Source/list(_:_:)``): another account is open now.
        case otherAccount
        /// Only for a widget set to a list: it is archived, deleted, no longer shared, in a workspace
        /// the account left, or its account signed out. The widget stays set to it and shows no other.
        case gone
    }

    /// What the widget is set to show.
    public enum Source: Hashable, Sendable {
        case today
        /// A list by its ID, and what it is called as far as that is known now. Without an ID the
        /// widget's setting can't be read (``Status/gone``).
        case list(WidgetListID?, WidgetListChoice.Title)
    }

    public struct Row: Hashable, Sendable, Identifiable {
        public var id: TaskID
        public var title: String
        public var due: Due?
        public var deadline: CalendarDay?
        public var isOverdue: Bool
        public var isEvening: Bool
        /// 1 (highest) to 4 (no priority).
        public var priority: Int
        /// Completed in the widget; the app has not taken the change in yet.
        public var isCompleted: Bool
        /// `false` for a task the widget cannot complete (a repeating series).
        public var canComplete: Bool
        /// ``TodaySnapshot/Item/namesake``. The row's button carries it, so a tap is never taken for
        /// one on another task with the same ID (issue #81).
        public var namesake: String?
        /// The queued completion that checks the row. Its button carries it: the app can have taken it
        /// in by the time of the tap, and the clock can have been set back since.
        public var completion: ExtensionCommand.Reference?

        public init(
            id: TaskID, title: String, due: Due?, deadline: CalendarDay?, isOverdue: Bool, isEvening: Bool,
            priority: Int, isCompleted: Bool, canComplete: Bool, namesake: String? = nil,
            completion: ExtensionCommand.Reference? = nil
        ) {
            self.id = id
            self.title = title
            self.due = due
            self.deadline = deadline
            self.isOverdue = isOverdue
            self.isEvening = isEvening
            self.priority = priority
            self.isCompleted = isCompleted
            self.canComplete = canComplete
            self.namesake = namesake
            self.completion = completion
        }
    }

    public var source: Source
    public var status: Status
    /// The account whose tasks ``rows`` are; `nil` unless ``status`` is ready. Every row's
    /// link and completion button carries it (issue #60), so a row drawn for one account is
    /// never opened or completed in another that is signed in when it is tapped.
    public var account: SharedAccount?
    /// Overdue first, then Today, then This Evening (the app's order within each group). Another
    /// list's rows are in the app's order for that list.
    public var rows: [Row]
    /// Open Today tasks, or those of the list, the ones that did not fit into the app's snapshot
    /// included, minus those completed in the widget. 0 unless ``status`` is ready (``shownCount``).
    public var openCount: Int
    /// Today's number while ``status`` is withheld, when the app may count (issue #81,
    /// ``SharedWithheldAccount/TodayCount``); `nil` otherwise. Apart from ``openCount``, so
    /// nothing takes it for a list's.
    public var withheldCount: Int?
    /// When the app built the state ("Updated 14:02"); `nil` unless ``status`` is ready.
    public var updatedAt: Date?
    /// Whether the state is of today, of an earlier day but covers today, or too old for it.
    public var freshness: TodaySnapshot.Freshness
    /// The account's day start from the app's state (``TodaySnapshot/dayStart``): which day
    /// a due line calls today. Before it, the previous day is still today, as in the app's
    /// Today list. Midnight unless ``status`` is ready.
    public var dayStart: DayStart

    public init(
        status: Status, account: SharedAccount? = nil, rows: [Row] = [], openCount: Int = 0, updatedAt: Date? = nil,
        freshness: TodaySnapshot.Freshness = .current, dayStart: DayStart = .midnight, withheldCount: Int? = nil,
        source: Source = .today
    ) {
        self.source = source
        self.status = status
        self.account = status == .ready ? account : nil
        self.rows = rows
        self.openCount = openCount
        self.updatedAt = updatedAt
        self.freshness = freshness
        self.dayStart = status == .ready ? dayStart : .midnight
        self.withheldCount = status == .withheld ? withheldCount : nil
    }

    /// The number beside "Today" or the list's name; `nil` when there is none to show.
    public var shownCount: Int? {
        switch status {
        case .ready: openCount
        case .withheld: withheldCount
        case .notReady, .signedOut, .otherAccount, .gone: nil
        }
    }

    /// The content at `now`.
    /// - Parameters:
    ///   - state: the app's latest state (``SharedContainer/readState()``).
    ///   - queued: the completions and reopens waiting in the queue
    ///     (``SharedContainer/queuedCompletions()``); other commands are not looked at.
    public static func make(
        state: SharedTodayState?, queued: [ExtensionCommand], now: Date, calendar: Calendar
    ) -> WidgetTodayContent {
        guard let state, state.version == ExtensionSchema.version else { return WidgetTodayContent(status: .notReady) }
        if state.isWithheld {
            return WidgetTodayContent(
                status: .withheld, withheldCount: state.withheldAccount?.today?.openCount(at: now))
        }
        guard let account = state.account else { return WidgetTodayContent(status: .signedOut) }
        let context = state.today.dayContext(at: now, in: calendar)
        let completed = WidgetCompletion.checks(by: queued, of: account.id)
        let completedEarlier = WidgetCompletion.checked(by: queued, of: account.id, before: context)
        let blocked = Set(state.notCompletableTaskIDs)
        let snapshot = state.today.rebucketed(now: now, calendar: calendar)
        let open = snapshot.items.filter {
            !$0.isCompleted && !completedEarlier.contains(ShownTask($0.id, namesake: $0.namesake))
        }
        // The app's order is Overdue, Today, This Evening. After the day turned, rows that became
        // overdue move up, and each group is sorted again: a day's tasks join after the others.
        let groups = [
            open.filter(\.isOverdue), open.filter { !$0.isOverdue && !$0.isInEvening },
            open.filter { !$0.isOverdue && $0.isInEvening },
        ]
        let ordered = groups.flatMap { sorted($0, today: context.today, calendar: calendar) }
        let rows = ordered.map { item in
            let completion = completed[ShownTask(item.id, namesake: item.namesake)]
            return Row(
                id: item.id, title: item.title, due: item.due, deadline: item.deadline, isOverdue: item.isOverdue,
                isEvening: item.isInEvening && !item.isOverdue, priority: item.priorityLevel,
                isCompleted: completion != nil, canComplete: !blocked.contains(item.id), namesake: item.namesake,
                completion: completion)
        }
        let openCount = rows.count { !$0.isCompleted } + snapshot.hiddenCount
        return WidgetTodayContent(
            status: .ready, account: account, rows: rows, openCount: openCount, updatedAt: state.today.generatedAt,
            freshness: state.today.freshness(now: now, calendar: calendar), dayStart: state.today.dayStart)
    }

    /// The rows of one group in the app's order (``TodayBucketing/buckets(for:now:calendar:)``): by day,
    /// then time, all-day first, those without a due date last. A task that is overdue only by its
    /// deadline counts by that. Rows that are equal in this stay in the order they came in: the app's
    /// own position is not in the state.
    private static func sorted(
        _ items: [TodaySnapshot.Item], today: CalendarDay, calendar: Calendar
    ) -> [TodaySnapshot.Item] {
        let keyed = items.enumerated().map { index, item in
            let due = item.due?.local(in: calendar)
            let isByDeadline = item.isOverdue && !(due.map { $0.date < today } ?? false)
            return (
                day: isByDeadline ? item.deadline : due?.date, time: isByDeadline ? nil : due?.time, index: index,
                item: item
            )
        }
        return keyed.sorted { a, b in
            if a.day != b.day {
                guard let first = a.day, let second = b.day else { return a.day != nil }
                return first < second
            }
            if a.time != b.time {
                guard let first = a.time, let second = b.time else { return a.time == nil }
                return first < second
            }
            return a.index < b.index
        }.map(\.item)
    }

    /// The account's day at `now` (``dayStart``): the day the list is of, which a due line
    /// on it leaves unsaid.
    public func today(at now: Date, calendar: Calendar) -> CalendarDay {
        DayContext(at: now, calendar: calendar, dayStart: dayStart).today
    }

    /// When the app built the state, as shown at `now`: the time, with the date on another day
    /// (``WatchFormatting/updatedTime(_:now:locale:calendar:)``).
    public func updatedText(at now: Date, locale: Locale, calendar: Calendar) -> String? {
        updatedAt.map { WatchFormatting.updatedTime($0, now: now, locale: locale, calendar: calendar) }
    }

    /// Where tapping the widget beside its rows takes the user: the list it is set to. A withheld one
    /// opens Today like every withheld widget, as nothing of its list may be used outside the app.
    public var link: ExtensionLink {
        switch source {
        case .today, .list(nil, _): .today
        case let .list(id?, _): status == .withheld || status == .signedOut ? .today : .list(id)
        }
    }

    /// Where tapping `row` takes the user: its task in this content's account.
    public func link(to row: Row) -> ExtensionLink {
        guard let account, SharedAccount.isUsableID(account.id) else { return .today }
        return .task(row.id, account: account.id)
    }

    /// When the widget should look again without new data: the next start of the
    /// account's day after `now` (rows turn overdue, completed ones disappear). `nil`
    /// unless the content is ready.
    public static func nextDayStart(state: SharedTodayState?, now: Date, calendar: Calendar) -> Date? {
        guard let state, state.account != nil else { return nil }
        return state.today.dayContext(at: now, in: calendar).nextDayStart
    }

    /// The times a timeline made at `now` needs an entry for: now, and each start of the
    /// account's day up to the first one the state does not cover, where the widget begins to
    /// say so. At least the next day's, so a state that is too old already is looked at again.
    /// Empty unless the content is ready.
    public static func timelineDates(state: SharedTodayState?, now: Date, calendar: Calendar) -> [Date] {
        guard let state, state.version == ExtensionSchema.version, state.account != nil else { return [] }
        let context = state.today.dayContext(at: now, in: calendar)
        let covered = state.today.coveredThrough.map { context.today.days(until: $0) } ?? 0
        let last = min(max(covered, 0) + 1, maximumTimelineDays)
        return [now] + (1...last).compactMap { context.start(of: context.today.adding(days: $0)) }
    }

    /// Enough for the days the app sends; a wrong clock must not make a timeline of years.
    static let maximumTimelineDays = TodayAhead.sharedDays + 2
}

/// The Today widget's timeline made at one moment from what it read in the shared folder
/// (audit R7): its entries, and when WidgetKit should ask again.
///
/// - **An account's list:** an entry now and at each of the account's day starts the state
///   covers (``WidgetTodayContent/timelineDates(state:now:calendar:)``), asked again after the
///   last one. What the widget checked off comes from the compact completions
///   (``SharedContainer/queuedCompletions()``): no share is opened for it.
/// - **Signed out, or nothing from the app yet:** one entry, asked again only when the app
///   reloads the widget, which it does whenever it writes a state.
/// - **Withheld** (issue #81): the same, with a second entry where the number's day ends, which
///   shows none (``SharedWithheldAccount/TodayCount/validUntil``).
/// - **Could not be read now** (before the first unlock after a restart, an I/O error), or whose
///   it is could not be looked up (``SharedContainer/stateReadForTimeline()``): the state shows
///   as not ready and the queue as nothing checked off, never as an empty list or a signed-out
///   account, and the widget looks again after ``retryInterval``, at most that often while the
///   problem lasts.
public struct WidgetTodayTimeline: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var date: Date
        public var content: WidgetTodayContent

        public init(date: Date, content: WidgetTodayContent) {
            self.date = date
            self.content = content
        }
    }

    /// When WidgetKit should ask for the next timeline.
    public enum Reload: Hashable, Sendable {
        /// After the last entry.
        case atEnd
        /// Only when the app reloads the widget.
        case never
        /// At this time, to read again what could not be read.
        case after(Date)
    }

    /// Never empty; the first one is at the moment the timeline was made.
    public var entries: [Entry]
    public var reload: Reload

    /// How long the widget waits before it reads again what it could not read.
    public static let retryInterval: TimeInterval = 15 * 60

    /// The timeline at `now` from what was read.
    /// - Parameters:
    ///   - state: the Today state (``SharedContainer/stateRead()``).
    ///   - completions: the widget's queued completions (``SharedContainer/queuedCompletions()``);
    ///     `nil` when not read, which only an account's list needs.
    public static func make(
        state: SharedContainer.StateRead, completions: SharedContainer.CompletionsRead?, now: Date,
        calendar: Calendar
    ) -> WidgetTodayTimeline {
        let current: SharedTodayState
        switch state {
        case .missing:
            return WidgetTodayTimeline(entries: [Entry(date: now, content: .notReady)], reload: .never)
        case .unavailable:
            return WidgetTodayTimeline(
                entries: [Entry(date: now, content: .notReady)], reload: .after(now.addingTimeInterval(retryInterval)))
        case let .state(state):
            current = state
        }
        let dates = WidgetTodayContent.timelineDates(state: current, now: now, calendar: calendar)
        guard !dates.isEmpty else {
            // Signed out or withheld: the app reloads the widget when that changes.
            var moments = [now]
            if current.isWithheld, let end = current.withheldAccount?.today?.validUntil, end > now {
                moments.append(end)
            }
            let entries = moments.map { date in
                Entry(
                    date: date,
                    content: WidgetTodayContent.make(state: current, queued: [], now: date, calendar: calendar))
            }
            return WidgetTodayTimeline(entries: entries, reload: .never)
        }
        let queued = completions?.commands
        let entries = dates.map { date in
            Entry(
                date: date,
                content: WidgetTodayContent.make(state: current, queued: queued ?? [], now: date, calendar: calendar))
        }
        return WidgetTodayTimeline(
            entries: entries, reload: queued == nil ? .after(now.addingTimeInterval(retryInterval)) : .atEnd)
    }

    /// Reads the shared folder and makes the timeline at `now`: the state, and the queue's
    /// completions only for an account's list. `nil` (no App Group) reads as nothing written.
    public static func read(from container: SharedContainer?, now: Date, calendar: Calendar) -> WidgetTodayTimeline {
        guard let container else { return make(state: .missing, completions: nil, now: now, calendar: calendar) }
        let state = container.stateReadForTimeline()
        var completions: SharedContainer.CompletionsRead?
        if case let .state(current) = state, current.account != nil {
            completions = container.queuedCompletions()
        }
        return make(state: state, completions: completions, now: now, calendar: calendar)
    }
}

extension WidgetTodayContent {
    /// Nothing from the app yet: "Open OpenTodo to show Today here."
    static let notReady = WidgetTodayContent(status: .notReady)
}

/// A completion made in the Today widget (issue #60).
///
/// The widget's button carries the account whose row it was drawn for. The system runs the
/// button's intent later, when the app may have another account open: the timeline entry on
/// screen is then stale, and the task ID it names can be another task there. So the
/// completion is only queued while the app's state still names that very account; anything
/// else queues nothing, and the widget reloads with the state as it is now.
public enum WidgetCompletion {
    /// The rows of `account` that `queued` leaves checked off.
    ///
    /// A reopen can coexist with a completion while a withdrawal is retrying or the earlier folder was
    /// unreadable, so the queue is applied in the intake's order.
    /// - Parameter day: only those checked off before its today, which the widget does not list any more.
    static func checked(
        by queued: [ExtensionCommand], of account: String, before day: DayContext? = nil
    ) -> Set<ShownTask> {
        let checks = checks(by: queued, of: account)
        guard let day else { return Set(checks.keys) }
        return Set(checks.lazy.filter { day.day(of: $0.value.issuedAt) < day.today }.map(\.key))
    }

    /// The rows of `account` that `queued` leaves checked off, each with the completion that does it.
    static func checks(
        by queued: [ExtensionCommand], of account: String
    ) -> [ShownTask: ExtensionCommand.Reference] {
        var checks: [ShownTask: ExtensionCommand.Reference] = [:]
        for command in queued where command.accountID == account {
            switch command.action {
            case .complete: checks[command.shown] = ExtensionCommand.Reference(command)
            case .reopen: checks[command.shown] = nil
            case .create: continue
            }
        }
        return checks
    }

    public enum Refusal: Error, Hashable, Sendable {
        /// No readable state, or nobody is signed in.
        case notReady
        /// The button names no account (a timeline entry of a build before issue #60).
        case unowned
        /// Another account is signed in now than the one the row was drawn for.
        case otherAccount
        /// Not a task ID.
        case malformedTask
        /// A task the widget may not complete (a repeating series).
        case notCompletable
    }

    /// The command to queue for a tap on the completion button of `taskID`, drawn for
    /// `account`, with the app's state as it is now.
    /// - Parameters:
    ///   - namesake: of the row the button was drawn for (``WidgetTodayContent/Row/namesake``).
    ///   - lists: what widgets show besides Today (``SharedContainer/shownWidgetLists()``): a task that
    ///     can't be completed there is refused, whichever widget the tap was in.
    public static func command(
        taskID: String, namesake: String? = nil, drawnFor account: String?, state: SharedTodayState?,
        lists: SharedWidgetLists? = nil, at date: Date, id: CommandID = .generate()
    ) -> Result<ExtensionCommand, Refusal> {
        guard let state, state.version == ExtensionSchema.version, let current = state.account else {
            return .failure(.notReady)
        }
        guard let account, SharedAccount.isUsableID(account) else { return .failure(.unowned) }
        guard current.id == account else { return .failure(.otherAccount) }
        let task = TaskID(taskID)
        guard task.isWellFormed else { return .failure(.malformedTask) }
        guard !state.notCompletableTaskIDs.contains(task),
            lists?.lists.contains(where: { $0.notCompletableTaskIDs.contains(task) }) != true
        else { return .failure(.notCompletable) }
        return .success(
            ExtensionCommand(
                id: id, accountID: current.id, action: .complete(task), issuedAt: date, source: .widget,
                namesake: namesake))
    }

    /// What a tap on the checked circle of a row does (audit G-3).
    public struct Reopening: Hashable, Sendable {
        /// Queue it: the app reopens the task if it took a completion of it in meanwhile,
        /// which the widget cannot know (the row on screen may be of an older timeline
        /// entry, and the app may be taking the completion in at this very moment).
        public var command: ExtensionCommand
        /// The task's completions still queued: remove them, so the app never performs them.
        public var withdrawn: [CommandID]

        public init(command: ExtensionCommand, withdrawn: [CommandID]) {
            self.command = command
            self.withdrawn = withdrawn
        }
    }

    /// What to do for a tap on the checked circle of `taskID`, drawn for `account`, with the
    /// app's state and queue as they are now: take back the completions the app has not
    /// taken in yet and queue a reopen for the one it may have. Refused like a completion
    /// when another account is signed in now.
    ///
    /// The reopen names the completion it takes back when its time is not after that one's
    /// (``ExtensionCommand/follows``), so it counts also when the clock was set back in between.
    /// - Parameters:
    ///   - namesake: of the row, as for ``command(taskID:namesake:drawnFor:state:at:id:)``.
    ///   - completion: what checked the row on screen (``WidgetTodayContent/Row/completion``), which the
    ///     app may have taken in already; `nil` for a row drawn by an earlier build.
    public static func reopen(
        taskID: String, namesake: String? = nil, completion: ExtensionCommand.Reference? = nil,
        drawnFor account: String?, state: SharedTodayState?, queued: [ExtensionCommand],
        at date: Date, id: CommandID = .generate()
    ) -> Result<Reopening, Refusal> {
        guard let state, state.version == ExtensionSchema.version, let current = state.account else {
            return .failure(.notReady)
        }
        guard let account, SharedAccount.isUsableID(account) else { return .failure(.unowned) }
        guard current.id == account else { return .failure(.otherAccount) }
        let task = TaskID(taskID)
        guard task.isWellFormed else { return .failure(.malformedTask) }
        let withdrawn = queued.filter {
            $0.accountID == account && $0.source == .widget && $0.action == .complete(task) && $0.namesake == namesake
        }.map(\.id)
        var command = ExtensionCommand(
            id: id, accountID: account, action: .reopen(task), issuedAt: date, source: .widget, namesake: namesake
        ).placed(after: queued)
        if command.follows == nil, let completion, date <= completion.issuedAt { command.follows = completion }
        return .success(Reopening(command: command, withdrawn: withdrawn))
    }
}
