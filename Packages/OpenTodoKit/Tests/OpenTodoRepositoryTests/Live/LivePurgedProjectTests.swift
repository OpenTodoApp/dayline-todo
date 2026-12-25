import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #136: a project that the server deleted for good is gone from the device too. A change, an
/// undo or a redo that still knows it must not write it back: the server drops such a late change
/// without a word, so the project would stay on this device only, and nothing would ever remove it.
@Suite("LiveRepository: changes to a project that was deleted for good (issue #136)")
struct LivePurgedProjectTests {
    enum Step: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case create, rename, recolour, archive, delete, move
        var testDescription: String { rawValue }

        var project: ProjectID { self == .create ? "garden" : "work" }

        var intent: StructureIntent {
            switch self {
            case .create:
                .createProject("garden", name: "🌿 Garden", color: "#22c55e", parentID: nil, workspaceID: nil)
            case .rename: .editProject("work", name: "Renamed", color: nil)
            case .recolour: .editProject("work", name: nil, color: "#ef4444")
            case .archive: .archiveProject("work")
            case .delete: .deleteProject("work")
            case .move: .moveProject("work", .up)
            }
        }
    }

    private func harness(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        for (index, id) in ["home", "work"].enumerated() {
            h.server.write("project", id, "name", .string("📚 \(id.capitalized)"), ts: 1)
            h.server.write("project", id, "color", .string("#3b82f6"), ts: 1)
            h.server.write("project", id, "position", .number(Double(index + 1) * 1_000), ts: 1)
        }
        h.server.seed(TaskItem(id: "task", title: "In work", projectID: "work", createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        return h
    }

    private func purge(_ project: ProjectID, _ h: Harness) async throws {
        h.server.purge("project", project.rawValue)
        await h.repository.refresh()
        try await expectGone(project, h)
    }

    private func expectGone(_ project: ProjectID, _ h: Harness) async throws {
        let row = try await h.store.read { try $0.project(project) }
        #expect(row == nil)
        #expect(try await h.store.projectsSnapshot().contains { $0.id == project } == false)
        #expect(try await h.outbox().contains { $0.entity == .project(project) } == false)
    }

    @Test("Undo leaves it deleted", arguments: StoreKind.allCases, Step.allCases)
    func undo(kind: StoreKind, step: Step) async throws {
        let h = try await harness(kind)
        let command = try await h.repository.perform(StructureCommand(step.intent))
        await h.repository.flush()
        try await purge(step.project, h)

        await #expect(throws: CommandError.alreadyUndone(command)) { try await h.repository.undo(command) }
        try await expectGone(step.project, h)
    }

    @Test("Redo leaves it deleted", arguments: StoreKind.allCases, Step.allCases)
    func redo(kind: StoreKind, step: Step) async throws {
        let h = try await harness(kind)
        let command = try await h.repository.perform(StructureCommand(step.intent))
        await h.repository.flush()
        let undo = try await h.repository.undo(command)
        await h.repository.flush()
        try await purge(step.project, h)

        await #expect(throws: CommandError.alreadyUndone(undo)) { try await h.repository.undo(undo) }
        try await expectGone(step.project, h)
    }

    @Test("A change from a screen that still shows it is refused", arguments: StoreKind.allCases, Step.allCases)
    func change(kind: StoreKind, step: Step) async throws {
        guard step != .create else { return }
        let h = try await harness(kind)
        try await purge("work", h)

        await #expect(throws: StructureError.notFound) {
            try await h.repository.perform(StructureCommand(step.intent))
        }
        try await expectGone("work", h)
    }

    @Test("Without the purge each step is undone and redone as ever", arguments: StoreKind.allCases, Step.allCases)
    func control(kind: StoreKind, step: Step) async throws {
        let h = try await harness(kind)
        let command = try await h.repository.perform(StructureCommand(step.intent))
        await h.repository.flush()
        let done = try await h.store.projectsSnapshot()
        let undo = try await h.repository.undo(command)
        #expect(try await h.store.projectsSnapshot() != done)
        _ = try await h.repository.undo(undo)
        #expect(try await h.store.projectsSnapshot().map(\.id) == done.map(\.id))
        #expect(try await h.store.projectsSnapshot().map(\.name) == done.map(\.name))
    }
}
