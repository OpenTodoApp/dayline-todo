import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The signal for who shows several projects in the order of their sections
/// (``LocalStore/sectionChanges()``). It is sent before the commit's write returns, so a stream
/// without one by then gets none from that commit.
@Suite("Changes of the sections, whatever their project", .timeLimit(.minutes(1)))
struct SectionChangesStoreTests {
    private static let now = Fixtures.referenceDate
    private static let spring = ProjectSection(id: "spring", name: "Spring", projectID: "garden", position: 1)
    private static let summer = ProjectSection(id: "summer", name: "Summer", projectID: "garden", position: 2)

    private static func makeStore(_ kind: StoreKind) async throws -> any LocalStore {
        let store = try kind.make()
        try await store.write { tx in
            try tx.upsertProject(Project(id: "garden", name: "Garden", position: 1))
            try tx.upsertTask(
                TaskItem(id: "task", title: "Synthetic", projectID: "garden", sectionID: "spring", createdAt: now))
            try tx.upsertSection(spring)
            try tx.upsertSection(summer)
        }
        return store
    }

    private static func isSignalled(_ changes: AsyncStream<Void>, within timeout: Duration = .milliseconds(50)) async
        -> Bool
    {
        await value(from: changes, timeout: timeout) != nil
    }

    @Test(
        "Another order alone reaches every listener, and no reminder is read again for it",
        arguments: StoreKind.allCases)
    func reorder(kind: StoreKind) async throws {
        let store = try await Self.makeStore(kind)
        let (reminders, revision) = (store.reminderChanges(), store.reminderRevision)
        let listeners = [store.sectionChanges(), store.sectionChanges()]
        try await store.write { tx in
            var section = Self.summer
            section.position = 0
            try tx.upsertSection(section)
        }
        for changes in listeners { #expect(await Self.isSignalled(changes, within: .seconds(5))) }
        #expect(try await store.sectionsSnapshot("garden").map(\.id) == ["summer", "spring"])
        #expect(store.reminderRevision == revision)
        #expect(!(await Self.isSignalled(reminders)))
        #expect(!(await Self.isSignalled(store.sectionChanges())), "Nothing is sent again to who comes later")
    }

    @Test("Each kind of change of a section is signalled", arguments: StoreKind.allCases)
    func changes(kind: StoreKind) async throws {
        let store = try await Self.makeStore(kind)
        let steps: [(String, @Sendable (any LocalStoreTransaction) throws -> Void)] = [
            ("new", { try $0.upsertSection(ProjectSection(id: "new", name: "New", projectID: "garden", position: 3)) }),
            (
                "renamed",
                { try $0.upsertSection(ProjectSection(id: "new", name: "Other", projectID: "garden", position: 3)) }
            ),
            (
                "deleted",
                {
                    var section = Self.spring
                    section.deletedAt = Self.now
                    try $0.upsertSection(section)
                }
            ),
            ("removed", { try $0.removeSection("summer") }),
        ]
        for (name, step) in steps {
            let changes = store.sectionChanges()
            try await store.write { try step($0) }
            #expect(await Self.isSignalled(changes, within: .seconds(5)), "\(name)")
        }
    }

    @Test("Other commits and a write that is rolled back are not signalled", arguments: StoreKind.allCases)
    func others(kind: StoreKind) async throws {
        let store = try await Self.makeStore(kind)
        let changes = store.sectionChanges()
        try await store.write { tx in
            try tx.upsertTask(
                TaskItem(id: "task", title: "Other", projectID: "garden", sectionID: "summer", createdAt: Self.now))
            try tx.upsertProject(Project(id: "garden", name: "Other", position: 2))
            try tx.upsertLabel(TaskLabel(id: "label", name: "Synthetic"))
        }
        let op = LocalOp(entity: .task("task"), field: "title", value: json("\"Other\""))
        try await store.applyLocalChange(LocalChange(ops: [op], now: Self.now))
        await #expect(throws: SimulatedCrash.self) {
            try await store.write { tx in
                try tx.removeSection("spring")
                throw SimulatedCrash(step: .localRowsWritten)
            }
        }
        #expect(!(await Self.isSignalled(changes)))
    }
}
