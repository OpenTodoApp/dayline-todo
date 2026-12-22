import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// What the byte limit of the lists next to Today leaves out (issue #97). The limit is found by
// halving; it must cut exactly what encoding again after every row cut before. Synthetic tasks
// only, drawn from fixed seeds.

/// The limit as it was before, kept as the reference: encode, leave out a row, encode again. It
/// records every step, so the answer for any limit is the first step that fits.
private struct RowByRow {
    var steps: [(lists: WatchLists, bytes: Int)] = []

    init(_ lists: WatchLists) throws {
        // The titles are shortened first. `tasks` can't be set from here, so the lists are built again.
        var next = WatchLists(
            workspace: lists.workspace,
            tasks: lists.tasks.map { item in
                var item = item
                item.title = item.title.shortened(toBytes: WatchSchema.maximumTitleBytes)
                return item
            }, lists: lists.lists)
        repeat {
            steps.append((next, try WatchMessageCoder.encode(next).count))
        } while next.dropOneRow()
    }

    func lists(within limit: Int) -> WatchLists? {
        steps.first { $0.bytes <= limit }?.lists
    }
}

private let kinds: [WatchListID] = [
    .inbox, .upcoming, .project(ProjectID("p0")), .project(ProjectID("p1")), .project(ProjectID("p2")),
]

/// SplitMix64: the same lists for the same seed on every platform.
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

    mutating func chance(_ percent: Int) -> Bool {
        Int.random(in: 0..<100, using: &self) < percent
    }

    mutating func text(_ characters: ClosedRange<Int>) -> String {
        // One to 25 bytes of UTF-8 each; JSON writes some of them longer than they are.
        let alphabet = [
            "a", "W", " ", "\"", "\\", "/", "\n", "\u{1}", "ü", "e\u{301}", "ß", "漢", "ي", "\u{2028}", "🙂", "🇩🇪",
            "👩‍👩‍👧‍👦",
        ]
        let plain = chance(40)
        return (0..<Int.random(in: characters, using: &self))
            .map { _ in plain ? "a" : alphabet.randomElement(using: &self)! }.joined()
    }

    mutating func item(_ id: String) -> TodaySnapshot.Item {
        // Mostly ordinary titles, some over the title limit.
        let title = chance(15) ? text(300...1_200) : text(0...120)
        let day = Times.today.adding(days: Int.random(in: 0...7, using: &self))
        let due: Due? = chance(50) ? nil : (chance(50) ? .allDay(day) : .floating(day, hour: 9))
        let isCompleted = chance(15)
        return TodaySnapshot.Item(
            id: TaskID(id), title: title, due: due, isOverdue: false, isCompleted: isCompleted,
            completedAt: isCompleted ? Times.at(-0.1 * Double(Int.random(in: 0...9_999, using: &self))) : nil,
            deadline: chance(10) ? day : nil, priority: chance(70) ? Int.random(in: 1...4, using: &self) : nil,
            isEvening: chance(50) ? false : nil, start: chance(10) ? day : nil)
    }

    /// Up to five lists of up to 25 rows that share some tasks.
    mutating func lists() -> WatchLists {
        let count = Int.random(in: 1...130, using: &self)
        let items = (0..<count).map { item((chance(20) ? "ü-\"" : "t-") + String($0)) }
        let ids = items.map(\.id)
        var lists: [WatchLists.List] = []
        for kind in kinds where chance(80) {
            var rows = Array(ids.shuffled(using: &self).prefix(Int.random(in: 0...30, using: &self)))
            var groups: [WatchLists.Group] = []
            if kind == .upcoming {
                for offset in 1...7 {
                    let taken = rows.prefix(Int.random(in: 0...6, using: &self))
                    rows.removeFirst(taken.count)
                    groups.append(.init(day: Times.today.adding(days: offset), taskIDs: Array(taken)))
                }
            } else {
                groups = [.init(taskIDs: rows)]
            }
            var name: String?
            if case .project = kind { name = text(0...80) }
            lists.append(.init(id: kind, name: name, groups: groups, openCount: Int.random(in: 0...60, using: &self)))
        }
        let workspace =
            chance(50) ? WatchLists.Workspace(id: "ws", name: text(1...80), isDefault: chance(50)) : nil
        return WatchLists(workspace: workspace, tasks: items, lists: lists)
    }
}

private func item(_ id: String, title: String) -> TodaySnapshot.Item {
    TodaySnapshot.Item(id: TaskID(id), title: title, due: nil, isOverdue: false)
}

/// Lists of `rows` rows each, no task in two of them.
private func lists(rows: [Int], title: String, workspace: WatchLists.Workspace? = nil) -> WatchLists {
    let ids = rows.enumerated().map { list, count in (0..<count).map { TaskID("l\(list)-\($0)") } }
    return WatchLists(
        workspace: workspace, tasks: ids.joined().map { item($0.rawValue, title: title) },
        lists: zip(kinds, ids).map { kind, ids in
            let day = kind == .upcoming ? Times.today.adding(days: 1) : nil
            return WatchLists.List(
                id: kind, groups: [WatchLists.Group(day: day, taskIDs: ids)], openCount: ids.count)
        })
}

private func rowCounts(_ lists: WatchLists?) -> [Int]? {
    lists?.lists.map(\.rowCount)
}

@Suite("Watch lists: the byte limit")
struct WatchListsLimitTests {
    @Test("The same rows, titles and bytes as leaving out one row at a time", arguments: UInt64(0)..<32)
    func sameAsRowByRow(seed: UInt64) throws {
        var random = SeededRandom(seed: seed)
        let lists = random.lists()
        let reference = try RowByRow(lists)
        var limits = [WatchLists.maximumBytes, 0, 1]
        // Right at a step, and one byte to each side of it.
        var steps = [reference.steps.startIndex, reference.steps.endIndex - 1]
        for _ in 0..<3 { steps.append(reference.steps.indices.randomElement(using: &random)!) }
        for step in steps {
            let bytes = reference.steps[step].bytes
            limits += [bytes - 1, bytes, bytes + 1]
        }
        for limit in limits {
            let expected = reference.lists(within: limit)
            let result = lists.withinWireLimit(limit)
            #expect(result == expected, "Limit \(limit)")
            // The same on the wire as well, byte for byte.
            let sent = try result.map { try WatchMessageCoder.encode($0) }
            let expectedSent = try expected.map { try WatchMessageCoder.encode($0) }
            #expect(sent == expectedSent)
        }
        #expect(lists.withinWireLimit() == reference.lists(within: WatchLists.maximumBytes))
    }

    @Test("Every row less is fewer bytes, which the halving relies on", arguments: UInt64(100)..<108)
    func shrinks(seed: UInt64) throws {
        var random = SeededRandom(seed: seed)
        let sizes = try RowByRow(random.lists()).steps.map(\.bytes)
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test("Five full lists are encoded at most eight times, lists that fit once")
    func encodings() throws {
        let full = lists(rows: [25, 25, 25, 25, 25], title: "Synthetic")
        let reference = try RowByRow(full)
        #expect(reference.steps.count == 126)
        for limit in reference.steps.map(\.bytes) + [0] {
            var count = 0
            let result = full.withinWireLimit(limit) { lists in
                count += 1
                return WatchLists.encodedSize(lists)
            }
            #expect(result == reference.lists(within: limit))
            #expect(count <= (limit == reference.steps[0].bytes ? 1 : 8))
        }
    }

    @Test("The longest list loses its last rows first, the first one of equally long lists")
    func priority() throws {
        let sample = lists(rows: [4, 6, 2], title: "Synthetic")
        let steps = try RowByRow(sample).steps.map(\.bytes)
        let expected: [[Int]?] = [
            [4, 6, 2], [4, 5, 2], [4, 4, 2], [3, 4, 2], [3, 3, 2], [2, 3, 2], [2, 2, 2], [1, 2, 2], [1, 1, 2],
            [1, 1, 1], [0, 1, 1], [0, 0, 1], [0, 0, 0],
        ]
        #expect(steps.map { rowCounts(sample.withinWireLimit($0)) } == expected)
        let cut = try #require(sample.withinWireLimit(steps[4]))
        #expect(cut.list(.upcoming)?.groups.first?.taskIDs == ["l1-0", "l1-1", "l1-2"])
        #expect(cut.lists.map(\.openCount) == [4, 6, 2], "What is left out still counts")
        #expect(cut.tasks.count == 8)
    }

    @Test("A task in two lists travels until both have left it out")
    func sharedTask() throws {
        let tasks = (0..<3).map { item("t-\($0)", title: "Synthetic") }
        let ids = tasks.map(\.id)
        let sample = WatchLists(
            tasks: tasks,
            lists: [
                .init(id: .inbox, groups: [.init(taskIDs: ids)], openCount: 3),
                .init(id: .project("p"), name: "P", groups: [.init(taskIDs: [ids[2]])], openCount: 1),
            ])
        let steps = try RowByRow(sample).steps.map(\.bytes)
        #expect(sample.withinWireLimit(steps[1])?.tasks.map(\.id) == ids, "Still in the project")
        #expect(sample.withinWireLimit(steps[2])?.tasks.map(\.id) == [ids[0], ids[2]])
    }

    @Test("Exactly at the limit nothing is left out, one byte more costs one row")
    func boundary() throws {
        // Fill up with one-byte characters, so that the size can be hit exactly.
        let long = String(repeating: "x", count: 700)
        let tasks = (0..<25).map { item("in-\($0)", title: long) }
        let project = (0..<25).map { item("p-\($0)", title: "x") }
        func sample(filled count: Int) -> WatchLists {
            var project = project
            for index in 0..<count { project[index % 25].title += "x" }
            return WatchLists(
                tasks: tasks + project,
                lists: [
                    .init(id: .inbox, groups: [.init(taskIDs: tasks.map(\.id))], openCount: 25),
                    .init(id: .project("p"), name: "P", groups: [.init(taskIDs: project.map(\.id))], openCount: 25),
                ])
        }
        let bytes = try WatchMessageCoder.encode(sample(filled: 0)).count
        let room = WatchLists.maximumBytes - bytes
        try #require((1..<25 * 700).contains(room))
        let exact = sample(filled: room)
        #expect(try WatchMessageCoder.encode(exact).count == WatchLists.maximumBytes)
        #expect(exact.withinWireLimit() == exact)
        #expect(rowCounts(sample(filled: room + 1).withinWireLimit()) == [24, 25])
    }

    @Test("Titles are cut between characters before any row goes, also when all of it fits")
    func unicodeTitles() throws {
        for character in ["ü", "e\u{301}", "漢", "👩‍👩‍👧‍👦", "\u{1}"] {
            let sample = lists(rows: [2], title: String(repeating: character, count: 800))
            let cut = try #require(sample.withinWireLimit())
            let kept = (WatchSchema.maximumTitleBytes - "…".utf8.count) / character.utf8.count
            let title = String(repeating: character, count: kept) + "…"
            #expect(cut.tasks.map(\.title) == [title, title])
            #expect(rowCounts(cut) == [2])
        }
    }

    @Test("Without rows: lists without any still travel, a frame over the limit does not")
    func noRows() throws {
        #expect(WatchLists(tasks: [], lists: []).withinWireLimit() == WatchLists(tasks: [], lists: []))
        #expect(WatchLists(tasks: [], lists: []).withinWireLimit(1) == nil)
        // A workspace's ID has no limit of its own: even without any row this is too much.
        let id = WorkspaceID(String(repeating: "w", count: WatchLists.maximumBytes))
        let workspace = WatchLists.Workspace(id: id, name: "W", isDefault: true)
        for rows in [[0], [1], [25, 25]] {
            #expect(lists(rows: rows, title: "Synthetic", workspace: workspace).withinWireLimit() == nil)
        }
    }

    @Test("Lists that cannot be encoded are left out, as before")
    func unencodable() {
        var broken = item("done", title: "Synthetic")
        broken.completedAt = Date(timeIntervalSinceReferenceDate: .infinity)
        let sample = WatchLists(
            tasks: [broken], lists: [.init(id: .inbox, groups: [.init(taskIDs: ["done"])], openCount: 0)])
        #expect(sample.withinWireLimit() == nil)
        #expect(sample.withinWireLimit(.max) == nil)
    }
}
