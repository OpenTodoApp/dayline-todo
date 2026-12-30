#if os(macOS)
import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// The menu bar's commands for the key window (``MacWindowCommands``): one reference per
/// window, so the menus are built again only when what they show changes, not with every
/// update of the window (no closures in focused values). Invented data only.
@Suite("Mac window commands")
@MainActor
struct MacWindowCommandsTests {
    @MainActor
    private final class Ran {
        var commands: [MacWindowCommand] = []
    }

    /// Set from Observation's change handler, which runs where the change is made: here, on
    /// the main actor.
    private final class Flag: @unchecked Sendable {
        var isSet = false
    }

    private static func commands() -> MacWindowCommands {
        MacWindowCommands(undo: MacUndoMenu(firstResponder: { nil }, send: { _ in }))
    }

    private static let shell = MacWindowMenu(
        offersNewTask: true, isInspectorShown: true, offersInspector: true, canRetrySync: false)

    @Test("The menus hear of a change only when what they show changes")
    func publishesChangesOnly() {
        let commands = Self.commands()
        commands.update(Self.shell) { _ in }
        let changed = Flag()
        withObservationTracking {
            _ = commands.menu
        } onChange: {
            changed.isSet = true
        }
        commands.update(Self.shell) { _ in }
        #expect(!changed.isSet)
        var hidden = Self.shell
        hidden.isInspectorShown = false
        commands.update(hidden) { _ in }
        #expect(changed.isSet)
        #expect(commands.menu.isInspectorShown == false)
    }

    @Test("A command runs in the window with the newest handler")
    func runs() {
        let commands = Self.commands()
        let first = Ran()
        let second = Ran()
        commands.update(Self.shell) { first.commands.append($0) }
        commands.update(Self.shell) { second.commands.append($0) }
        commands.run(.show(.today))
        commands.run(.toggleInspector)
        #expect(first.commands.isEmpty)
        #expect(second.commands == [.show(.today), .toggleInspector])
    }

    /// Audit F-10: the Trash and the project overview have no inspector.
    @Test("Show Inspector is dimmed where the window has no inspector")
    func noInspector() {
        let commands = Self.commands()
        let ran = Ran()
        var trash = Self.shell
        trash.offersInspector = false
        commands.update(trash) { ran.commands.append($0) }
        #expect(!commands.menu.allows(.toggleInspector))
        commands.run(.toggleInspector)
        #expect(ran.commands.isEmpty)
    }

    /// Audit F-12: under Quick Add or a sheet, the File and View commands don't reach the window.
    @Test("Under a sheet the File and View commands are dimmed and do nothing")
    func covered() {
        let commands = Self.commands()
        let ran = Ran()
        var covered = Self.shell
        covered.isCovered = true
        covered.showsCompleted = false
        covered.offersAssignedToMe = true
        commands.update(covered) { ran.commands.append($0) }
        let guarded: [MacWindowCommand] = [
            .newTask, .newProject, .manageLabels, .focusSearch, .commandPalette, .show(.inbox), .show(.today),
            .show(.upcoming), .show(.completed), .show(.projects), .show(.assigned), .show(.filters),
            .show(.reporting), .show(.trash), .toggleShowsCompleted, .toggleInspector,
        ]
        for command in guarded {
            #expect(!commands.menu.allows(command), "\(command)")
            commands.run(command)
        }
        #expect(ran.commands.isEmpty)

        var front = covered
        front.isCovered = false
        commands.update(front) { ran.commands.append($0) }
        for command in guarded {
            #expect(commands.menu.allows(command), "\(command)")
        }
    }

    /// With the sidebar hidden, View is the only way to its lists. Assigned to me is there only
    /// while the sidebar has it.
    @Test("Every list of the sidebar can be shown, Assigned to me only with a shared project")
    func everyList() {
        let commands = Self.commands()
        let ran = Ran()
        let always: [SidebarItem] = [
            .inbox, .today, .upcoming, .completed, .projects, .filters, .reporting, .trash,
        ]
        commands.update(Self.shell) { ran.commands.append($0) }
        for item in always + [.assigned] { commands.run(.show(item)) }
        #expect(ran.commands == always.map { .show($0) })
        #expect(!commands.menu.allows(.show(.assigned)))

        var shared = Self.shell
        shared.offersAssignedToMe = true
        commands.update(shared) { ran.commands.append($0) }
        commands.run(.show(.assigned))
        #expect(ran.commands.last == .show(.assigned))
    }

    /// Neither needs a second server, and neither depends on the sidebar being on screen.
    @Test("Add Server and Customize Sidebar run where they are offered, and never under a sheet")
    func serversAndSidebar() {
        let commands = Self.commands()
        let ran = Ran()
        let both: [MacWindowCommand] = [.addServer, .customizeSidebar]
        // The demo data: no account, so no lists of one to choose.
        commands.update(Self.shell) { ran.commands.append($0) }
        for command in both {
            #expect(!commands.menu.allows(command), "\(command)")
            commands.run(command)
        }
        #expect(ran.commands.isEmpty)

        var signedIn = Self.shell
        signedIn.offersAddServer = true
        signedIn.offersSidebarEditor = true
        #expect(signedIn.servers == nil, "One server")
        commands.update(signedIn) { ran.commands.append($0) }
        for command in both { commands.run(command) }
        #expect(ran.commands == both)

        signedIn.isCovered = true
        commands.update(signedIn) { ran.commands.append($0) }
        for command in both {
            #expect(!commands.menu.allows(command), "\(command)")
            commands.run(command)
        }
        #expect(ran.commands == both)
    }

    @Test("A closed window's commands do nothing and let go of the window")
    func detached() {
        let commands = Self.commands()
        weak var weakRan: Ran?
        do {
            let ran = Ran()
            weakRan = ran
            commands.update(Self.shell) { ran.commands.append($0) }
            commands.detach()
        }
        #expect(weakRan == nil)
        commands.run(.newTask)
        #expect(!commands.menu.allows(.newTask))
    }

    @Test("The Task menu's items act through the window, those the selection allows")
    func selection() {
        let ran = Ran()
        let menu = MacSelectionMenu(
            isCompleted: false, isSkipped: false, canToggleCompletion: true, canSkip: false, canEditTitle: true,
            canMoveUp: false, canMoveDown: true, offersSchedule: true, offersWhenChoices: false, canPickDate: true,
            sharedProject: SharedValue(nil), projectOptions: [], priority: 2, canDelete: false)
        let window = Self.commands()
        var shown = Self.shell
        shown.selection = menu
        window.update(shown) { ran.commands.append($0) }
        let items = MacSelectionCommands(menu: menu, window: window)
        #expect(items.skip == nil)
        #expect(items.delete == nil)
        #expect(items.applyWhen == nil)
        #expect(items.priority == 2)
        #expect(items.isCurrentProject(nil))
        items.toggleCompletion()
        items.editTitle?()
        items.schedule?(.tomorrow)
        items.pickDate?()
        items.reorder?.move(.down)
        items.setPriority(1)
        items.move(nil)
        #expect(
            ran.commands == [
                .task(.toggleCompletion), .task(.editTitle), .task(.schedule(.tomorrow)), .task(.pickDate),
                .task(.reorder(.down)), .task(.setPriority(1)), .task(.move(nil)),
            ])
        #expect(items.reorder?.canMoveUp == false)
        #expect(MacSelectionMenu(items) == menu)
        // Built again for the same window and selection, Move Up and Move Down compare equal.
        #expect(MacSelectionCommands(menu: menu, window: window).reorder == items.reorder)
        #expect(MacSelectionCommands(menu: menu, window: Self.commands()).reorder != items.reorder)
    }

    @Test("Task › When… is the same command for the same window and tasks")
    func whenCommand() {
        let presenter = WhenPresenter()
        let task = TaskItem(id: "task", title: "Water the herbs", createdAt: .distantPast)
        var later = task
        later.priority = 1
        #expect(WhenCommand(presenter: presenter, tasks: [task]) == WhenCommand(presenter: presenter, tasks: [task]))
        #expect(WhenCommand(presenter: presenter, tasks: [task]) != WhenCommand(presenter: presenter, tasks: [later]))
        #expect(WhenCommand(presenter: presenter, tasks: [task]) != WhenCommand(presenter: WhenPresenter(), tasks: [task]))
    }
}
#endif
