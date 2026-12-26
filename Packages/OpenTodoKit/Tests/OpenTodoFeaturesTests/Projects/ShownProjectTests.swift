import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: a window tells another owner's project from the one it listed before, although both have the
/// same ID and values. Synthetic data only.
@Suite("A project as a window shows it")
@MainActor
struct ShownProjectTests {
    private static let reno = Project(id: "reno", name: "Renovation")
    private static let garden = Project(id: "garden", name: "Garden")

    /// What a server restore had kept aside in `generation`: the projects of the account's own.
    private static func mark(_ generation: String, withheld: [String] = []) throws -> RestoreMark {
        let parts = withheld.map { "\"\($0)\": [\"kept-\($0)\"]" }.joined(separator: ", ")
        let json = "{\"value\": {\"generation\": \"\(generation)\", \"guarded\": [], \"withheld\": {\(parts)}}}"
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    private static func makeModel() -> ProjectsModel {
        let repository = FixtureRepository(
            projects: [], tasks: [], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return ProjectsModel(repository: repository, status: StatusModel(repository: repository))
    }

    @Test("Another owner's project with the same values, within one update, gets another row")
    func sameValues() throws {
        let model = Self.makeModel()
        model.apply([Self.reno, Self.garden], at: try Self.mark("first"))
        let before = model.rows
        let shown = try #require(model.shown("reno"))

        let after = try Self.mark("second", withheld: ["reno"])
        model.apply([Self.reno, Self.garden], at: after)

        #expect(model.rows.map(\.project) == before.map(\.project))
        #expect(model.rows.first { $0.id == "reno" } != before.first { $0.id == "reno" })
        #expect(shown.isReplaced(at: model.mark))
        #expect(model.shown("reno") != shown)
        #expect(model.shown("reno")?.isReplaced(at: model.mark) == false)
        // Nothing of the restore is about the other one.
        #expect(model.rows.first { $0.id == "garden" } == before.first { $0.id == "garden" })
    }

    @Test("A project stays the one shown over syncs and over a restore that leaves it alone")
    func stays() throws {
        let model = Self.makeModel()
        model.apply([Self.reno, Self.garden], at: try Self.mark("first"))
        let shown = try #require(model.shown("garden"))
        var renamed = Self.garden
        renamed.name = "Allotment"
        for (projects, mark) in [
            ([Self.garden], try Self.mark("first")), ([Self.garden, Self.reno], try Self.mark("second")),
            ([renamed], try Self.mark("third", withheld: ["reno"])),
        ] {
            model.apply(projects, at: mark)
            #expect(model.shown("garden") == shown)
            #expect(model.rows.first { $0.id == "garden" }?.shown == shown)
        }
    }

    @Test("A project that isn't listed counts as from before every restore, and none stays none")
    func notListed() throws {
        let model = Self.makeModel()
        #expect(model.shown(nil) == nil)
        #expect(model.shown("reno") == ShownProject("reno"))
        model.apply([Self.garden], at: try Self.mark("second", withheld: ["reno"]))
        // Never "No Project", which would take the task out of its project.
        #expect(model.shown("reno") == ShownProject("reno"))
        #expect(model.shown("reno")?.isReplaced(at: model.mark) == true)
    }

    @Test("The options of a row name the project as it is shown, also when only its owner changed")
    func options() throws {
        let model = Self.makeModel()
        model.apply([Self.reno], at: try Self.mark("first"))
        let before = TaskRowProjectOption.options(current: "reno", rows: model.rows)
        model.apply([Self.reno], at: try Self.mark("second", withheld: ["reno"]))
        let after = TaskRowProjectOption.options(current: "reno", rows: model.rows)
        #expect(before.map(\.id) == ["no-project", "reno"] && after.map(\.id) == before.map(\.id))
        #expect(after[0] == before[0] && after[0].target == nil)
        #expect(after[1].target != before[1].target)
        #expect(after[1].target == model.shown("reno"))
    }

    // MARK: - A sheet that stays open

    @Test("In an open sheet a project stays the one from when it was opened, also when another owner has it")
    func openSheet() throws {
        let model = Self.makeModel()
        model.apply([Self.reno, Self.garden], at: try Self.mark("first"))
        let opened = model.shownNow
        let before = model.rows(model.rows, in: opened)
        #expect(before == model.rows)

        model.apply([Self.reno, Self.garden], at: try Self.mark("second", withheld: ["reno"]))
        // The sheet's list is the same, and only the choice of this one is refused.
        #expect(model.rows(model.rows, in: opened) == before)
        #expect(before.filter { $0.shown.isReplaced(at: model.mark) }.map(\.id) == ["reno"])
        // Opened again it offers the next owner's.
        let again = model.rows(model.rows, in: model.shownNow)
        #expect(again.map(\.project) == before.map(\.project))
        #expect(!again.contains { $0.shown.isReplaced(at: model.mark) })
    }

    @Test("A project that was gone while the sheet was open comes back as the one from when it was opened")
    func openSheetAfterGap() throws {
        let model = Self.makeModel()
        model.apply([Self.reno, Self.garden], at: try Self.mark("first"))
        let opened = model.shownNow
        let mark = try Self.mark("second", withheld: ["reno"])
        model.apply([Self.garden], at: mark)
        #expect(model.rows(model.rows, in: opened).map(\.id) == ["garden"])

        model.apply([Self.reno, Self.garden], at: mark)
        // The window has listed no other one since, so only the sheet knows of the earlier one.
        #expect(model.shown("reno")?.isReplaced(at: model.mark) == false)
        let reno = try #require(model.rows(model.rows, in: opened).first { $0.id == "reno" })
        #expect(reno.shown.isReplaced(at: model.mark))
    }

    @Test("An open sheet leaves out a project that comes with a restore, and offers it once it is opened again")
    func openSheetNamesake() throws {
        let model = Self.makeModel()
        model.apply([Self.reno, Self.garden], at: try Self.mark("first"))
        let opened = model.shownNow
        let namesake = Project(id: "reno-2", name: Self.reno.name)
        model.apply([namesake, Self.garden], at: try Self.mark("second"))
        #expect(model.rows(model.rows, in: opened).map(\.id) == ["garden"])
        #expect(model.rows(model.rows, in: model.shownNow).map(\.id) == model.rows.map(\.id))
    }

    @Test("Without a restore an open sheet follows the projects")
    func openSheetFollows() throws {
        let model = Self.makeModel()
        let mark = try Self.mark("first")
        model.apply([Self.reno, Self.garden], at: mark)
        let opened = model.shownNow
        var renamed = Self.garden
        renamed.name = "Allotment"
        let attic = Project(id: "attic", name: "Attic")
        model.apply([renamed, attic], at: mark)
        #expect(model.rows(model.rows, in: opened) == model.rows)
        #expect(Set(model.rows.map(\.project.name)) == ["Allotment", "Attic"])
    }

    @Test("A sheet that was opened before the window listed any project counts from the first list")
    func openSheetBeforeFirstList() throws {
        let model = Self.makeModel()
        let opened = model.shownNow
        #expect(model.rows(model.rows, in: opened).isEmpty)
        // Another owner has had it since an earlier restore, which this list says at once.
        model.apply([Self.reno], at: try Self.mark("second", withheld: ["reno"]))
        #expect(model.rows(model.rows, in: opened) == model.rows)
        #expect(model.rows.map { $0.shown.isReplaced(at: model.mark) } == [false])

        model.apply([Self.reno], at: try Self.mark("third", withheld: ["reno"]))
        #expect(model.rows(model.rows, in: opened).map { $0.shown.isReplaced(at: model.mark) } == [true])
    }

    @Test("A repository whose server is never restored lists its projects")
    func withoutRestores() async throws {
        let (lists, run) = makeLists(makeRepositoryWithSections())
        defer { run.cancel() }
        #expect(await eventually { !lists.moveTargets.isEmpty })
        #expect(lists.moveTargets.allSatisfy { $0.shown == ShownProject($0.id) })
        let target = try #require(lists.moveTargets.first { $0.id == P.garden.en })
        #expect(await eventually { !lists.inbox.tasks.isEmpty })
        let task = try #require(lists.inbox.tasks.first)
        #expect(await lists.move(task, to: target.shown))
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == task.id } })
        #expect(await lists.repository.currentTaskValue(task.id)?.projectID == P.garden.en)
    }
}

extension Repository {
    fileprivate func currentTaskValue(_ id: TaskID) async -> TaskItem? { try? await currentTask(id) }
}
