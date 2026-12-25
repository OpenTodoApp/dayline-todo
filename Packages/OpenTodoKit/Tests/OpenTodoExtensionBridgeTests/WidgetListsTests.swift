import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// Issue #128: a Today widget can be set to the Inbox or a project. What it is set to is an ID with its
// account; the lists themselves are in `widget-lists.json`, only while Today shows the same account.

/// Work and Personal with an Inbox each, and two projects of the same name.
func widgetLists(
    account: String = "account-1", day: CalendarDay? = nil, at date: Date = referenceNow,
    inbox: [TodaySnapshot.Item] = [item("i1")], project: [TodaySnapshot.Item] = [item("p1"), item("p2")]
) -> SharedWidgetLists {
    SharedWidgetLists(
        account: SharedAccount(id: account), generatedAt: date, day: day ?? CalendarDay(date, in: utcCalendar),
        workspaces: [.init(id: "work", name: "Work"), .init(id: "home", name: "Personal")],
        lists: [
            .init(place: .inbox("work"), workspace: "work", items: inbox),
            .init(place: .project("garden", namesake: nil), name: "Garden", workspace: "work", items: project),
            .init(place: .inbox("home"), workspace: "home", items: []),
            .init(
                place: .project("garden-2", namesake: nil), name: "Garden", parentName: "House", workspace: "home",
                items: [item("g1")]),
        ])
}

private let garden = WidgetListID(account: "account-1", place: .project("garden", namesake: nil))
private let workInbox = WidgetListID(account: "account-1", place: .inbox("work"))

@Suite("Widget lists: what a widget is set to (issue #128)")
struct WidgetListIDTests {
    @Test("Every list survives the widget's settings and its link")
    func roundTrip() {
        let places: [WidgetListPlace] = [
            .inbox(nil), .inbox("w1"), .inbox("-"), .project("p1", namesake: nil), .project("p1", namesake: "n1"),
            .project("p.1", namesake: nil), .project("-", namesake: "-"), .project("inbox", namesake: nil),
        ]
        var seen: Set<String> = []
        for account in ["a", "a.b", "3F2504E0-4F89-11D3-9A0C-0305E82C3301"] {
            for place in places {
                let id = WidgetListID(account: account, place: place)
                #expect(WidgetListID(rawValue: id.rawValue) == id)
                #expect(ExtensionLink(url: ExtensionLink.list(id).url) == .list(id))
                #expect(seen.insert(id.rawValue).inserted, "Two lists never share an ID")
            }
        }
    }

    @Test("The same project ID in two accounts, or of another owner, is another list")
    func collisions() {
        let ids = [
            garden, WidgetListID(account: "account-2", place: garden.place),
            WidgetListID(account: "account-1", place: .project("garden", namesake: "n1")),
            WidgetListID(account: "account-1", place: .inbox("garden")),
        ]
        #expect(Set(ids).count == 4)
        #expect(Set(ids.map(\.rawValue)).count == 4)
    }

    @Test(
        "A text that names no list is refused, never read as another one",
        arguments: [
            "", "today", "list.v1", "list.v1.", "list.v1..inbox.-", "list.v1.YQ", "list.v1.YQ.inbox",
            "list.v1.YQ.inbox.", "list.v1.YQ.inbox.-.-", "list.v1.YQ.project.cDE", "list.v1.YQ.project.-.-",
            "list.v1.YQ.project.cDE.", "list.v1.YQ.project.cDE.-.x", "list.v2.YQ.inbox.-", "list.v1.YQ.label.cDE",
            "list.v1.YQ==.inbox.-", "list.v1.YR.inbox.-", "list.v1.-.inbox.-", "list.v1.Y Q.inbox.-",
            // "p/1" is no ID the server can have given.
            "list.v1.YQ.project.cC8x.-",
        ])
    func malformed(text: String) {
        #expect(WidgetListID(rawValue: text) == nil)
        #expect(WidgetListID(rawValue: "list.v1.YQ.inbox.-") != nil)
        #expect(WidgetListID(rawValue: "list.v1.YQ.inbox." + String(repeating: "Y", count: 2_000)) == nil)
    }

    @Test("A link to a list that names none opens nothing")
    func malformedLinks() throws {
        for text in ["opentodo-extension://list", "opentodo-extension://list/x", "opentodo-extension://list/a/b"] {
            #expect(ExtensionLink(url: try #require(URL(string: text))) == nil)
        }
    }
}

@Suite("Widget lists: the shared file (issue #128)")
struct WidgetListsFileTests {
    private func folder(showing state: SharedTodayState?) throws -> TemporaryContainer {
        let temporary = TemporaryContainer()
        if let state { try temporary.container.writeState(state) }
        return temporary
    }

    private func hasFile(_ container: SharedContainer) -> Bool {
        FileManager.default.fileExists(atPath: container.widgetListsFile.path)
    }

    @Test("The lists are written for the account Today shows, and only written again when they changed")
    func write() throws {
        let temporary = try folder(showing: todayState(items: []))
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.widgetListsRead() == .missing)
        let lists = widgetLists()
        #expect(try container.writeWidgetLists(lists) == Set(lists.lists.map(\.place)))
        #expect(container.widgetListsRead() == .lists(lists))
        #expect(container.shownWidgetLists() == lists)

        #expect(try container.writeWidgetLists(widgetLists(at: referenceNow.addingTimeInterval(60))).isEmpty)
        #expect(container.shownWidgetLists()?.generatedAt == referenceNow, "The same lists: not written again")
        #expect(try container.writeWidgetLists(widgetLists(inbox: [])) == [.inbox("work")])
        // Today changing for the same account keeps them.
        try container.writeState(todayState(items: [item("t1")]))
        #expect(container.shownWidgetLists() == widgetLists(inbox: []))
    }

    @Test(
        "Without Today's list of that account nothing is written",
        arguments: [nil, .signedOut, .withheld, counting(3), todayState(account: "account-2", items: [])]
            as [SharedTodayState?])
    func refused(state: SharedTodayState?) throws {
        let temporary = try folder(showing: state)
        defer { temporary.cleanUp() }
        #expect(
            throws: state?.isWithheld == true
                ? SharedContainerError.contentWithheld : SharedContainerError.accountSignedOut
        ) { try temporary.container.writeWidgetLists(widgetLists()) }
        #expect(!hasFile(temporary.container))
    }

    @Test("Signed out, withheld or another account: the names and titles leave the folder with Today's")
    func removed() throws {
        let changes: [(String, (SharedContainer) throws -> Void)] = [
            ("signed out", { try $0.writeState(.signedOut) }),
            ("withheld", { try $0.writeState(.withheld) }),
            ("withheld with a number", { try $0.writeState(counting(3)) }),
            ("another account", { try $0.writeState(todayState(account: "account-2", items: [])) }),
            ("turned out to be encrypted", { _ = try $0.withhold("account-1") }),
            ("turned out to be encrypted, keeping the number", { _ = try $0.withholdKeepingCount(of: "account-1") }),
            ("retired", { _ = try $0.retire("account-1") { _ in true } }),
            ("reset", { try $0.reset() }),
        ]
        for (name, change) in changes {
            let temporary = try folder(showing: todayState(items: [item("t1")]))
            defer { temporary.cleanUp() }
            let container = temporary.container
            try container.writeWidgetLists(widgetLists())
            try change(container)
            #expect(!hasFile(container), "\(name)")
            #expect(container.shownWidgetLists() == nil, "\(name)")
        }
    }

    @Test("Lists left behind under a withheld or foreign Today are not shown, and go with the next change")
    func leftBehind() throws {
        let temporary = try folder(showing: todayState(items: []))
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeWidgetLists(widgetLists())
        let file = try Data(contentsOf: container.widgetListsFile)

        for state in [SharedTodayState.signedOut, counting(3), todayState(account: "account-2", items: [])] {
            try container.writeState(state)
            try file.write(to: container.widgetListsFile)
            #expect(container.shownWidgetLists() == nil)
            #expect(WidgetListChoice.groups(in: container).isEmpty)
            #expect(WidgetListChoice.known(garden, in: container) == nil)
        }
        #expect(try !container.withhold("account-1"), "Its Today is not in the folder")
        #expect(!hasFile(container), "Its lists were")
        _ = try container.withholdKeepingCount(of: "account-1")
        try file.write(to: container.widgetListsFile)
        #expect(try !container.withholdKeepingCount(of: "account-1"), "Withheld already")
        #expect(!hasFile(container))
    }

    @Test("A signed-out account's lists are neither read nor written again")
    func retired() throws {
        let temporary = try folder(showing: todayState(items: []))
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeWidgetLists(widgetLists())
        let file = try Data(contentsOf: container.widgetListsFile)
        try container.retire("account-1") { _ in true }
        #expect(throws: SharedContainerError.accountSignedOut) { try container.writeWidgetLists(widgetLists()) }
        try file.write(to: container.widgetListsFile)
        #expect(container.widgetListsRead() == .missing)
    }

    @Test("Damaged lists and those of another version show nothing and are written again")
    func damaged() throws {
        let temporary = try folder(showing: todayState(items: []))
        defer { temporary.cleanUp() }
        let container = temporary.container
        var newer = widgetLists()
        newer.version = ExtensionSchema.version + 1
        for data in [Data("{".utf8), Data(), try ExtensionCoder.encode(newer)] {
            try data.write(to: container.widgetListsFile)
            #expect(container.widgetListsRead() == .missing)
            #expect(try container.writeWidgetLists(widgetLists()).count == 4)
            #expect(container.shownWidgetLists() == widgetLists())
        }
    }

    @Test("Only lists a widget draws differently count as changed")
    func changes() {
        let lists = widgetLists()
        #expect(lists.changes(from: lists).isEmpty)
        #expect(widgetLists(project: [item("p1")]).changes(from: lists) == [garden.place])

        var renamed = lists
        renamed.workspaces[1].name = "Home"
        #expect(
            renamed.changes(from: lists) == [.inbox("home"), .project("garden-2", namesake: nil)],
            "The workspace's name is in the widget")
        var archived = lists
        archived.lists.remove(at: 1)
        #expect(archived.changes(from: lists) == [garden.place])
        #expect(lists.changes(from: archived) == [garden.place])

        let all = Set(lists.lists.map(\.place))
        let tomorrow = CalendarDay(referenceNow, in: utcCalendar).adding(days: 1)
        #expect(widgetLists(day: tomorrow).changes(from: lists) == all)
        #expect(widgetLists(account: "account-2").changes(from: lists) == all)
        #expect(lists.changes(from: nil) == all)
    }

    @Test("The file stays small: rows, titles, names and lists have a limit, and a list is in it once")
    func limits() {
        #expect(SharedWidgetLists.rowCount(forEachOf: 0) == SharedWidgetLists.maximumRowCount)
        #expect(SharedWidgetLists.rowCount(forEachOf: 10) == SharedWidgetLists.maximumRowCount)
        #expect(SharedWidgetLists.rowCount(forEachOf: 100) == 15)
        #expect(SharedWidgetLists.rowCount(forEachOf: 5_000) == SharedWidgetLists.minimumRowCount)

        var long = item("t1")
        long.title = String(repeating: "ä", count: 1_000)
        let name = String(repeating: "ö", count: 1_000)
        let list = SharedWidgetLists.List(
            place: .project("p", namesake: nil), name: name, parentName: name, items: [long], openCount: 0)
        #expect(list.items[0].title.utf8.count <= SharedWidgetLists.maximumTitleBytes)
        #expect((list.name?.utf8.count ?? .max) <= SharedWidgetLists.maximumNameBytes)
        #expect((list.parentName?.utf8.count ?? .max) <= SharedWidgetLists.maximumNameBytes)
        #expect(SharedWidgetLists.Workspace(id: "w", name: name).name.utf8.count <= SharedWidgetLists.maximumNameBytes)
        #expect(list.openCount == 1, "Never fewer than are listed")

        let many = (0..<600).map { index in
            SharedWidgetLists.List(place: .project(ProjectID("p\(index)"), namesake: nil), items: [])
        }
        let lists = SharedWidgetLists(
            account: SharedAccount(id: "a"), generatedAt: referenceNow, day: CalendarDay(referenceNow, in: utcCalendar),
            lists: [many[0], many[0], .init(place: .project("p/1", namesake: nil), items: [])] + many)
        #expect(lists.lists.count == SharedWidgetLists.maximumListCount)
        let places = lists.lists.map { $0.place }
        #expect(Set(places).count == places.count)
        #expect(lists.list(.project("p/1", namesake: nil)) == nil, "No ID the server can have given")
    }
}

@Suite("Widget lists: what the settings offer (issue #128)")
struct WidgetListChoiceTests {
    @Test("The open account's lists by workspace, with what tells two of the same name apart")
    func groups() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(WidgetListChoice.groups(in: nil).isEmpty)
        #expect(WidgetListChoice.groups(in: container).isEmpty)
        try container.writeState(todayState(items: []))
        #expect(WidgetListChoice.groups(in: container).isEmpty, "Not written yet")
        try container.writeWidgetLists(widgetLists())

        let groups = WidgetListChoice.groups(in: container)
        #expect(groups.map(\.name) == ["Work", "Personal"])
        #expect(groups.map { $0.choices.map(\.id.account) } == [["account-1", "account-1"], ["account-1", "account-1"]])
        #expect(
            groups.map { $0.choices.map(\.title) } == [
                [.inbox(workspace: "Work"), .project("Garden")], [.inbox(workspace: "Personal"), .project("Garden")],
            ])
        #expect(groups.map { $0.choices.map(\.parentName) } == [[nil, nil], [nil, "House"]])
        #expect(WidgetListChoice.known(garden, in: container)?.title == .project("Garden"))
        #expect(
            WidgetListChoice.known(WidgetListID(account: "account-2", place: garden.place), in: container) == nil,
            "The same ID in another account is not this project")
    }

    @Test("One workspace or none: a single list of choices without a heading")
    func noWorkspaces() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        try temporary.container.writeState(todayState(items: []))
        try temporary.container.writeWidgetLists(
            SharedWidgetLists(
                account: SharedAccount(id: "account-1"), generatedAt: referenceNow,
                day: CalendarDay(referenceNow, in: utcCalendar),
                lists: [
                    .init(place: .inbox(nil), items: []),
                    .init(place: .project("p", namesake: nil), name: "Garden", items: []),
                ]))
        let groups = WidgetListChoice.groups(in: temporary.container)
        #expect(groups.map(\.name) == [nil])
        #expect(groups.first?.choices.map(\.title) == [.inbox(workspace: nil), .project("Garden")])
    }
}

@Suite("Widget lists: what the widget shows (issue #128)")
struct WidgetListContentTests {
    private let calendar = utcCalendar
    private var today: CalendarDay { CalendarDay(referenceNow, in: calendar) }

    private func content(
        _ id: WidgetListID = garden, state: SharedTodayState? = todayState(items: [item("t1"), item("t2")]),
        lists: SharedWidgetLists? = widgetLists(), isRetired: Bool = false, queued: [ExtensionCommand] = [],
        now: Date = referenceNow
    ) -> WidgetTodayContent {
        WidgetTodayContent.make(
            list: id, state: state, lists: lists, isRetired: isRetired, queued: queued, now: now, calendar: calendar)
    }

    private func change(
        _ action: ExtensionCommand.Action, account: String = "account-1", at date: Date = referenceNow
    ) -> ExtensionCommand {
        ExtensionCommand(accountID: account, action: action, issuedAt: date, source: .widget)
    }

    @Test("A project's rows in the app's order, with its own number and name")
    func rows() {
        let items = [item("later", due: today.adding(days: 3)), item("late", due: today.adding(days: -1)), item("none")]
        var lists = widgetLists(project: items)
        lists.lists[1].openCount = 40
        lists.lists[1].notCompletableTaskIDs = ["later"]
        let shown = content(lists: lists)
        #expect(shown.status == .ready)
        #expect(shown.source == .list(garden, .project("Garden")))
        #expect(shown.rows.map(\.id) == ["later", "late", "none"])
        #expect(shown.rows.map(\.isOverdue) == [false, true, false])
        #expect(shown.rows.map(\.canComplete) == [false, true, true])
        #expect(shown.openCount == 40)
        #expect(shown.shownCount == 40)
        #expect(shown.account?.id == "account-1")
        #expect(shown.link == .list(garden))
        #expect(shown.link(to: shown.rows[1]) == .task("late", account: "account-1"))
        #expect(content(workInbox).source == .list(workInbox, .inbox(workspace: "Work")))
        #expect(content(workInbox).rows.map(\.id) == ["i1"])
    }

    @Test("Widgets side by side each show their own list; the untouched one shows Today as before")
    func severalWidgets() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(items: [item("t1", due: today)])
        try container.writeState(state)
        let before = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        try container.writeWidgetLists(widgetLists())
        #expect(WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar) == before)
        #expect(before.entries[0].content.source == .today)
        #expect(before.entries[0].content.link == .today)

        let ids = [garden, workInbox, WidgetListID(account: "account-1", place: .inbox("home"))]
        let shown = ids.map {
            WidgetTodayTimeline.read(list: $0, from: container, now: referenceNow, calendar: calendar)
                .entries[0].content
        }
        #expect(shown.map(\.status) == [.ready, .ready, .ready])
        #expect(shown.map { $0.rows.map(\.id) } == [["p1", "p2"], ["i1"], []])
        #expect(shown.map(\.openCount) == [2, 1, 0])
    }

    @Test("What can't be shown says why: no other list, no Today and no number take its place")
    func states() {
        let foreign = WidgetListID(account: "account-2", place: garden.place)
        let missing = WidgetListID(account: "account-1", place: .project("archived", namesake: nil))
        let otherOwner = WidgetListID(account: "account-1", place: .project("garden", namesake: "n1"))
        var newer = todayState(items: [])
        newer.version = ExtensionSchema.version + 1
        let cases: [(WidgetTodayContent, WidgetTodayContent.Status)] = [
            (content(state: nil), .notReady), (content(state: newer), .notReady), (content(lists: nil), .notReady),
            (content(lists: widgetLists(account: "account-2")), .notReady),
            (content(state: .signedOut), .signedOut), (content(state: .signedOut, isRetired: true), .gone),
            (content(foreign), .otherAccount), (content(foreign, isRetired: true), .gone),
            (content(missing), .gone), (content(otherOwner), .gone),
            (content(state: .withheld), .withheld), (content(state: counting(7)), .withheld),
            (content(foreign, state: counting(7)), .otherAccount),
        ]
        for (shown, status) in cases {
            #expect(shown.status == status)
            #expect(shown.rows.isEmpty)
            #expect(shown.shownCount == nil, "\(status)")
            #expect(shown.withheldCount == nil, "\(status)")
            #expect(shown.account == nil)
            guard case let .list(_, title) = shown.source else {
                Issue.record("Not the list it is set to")
                continue
            }
            #expect(title == .project(nil), "\(status): no name of a list that is not shown")
        }
        #expect(content(missing).link == .list(missing))
        #expect(content(foreign).link == .list(foreign))
        #expect(content(state: counting(7)).link == .today)
        #expect(content(state: .signedOut).link == .today)
    }

    @Test("After the day turned tasks are overdue, and what was checked off the day before is gone")
    func dayTurn() {
        let items = [item("a", due: today), item("b", due: today.adding(days: 1)), item("c")]
        let queued = [change(.complete("c"))]
        let lists = widgetLists(project: items)
        let now = content(lists: lists, queued: queued)
        #expect(now.rows.map(\.isOverdue) == [false, false, false])
        #expect(now.rows.map(\.isCompleted) == [false, false, true])
        #expect(now.openCount == 2)
        #expect(now.freshness == .current)

        let tomorrow = content(lists: lists, queued: queued, now: referenceNow.addingTimeInterval(86_400))
        #expect(tomorrow.rows.map(\.id) == ["a", "b"])
        #expect(tomorrow.rows.map(\.isOverdue) == [true, false])
        #expect(tomorrow.openCount == 2)
        #expect(tomorrow.freshness == .earlierDay)
    }

    @Test("The account's day starts later than midnight: a task is not overdue before it")
    func dayStart() {
        var lists = widgetLists(project: [item("a", due: today)])
        lists.dayStartMinutes = 240
        let midnight = calendar.startOfDay(for: referenceNow).addingTimeInterval(86_400)
        #expect(content(lists: lists, now: midnight.addingTimeInterval(3 * 3_600)).rows.map(\.isOverdue) == [false])
        #expect(content(lists: lists, now: midnight.addingTimeInterval(5 * 3_600)).rows.map(\.isOverdue) == [true])
    }

    @Test("The timeline has an entry for each day start, and looks again soon only when reading failed")
    func timeline() {
        func make(
            _ state: SharedContainer.StateRead, _ lists: SharedContainer.WidgetListsRead,
            _ completions: SharedContainer.CompletionsRead? = .read([])
        ) -> WidgetTodayTimeline {
            WidgetTodayTimeline.make(
                list: garden, state: state, lists: lists, completions: completions, now: referenceNow,
                calendar: calendar)
        }
        let state = SharedContainer.StateRead.state(todayState(items: []))
        let ready = make(state, .lists(widgetLists()))
        let start = calendar.startOfDay(for: referenceNow)
        #expect(
            ready.entries.map(\.date)
                == [referenceNow, start.addingTimeInterval(86_400), start.addingTimeInterval(2 * 86_400)])
        #expect(ready.reload == .atEnd)
        let retry = WidgetTodayTimeline.Reload.after(
            referenceNow.addingTimeInterval(WidgetTodayTimeline.retryInterval))
        #expect(make(state, .lists(widgetLists()), .unavailable).reload == retry)
        #expect(make(.unavailable, .missing).reload == retry)
        #expect(make(state, .unavailable).reload == retry)
        #expect(make(state, .missing).reload == .never, "The app reloads the widget when it wrote them")
        #expect(make(.state(.signedOut), .unavailable).reload == .never)

        let unreadable = WidgetTodayTimeline.unreadableList(at: referenceNow)
        #expect(unreadable.entries.map(\.content.status) == [.gone], "Not Today instead")
        #expect(unreadable.entries.map(\.content.link) == [.today])
    }

    @Test("A signed-out account's widget says its list is gone, also when another account is open")
    func retired() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        func status() -> WidgetTodayContent.Status {
            WidgetTodayTimeline.read(list: garden, from: container, now: referenceNow, calendar: calendar)
                .entries[0].content.status
        }
        #expect(status() == .notReady)
        try container.writeState(todayState(items: []))
        #expect(status() == .notReady)
        try container.writeWidgetLists(widgetLists())
        #expect(status() == .ready)
        try container.writeState(todayState(account: "account-2", items: []))
        #expect(status() == .otherAccount)
        try container.writeState(todayState(items: []))
        try container.retire("account-1") { _ in true }
        #expect(status() == .gone)
        try container.writeState(todayState(account: "account-2", items: []))
        #expect(status() == .gone)
    }
}

@Suite("Widget lists: checking off (issue #128)")
struct WidgetListCompletionTests {
    private let calendar = utcCalendar

    private func command(
        _ task: String, state: SharedTodayState = todayState(items: []), lists: SharedWidgetLists? = widgetLists(),
        account: String = "account-1"
    ) -> Result<ExtensionCommand, WidgetCompletion.Refusal> {
        WidgetCompletion.command(taskID: task, drawnFor: account, state: state, lists: lists, at: referenceNow)
    }

    @Test("A task in Today, the Inbox and a project is checked in every widget after one tap")
    func everywhere() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let today = CalendarDay(referenceNow, in: calendar)
        try container.writeState(todayState(items: [item("p1", due: today)]))
        try container.writeWidgetLists(widgetLists(inbox: [item("p1", due: today)], project: [item("p1", due: today)]))
        #expect(try container.enqueueCompletion(command("p1").get()))
        // The other widgets are not drawn again yet: the same task is tapped in one of them.
        #expect(try !container.enqueueCompletion(command("p1").get()))
        #expect(container.queuedCommands().count == 1)

        let shown = [
            WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar),
            WidgetTodayTimeline.read(list: workInbox, from: container, now: referenceNow, calendar: calendar),
            WidgetTodayTimeline.read(list: garden, from: container, now: referenceNow, calendar: calendar),
        ].map { $0.entries[0].content }
        #expect(shown.map { $0.rows.map(\.isCompleted) } == [[true], [true], [true]])
        #expect(shown.map(\.openCount) == [0, 0, 0])
    }

    @Test("Checked off, reopened and checked off again: the last tap counts")
    func again() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(items: [])
        try container.writeState(state)
        try container.writeWidgetLists(widgetLists())
        let first = try command("p1").get()
        #expect(try container.enqueueCompletion(first))
        let reopening = try WidgetCompletion.reopen(
            taskID: "p1", drawnFor: "account-1", state: state, queued: container.queuedCommands(),
            at: referenceNow.addingTimeInterval(1)
        ).get()
        #expect(reopening.withdrawn == [first.id])
        try container.enqueue(reopening.command)
        var second = try command("p1").get()
        second.issuedAt = referenceNow.addingTimeInterval(2)
        #expect(try container.enqueueCompletion(second), "The earlier completion doesn't stand any more")
        let row = WidgetTodayTimeline.read(list: garden, from: container, now: referenceNow, calendar: calendar)
            .entries[0].content.rows.first
        #expect(row?.isCompleted == true)
    }

    @Test("Another task with the same ID, or another account's, is still checked off")
    func others() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let first = try command("p1").get()
        #expect(try container.enqueueCompletion(first))
        var namesake = try command("p1").get()
        namesake.namesake = "n1"
        #expect(try container.enqueueCompletion(namesake))
        #expect(container.queuedCommands().count == 2)
        try container.retire("account-1") { _ in true }
        #expect(throws: SharedContainerError.accountSignedOut) { try container.enqueueCompletion(first) }
    }

    @Test("Refused: a series, a task of another account, and everything while nothing is shown")
    func refused() {
        var lists = widgetLists()
        lists.lists[1].notCompletableTaskIDs = ["p2"]
        #expect(command("p2", lists: lists) == .failure(.notCompletable))
        #expect(command("p1", account: "account-2") == .failure(.otherAccount))
        #expect(command("p1", state: .withheld, lists: nil) == .failure(.notReady))
        #expect(command("p1", state: .signedOut, lists: nil) == .failure(.notReady))
        // Not in any list any more: completed or moved since the widget was drawn. The app decides.
        #expect((try? command("gone").get())?.action == .complete("gone"))
    }
}
