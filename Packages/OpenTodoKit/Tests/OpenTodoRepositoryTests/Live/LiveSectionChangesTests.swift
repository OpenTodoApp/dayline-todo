import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("LiveRepository: changes of the sections", .timeLimit(.minutes(1)))
struct LiveSectionChangesTests {
    @Test(
        "A moved section is signalled, also through a window's workspace; the reminders are left alone",
        arguments: StoreKind.allCases)
    func move(kind: StoreKind) async throws {
        let h = try await Harness(
            kind, projects: [Project(id: "garden", name: "Garden", position: 1)],
            sections: [
                ProjectSection(id: "spring", name: "Spring", projectID: "garden", position: 1),
                ProjectSection(id: "summer", name: "Summer", projectID: "garden", position: 2),
            ])
        let scoped = WorkspaceScopedRepository(
            base: h.repository, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let listeners = [h.repository.sectionChanges(), scoped.sectionChanges()]
        let revision = h.repository.reminderRevision
        try await h.repository.perform(StructureCommand(.moveSection("summer", .up)))
        for changes in listeners { #expect(await firstValue(from: changes) != nil) }
        #expect(await firstValue(from: h.repository.sections("garden"))?.map(\.id) == ["summer", "spring"])
        #expect(h.repository.reminderRevision == revision)
    }
}
