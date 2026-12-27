import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: the project of an open form goes, and the line names another one behind it. `LiveTwoNamesTests` has the
/// same with the store, the outbox and the sync. Invented data only.
@Suite("Quick Add: the project goes that the first of two #words named", .timeLimit(.minutes(1)))
@MainActor
struct QuickAddGoneProjectTests {
    /// The device's reading, and then the server's: the first `#word` that it has a project for counts.
    private struct FirstName: QuickAddStagedParsing {
        let device: LocalQuickAddParser
        let repository: FixtureRepository
        var asksServer: Bool { true }

        func preview(_ line: String) async -> QuickAddParseResult? { await device.preview(line) }
        func parse(_ line: String) async throws -> QuickAddParseResult? { try await refined(line, preview: nil) }
        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            let projects = try await repository.currentProjects()
            let found = projects.compactMap { project in
                line.range(of: "#" + project.name).map { (words: $0, id: project.id) }
            }
            guard let first = found.min(by: { $0.words.lowerBound < $1.words.lowerBound }) else { return preview }
            let start = line.distance(from: line.startIndex, to: first.words.lowerBound)
            let end = line.distance(from: line.startIndex, to: first.words.upperBound)
            let token = QuickAddToken(value: .project(first.id), range: start..<end, in: line)
            return QuickAddParseResult(tokens: [token].compactMap(\.self))
        }
    }

    @Test("The one behind it takes the text only once the user names it again", arguments: [false, true])
    func goes(asksServer: Bool) async throws {
        let repository = FixtureRepository(
            projects: [Project(id: "plans", name: "Plans"), Project(id: "hobby", name: "Hobby")],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        projects.apply(try await repository.currentProjects())
        let device = LocalQuickAddParser(
            repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let parser: any QuickAddParsing = asksServer ? FirstName(device: device, repository: repository) : device
        let add = QuickAddModel(
            repository: repository, projects: projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: .zero,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        add.present(in: .inbox)
        // Alone, the device takes neither of two projects that it has, so it reads the first one before.
        add.title = asksServer ? "Call Sam #Plans #Hobby" : "Call Sam #Plans"
        await add.parseNow()
        try #require(add.projectID == "plans")

        add.title = "Call Sam #Plans #Hobby"

        _ = try await repository.perform(StructureCommand(.deleteProject("plans")))
        projects.apply(try await repository.currentProjects())
        add.title = "Call Sam #Plans #Hobby soon"

        #expect(await add.save() == false)
        #expect(add.failure == .projectUnavailable && add.title == "Call Sam #Plans #Hobby soon")
        #expect(await repository.allTasks().map(\.projectID) == [])

        add.title = "Call Sam #Plans soon"
        add.title = "Call Sam #Plans #Hobby soon"
        await add.parseNow()
        #expect(await add.save())
        #expect(await repository.allTasks().map(\.projectID) == ["hobby"])
        #expect(await repository.allTasks().map(\.title) == ["Call Sam #Plans soon"])
    }
}
