import OpenTodoModel
import Testing

/// How far a report to the server may reach (``ReminderCoverageBasis/until(pending:now:window:)``).
@Suite("Reminder coverage")
struct ReminderCoverageBasisTests {
    private typealias Basis = ReminderCoverageBasis
    private static let minute: Int64 = 60_000
    private static let day: Int64 = 86_400_000
    private static let now: Int64 = 1_796_724_000_000
    private static let end = now + 7 * day

    private func firing(_ id: String, _ minutes: Int64) -> Basis.Firing {
        Basis.Firing(ReminderID(id), at: Self.now + minutes * Self.minute)
    }

    private func until(
        _ entries: [Basis.Entry], pending: [Basis.Firing], cursor: Int64 = 7, clockOffset: Int64 = 0
    ) -> Int64? {
        Basis(cursor: cursor, clockOffset: clockOffset, entries: entries)
            .until(pending: Set(pending), now: Self.now, window: 7 * Self.day)
    }

    @Test("Everything pending: the whole window, inclusive")
    func complete() {
        let near = firing("near", 5)
        let last = Basis.Firing("last", at: Self.end)
        #expect(until([], pending: []) == Self.end)
        #expect(until([.init(near), .init(last)], pending: [near, last]) == Self.end)
        #expect(until([.init(near), .init(last)], pending: [near]) == Self.end - 1)
        let later = Basis.Firing("later", at: Self.end + 1)
        #expect(until([.init(later)], pending: []) == Self.end, "Past the window it limits nothing")
    }

    @Test("It ends before the first firing that is not pending, also when others at that time are")
    func partial() {
        let (near, tied, missing, far) = (firing("a", 5), firing("b", 30), firing("c", 30), firing("d", 60))
        let entries = [far, missing, near, tied].map { Basis.Entry($0) }
        #expect(until(entries, pending: [near, tied, far]) == missing.fireAt - 1)
        #expect(until(entries, pending: []) == near.fireAt - 1)
    }

    @Test("The old time of a moved reminder covers nothing")
    func moved() {
        #expect(until([.init(firing("r", 45))], pending: [firing("r", 30)]) == firing("r", 45).fireAt - 1)
    }

    @Test("One that arrived just after its time is left to the server, until that is done with it")
    func past() {
        let missed = firing("r", -3)
        #expect(until([.init(missed)], pending: []) == missed.fireAt - 1)
        #expect(until([.init(missed)], pending: [missed]) == Self.end, "The system is about to show it")
        #expect(until([.init(missed, answeredAt: missed.fireAt)], pending: []) == Self.end)
        #expect(
            until([.init(missed, answeredAt: missed.fireAt - 1)], pending: []) == missed.fireAt - 1,
            "An answer to an earlier firing")
        #expect(until([.init(firing("r", -9))], pending: []) == firing("r", -9).fireAt - 1)
        #expect(until([.init(firing("r", -10))], pending: []) == Self.end, "The server no longer tries it")
    }

    @Test("An interval: up to the next firing, which this device does not schedule")
    func interval() {
        let ahead = firing("r", 30)
        #expect(
            until([.init(ahead, repetition: .every(minutes: 15))], pending: [ahead]) == firing("r", 45).fireAt - 1)
        // Fired at -40, -25, -10 and next at 5. The one at -10 is too old to be tried again.
        let fired = Basis.Entry(firing("r", -40), answeredAt: firing("r", -40).fireAt, repetition: .every(minutes: 15))
        #expect(until([fired], pending: []) == firing("r", 5).fireAt - 1)
        // At -5 the server may still try, unless it recorded it.
        var recent = Basis.Entry(firing("r", -20), answeredAt: firing("r", -20).fireAt, repetition: .every(minutes: 15))
        #expect(until([recent], pending: []) == firing("r", -5).fireAt - 1)
        recent.answeredAt = firing("r", -5).fireAt
        #expect(until([recent], pending: []) == firing("r", 10).fireAt - 1)
    }

    @Test("A repeat at an unknown time: nothing after the firing that is pending")
    func unknownRepeat() {
        let ahead = firing("r", 30)
        #expect(until([.init(ahead, repetition: .unknown)], pending: [ahead]) == ahead.fireAt)
        #expect(until([.init(ahead, repetition: .unknown)], pending: []) == ahead.fireAt - 1)
        let overdue = Basis.Entry(firing("r", -600), answeredAt: Self.now, repetition: .unknown)
        #expect(until([overdue], pending: []) == Self.now - 10 * Self.minute, "Nothing ahead is covered")
        let ancient = Basis.Firing("r", at: Self.now - 402 * Self.day)
        #expect(until([.init(ancient, repetition: .unknown)], pending: []) == Self.end)
    }

    @Test("A wrong clock schedules at the wrong time, so nothing is said")
    func clock() {
        #expect(until([], pending: [], clockOffset: 5 * Self.minute) == nil)
        #expect(until([], pending: [], clockOffset: -5 * Self.minute) == nil)
        #expect(until([], pending: [], clockOffset: -5 * Self.minute + 1) == Self.end)
        #expect(until([], pending: [], cursor: -1) == nil)
        #expect(Basis(cursor: 0, entries: []).until(pending: [], now: -Self.day, window: 0) == 0, "Never negative")
    }
}
