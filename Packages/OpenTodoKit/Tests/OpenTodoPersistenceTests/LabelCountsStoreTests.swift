import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The count beside a label is the length of the list behind it. Every test compares the one query
/// for all labels with the lists themselves. Invented data only.
@Suite("Label counts: one query, the same tasks as the lists")
struct LabelCountsStoreTests {
    private static let now = Fixtures.referenceDate
    private static let today = CalendarDay(now, in: Fixtures.referenceCalendar)

    // MARK: The same tasks

    @Test(
        "Completed, deleted, archived, hidden, repeated and unknown: each change moves both alike",
        .timeLimit(.minutes(1)), arguments: StoreKind.allCases)
    func changes(kind: StoreKind) async throws {
        let store = try kind.make()
        let counts = try await Received(awaitingFirst: store.observeLabelCounts())
        #expect(await counts.latest { $0.isEmpty })

        var expected: [LabelID: Int] = [:]
        func follows(_ step: String, _ change: @Sendable (any LocalStoreTransaction) throws -> Void) async throws {
            try await store.write(change)
            let want = expected
            #expect(await counts.latest { $0 == want }, "\(step): \(counts.values.last ?? [:]), not \(want)")
            #expect(try await Self.listLengths(store) == want, "The lists after: \(step)")
        }

        try await follows("a task whose label is not known here") { try $0.upsertTask(Self.task("t1", ["a"])) }
        expected = ["a": 1]
        try await follows("its label arrives") { try $0.upsertLabel(TaskLabel(id: "a", name: "Errands")) }
        expected = ["a": 1, "b": 0]
        try await follows("a label without tasks") { try $0.upsertLabel(TaskLabel(id: "b", name: "")) }
        expected = ["a": 2, "b": 1]
        try await follows("a task with two labels, one of them twice") {
            try $0.upsertTask(Self.task("t2", ["a", "b", "a"]))
        }
        expected = ["a": 1, "b": 1]
        try await follows("the stored task names only the other label, and that twice") {
            try $0.upsertTask(Self.task("t2", ["b", "b"]))
        }
        expected = ["a": 2, "b": 1]
        try await follows("it names both again, one of them twice") {
            try $0.upsertTask(Self.task("t2", ["b", "a", "b"]))
        }
        expected = ["a": 3, "b": 1]
        try await follows("a subtask, deferred, in a project this device has not received") {
            var task = Self.task("t3", ["a", "elsewhere"], project: "p")
            (task.parentID, task.start) = ("t1", .someday)
            try $0.upsertTask(task)
        }
        try await follows("its project arrives") { try $0.upsertProject(Project(id: "p", name: "Garden")) }
        expected = ["a": 2, "b": 1]
        try await follows("the project is archived") {
            try $0.upsertProject(Project(id: "p", name: "Garden", isArchived: true))
        }
        expected = ["a": 3, "b": 1]
        try await follows("the project is active again") { try $0.upsertProject(Project(id: "p", name: "Garden")) }
        expected = ["a": 2, "b": 1]
        try await follows("the project is deleted") { try $0.setProjectDeletedAt("p", Self.now) }
        expected = ["a": 3, "b": 1]
        try await follows("the project is restored") { try $0.setProjectDeletedAt("p", nil) }
        expected = ["a": 2, "b": 0]
        try await follows("a task is completed") { try $0.upsertTask(Self.task("t2", ["a", "b"], completed: true)) }
        expected = ["a": 3, "b": 1]
        try await follows("it is open again") { try $0.upsertTask(Self.task("t2", ["a", "b"])) }
        expected = ["a": 2, "b": 0]
        try await follows("it is deleted") { try $0.upsertTask(Self.task("t2", ["a", "b"], deleted: true)) }
        expected = ["a": 2, "b": 1]
        try await follows("it is restored with one label less") { try $0.upsertTask(Self.task("t2", ["b"])) }
        expected = ["b": 1]
        try await follows("a label is deleted") {
            try $0.upsertLabel(TaskLabel(id: "a", name: "Errands", deletedAt: Self.now))
        }
        expected = ["a": 2, "b": 1]
        try await follows("the label is restored") { try $0.upsertLabel(TaskLabel(id: "a", name: "Errands")) }
        expected = ["a": 1, "b": 1]
        try await follows("a task is purged") { try $0.removeTask("t1") }
    }

    @Test(
        "Random accounts and changes: every count is the length of its list",
        .timeLimit(.minutes(1)), arguments: StoreKind.allCases)
    func random(kind: StoreKind) async throws {
        for seed in 1...4 as ClosedRange<UInt64> {
            let store = try kind.make()
            var random = LabelCountRandom(state: seed)
            let counts = try await Received(awaitingFirst: store.observeLabelCounts())
            #expect(counts.values.last == [:])
            for step in 0..<25 {
                let changes = (0..<Int.random(in: 1...12, using: &random)).map { _ in RandomChange(using: &random) }
                try await store.write { tx in for change in changes { try change.apply(to: tx) } }
                let lists = try await Self.listLengths(store)
                #expect(
                    await counts.latest { $0 == lists },
                    "Seed \(seed), step \(step): \(counts.values.last ?? [:]), not \(lists)")
            }
        }
    }

    @Test(
        "Two accounts whose labels and tasks have the same IDs count their own",
        .timeLimit(.minutes(1)), arguments: StoreKind.allCases)
    func accounts(kind: StoreKind) async throws {
        let (first, second) = (try kind.make(), try kind.make())
        for (store, tasks) in [(first, 3), (second, 1)] {
            try await store.write { tx in
                try tx.upsertLabel(TaskLabel(id: "a", name: "Errands"))
                for index in 0..<tasks { try tx.upsertTask(Self.task(TaskID("t\(index)"), ["a"])) }
            }
        }
        let one = try await Received(awaitingFirst: first.observeLabelCounts())
        let two = try await Received(awaitingFirst: second.observeLabelCounts())
        #expect(await one.latest { $0 == ["a": 3] })
        #expect(await two.latest { $0 == ["a": 1] })
        try await second.write { try $0.removeTask("t0") }
        #expect(await two.latest { $0 == ["a": 0] })
        #expect(one.values.allSatisfy { $0 == ["a": 3] })
    }

    // MARK: Damaged and unusual values

    /// A column and the values a damaged file, an older version or another client may have left in it.
    private static let unusual: [(column: String, values: [String])] = [
        (
            "label_ids",
            [
                #"["a"]"#, #"["a","b"]"#, #"[ "a" , "b" ]"#, #"["a","a"]"#, #"["\u0061"]"#, #"["a","\"b"]"#,
                #"["a,b","a"]"#,
                #"["a",1]"#, #"["a",null]"#, #"["a",["b"]]"#, #"["a",{"b":"c"}]"#, #"["a",true,"b"]"#, #"{"x":"a"}"#,
                #""a""#, #"["a","ü😀"]"#, #"["a",""]"#, "[]", "[1]", "null",
            ]
        ),
        (
            "due_date",
            [
                "2026-03-10", "2024-02-29", "2026-02-29", "2026-13-01", "2026-3-1", "2026-03-10T09:00", " 2026-03-10",
                "",
                "now", "2461000", "0001-01-01", "0000-01-01", "1582-10-10", "1583-01-01", "9999-12-31", "10000-01-01",
                "[{}]",
            ]
        ),
        (
            "due_time",
            ["09:05", "9:05", "00:00", "23:59", "24:00", "24:59", "12:60", "12:30:10", "noon", "now", "", "[{}]"]
        ),
        ("deadline", ["2026-03-10", "2026-02-30", "1500-02-29", "", "someday"]),
        ("start", ["someday", "2026-03-10", "Someday", "2026-02-30", "", "now"]),
        ("day_part", ["morning", "afternoon", "evening", "Morning", ""]),
        ("location", ["[1", "{}", ""]),
        ("sector", ["unknown", ""]),
    ]

    @Test(
        "A task the lists leave out as damaged is not counted, whatever is damaged in it",
        arguments: unusual.map(\.column))
    func damaged(column: String) async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, retryDelay: { _ in .milliseconds(5) })
        try await store.write { tx in
            for id in ["a", "b", "ü😀"] as [LabelID] { try tx.upsertLabel(TaskLabel(id: id, name: "Synthetic")) }
            var task = Self.task("odd", ["a", "b"])
            task.due = .allDay(Self.today)
            for task in [task, Self.task("fine", ["a"]), Self.task("done", ["a"], completed: true)] {
                try tx.upsertTask(task)
            }
        }
        let values = try #require(Self.unusual.first { $0.column == column }).values
        for value in values {
            try await queue.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
                try db.execute(sql: "UPDATE tasks SET \(column) = ? WHERE id = 'odd'", arguments: [value])
            }
            // As the observed queries read them: a damaged task is left out and reported.
            let (counts, lists, reported, listed) = try await queue.read { db in
                let (byCounts, byLists) = (UnreadableTasks(), UnreadableTasks())
                let counts = try SQLiteQueries.labelCounts(db, unreadable: byCounts)
                var lists: [LabelID: Int] = [:]
                for label in try SQLiteQueries.visibleLabels(db) {
                    lists[label.id] = try SQLiteQueries.labelTasks(
                        db, labelID: label.id, includeDetails: false, unreadable: byLists
                    ).count
                }
                return (counts, lists, byCounts.ids, byLists.ids)
            }
            #expect(counts == lists, "\(column) = \(value)")
            #expect(reported == listed, "\(column) = \(value)")
        }
    }

    @Test("A damaged task leaves the count and is reported once, and is back when it is repaired")
    func repaired() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, retryDelay: { _ in .milliseconds(5) })
        try await store.write { tx in
            try tx.upsertLabel(TaskLabel(id: "a", name: "Errands"))
            for id in ["good", "bad"] as [TaskID] { try tx.upsertTask(Self.task(id, ["a"])) }
        }
        let counts = Received(store.observeLabelCounts())
        let list = Received(store.observeLabelRows("a"))
        #expect(await counts.latest { $0 == ["a": 2] })
        #expect(await list.latest { $0.count == 2 })

        try await queue.write { try $0.execute(sql: "UPDATE tasks SET deadline = '[{}]' WHERE id = 'bad'") }
        #expect(await counts.latest { $0 == ["a": 1] })
        #expect(await list.latest { $0.map(\.id) == ["good"] })
        #expect(
            await value(from: store.observeDataHealth()) { $0 != .healthy } == LocalDataHealth(unreadableTaskCount: 1))

        try await store.write { try $0.upsertTask(Self.task("bad", ["a"])) }
        #expect(await counts.latest { $0 == ["a": 2] })
        #expect(await list.latest { $0.count == 2 })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
    }

    // MARK: One query

    @Test("However many labels there are, their counts take the same two statements", arguments: [1, 60])
    func statements(labels: Int) async throws {
        let (queue, store) = try await Self.labelled(labels: labels, open: 90, completed: 30)
        let sql = try await queue.write { db in
            try Self.traced(db) { _ = try SQLiteQueries.labelCounts(db, unreadable: UnreadableTasks()) }
        }
        #expect(sql.count == 2, "The labels, then their tasks: \(sql)")
        withExtendedLifetime(store) {}
    }

    @Test("A task with a damaged value costs one more read for each of its labels, not for the others")
    func statementsWithDamage() async throws {
        let (queue, store) = try await Self.labelled(labels: 60, open: 90, completed: 30)
        let sql = try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET start = 'x' WHERE id = 'open-7'")
            return try Self.traced(db) { _ = try SQLiteQueries.labelCounts(db, unreadable: UnreadableTasks()) }
        }
        #expect(sql.count == 3, "\(sql)")
        withExtendedLifetime(store) {}
    }

    /// Every commit that touches a task runs this query, and the completed history only grows
    /// (docs/architecture.md, "Queries").
    @Test("The counts start with the open tasks and never read the completed history")
    func plan() async throws {
        let (queue, store) = try await Self.labelled(labels: 5, open: 20, completed: 200)
        let plan = try await queue.write { db in
            let sql = try Self.traced(db) { _ = try SQLiteQueries.labelCounts(db, unreadable: UnreadableTasks()) }
            return try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + (sql.last ?? "")).map { $0["detail"] as String }
        }
        let steps = plan.filter { $0.hasPrefix("SCAN") || $0.hasPrefix("SEARCH") }
        let first = try #require(steps.first)
        #expect(first.contains(" t ") && first.contains("INDEX tasks_open"), "\(plan)")
        #expect(steps.dropFirst().contains { $0.contains(" m ") && $0.contains("(task_id=?)") }, "\(plan)")
        #expect(steps.count(where: { $0.contains(" t ") }) == 1, "\(plan)")
        withExtendedLifetime(store) {}
    }

    // MARK: Support

    private static func task(
        _ id: TaskID, _ labels: [LabelID], project: ProjectID? = nil, completed: Bool = false, deleted: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic \(id.rawValue)", labelIDs: labels, completedAt: completed ? now : nil,
            deletedAt: deleted ? now : nil, projectID: project, createdAt: now)
    }

    /// The length of every visible label's list.
    private static func listLengths(_ store: any LocalStore) async throws -> [LabelID: Int] {
        var lengths: [LabelID: Int] = [:]
        for label in try await store.labelsSnapshot() {
            lengths[label.id] = try await store.labelTasksSnapshot(label.id).count
        }
        return lengths
    }

    private static func labelled(
        labels: Int, open: Int, completed: Int
    ) async throws -> (DatabaseQueue, SQLiteLocalStore) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in
            for index in 0..<labels { try tx.upsertLabel(TaskLabel(id: LabelID("l\(index)"), name: "Synthetic")) }
            for index in 0..<open { try tx.upsertTask(task(TaskID("open-\(index)"), [LabelID("l\(index % labels)")])) }
            for index in 0..<completed {
                try tx.upsertTask(task(TaskID("done-\(index)"), [LabelID("l\(index % labels)")], completed: true))
            }
        }
        return (queue, store)
    }

    /// The statements that `body` runs on `db`.
    private static func traced(_ db: Database, _ body: () throws -> Void) throws -> [String] {
        let statements = Mutex<[String]>([])
        db.trace { event in
            if case let .statement(statement) = event { statements.withLock { $0.append(statement.expandedSQL) } }
        }
        defer { db.trace(options: []) }
        try body()
        return statements.withLock { $0 }
    }
}

/// One change of a small account, so that tasks, projects and labels meet often.
private struct RandomChange: Sendable {
    private enum Kind: Sendable {
        case task(TaskItem)
        case removal(TaskID)
        case project(Project, deleted: Bool)
        case label(TaskLabel)
    }

    private let kind: Kind

    init(using random: inout some RandomNumberGenerator) {
        let now = Fixtures.referenceDate
        let today = CalendarDay(now, in: Fixtures.referenceCalendar)
        func oneIn(_ count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
        let taskID = TaskID("t\(Int.random(in: 0..<40, using: &random))")
        switch Int.random(in: 0..<10, using: &random) {
        case 0:
            let id = ProjectID("p\(Int.random(in: 0..<4, using: &random))")
            kind = .project(Project(id: id, name: "Synthetic", isArchived: oneIn(3)), deleted: oneIn(4))
        case 1:
            let id = LabelID("l\(Int.random(in: 0..<6, using: &random))")
            kind = .label(TaskLabel(id: id, name: "Synthetic", deletedAt: oneIn(4) ? now : nil))
        case 2:
            kind = .removal(taskID)
        default:
            // Two of the eight labels and one of the five projects are never known.
            let labels = (0..<Int.random(in: 0...4, using: &random)).map { _ in
                LabelID("l\(Int.random(in: 0..<8, using: &random))")
            }
            kind = .task(
                TaskItem(
                    id: taskID, title: "Synthetic",
                    due: oneIn(2) ? .allDay(today.adding(days: Int.random(in: -3...3, using: &random))) : nil,
                    start: oneIn(4) ? .someday : nil, labelIDs: labels, completedAt: oneIn(4) ? now : nil,
                    deletedAt: oneIn(6) ? now : nil,
                    projectID: oneIn(2) ? ProjectID("p\(Int.random(in: 0..<5, using: &random))") : nil,
                    parentID: oneIn(4) ? "t0" : nil, createdAt: now))
        }
    }

    func apply(to tx: any LocalStoreTransaction) throws {
        switch kind {
        case let .task(task): try tx.upsertTask(task)
        case let .removal(id): try tx.removeTask(id)
        case let .project(project, deleted):
            try tx.upsertProject(project)
            try tx.setProjectDeletedAt(project.id, deleted ? Fixtures.referenceDate : nil)
        case let .label(label): try tx.upsertLabel(label)
        }
    }
}

/// SplitMix64: the same changes in every run.
private struct LabelCountRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
