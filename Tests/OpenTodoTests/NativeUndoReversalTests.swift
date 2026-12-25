import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodo

/// A visible Undo or Redo reverses the change it names and no other, whatever the undo stack has
/// on top by the time of the tap (issue #135). Invented data only.
@MainActor
struct NativeUndoReversalTests {
    @MainActor
    private final class Stack {
        let manager = UndoManager()
        let scope = RepositoryUndoScope()
        let registrar: NativeUndoRegistrar
        /// The commands reverted, in order, with "redo" before those of a redo.
        private(set) var reverted: [String] = []

        init() {
            registrar = NativeUndoRegistrar(scope: scope)
            registrar.undoManager = manager
        }

        func register(_ id: CommandID, name: String) {
            registrar.register(id, name: name) { [weak self] command, isRedo in
                self?.reverted.append((isRedo ? "redo " : "") + command.rawValue)
                return CommandID(command.rawValue + "'")
            }
        }

        /// Until the stack took in what the last reversal answered.
        func settle(_ count: Int) async {
            for _ in 0..<1000 where reverted.count < count { await Task.yield() }
            for _ in 0..<20 { await Task.yield() }
        }
    }

    @Test func undoAndRedoFollowTheInverses() async {
        let stack = Stack()
        stack.register("milk", name: "Completed: Buy milk")

        #expect(stack.registrar.reverse("milk", isRedo: false) == .started)
        await stack.settle(1)
        #expect(stack.registrar.reverse("milk'", isRedo: true) == .started)
        await stack.settle(2)
        #expect(stack.registrar.reverse("milk''", isRedo: false) == .started)
        await stack.settle(3)

        #expect(stack.reverted == ["milk", "redo milk'", "milk''"])
        #expect(stack.manager.canRedo)
    }

    /// The button still names the older change: a newer one keeps its place on the stack.
    @Test func newerStepIsNotUndoneInstead() async {
        let stack = Stack()
        stack.register("milk", name: "Completed: Buy milk")
        stack.register("bread", name: "Completed: Buy bread")

        #expect(stack.registrar.reverse("milk", isRedo: false) == .notNext)
        await stack.settle(1)
        #expect(stack.reverted.isEmpty)
        #expect(stack.manager.undoActionName == "Completed: Buy bread")

        stack.manager.undo()
        await stack.settle(1)
        #expect(stack.reverted == ["bread"])
        #expect(!stack.manager.canUndo, "The caller reverted the older one: it is off the stack")
    }

    /// Typing in a text field is on the same stack.
    @Test func typingIsNotUndoneInstead() async {
        let stack = Stack()
        let field = NSObject()
        stack.register("milk", name: "Completed: Buy milk")
        stack.manager.beginUndoGrouping()
        stack.manager.registerUndo(withTarget: field) { _ in Issue.record("Typing was undone") }
        stack.manager.setActionName("Typing")
        stack.manager.endUndoGrouping()

        #expect(stack.registrar.reverse("milk", isRedo: false) == .notNext)
        await stack.settle(1)
        #expect(stack.reverted.isEmpty)
        #expect(stack.manager.undoActionName == "Typing")
    }

    @Test func secondTapWaitsForTheFirst() async {
        let stack = Stack()
        stack.register("milk", name: "Completed: Buy milk")
        stack.register("bread", name: "Completed: Buy bread")

        #expect(stack.registrar.reverse("bread", isRedo: false) == .started)
        #expect(stack.registrar.reverse("milk", isRedo: false) == .ignored)
        #expect(stack.registrar.reverse("bread", isRedo: false) == .ignored)
        await stack.settle(1)
        #expect(stack.reverted == ["bread"])
        #expect(stack.manager.undoActionName == "Completed: Buy milk")
    }

    /// A new change empties the redo stack: the old Redo can't reach another step.
    @Test func newChangeEndsRedo() async {
        let stack = Stack()
        stack.register("milk", name: "Completed: Buy milk")
        #expect(stack.registrar.reverse("milk", isRedo: false) == .started)
        await stack.settle(1)
        stack.register("bread", name: "Completed: Buy bread")

        #expect(!stack.manager.canRedo)
        #expect(stack.registrar.reverse("milk'", isRedo: true) == .notNext)
        await stack.settle(2)
        #expect(stack.reverted == ["milk"])
        #expect(stack.manager.undoActionName == "Completed: Buy bread")
    }

    /// After a sign-out or an account switch neither the stack nor the caller may write.
    @Test func closedRepositoryIgnoresTheTap() async {
        let stack = Stack()
        stack.register("milk", name: "Completed: Buy milk")
        #expect(stack.registrar.isActive)
        stack.scope.invalidate()

        #expect(!stack.registrar.isActive)
        #expect(stack.registrar.reverse("milk", isRedo: false) == .ignored)
        await stack.settle(1)
        #expect(stack.reverted.isEmpty)
    }

    @Test func withdrawnStepIsNotReversed() async {
        let stack = Stack()
        stack.register("kept", name: "Kept")
        stack.register("secret", name: "Secret")
        stack.registrar.withdraw("secret")

        #expect(stack.registrar.reverse("secret", isRedo: false) == .notNext)
        await stack.settle(1)
        #expect(stack.reverted.isEmpty)
        #expect(stack.manager.undoActionName == "Kept")
    }
}
