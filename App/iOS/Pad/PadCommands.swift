#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A command of the menu bar that acts on the window rather than on the open task.
enum PadWindowCommand: Hashable {
    case newTask
    case find
    /// ⌘1 to ⌘5.
    case show(WideSidebarItem)
    /// Closes the task beside its list.
    case closeTask
    case openInWindow
    case combinedLists
    case customizeSidebar
}

/// The servers and workspaces the menu bar switches in a window.
@MainActor
struct WindowServers {
    let accounts: AppAccounts
    let navigation: ServerNavigation
    let workspaces: WorkspaceSwitcherModel

    var enrolled: [StoredAccount] { accounts.session?.enrolledAccounts ?? [] }
}

/// What the menu bar shows and does in the window in use: the shell (``ShellCommands``) or a
/// task's own window (``TaskWindowCommands``).
///
/// Each window keeps one for its whole life and publishes it as a focused value, so the menus
/// compare the same reference and redraw only when what they read changes. They used to get a
/// new value of closures on every update of the window, which SwiftUI can't compare (audit
/// VU-3).
@MainActor
protocol PadWindowCommands: AnyObject, Observable {
    /// The open task's actions: the Task menu.
    var task: OpenTaskActions { get }
    /// A sheet, a dialog or Quick Add covers the window, so every command is off (audit E-1).
    var isCovered: Bool { get }
    /// What the View menu switches; `nil` where the window has no lists.
    var servers: WindowServers? { get }
    /// Whether `command` can run now; its menu item is dimmed otherwise.
    func canPerform(_ command: PadWindowCommand) -> Bool
    /// Runs `command`; nothing happens when it can't run.
    func perform(_ command: PadWindowCommand)
    /// Closes the detail of a task that was deleted.
    func closeDeletedTask()
}

extension PadWindowCommands {
    /// What the Task menu shows for the open task; `nil` without one, or while something
    /// covers the window.
    var taskState: PadTaskState? { isCovered ? nil : task.state }

    func deleteOpenTask() {
        guard taskState?.canDelete == true else { return }
        task.delete { [weak self] in self?.closeDeletedTask() }
    }
}

extension FocusedValues {
    /// The commands of the window in use.
    @Entry var padWindow: (any PadWindowCommands)?
}

/// The menu bar of iPadOS, and the list of shortcuts that appears while ⌘ is held. The
/// shortcuts are the Mac's (`MacCommands`); docs/help/ipad-keyboard.md lists them.
///
/// Undo and Redo are the system's: every change is registered with the window's
/// `UndoManager` (``NativeUndoRegistrar``).
struct PadCommands: Commands {
    /// Windows and their menu bar are the iPad's. An iPhone keeps the shell's own ⌘N and ⌘Z.
    static var isAvailable: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @FocusedValue(\.padWindow) private var window
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()

        CommandGroup(replacing: .newItem) {
            PadWindowItem(Text("New Task", tableName: "Mac"), .newTask, in: window)
                .keyboardShortcut("n")

            Button {
                openWindow(id: AppWindow.main)
            } label: {
                Text("New Window", tableName: "Mac")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }

        CommandGroup(before: .sidebar) {
            PadWindowItem(Text("Find…", tableName: "Mac"), .find, in: window)
                .keyboardShortcut("f")

            PadWindowItem(Text("Inbox", tableName: "Mac"), .show(.inbox), in: window)
                .keyboardShortcut("1")
            PadWindowItem(Text("Today", tableName: "Mac"), .show(.today), in: window)
                .keyboardShortcut("2")
            PadWindowItem(Text("Upcoming", tableName: "Mac"), .show(.upcoming), in: window)
                .keyboardShortcut("3")
            PadWindowItem(Text("Completed", tableName: "Mac"), .show(.completed), in: window)
                .keyboardShortcut("4")
            PadWindowItem(Text("Projects", tableName: "Mac"), .show(.projects), in: window)
                .keyboardShortcut("5")

            Divider()

            PadWindowItem(Text("Close Task", tableName: "Pad"), .closeTask, in: window)
                .keyboardShortcut("i", modifiers: [.command, .option])

            Divider()

            PadServerItems(window: window)
        }

        CommandMenu(Text("Task", tableName: "Mac")) {
            PadTaskMenu(window: window)
        }
    }
}

/// A menu item of a window command. It is a view of its own, so SwiftUI tracks what it reads
/// of the window's commands.
private struct PadWindowItem: View {
    let title: Text
    let command: PadWindowCommand
    let window: (any PadWindowCommands)?

    init(_ title: Text, _ command: PadWindowCommand, in window: (any PadWindowCommands)?) {
        self.title = title
        self.command = command
        self.window = window
    }

    var body: some View {
        Button {
            window?.perform(command)
        } label: {
            title
        }
        .disabled(window?.canPerform(command) != true)
    }
}

/// The View menu's items for servers and workspaces: only what the account menu offers too, and
/// Customize Sidebar for every account. A view of its own, like ``PadWindowItem``.
private struct PadServerItems: View {
    let window: (any PadWindowCommands)?

    var body: some View {
        if let servers = window?.servers {
            let isCovered = window?.isCovered != false
            if servers.enrolled.count > 1 {
                Menu {
                    ServerSwitcherMenuItems(workspaces: servers.workspaces)
                        .environment(\.serverAccounts, servers.accounts)
                        .environment(\.serverNavigation, servers.navigation)
                } label: {
                    Text("Switch Server", tableName: "Servers")
                }
                .disabled(isCovered || servers.navigation.isOpeningServer)

                PadWindowItem(Text("Combined Lists", tableName: "Servers"), .combinedLists, in: window)

                let favorites = ServerFavorites.shared.rows(
                    for: SidebarPreferences.shared.favoriteAccounts(in: servers.enrolled))
                if !favorites.isEmpty {
                    Menu {
                        ForEach(favorites) { row in
                            Button {
                                servers.navigation.open(
                                    .init(project: row.ref, workspace: row.workspace), accounts: servers.accounts)
                            } label: {
                                Text(projectName: row.name)
                                Text(verbatim: row.accountName)
                            }
                        }
                    } label: {
                        Text(ServerFavoritesText.favorites)
                    }
                    .disabled(isCovered)
                }
                Divider()
            } else if servers.workspaces.isVisible {
                Menu {
                    ServerSwitcherMenuItems(workspaces: servers.workspaces)
                    WorkspaceText.managedInWebApp
                } label: {
                    Text("Workspaces", tableName: "Servers")
                }
                .disabled(isCovered)
                Divider()
            }
            if SidebarPreferences.isOffered(for: servers.enrolled) {
                PadWindowItem(CustomizeSidebarButton.title(editsProjectsTab: false), .customizeSidebar, in: window)
                Divider()
            }
        }
    }
}

/// The Task menu's items.
private struct PadTaskMenu: View {
    let window: (any PadWindowCommands)?

    var body: some View {
        let task = window?.taskState
        let actions = window?.task
        item(completeTitle(task), isEnabled: task?.canToggleCompletion) { actions?.toggleCompletion() }
            .keyboardShortcut("d", modifiers: .command)
        item(Text("Skip", tableName: "Mac"), isEnabled: task?.canSkip) { actions?.skip() }

        Divider()

        item(Text("When…", tableName: "When"), isEnabled: task?.canEdit) { actions?.schedule() }
            .keyboardShortcut("s")
        item(Text("Move to Project…", tableName: "Mac"), isEnabled: task?.canEdit) { actions?.move() }
            .keyboardShortcut("m", modifiers: [.command, .shift])
        Menu {
            ForEach(1...TaskItem.defaultPriority, id: \.self) { level in
                Toggle(
                    isOn: Binding {
                        task?.priority == level
                    } set: { _ in
                        actions?.setPriority(level)
                    }
                ) {
                    if level == TaskItem.defaultPriority {
                        Text("No Priority", tableName: "Mac")
                    } else {
                        Text("Priority \(level)", tableName: "Mac")
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(level))), modifiers: [.command, .option])
            }
        } label: {
            Text("Priority", tableName: "Mac")
        }
        .disabled(task?.canEdit != true)
        item(Text("Edit Title", tableName: "Mac"), isEnabled: task?.canEditTitle) { actions?.editTitle() }

        Divider()

        item(
            Text("Open in New Window", tableName: "Pad"),
            isEnabled: task != nil && window?.canPerform(.openInWindow) == true
        ) {
            window?.perform(.openInWindow)
        }

        Divider()

        Button(role: .destructive) {
            window?.deleteOpenTask()
        } label: {
            Text("Delete", tableName: "TaskTrees")
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(task?.canDelete != true)
    }

    private func completeTitle(_ task: PadTaskState?) -> Text {
        if task?.isSkipped == true { return Text("Undo Skip", tableName: "Mac") }
        if task?.isCompleted == true { return Text("Mark as Not Done", tableName: "Mac") }
        return Text("Complete", tableName: "Mac")
    }

    private func item(_ title: Text, isEnabled: Bool?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
        }
        .disabled(isEnabled != true)
    }
}
#endif
