import Foundation
import Testing
@testable import OpenTodoModel

/// Issue #68: a task's estimate in the model: its command and its exact inverse, the values
/// refused, and data stored before the field existed.
@Suite("Estimates: commands and stored data")
struct EstimateCommandTests {
    private static let now = Date(timeIntervalSince1970: 1_773_223_200)
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    private static func task(_ minutes: Int?, facts: TaskServerFacts = .none) -> TaskItem {
        TaskItem(
            id: "t", title: "Plan", due: .floating(day, hour: 9), deadline: day.adding(days: 2),
            estimateMinutes: minutes, createdAt: now, serverFacts: facts)
    }

    private static func changes(_ command: Command?) -> TaskChanges? {
        guard case let .update(_, _, changes)? = command else { return nil }
        return changes
    }

    @Test("Setting and clearing an estimate writes it alone; the same value writes nothing")
    func setEstimate() throws {
        let set = try #require(Command.setEstimate(Self.task(nil), to: 45))
        #expect(Self.changes(set) == TaskChanges(estimateMinutes: FieldChange(old: nil, new: 45)))
        #expect(try set.apply(to: Self.task(nil), at: Self.now) == Self.task(45))

        let clear = try #require(Command.setEstimate(Self.task(45), to: nil))
        #expect(Self.changes(clear) == TaskChanges(estimateMinutes: FieldChange(old: 45, new: nil)))
        #expect(try clear.apply(to: Self.task(45), at: Self.now) == Self.task(nil))

        #expect(Command.setEstimate(Self.task(45), to: 45) == nil)
        #expect(Command.setEstimate(Self.task(nil), to: nil) == nil)
    }

    @Test("A new time and a new estimate are one command with an exact inverse")
    func dueAndEstimate() throws {
        let old = Self.task(45)
        var new = old
        new.due = .floating(Self.day, hour: 14, minute: 15)
        new.estimateMinutes = 90
        let command = try #require(Command.update(old, to: new))
        let changes = try #require(Self.changes(command))
        #expect(changes.due?.new == new.due && changes.estimateMinutes?.new == 90 && changes.deadline == nil)
        #expect(try command.apply(to: old, at: Self.now) == new)
        #expect(try command.inverse.apply(to: new, at: Self.now) == old)
    }

    @Test("Changing another field keeps the estimate")
    func otherFields() throws {
        let old = Self.task(45)
        var renamed = old
        renamed.title = "Plan the week"
        let command = try #require(Command.update(old, to: renamed))
        #expect(Self.changes(command)?.estimateMinutes == nil)
        // The stored task got another estimate meanwhile.
        #expect(try command.apply(to: Self.task(90), at: Self.now).estimateMinutes == 90)
    }

    @Test("An estimate the server would refuse is refused before anything is written", arguments: [-5, 0, 10_081])
    func outOfRange(minutes: Int) throws {
        let command = try #require(Command.setEstimate(Self.task(45), to: minutes))
        #expect(Self.task(45).unsupportedWrite(for: command) == .invalidEstimate)
        #expect(throws: CommandError.unsupported("t", .invalidEstimate)) {
            try command.apply(to: Self.task(45), at: Self.now)
        }
        #expect(Self.task(minutes).unsupportedNewTask == .invalidEstimate)
        #expect(TaskItem.validEstimate(minutes) == nil)
    }

    @Test("The shortest and the longest estimate, and none, are written", arguments: [nil, 1, 10_080] as [Int?])
    func inRange(minutes: Int?) throws {
        let command = try #require(Command.setEstimate(Self.task(45), to: minutes))
        #expect(Self.task(45).unsupportedWrite(for: command) == nil)
        #expect(Self.task(minutes).unsupportedNewTask == nil)
        #expect(TaskItem.validEstimate(minutes) == minutes)
    }

    @Test("A repeating series takes an estimate; the model alone does not refuse it")
    func series() throws {
        let series = Self.task(nil, facts: TaskServerFacts(recurrence: "every day"))
        let command = try #require(Command.setEstimate(series, to: 45))
        #expect(series.unsupportedWrite(for: command) == nil)
    }

    @Test("Tasks and commands survive a Codable round trip; data from before the field decodes")
    func codable() throws {
        let task = Self.task(45)
        let data = try JSONEncoder().encode(task)
        #expect(try JSONDecoder().decode(TaskItem.self, from: data) == task)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["estimateMinutes"] = nil
        let older = try JSONDecoder().decode(TaskItem.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(older == Self.task(nil))

        let command = try #require(Command.setEstimate(task, to: nil))
        let stored = try JSONEncoder().encode(command)
        #expect(try JSONDecoder().decode(Command.self, from: stored) == command)
        // The changes of a command stored by an earlier version have no such key.
        let changes = try JSONDecoder().decode(TaskChanges.self, from: Data("{}".utf8))
        #expect(changes.isEmpty && changes.estimateMinutes == nil)
    }
}
