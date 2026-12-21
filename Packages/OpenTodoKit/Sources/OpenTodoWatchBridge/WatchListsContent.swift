import Foundation
import OpenTodoModel

/// What the Watch shows of the lists next to Today (issue #97): the snapshot's ``WatchLists``
/// on the Watch's day, with the Watch's own changes on top. Pure values, as ``WatchTodayContent``.
public struct WatchListsContent: Hashable, Sendable {
    public typealias Row = WatchTodayContent.Row

    /// Rows under one heading.
    public struct Section: Hashable, Sendable, Identifiable {
        /// The day in ``WatchListID/upcoming``; `nil` elsewhere.
        public var day: CalendarDay?
        public var rows: [Row]
        public var id: CalendarDay? { day }
    }

    public struct List: Hashable, Sendable, Identifiable {
        public var id: WatchListID
        /// A project's name; `nil` for the Inbox and the next seven days.
        public var name: String?
        public var sections: [Section]
        /// Open tasks the snapshot had no room for ("3 more on iPhone").
        public var hiddenCount: Int
        /// Open tasks, the hidden ones included.
        public var openCount: Int { hiddenCount + rows.count { !$0.isCompleted } }
        public var rows: [Row] { sections.flatMap(\.rows) }

        public func row(for id: TaskID) -> Row? {
            sections.lazy.flatMap(\.rows).first { $0.id == id }
        }
    }

    public var workspace: WatchLists.Workspace?
    public var lists: [List]
    /// When the iPhone built the lists.
    public var updatedAt: Date
    /// `false` when they are of an earlier day: the Watch then says so, and never that a list is
    /// empty.
    public var isCurrent: Bool

    public func list(_ id: WatchListID) -> List? {
        lists.first { $0.id == id }
    }

    /// `nil` without lists: signed out, withheld, before the first snapshot, or with an iPhone app
    /// from before issue #97.
    ///
    /// - Parameter snapshot: as received, not re-bucketed.
    public init?(snapshot: TodaySnapshot, queue: WatchCommandQueue, now: Date, calendar: Calendar) {
        guard let source = snapshot.lists, snapshot.accountKey != nil, !snapshot.isSignedOut, !snapshot.isWithheld
        else { return nil }
        let applied = Set(snapshot.appliedCommandIDs)
        let queue = queue.visible(to: snapshot.phoneAccount)
        let index = queue.index(applied: applied)
        let context = snapshot.dayContext(at: now, in: calendar)
        let accountNow = context.accountTime(now)
        let dayStartMinutes = snapshot.dayStartMinutes ?? 0
        func makeRow(_ item: TodaySnapshot.Item) -> Row {
            var item = item
            item.isOverdue = item.bucket(now: accountNow, calendar: calendar) == .overdue
            item.isCompleted = index.isCompleted(item.id, base: item.isCompleted)
            return Row(
                item: item,
                due: WatchDueSummary(
                    listed: item, now: accountNow, calendar: calendar, dayStartMinutes: dayStartMinutes),
                change: index.latestChange(for: item.id)?.state)
        }
        let items = Dictionary(source.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        lists = source.lists.map { list in
            let sent = list.groups.flatMap(\.taskIDs).compactMap { items[$0] }
            let hidden = max(0, list.openCount - sent.count { !$0.isCompleted })
            var sections = list.groups.compactMap { group -> Section? in
                // A day that has come is Today's.
                if let day = group.day, day <= context.today { return nil }
                let rows = group.taskIDs.compactMap { items[$0] }.filter { item in
                    // Completed rows stay for the day only.
                    guard item.isCompleted, let completedAt = item.completedAt else { return true }
                    return context.day(of: completedAt) == context.today
                }
                return rows.isEmpty ? nil : Section(day: group.day, rows: rows.map(makeRow))
            }
            if list.id == .inbox, source.workspace?.isDefault ?? true {
                // Dictated here and not in the iPhone's Inbox yet. A task with a date never is.
                let waiting = queue.changes.filter { change in
                    guard change.command.kind == .createFromDictation, change.command.accountKey != nil,
                        change.command.recognised?.due == nil, !applied.contains(change.id), items[change.taskID] == nil
                    else { return false }
                    if case .rejected = change.state { return false }
                    return true
                }
                let rows = waiting.map {
                    makeRow(
                        TodaySnapshot.Item(
                            id: $0.taskID, title: $0.command.dictatedTitle ?? "", due: nil, isOverdue: false))
                }
                if sections.isEmpty {
                    if !rows.isEmpty { sections = [Section(rows: rows)] }
                } else {
                    sections[sections.endIndex - 1].rows += rows
                }
            }
            return List(id: list.id, name: list.name, sections: sections, hiddenCount: hidden)
        }
        workspace = source.workspace
        updatedAt = snapshot.generatedAt
        isCurrent = snapshot.freshness(now: now, calendar: calendar) == .current
    }
}

extension WatchDueSummary {
    /// The due line of a row outside Today: as in Today for what is due by today, else the day.
    /// - Parameter now: already moved back by the account's day start.
    init(listed item: TodaySnapshot.Item, now: Date, calendar: Calendar, dayStartMinutes: Int) {
        if let bucket = item.bucket(now: now, calendar: calendar), bucket != .upcoming {
            self.init(item: item, now: now, calendar: calendar)
        } else if let due = item.due {
            self = .scheduled(due, dayStartMinutes: dayStartMinutes)
        } else if let deadline = item.deadline {
            self = .deadline(deadline)
        } else {
            self = .undated
        }
    }
}
