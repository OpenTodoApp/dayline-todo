#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The shell's commands, for its lists (``WideTaskListActions``), its inspector
/// (``TaskDetailCloser``) and the menu bar (``PadWindowCommands``).
///
/// The shell keeps one for the window's life, so rows, lists and menus hold the same reference
/// and redraw only when what they read changes, not on every update of the shell (audit VU-2,
/// VU-3). The shell tells it what it shows (``update(_:)``, ``openTaskChanged(to:)``) and,
/// once restored, lends it its navigation (``attach(navigation:openWindow:)``).
@Observable
@MainActor
final class ShellCommands {
    /// What the commands depend on in the shell.
    struct Shown: Equatable {
        /// The navigation is restored and Settings is closed.
        var isActive = false
        /// The sidebar's layout, where the open task stands in the inspector.
        var isRegular = false
        /// Where New Task captures; `nil` where nothing can be added (a pushed detail, Trash).
        var newTaskContext: QuickAddContext?
        var supportsMultipleWindows = false
    }

    let task: OpenTaskActions
    /// The task in the inspector or on top of the list; apart from ``Shown``, because every
    /// row reads it.
    private(set) var openTask: TaskID?
    private var shown = Shown()
    private let owner: RouteOwner
    private let quickAdd: QuickAddModel
    private let searchField: SearchFieldRequest
    private let presentations: PresentationTracker
    @ObservationIgnored private var navigation: Binding<NavigationState>?
    @ObservationIgnored private var openWindow: OpenWindowAction?
    @ObservationIgnored private var sheets: ShellSheets?
    private(set) var servers: WindowServers?

    init(
        task: OpenTaskActions, owner: RouteOwner, quickAdd: QuickAddModel, searchField: SearchFieldRequest,
        presentations: PresentationTracker
    ) {
        self.task = task
        self.owner = owner
        self.quickAdd = quickAdd
        self.searchField = searchField
        self.presentations = presentations
    }

    /// The shell's navigation, once it is restored.
    func attach(
        navigation: Binding<NavigationState>, openWindow: OpenWindowAction?, sheets: ShellSheets? = nil,
        servers: WindowServers? = nil
    ) {
        self.navigation = navigation
        self.openWindow = openWindow
        self.sheets = sheets
        self.servers = servers
    }

    func update(_ shown: Shown) {
        if self.shown != shown { self.shown = shown }
    }

    func openTaskChanged(to task: TaskID?) {
        if openTask != task { openTask = task }
    }

    /// Closes the open task: the inspector closes, or the list comes back from under the
    /// pushed detail.
    private func closeOpenTask() {
        guard let navigation else { return }
        if shown.isRegular {
            inspect(nil)
        } else if navigation.wrappedValue.openTask != nil {
            let state = navigation.wrappedValue
            navigation.wrappedValue.setPath(state.path(for: state.selection).dropLast(), for: state.selection)
        }
    }

    /// Shows `task` in the inspector, or closes it with `nil`. The open task changes at once,
    /// so the list's selection doesn't fall back for a moment.
    private func inspect(_ task: TaskID?) {
        openTaskChanged(to: task)
        navigation?.wrappedValue.inspectWideTask(task)
    }
}

extension ShellCommands: TaskDetailOpener {
    /// Beside the list, or on top of the open detail, which Back returns to.
    func openTaskDetail(_ task: TaskID) {
        guard let navigation else { return }
        if shown.isRegular {
            inspect(task)
        } else {
            navigation.wrappedValue = navigation.wrappedValue.opening(.task(task))
        }
    }
}

extension ShellCommands: PadWindowCommands {
    var isCovered: Bool {
        !shown.isActive || quickAdd.isPresented || task.isCovered || presentations.isCovered
    }

    func canPerform(_ command: PadWindowCommand) -> Bool {
        guard !isCovered, navigation != nil else { return false }
        switch command {
        case .newTask: return shown.newTaskContext != nil
        case .find, .show: return true
        case .closeTask: return openTask != nil
        case .openInWindow: return shown.supportsMultipleWindows && task.continuity.model != nil
        case .combinedLists: return sheets != nil && servers?.accounts.session?.canShowCombinedLists == true
        case .customizeSidebar: return sheets != nil && SidebarPreferences.isOffered(for: servers?.enrolled ?? [])
        }
    }

    func perform(_ command: PadWindowCommand) {
        guard canPerform(command) else { return }
        switch command {
        case .newTask:
            if let context = shown.newTaskContext {
                quickAdd.present(in: context, from: QuickAddAccessoryButton.sourceID)
            }
        case .find:
            show(.search)
            searchField.request()
        case let .show(list):
            show(list)
        case .closeTask:
            closeOpenTask()
        case .openInWindow:
            if let model = task.continuity.model {
                openWindow?(id: AppWindow.task, value: TaskRef(model.taskID, owner: owner))
            }
        case .combinedLists:
            sheets?.showsCombinedLists = true
        case .customizeSidebar:
            sheets?.editsSidebar = true
        }
    }

    func closeDeletedTask() {
        closeOpenTask()
    }

    private func show(_ list: WideSidebarItem) {
        guard let navigation else { return }
        navigation.wrappedValue = navigation.wrappedValue.selectingWideSidebarItem(list)
    }
}

extension ShellCommands: WideTaskListActions {
    var keyboardReturns: Int { task.continuity.keyboardReturns }

    func open(_ task: TaskID) {
        inspect(task)
    }

    func completeOpenTask() {
        guard !isCovered else { return }
        task.toggleCompletion()
    }

    func editOpenTaskTitle() {
        guard !isCovered else { return }
        task.editTitle()
    }

    func listAppeared(with rows: [TaskID]) {
        task.handOver.listAppeared(with: rows)
    }

    func rowsChanged(to rows: [TaskID]) {
        guard let next = task.handOver.rowsChanged(to: rows) else { return }
        inspect(next)
    }

    func closeTaskDetail() {
        closeOpenTask()
    }

    func closeOpenTaskFromList() {
        perform(.closeTask)
    }
}
#endif
