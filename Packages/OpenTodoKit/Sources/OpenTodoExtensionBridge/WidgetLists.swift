import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

// The lists a Today widget can show instead of Today (issue #128): the Inbox and the projects of
// the open account, written by the app to `widget-lists.json` (`SharedContainer+WidgetLists.swift`).
// A widget's own setting names one of them (``WidgetListID``) and never changes by itself: a list
// that is gone stays chosen, and the widget says so.

/// A list within its account.
public enum WidgetListPlace: Hashable, Sendable, Codable {
    /// The Inbox of one workspace. `nil` is the account's default workspace, and the only Inbox of an
    /// account with one workspace or none.
    case inbox(WorkspaceID?)
    /// A project. Its ID alone does not always say which one: after a server restore another owner's
    /// project can have it (issue #81). `namesake` then tells the two apart
    /// (`RestoreMark.namesake(of:)`); `nil` for almost every project.
    case project(ProjectID, namesake: String?)

    public var isInbox: Bool {
        if case .inbox = self { return true }
        return false
    }

    /// Whether its IDs can be in a link and in a file.
    public var isWellFormed: Bool {
        switch self {
        case let .inbox(workspace): workspace?.isWellFormed ?? true
        case let .project(project, namesake): project.isWellFormed && (namesake?.utf8.count ?? 0) <= 64
        }
    }
}

/// A list a widget is set to, with the account it is in. Two accounts can use the same IDs, so it is
/// never looked up in another one.
public struct WidgetListID: Hashable, Sendable {
    /// ``SharedAccount/id``.
    public var account: String
    public var place: WidgetListPlace

    public init(account: String, place: WidgetListPlace) {
        self.account = account
        self.place = place
    }

    private static let prefix = "list.v1"
    /// Stands for "none", which no encoded ID is.
    private static let none = "-"

    /// The text the system keeps in the widget's settings, and the end of the widget's link. Every
    /// part is encoded, so no ID can run into the next one.
    public var rawValue: String {
        let parts =
            switch place {
            case let .inbox(workspace): ["inbox", Self.encoded(workspace?.rawValue)]
            case let .project(project, namesake): ["project", Self.encoded(project.rawValue), Self.encoded(namesake)]
            }
        return ([Self.prefix, Self.encoded(account)] + parts).joined(separator: ".")
    }

    /// `nil` for a text that names no list this build knows.
    public init?(rawValue: String) {
        guard rawValue.utf8.count <= 1_024, rawValue.hasPrefix(Self.prefix + ".") else { return nil }
        let parts = rawValue.dropFirst(Self.prefix.count + 1)
            .split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let account = Self.decoded(parts[0]), SharedAccount.isUsableID(account) else {
            return nil
        }
        let place: WidgetListPlace
        switch (parts[1], parts.count) {
        case ("inbox", 3) where parts[2] == Self.none:
            place = .inbox(nil)
        case ("inbox", 3):
            guard let workspace = Self.decoded(parts[2]) else { return nil }
            place = .inbox(WorkspaceID(workspace))
        case ("project", 4):
            guard let project = Self.decoded(parts[2]) else { return nil }
            let namesake = Self.decoded(parts[3])
            guard namesake != nil || parts[3] == Self.none else { return nil }
            place = .project(ProjectID(project), namesake: namesake)
        default: return nil
        }
        guard place.isWellFormed else { return nil }
        self.init(account: account, place: place)
    }

    /// Base64 with the letters a URL's path may have, which leaves "." and "-" alone free as marks:
    /// no encoded text is "-", as one byte already takes two letters.
    private static func encoded(_ text: String?) -> String {
        guard let text else { return none }
        return Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decoded(_ text: String) -> String? {
        guard text != none, !text.isEmpty else { return nil }
        let padding = String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: standard + padding), let decoded = String(data: data, encoding: .utf8),
            !decoded.isEmpty, encoded(decoded) == text
        else { return nil }
        return decoded
    }
}

/// The open account's lists for the widgets, written by the app (``SharedContainer/writeWidgetLists(_:)``).
///
/// Only ever of an account whose Today list is in the folder with its titles, so never of an
/// encrypted one (issue #81), and it leaves the folder with that list.
///
/// Every list is in here, not only the chosen ones: a widget that was just set to another project has
/// its tasks at once, while the app does not run.
public struct SharedWidgetLists: Hashable, Sendable, Codable {
    /// The most rows of a list that a widget shows: more than fit the largest one at the smallest
    /// text, so a few can be checked off there before the app runs again.
    public static let maximumRowCount = 24
    /// About how many rows all lists have together. With many projects each one has fewer, but at least
    /// ``minimumRowCount``; the lists that widgets show always have ``maximumRowCount``.
    public static let sharedRowCount = 1_500
    public static let minimumRowCount = 5
    /// The most lists. What is left out can't be chosen.
    public static let maximumListCount = 500
    /// The most UTF-8 bytes of a title and of a name. No widget shows more of one.
    static let maximumTitleBytes = 400
    static let maximumNameBytes = 180

    public struct Workspace: Hashable, Sendable, Codable {
        public var id: WorkspaceID
        /// The name to show, already in the app's language when it is the untouched default.
        public var name: String

        public init(id: WorkspaceID, name: String) {
            self.id = id
            self.name = name.shortened(toBytes: SharedWidgetLists.maximumNameBytes)
        }
    }

    public struct List: Hashable, Sendable, Codable {
        public var place: WidgetListPlace
        /// The project's name; `nil` for an Inbox, which the widget names itself.
        public var name: String?
        /// The project it is part of, to tell projects with the same name apart.
        public var parentName: String?
        /// The workspace it is in now (``SharedWidgetLists/workspaces``); `nil` with one or none.
        public var workspace: WorkspaceID?
        /// The first open tasks, in the app's order.
        public var items: [TodaySnapshot.Item]
        /// Every open task of the list, those left out included.
        public var openCount: Int
        /// Tasks of ``items`` that cannot be completed here (a repeating series, issue #77).
        public var notCompletableTaskIDs: [TaskID]

        public init(
            place: WidgetListPlace, name: String? = nil, parentName: String? = nil, workspace: WorkspaceID? = nil,
            items: [TodaySnapshot.Item], openCount: Int? = nil, notCompletableTaskIDs: [TaskID] = []
        ) {
            self.place = place
            self.name = name?.shortened(toBytes: SharedWidgetLists.maximumNameBytes)
            self.parentName = parentName?.shortened(toBytes: SharedWidgetLists.maximumNameBytes)
            self.workspace = workspace
            self.items = items.map { item in
                var item = item
                item.title = item.title.shortened(toBytes: SharedWidgetLists.maximumTitleBytes)
                return item
            }
            self.openCount = max(openCount ?? items.count, items.count)
            self.notCompletableTaskIDs = notCompletableTaskIDs
        }
    }

    public var version: Int
    public var account: SharedAccount
    /// When the app read the lists.
    public var generatedAt: Date
    /// The account's day at ``generatedAt``. Part of what the file says, so it is written again on a new
    /// day and the widget doesn't call a list old that the app has just checked.
    public var day: CalendarDay
    /// As in ``TodaySnapshot/dayStartMinutes``.
    public var dayStartMinutes: Int?
    /// The account's workspaces in the switcher's order; empty with one or none.
    public var workspaces: [Workspace]
    /// In the order the widget's settings offer them.
    public var lists: [List]

    public init(
        account: SharedAccount, generatedAt: Date, day: CalendarDay, dayStartMinutes: Int? = nil,
        workspaces: [Workspace] = [], lists: [List], version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.account = account
        self.generatedAt = generatedAt
        self.day = day
        self.dayStartMinutes = dayStartMinutes
        self.workspaces = workspaces
        var seen: Set<WidgetListPlace> = []
        self.lists = Array(
            lists.filter { $0.place.isWellFormed && seen.insert($0.place).inserted }.prefix(Self.maximumListCount))
    }

    public func list(_ place: WidgetListPlace) -> List? { lists.first { $0.place == place } }

    public func workspaceName(of list: List) -> String? {
        list.workspace.flatMap { id in workspaces.first { $0.id == id }?.name }
    }

    /// `true` when both show the same thing (only ``generatedAt`` may differ).
    func hasSameContent(as other: SharedWidgetLists) -> Bool {
        var other = other
        other.generatedAt = generatedAt
        return self == other
    }

    /// The lists that a widget would draw differently with `other`, those only one of them has included.
    func changes(from other: SharedWidgetLists?) -> Set<WidgetListPlace> {
        let own = Dictionary(lists.map { ($0.place, $0) }, uniquingKeysWith: { first, _ in first })
        guard let other, other.account == account, other.day == day, other.dayStartMinutes == dayStartMinutes else {
            return Set(own.keys).union(other.map { $0.lists.map(\.place) } ?? [])
        }
        let earlier = Dictionary(other.lists.map { ($0.place, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(own.keys).union(earlier.keys).filter { place in
            let (list, before) = (own[place], earlier[place])
            return list != before
                || list.flatMap(workspaceName) != before.flatMap(other.workspaceName)
        }
    }

    /// How many rows each of `count` lists has room for (``sharedRowCount``).
    public static func rowCount(forEachOf count: Int) -> Int {
        min(maximumRowCount, max(minimumRowCount, sharedRowCount / max(count, 1)))
    }
}

/// The lists a widget's settings offer, from what the app wrote (issue #128). Nothing here reads the
/// tasks, and without an account whose lists may leave the app there is nothing to offer.
public struct WidgetListChoice: Hashable, Sendable {
    /// What a list is called.
    public enum Title: Hashable, Sendable {
        /// The Inbox, in the widget's language, of this workspace when there are several.
        case inbox(workspace: String?)
        /// `nil` for a project whose name is not known here (any more).
        case project(String?)
    }

    public var id: WidgetListID
    public var title: Title
    /// For the line below the name: the project it is part of.
    public var parentName: String?

    /// The choices of one workspace; `name` is `nil` with one or none.
    public struct Group: Hashable, Sendable {
        public var name: String?
        public var choices: [WidgetListChoice]
    }

    /// What can be chosen now, by workspace. Empty while signed out, withheld or not written yet.
    public static func groups(in container: SharedContainer?) -> [Group] {
        guard let lists = container?.shownWidgetLists() else { return [] }
        func choice(_ list: SharedWidgetLists.List) -> WidgetListChoice {
            WidgetListChoice(
                id: WidgetListID(account: lists.account.id, place: list.place), title: lists.title(of: list),
                parentName: list.parentName)
        }
        guard !lists.workspaces.isEmpty else {
            return lists.lists.isEmpty ? [] : [Group(name: nil, choices: lists.lists.map(choice))]
        }
        return lists.workspaces.compactMap { workspace in
            let choices = lists.lists.filter { $0.workspace == workspace.id }.map(choice)
            return choices.isEmpty ? nil : Group(name: workspace.name, choices: choices)
        }
    }

    /// The list with `id` as it is called now; `nil` when it can't be chosen now, for whatever reason.
    public static func known(_ id: WidgetListID, in container: SharedContainer?) -> WidgetListChoice? {
        guard let lists = container?.shownWidgetLists(), lists.account.id == id.account, let list = lists.list(id.place)
        else { return nil }
        return WidgetListChoice(id: id, title: lists.title(of: list), parentName: list.parentName)
    }
}

extension SharedWidgetLists {
    func title(of list: List) -> WidgetListChoice.Title {
        switch list.place {
        case .inbox: .inbox(workspace: workspaceName(of: list))
        case .project: .project(list.name)
        }
    }
}
