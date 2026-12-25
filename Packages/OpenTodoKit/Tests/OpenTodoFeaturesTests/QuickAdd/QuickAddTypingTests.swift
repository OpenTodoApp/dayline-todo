import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: what in Quick Add's line counts as typing the name of a project again. The first line is from
/// before a server restore that gave the project another owner, everything after it from after the restore.
/// ``LiveRestoreTypedProjectTests`` has the same with the restore itself.
@Suite("Quick Add: when a #project was typed")
struct QuickAddTypingTests {
    struct Line: Sendable, CustomTestStringConvertible {
        var before: String
        /// Whether the line was read before the restore, as something else than the project.
        var isRead = false
        /// The line after each change.
        var changes: [String]
        /// The words that name the project then.
        var name = "#Reno"
        var testDescription: String { ([before + (isRead ? " (read)" : "")] + changes).joined(separator: " → ") }

        /// Whether the name counts as typed after the restore.
        func isTypedAfterwards() throws -> Bool {
            var typing = QuickAddTyping(stored: before)
            if isRead { typing.wasRead() }
            for line in changes { typing.change(to: line, at: RestoreMark()) }
            let line = try #require(changes.last)
            let range = try #require(line.range(of: name))
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            // `nil` is the time before.
            return typing.mark(of: start..<start + name.count, isNew: true) { $0 == nil } != nil
        }
    }

    @Test(
        "Typing elsewhere, or only in a part of the name, leaves it as it was",
        arguments: [
            Line(before: "Call #Reno", changes: ["Call #Reno t", "Call #Reno to"]),
            Line(before: "#Reno", changes: ["C#Reno", "Ca#Reno", "Ca #Reno"]),
            Line(before: "Call #Reno today", changes: ["Call #Reno"]),
            Line(before: "Call #Reno", changes: ["Call #Reno #", "Call #Reno #1"]),
            Line(before: "Call #Reno", changes: ["Call #Ren", "Call #Reno"]),
            Line(before: "Call #reno", changes: ["Call #Reno"]),
            Line(before: "Call #Re", changes: ["Call #Ren", "Call #Reno"]),
            Line(before: "Call #Paper", changes: ["Call #Paper ", "Call #Paper work"], name: "#Paper work"),
            Line(before: "Call #Paper Work", changes: ["Call Ann #Paper Work"], name: "#Paper Work"),
            // The whole line in one change.
            Line(before: "Call #Reno", changes: ["Please call #Reno, today"]),
            Line(before: "Call #Reno", changes: ["Please call #Reno…"]),
            Line(before: "Call #Re-no", changes: ["Please call #Re-no today"], name: "#Re-no"),
            Line(before: "#Reno call Ann", changes: ["Call Ann #Reno"]),
            // It named nothing when it was read, and only the projects changed since.
            Line(before: "Call #Reno", isRead: true, changes: ["Call #Reno today"]),
        ])
    func stays(line: Line) throws {
        #expect(try line.isTypedAfterwards() == false)
    }

    @Test(
        "A name typed again, or finished after it was read as something else, is a new one",
        arguments: [
            Line(before: "Call #Reno", changes: ["Call #", "Call #R", "Call #Reno"]),
            Line(before: "Call #Reno", changes: ["Call", "Call #", "Call #Reno"]),
            Line(before: "Call #Garden", changes: ["Call #Reno"]),
            Line(before: "Call Ann #12", changes: ["Call Ann #12 #Reno"]),
            Line(before: "Order work", changes: ["Order #work", "Order #Paper work"], name: "#Paper work"),
            Line(before: "Call #Re", isRead: true, changes: ["Call #Ren", "Call #Reno"]),
            Line(before: "Call #Rent", isRead: true, changes: ["Call #Ren", "Call #Reno"]),
            Line(before: "Call #Paper", isRead: true, changes: ["Call #Paper W"], name: "#Paper W"),
        ])
    func typedAgain(line: Line) throws {
        #expect(try line.isTypedAfterwards())
    }

    @Test("A suggestion is as old as the list it was taken from")
    func picked() {
        var typing = QuickAddTyping(stored: "Call #Re")
        typing.change(to: "Call #Reno ", at: RestoreMark())
        #expect(typing.mark(of: 5..<10, isNew: true) { $0 == nil } == nil)
        typing.pick(5..<10, shownAt: RestoreMark())
        #expect(typing.mark(of: 5..<10, isNew: true) { $0 == nil } != nil)
    }
}
