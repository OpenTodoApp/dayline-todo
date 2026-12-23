#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// Connects a window's `UndoManager` to repository undo (docs/architecture.md,
/// "Undo") and shows the registered actions in the Mac Edit menu.
///
/// Every command the window's ``UndoCoordinator`` stores is registered here with its
/// action name, and ``menu`` shows that name in Edit › Undo ("Undo Complete") and
/// Edit › Redo ("Redo Complete").
/// Completions in a row are one entry (`UndoToast.mergesPrevious`, issue #410).
/// Undo reverts the command; the repository returns the inverse command's ID, and
/// reverting that ID is the redo. Because that ID only exists once the asynchronous
/// undo has finished, each step is registered through ``NativeUndoRegistrar``, and the
/// next step waits for it. Steps of one command therefore always run in order.
///
/// A step that fails is shown in the failure banner with Retry (by the coordinator),
/// and the step that would revert it is removed from the menu, so Redo never stays
/// offered for something that did not happen.
@MainActor
final class MacUndoRegistrar {
    /// The window's `UndoManager` (SwiftUI's `\.undoManager`).
    var undoManager: UndoManager? {
        get { nativeUndo.undoManager }
        set {
            nativeUndo.undoManager = newValue
            menu.undoManager = newValue
        }
    }

    let menu = MacUndoMenu()
    private let nativeUndo: NativeUndoRegistrar
    private let coordinator: UndoCoordinator

    init(coordinator: UndoCoordinator, scope: RepositoryUndoScope) {
        nativeUndo = NativeUndoRegistrar(scope: scope)
        self.coordinator = coordinator
        nativeUndo.onFailedReversal = { [weak menu] in menu?.refresh() }
        coordinator.onRevert = { action, isRedo in
            TaskActionFeedback.postReversal(of: action, isRedo: isRedo)
        }
        // A deletion whose item was restored from the Trash leaves Edit › Undo too.
        coordinator.onWithdraw = { [weak nativeUndo, weak menu] id in
            nativeUndo?.withdraw(id)
            menu?.refresh()
        }
        // Weak: the registrar holds the coordinator. A strong reference back made the two hold
        // each other, and with them the window's repository and database, after the window
        // closed or the account changed (audit VM-1).
        coordinator.onPerform = { [weak self] performed in
            self?.register(performed)
        }
    }

    /// Undo in the window's status ("Completed: Buy milk · Undo", ``MacUndoStatus``): the
    /// same step as Edit › Undo and ⌘Z, so Redo is offered afterwards. The status shows
    /// the coordinator's newest step, which is the top of the window's stack, also after
    /// a redo. Should something else sit there (its name differs), the step is reverted
    /// by its ID and taken off the stack.
    func undo(_ step: UndoToast) {
        if let undoManager, undoManager.canUndo,
            undoManager.undoActionName == MacUndoText.actionName(for: step.action)
        {
            undoManager.undo()
            return
        }
        nativeUndo.withdraw(step.id)
        menu.refresh()
        Task { [coordinator] in await coordinator.revert(step.id, action: step.action) }
    }

    /// Registers a stored command for Edit › Undo, and announces it to VoiceOver.
    func register(_ performed: UndoToast) {
        ActionAnnouncement.success(UndoActionText.announcement(for: performed.action)).post()
        nativeUndo.register(
            performed.id, name: MacUndoText.actionName(for: performed.action),
            replacesPrevious: performed.mergesPrevious
        ) { [weak coordinator] id, isRedo in
            await coordinator?.revert(id, action: performed.action, isRedo: isRedo)
        }
    }
}

/// Edit › Undo and Edit › Redo, with the action's name.
///
/// The system's Undo item, left alone, read a plain "Undo" in this SwiftUI window even
/// though the window's `UndoManager` held the named action and ⌘Z undid it. So the Edit
/// menu's undo group is replaced (``MacCommands``): its titles come from here, and its
/// buttons call ``perform(_:)``.
///
/// A window can have two undo stacks: its own manager, with the commands
/// ``MacUndoRegistrar`` registers, and the manager of the text field that has the
/// keyboard, with its typing. Each menu item names the top entry of one of them and acts
/// on that same one (issue #403: "Undo Skip" once undid the typing in Search instead,
/// because the title came from the window's stack and `undo:` went to the text field).
/// The stack with the newer top entry is the one (`UndoStackChoice`): a task change made
/// after typing is undone before the typing, and typing after a task change before that
/// change. The window's stack is undone on its manager; the text field's by sending
/// `undo:` along the responder chain, as the system's items do.
///
/// The titles are read again whenever an undo group closes, an undo or redo ran, text
/// editing began or ended, text changed, or another window became key.
///
/// A window without tasks (the sign-in form, Help, Settings) publishes no commands. There
/// the Edit menu shows ``responder``, which only has the text field's stack (``MacUndoMenuItems``).
@MainActor
@Observable
final class MacUndoMenu {
    /// Undo and Redo of the typing in whatever text field has the keyboard, for windows that
    /// keep no task changes.
    static let responder = MacUndoMenu()

    private(set) var state = MacUndoMenuState.unavailable

    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet { refresh() }
    }
    @ObservationIgnored nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
    /// Counts the changes of the two stacks, to tell which top entry is newer.
    @ObservationIgnored private var changeCount = 0
    /// When something new was last registered on a manager (by ``changeCount``).
    @ObservationIgnored private var latestRegistered: [ObjectIdentifier: Int] = [:]
    /// When a manager last undid something.
    @ObservationIgnored private var latestUndone: [ObjectIdentifier: Int] = [:]
    @ObservationIgnored private let firstResponder: @MainActor () -> NSResponder?
    @ObservationIgnored private let send: @MainActor (Selector) -> Void

    /// - Parameters:
    ///   - firstResponder: What has the keyboard.
    ///   - send: Sends an action along the responder chain.
    init(
        firstResponder: @escaping @MainActor () -> NSResponder? = { NSApp.keyWindow?.firstResponder },
        send: @escaping @MainActor (Selector) -> Void = { NSApp.sendAction($0, to: nil, from: nil) }
    ) {
        self.firstResponder = firstResponder
        self.send = send
        // Not `.NSUndoManagerCheckpoint`: reading `canRedo` posts it.
        let names: [Notification.Name] = [
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
            NSControl.textDidBeginEditingNotification,
            NSControl.textDidChangeNotification,
            NSText.didChangeNotification,
            NSControl.textDidEndEditingNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] notification in
                let sender = (notification.object as? UndoManager).map { ObjectIdentifier($0) }
                MainActor.assumeIsolated {
                    self?.noteChange(name, of: sender)
                    self?.refresh()
                }
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// The manager of the key window's first responder, when it is not the window's own:
    /// a text field's, with its typing.
    private var responderManager: UndoManager? {
        guard let manager = firstResponder()?.undoManager, manager !== undoManager else { return nil }
        return manager
    }

    /// Reads the titles again.
    func refresh() {
        let newState = MacUndoMenuState(
            window: undoManager.map { stack($0) }, responder: responderManager.map { stack($0) })
        if newState != state {
            state = newState
        }
    }

    /// Edit › Undo or Redo: acts on the stack the item names.
    func perform(_ action: MacUndoMenuState.Action) {
        // The first responder may have changed without a notification.
        refresh()
        switch action == .undo ? state.undoSource : state.redoSource {
        case .window:
            if action == .undo { undoManager?.undo() } else { undoManager?.redo() }
        case .responder:
            // As the system's menu items do.
            send(action == .undo ? Selector(("undo:")) : Selector(("redo:")))
        case nil:
            break
        }
    }

    private func stack(_ manager: UndoManager) -> MacUndoMenuState.Stack {
        let id = ObjectIdentifier(manager)
        return MacUndoMenuState.Stack(
            canUndo: manager.canUndo, undoTitle: manager.undoMenuItemTitle, registered: latestRegistered[id] ?? 0,
            canRedo: manager.canRedo, redoTitle: manager.redoMenuItemTitle, undone: latestUndone[id] ?? 0)
    }

    /// Remembers which of the two stacks changed last: a group closed outside an undo or
    /// redo is a new entry; one closed while undoing or redoing only holds the opposite step.
    /// Typing counts for the text field's stack with every change of its text, because a
    /// text view adds to its open typing entry without closing a new group.
    private func noteChange(_ name: Notification.Name, of sender: ObjectIdentifier?) {
        let managers = [undoManager, responderManager].compactMap { $0 }
        switch name {
        case NSControl.textDidChangeNotification, NSText.didChangeNotification:
            guard let typing = responderManager, !typing.isUndoing, !typing.isRedoing else { return }
            changeCount += 1
            latestRegistered[ObjectIdentifier(typing)] = changeCount
        case .NSUndoManagerDidCloseUndoGroup:
            guard let sender, let manager = managers.first(where: { ObjectIdentifier($0) == sender }),
                !manager.isUndoing, !manager.isRedoing
            else { return }
            changeCount += 1
            latestRegistered[sender] = changeCount
        case .NSUndoManagerDidUndoChange:
            guard let sender, managers.contains(where: { ObjectIdentifier($0) == sender }) else { return }
            changeCount += 1
            latestUndone[sender] = changeCount
        default:
            return
        }
        // Text fields come and go: keep only the two stacks of now.
        let current = Set(managers.map { ObjectIdentifier($0) })
        latestRegistered = latestRegistered.filter { current.contains($0.key) }
        latestUndone = latestUndone.filter { current.contains($0.key) }
    }
}

/// The titles and states of Edit › Undo and Edit › Redo.
struct MacUndoMenuState: Equatable {
    enum Action {
        case undo, redo
    }

    /// The stack a menu item acts on.
    enum Source {
        /// The window's `UndoManager`: the task changes.
        case window
        /// The first responder's own manager: typing in a text field.
        case responder
    }

    /// One undo stack as the menu needs it.
    struct Stack {
        var canUndo: Bool
        var undoTitle: String
        /// When something new was last registered on it; 0 for never (`UndoStackChoice`).
        var registered: Int
        var canRedo: Bool
        var redoTitle: String
        /// When it last undid something.
        var undone: Int
    }

    var undoTitle: String
    var canUndo: Bool
    var redoTitle: String
    var canRedo: Bool
    /// The stack Edit › Undo names and acts on; `nil` when there is nothing to undo.
    var undoSource: Source?
    /// The stack Edit › Redo names and acts on.
    var redoSource: Source?

    /// Nothing to undo or redo.
    static var unavailable: MacUndoMenuState {
        MacUndoMenuState(
            undoTitle: String(localized: "Undo", table: "Mac"),
            canUndo: false,
            redoTitle: String(localized: "Redo", table: "Mac"),
            canRedo: false
        )
    }

    /// Undo is named by the stack with the newest entry that can be undone ("Undo
    /// Complete", "Undo Typing"), Redo by the one that undid last and can redo; the
    /// window's when they are equally new (`UndoStackChoice`).
    init(window: Stack?, responder: Stack?) {
        self = .unavailable
        var stacks: [(source: Source, stack: Stack)] = []
        if let window { stacks.append((source: .window, stack: window)) }
        if let responder { stacks.append((source: .responder, stack: responder)) }
        let undo = UndoStackChoice.index(
            in: stacks.map { UndoStackChoice.Stack(canAct: $0.stack.canUndo, latest: $0.stack.registered) })
        if let undo {
            undoTitle = stacks[undo].stack.undoTitle
            canUndo = true
            undoSource = stacks[undo].source
        }
        let redo = UndoStackChoice.index(
            in: stacks.map { UndoStackChoice.Stack(canAct: $0.stack.canRedo, latest: $0.stack.undone) })
        if let redo {
            redoTitle = stacks[redo].stack.redoTitle
            canRedo = true
            redoSource = stacks[redo].source
        }
    }

    private init(undoTitle: String, canUndo: Bool, redoTitle: String, canRedo: Bool) {
        self.undoTitle = undoTitle
        self.canUndo = canUndo
        self.redoTitle = redoTitle
        self.canRedo = canRedo
    }
}

/// Undo action names for Edit › Undo and Edit › Redo.
enum MacUndoText {
    /// The name in Edit › Undo and Edit › Redo ("Undo Complete").
    static func actionName(for action: UndoAction) -> String {
        switch action {
        case .completed, .completedOccurrence: String(localized: "Complete", table: "Mac")
        case .reopened: String(localized: "Mark as Not Done", table: "Mac")
        case .skipped: String(localized: "Skip", table: "Mac")
        case .retitled: String(localized: "Title Change", table: "Mac")
        case .notesChanged: String(localized: "Notes Change", table: "Mac")
        case .dueChanged: String(localized: "Due Date Change", table: "Mac")
        case .moved: String(localized: "Move", table: "Mac")
        case .reordered: String(localized: "Reorder", table: "Ordering")
        case .timeChanged: String(localized: "Time Change", table: "Timeline")
        case .durationChanged: String(localized: "Duration Change", table: "Timeline")
        // Its own key: "Priority" is also the Task menu's submenu, and German names the
        // undo action like the other changes ("Prioritätsänderung", as "Titeländerung").
        case .priorityChanged:
            String(
                localized: "Priority Change", defaultValue: "Priority", table: "Mac",
                comment: "Edit › Undo Priority: the undo action name of a priority change.")
        case .deleted: String(localized: "Delete", table: "TaskTrees")
        case let .scheduled(choice): choice.undoActionName
        // WP-37: the task detail's edits, in its own table (shared with the iPhone).
        case .deadlineChanged: String(localized: "Deadline Change", table: "TaskDetail")
        case .labelsChanged: String(localized: "Labels Change", table: "TaskDetail")
        // Issue #312: the Repeat menu.
        case .repeatChanged: String(localized: "Repeat Change", table: "Repeat")
        case .repeatStopped: String(localized: "Stop Repeating", table: "Repeat")
        // Issue #93: the Where section and the location reminders.
        case .locationChanged: String(localized: "Location Change", table: "TaskDetail")
        case .locationRemoved: String(localized: "Remove Location", table: "TaskDetail")
        case .reminderAdded: String(localized: "Add Reminder", table: "TaskDetail")
        case .reminderChanged: String(localized: "Reminder Change", table: "TaskDetail")
        case .reminderArmedAgain: String(localized: "Arm Again", table: "TaskDetail")
        case .reminderRemoved: String(localized: "Remove Reminder", table: "TaskDetail")
        // Issue #159: comments in the inspector.
        case .commentAdded: String(localized: "Add Comment", table: "TaskDetail")
        case .commentDeleted: String(localized: "Delete Comment", table: "TaskDetail")
        case .subtaskAdded: String(localized: "Add Subtask", table: "TaskDetail")
        // Issue #11: the tasks saved from one Ramble note.
        case .tasksAdded: String(localized: "Add Tasks", table: "Ramble")
        // Several selected tasks at once (issue #194): the same names as for one task.
        case .completedTasks: String(localized: "Complete", table: "Mac")
        case .reopenedTasks: String(localized: "Mark as Not Done", table: "Mac")
        case .deletedTasks: String(localized: "Delete", table: "TaskTrees")
        // Managing projects, sections and labels (issue #320): "Undo Add Project".
        case let .structure(change): StructureText.actionName(change)
        // Archiving projects (issue #418): "Undo Archive Project".
        case .projectArchived: String(localized: "Archive Project", table: "Structure")
        case .projectRestored: String(localized: "Restore Project", table: "Structure")
        // Issue #159: the inspector's Assignee.
        case .assigneeChanged: String(localized: "Assign", table: "Teams")
        }
    }

}
#endif
