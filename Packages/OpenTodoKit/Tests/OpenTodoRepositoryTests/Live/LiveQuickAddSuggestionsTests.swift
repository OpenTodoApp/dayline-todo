import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// One open Quick Add whose suggestions were read before the account changes: the next ones are the
/// account's as it is then. ``QuickAddSearchNamesTests`` has the rules and their order,
/// ``LiveRestoreShownQuickAddTests`` what a choice means after a server restore. Invented data only.
@Suite("Quick Add's suggestions follow the account", .timeLimit(.minutes(1)))
@MainActor
struct LiveQuickAddSuggestionsTests {
    /// A window with Quick Add open, on the live repository.
    @MainActor
    private struct Window {
        let h: Harness
        let lists: TaskLists
        let add: QuickAddModel
        let selection: WorkspaceSelection
        private let run: Task<Void, Never>

        init(projects: [Project], labels: [TaskLabel] = [], workspaces: [Workspace] = []) async throws {
            h = try await Harness(projects: projects, labels: labels)
            let directory = try JSONEncoder().encode(workspaces)
            try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
            selection = WorkspaceSelection(account: "one", store: InMemoryWorkspaceChoiceStore())
            let repository = WorkspaceScopedRepository(base: h.repository, selection: selection)
            let lists = TaskLists(repository: repository)
            self.lists = lists
            add = QuickAddModel(
                repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
                parsing: LocalQuickAddParser(
                    repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }),
                parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
            add.team = lists.team
            run = Task { await lists.run() }
            add.present(in: .inbox)
        }

        func suggestions(_ line: String) -> [String] {
            add.title = line
            return add.completion(caret: line.count)?.items.map(\.text) ?? []
        }

        /// Waits for the change to reach the form; the suite's time limit ends it otherwise.
        func suggests(_ line: String, _ expected: [String]) async -> Bool {
            while suggestions(line) != expected, !Task.isCancelled {
                add.refreshLabels()
                await Task.yield()
            }
            return suggestions(line) == expected
        }

        func close() { run.cancel() }
    }

    @Test("Renamed, new, moved, archived and deleted projects and labels")
    func changes() async throws {
        let window = try await Window(
            projects: [Project(id: "studio", name: "Studio"), Project(id: "plans", name: "Plans", parentID: "studio")],
            labels: [TaskLabel(id: "phone", name: "Phone")])
        defer { window.close() }
        #expect(await window.suggests("#pla", ["Plans"]))
        #expect(await window.suggests("@ph", ["Phone"]))

        try await window.h.store.write { tx in
            try tx.upsertProject(Project(id: "new", name: "Plants", position: 5))
            try tx.upsertLabel(TaskLabel(id: "photos", name: "Photos", position: 5))
        }
        #expect(await window.suggests("#pla", ["Plans", "Plants"]))
        #expect(await window.suggests("@ph", ["Phone", "Photos"]))
        try await window.h.store.write { tx in
            try tx.upsertProject(Project(id: "new", name: "Plans", position: 5))
            try tx.upsertLabel(TaskLabel(id: "phone", name: "Telephone"))
        }
        #expect(await window.suggests("#pla", ["Studio/Plans", "/Plans"]))
        #expect(await window.suggests("@ph", ["Photos"]))
        try await window.h.store.write { try $0.upsertProject(Project(id: "studio", name: "Atelier")) }
        #expect(await window.suggests("#pla", ["Atelier/Plans", "/Plans"]))
        try await window.h.store.write { tx in
            try tx.upsertProject(Project(id: "plans", name: "Plans", parentID: "studio", isArchived: true))
            try tx.upsertLabel(TaskLabel(id: "photos", name: "Photos", deletedAt: Fixtures.referenceDate))
        }
        #expect(await window.suggests("#pla", ["Plans"]))
        #expect(await window.suggests("@pho", ["Telephone"]))

        // The project that has the name now, not the one that had it.
        window.add.title = "Sort #pla"
        let completion = try #require(window.add.completion(caret: 9))
        _ = window.add.accept(completion.items[0], of: completion)
        #expect(window.add.projectID == "new")
        await window.add.parseNow()
        #expect(window.add.projectID == "new" && window.add.savedTitle == "Sort")
    }

    @Test("Another workspace brings its own names, and coming back the first ones")
    func workspaces() async throws {
        let window = try await Window(
            projects: [
                Project(id: "garden", name: "Plans"), Project(id: "website", name: "Plans", workspaceID: "ws-work"),
                Project(id: "client", name: "Planning", position: 2, workspaceID: "ws-work"),
            ],
            labels: [
                TaskLabel(id: "phone", name: "Phone"), TaskLabel(id: "photos", name: "Photos", workspaceID: "ws-work"),
            ],
            workspaces: [
                Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
            ])
        defer { window.close() }
        #expect(await window.suggests("#pla", ["Plans"]))
        #expect(await window.suggests("@ph", ["Phone"]))
        #expect(window.add.completion(caret: 3)?.items.map(\.project) == [nil])

        for (workspace, projects, labels, id) in [
            ("ws-work", ["Plans", "Planning"], ["Photos"], "website"), ("ws-personal", ["Plans"], ["Phone"], "garden"),
        ] as [(WorkspaceID, [String], [String], ProjectID)] {
            // An unedited form goes with the window.
            window.add.title = ""
            window.selection.choose(workspace)
            while window.lists.projects.rows.count != projects.count, !Task.isCancelled { await Task.yield() }
            window.add.present(in: .inbox)
            #expect(await window.suggests("#pla", projects))
            #expect(window.add.completion(caret: 4)?.items.first?.project?.id == id, "The same name, another project")
            #expect(await window.suggests("@ph", labels))
        }
    }

    @Test("Two accounts with the same IDs suggest their own names, in turns")
    func accounts() async throws {
        let first = try await Window(
            projects: [Project(id: "p", name: "Garden")], labels: [TaskLabel(id: "l", name: "Garage")])
        let second = try await Window(
            projects: [Project(id: "p", name: "Gallery")], labels: [TaskLabel(id: "l", name: "Gadgets")])
        defer {
            first.close()
            second.close()
        }
        #expect(await first.suggests("#ga", ["Garden"]))
        #expect(await second.suggests("#ga", ["Gallery"]))
        #expect(await first.suggests("@ga", ["Garage"]))
        #expect(await second.suggests("@ga", ["Gadgets"]))
        for _ in 0..<3 {
            #expect(first.suggestions("#ga") == ["Garden"] && second.suggestions("#ga") == ["Gallery"])
            #expect(first.suggestions("@ga") == ["Garage"] && second.suggestions("@ga") == ["Gadgets"])
        }
    }
}
