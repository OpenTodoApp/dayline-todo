#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The menu bar's commands for one window (``MacCommands``). Each window keeps one and
/// publishes it (`focusedSceneValue`), so the commands act on the key window's selection.
///
/// A reference, not a value of closures: a focused value is compared on every update of the
/// window, and closures can't be compared, so every menu was built again each time. The
/// menus read ``menu``, which changes only when what they show changes, and a command runs
/// through ``run(_:)``, which hands it to the window. The window works the command out from
/// its state at that moment, so nothing the menus hold goes stale.
@MainActor
@Observable
final class MacWindowCommands {
    /// What the menus show, and which of their items are enabled.
    private(set) var menu = MacWindowMenu()
    /// Edit › Undo and Edit › Redo of the window (``MacUndoMenuItems``); `nil` once the
    /// window closed.
    private(set) var undo: MacUndoMenu?
    /// Runs a command in the window; `nil` once the window closed, so a closed window's
    /// commands keep nothing of it alive.
    @ObservationIgnored private var perform: (@MainActor (MacWindowCommand) -> Void)?
    /// The selected tasks as text for the Services menu (``MacServices``); `nil` once the
    /// window closed.
    @ObservationIgnored private var selectionText: (@MainActor () -> String?)?

    init(undo: MacUndoMenu) {
        self.undo = undo
    }

    /// The window's state changed: the menus are told only when what they show differs,
    /// and later commands go to `perform`. `undo` connects Edit › Undo again after
    /// ``detach()``.
    func update(
        _ menu: MacWindowMenu, undo: MacUndoMenu? = nil, perform: @escaping @MainActor (MacWindowCommand) -> Void
    ) {
        self.perform = perform
        if let undo, self.undo !== undo { self.undo = undo }
        if self.menu != menu { self.menu = menu }
    }

    /// Runs `command` in the window, unless the menus show it dimmed.
    func run(_ command: MacWindowCommand) {
        guard menu.allows(command) else { return }
        perform?(command)
    }

    /// What Services sends from this window is worked out by `text` when it is asked for
    /// (audit F-20).
    func provideServicesText(_ text: @escaping @MainActor () -> String?) {
        selectionText = text
    }

    /// The selected tasks as text for the Services menu, worked out now; `nil` without any.
    func servicesText() -> String? {
        selectionText?()
    }

    /// The window closed: its commands are dimmed and do nothing.
    func detach() {
        perform = nil
        selectionText = nil
        undo = nil
        menu = MacWindowMenu()
    }
}

/// A command of the menu bar for the key window (``MacWindowCommands``).
enum MacWindowCommand: Hashable {
    /// File › New Task: Quick Add in the current context.
    case newTask
    /// File › New Task with Ramble….
    case newTaskWithRamble
    /// File › New Project… (issue #320).
    case newProject
    /// File › Labels…: the labels sheet (issue #320).
    case manageLabels
    /// File › Add Server…: the sign-in to a further server.
    case addServer
    /// Edit › Find….
    case focusSearch
    /// Edit › Command Palette….
    case commandPalette
    /// View › Inbox, Today, Upcoming, Completed, Projects, Assigned to me, Filters & Labels,
    /// Reporting and Trash.
    case show(SidebarItem)
    /// View › Show Completed of the selected project (#168).
    case toggleShowsCompleted
    /// File › Print… (⌘P): the list the window shows (audit F-20).
    case print
    /// View › Show Inspector or Hide Inspector.
    case toggleInspector
    /// View › Customize Sidebar…, also while the sidebar is hidden and with one account.
    case customizeSidebar
    /// Task › Retry Sync.
    case retrySync
    /// The Task menu, on the selection.
    case task(MacTaskCommand)
    /// The Project menu, on the project selected in the sidebar.
    case project(MacProjectCommand)
    /// View › Switch Server, Combined Lists and Favorites, with several servers (issue #57).
    case server(MacServerCommand)
    /// View › Workspaces, with one server that has several (issue #57).
    case openWorkspace(WorkspaceID, owner: RouteOwner)
}

/// The Task menu's commands on the selected tasks (``MacSelectionCommands``).
enum MacTaskCommand: Hashable {
    case toggleCompletion
    case skip
    case editTitle
    case reorder(ManualOrder.Step)
    case schedule(ScheduleOption)
    case applyWhen(WhenChoice)
    case pickDate
    /// Into the project as the menu or the palette showed it.
    case move(ShownProject?)
    case pickProject
    case setPriority(Int)
    case delete
}

/// The Project menu's commands on the selected project (``MacProjectCommands``).
enum MacProjectCommand: Hashable {
    case edit
    case newSubproject
    case sections
    case toggleFavorite
    case move(ManualOrder.Step)
    case archive
    case restore
    case delete
}

/// What the menu bar shows for the key window. An item whose command ``allows(_:)`` refuses
/// is dimmed (or hidden, for features that don't exist yet).
struct MacWindowMenu: Equatable {
    /// File › New Task.
    var offersNewTask = false
    /// File › New Task with Ramble…, only while Ramble is available.
    var offersRamble = false
    /// File › Add Server…: not on the demo data, and not while the account list can't be changed.
    var offersAddServer = false
    /// View › Customize Sidebar…: an account is signed in.
    var offersSidebarEditor = false
    /// View › Assigned to me: a project is shared, as for its row in the sidebar.
    var offersAssignedToMe = false
    /// Quick Add or one of the window's sheets is in front of the list: the commands on the
    /// window's content are dimmed (audit F-12).
    var isCovered = false
    /// View › Show Completed of the selected project (#168); `nil` (dimmed) without a project.
    var showsCompleted: Bool?
    var isInspectorShown = false
    /// The list has an inspector: not the Trash or the project overview (audit F-10).
    var offersInspector = false
    /// File › Print…: the list has tasks to print, not Reporting, the project overview or the
    /// Trash (``MacListPrintout``).
    var canPrint = false
    /// The Task menu; `nil` without a selection, and under a sheet.
    var selection: MacSelectionMenu?
    /// The Project menu; `nil` without a selected project, and under a sheet.
    var project: MacProjectMenu?
    /// Changes failed to sync.
    var canRetrySync = false
    /// The signed-in servers; `nil` (no items at all) with fewer than two.
    var servers: MacServerMenu?
    /// The workspaces of the only server; `nil` (no item at all) with fewer than two, and with
    /// several servers.
    var workspaces: MacWorkspaceMenu?

    /// Whether `command` can run now.
    func allows(_ command: MacWindowCommand) -> Bool {
        switch command {
        case .newTask: offersNewTask && !isCovered
        case .newTaskWithRamble: offersRamble && !isCovered
        case .addServer: offersAddServer && !isCovered
        case .customizeSidebar: offersSidebarEditor && !isCovered
        case .show(.assigned): offersAssignedToMe && !isCovered
        case .newProject, .manageLabels, .focusSearch, .commandPalette, .show: !isCovered
        case .toggleShowsCompleted: showsCompleted != nil && !isCovered
        case .toggleInspector: offersInspector && !isCovered
        case .print: canPrint && !isCovered
        case .retrySync: canRetrySync
        case let .task(command): selection?.allows(command) ?? false
        case let .project(command): project?.allows(command) ?? false
        case let .server(command): !isCovered && servers?.allows(command) == true
        case let .openWorkspace(id, owner): !isCovered && workspaces?.allows(id, of: owner) == true
        }
    }
}

/// The Task menu's state for the selection: what ``MacSelectionCommands`` offers, without its
/// actions.
struct MacSelectionMenu: Equatable {
    var isCompleted: Bool
    var isSkipped: Bool
    var canToggleCompletion: Bool
    var canSkip: Bool
    var canEditTitle: Bool
    var canMoveUp: Bool
    var canMoveDown: Bool
    /// One task's Schedule items.
    var offersSchedule: Bool
    /// Several tasks' Schedule items: the When picker's quick choices.
    var offersWhenChoices: Bool
    var canPickDate: Bool
    var sharedProject: SharedValue<ProjectID?>?
    var projectOptions: [ProjectRow]
    var priority: Int?
    var canDelete: Bool

    init(
        isCompleted: Bool, isSkipped: Bool, canToggleCompletion: Bool, canSkip: Bool, canEditTitle: Bool,
        canMoveUp: Bool, canMoveDown: Bool, offersSchedule: Bool, offersWhenChoices: Bool, canPickDate: Bool,
        sharedProject: SharedValue<ProjectID?>?, projectOptions: [ProjectRow], priority: Int?, canDelete: Bool
    ) {
        self.isCompleted = isCompleted
        self.isSkipped = isSkipped
        self.canToggleCompletion = canToggleCompletion
        self.canSkip = canSkip
        self.canEditTitle = canEditTitle
        self.canMoveUp = canMoveUp
        self.canMoveDown = canMoveDown
        self.offersSchedule = offersSchedule
        self.offersWhenChoices = offersWhenChoices
        self.canPickDate = canPickDate
        self.sharedProject = sharedProject
        self.projectOptions = projectOptions
        self.priority = priority
        self.canDelete = canDelete
    }

    /// What `commands` offers.
    init(_ commands: MacSelectionCommands) {
        self.init(
            isCompleted: commands.isCompleted, isSkipped: commands.isSkipped,
            canToggleCompletion: commands.canToggleCompletion, canSkip: commands.skip != nil,
            canEditTitle: commands.editTitle != nil, canMoveUp: commands.reorder?.canMoveUp == true,
            canMoveDown: commands.reorder?.canMoveDown == true, offersSchedule: commands.schedule != nil,
            offersWhenChoices: commands.applyWhen != nil, canPickDate: commands.pickDate != nil,
            sharedProject: commands.sharedProject, projectOptions: commands.projectOptions,
            priority: commands.priority, canDelete: commands.delete != nil)
    }

    func allows(_ command: MacTaskCommand) -> Bool {
        switch command {
        case .toggleCompletion: canToggleCompletion
        case .skip: canSkip
        case .editTitle: canEditTitle
        case .reorder(.up): canMoveUp
        case .reorder(.down): canMoveDown
        case .reorder: false
        case .schedule: offersSchedule
        case .applyWhen: offersWhenChoices
        case .pickDate: canPickDate
        case .move, .pickProject, .setPriority: true
        case .delete: canDelete
        }
    }
}

/// The Project menu's state for the selected project: what ``MacProjectCommands`` offers.
struct MacProjectMenu: Equatable {
    var canEdit = false
    var canAddSubproject = false
    var canEditSections = false
    var canToggleFavorite = false
    var isFavorite = false
    var canMove = false
    var canArchive = false
    var canRestore = false
    var canDelete = false

    init() {}

    /// What `commands` offers.
    init(_ commands: MacProjectCommands) {
        canEdit = commands.edit != nil
        canAddSubproject = commands.newSubproject != nil
        canEditSections = commands.sections != nil
        canToggleFavorite = commands.toggleFavorite != nil
        isFavorite = commands.isFavorite
        canMove = commands.move != nil
        canArchive = commands.archive != nil
        canRestore = commands.restore != nil
        canDelete = commands.delete != nil
    }

    func allows(_ command: MacProjectCommand) -> Bool {
        switch command {
        case .edit: canEdit
        case .newSubproject: canAddSubproject
        case .sections: canEditSections
        case .toggleFavorite: canToggleFavorite
        case .move: canMove
        case .archive: canArchive
        case .restore: canRestore
        case .delete: canDelete
        }
    }
}

/// The Task menu's and the context menu's actions on the selection: one task, or several
/// selected with Shift- and Command-click (issue #194). With several, each action applies
/// to all of them as one Edit › Undo step (``TaskLists/completeAll(_:)`` and the other bulk
/// actions); the single-task commands (Skip, Edit Title, Pick Date…) are `nil` there.
struct MacSelectionCommands {
    /// Every task is completed: Complete reads Mark as Not Done.
    var isCompleted: Bool
    /// Every task is a skipped occurrence record (Search, issue #417): it reads Undo Skip.
    var isSkipped = false
    /// Complete (or Mark as Not Done) can be done; `false` disables it.
    var canToggleCompletion = true
    /// The project every task is in, for the check mark in Move to Project; `nil` when
    /// they are in different projects.
    var sharedProject: SharedValue<ProjectID?>?
    /// Where the task can be moved, in display order: not to a project the user may only
    /// view (``TaskLists/moveTargets``).
    var projectOptions: [ProjectRow]
    var toggleCompletion: () -> Void
    /// Skips the current occurrence of a repeating task (issue #221); `nil` for a task
    /// without one, and for several tasks.
    var skip: (() -> Void)?
    /// `nil` for several tasks.
    var editTitle: (() -> Void)?
    /// Task › Move Up and Move Down (⌥⌘↑ and ⌥⌘↓), where the list is ordered by hand (issue
    /// #390). Set for the Task menu's one task only: working it out reads the whole list,
    /// which is too much for every row (``TaskReorderActions/mac(_:in:projectRows:lists:)``).
    var reorder: TaskReorderActions?
    /// One task's Schedule items (Today, Tomorrow, Next Week, No Date); `nil` for several,
    /// which get ``applyWhen``.
    var schedule: ((ScheduleOption) -> Void)?
    /// Several tasks' Schedule items: the When picker's quick choices and No Date, for the
    /// open tasks; `nil` for one task, or when none is open.
    var applyWhen: ((WhenChoice) -> Void)?
    /// Schedule › Pick Date…: the inspector with its When popover open; `nil` for several.
    var pickDate: (() -> Void)?
    var move: (ShownProject?) -> Void
    /// Move to Project… (⇧⌘M): the sheet to pick the project with the keyboard.
    var pickProject: () -> Void
    /// The priority every task has: 1 (highest) to 4 (none); `nil` when they differ.
    var priority: Int?
    /// Task › Priority (⌥⌘1–⌥⌘4): sets the priority of the selection, one undo step.
    var setPriority: (Int) -> Void
    /// Task › Delete (⌘⌫) and the context menu's Delete: each task with its subtree, no
    /// confirmation, one undo step (issue #148). `nil` (disabled) when no task can be
    /// deleted here, and in the Task menu while a text field has the insertion point or a
    /// sheet is open, so ⌘⌫ still deletes text there (issue #422).
    var delete: (() -> Void)?

    /// The project the check mark in Move to Project is on, if any: `.some(nil)` is No
    /// Project.
    func isCurrentProject(_ projectID: ProjectID?) -> Bool {
        sharedProject.map { $0.value == projectID } ?? false
    }

    /// Runs the Task menu's `command`, if offered.
    @MainActor
    func run(_ command: MacTaskCommand) {
        switch command {
        case .toggleCompletion: toggleCompletion()
        case .skip: skip?()
        case .editTitle: editTitle?()
        case let .reorder(step): reorder?.move(step)
        case let .schedule(option): schedule?(option)
        case let .applyWhen(choice): applyWhen?(choice)
        case .pickDate: pickDate?()
        case let .move(target): move(target)
        case .pickProject: pickProject()
        case let .setPriority(level): setPriority(level)
        case .delete: delete?()
        }
    }
}

/// The Project menu's actions on the project selected in the sidebar: those of its context
/// menu there (``StructureProjectMenu``). One that the user's role or the project's state does
/// not allow is `nil`, and its item is dimmed.
struct MacProjectCommands {
    var edit: (() -> Void)?
    var newSubproject: (() -> Void)?
    var sections: (() -> Void)?
    /// The project is a favorite: Add to Favorites reads Remove from Favorites.
    var isFavorite = false
    /// Adds the project to the favorites or removes it (``ProjectPin``).
    var toggleFavorite: (() -> Void)?
    var move: ((ManualOrder.Step) -> Void)?
    var archive: (() -> Void)?
    /// An archived project's only action.
    var restore: (() -> Void)?
    var delete: (() -> Void)?

    /// Runs the Project menu's `command`, if offered.
    @MainActor
    func run(_ command: MacProjectCommand) {
        switch command {
        case .edit: edit?()
        case .newSubproject: newSubproject?()
        case .sections: sections?()
        case .toggleFavorite: toggleFavorite?()
        case let .move(step): move?(step)
        case .archive: archive?()
        case .restore: restore?()
        case .delete: delete?()
        }
    }
}

extension MacSelectionCommands {
    /// The Task menu's items for `menu`: each runs its command in `window`, and one the
    /// selection doesn't allow is `nil` (dimmed).
    @MainActor
    init(menu: MacSelectionMenu, window: MacWindowCommands) {
        let run: @MainActor (MacTaskCommand) -> Void = { window.run(.task($0)) }
        self.init(
            isCompleted: menu.isCompleted, isSkipped: menu.isSkipped, canToggleCompletion: menu.canToggleCompletion,
            sharedProject: menu.sharedProject, projectOptions: menu.projectOptions,
            toggleCompletion: { run(.toggleCompletion) },
            skip: menu.canSkip ? { run(.skip) } : nil,
            editTitle: menu.canEditTitle ? { run(.editTitle) } : nil,
            reorder: .window(window, canMoveUp: menu.canMoveUp, canMoveDown: menu.canMoveDown),
            schedule: menu.offersSchedule ? { run(.schedule($0)) } : nil,
            applyWhen: menu.offersWhenChoices ? { run(.applyWhen($0)) } : nil,
            pickDate: menu.canPickDate ? { run(.pickDate) } : nil,
            move: { run(.move($0)) },
            pickProject: { run(.pickProject) },
            priority: menu.priority,
            setPriority: { run(.setPriority($0)) },
            delete: menu.canDelete ? { run(.delete) } : nil)
    }
}

extension MacProjectCommands {
    /// The Project menu's items for `menu`: each runs its command through `run`.
    @MainActor
    init(menu: MacProjectMenu, run: @escaping @MainActor (MacProjectCommand) -> Void) {
        self.init(
            edit: menu.canEdit ? { run(.edit) } : nil,
            newSubproject: menu.canAddSubproject ? { run(.newSubproject) } : nil,
            sections: menu.canEditSections ? { run(.sections) } : nil,
            isFavorite: menu.isFavorite,
            toggleFavorite: menu.canToggleFavorite ? { run(.toggleFavorite) } : nil,
            move: menu.canMove ? { run(.move($0)) } : nil,
            archive: menu.canArchive ? { run(.archive) } : nil,
            restore: menu.canRestore ? { run(.restore) } : nil,
            delete: menu.canDelete ? { run(.delete) } : nil)
    }
}

extension FocusedValues {
    /// The key window's commands: one reference per window (``MacWindowCommands``).
    @Entry var macWindow: MacWindowCommands?
}

/// The Mac menu bar (docs/design.md, "Platform layouts › Mac": every command is in the
/// menu bar with its shortcut).
///
/// - File: New Task ⌘N (Quick Entry when no task window is in front), New Task with Ramble… ⌥⌘N
///   (only while Ramble is available), New Window ⇧⌘N, Quick Entry (the floating
///   panel, ``QuickEntryController``) and Show Quick Entry in Menu Bar (off by default).
///   New Project… and Labels… (issue #320) add a project and open the labels sheet, and Add
///   Server… signs in to a further server.
///   Page Setup… ⇧⌘P and Print… ⌘P print the window's list (``MacListPrinter``, audit F-20).
/// - Edit: Undo ⌘Z and Redo ⇧⌘Z name the action ("Undo Complete"): every command is
///   registered with the window's `UndoManager` (``MacUndoRegistrar``), and the two
///   items take their titles from ``MacUndoMenu`` and act on the undo stack they name:
///   the window's task changes, or the typing of the text field with the keyboard,
///   whichever is newer (issue #403). In a window without tasks, such as the sign-in form
///   or Help, they undo typing (``MacUndoMenuItems``). Find… ⌘F focuses the toolbar's
///   search field, and Command Palette… ⌘K opens ``MacCommandPalette``. The system's
///   Copy ⌘C and Delete act on the selected tasks while the list has the keyboard.
/// - View: every list of the sidebar, also while it is hidden: Inbox ⌘1, Today ⌘2, Upcoming ⌘3,
///   Completed ⌘4 and Projects ⌘5, as on the iPad, then Assigned to me (only while a project is
///   shared), Filters & Labels, Reporting and Trash. With several servers Switch Server,
///   Combined Lists and Favorites (``MacServerMenuItems``), with several workspaces on the only
///   server Workspaces (``MacWorkspaceMenuItems``), Show Completed ⇧⌘H (the selected project's
///   completed tasks, #168; dimmed without a project), Show/Hide Inspector ⌥⌘I, the system's
///   sidebar toggle and Customize Sidebar… (``SidebarEditor``).
/// - Task: Complete ⌘↩ (or Mark as Not Done), Skip (a repeating task's current
///   occurrence, issue #221; also in the context menu), When… ⌘S (the When popover, WP-37b),
///   Schedule, Move to Project… ⇧⌘M (a sheet that works with the keyboard only),
///   Priority › Priority 1–3 and No Priority ⌥⌘1–⌥⌘4 (owner decision Q7, #116), Move Up
///   ⌥⌘↑ and Move Down ⌥⌘↓, Edit Title, Delete ⌘⌫ (with its subtree, issue #148; wherever
///   the keyboard focus is in the window, except in a text field, issue #422), Retry Sync.
///   None of them reaches the selection while Quick Add, a sheet or a popover is in front of
///   the list. The context menu keeps Move to Project as a submenu;
///   docs/help/mac-commands.md lists every command.
/// - Project: the selected project's context menu (``MacProjectCommands``), with Add to
///   Favorites where several servers are signed in. No shortcuts.
///
/// Several tasks (issue #194): Shift-click and Command-click select several rows, ⌘A
/// selects every row and Esc clears the selection. Complete, When…, Schedule, Move to
/// Project…, Priority and Delete then act on all of them, each as one Edit › Undo step;
/// Skip and Edit Title are for one task.
///
/// Space (complete) and Return (edit the title) act on the selected row while the task
/// list has focus; they are list keys rather than menu shortcuts, so they never take
/// a space or a Return away from a text field.
struct MacCommands: Commands {
    @FocusedValue(\.macWindow) private var window
    @Environment(\.openWindow) private var openWindow
    /// Quick Entry (WP-43). Created with the menus, at launch, so its optional menu bar
    /// item appears before any window does.
    private let quickEntry = QuickEntryController.shared
    @AppStorage(QuickEntryMenuBarItem.defaultsKey) private var showsQuickEntryInMenuBar = false

    var body: some Commands {
        SidebarCommands()

        CommandGroup(replacing: .newItem) {
            Button {
                // Without a task window in front (all are closed, or Help is), the task is
                // captured in Quick Entry.
                if let window {
                    window.run(.newTask)
                } else {
                    quickEntry.show(from: .menu)
                }
            } label: {
                Text("New Task", tableName: "Mac")
            }
            .keyboardShortcut("n")
            .disabled(window.map { !$0.menu.allows(.newTask) } ?? false)

            if window?.menu.offersRamble == true {
                Button {
                    window?.run(.newTaskWithRamble)
                } label: {
                    Text("New Task with Ramble…", tableName: "Mac")
                }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!allows(.newTaskWithRamble))
            }

            Button {
                openWindow(id: MacWindow.id)
            } label: {
                Text("New Window", tableName: "Mac")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Divider()

            // Managing projects and labels (issue #320). No shortcut: ⌘N, ⌥⌘N and ⇧⌘N
            // are taken.
            Button {
                window?.run(.newProject)
            } label: {
                Text("New Project…", tableName: "Structure")
            }
            .disabled(!allows(.newProject))

            Button {
                window?.run(.manageLabels)
            } label: {
                Text("Labels…", tableName: "Structure")
            }
            .disabled(!allows(.manageLabels))

            Button {
                window?.run(.addServer)
            } label: {
                ServerText.addServer
            }
            .disabled(!allows(.addServer))

            Divider()

            Button {
                quickEntry.show(from: .menu)
            } label: {
                Text("Quick Entry", tableName: "QuickEntry")
            }

            Toggle(isOn: $showsQuickEntryInMenuBar) {
                Text("Show Quick Entry in Menu Bar", tableName: "QuickEntry")
            }

            Divider()
        }

        // File › Page Setup… and Print… (audit F-20): the list the window shows, laid out for
        // paper (``MacListPrinter``), not a picture of the window.
        CommandGroup(replacing: .printItem) {
            Button {
                NSApp.runPageLayout(nil)
            } label: {
                Text("Page Setup…", tableName: "Mac")
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])

            Button {
                window?.run(.print)
            } label: {
                Text("Print…", tableName: "Mac")
            }
            .keyboardShortcut("p")
            .disabled(!allows(.print))
        }

        CommandGroup(replacing: .undoRedo) {
            MacUndoMenuItems()
        }

        CommandGroup(before: .textEditing) {
            Button {
                window?.run(.focusSearch)
            } label: {
                Text("Find…", tableName: "Mac")
            }
            .keyboardShortcut("f")
            .disabled(!allows(.focusSearch))

            Button {
                window?.run(.commandPalette)
            } label: {
                Text("Command Palette…", tableName: "MacCommandPalette")
            }
            .keyboardShortcut("k")
            .disabled(!allows(.commandPalette))
        }

        CommandGroup(before: .sidebar) {
            showButton(.inbox, key: "1") { Text("Inbox", tableName: "Mac") }
            showButton(.today, key: "2") { Text("Today", tableName: "Mac") }
            showButton(.upcoming, key: "3") { Text("Upcoming", tableName: "Mac") }
            showButton(.completed, key: "4") { Text("Completed", tableName: "Mac") }
            showButton(.projects, key: "5") { Text("Projects", tableName: "Mac") }

            Divider()

            // The top of the sidebar with several servers (issues #57 and #61), or with several
            // workspaces on the only one.
            if let window, let servers = window.menu.servers {
                MacServerMenuItems(menu: servers, window: window)

                Divider()
            } else if let window, let workspaces = window.menu.workspaces {
                MacWorkspaceMenuItems(menu: workspaces, window: window)

                Divider()
            }

            // Keep Favorites before Filters so F in the open menu still selects Favorites
            // (also Favoriten before Filter in German).
            // The sidebar's other lists, in its order and with its names. No shortcuts.
            if window?.menu.offersAssignedToMe == true {
                showButton(.assigned) { TeamText.assignedToMe }
            }
            showButton(.filters) { FiltersText.title }
            showButton(.reporting) { ReportingText.title }
            showButton(.trash) { Text("Trash", tableName: "Trash") }

            Divider()

            // The selected project's completed tasks below its open ones (#168), as
            // Show Completed in Reminders.
            Toggle(
                isOn: Binding {
                    window?.menu.showsCompleted == true
                } set: { _ in
                    window?.run(.toggleShowsCompleted)
                }
            ) {
                Text("Show Completed", tableName: "Mac")
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(!allows(.toggleShowsCompleted))

            Divider()

            Button {
                window?.run(.toggleInspector)
            } label: {
                if window?.menu.isInspectorShown == true {
                    Text("Hide Inspector", tableName: "Mac")
                } else {
                    Text("Show Inspector", tableName: "Mac")
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            // Not where the list has no inspector, such as the Trash (audit F-10).
            .disabled(!allows(.toggleInspector))

            Divider()
        }

        // Next to the system's Show Sidebar, so that a hidden sidebar can be changed too.
        CommandGroup(after: .sidebar) {
            Button(ServerFavoritesText.customizeSidebarAction) {
                window?.run(.customizeSidebar)
            }
            .disabled(!allows(.customizeSidebar))
        }

        CommandMenu(Text("Task", tableName: "Mac")) {
            let selection = taskCommands

            Button {
                selection?.toggleCompletion()
            } label: {
                if selection?.isSkipped == true {
                    Text("Undo Skip", tableName: "Mac")
                } else if selection?.isCompleted == true {
                    Text("Mark as Not Done", tableName: "Mac")
                } else {
                    Text("Complete", tableName: "Mac")
                }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(selection?.canToggleCompletion != true)

            Button {
                selection?.skip?()
            } label: {
                Text("Skip", tableName: "Mac")
            }
            .disabled(selection?.skip == nil)

            WhenMenuButton()  // When… ⌘S (WP-37b)

            Menu {
                if let selection {
                    MacScheduleMenuItems(selection: selection)
                }
            } label: {
                Text("Schedule", tableName: "Mac")
            }
            .disabled(selection?.schedule == nil && selection?.applyWhen == nil)

            Button {
                selection?.pickProject()
            } label: {
                Text("Move to Project…", tableName: "Mac")
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(selection == nil)

            Menu {
                if let selection {
                    MacPriorityMenuItems(selection: selection)
                }
            } label: {
                Text("Priority", tableName: "Mac")
            }
            .disabled(selection == nil)

            Divider()

            Button {
                selection?.reorder?.move(.up)
            } label: {
                Text("Move Up", tableName: "Ordering")
            }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(selection?.reorder?.canMoveUp != true)

            Button {
                selection?.reorder?.move(.down)
            } label: {
                Text("Move Down", tableName: "Ordering")
            }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(selection?.reorder?.canMoveDown != true)

            Divider()

            Button {
                selection?.editTitle?()
            } label: {
                Text("Edit Title", tableName: "Mac")
            }
            .disabled(selection?.editTitle == nil)

            Button {
                selection?.delete?()
            } label: {
                Text("Delete", tableName: "TaskTrees")
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled(selection?.delete == nil)

            Divider()

            Button {
                window?.run(.retrySync)
            } label: {
                Text("Retry Sync", tableName: "Mac")
            }
            .disabled(!allows(.retrySync))
        }

        CommandMenu(Text("Project", tableName: "Mac")) {
            MacProjectMenuItems(project: projectCommands, offersFavorites: window?.menu.servers != nil)
        }
    }

    /// Whether the key window can run `command` now; `false` without a task window.
    private func allows(_ command: MacWindowCommand) -> Bool {
        window?.menu.allows(command) ?? false
    }

    /// View › Inbox to Trash (⌘1–⌘5 for the first five): the list, with the keyboard in it.
    private func showButton(_ item: SidebarItem, key: KeyEquivalent? = nil, label: () -> Text) -> some View {
        Button {
            window?.run(.show(item))
        } label: {
            label()
        }
        .keyboardShortcut(key.map { KeyboardShortcut($0) })
        .disabled(!allows(.show(item)))
    }

    /// The Task menu's items for the key window's selection; `nil` without one.
    private var taskCommands: MacSelectionCommands? {
        guard let window, let menu = window.menu.selection else { return nil }
        return MacSelectionCommands(menu: menu, window: window)
    }

    /// The Project menu's items for the key window's selected project; `nil` without one.
    private var projectCommands: MacProjectCommands? {
        guard let window, let menu = window.menu.project else { return nil }
        return MacProjectCommands(menu: menu) { window.run(.project($0)) }
    }
}

/// Edit › Undo and Redo: the key window's own (``MacWindowCommands/undo``), else the text
/// field's that has the keyboard, in a window without tasks. Without that fallback ⌘Z did
/// nothing in the sign-in form or in Help's search field. A view, so that it follows
/// ``MacUndoMenu/responder``.
struct MacUndoMenuItems: View {
    @FocusedValue(\.macWindow) private var window
    private let responder = MacUndoMenu.responder

    var body: some View {
        let undo = window?.undo?.state ?? responder.state

        Button(undo.undoTitle) { perform(.undo) }
            .keyboardShortcut("z")
            .disabled(!undo.canUndo)

        Button(undo.redoTitle) { perform(.redo) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!undo.canRedo)
    }

    private func perform(_ action: MacUndoMenuState.Action) {
        if let undo = window?.undo {
            undo.perform(action)
        } else {
            responder.perform(action)
        }
    }
}

/// The Project menu: the commands of the selected project's context menu in the sidebar,
/// dimmed where they don't apply. Restore takes Archive's place for an archived project.
private struct MacProjectMenuItems: View {
    let project: MacProjectCommands?
    /// Several servers are signed in: without them there are no favorites to add to.
    let offersFavorites: Bool

    var body: some View {
        item(Text("Edit…", tableName: "Structure"), project?.edit)
        item(Text("New Sub-project…", tableName: "Structure"), project?.newSubproject)
        item(Text("Sections…", tableName: "Structure"), project?.sections)
        Divider()
        if offersFavorites {
            item(
                Text(project?.isFavorite == true ? ServerFavoritesText.remove : ServerFavoritesText.add),
                project?.toggleFavorite)
            Divider()
        }
        item(Text("Move Up", tableName: "Structure"), project?.move.map { move in { move(.up) } })
        item(Text("Move Down", tableName: "Structure"), project?.move.map { move in { move(.down) } })
        Divider()
        if let restore = project?.restore {
            item(Text("Restore", tableName: "Structure"), restore)
        } else {
            item(Text("Archive…", tableName: "Structure"), project?.archive)
        }
        item(Text("Delete…", tableName: "Structure"), project?.delete)
    }

    private func item(_ title: Text, _ action: (() -> Void)?) -> some View {
        Button {
            action?()
        } label: {
            title
        }
        .disabled(action == nil)
    }
}

/// Schedule › Today, Tomorrow, Next Week, Pick Date…, No Date for one task. For several
/// (issue #194) the When picker's quick choices (Today, This Evening, Tomorrow, Weekend,
/// Next Week, Someday) and No Date, applied to all open tasks as one undo step. Shared by
/// the Task menu and the list's context menu.
struct MacScheduleMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        if let schedule = selection.schedule {
            Button {
                schedule(.today)
            } label: {
                Text("Today", tableName: "Mac")
            }
            Button {
                schedule(.tomorrow)
            } label: {
                Text("Tomorrow", tableName: "Mac")
            }
            Button {
                schedule(.nextWeek)
            } label: {
                Text("Next Week", tableName: "Mac")
            }
            if let pickDate = selection.pickDate {
                Button(action: pickDate) {
                    Text("Pick Date…", tableName: "Mac")
                }
            }
            Divider()
            Button {
                schedule(.noDate)
            } label: {
                Text("No Date", tableName: "Mac")
            }
        } else if let applyWhen = selection.applyWhen {
            ForEach(WhenChoice.taskQuickChoices, id: \.self) { choice in
                Button {
                    applyWhen(choice)
                } label: {
                    choice.title
                }
            }
            Divider()
            Button {
                applyWhen(.noDate)
            } label: {
                WhenChoice.noDate.title
            }
        }
    }
}

/// Priority › Priority 1, 2, 3 and No Priority on ⌥⌘1–⌥⌘4 (owner decision Q7; ⌘1–⌘3
/// switch views), the current one checked (none when the selected tasks differ). "No Priority" is priority 4: the app names
/// only levels 1 to 3 (docs/design.md, "Priority").
struct MacPriorityMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        ForEach(1...TaskItem.defaultPriority, id: \.self) { level in
            Toggle(
                isOn: Binding {
                    selection.priority == level
                } set: { _ in
                    selection.setPriority(level)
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
    }
}

/// Move to Project › No Project and every project (sub-projects indented), the
/// current one checked (none when the selected tasks are in different projects). The list's context menu; the Task menu has Move to Project…
/// (⇧⌘M, ``MacMoveToProjectSheet``) instead.
struct MacMoveMenuItems: View {
    let selection: MacSelectionCommands

    var body: some View {
        Toggle(
            isOn: Binding {
                selection.isCurrentProject(nil)
            } set: { _ in
                selection.move(nil)
            }
        ) {
            Text("No Project", tableName: "Mac")
        }
        Divider()
        // Keyed by the project as shown. That alone doesn't protect an open menu: SwiftUI can reuse an item
        // for the next owner's project. The list's context menu keeps the projects it was opened with, and a
        // move to the earlier one is refused (issue #81).
        ForEach(selection.projectOptions, id: \.shown) { row in
            Toggle(
                isOn: Binding {
                    selection.isCurrentProject(row.id)
                } set: { _ in
                    selection.move(row.shown)
                }
            ) {
                Text(verbatim: String(repeating: "    ", count: min(row.depth, 4)) + StructureNamePresentation.text(.project, row.project.name))
            }
        }
    }
}
#endif
