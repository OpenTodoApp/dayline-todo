import Foundation
import OpenTodoModel

/// One lifetime per open repository across all of its windows. Track both undo
/// and redo targets weakly so a window can release individual steps at any time.
@MainActor
final class RepositoryUndoScope {
    private let targets = NSMapTable<AnyObject, UndoManager>.weakToWeakObjects()
    private(set) var isActive = true

    func track(_ target: AnyObject, in manager: UndoManager) {
        targets.setObject(manager, forKey: target)
    }

    func invalidate() {
        isActive = false
        for target in targets.keyEnumerator().allObjects {
            let handle = target as AnyObject
            targets.object(forKey: handle)?.removeAllActions(withTarget: handle)
        }
        targets.removeAllObjects()
    }
}

/// Registers asynchronous repository changes with the window's native UndoManager.
/// The opposite step is registered synchronously, while the manager is undoing or
/// redoing. That step waits for the inverse command ID before it can run.
@MainActor
final class NativeUndoRegistrar {
    typealias Revert = @MainActor (CommandID, _ isRedo: Bool) async -> CommandID?

    private let scope: RepositoryUndoScope

    init(scope: RepositoryUndoScope = RepositoryUndoScope()) {
        self.scope = scope
    }

    weak var undoManager: UndoManager?
    var onFailedReversal: (() -> Void)?
    private var pendingReversal: Handle?
    /// The registered steps, oldest first, each with what stands for it on the stack now, for
    /// undo or for redo: to take one off when the next one replaces it or it is withdrawn. All
    /// of them, since a step's name can have to go however old it is (issue #81).
    private var steps: [Step] = []

    private struct Step {
        let id: CommandID
        let name: String
        var handle: Handle
        /// The command that the next undo or redo of the step reverts: `id`, then each inverse.
        var current: CommandID
        /// The step is on the stack for redo.
        var isUndone = false
    }

    /// What became of a visible button's tap (``reverse(_:isRedo:)``).
    enum Reversal: Equatable {
        /// The stack reverses the step.
        case started
        /// Another reversal still runs, or the repository is closed: the tap does nothing.
        case ignored
        /// The stack would reverse something else, or there is none. The step is off it now: the
        /// caller reverts the command itself.
        case notNext
    }

    /// - Parameter replacesPrevious: The step takes in the one registered just before it
    ///   under the same `id` (completions in a row, `UndoToast.mergesPrevious`, issue
    ///   #410): that one leaves the stack, so one Undo reverts them all.
    func register(_ id: CommandID, name: String, replacesPrevious: Bool = false, revert: @escaping Revert) {
        guard scope.isActive, let undoManager else { return }
        // A new step empties the manager's redo stack.
        steps.removeAll(where: \.isUndone)
        if replacesPrevious, let latest = steps.last, latest.id == id {
            undoManager.removeAllActions(withTarget: latest.handle)
            steps.removeLast()
        }
        let handle = Handle(id)
        steps.append(Step(id: id, name: name, handle: handle, current: id))
        register(handle, name: name, isRedo: false, in: undoManager, revert: revert)
    }

    /// Takes the step registered with `id` off the stack without undoing or repeating it, so
    /// that Edit › Undo and Redo, ⌘Z and Shake to Undo neither offer nor name it: a deletion
    /// whose item was restored from the Trash (`UndoCoordinator.withdrawUndo(where:)`), or a
    /// step that a server restore took out of reach (`UndoCoordinator.followReach()`).
    func withdraw(_ id: CommandID) {
        for step in steps where step.id == id {
            undoManager?.removeAllActions(withTarget: step.handle)
        }
        steps.removeAll { $0.id == id }
    }

    /// Reverses the step whose latest command is `command`, and no other: what a visible Undo or
    /// Redo names (issue #135). Its tap can come after a newer change took the top of the stack.
    func reverse(_ command: CommandID, isRedo: Bool) -> Reversal {
        guard scope.isActive, pendingReversal == nil else { return .ignored }
        let next = isRedo ? steps.first(where: \.isUndone) : steps.last { !$0.isUndone }
        if let undoManager, let next, next.current == command,
            isRedo ? undoManager.canRedo : undoManager.canUndo,
            (isRedo ? undoManager.redoActionName : undoManager.undoActionName) == next.name
        {
            if isRedo { undoManager.redo() } else { undoManager.undo() }
            return .started
        }
        if let step = steps.first(where: { $0.current == command }) { withdraw(step.id) }
        return .notNext
    }

    /// Whether the repository is still the window's: not after a sign-out or an account switch.
    var isActive: Bool { scope.isActive }

    /// Undoes the top of the stack, as ⌘Z and Shake to Undo do.
    func undo() -> Bool {
        guard scope.isActive else { return false }
        if pendingReversal != nil { return true }
        guard let undoManager, undoManager.canUndo else { return false }
        undoManager.undo()
        return true
    }

    private func register(
        _ handle: Handle, name: String, isRedo: Bool, in undoManager: UndoManager, revert: @escaping Revert
    ) {
        scope.track(handle, in: undoManager)
        let needsGroup = undoManager.groupingLevel == 0
        let groupsByEvent = undoManager.groupsByEvent
        if needsGroup {
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
        }
        // The handler retains the target until the manager consumes or removes the step.
        undoManager.registerUndo(withTarget: handle) { [weak self, weak undoManager, handle] _ in
            MainActor.assumeIsolated {
                guard let self, self.scope.isActive, let undoManager else { return }
                let preceding = self.pendingReversal
                let next = Handle { [scope = self.scope] in
                    _ = await preceding?.commandID
                    guard let id = await handle.commandID, scope.isActive else { return nil }
                    return await revert(id, isRedo)
                }
                self.pendingReversal = next
                self.register(next, name: name, isRedo: !isRedo, in: undoManager, revert: revert)
                if let index = self.steps.firstIndex(where: { $0.handle === handle }) {
                    self.steps[index].handle = next
                    self.steps[index].isUndone = !isRedo
                }
                Task { [weak self, weak undoManager] in
                    if let inverse = await next.commandID {
                        if let self, let index = self.steps.firstIndex(where: { $0.handle === next }) {
                            self.steps[index].current = inverse
                        }
                    } else {
                        undoManager?.removeAllActions(withTarget: next)
                        self?.steps.removeAll { $0.handle === next }
                        self?.onFailedReversal?()
                    }
                    if self?.pendingReversal === next { self?.pendingReversal = nil }
                }
            }
        }
        undoManager.setActionName(name)
        if needsGroup {
            undoManager.endUndoGrouping()
            undoManager.groupsByEvent = groupsByEvent
        }
    }

    private final class Handle: Sendable {
        private let task: Task<CommandID?, Never>

        init(_ id: CommandID) {
            task = Task { id }
        }

        init(_ operation: @escaping @MainActor @Sendable () async -> CommandID?) {
            task = Task { await operation() }
        }

        var commandID: CommandID? {
            get async { await task.value }
        }
    }
}
