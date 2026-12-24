import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodo

@MainActor
struct RepositoryUndoScopeTests {
    #if os(macOS)
    @Test func windowQuickAddCannotRegisterLateOrRedoAfterSwitchingAccounts() async {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let target = QuickAddUndoTarget(
            undo: { _ in
                Issue.record("Quick Add reversed a command after the account changed")
                return nil
            }, undoManager: manager, scope: scope)
        target.register("save")
        #expect(manager.canUndo)
        manager.undo()
        #expect(manager.canRedo)
        scope.invalidate()
        target.register("late")
        #expect(!manager.canUndo)
        #expect(!manager.canRedo)
        await Task.yield()
    }
    #endif

    @Test func closingOneRepositoryLeavesOtherUndoStepsAlone() {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let first = NativeUndoRegistrar(scope: scope)
        let second = NativeUndoRegistrar()
        first.undoManager = manager
        second.undoManager = manager
        second.register("same", name: "B") { _, _ in nil }
        first.register("same", name: "A") { _, _ in nil }
        #expect(manager.undoActionName == "A")
        scope.invalidate()
        first.register("late", name: "Late") { _, _ in nil }
        #expect(manager.undoActionName == "B")
        #expect(!first.undo())
        #expect(manager.canUndo)
    }

    @Test func signOutRemovesRedoAndStopsQueuedReversal() async {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let registrar = NativeUndoRegistrar(scope: scope)
        registrar.undoManager = manager
        registrar.register("command", name: "Change") { _, _ in
            Issue.record("A queued reversal ran after the repository closed")
            return nil
        }
        manager.undo()
        #expect(manager.canRedo)
        scope.invalidate()
        #expect(!manager.canRedo)
        await Task.yield()
    }

    /// A step out of reach after a server restore (issue #81) goes with its name, whether it is
    /// on offer for undo, redo or, after a redo, for undo again. The step below it stays.
    @Test(arguments: 0...2)
    func withdrawnStepLeavesUndoAndRedo(reversals: Int) async {
        let manager = UndoManager()
        let registrar = NativeUndoRegistrar()
        registrar.undoManager = manager
        registrar.register("kept", name: "Kept") { _, _ in "kept-inverse" }
        registrar.register("secret", name: "Secret") { id, _ in CommandID(id.rawValue + "-inverse") }
        if reversals > 0 { manager.undo() }
        if reversals > 1 { manager.redo() }
        #expect((reversals == 1 ? manager.redoActionName : manager.undoActionName) == "Secret")

        registrar.withdraw("secret")

        #expect(!manager.canRedo)
        #expect(manager.undoActionName == "Kept")
        await Task.yield()
        #expect(!manager.canRedo)
        #expect(manager.undoActionName == "Kept")
    }

    /// However many steps came after it.
    @Test func oldStepIsWithdrawn() {
        let manager = UndoManager()
        let registrar = NativeUndoRegistrar()
        registrar.undoManager = manager
        for step in 0...120 {
            registrar.register(CommandID("step-\(step)"), name: "Step \(step)") { _, _ in nil }
        }
        registrar.withdraw("step-0")
        var undone: [String] = []
        while manager.canUndo, undone.count <= 121 {
            undone.append(manager.undoActionName)
            manager.undo()
        }
        #expect(undone.count == 120)
        #expect(undone.last == "Step 1")
    }
}
