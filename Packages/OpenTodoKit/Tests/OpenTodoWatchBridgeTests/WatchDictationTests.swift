import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoWatchBridge

/// A task dictated on the Watch gets the date and time its words name (issue #350):
/// read on the Watch, shown on the review page, sent beside the whole dictated line, and
/// saved by the iPhone. Wednesday 11 March 2026, 11:00 in Berlin.
@Suite("Watch dictation: date and time")
@MainActor
struct WatchDictationTests {
    let clock = TestClock()
    let transport = FakeTransport()
    let friday = Times.today.adding(days: 2)

    func makeStore(dayStartMinutes: Int? = nil) -> WatchTodayStore {
        let store = WatchTodayStore(
            outbox: WatchCommandOutbox(storage: InMemoryWatchBridgeStorage(), now: clock.closure),
            snapshotStorage: InMemoryWatchBridgeStorage(), calendar: Times.calendar, now: clock.closure)
        store.receive(
            .snapshot(
                TodaySnapshot(
                    generatedAt: Times.now, buckets: Tasks.buckets, dayStartMinutes: dayStartMinutes,
                    accountKey: fixtureAccountKey)))
        return store
    }

    // MARK: Reading

    @Test("English and German words become a title and a due date")
    func reads() {
        let english = WatchDictation("  Call the plumber on Friday at 3pm ", now: Times.now, calendar: Times.calendar)
        #expect(english.line == "Call the plumber on Friday at 3pm")
        #expect(english.title == "Call the plumber")
        #expect(english.due == .floating(friday, hour: 15))

        let german = WatchDictation("Klempner anrufen morgen um 15 Uhr", now: Times.now, calendar: Times.calendar)
        #expect(german.title == "Klempner anrufen")
        #expect(german.due == .floating(Times.today.adding(days: 1), hour: 15))

        let day = WatchDictation("Milch kaufen übermorgen", now: Times.now, calendar: Times.calendar)
        #expect(day.title == "Milch kaufen")
        #expect(day.due == .allDay(Times.today.adding(days: 2)))
    }

    @Test("No date, or one kept as text: every word is the title")
    func plain() {
        let plain = WatchDictation("Buy stamps", now: Times.now, calendar: Times.calendar)
        #expect(plain.recognised == nil)
        #expect(plain.title == "Buy stamps")
        #expect(plain.due == nil)

        let kept = WatchDictation("Read Tomorrow Never Dies tomorrow", now: Times.now, calendar: Times.calendar)
        // Two dates are ambiguous: nothing is read.
        #expect(kept.recognised == nil)

        let dated = WatchDictation("Buy stamps tomorrow", now: Times.now, calendar: Times.calendar)
        #expect(dated.due != nil)
        #expect(dated.keepingWordsAsText.title == "Buy stamps tomorrow")
        #expect(dated.keepingWordsAsText.due == nil)
    }

    @Test(
        "A part of the day beside a clock time: the clock time counts (issue #42)",
        arguments: [
            ("Zahnarzt morgen früh um 8", "Zahnarzt", 8), ("Dentist tomorrow morning at 8", "Dentist", 8),
            ("Essen morgen Abend um 19 Uhr", "Essen", 19),
        ])
    func partOfDayWithClockTime(line: String, title: String, hour: Int) {
        let dictation = WatchDictation(line, now: Times.now, calendar: Times.calendar)
        #expect(dictation.due == .floating(Times.today.adding(days: 1), hour: hour))
        #expect(dictation.title == title && dictation.line == line)
        #expect(dictation.keepingWordsAsText.title == line)
    }

    @Test(
        "A part of the day that contradicts the clock time: every word is the title (issue #42)",
        arguments: ["Zahnarzt morgen früh um 20 Uhr", "Dentist tomorrow morning at 8pm"])
    func contradictingPartOfDay(line: String) {
        let dictation = WatchDictation(line, now: Times.now, calendar: Times.calendar)
        #expect(dictation.recognised == nil && dictation.title == line)
    }

    @Test("Today is the account's day: the snapshot's day start counts")
    func dayStart() {
        // 02:00 on Thursday is still Wednesday with a 04:30 day start.
        clock.advance(by: 15 * 3_600)
        #expect(makeStore(dayStartMinutes: 270).dictation("Buy stamps tomorrow").due == .allDay(Times.today.adding(days: 1)))
        #expect(makeStore().dictation("Buy stamps tomorrow").due == .allDay(Times.today.adding(days: 2)))
    }

    // MARK: Queue and wire

    @Test("The store queues the whole line with what was recognised; the row shows the title")
    func queues() throws {
        let store = makeStore()
        let dictation = store.dictation("Buy stamps Friday 9:30")
        #expect(dictation.due == .floating(friday, hour: 9, minute: 30))
        #expect(store.addFromDictation(dictation))

        let command = try #require(store.queue.changes.last?.command)
        #expect(command.kind == .createFromDictation)
        guard case let .dictation(_, title) = command.payload else {
            Issue.record("A dictation payload")
            return
        }
        #expect(title == "Buy stamps Friday 9:30", "An older iPhone app saves every word")
        #expect(command.recognised == WatchDictation.Recognised(title: "Buy stamps", due: .floating(friday, hour: 9, minute: 30)))
        #expect(command.dictatedTitle == "Buy stamps")
        #expect(store.content().addedToInbox.map(\.item.title) == ["Buy stamps"])

        #expect(store.addFromDictation(dictation.keepingWordsAsText))
        #expect(store.queue.changes.last?.command.recognised == nil)
        #expect(store.content().addedToInbox.map(\.item.title) == ["Buy stamps", "Buy stamps Friday 9:30"])
        #expect(!store.addFromDictation(WatchDictation(line: "  ")))
    }

    @Test("The row of a dictated task shows the date its words named, not only the title without them (audit G-8)")
    func rowKeepsDate() throws {
        let store = makeStore(dayStartMinutes: 270)
        let friday930 = Due.floating(friday, hour: 9, minute: 30)
        #expect(store.addFromDictation(store.dictation("Buy stamps Friday 9:30")))
        let row = try #require(store.content().addedToInbox.first)
        #expect(row.item.title == "Buy stamps")
        #expect(row.item.due == friday930)
        #expect(row.due == .dictated(friday930, dayStartMinutes: 270))

        #expect(store.addFromDictation(store.dictation("Buy stamps Friday 9:30").keepingWordsAsText))
        #expect(store.content().addedToInbox.last?.due == .noDueDate, "Kept as text: no date")

        // Not assigned yet (begun before an account was known): the same.
        let unassigned = WatchTodayStore.inMemory(calendar: Times.calendar, now: clock.closure)
        #expect(unassigned.addFromDictation(unassigned.dictation("Buy stamps tomorrow")))
        let waiting = try #require(unassigned.content().unassigned.first)
        #expect(waiting.item.title == "Buy stamps")
        #expect(waiting.due == .dictated(.allDay(Times.today.adding(days: 1)), dayStartMinutes: 0))
    }

    @Test("The recognition is optional on the wire and survives a round trip")
    func wire() throws {
        let recognised = WatchDictation.Recognised(title: "Buy stamps", due: .floating(friday, hour: 9, minute: 30))
        let command = WatchCommand.createFromDictation(
            title: "Buy stamps Friday 9:30", taskID: "task-new", id: "cmd-1", issuedAt: Times.now,
            recognised: recognised)
        let data = try WatchMessageCoder.encode(command)
        #expect(try WatchMessageCoder.decode(WatchCommand.self, from: data) == command)

        // A Watch app from before the field: no key, nothing recognised.
        let old = WatchCommand.createFromDictation(
            title: "Buy stamps Friday 9:30", taskID: "task-new", id: "cmd-1", issuedAt: Times.now)
        let oldJSON = String(decoding: try WatchMessageCoder.encode(old), as: UTF8.self)
        #expect(!oldJSON.contains("recognised"))
        #expect(try WatchMessageCoder.decode(WatchCommand.self, from: Data(oldJSON.utf8)).recognised == nil)

        // A recognition this build cannot use is dropped; the command still arrives whole.
        let json = String(decoding: data, as: UTF8.self)
        let broken = json.replacingOccurrences(of: #""title":"Buy stamps""#, with: #""title":"  ""#)
        #expect(broken != json)
        let decoded = try WatchMessageCoder.decode(WatchCommand.self, from: Data(broken.utf8))
        #expect(decoded.recognised == nil)
        #expect(decoded.dictatedTitle == "Buy stamps Friday 9:30")

        // Only a dictation carries one.
        #expect(WatchCommand.complete("task-a", id: "cmd-2", issuedAt: Times.now).recognised == nil)
        #expect(WatchSchema.version == 2, "An optional field keeps the schema version")
    }

    // MARK: iPhone

    @Test("The iPhone saves the title without the words, with the due date, in the Inbox")
    func phoneSaves() async throws {
        let repository = FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: fixturePort(repository),
            accountKey: fixtureAccountKey, calendar: Times.calendar, timing: .immediate, now: { Times.now })
        let due = Due.floating(friday, hour: 9, minute: 30)
        let dated = WatchCommand.createFromDictation(
            title: "Buy stamps Friday 9:30", taskID: "task-dated", id: "cmd-1", issuedAt: Times.now,
            recognised: WatchDictation.Recognised(title: "Buy stamps", due: due))
        let plain = WatchCommand.createFromDictation(
            title: "Buy envelopes Friday", taskID: "task-plain", id: "cmd-2", issuedAt: Times.now)
        await bridge.receive(commandsEnvelope(dated, plain))

        let saved = try #require(await repository.task("task-dated"))
        #expect(saved.title == "Buy stamps")
        #expect(saved.due == due)
        #expect(saved.projectID == nil, "Dictated tasks go to the Inbox")
        let whole = try #require(await repository.task("task-plain"))
        #expect(whole.title == "Buy envelopes Friday")
        #expect(whole.due == nil)
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }
}
