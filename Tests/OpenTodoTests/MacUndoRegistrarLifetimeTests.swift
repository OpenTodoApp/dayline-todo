#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// A window's undo stack lets go of its repository (audit VM-1): ``MacUndoRegistrar`` holds the
/// window's ``UndoCoordinator``, and the coordinator held the registrar back through
/// `onPerform`, so every closed window and every account change kept a repository, its
/// database and the Edit menu's observers alive. Invented data only.
@MainActor
struct MacUndoRegistrarLifetimeTests {
    private static let task = TaskItem(id: "task", title: "Water the herbs", createdAt: Date())

    @Test func registrarAndCoordinatorLetGoOfEachOther() {
        weak var registrar: MacUndoRegistrar?
        weak var coordinator: UndoCoordinator?
        weak var scope: RepositoryUndoScope?
        do {
            let undo = UndoCoordinator(repository: FixtureRepository(projects: [], tasks: [Self.task]))
            let undoScope = RepositoryUndoScope()
            let windowRegistrar = MacUndoRegistrar(coordinator: undo, scope: undoScope)
            registrar = windowRegistrar
            coordinator = undo
            scope = undoScope
            #expect(undo.onPerform != nil)
        }
        #expect(registrar == nil)
        #expect(coordinator == nil)
        #expect(scope == nil)
    }

    /// The registrar itself connects the coordinator, so a window registers its changes with
    /// Edit › Undo however its shell is built.
    @Test func storedChangeIsOfferedInTheEditMenu() async {
        let undo = UndoCoordinator(repository: FixtureRepository(projects: [], tasks: [Self.task]))
        let registrar = MacUndoRegistrar(coordinator: undo, scope: RepositoryUndoScope())
        let undoManager = UndoManager()
        registrar.undoManager = undoManager

        #expect(await undo.complete(Self.task, at: Date()))

        #expect(undoManager.canUndo)
        #expect(undoManager.undoActionName == MacUndoText.actionName(for: .completed(title: Self.task.title)))
    }

    /// The window's status undoes the step it names, and nothing once a newer one has replaced
    /// it (issue #135).
    @Test func statusUndoesOnlyTheStepItNames() async throws {
        let other = TaskItem(id: "other", title: "Sweep the terrace", createdAt: Date())
        let repository = FixtureRepository(projects: [], tasks: [Self.task, other])
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), coalescingWindow: .zero)
        let registrar = MacUndoRegistrar(coordinator: undo, scope: RepositoryUndoScope())
        let undoManager = UndoManager()
        registrar.undoManager = undoManager

        #expect(await undo.complete(Self.task, at: Date()))
        let replaced = try #require(undo.latestUndo)
        #expect(await undo.complete(other, at: Date()))
        let shown = try #require(undo.latestUndo)

        registrar.undo(replaced)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await repository.task(Self.task.id)?.isCompleted == true)
        #expect(await repository.task(other.id)?.isCompleted == true)

        registrar.undo(shown)
        for _ in 0..<500 where undo.latestUndo != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await repository.task(other.id)?.isCompleted == false)
        #expect(await repository.task(Self.task.id)?.isCompleted == true)
        #expect(undoManager.canRedo)
    }
}
#endif
