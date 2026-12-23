import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

// Issue #68: `estimate_minutes` travels as a plain last-writer-wins task field
// (docs/server-contract.md, "Task fields": an integer from 1 to 10,080 or null).
@Suite("SyncEngine: estimate")
struct EstimateSyncTests {
    @Test("A pulled estimate is read into the row, and cleared when cleared elsewhere")
    func pulled() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Prepare slides"), ts: 1)
        server.write("task", "t", "estimate_minutes", .number(45), ts: 1)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        #expect(try await device.store.task("t")?.estimateMinutes == 45)

        server.write("task", "t", "estimate_minutes", .number(10_080), ts: 2)
        await engine.sync()
        #expect(try await device.store.task("t")?.estimateMinutes == 10_080)

        server.write("task", "t", "estimate_minutes", .null, ts: 3)
        await engine.sync()
        #expect(try await device.store.task("t")?.estimateMinutes == nil)
        #expect(server.requests.allSatisfy { $0.ops.isEmpty }, "Reading never writes")
    }

    @Test("A number out of range reads as no estimate; the server keeps its value", arguments: [-5.0, 0, 10_081])
    func outOfRange(minutes: Double) async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Fine title"), ts: 3)
        server.write("task", "t", "estimate_minutes", .number(minutes), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed && report.diagnostics.isEmpty)
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Fine title" && task.estimateMinutes == nil)
        #expect(server.values("task", "t")["estimate_minutes"] == .number(minutes))
    }

    @Test(
        "A value that is not a whole number is reported; the row keeps its other fields",
        arguments: [JSONValue.string("45"), .bool(true), .number(30.5), .array([.number(45)])])
    func malformed(value: JSONValue) async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Fine title"), ts: 3)
        server.write("task", "t", "estimate_minutes", value, ts: 3)
        let device = Device("opentodo-apple:device-a")
        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(report.diagnostics == [.skippedValue(entity: .task("t"), field: "estimate_minutes")])
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Fine title" && task.estimateMinutes == nil)
    }

    @Test("Wire values of the field")
    func fieldValues() throws {
        var task = TaskItem(id: "t", title: "t", createdAt: Date(timeIntervalSince1970: 0))
        #expect(TaskField.estimateMinutes.rawValue == "estimate_minutes")
        #expect(String(decoding: TaskField.estimateMinutes.value(of: task), as: UTF8.self) == "null")
        #expect(!TaskField.estimateMinutes.isWritten(creating: task))
        task.estimateMinutes = 45
        #expect(String(decoding: TaskField.estimateMinutes.value(of: task), as: UTF8.self) == "45")
        #expect(TaskField.estimateMinutes.isWritten(creating: task))

        try TaskField.estimateMinutes.apply(Data("90".utf8), to: &task)
        #expect(task.estimateMinutes == 90)
        #expect(throws: LocalStoreError.corruptValue("task.estimate_minutes")) {
            try TaskField.estimateMinutes.apply(Data(#""90""#.utf8), to: &task)
        }
        #expect(task.estimateMinutes == 90, "A value that can't be read changes nothing")
        try TaskField.estimateMinutes.apply(Data("null".utf8), to: &task)
        #expect(task.estimateMinutes == nil)
    }

    @Test("A local estimate is sent as a number; another device's change to another field keeps it")
    func pushed() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Prepare slides")
        try await device.edit("t", .estimateMinutes, JSONCoding.encode(45))
        let engine = device.engine(server)
        await engine.sync()
        #expect(server.values("task", "t")["estimate_minutes"] == .number(45))

        server.write("task", "t", "title", .string("Prepare all slides"), ts: 1_773_223_300_000)
        await engine.sync()
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Prepare all slides" && task.estimateMinutes == 45)
        #expect(server.values("task", "t")["estimate_minutes"] == .number(45))
    }

    @Test("Two devices that set the time and the estimate of one task offline both keep their change")
    func concurrentFields() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Prepare slides"), ts: 1)
        server.write("task", "t", "deadline", .string("2026-03-13"), ts: 1)
        let first = Device("opentodo-apple:device-a")
        let second = Device("opentodo-apple:device-b")
        await first.engine(server).sync()
        await second.engine(server).sync()

        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 11), hour: 14)
        try await first.edit("t", .due, JSONCoding.encode(due))
        try await second.edit("t", .estimateMinutes, JSONCoding.encode(90))
        await first.engine(server).sync()
        await second.engine(server).sync()
        await first.engine(server).sync()

        for device in [first, second] {
            let task = try #require(try await device.store.task("t"))
            #expect(task.due == due && task.estimateMinutes == 90)
            #expect(task.deadline == CalendarDay(year: 2026, month: 3, day: 13))
        }
    }

    @Test("A create without an estimate sends no operation for it")
    func createWithoutEstimate() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Plain")
        await device.engine(server).sync()
        let sent = Set(server.requests.flatMap(\.ops).map(\.field))
        #expect(sent.contains("title") && !sent.contains("estimate_minutes"))
    }
}
