import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

private let now = Date(timeIntervalSince1970: 1_800_000_000)

@MainActor
private func makeLists(_ repository: FixtureRepository) -> TaskLists {
    TaskLists(repository: repository, toastDuration: .seconds(60), now: { now })
}

/// The first value of `stream` that satisfies `condition`.
@MainActor
private func first<T: Sendable>(_ stream: AsyncStream<T>, where condition: (T) -> Bool) async -> T? {
    for await value in stream where condition(value) { return value }
    return nil
}

/// Managing projects, sections and labels from the screens (issue #320) and Add to Note
/// (issue #321): the models' results, Undo and the texts they report.
@Suite("Structure model")
@MainActor
struct StructureModelTests {
    @Test("A new project shows up with Undo; Undo puts it in the trash")
    func createAndUndo() async throws {
        let repository = FixtureRepository(projects: [Project(id: "home", name: "Home", position: 1_000)], now: { now })
        let lists = makeLists(repository)
        let failure = await lists.structure.createProject(name: "  Garden ", color: "#22c55e", id: "garden")
        #expect(failure == nil)
        let created = await first(repository.projects()) { $0.contains { $0.id == "garden" } }
        let garden = try #require(created?.first { $0.id == "garden" })
        #expect(garden.name == "Garden")
        #expect(garden.position > 1_000, "Last among its siblings")
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .structure(StructureUndo(.project, .added, name: "Garden")))
        await lists.undo.undo()
        let after = await first(repository.projects()) { !$0.contains { $0.id == "garden" } }
        #expect(after?.map(\.id) == ["home"])
    }

    @Test("Saving the same name and colour changes nothing and offers no Undo")
    func unchangedEdit() async {
        let home = Project(id: "home", name: "Home", color: "#ef4444")
        let repository = FixtureRepository(projects: [home], now: { now })
        let lists = makeLists(repository)
        #expect(await lists.structure.editProject(home, name: " Home ", color: "#ef4444") == nil)
        #expect(lists.undo.toast == nil)
    }

    @Test("A taken label name is refused with the existing label's name")
    func duplicateLabel() async {
        let errands = TaskLabel(id: "l1", name: "Errands")
        let repository = FixtureRepository(labels: [errands], now: { now })
        let lists = makeLists(repository)
        let structure = StructureModel(repository: repository, undo: lists.undo, labels: { [errands] })
        let failure = await structure.createLabel(name: "errands")
        #expect(failure == .labelExists(name: "Errands"))
        #expect(lists.undo.toast == nil)
    }

    @Test("A viewer of a shared project can't edit or delete it; its owner deletes it (issue #334)")
    func roles() async {
        let shared = Project(id: "shared", name: "Shared")
        let repository = FixtureRepository(projects: [shared], now: { now })
        await repository.setProjectRights([
            "shared": ProjectRights(role: "viewer", isShared: true)
        ])
        let lists = makeLists(repository)
        #expect(await lists.structure.editProject(shared, name: "Mine", color: nil) == .notAllowed)
        #expect(await lists.structure.deleteProject(shared) == .notAllowed)
        await repository.setProjectRights(["shared": ProjectRights(role: "editor", isShared: true)])
        #expect(await lists.structure.deleteProject(shared) == .notAllowed, "only the owner deletes it")
        await repository.setProjectRights(["shared": ProjectRights(role: "owner", isShared: true)])
        #expect(await lists.structure.deleteProject(shared) == nil)
        #expect(await repository.projectsSnapshot().isEmpty)
    }

    @Test("A drop in a list that shows some items goes next to the shown neighbour")
    func droppedSteps() {
        let ids = ["a", "b", "c"]
        #expect(ManualOrder.Step.dropped(ids, from: 0, to: 2) == .before("c"))
        #expect(ManualOrder.Step.dropped(ids, from: 0, to: 3) == .after("c"))
        #expect(ManualOrder.Step.dropped(ids, from: 2, to: 0) == .before("a"))
        #expect(ManualOrder.Step.dropped(ids, from: 1, to: 1) == nil)
        #expect(ManualOrder.Step.dropped(ids, from: 1, to: 2) == nil)
        #expect(ManualOrder.Step.dropped(from: 0, to: 3) == .index(2))
    }

    @Test("A new section is for the project it was begun for; an empty field begins again (issue #81)")
    func newSectionInput() {
        var input = NewSectionInput()
        #expect(input.name.isEmpty)
        #expect(input.project == nil)
        input.enter("C", for: ShownProject("first"))
        input.enter("Cellar", for: ShownProject("later"))
        #expect(input.name == "Cellar")
        #expect(input.project == ShownProject("first"))
        input.enter("", for: ShownProject("later"))
        #expect(input == NewSectionInput())
        input.enter("Attic", for: ShownProject("later"))
        #expect(input.project == ShownProject("later"))
    }

    @Test("Add to Note queues the text, shown as not synced yet; empty text is refused")
    func addToNote() async throws {
        let task = TaskItem(id: "t1", title: "Plan", createdAt: now)
        let repository = FixtureRepository(tasks: [task], now: { now })
        let model = NoteAppendsModel(taskID: "t1", repository: repository)
        #expect(await model.add("  ") == .emptyName)
        #expect(await model.add("Call the plumber", appendID: "a1") == nil)
        let appends = await first(repository.noteAppends(of: "t1")) { !$0.isEmpty }
        #expect(appends == [NoteAppend(id: "a1", text: "Call the plumber", isPending: true)])
    }
}
