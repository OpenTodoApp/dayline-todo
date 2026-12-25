#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo
@testable import OpenTodoFeatures

/// "Add to" in the Mac's Quick Add is another menu once its projects are others, so one that is open during
/// a server restore keeps the projects it was opened with (issue #81). An open menu would take the keyboard
/// of the Mac this runs on, so none is opened: only whether SwiftUI keeps the button is checked, in a window
/// that never comes on screen. Invented data only.
@MainActor
@Suite("The project menu of Quick Add on the Mac", .serialized)
struct MacQuickAddMenuTests {
    private static let projects = [Project(id: "reno", name: "Reno"), Project(id: "garden", name: "Garden")]

    @Test(
        "Another owner's project makes another menu, and the title keeps its text",
        arguments: [QuickAddView.Style.popover, .inline])
    func replacedProject(_ style: QuickAddView.Style) async throws {
        let repository = FixtureRepository(projects: Self.projects, tasks: [])
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        projects.apply(Self.projects)
        let model = QuickAddModel(repository: repository, projects: projects, store: InMemoryQuickAddDraftStore())
        if style == .inline { model.presentInline(in: "garden", section: nil) } else { model.present(in: .inbox) }
        model.title = "Call the notary"
        let reader = MacAccessibilityReader(
            size: CGSize(width: 440, height: 240),
            QuickAddView(model: model, style: style).environment(\.repository, repository)
                .environment(\.locale, Locale(identifier: "en")))
        defer { reader.close() }
        try #require(await eventually { reader.object("quick-add-target") != nil })
        let menu = try #require(reader.object("quick-add-target"))
        let title = try #require(reader.object("quick-add-title"))

        // The same projects, one with another name: the menu is updated.
        var renamed = Self.projects
        renamed[1].name = "Yard"
        projects.apply(renamed)
        try await settle(reader)
        #expect(reader.object("quick-add-target") === menu)

        // Another owner's "Reno", with the values of the earlier one.
        let earlier = try #require(model.projectOptions.first { $0.id == "reno" })
        projects.apply(renamed, at: try Self.restored())
        let now = try #require(model.projectOptions.first { $0.id == "reno" })
        try #require(now.project == earlier.project && now.shown != earlier.shown)
        #expect(await eventually { reader.object("quick-add-target").map { $0 !== menu } == true })
        #expect(reader.object("quick-add-title") === title)
        #expect(model.title == "Call the notary")
        #expect(reader.element("quick-add-title")?.value == "Call the notary")
    }

    /// After a server restore that keeps the account's own "Reno" aside.
    private static func restored() throws -> RestoreMark {
        let json = #"{"value": {"generation": "later", "guarded": [], "withheld": {"reno": ["kept"]}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private func settle(_ reader: MacAccessibilityReader) async throws {
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(20))
            _ = reader.elements
        }
    }
}
#endif
