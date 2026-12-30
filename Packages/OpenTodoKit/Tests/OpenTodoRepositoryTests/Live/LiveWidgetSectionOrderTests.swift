import Foundation
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing

/// Issue #128: a widget shows a project's tasks in the order of its sections. Moving a section changes
/// no task and no project, so only ``Repository/sectionChanges()`` tells `WidgetListsPublisher` about it.
@Suite("Widget lists of a live account: sections in another order (issue #128)", .timeLimit(.minutes(1)))
struct LiveWidgetSectionOrderTests {
    enum Origin: CaseIterable, Sendable {
        case thisDevice, anotherDevice
    }

    @Test(
        "The list follows its sections, though no task and no project changed", arguments: StoreKind.allCases,
        Origin.allCases)
    func reorder(kind: StoreKind, origin: Origin) async throws {
        let now = Fixtures.referenceDate
        let h = try await Harness(
            kind,
            tasks: [
                TaskItem(id: "a", title: "Synthetic a", projectID: "garden", sectionID: "spring", createdAt: now),
                TaskItem(id: "b", title: "Synthetic b", projectID: "garden", sectionID: "summer", createdAt: now),
            ],
            projects: [Project(id: "garden", name: "Garden", position: 1)],
            sections: [
                ProjectSection(id: "spring", name: "Spring", projectID: "garden", position: 1),
                ProjectSection(id: "summer", name: "Summer", projectID: "garden", position: 2),
            ])
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveWidgetSectionOrderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let container = SharedContainer(url: folder)
        let account = SharedAccount(id: "account-1")
        let garden = WidgetListPlace.project("garden", namesake: nil)
        try container.writeState(SharedTodayState(account: account, today: TodaySnapshot(generatedAt: now, items: [])))
        let publisher = WidgetListsPublisher(
            container: container, account: account, repository: h.repository, calendar: Fixtures.referenceCalendar,
            timing: .init(interval: 0, idleInterval: 0),
            now: { now },
            shown: { [WidgetListID(account: account.id, place: garden)] }, onChange: {})
        let running = Task { await publisher.run() }
        defer { running.cancel() }
        func expectOrder(_ expected: [TaskID]) async throws {
            func shown() -> [TaskID]? { container.shownWidgetLists()?.list(garden)?.items.map(\.id) }
            let deadline = ContinuousClock.now + .seconds(5)
            while shown() != expected, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try #require(shown() == expected)
        }
        // The publisher subscribes before the first read, so this is already a safe point to move.
        try await expectOrder(["a", "b"])

        let (tasks, projects) = (try await h.store.projectSnapshot("garden"), try await h.store.projectsSnapshot())
        switch origin {
        case .thisDevice:
            try await h.repository.perform(StructureCommand(.moveSection("summer", .up)))
        case .anotherDevice:
            try await h.store.write { tx in
                try tx.upsertSection(ProjectSection(id: "summer", name: "Summer", projectID: "garden", position: 0))
            }
        }
        #expect(try await h.store.projectSnapshot("garden") == tasks)
        #expect(try await h.store.projectsSnapshot() == projects)
        #expect(try await h.store.groupedProjectSnapshot("garden").flatMap(\.tasks).map(\.id) == ["b", "a"])

        try await expectOrder(["b", "a"])
        running.cancel()
        await running.value
    }
}
