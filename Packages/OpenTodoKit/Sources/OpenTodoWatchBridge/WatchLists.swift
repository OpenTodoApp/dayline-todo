import Foundation
import OpenTodoModel

// The lists next to Today on the Watch (issue #97, docs/watch-lists.md): the Inbox, the next
// seven days and up to three favorite projects. They travel inside ``TodaySnapshot``, so they
// have its account, its order and its privacy.

/// One of the lists, as text on the wire: `inbox`, `upcoming` or `project:<id>`.
public enum WatchListID: Hashable, Sendable, Codable {
    case inbox
    /// The seven days after today.
    case upcoming
    case project(ProjectID)

    private static let projectPrefix = "project:"

    public var wireValue: String {
        switch self {
        case .inbox: "inbox"
        case .upcoming: "upcoming"
        case let .project(id): Self.projectPrefix + id.rawValue
        }
    }

    /// `nil` for a list this build does not know.
    public init?(wireValue: String) {
        switch wireValue {
        case "inbox": self = .inbox
        case "upcoming": self = .upcoming
        default:
            guard wireValue.hasPrefix(Self.projectPrefix) else { return nil }
            let id = wireValue.dropFirst(Self.projectPrefix.count)
            guard !id.isEmpty else { return nil }
            self = .project(ProjectID(String(id)))
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let id = Self(wireValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown Watch list")
        }
        self = id
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }
}

/// The Watch's lists next to Today, of one account and one workspace.
///
/// - A task in several lists travels once (``tasks``); the lists name it by ID.
/// - Bounded: at most ``maximumProjectCount`` projects, ``maximumRowCount`` rows a list and
///   ``maximumBytes`` in all. What is left out still counts (``List/openCount``).
/// - Made valid by ``init(workspace:tasks:lists:)``, also when decoded: every list once, every
///   task once a list, no ID without its task.
public struct WatchLists: Hashable, Sendable, Codable {
    /// The most projects the Watch shows.
    public static let maximumProjectCount = 3
    /// The most rows of one list, completed ones included.
    public static let maximumRowCount = 25
    /// The most rows of one list that were completed on the Watch today.
    static let maximumCompletedRowCount = 5
    /// The days of ``WatchListID/upcoming``, from tomorrow.
    public static let upcomingDayCount = 7
    /// The most bytes the encoded lists take of a snapshot (``WatchSchema/maximumSnapshotBodyBytes``).
    static let maximumBytes = 24 * 1_024
    /// The most UTF-8 bytes of a project's or workspace's name.
    static let maximumNameBytes = 180

    /// The workspace the lists are of. `nil` for an account with one workspace or none.
    public struct Workspace: Hashable, Sendable, Codable {
        public var id: WorkspaceID
        /// The name to show, already in the iPhone's language when it is the untouched default.
        public var name: String
        /// Tasks without a project or workspace belong here, those dictated on the Watch too.
        public var isDefault: Bool

        public init(id: WorkspaceID, name: String, isDefault: Bool) {
            self.id = id
            self.name = name
            self.isDefault = isDefault
        }
    }

    /// Rows under one heading: a day of ``WatchListID/upcoming``, else the whole list.
    public struct Group: Hashable, Sendable, Codable {
        public var day: CalendarDay?
        public var taskIDs: [TaskID]

        public init(day: CalendarDay? = nil, taskIDs: [TaskID]) {
            self.day = day
            self.taskIDs = taskIDs
        }
    }

    public struct List: Hashable, Sendable, Codable, Identifiable {
        public var id: WatchListID
        /// The project's name; `nil` for the lists the Watch names itself.
        public var name: String?
        public var groups: [Group]
        /// Every open task of the list, those left out included.
        public var openCount: Int

        public init(id: WatchListID, name: String? = nil, groups: [Group], openCount: Int) {
            self.id = id
            self.name = name
            self.groups = groups
            self.openCount = openCount
        }

        var rowCount: Int { groups.reduce(0) { $0 + $1.taskIDs.count } }
    }

    public private(set) var workspace: Workspace?
    /// The tasks of all lists, each once.
    public private(set) var tasks: [TodaySnapshot.Item]
    public private(set) var lists: [List]

    public init(workspace: Workspace? = nil, tasks: [TodaySnapshot.Item], lists: [List]) {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<WatchListID>()
        var projectCount = 0
        self.workspace = workspace.map { workspace in
            var workspace = workspace
            workspace.name = workspace.name.shortened(toBytes: Self.maximumNameBytes)
            return workspace
        }
        self.lists = lists.compactMap { list in
            guard list.id.wireValue.utf8.count <= WatchSchema.maximumIdentifierBytes else { return nil }
            if case .project = list.id {
                guard projectCount < Self.maximumProjectCount else { return nil }
            }
            guard seen.insert(list.id).inserted else { return nil }
            if case .project = list.id { projectCount += 1 }
            var rows = Set<TaskID>()
            var list = list
            list.name = list.name?.shortened(toBytes: Self.maximumNameBytes)
            list.groups = list.groups.compactMap { group in
                let ids = group.taskIDs.filter { id in
                    byID[id] != nil && rows.count < Self.maximumRowCount && rows.insert(id).inserted
                }
                return ids.isEmpty ? nil : Group(day: group.day, taskIDs: ids)
            }
            let shown = rows.count { byID[$0]?.isCompleted == false }
            list.openCount = max(list.openCount, shown)
            return list
        }
        self.tasks = tasks
        keepListedTasks()
    }

    private enum CodingKeys: String, CodingKey {
        case workspace, tasks, lists
    }

    /// A list this build cannot read (a newer iPhone app's) is left out, the others stay.
    private struct Readable: Decodable {
        let list: List?

        init(from decoder: any Decoder) throws {
            list = try? List(from: decoder)
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            workspace: try container.decodeIfPresent(Workspace.self, forKey: .workspace),
            tasks: try container.decode([TodaySnapshot.Item].self, forKey: .tasks),
            lists: try container.decode([Readable].self, forKey: .lists).compactMap(\.list))
    }

    public func list(_ id: WatchListID) -> List? {
        lists.first { $0.id == id }
    }

    /// The lists each task is in, with its day there.
    var places: [TaskID: [WatchListRow.Place]] {
        var places: [TaskID: [WatchListRow.Place]] = [:]
        for list in lists {
            for group in list.groups {
                for id in group.taskIDs {
                    places[id, default: []].append(WatchListRow.Place(list: list.id, day: group.day))
                }
            }
        }
        return places
    }

    /// Drops the tasks no list names, and repeated ones.
    /// ``TodaySnapshot/setNamesakes(_:)`` for these rows.
    mutating func setNamesakes(_ namesakes: [TaskID: TaskNamesake]) {
        for index in tasks.indices { tasks[index].setNamesake(from: namesakes) }
    }

    private mutating func keepListedTasks() {
        var listed = Set(lists.flatMap(\.groups).flatMap(\.taskIDs))
        tasks = tasks.filter { listed.remove($0.id) != nil }
    }

    // MARK: Size

    /// The lists within `limit` bytes: long titles shortened, then rows left out from the end of
    /// the longest list (``dropOneRow()``), no more than needed. `nil` if even that is not enough.
    ///
    /// Every row left out makes the JSON shorter, so the fewest rows to leave out are found by
    /// halving, not by encoding the lists again after each row: five full lists (125 rows) are
    /// encoded at most eight times.
    ///
    /// - Parameter size: the encoded size, `nil` when the lists cannot be encoded.
    func withinWireLimit(
        _ limit: Int = WatchLists.maximumBytes, size: (WatchLists) -> Int? = WatchLists.encodedSize
    ) -> WatchLists? {
        var whole = self
        for index in whole.tasks.indices {
            whole.tasks[index].title = whole.tasks[index].title.shortened(toBytes: WatchSchema.maximumTitleBytes)
        }
        guard let wholeSize = size(whole) else { return nil }
        if wholeSize <= limit { return whole }
        var tooLarge = whole
        var fitting: WatchLists?
        // It is not known yet whether `tooLarge` fits with 1...`untested` rows less. With one more
        // than that it does (`fitting`), or there are no more rows.
        var untested = tooLarge.lists.reduce(0) { $0 + $1.rowCount }
        while untested > 0 {
            let count = (untested + 1) / 2
            var candidate = tooLarge
            for _ in 0..<count {
                guard candidate.dropOneRow() else { return nil }
            }
            guard let bytes = size(candidate) else { return nil }
            if bytes <= limit {
                fitting = candidate
                untested = count - 1
            } else {
                tooLarge = candidate
                untested -= count
            }
        }
        return fitting
    }

    static func encodedSize(_ lists: WatchLists) -> Int? {
        try? WatchMessageCoder.encode(lists).count
    }

    /// Leaves out the last row of the longest list; an open one then counts as "more on
    /// iPhone". `false` when there is none.
    mutating func dropOneRow() -> Bool {
        guard let longest = lists.indices.max(by: { lists[$0].rowCount < lists[$1].rowCount }),
            var group = lists[longest].groups.popLast()
        else { return false }
        group.taskIDs.removeLast()
        if !group.taskIDs.isEmpty { lists[longest].groups.append(group) }
        keepListedTasks()
        return true
    }
}

extension String {
    /// Cut between characters to at most `limit` bytes of UTF-8, ending with "…" when cut.
    package func shortened(toBytes limit: Int) -> String {
        guard utf8.count > limit else { return self }
        let ellipsis = "…"
        let budget = limit - ellipsis.utf8.count
        var kept = Substring()
        var bytes = 0
        for character in self {
            let size = String(character).utf8.count
            guard bytes + size <= budget else { break }
            bytes += size
            kept.append(character)
        }
        return String(kept) + ellipsis
    }
}

/// What the iPhone app hands the bridge for ``WatchLists``: the open tasks of one workspace,
/// without those the lists hide. The app fills it only for an account whose content may leave
/// the app.
public struct WatchListSource: Hashable, Sendable {
    public struct Project: Hashable, Sendable {
        public var id: ProjectID
        public var name: String
        public var tasks: [TaskItem]

        public init(id: ProjectID, name: String, tasks: [TaskItem]) {
            self.id = id
            self.name = name
            self.tasks = tasks
        }
    }

    public var workspace: WatchLists.Workspace?
    public var inbox: [TaskItem]
    public var upcoming: [UpcomingDay]
    /// The favorite projects, in their order.
    public var projects: [Project]

    public init(
        workspace: WatchLists.Workspace? = nil, inbox: [TaskItem], upcoming: [UpcomingDay], projects: [Project] = []
    ) {
        self.workspace = workspace
        self.inbox = inbox
        self.upcoming = upcoming
        self.projects = projects
    }

    /// The lists `task` is in, with its day.
    func places(of task: TaskID, after today: CalendarDay) -> [WatchListRow.Place] {
        sections(after: today).flatMap { section in
            section.groups.filter { $0.tasks.contains { $0.id == task } }
                .map { WatchListRow.Place(list: section.id, day: $0.day) }
        }
    }

    /// The task's row in each list that has it.
    func rows(of id: TaskID) -> [TaskItem] {
        (inbox + upcoming.flatMap(\.tasks) + projects.flatMap(\.tasks)).filter { $0.id == id }
    }

    fileprivate struct Section {
        var id: WatchListID
        var name: String?
        var groups: [(day: CalendarDay?, tasks: [TaskItem])]
    }

    fileprivate func sections(after today: CalendarDay) -> [Section] {
        let last = today.adding(days: WatchLists.upcomingDayCount)
        let days = upcoming.filter { $0.day > today && $0.day <= last }
        return [
            Section(id: .inbox, groups: [(nil, inbox)]),
            Section(id: .upcoming, groups: days.map { ($0.day, $0.tasks) }),
        ]
            + projects.prefix(WatchLists.maximumProjectCount).map {
                Section(id: .project($0.id), name: $0.name, groups: [(nil, $0.tasks)])
            }
    }
}

/// A row completed on the Watch: it stays in its lists, completed, for the rest of the day.
struct WatchListRow: Hashable, Sendable {
    struct Place: Hashable, Sendable {
        var list: WatchListID
        var day: CalendarDay?
    }

    var item: TodaySnapshot.Item
    var places: [Place]
}

extension WatchLists {
    /// The lists of `source` on the account's day `today`.
    public init(source: WatchListSource, today: CalendarDay) {
        self.init(source: source, today: today, completed: [])
    }

    /// The lists of `source` on the account's day `today`, with the rows in `completed` that are
    /// no longer open. An open row wins, as in Today: the task was reopened, or repeats.
    init(source: WatchListSource, today: CalendarDay, completed: [WatchListRow]) {
        var items: [TodaySnapshot.Item] = []
        let completed = completed.sorted {
            ($0.item.completedAt ?? .distantPast, $0.item.id) > ($1.item.completedAt ?? .distantPast, $1.item.id)
        }
        let sections = source.sections(after: today)
        let openAnywhere = Set(
            sections.flatMap(\.groups).flatMap(\.tasks).filter { !$0.isCompleted && !$0.isDeleted }.map(\.id))
        var lists: [List] = []
        for section in sections {
            let groups = section.groups.map { group in
                (day: group.day, tasks: group.tasks.filter { !$0.isCompleted && !$0.isDeleted })
            }
            let open = Set(groups.flatMap(\.tasks).map(\.id))
            let done = completed.compactMap { row -> (day: CalendarDay?, item: TodaySnapshot.Item)? in
                guard !openAnywhere.contains(row.item.id),
                    let place = row.places.first(where: { $0.list == section.id })
                else { return nil }
                return (place.day, row.item)
            }
            .prefix(Self.maximumCompletedRowCount)
            // Completed rows keep their room, as in Today.
            var room = Self.maximumRowCount - done.count
            var rows: [Group] = groups.map { group in
                let kept = group.tasks.prefix(room)
                room -= kept.count
                items += kept.map { TodaySnapshot.Item($0, isOverdue: false) }
                return Group(day: group.day, taskIDs: kept.map(\.id))
            }
            for (day, item) in done {
                items.append(item)
                if let index = rows.firstIndex(where: { $0.day == day }) {
                    rows[index].taskIDs.append(item.id)
                } else if let day, day > today {
                    rows.insert(
                        Group(day: day, taskIDs: [item.id]),
                        at: rows.firstIndex { ($0.day ?? day) > day } ?? rows.endIndex)
                }
            }
            lists.append(List(id: section.id, name: section.name, groups: rows, openCount: open.count))
        }
        self.init(workspace: source.workspace, tasks: items, lists: lists)
    }
}
