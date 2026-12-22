import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// What the byte limit of a whole snapshot leaves out (issue #97). How many rows go is found by
// doubling and halving; it must cut exactly what encoding again after every row cut before.
// Synthetic tasks only, drawn from fixed seeds.

/// What became of a snapshot: its body, or the size in the error when it is too large without rows.
private enum Outcome: Equatable {
    case body(Data)
    case tooLarge(Int)
}

/// The limit as it was before, kept as the reference: encode, leave out a row, encode again until
/// it fits or no row is left. It records every step, so the outcome for any limit is the first step
/// that fits, or the size of the last one.
private struct RowByRow {
    /// The snapshot with its titles and lists cut, before any other row goes.
    let whole: TodaySnapshot
    /// The body of ``whole``, then the one after each row left out.
    private(set) var bodies: [Data] = []

    init(_ snapshot: TodaySnapshot) throws {
        whole = snapshot.withTitlesWithinWireLimit()
        var next = whole
        repeat {
            bodies.append(try WatchMessageCoder.encode(next))
        } while next.dropOneItemForWire()
    }

    var sizes: [Int] { bodies.map(\.count) }

    func outcome(within limit: Int) -> Outcome {
        if let body = bodies.first(where: { $0.count <= limit }) { return .body(body) }
        return .tooLarge(bodies[bodies.count - 1].count)
    }
}

/// The outcome now, and how often the snapshot was encoded for it.
private func outcome(of whole: TodaySnapshot, within limit: Int) throws -> (outcome: Outcome, encodings: Int) {
    var encodings = 0
    do {
        let body = try whole.bodyWithinWireLimit(limit) { snapshot in
            encodings += 1
            return try WatchMessageCoder.encode(snapshot)
        }
        return (.body(body), encodings)
    } catch let EncodingError.invalidValue(value as Int, context) where context.debugDescription == "Watch body limit" {
        return (.tooLarge(value), encodings)
    }
}

/// The most encodings that leaving out `rows` rows may take: two for every binary digit.
private func maximumEncodings(rows: Int) -> Int {
    max(1, 2 * (Int.bitWidth - rows.leadingZeroBitCount))
}

/// Compares both ways right at the given steps and one byte to each side of them.
private func expectSame(_ reference: RowByRow, at steps: some Sequence<Int>) throws {
    for step in steps {
        let bytes = reference.bodies[step].count
        for limit in [bytes - 1, bytes, bytes + 1] {
            let result = try outcome(of: reference.whole, within: limit)
            #expect(result.outcome == reference.outcome(within: limit), "Step \(step), limit \(limit)")
            guard limit == bytes else { continue }
            #expect(result.encodings <= maximumEncodings(rows: step))
            #expect(result.encodings <= step + 2, "At most one more than row by row")
        }
    }
}

private func expectShrinking(_ reference: RowByRow) {
    let sizes = reference.sizes
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 > $1 })
}

/// SplitMix64: the same snapshots for the same seed on every platform.
private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func number(_ range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func chance(_ percent: Int) -> Bool {
        number(0...99) < percent
    }

    mutating func text(_ characters: ClosedRange<Int>) -> String {
        // One to 25 bytes of UTF-8 each; JSON writes some of them longer than they are.
        let alphabet = [
            "a", "W", " ", "\"", "\\", "/", "\n", "\u{1}", "ü", "e\u{301}", "ß", "漢", "ي", "\u{2028}", "🙂", "🇩🇪",
            "👩‍👩‍👧‍👦",
        ]
        let plain = chance(40)
        return (0..<number(characters)).map { _ in plain ? "a" : alphabet.randomElement(using: &self)! }.joined()
    }

    mutating func item(_ id: String, isCompleted: Bool = false) -> TodaySnapshot.Item {
        let day = Times.today.adding(days: number(0...7))
        let due: Due? = chance(30) ? nil : (chance(50) ? .allDay(day) : .floating(day, hour: 9))
        return TodaySnapshot.Item(
            id: TaskID((chance(20) ? "ü-\"" : "t-") + id), title: chance(10) ? text(300...1_200) : text(0...90),
            due: due, isOverdue: chance(20), isCompleted: isCompleted,
            completedAt: isCompleted ? Times.at(-0.1 * Double(number(0...9_999))) : nil,
            deadline: chance(10) ? day : nil, priority: chance(70) ? number(1...4) : nil,
            isEvening: chance(50) ? chance(50) : nil, start: chance(10) ? day : nil)
    }

    mutating func lists() -> WatchLists {
        let tasks = (0..<number(0...80)).map { item("l\($0)") }
        let ids = tasks.map(\.id)
        var lists: [WatchLists.List] = []
        for kind in listKinds where chance(80) {
            let rows = Array(ids.shuffled(using: &self).prefix(number(0...30)))
            let half = rows.count / 2
            let groups: [WatchLists.Group] =
                kind == .upcoming
                ? [
                    .init(day: Times.today.adding(days: 1), taskIDs: Array(rows[..<half])),
                    .init(day: Times.today.adding(days: 2), taskIDs: Array(rows[half...])),
                ] : [.init(taskIDs: rows)]
            lists.append(.init(id: kind, name: chance(50) ? text(0...80) : nil, groups: groups, openCount: rows.count))
        }
        return WatchLists(
            workspace: chance(50) ? WatchLists.Workspace(id: "ws", name: text(1...80), isDefault: true) : nil,
            tasks: tasks, lists: lists)
    }

    /// Any mix of lists, days ahead (some without tasks), open and completed rows; any can be missing.
    mutating func snapshot() -> TodaySnapshot {
        var items: [TodaySnapshot.Item] = []
        if chance(85) { items += (0..<number(0...50)).map { item("o\($0)") } }
        if chance(60) { items += (0..<number(0...10)).map { item("c\($0)", isCompleted: true) } }
        if chance(20) { items.shuffle(using: &self) }
        var ahead: [TodaySnapshot.Day] = []
        if chance(75) {
            for offset in 1...6 where chance(80) {
                let rows = chance(15) ? [] : (0..<number(1...12)).map { item("a\(offset)-\($0)") }
                ahead.append(.init(day: Times.today.adding(days: offset), items: rows))
            }
        }
        var snapshot = TodaySnapshot(
            generatedAt: Times.at(Double(number(0...9_999)) * 0.1), items: items, totalCount: number(0...90),
            appliedCommandIDs: (0..<number(0...50)).map { CommandID("c-\($0)") },
            dayStartMinutes: chance(50) ? 240 : nil, accountKey: fixtureAccountKey, ahead: ahead,
            coveredThrough: chance(80) ? Times.today.adding(days: 6) : nil,
            order: chance(50) ? TodaySnapshot.Order(series: "s", number: number(1...9_999)) : nil)
        if chance(50) { snapshot.setEnrolledAccounts(["other", "third"]) }
        if chance(75) { snapshot.setLists(lists()) }
        return snapshot
    }
}

private let listKinds: [WatchListID] = [
    .inbox, .upcoming, .project(ProjectID("p0")), .project(ProjectID("p1")), .project(ProjectID("p2")),
]

private func items(_ prefix: String, _ count: Int, title: String, isCompleted: Bool = false) -> [TodaySnapshot.Item] {
    (0..<count).map {
        TodaySnapshot.Item(
            id: TaskID("\(prefix)\($0)"), title: title, due: nil, isOverdue: false, isCompleted: isCompleted,
            completedAt: isCompleted ? Times.at(Double($0)) : nil)
    }
}

/// `open` and `completed` rows of Today, `ahead` rows for each of the next days, and one list for
/// each number of `lists`, no task in two places.
private func snapshot(
    open: Int = 0, completed: Int = 0, ahead: [Int] = [], lists: [Int]? = nil, title: String = "Synthetic"
) -> TodaySnapshot {
    var snapshot = TodaySnapshot(
        generatedAt: Times.now,
        items: items("o", open, title: title) + items("c", completed, title: title, isCompleted: true),
        totalCount: 60, appliedCommandIDs: ["c-1", "c-2"], accountKey: fixtureAccountKey,
        ahead: ahead.enumerated().map { offset, count in
            .init(day: Times.today.adding(days: offset + 1), items: items("a\(offset + 1)-", count, title: title))
        }, coveredThrough: Times.today.adding(days: 6), order: .init(series: "s", number: 7))
    if let lists {
        let tasks = lists.enumerated().map { items("l\($0)-", $1, title: title) }
        snapshot.setLists(
            WatchLists(
                tasks: Array(tasks.joined()),
                lists: zip(listKinds, tasks).map { kind, tasks in
                    .init(id: kind, groups: [.init(taskIDs: tasks.map(\.id))], openCount: tasks.count)
                }))
    }
    return snapshot
}

private func decoded(_ body: Data) throws -> TodaySnapshot {
    try WatchMessageCoder.decode(TodaySnapshot.self, from: body)
}

@Suite("Watch snapshot: the byte limit")
struct WatchSnapshotLimitTests {
    @Test("The same bytes as leaving out one row at a time", arguments: UInt64(0)..<16)
    func sameAsRowByRow(seed: UInt64) throws {
        var random = SeededRandom(seed: seed)
        let snapshot = random.snapshot()
        let reference = try RowByRow(snapshot)
        expectShrinking(reference)
        let last = reference.bodies.count - 1
        try expectSame(reference, at: [0, last, random.number(0...last), random.number(0...last)])
        // The limit in use, by the public way.
        let sent = try WatchEnvelope.snapshot(snapshot)
        #expect(Outcome.body(sent.body) == reference.outcome(within: WatchSchema.maximumSnapshotBodyBytes))
    }

    @Test(
        "Whatever the snapshot is made of, every step is the same",
        arguments: [
            snapshot(),
            snapshot(open: 9),
            snapshot(completed: 9),
            snapshot(open: 4, completed: 5),
            snapshot(ahead: [3, 0, 4]),
            snapshot(open: 1, ahead: [2, 1]),
            snapshot(lists: []),
            snapshot(lists: [0, 0]),
            snapshot(lists: [3, 5, 2]),
            snapshot(open: 3, completed: 2, ahead: [2, 2], lists: [2, 1, 3]),
        ])
    func compositions(snapshot: TodaySnapshot) throws {
        let reference = try RowByRow(snapshot)
        expectShrinking(reference)
        try expectSame(reference, at: reference.bodies.indices)
        // Too large even without rows.
        let smallest = try #require(reference.sizes.last)
        #expect(try outcome(of: reference.whole, within: 0).outcome == Outcome.tooLarge(smallest))
    }

    @Test("Lists go first, then the days ahead from the last, open rows from the end, the oldest completed ones")
    func priority() throws {
        let sample = snapshot(open: 2, completed: 2, ahead: [1, 2], lists: [1, 2])
        let steps = try RowByRow(sample).sizes.map { limit -> String in
            guard case let .body(body) = try outcome(of: sample, within: limit).outcome else { return "too large" }
            let snapshot = try decoded(body)
            #expect(snapshot.totalCount == 60)
            #expect(snapshot.appliedCommandIDs == ["c-1", "c-2"])
            #expect(snapshot.accountKey == fixtureAccountKey)
            let lists = snapshot.lists.map { $0.lists.map { String($0.rowCount) }.joined(separator: "+") } ?? "-"
            let ahead = (snapshot.ahead ?? []).flatMap(\.items).map(\.id.rawValue).joined(separator: ",")
            let covered = snapshot.coveredThrough.map { Times.today.days(until: $0) } ?? -1
            let rows = snapshot.items.map(\.id.rawValue).joined(separator: ",")
            return "\(lists) | \(ahead) \(covered) | \(rows)"
        }
        #expect(
            steps == [
                "1+2 | a1-0,a2-0,a2-1 6 | o0,o1,c0,c1",
                "1+1 | a1-0,a2-0,a2-1 6 | o0,o1,c0,c1",
                "0+1 | a1-0,a2-0,a2-1 6 | o0,o1,c0,c1",
                "0+0 | a1-0,a2-0,a2-1 6 | o0,o1,c0,c1",
                "- | a1-0,a2-0,a2-1 6 | o0,o1,c0,c1",
                "- | a1-0,a2-0 1 | o0,o1,c0,c1",
                "- | a1-0 1 | o0,o1,c0,c1",
                "- |  0 | o0,o1,c0,c1",
                "- |  0 | o0,c0,c1",
                "- |  0 | c0,c1",
                "- |  0 | c1",
                "- |  0 | ",
            ])
    }

    @Test("A full snapshot is encoded at most 16 times, one that fits once")
    func encodings() throws {
        let full = snapshot(open: 40, completed: 10, ahead: [25, 25], lists: [25, 25, 25, 25, 25])
        let reference = try RowByRow(full)
        #expect(reference.bodies.count == 227)
        var most = 0
        for rows in [0, 1, 2, 3, 4, 7, 8, 15, 16, 31, 32, 63, 64, 125, 126, 127, 128, 176, 177, 216, 217, 226] {
            let limit = reference.bodies[rows].count
            let (result, encodings) = try outcome(of: full, within: limit)
            #expect(result == reference.outcome(within: limit), "\(rows) rows")
            #expect(encodings <= maximumEncodings(rows: rows), "\(rows) rows")
            most = max(most, encodings)
        }
        #expect(most <= 16)
        // Nothing fits: the whole one, then 1, 3, 7, 15, 31, 63, 127 and all 226 rows less.
        #expect(try outcome(of: full, within: 0).encodings == 9)
    }

    @Test("Exactly at 60 KiB nothing is left out, one byte more costs one row")
    func boundary() throws {
        // Fill up with one-byte characters, so that the size can be hit exactly.
        func sample(filled count: Int) -> TodaySnapshot {
            var ahead = items("a", 50, title: "x")
            for index in ahead.indices {
                ahead[index].title += String(repeating: "x", count: count / 50 + (index < count % 50 ? 1 : 0))
            }
            return TodaySnapshot(
                generatedAt: Times.now,
                items: items("o", 50, title: String(repeating: "x", count: WatchSchema.maximumTitleBytes)),
                accountKey: fixtureAccountKey, ahead: [.init(day: Times.today.adding(days: 3), items: ahead)],
                coveredThrough: Times.today.adding(days: 6))
        }
        let limit = WatchSchema.maximumSnapshotBodyBytes
        let room = limit - (try WatchMessageCoder.encode(sample(filled: 0)).count)
        try #require((1..<50 * (WatchSchema.maximumTitleBytes - 1)).contains(room))
        let exact = sample(filled: room)
        let sent = try WatchEnvelope.snapshot(exact)
        #expect(sent.body.count == limit)
        #expect(sent.decode() == .snapshot(exact))

        let over = sample(filled: room + 1)
        let cut = try decoded(WatchEnvelope.snapshot(over).body)
        let ahead = try #require(over.ahead?.first?.items)
        #expect(cut.items == over.items)
        #expect(cut.ahead?.first?.items == Array(ahead.dropLast()))
        #expect(cut.coveredThrough == Times.today.adding(days: 2))
    }

    @Test(
        "Titles of any script are cut between characters, then the same rows go",
        arguments: ["x", "ü", "e\u{301}", "漢", "ي", "🙂", "👩‍👩‍👧‍👦", "\"", "\u{1}"])
    func unicode(character: String) throws {
        let sample = snapshot(
            open: 40, completed: 10, ahead: [25, 25], lists: [25, 25], title: String(repeating: character, count: 800))
        let kept = (WatchSchema.maximumTitleBytes - "…".utf8.count) / character.utf8.count
        let title = String(repeating: character, count: kept) + "…"
        let envelope = try WatchEnvelope.snapshot(sample)
        #expect(envelope.body.count <= WatchSchema.maximumSnapshotBodyBytes)
        let reference = try RowByRow(sample)
        #expect(Outcome.body(envelope.body) == reference.outcome(within: WatchSchema.maximumSnapshotBodyBytes))
        let sent = try decoded(envelope.body)
        #expect(!sent.items.isEmpty)
        #expect(sent.items.allSatisfy { $0.title == title })
    }

    @Test("The day it reaches is the one value that changes: the JSON gets shorter whatever the days are")
    func coveredThrough() throws {
        let days = [
            CalendarDay(year: 2026, month: 3, day: 1), CalendarDay(year: 2027, month: 1, day: 1),
            CalendarDay(year: 2026, month: 3, day: 10), CalendarDay(year: 10_000, month: 1, day: 1),
            CalendarDay(year: 1_000, month: 1, day: 1), CalendarDay(year: 12_345, month: 6, day: 7),
        ]
        // The shortest rows there are, also in days that are out of order or empty.
        let shortest = { (count: Int) in
            (0..<count).map { _ in
                TodaySnapshot.Item(id: "", title: "", due: nil, isOverdue: true, isCompleted: true)
            }
        }
        let ends: [CalendarDay?] = [nil, days[0], days[3], days[5]]
        for end in ends {
            let sample = TodaySnapshot(
                generatedAt: Times.now, items: shortest(2), accountKey: fixtureAccountKey,
                ahead: days.enumerated().map { .init(day: $1, items: shortest($0 % 3)) }, coveredThrough: end)
            let reference = try RowByRow(sample)
            expectShrinking(reference)
            try expectSame(reference, at: reference.bodies.indices)
        }
    }

    @Test("A value that cannot be encoded fails the snapshot at once, also in a row that would have to go")
    func unencodable() throws {
        let title = String(repeating: "\u{1}", count: WatchSchema.maximumTitleBytes)
        let fine = snapshot(open: 40, completed: 2, ahead: [20], title: title)
        #expect(throws: Never.self) { try WatchEnvelope.snapshot(fine) }
        var inAhead = fine
        inAhead.ahead?[0].items[19].completedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        var inToday = fine
        inToday.items[41].completedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        var outside = fine
        outside.generatedAt = Date(timeIntervalSinceReferenceDate: .nan)
        for broken in [inAhead, inToday, outside] {
            var encodings = 0
            #expect(throws: EncodingError.self) {
                try broken.bodyWithinWireLimit { snapshot in
                    encodings += 1
                    return try WatchMessageCoder.encode(snapshot)
                }
            }
            #expect(encodings == 1)
            #expect(throws: EncodingError.self) { try WatchEnvelope.snapshot(broken) }
        }
    }

    @Test("An encoding that fails later ends the search with its error", arguments: 1...6)
    func failsLater(failing: Int) throws {
        let sample = snapshot(open: 9)
        // Four rows have to go: six encodings.
        let limit = try RowByRow(sample).sizes[4]
        #expect(try outcome(of: sample, within: limit).encodings == 6)
        var encodings = 0
        #expect(throws: TestFailure.diskFull) {
            try sample.bodyWithinWireLimit(limit) { snapshot in
                encodings += 1
                if encodings == failing { throw TestFailure.diskFull }
                return try WatchMessageCoder.encode(snapshot)
            }
        }
        #expect(encodings == failing)
    }

    @Test("What is never cut can be too large by itself: an error with the size that is left")
    func tooLargeWithoutRows() throws {
        for rows in [0, 1, 30] {
            var sample = snapshot(open: rows, ahead: [rows], lists: [rows])
            sample.accountKey = String(repeating: "k", count: WatchSchema.maximumSnapshotBodyBytes)
            let reference = try RowByRow(sample)
            let smallest = try #require(reference.sizes.last)
            #expect(smallest > WatchSchema.maximumSnapshotBodyBytes)
            let result = try outcome(of: reference.whole, within: WatchSchema.maximumSnapshotBodyBytes)
            #expect(result.outcome == Outcome.tooLarge(smallest))
            #expect(throws: EncodingError.self) { try WatchEnvelope.snapshot(sample) }
        }
    }
}
