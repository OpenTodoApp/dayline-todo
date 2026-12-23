import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

// Issue #68: the wire form of `estimate_minutes` (docs/server-contract.md, "Task fields": an
// integer from 1 to 10,080 or null).

private func encode<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func decode(_ fields: String) throws -> TaskItem {
    try JSONDecoder().decode(WireTask.self, from: Data(#"{"id":"x",\#(fields)}"#.utf8)).model()
}

@Suite("Wire mapping: estimate")
struct EstimateWireTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    private static func task(_ minutes: Int?) -> TaskItem {
        TaskItem(
            id: "t", title: "Plan", due: .floating(day, hour: 9), deadline: day.adding(days: 2),
            estimateMinutes: minutes, createdAt: Date(timeIntervalSince1970: 1_765_000_000))
    }

    @Test("An estimate round-trips next to the due date and the deadline", arguments: [nil, 1, 45, 10_080] as [Int?])
    func roundTrip(minutes: Int?) throws {
        let task = Self.task(minutes)
        let data = try JSONEncoder().encode(WireTask(task))
        #expect(try JSONDecoder().decode(WireTask.self, from: data).model() == task)
    }

    @Test("Wire name and value: estimate_minutes as a number or explicit null")
    func wireName() throws {
        #expect(try encode(WireTask(Self.task(45)))["estimate_minutes"] as? Int == 45)
        #expect(try encode(WireTask(Self.task(nil)))["estimate_minutes"] is NSNull)
    }

    @Test("Decoding: missing and null read as none; set values are read")
    func decoding() throws {
        #expect(try decode(#""title":"Old server""#).estimateMinutes == nil)
        #expect(try decode(#""estimate_minutes":null"#).estimateMinutes == nil)
        #expect(try decode(#""estimate_minutes":1"#).estimateMinutes == 1)
        #expect(try decode(#""estimate_minutes":10080"#).estimateMinutes == 10_080)
    }

    @Test(
        "Lenient decoding: a value out of range or of another type reads as none, the task is kept",
        arguments: ["0", "-5", "10081", "30.5", #""30""#, "true", "[30]", #"{"minutes":30}"#, "1e30"])
    func lenient(value: String) throws {
        let task = try decode(#""title":"Kept","due":{"date":"2026-03-11"},"estimate_minutes":\#(value)"#)
        #expect(task.estimateMinutes == nil)
        #expect(task.title == "Kept" && task.due == .allDay(Self.day))
    }

    @Test("A create body sends the estimate only when set")
    func newTask() throws {
        #expect(try encode(NewTask(Self.task(nil)))["estimate_minutes"] == nil)
        #expect(try encode(NewTask(Self.task(45)))["estimate_minutes"] as? Int == 45)
    }

    @Test("A patch sends the estimate only when it changed: a number, or null to clear it")
    func patch() throws {
        func patch(_ old: TaskItem, _ new: TaskItem) throws -> [String: Any] {
            try encode(TaskPatch(TaskChanges(from: old, to: new)))
        }
        let set = try patch(Self.task(nil), Self.task(45))
        #expect(Set(set.keys) == ["estimate_minutes"] && set["estimate_minutes"] as? Int == 45)
        let cleared = try patch(Self.task(45), Self.task(nil))
        #expect(Set(cleared.keys) == ["estimate_minutes"] && cleared["estimate_minutes"] is NSNull)
        var renamed = Self.task(45)
        renamed.title = "Plan the week"
        #expect(try Set(patch(Self.task(45), renamed).keys) == ["title"], "Another field leaves the estimate out")
    }
}
