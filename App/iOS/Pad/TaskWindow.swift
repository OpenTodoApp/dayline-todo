#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The IDs of the app's windows.
enum AppWindow {
    /// The shell (the same ID as on the Mac).
    static let main = "main"
    /// One task (``TaskWindow``).
    static let task = "task"
}

/// One task in a window of its own, on iPad. The system restores it after a relaunch, so it
/// opens its task only for the account that the window was opened for (issue #54).
struct TaskWindow: View {
    let ref: TaskRef?

    @Environment(\.repository) private var repository
    @Environment(\.routeOwner) private var owner
    @Environment(\.repositoryUndoScope) private var undoScope
    @Environment(\.taskEditDrafts) private var editDrafts
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    var body: some View {
        if let ref, ref.owner == owner {
            TaskWindowContent(
                taskID: ref.value, repository: repository, owner: owner, undoScope: undoScope, editDrafts: editDrafts)
        } else if owner.standsInForAccount(of: gate) {
            // No account's data is open yet, so nothing says whether the task is available.
            // What something outside the app asks for waits for the account too.
            Color.clear
        } else {
            ContentUnavailableView {
                Label {
                    Text("Task not available")
                } icon: {
                    Image(systemName: "questionmark.circle")
                }
            }
            .modifier(PassesRequestsOn(owner: owner))
            .background {
                SceneTitle(title: SceneTitle.title(ofTask: nil))
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct TaskWindowContent: View {
    let taskID: TaskID
    let owner: RouteOwner
    @State private var lists: TaskLists
    @State private var nativeUndo: NativeUndoRegistrar
    @State private var continuity: TaskDetailContinuity
    @State private var actions: OpenTaskActions
    @State private var presentations: PresentationTracker
    @State private var commands: TaskWindowCommands

    @Environment(\.undoManager) private var undoManager
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    init(
        taskID: TaskID, repository: any Repository, owner: RouteOwner, undoScope: RepositoryUndoScope?,
        editDrafts: TaskEditDraftStore?
    ) {
        self.taskID = taskID
        self.owner = owner
        _lists = State(
            initialValue: TaskLists(
                repository: repository, owner: owner, editDrafts: editDrafts,
                toastDuration: TransientUIDuration.undoForLaunch))
        _nativeUndo = State(initialValue: NativeUndoRegistrar(scope: undoScope ?? RepositoryUndoScope()))
        let continuity = TaskDetailContinuity()
        _continuity = State(initialValue: continuity)
        let actions = OpenTaskActions(continuity: continuity)
        _actions = State(initialValue: actions)
        let presentations = PresentationTracker()
        _presentations = State(initialValue: presentations)
        _commands = State(
            initialValue: TaskWindowCommands(
                task: actions, presentations: presentations, ref: TaskRef(taskID, owner: owner)))
    }

    var body: some View {
        NavigationStack {
            TaskDetailScreen(lists: lists, taskID: taskID, initialTask: nil, continuity: continuity)
                .modifier(DetailUndo(undo: lists.undo))
        }
        .writeFailureBanners(lists.undo)
        .task { await lists.runForTaskWindow() }
        .environment(\.accountFirstWeekday, lists.upcoming.firstWeekday)
        .environment(\.accountDayStartMinutes, lists.upcoming.dayStartMinutes)
        .environment(\.teamModel, lists.team)
        .ownAvatar(from: lists.team)
        .environment(\.phoneUndo, nativeUndo)
        .environment(\.closeTaskDetail, CloseTaskDetailAction(commands))
        .environment(\.openTaskDetail, OpenTaskDetailAction(commands))
        .background {
            if undoManager == nil {
                PhoneUndoWindow(registrar: nativeUndo)
                    .accessibilityHidden(true)
            }
        }
        .background {
            ShellKeyboardUndo(undo: lists.undo, quickAdd: nil, nativeUndo: nativeUndo)
        }
        .background {
            let exposure = accounts?.sceneExposure(for: lists) ?? .allowed
            SceneTitle(title: SceneTitle.title(ofTask: continuity.model?.task?.title, exposure: exposure))
                .accessibilityHidden(true)
        }
        .onChange(of: undoManager, initial: true) { _, manager in
            if let manager { nativeUndo.undoManager = manager }
        }
        .onAppear {
            lists.undo.registerSteps(with: nativeUndo)
            commands.attach(dismissWindow: dismissWindow, openWindow: openWindow)
        }
        .taskFeedback(lists)
        .openTaskSheets(actions, lists: lists)
        .taskDetailSheets(continuity, lists: lists)
        .focusedSceneValue(\.padWindow, commands)
        .modifier(PassesRequestsOn(owner: owner))
        .reviewsReminderMoves(in: lists)
        .environment(\.presentationTracker, presentations)
    }
}

/// What something outside the app asks a task window to show goes to another window: a task
/// to its own, a list and Quick Add to the shell.
private struct PassesRequestsOn: ViewModifier {
    let owner: RouteOwner
    @State private var quickAdd = QuickAddIntentBridge.shared
    @Environment(\.takesRequests) private var takesRequests
    @Environment(\.openWindow) private var openWindow
    @Environment(\.passRequestsOn) private var passRequestsOn

    func body(content: Content) -> some View {
        content
            .opensReminderTasks(open)
            .takesOpenRequests { request in
                if case let .task(id) = request {
                    open(id)
                } else {
                    AppIntentBridge.shared.request(request, owner: owner)
                    passOn()
                }
            }
            .onChange(of: quickAdd.openRequestCount, initial: true) { passQuickAddOn() }
            .onChange(of: takesRequests) { passQuickAddOn() }
    }

    /// Another window on screen takes the request; otherwise a new one does.
    private func passOn() {
        if !passRequestsOn() { openWindow(id: AppWindow.main) }
    }

    private func passQuickAddOn() {
        guard takesRequests, quickAdd.consumeOpenRequest() else { return }
        quickAdd.requestQuickAdd()
        passOn()
    }

    private func open(_ task: TaskID) {
        openWindow(id: AppWindow.task, value: TaskRef(task, owner: owner))
    }
}

/// "Open in New Window" in a task row's context menu. Only where the system has windows.
struct OpenTaskInWindowButton: View {
    let task: TaskID
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(\.openWindow) private var openWindow
    @Environment(\.routeOwner) private var owner

    var body: some View {
        if supportsMultipleWindows {
            Button {
                openWindow(id: AppWindow.task, value: TaskRef(task, owner: owner))
            } label: {
                Label {
                    Text("Open in New Window", tableName: "Pad")
                } icon: {
                    Image(systemName: "macwindow.badge.plus")
                }
            }
            .accessibilityIdentifier("row-action-open-window")
        }
    }
}
/// A task's own window's commands: the Task menu, and closing the window once its task is
/// deleted. It has no lists, so the window's other commands are off. The window keeps it for
/// its life (``PadWindowCommands``).
@Observable
@MainActor
final class TaskWindowCommands: PadWindowCommands, TaskDetailCloser, TaskDetailOpener {
    let task: OpenTaskActions
    private let presentations: PresentationTracker
    private let ref: TaskRef
    @ObservationIgnored private var dismissWindow: DismissWindowAction?
    @ObservationIgnored private var openWindow: OpenWindowAction?

    init(task: OpenTaskActions, presentations: PresentationTracker, ref: TaskRef) {
        self.task = task
        self.presentations = presentations
        self.ref = ref
    }

    func attach(dismissWindow: DismissWindowAction, openWindow: OpenWindowAction) {
        self.dismissWindow = dismissWindow
        self.openWindow = openWindow
    }

    var isCovered: Bool { task.isCovered || presentations.isCovered }
    /// Another server or workspace would close the task: the main windows switch.
    var servers: WindowServers? { nil }

    func canPerform(_ command: PadWindowCommand) -> Bool { false }

    func perform(_ command: PadWindowCommand) {}

    func closeDeletedTask() {
        closeTaskDetail()
    }

    func closeTaskDetail() {
        dismissWindow?(id: AppWindow.task, value: ref)
    }

    func openTaskDetail(_ task: TaskID) {
        openWindow?(id: AppWindow.task, value: TaskRef(task, owner: ref.owner))
    }
}
/// Names the window's scene, which the window list and the app switcher show. SwiftUI leaves a
/// scene's title empty, so every task's window looked the same (audit E-11).
struct SceneTitle: UIViewRepresentable {
    let title: String

    /// A task's window is named after its task, or "Task" until it has loaded. An encrypted
    /// title is never shown (``TaskTitlePresentation``).
    static func title(
        ofTask title: String?, exposure: AccountContentExposure = .allowed, locale: Locale = .current
    ) -> String {
        guard exposure == .allowed, let title, !title.isEmpty else { return String(localized: "Task") }
        return TaskTitlePresentation(title: title, locale: locale).text
    }

    func makeUIView(context: Context) -> SceneTitleView {
        let view = SceneTitleView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: SceneTitleView, context: Context) {
        view.title = title
    }

    /// The scene keeps its title when the window's content goes. So the view takes it back:
    /// the window list must not name a task of an account that is no longer open (issue #54).
    final class SceneTitleView: UIView {
        /// The view that names each scene, the one that came last. While the account changes,
        /// the previous content's view can still be in the window, and it leaves later.
        private static let naming = NSMapTable<UIWindowScene, SceneTitleView>.weakToWeakObjects()

        var title = "" {
            didSet { apply() }
        }
        private weak var scene: UIWindowScene?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let current = window?.windowScene
            if current !== scene { takeBack() }
            scene = current
            if let current { Self.naming.setObject(self, forKey: current) }
            apply()
        }

        private func apply() {
            guard let scene, Self.naming.object(forKey: scene) === self, scene.title != title else { return }
            scene.title = title
        }

        /// The next content names the scene, or it has no title. A scene that was
        /// disconnected keeps its title: the system can still list the window.
        private func takeBack() {
            guard let scene, Self.naming.object(forKey: scene) === self else { return }
            Self.naming.removeObject(forKey: scene)
            if scene.activationState != .unattached { scene.title = nil }
        }
    }
}
#endif
