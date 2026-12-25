import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #81: after a server restore another owner's task can have the ID of one the iPhone keeps
// aside. Its row is marked, and a change made on it brings the mark back. Synthetic tasks only.

private let garden = ProjectID("garden")
private let mark = "n1"

private func namesakes(_ tasks: TaskItem...) -> [TaskID: TaskNamesake] {
    Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, TaskNamesake(mark: mark, task: $0)) })
}

private func json(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Another task with the same ID: on the wire")
struct WatchNamesakeWireTests {
    private func complete(_ namesake: String?) -> WatchCommand {
        .complete(Tasks.today.id, id: "c", issuedAt: Times.now, accountKey: fixtureAccountKey, namesake: namesake)
    }

    @Test("A change brings the mark of its row along, also to disk and after an assignment")
    func roundTrip() throws {
        let commands = [
            complete(mark),
            .uncomplete(
                Tasks.today.id, id: "u", issuedAt: Times.now, accountKey: fixtureAccountKey, namesake: mark),
        ]
        #expect(try WatchEnvelope.commands(commands).decode() == .commands(commands))
        #expect(commands[0].assigned(toAccount: "account-b", as: "d").namesake == mark)
        #expect(WatchSchema.version == 2, "Additive: an older peer still understands it")
    }

    @Test("Almost every row and change costs nothing, and one from before the mark has none")
    func withoutMark() throws {
        let item = TodaySnapshot.Item(Tasks.today, isOverdue: false)
        #expect(try json(WatchMessageCoder.encode(item))["namesake"] == nil)
        let data = try WatchMessageCoder.encode(complete(nil))
        #expect(try json(data)["namesake"] == nil)
        #expect(try WatchMessageCoder.decode(WatchCommand.self, from: data).namesake == nil)
    }

    @Test("A mark that can't be read is not taken for none")
    func unreadable() throws {
        var body = try json(WatchMessageCoder.encode(complete(mark)))
        body["namesake"] = 1
        let data = try JSONSerialization.data(withJSONObject: body)
        #expect(throws: DecodingError.self) { try WatchMessageCoder.decode(WatchCommand.self, from: data) }
        #expect(complete(mark).fitsWireLimits)
        #expect(!complete(String(repeating: "n", count: WatchSchema.maximumIdentifierBytes + 1)).fitsWireLimits)
    }

    @Test("Only a row that shows the task as stored gets the mark, in Today, the next days and the lists")
    func rows() throws {
        var tomorrow = Tasks.task("tomorrow", due: .allDay(Times.today.adding(days: 1)))
        tomorrow.projectID = garden
        var renamed = Tasks.timed
        renamed.title += " again"
        let ahead = TodayAhead(
            tasks: [Tasks.today, Tasks.timed, tomorrow], through: Times.today.adding(days: 6),
            namesakes: namesakes(Tasks.today, renamed, tomorrow))
        var snapshot = TodaySnapshot(
            at: Times.now, ahead: ahead, calendar: Times.calendar, accountKey: fixtureAccountKey)
        let source = WatchListSource(
            inbox: [Tasks.today], upcoming: [],
            projects: [WatchListSource.Project(id: garden, name: "Garden", tasks: [tomorrow])])
        snapshot.setLists(WatchLists(source: source, today: Times.today))
        let unmarked = snapshot
        snapshot.setNamesakes(ahead.namesakes)

        func marks(_ items: [TodaySnapshot.Item]) -> [TaskID: String] {
            Dictionary(uniqueKeysWithValues: items.compactMap { item in item.namesake.map { (item.id, $0) } })
        }
        #expect(marks(snapshot.items) == [Tasks.today.id: mark])
        #expect(marks((snapshot.ahead ?? []).flatMap(\.items)) == [tomorrow.id: mark])
        #expect(marks(try #require(snapshot.lists).tasks) == [Tasks.today.id: mark, tomorrow.id: mark])
        #expect(!snapshot.hasSameContent(as: unmarked), "The Watch gets it although nothing it shows changed")
        #expect(try WatchEnvelope.snapshot(snapshot).decode() == .snapshot(snapshot))

        // A row keeps the mark it was made with: it is of that time.
        let marked = snapshot
        snapshot.setNamesakes([Tasks.today.id: TaskNamesake(mark: "n2", task: Tasks.today)])
        #expect(snapshot == marked)
    }
}

@Suite("Another task with the same ID: on the Watch and the iPhone")
@MainActor
struct WatchNamesakeFlowTests {
    private func snapshot(_ mark: String?) -> TodaySnapshot {
        var snapshot = TodaySnapshot(
            generatedAt: Times.now,
            buckets: TodayBucketing.buckets(for: [Tasks.today], now: Times.now, calendar: Times.calendar),
            accountKey: fixtureAccountKey)
        if let mark { snapshot.setNamesakes([Tasks.today.id: TaskNamesake(mark: mark, task: Tasks.today)]) }
        return snapshot
    }

    private func store(_ snapshot: TodaySnapshot) -> WatchTodayStore {
        .inMemory(snapshot: snapshot, calendar: Times.calendar, now: { Times.now })
    }

    @Test("The Watch sends the mark of the row the user acted on, not of the one it shows now")
    func fromRow() {
        let watch = store(snapshot(mark))
        #expect(watch.complete(Tasks.today.id))
        #expect(watch.uncomplete(Tasks.today.id))
        let drawnBefore = snapshot(nil).items[0]
        #expect(watch.complete(Tasks.today.id, shown: drawnBefore))
        #expect(watch.queue.changes.map(\.command.namesake) == [mark, mark, nil])
    }

    @Test("Complete of a notification sends the mark the notification has, whatever the row says")
    func fromReminder() {
        for due in [nil, Times.today] as [CalendarDay?] {
            let watch = store(snapshot(mark))
            #expect(watch.completeFromReminder(Tasks.today.id, accountKey: fixtureAccountKey, due: due))
            #expect(watch.queue.changes.map(\.command.namesake) == [nil])
            let other = store(snapshot(nil))
            #expect(
                other.completeFromReminder(
                    Tasks.today.id, accountKey: fixtureAccountKey, due: due,
                    namesake: WatchReminderResponse.namesake(fromUserInfo: ["opentodo.namesake": mark])))
            #expect(other.queue.changes.map(\.command.namesake) == [mark])
        }
    }

    @Test("The iPhone marks its rows, performs a change for the row it was made on, and keeps the completed row marked")
    func onPhone() async throws {
        let (port, transport) = (FakePort(), FakeTransport())
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port, accountKey: fixtureAccountKey,
            calendar: Times.calendar, timing: .immediate, now: { Times.now })
        await bridge.todayChanged(TodayAhead(tasks: [Tasks.today], namesakes: namesakes(Tasks.today)))
        #expect(transport.snapshots.last?.items.map(\.namesake) == [mark])

        await bridge.receive(
            commandsEnvelope(
                .complete(Tasks.today.id, id: "marked", issuedAt: Times.now, namesake: mark),
                .complete(Tasks.timed.id, id: "plain", issuedAt: Times.now)))
        #expect(port.shown("marked") == ShownTask(Tasks.today.id, namesake: mark))
        #expect(port.shown("plain") == ShownTask(Tasks.timed.id))

        // Completed now, and not in Today any more.
        await bridge.todayChanged(TodayAhead(tasks: []))
        let row = try #require(transport.snapshots.last?.items.first)
        #expect(row.isCompleted)
        #expect(row.namesake == mark)
    }
}
