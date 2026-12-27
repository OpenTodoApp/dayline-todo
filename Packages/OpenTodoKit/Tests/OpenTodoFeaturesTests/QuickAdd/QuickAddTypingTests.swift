import Foundation
import OpenTodoModel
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
            return typing.typedAt(start..<start + name.count) != nil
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
        #expect(typing.typedAt(5..<10) == nil)
        typing.pick(5..<10, among: [Project(id: "reno", name: "Reno")], shownAt: RestoreMark())
        #expect(typing.typedAt(5..<10) != nil)
    }

    /// A name counts as chosen with the projects that were there for each of its letters.
    @Test("A name remembers every list it was typed with, and the window's list when it was picked")
    func moments() {
        func listed(_ names: String...) -> ListedProjects {
            ListedProjects(projects: names.map { Project(id: ProjectID($0), name: $0) }, mark: RestoreMark())
        }
        func windows(_ typing: QuickAddTyping, _ range: Range<Int>) -> [[String]?] {
            typing.moments(of: range).map { $0.window?.projects.map(\.name) }
        }
        var typing = QuickAddTyping(stored: "#Plans", among: listed("Plans", "Hobby"))
        typing.change(to: "#Plans #Hobb", at: RestoreMark(), among: listed("Plans", "Hobby"))
        typing.change(to: "#Plans #Hobby", at: RestoreMark(), among: listed("Hobby"))
        #expect(windows(typing, 7..<13) == [["Plans", "Hobby"], ["Hobby"]])
        #expect(typing.moments(of: 0..<13).map(\.number) == [0, 1, 2])

        typing.pick(7..<13, among: [Project(id: "Hobby", name: "Hobby")], shownAt: RestoreMark())
        #expect(windows(typing, 7..<13) == [["Hobby"]])
        #expect(typing.moments(of: 7..<13).map { $0.listed?.projects.count } == [1])
    }

    /// What was known of a restore of the server's data `generation`.
    private static func mark(_ generation: String) throws -> RestoreMark {
        try JSONDecoder().decode(
            RestoreMark.self, from: Data(#"{"value":{"generation":"\#(generation)","guarded":[],"withheld":{}}}"#.utf8))
    }

    @Test("A line is stored with the time of its #words, or an earlier one than now if they are of several")
    func storedTime() throws {
        let (first, second, third) = (try Self.mark("1"), try Self.mark("2"), try Self.mark("3"))
        func listed(_ mark: RestoreMark, _ name: String = "Reno") -> ListedProjects {
            ListedProjects(projects: [Project(id: "reno", name: name)], mark: mark)
        }
        var typing = QuickAddTyping(stored: "Call", among: listed(second), typedAt: first)
        #expect(typing.oldestMark == nil, "Nothing in it can name a project")
        typing.change(to: "Call #R", at: RestoreMark(), among: listed(second))
        #expect(typing.oldestMark == second)
        typing.change(to: "Call #R", at: RestoreMark(), among: listed(third))
        typing.change(to: "Call #R #1", at: RestoreMark(), among: listed(third))
        typing.change(to: "Call #0 #R #1", at: RestoreMark(), among: listed(third, "Flat"))
        #expect(typing.oldestMark == second)
        typing.change(to: "Call #0", at: RestoreMark(), among: listed(third, "Flat"))
        #expect(typing.oldestMark == third)

        // Stored once more, typed on but not read.
        typing = QuickAddTyping(stored: "Call #Reno", among: listed(second), typedAt: first)
        typing.change(to: "Call #Reno to", at: RestoreMark(), among: listed(second))
        #expect(typing.oldestMark == first)
        // Before the window has a list.
        typing = QuickAddTyping()
        typing.change(to: "#Reno", at: first)
        #expect(typing.oldestMark == nil)
    }

    /// A list of names pasted over another one. It took minutes while every `#word` was looked for in the whole
    /// line, and takes a fraction of a second.
    @Test("A long line full of # is replaced at once")
    func longLine() {
        var typing = QuickAddTyping()
        let names = (0..<10_000).map { "#a\($0)" }
        typing.change(to: names.joined(separator: " "), at: RestoreMark())
        let time = ContinuousClock().measure {
            typing.change(to: "x " + names.reversed().joined(separator: " "), at: RestoreMark())
        }
        #expect(time < .seconds(20))
    }

    @Test("A line keeps a list of projects only while something typed with it is left")
    func lists() throws {
        var typing = QuickAddTyping()
        func listed(_ name: String) -> ListedProjects {
            ListedProjects(projects: [Project(id: "reno", name: name)], mark: RestoreMark())
        }
        typing.change(to: "#Reno", at: RestoreMark(), among: listed("Reno"))
        weak let first = typing.moment(of: 0..<5, isNew: { _ in false }, isReplaced: { _ in false })
        typing.change(to: "#Reno a", at: RestoreMark(), among: listed("Reno"))
        #expect(typing.moment(of: 6..<7, isNew: { _ in false }, isReplaced: { _ in false }) === first)
        typing.change(to: "#Reno b", at: RestoreMark(), among: listed("Flat"))
        #expect(first != nil)
        typing.change(to: "", at: RestoreMark(), among: listed("Flat"))
        #expect(first == nil)
    }
}

extension QuickAddTyping {
    /// When the project that the words at `range` name was typed, for a draft that had another one; `nil` is the
    /// time before the restore.
    fileprivate func typedAt(_ range: Range<Int>) -> RestoreMark? {
        moment(of: range, isNew: { _ in true }, isReplaced: { $0.mark == nil })?.mark
    }
}
