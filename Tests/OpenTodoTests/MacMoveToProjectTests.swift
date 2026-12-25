#if os(macOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

extension MacMoveChoices.Choice {
    /// A project that was listed before every server restore.
    fileprivate static func project(_ id: String) -> Self { .project(ShownProject(ProjectID(rawValue: id))) }
}

/// The rows of Move to Project… (⇧⌘M) and which one Return moves to (issue #47). Invented
/// data only.
@Suite("Mac Move to Project")
struct MacMoveToProjectTests {
    private typealias Choice = MacMoveChoices.Choice

    private static let english = Locale(identifier: "en")
    private static let projects = [
        row("garden", "Garden"), row("herbs", "Garden Herbs", depth: 1), row("kitchen", "Kitchen"),
    ]

    private static func row(
        _ id: String, _ name: String, depth: Int = 0, listedAt: RestoreMark = RestoreMark()
    ) -> ProjectRow {
        ProjectRow(project: Project(id: ProjectID(rawValue: id), name: name), depth: depth, listedAt: listedAt)
    }

    /// After a server restore.
    static func laterMark() throws -> RestoreMark {
        let json = #"{"value": {"generation": "later", "guarded": [], "withheld": {}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    private static func choices(_ query: String = "", in projects: [ProjectRow] = projects) -> MacMoveChoices {
        MacMoveChoices(projects: projects, query: query, locale: english)
    }

    /// "No Project" in the test host's language.
    private static var noProject: String { choices().rows[0].title }

    /// ⇧⌘M and Return alone must not take the tasks out of their project.
    @Test("Nothing is picked until something is typed, so Return right after opening moves nothing")
    func nothingPickedOnOpening() {
        let choices = Self.choices()
        #expect(choices.rows.map(\.id) == [.noProject, .project("garden"), .project("herbs"), .project("kitchen")])
        #expect(choices.typedMatch == nil)
        #expect(!choices.offers(choices.typedMatch?.id))
        #expect(!choices.offers(nil))
    }

    @Test("Typing picks the first project that matches; clearing the filter picks nothing again")
    func filterAndClear() {
        let typed = Self.choices(" gARd ")
        #expect(typed.isFiltered)
        #expect(typed.rows.map(\.id) == [.project("garden"), .project("herbs")])
        #expect(typed.typedMatch?.id == .project("garden"))
        for cleared in ["", " \n "] {
            #expect(Self.choices(cleared) == Self.choices())
            #expect(Self.choices(cleared).typedMatch == nil)
        }
    }

    @Test("A filter without a match offers nothing, also to the arrow keys")
    func noMatch() {
        let choices = Self.choices("attic")
        #expect(choices.rows.isEmpty)
        #expect(choices.typedMatch == nil)
        #expect(choices.row(after: nil, by: 1) == nil)
        #expect(choices.row(after: .project("garden"), by: -1) == nil)
        #expect(!choices.offers(.project("garden")))
        #expect(!choices.offers(.noProject))
    }

    @Test("Without projects only No Project is offered, and it is not picked by itself")
    func noProjects() {
        let choices = Self.choices(in: [])
        #expect(choices.rows.map(\.id) == [.noProject])
        #expect(choices.typedMatch == nil)
        #expect(choices.row(after: nil, by: 1)?.id == .noProject)
    }

    @Test("No Project is found by its name, after the projects, and never picked by typing")
    func explicitNoProject() {
        let alike = Self.row("alike", "\(Self.noProject) Yet")
        let both = Self.choices(Self.noProject, in: Self.projects + [alike])
        #expect(both.rows.map(\.id) == [.project("alike"), .noProject])
        #expect(both.typedMatch?.id == .project("alike"))

        let alone = Self.choices(Self.noProject)
        #expect(alone.rows.map(\.id) == [.noProject])
        #expect(alone.typedMatch == nil)
        // One arrow key, or a click, picks it.
        #expect(alone.row(after: nil, by: 1)?.id == .noProject)
        #expect(alone.offers(.noProject))
        #expect(Self.choices().offers(.noProject))
    }

    @Test("↓ goes to the first row and ↑ to the last; then they step and stop at the ends")
    func arrows() {
        let choices = Self.choices()
        func next(_ picked: Choice?, _ offset: Int) -> Choice? { choices.row(after: picked, by: offset)?.id }
        #expect(next(nil, 1) == .noProject)
        #expect(next(nil, -1) == .project("kitchen"))
        #expect(next(.noProject, 1) == .project("garden"))
        #expect(next(.project("garden"), -1) == .noProject)
        #expect(next(.noProject, -1) == .noProject)
        #expect(next(.project("kitchen"), 1) == .project("kitchen"))
        // A picked row that is gone counts as none.
        #expect(next(.project("gone"), 1) == .noProject)
    }

    /// A sync archives the picked project, or makes it read-only, while the sheet is open.
    @Test("A project that is no longer offered can't be moved to")
    func staleDestination() {
        let left = Self.projects.filter { $0.id != "garden" }
        #expect(Self.choices("garden").offers(.project("garden")))
        #expect(!Self.choices("garden", in: left).offers(.project("garden")))
        #expect(!Self.choices(in: left).offers(.project("garden")))
        #expect(Self.choices(in: left).offers(.project("kitchen")))
        // Renamed, it no longer matches what was typed; without a filter it is still there.
        let renamed = left + [Self.row("garden", "Balcony")]
        #expect(!Self.choices("garden", in: renamed).offers(.project("garden")))
        #expect(Self.choices(in: renamed).offers(.project("garden")))
    }

    /// A sync applies a server restore while the sheet is open. The project goes and another owner's comes
    /// with the same ID and values, in one update or in two (issue #81).
    @Test("Another owner's project in place of the picked one isn't moved to until it is picked itself")
    func anotherOwner() throws {
        let later = try Self.laterMark()
        let next = Self.projects.map { $0.id == "garden" ? Self.row("garden", "Garden", listedAt: later) : $0 }
        // What tells the sheet that something changed.
        #expect(next != Self.projects)
        let theirs = Choice.project(ShownProject("garden", listedAt: later))
        for query in ["", "gard"] {
            #expect(Self.choices(query).offers(.project("garden")))
            let after = Self.choices(query, in: next)
            #expect(after.rows.map(\.title) == Self.choices(query).rows.map(\.title))
            #expect(!after.offers(.project("garden")))
            #expect(after.offers(theirs))
            // Another project that was picked stays so.
            #expect(after.offers(.project("herbs")))
        }
        // An arrow key starts over, and typing picks the one that is shown now.
        #expect(Self.choices(in: next).row(after: .project("garden"), by: 1)?.id == .noProject)
        #expect(Self.choices("gard", in: next).typedMatch?.id == theirs)
    }

    @Test("An encrypted project name is neither shown nor found by its stored value")
    func encryptedName() {
        let sealed = [Self.row("sealed", "enc:v1:abcdef")]
        let choices = Self.choices(in: sealed)
        #expect(choices.offers(.project("sealed")))
        #expect(!choices.rows.contains { $0.title.contains("enc:v1") })
        #expect(Self.choices("abcdef", in: sealed).rows.isEmpty)
    }
}
#endif
