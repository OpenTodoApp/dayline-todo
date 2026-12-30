import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

// A widget that is set to the Inbox or a project (issue #128): the same rows, completions and day
// rules as Today, from the lists the app wrote next to it.

extension WidgetTodayContent {
    /// The list `id` at `now`.
    ///
    /// The Today state decides whether anything may be shown at all, as for every widget: signed out,
    /// withheld and "not written yet" are told from it. A list of an account that signed out for good is
    /// gone, whoever is signed in now. Then only the very list the widget is set to is looked up, in its
    /// own account. Neither another list nor Today's tasks or number ever takes its place.
    /// - Parameters:
    ///   - lists: `nil` when there are none to show now (``SharedContainer/widgetListsRead()``).
    ///   - isRetired: the list's account signed out on this device for good.
    public static func make(
        list id: WidgetListID, state: SharedTodayState?, lists: SharedWidgetLists?, isRetired: Bool = false,
        queued: [ExtensionCommand], now: Date, calendar: Calendar
    ) -> WidgetTodayContent {
        let unnamed = Source.list(id, id.place.unnamedTitle)
        func only(_ status: Status) -> WidgetTodayContent { WidgetTodayContent(status: status, source: unnamed) }
        guard let state, state.version == ExtensionSchema.version else { return only(.notReady) }
        // Its account never comes back under this ID, also when the same user signs in again.
        if isRetired { return only(.gone) }
        guard state.account != nil || state.isWithheld else { return only(.signedOut) }
        guard let account = state.account else {
            let open = state.withheldAccount?.id
            return only(open == nil || open == id.account ? .withheld : .otherAccount)
        }
        guard account.id == id.account else { return only(.otherAccount) }
        guard let lists, lists.version == ExtensionSchema.version, lists.account == account else {
            return only(.notReady)
        }
        guard let list = lists.list(id.place) else { return only(.gone) }

        let dayStart = DayStart(minutes: lists.dayStartMinutes ?? 0)
        let context = DayContext(at: now, calendar: calendar, dayStart: dayStart)
        let accountNow = context.accountTime(now)
        let completed = WidgetCompletion.checks(by: queued, of: account.id)
        let completedEarlier = WidgetCompletion.checked(by: queued, of: account.id, before: context)
        let blocked = Set(list.notCompletableTaskIDs)
        var dropped = 0
        let rows = list.items.compactMap { item -> Row? in
            let shown = ShownTask(item.id, namesake: item.namesake)
            guard !completedEarlier.contains(shown) else {
                dropped += 1
                return nil
            }
            return Row(
                id: item.id, title: item.title, due: item.due, deadline: item.deadline,
                isOverdue: item.bucket(now: accountNow, calendar: calendar) == .overdue, isEvening: false,
                priority: item.priorityLevel, isCompleted: completed[shown] != nil,
                canComplete: !blocked.contains(item.id), namesake: item.namesake, completion: completed[shown])
        }
        let done = rows.count(where: \.isCompleted)
        return WidgetTodayContent(
            status: .ready, account: account, rows: rows, openCount: max(0, list.openCount - dropped - done),
            updatedAt: lists.generatedAt,
            // A list does not end with the day as Today does, so it is never too old to be shown.
            freshness: context.today > lists.day ? .earlierDay : .current,
            dayStart: dayStart, source: .list(id, lists.title(of: list)))
    }
}

extension WidgetListPlace {
    /// What it is called where its name is not known or may not be shown.
    var unnamedTitle: WidgetListChoice.Title {
        switch self {
        case .inbox: .inbox(workspace: nil)
        case .project: .project(nil)
        }
    }
}

extension WidgetTodayTimeline {
    /// How many of the account's next days a list's timeline has an entry for: tasks turn overdue and
    /// completed ones disappear. After the last one the widget asks again.
    static let listDays = 2

    /// The timeline of a widget set to the list `id`, from what was read. As ``make(state:completions:now:calendar:)``.
    public static func make(
        list id: WidgetListID, state: SharedContainer.StateRead, lists: SharedContainer.WidgetListsRead,
        isRetired: Bool = false, completions: SharedContainer.CompletionsRead?, now: Date, calendar: Calendar
    ) -> WidgetTodayTimeline {
        var today: SharedTodayState?
        if case let .state(current) = state { today = current }
        var written: SharedWidgetLists?
        if case let .lists(current) = lists { written = current }
        func content(at date: Date) -> WidgetTodayContent {
            WidgetTodayContent.make(
                list: id, state: today, lists: written, isRetired: isRetired, queued: completions?.commands ?? [],
                now: date, calendar: calendar)
        }
        let first = content(at: now)
        guard first.status == .ready else {
            let isUnreadable = state == .unavailable || lists == .unavailable
            return WidgetTodayTimeline(
                entries: [Entry(date: now, content: first)],
                // The app reloads the widget when any of the other reasons ends.
                reload: isUnreadable && first.status == .notReady
                    ? .after(now.addingTimeInterval(retryInterval)) : .never)
        }
        let context = DayContext(at: now, calendar: calendar, dayStart: first.dayStart)
        let starts = (1...listDays).compactMap { context.start(of: context.today.adding(days: $0)) }
        let entries = [Entry(date: now, content: first)] + starts.map { Entry(date: $0, content: content(at: $0)) }
        return WidgetTodayTimeline(
            entries: entries,
            reload: completions?.commands == nil ? .after(now.addingTimeInterval(retryInterval)) : .atEnd)
    }

    /// The timeline of a widget whose setting this build can't read: it says so until it is set again.
    public static func unreadableList(at now: Date) -> WidgetTodayTimeline {
        let content = WidgetTodayContent(status: .gone, source: .list(nil, .project(nil)))
        return WidgetTodayTimeline(entries: [Entry(date: now, content: content)], reload: .never)
    }

    /// Reads the shared folder for a widget set to the list `id`.
    public static func read(
        list id: WidgetListID, from container: SharedContainer?, now: Date, calendar: Calendar
    ) -> WidgetTodayTimeline {
        guard let container else {
            return make(
                list: id, state: .missing, lists: .missing, completions: nil, now: now, calendar: calendar)
        }
        let state = container.stateReadForTimeline()
        guard case let .state(current) = state, current.account?.id == id.account else {
            // "Can't tell" is no sign-out: the widget then only asks to open the app.
            let isRetired = container.retirement(of: id.account) == .retired
            return make(
                list: id, state: state, lists: .missing, isRetired: isRetired, completions: nil, now: now,
                calendar: calendar)
        }
        return make(
            list: id, state: state, lists: container.widgetListsRead(), completions: container.queuedCompletions(),
            now: now, calendar: calendar)
    }
}
