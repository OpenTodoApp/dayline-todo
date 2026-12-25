#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// The shell's commands for its lists, its inspector and the iPad's menu bar: one reference
/// for the window's life, with methods instead of closures, so rows and menus compare it by
/// identity (audit VU-2, VU-3).
@MainActor
struct ShellCommandsTests {
    /// The shell's navigation, which it lends to its commands once restored.
    @MainActor
    private final class Shell {
        var navigation = NavigationState()
        let quickAdd: QuickAddModel
        let searchField = SearchFieldRequest()
        let commands: ShellCommands

        init() {
            quickAdd = .forApp(lists: TaskLists(repository: FixtureRepository()))
            commands = ShellCommands(
                task: OpenTaskActions(continuity: TaskDetailContinuity()), owner: .fixtures, quickAdd: quickAdd,
                searchField: searchField, presentations: PresentationTracker())
        }

        /// Restored, in the sidebar's layout unless `isRegular` is `false`.
        func restore(isRegular: Bool = true, newTaskContext: QuickAddContext? = .inbox) {
            let navigation = Binding {
                self.navigation
            } set: { navigation in
                self.navigation = navigation
            }
            commands.attach(navigation: navigation, openWindow: nil)
            commands.update(ShellCommands.Shown(isActive: true, isRegular: isRegular, newTaskContext: newTaskContext))
        }
    }

    @Test("Before the shell is restored, no command runs")
    func inactiveUntilRestored() {
        let shell = Shell()
        #expect(shell.commands.isCovered)
        #expect(!shell.commands.canPerform(.show(.inbox)))
        shell.commands.perform(.show(.inbox))
        #expect(shell.navigation.selection == .today)
    }

    @Test("A row opens its task beside the list at once, and Close Task closes it")
    func openAndClose() {
        let shell = Shell()
        shell.restore()
        #expect(!shell.commands.canPerform(.closeTask))
        shell.commands.open("task")
        // The list's selection reads it before the shell has updated.
        #expect(shell.commands.openTask == "task")
        #expect(shell.navigation.openTask == "task")
        #expect(shell.commands.canPerform(.closeTask))
        shell.commands.perform(.closeTask)
        #expect(shell.navigation.openTask == nil)
        #expect(shell.commands.openTask == nil)
    }

    /// Esc in the list (``SelectableTaskList``) runs Close Task, so it closes nothing while a
    /// sheet or Quick Add covers the window. The simulator doesn't send Esc to the list, so
    /// this runs the list's command.
    @Test("Esc in the list closes the open task as Close Task does, and not under Quick Add")
    func escapeInTheList() {
        let covered = Shell()
        covered.restore()
        covered.commands.open("task")
        covered.quickAdd.present(in: .inbox)
        covered.commands.closeOpenTaskFromList()
        #expect(covered.navigation.openTask == "task")

        let shell = Shell()
        shell.restore()
        shell.commands.open("task")
        shell.commands.closeOpenTaskFromList()
        #expect(shell.navigation.openTask == nil)
        #expect(shell.commands.openTask == nil)
    }

    @Test("In the tab bar's layout Close Task goes back from the pushed task")
    func closeInTheTabBarLayout() {
        let shell = Shell()
        shell.restore(isRegular: false)
        shell.navigation.setPath([.task("parent"), .task("subtask")], for: .today)
        shell.commands.openTaskChanged(to: shell.navigation.openTask)
        shell.commands.perform(.closeTask)
        #expect(shell.navigation.path(for: .today) == [.task("parent")])
    }

    @Test("The lists and Find… go to their list")
    func showAndFind() {
        let shell = Shell()
        shell.restore()
        shell.commands.perform(.show(.upcoming))
        #expect(shell.navigation.selection == .upcoming)
        shell.commands.perform(.find)
        #expect(shell.navigation.selection == .search)
        #expect(shell.searchField.take())
    }

    @Test("New Task opens Quick Add where the list takes new tasks")
    func newTask() {
        let shell = Shell()
        shell.restore(newTaskContext: nil)
        #expect(!shell.commands.canPerform(.newTask))
        shell.restore(newTaskContext: .inbox)
        shell.commands.perform(.newTask)
        #expect(shell.quickAdd.isPresented)
    }

    @Test("Quick Add over the window turns every command off")
    func coveredByQuickAdd() {
        let shell = Shell()
        shell.restore()
        shell.quickAdd.present(in: .inbox)
        #expect(shell.commands.isCovered)
        #expect(!shell.commands.canPerform(.find))
        shell.commands.perform(.show(.inbox))
        #expect(shell.navigation.selection == .today)
    }

    @Test("The inspector's close action is the same value on every update of the window")
    func closeActionCompares() {
        let shell = Shell()
        shell.restore()
        let other = Shell()
        #expect(CloseTaskDetailAction(shell.commands) == CloseTaskDetailAction(shell.commands))
        #expect(CloseTaskDetailAction(shell.commands) != CloseTaskDetailAction(other.commands))
        shell.commands.open("task")
        CloseTaskDetailAction(shell.commands)()
        #expect(shell.navigation.openTask == nil)
    }

    @Test("Combined Lists and Customize Sidebar need an account, and Combined Lists a second one")
    func serverCommandsWithoutAnAccount() {
        let shell = Shell()
        let sheets = ShellSheets()
        let lists = TaskLists(repository: FixtureRepository())
        let servers = WindowServers(
            accounts: .make(.fixtures), navigation: ServerNavigation(), workspaces: lists.workspaces)
        shell.commands.attach(
            navigation: Binding { shell.navigation } set: { shell.navigation = $0 }, openWindow: nil,
            sheets: sheets, servers: servers)
        shell.commands.update(ShellCommands.Shown(isActive: true, isRegular: true, newTaskContext: .inbox))
        #expect(shell.commands.canPerform(.find))
        for command in [PadWindowCommand.combinedLists, .customizeSidebar] {
            #expect(!shell.commands.canPerform(command))
            shell.commands.perform(command)
        }
        #expect(!sheets.isPresenting)
    }

    @Test("A task's own window has the Task menu and none of the lists' commands")
    func taskWindow() {
        let commands = TaskWindowCommands(
            task: OpenTaskActions(continuity: TaskDetailContinuity()), presentations: PresentationTracker(),
            ref: TaskRef("task", owner: .fixtures))
        #expect(!commands.isCovered)
        #expect(!commands.canPerform(.newTask))
        #expect(!commands.canPerform(.find))
        #expect(!commands.canPerform(.closeTask))
        #expect(!commands.canPerform(.openInWindow))
        #expect(!commands.canPerform(.combinedLists))
        #expect(!commands.canPerform(.customizeSidebar))
        #expect(commands.servers == nil)
    }
}
#endif
