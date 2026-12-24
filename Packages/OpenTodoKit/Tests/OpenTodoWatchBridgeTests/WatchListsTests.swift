import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// The lists next to Today (issue #97): what travels, how it is kept small, who may see it, and
// what the Watch makes of it. Synthetic tasks only.

private func open(_ id: String, title: String? = nil, due: Due? = nil, project: ProjectID? = nil) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: title ?? "Synthetic \(id)", due: due, projectID: project, createdAt: Times.at(-86_400))
}

private func day(_ offset: Int) -> CalendarDay { Times.today.adding(days: offset) }

private let garden = ProjectID("garden")
private let shared = open("shared", due: .floating(day(1), hour: 9), project: garden)

private func source(
    inbox: [TaskItem] = [open("in-1"), open("in-2")],
    projectTasks: [TaskItem] = [shared, open("p-1", project: garden)],
    workspace: WatchLists.Workspace? = nil
) -> WatchListSource {
    WatchListSource(
        workspace: workspace, inbox: inbox,
        upcoming: [
            UpcomingDay(day: day(1), tasks: [shared]),
            UpcomingDay(day: day(7), tasks: [open("week", due: .allDay(day(7)))]),
            UpcomingDay(day: day(8), tasks: [open("later", due: .allDay(day(8)))]),
        ],
        projects: [WatchListSource.Project(id: garden, name: "Garden", tasks: projectTasks)])
}

private func snapshot(
    _ source: WatchListSource? = source(), at date: Date = Times.now, account: String? = fixtureAccountKey,
    applied: [CommandID] = []
) -> TodaySnapshot {
    var snapshot = TodaySnapshot(
        generatedAt: date, buckets: Tasks.buckets, appliedCommandIDs: applied, accountKey: account)
    snapshot.setLists(source.map { WatchLists(source: $0, today: Times.today) })
    return snapshot
}

private func received(_ envelope: WatchEnvelope) throws -> TodaySnapshot {
    guard case let .snapshot(snapshot) = envelope.decode() else {
        Issue.record("Not a snapshot")
        throw TestFailure.diskFull
    }
    return snapshot
}

@Suite("Watch lists: on the wire")
struct WatchListsWireTests {
    @Test("Tomorrow to today + 7, each task once, and all of it back from the wire")
    func roundTrip() throws {
        let lists = try #require(try received(.snapshot(snapshot())).lists)
        #expect(lists == snapshot().lists)
        #expect(lists.lists.map(\.id) == [.inbox, .upcoming, .project(garden)])
        #expect(lists.list(.upcoming)?.groups.map(\.day) == [day(1), day(7)])
        #expect(lists.list(.upcoming)?.openCount == 2)
        #expect(lists.tasks.filter { $0.id == shared.id }.count == 1, "In Upcoming and its project, sent once")
        #expect(WatchSchema.version == 2, "Additive: an older peer still understands the snapshot")
    }

    @Test("A snapshot from an older iPhone app has no lists; unreadable lists do not cost Today")
    func compatibility() throws {
        let body = try WatchMessageCoder.encode(snapshot())
        var json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        json["lists"] = nil
        let older = try WatchMessageCoder.decode(TodaySnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.lists == nil)
        #expect(older.items == snapshot().items)

        json["lists"] = ["tasks": "not a list"]
        let damaged = try WatchMessageCoder.decode(
            TodaySnapshot.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(damaged.lists == nil)
        #expect(damaged.items == snapshot().items)
    }

    @Test("A list of a kind this build does not know is left out, the others stay")
    func unknownList() throws {
        let body = try WatchMessageCoder.encode(try #require(snapshot().lists))
        let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "\"inbox\"", with: "\"label:x\"")
        let lists = try WatchMessageCoder.decode(WatchLists.self, from: Data(text.utf8))
        #expect(lists.lists.map(\.id) == [.upcoming, .project(garden)])
        #expect(!lists.tasks.contains { $0.id == "in-1" }, "Its tasks go with it")
    }

    @Test("Repeated lists, repeated and missing tasks, too many projects and rows are cut")
    func normalized() {
        let items = (0..<40).map { TodaySnapshot.Item(open("t-\($0)"), isOverdue: false) }
        let ids = items.map(\.id)
        let projects = (0..<5).map {
            WatchLists.List(id: .project(ProjectID("p\($0)")), name: "P", groups: [], openCount: 0)
        }
        let lists = WatchLists(
            tasks: items + items,
            lists: [
                .init(id: .inbox, groups: [.init(taskIDs: ["gone", ids[0], ids[0]] + ids)], openCount: 40),
                .init(id: .inbox, groups: [], openCount: 9),
            ] + projects)
        #expect(lists.lists.count == 1 + WatchLists.maximumProjectCount)
        #expect(lists.list(.inbox)?.groups.first?.taskIDs == Array(ids.prefix(WatchLists.maximumRowCount)))
        #expect(lists.list(.inbox)?.openCount == 40)
        #expect(lists.tasks.count == WatchLists.maximumRowCount)
    }

    @Test("Long titles: the lists keep to their budget, Today loses nothing, the counts stay")
    func size() throws {
        let long = String(repeating: "ü", count: 2_000)
        let inbox = (0..<60).map { open("in-\($0)", title: long) }
        let tasks = (0..<60).map { open("p-\($0)", title: long, project: garden) }
        let full = snapshot(source(inbox: inbox, projectTasks: tasks))
        let envelope = try WatchEnvelope.snapshot(full)
        #expect(envelope.body.count <= WatchSchema.maximumSnapshotBodyBytes)
        let sent = try received(envelope)
        #expect(sent.items == full.items)
        let lists = try #require(sent.lists)
        #expect(try WatchMessageCoder.encode(lists).count <= WatchLists.maximumBytes)
        #expect(lists.list(.inbox)?.openCount == 60)
        #expect(lists.list(.project(garden))?.openCount == 60)
        #expect(lists.tasks.allSatisfy { WatchSchema.permitsTitle($0.title) })
        #expect(lists.tasks.count > 10)
    }

    @Test("A Today that fills the message pushes the lists out before any row of its own")
    func todayFirst() throws {
        let long = String(repeating: "x", count: WatchSchema.maximumTitleBytes)
        let items = (0..<50).map {
            TodaySnapshot.Item(open("t-\($0)", title: long, due: .allDay(Times.today)), isOverdue: false)
        }
        var full = TodaySnapshot(generatedAt: Times.now, items: items, accountKey: fixtureAccountKey)
        let alone = try received(.snapshot(full))
        full.setLists(snapshot(source(inbox: (0..<25).map { open("in-\($0)", title: long) })).lists)
        #expect(try received(.snapshot(full)).items == alone.items)
    }

    @Test("Signed out, withheld or of no account: never any lists, also when decoded")
    func privacy() throws {
        let lists = snapshot().lists
        for var state in [
            TodaySnapshot.signedOut(at: Times.now), .withheld(at: Times.now, accountKey: fixtureAccountKey),
            snapshot(account: nil),
        ] {
            state.setLists(lists)
            #expect(state.lists == nil)
            var json = try #require(
                try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(state)) as? [String: Any])
            json["lists"] = try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(lists))
            let decoded = try WatchMessageCoder.decode(
                TodaySnapshot.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(decoded.lists == nil)
        }
    }

    @Test("A change of the lists alone is new content, but the same Today for the complications")
    func sameContent() {
        let other = snapshot(source(inbox: []))
        #expect(!snapshot().hasSameContent(as: other))
        #expect(snapshot().hasSameToday(as: other))
    }
}

@Suite("Watch lists: what the Watch shows")
@MainActor
struct WatchListsContentTests {
    let clock = TestClock()

    func store(_ snapshot: TodaySnapshot = snapshot()) -> WatchTodayStore {
        .inMemory(snapshot: snapshot, calendar: Times.calendar, now: clock.closure)
    }

    @Test("Rows, days, counts and due lines")
    func rows() throws {
        let lists = try #require(store().lists())
        #expect(lists.isCurrent)
        let inbox = try #require(lists.list(.inbox))
        #expect(inbox.rows.map(\.id) == ["in-1", "in-2"])
        #expect(inbox.rows.map(\.due) == [.undated, .undated])
        let upcoming = try #require(lists.list(.upcoming))
        #expect(upcoming.sections.map(\.day) == [day(1), day(7)])
        #expect(upcoming.rows.first?.due == .scheduled(.floating(day(1), hour: 9), dayStartMinutes: 0))
        let project = try #require(lists.list(.project(garden)))
        #expect(project.name == "Garden")
        #expect(project.openCount == 2)
    }

    @Test("A project's tasks due by today say so as in Today")
    func dueByToday() throws {
        let tasks = [Tasks.overdue, Tasks.today]
        let lists = try #require(store(snapshot(source(projectTasks: tasks))).lists())
        #expect(lists.list(.project(garden))?.rows.map(\.due) == [.overdue(days: 2), .todayAllDay])
    }

    @Test("No lists: signed out, withheld, waiting, or an older iPhone app")
    func none() {
        #expect(store(.none).lists() == nil)
        #expect(store(snapshot(nil)).lists() == nil)
        let store = store()
        #expect(store.receive(.snapshot(.withheld(at: Times.at(1), accountKey: fixtureAccountKey))))
        #expect(store.lists() == nil)
        #expect(store.receive(.snapshot(.signedOut(at: Times.at(2)))))
        #expect(store.lists() == nil)
    }

    @Test("The next day: tomorrow's tasks leave Next 7 Days for Today, and the lists say their age")
    func dayTurns() throws {
        let store = store()
        clock.advance(by: 86_400)
        let lists = try #require(store.lists())
        #expect(!lists.isCurrent)
        #expect(lists.list(.upcoming)?.sections.map(\.day) == [day(7)])
        #expect(lists.list(.upcoming)?.openCount == 1)
        #expect(lists.list(.project(garden))?.rows.first?.due == .today(at: Times.at(86_400 - 2 * 3_600)))
    }

    @Test("Completed out of range: done in every list, waiting to be sent, open again after undo")
    func completion() throws {
        let store = store()
        #expect(store.complete(shared.id))
        var lists = try #require(store.lists())
        for id in [WatchListID.upcoming, .project(garden)] {
            let row = try #require(lists.list(id)?.row(for: shared.id))
            #expect(row.isCompleted)
            #expect(row.change == .savedOnWatch)
        }
        #expect(lists.list(.project(garden))?.openCount == 1)
        #expect(store.uncomplete(shared.id))
        lists = try #require(store.lists())
        #expect(lists.list(.upcoming)?.row(for: shared.id)?.isCompleted == false)
    }

    @Test("A dictated task is in the Inbox at once and only once after the iPhone has it")
    func dictation() throws {
        let store = store()
        #expect(store.addFromDictation("Synthetic errand"))
        #expect(store.addFromDictation(store.dictation("Synthetic call tomorrow")))
        let undated = try #require(store.queue.changes.first)
        var inbox = try #require(store.lists()?.list(.inbox))
        #expect(inbox.rows.map(\.item.title) == ["Synthetic in-1", "Synthetic in-2", "Synthetic errand"])
        #expect(inbox.openCount == 3)

        // Reconnected: the iPhone's Inbox has it, and the snapshot may come twice.
        let tasks = [open("in-1"), open("in-2"), open(undated.taskID.rawValue, title: "Synthetic errand")]
        for second in 1...2 {
            store.receive(
                .snapshot(snapshot(source(inbox: tasks), at: Times.at(Double(second)), applied: [undated.id])))
            inbox = try #require(store.lists()?.list(.inbox))
            #expect(inbox.rows.map(\.id) == ["in-1", "in-2", undated.taskID])
            #expect(inbox.openCount == 3)
        }
    }

    @Test("Another workspace's Inbox does not show tasks dictated for the default one")
    func dictationOutsideDefault() throws {
        for isDefault in [true, false] {
            let workspace = WatchLists.Workspace(id: "ws", name: "Work", isDefault: isDefault)
            let store = store(snapshot(source(workspace: workspace)))
            #expect(store.addFromDictation("Synthetic errand"))
            #expect(store.lists()?.list(.inbox)?.rows.count == (isDefault ? 3 : 2))
        }
    }

    @Test("Another account: its lists replace the old ones, the old account's change waits unseen")
    func accountSwitch() throws {
        var first = snapshot(account: "a")
        first.setEnrolledAccounts(["a", "b"])
        let store = store(first)
        #expect(store.complete("in-1"))
        // The same task ID exists in the other account.
        var other = snapshot(source(inbox: [open("in-1")]), at: Times.at(1), account: "b")
        other.setEnrolledAccounts(["a", "b"])
        #expect(store.receive(.snapshot(other)))
        #expect(store.lists()?.list(.inbox)?.rows.map(\.isCompleted) == [false])
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)

        var back = snapshot(at: Times.at(2), account: "a")
        back.setEnrolledAccounts(["a", "b"])
        #expect(store.receive(.snapshot(back)))
        #expect(store.lists()?.list(.inbox)?.row(for: "in-1")?.isCompleted == true)
        #expect(store.delivery(isPhoneReachable: true, force: true)?.commands.map(\.taskID) == ["in-1"])
    }
}

@Suite("Watch lists: the iPhone's bridge")
struct WatchListsBridgeTests {
    let transport = FakeTransport()
    let port = FakePort()

    func makeBridge(_ timing: PhoneWatchBridge.Timing = .immediate) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port,
            accountKey: fixtureAccountKey, calendar: Times.calendar, timing: timing, now: { Times.now })
    }

    /// Waits that only end by being replaced.
    static let waiting = PhoneWatchBridge.Timing(
        snapshotInterval: 0, bucketsTimeout: 2, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })

    @Test("The lists go out with Today, once per change")
    func publishes() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.map { $0.lists == nil } == [true])
        await bridge.listsChanged(source())
        await bridge.listsChanged(source())
        #expect(transport.snapshots.count == 2)
        #expect(transport.snapshots.last?.lists == snapshot().lists)
        #expect(transport.snapshots.last?.items == snapshot().items)
    }

    @Test("Completed on the Watch: the row stays, completed, until the task is open again")
    func completed() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.listsChanged(source())
        await bridge.receive(commandsEnvelope(.complete("in-1", id: "c1", issuedAt: Times.now)))
        #expect(port.performedIDs == ["c1"])
        await bridge.listsChanged(source(inbox: [open("in-2")]))
        var sent = try #require(transport.snapshots.last)
        #expect(sent.appliedCommandIDs == ["c1"])
        var lists = try #require(sent.lists)
        #expect(lists.list(.inbox)?.groups.first?.taskIDs == ["in-2", "in-1"])
        #expect(lists.tasks.first { $0.id == "in-1" }?.isCompleted == true)
        #expect(lists.list(.inbox)?.openCount == 1)
        #expect(!sent.items.contains { $0.id == "in-1" }, "It never was in Today")

        // Reopened on the iPhone.
        await bridge.listsChanged(source())
        sent = try #require(transport.snapshots.last)
        lists = try #require(sent.lists)
        #expect(lists.list(.inbox)?.groups.first?.taskIDs == ["in-1", "in-2"])
        #expect(lists.tasks.allSatisfy { !$0.isCompleted })
    }

    /// Issue #81, as for the rows of Today.
    @Test("Completed on the Watch: the row goes from the lists when a server restore took its task out of sight")
    func completedThenHidden() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.listsChanged(source())
        await bridge.receive(commandsEnvelope(.complete("in-1", id: "c1", issuedAt: Times.now)))
        await bridge.listsChanged(source(inbox: [open("in-2")]))
        #expect(transport.snapshots.last?.lists?.tasks.contains { $0.id == "in-1" } == true)

        port.hide(["in-1"])
        await bridge.refreshProgress()
        let lists = try #require(transport.snapshots.last?.lists)
        #expect(!lists.tasks.contains { $0.id == "in-1" })
        #expect(lists.list(.inbox)?.groups.first?.taskIDs == ["in-2"])
    }

    @Test("The snapshot after a completion waits until every list has it")
    func waitsForEveryList() async throws {
        let bridge = makeBridge(Self.waiting)
        await bridge.todayChanged(Tasks.buckets)
        await bridge.listsChanged(source())
        transport.clear()
        await bridge.receive(commandsEnvelope(.complete(shared.id, id: "c1", issuedAt: Times.now)))
        await bridge.todayChanged(Tasks.buckets)
        // Upcoming first, the project still from before.
        var halfway = source()
        halfway.upcoming.removeFirst()
        await bridge.listsChanged(halfway)
        #expect(transport.snapshots.isEmpty)
        halfway.projects[0].tasks.removeFirst()
        await bridge.listsChanged(halfway)
        let lists = try #require(transport.snapshots.first?.lists)
        #expect(transport.snapshots.count == 1)
        #expect(lists.list(.upcoming)?.groups.map(\.day) == [day(1), day(7)], "The day of a completed row stays")
        #expect(lists.tasks.first { $0.id == shared.id }?.isCompleted == true)
    }

    @Test("A relaunched iPhone app does not send Today without its lists first")
    @MainActor
    func relaunch() async throws {
        let (today, sendToday) = AsyncStream.makeStream(of: TodayAhead.self)
        let (lists, sendLists) = AsyncStream.makeStream(of: WatchListSource.self)
        let link = PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: Self.waiting, now: { Times.now })
        link.open(
            PhoneWatchAccountLink.Account(
                key: fixtureAccountKey, storage: InMemoryWatchBridgeStorage(), port: port.port),
            feeds: .init(today: today, completedToday: nil, statusChanges: AsyncStream { _ in }, lists: lists))
        sendToday.yield(TodayAhead(tasks: Tasks.all, through: day(6)))
        for _ in 0..<200 { await Task.yield() }
        #expect(transport.snapshots.isEmpty)
        sendLists.yield(source())
        for _ in 0..<2_000 where transport.snapshots.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(transport.snapshots.first?.lists?.lists.count == 3)

        // Locked: nothing of the lists stays.
        link.withhold(accountKey: fixtureAccountKey)
        #expect(transport.snapshots.last?.isWithheld == true)
        #expect(transport.snapshots.last?.lists == nil)
    }
}
