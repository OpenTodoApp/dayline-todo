#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The Mac shell (docs/design.md, "Platform layouts › Mac"): a resizable
/// three-column window. The system's floating glass sidebar (Inbox, Today, Upcoming,
/// Projects with counts) → the task list → the task in an inspector. The unified
/// toolbar has the title with a subtitle (Today: date and open count), Add, the
/// inspector toggle and the search field.
/// Every command is in the menu bar (``MacCommands``) and every core flow works with
/// the keyboard only. Each window has its own selection, search and undo history.
struct MacRootView: View {
    @Environment(\.repository) private var repository
    @Environment(\.routeOwner) private var owner
    @Environment(\.repositoryUndoScope) private var undoScope
    @Environment(\.taskEditDrafts) private var editDrafts

    // Only the scene root has a restoration store. AppKit hosts supply their own bindings.
    @SceneStorage("mac.sidebar") private var storedSidebar = ""
    @SceneStorage("mac.inspector") private var showsInspector = true
    @SceneStorage("mac.sidebarHidden") private var hidesSidebar = false

    var body: some View {
        MacShell(
            repository: repository, owner: owner, undoScope: undoScope, editDrafts: editDrafts,
            storedSidebar: $storedSidebar, showsInspector: $showsInspector, hidesSidebar: $hidesSidebar)
    }
}

/// The window group's ID, for File › New Window. Matches `WindowGroup(id:)` in
/// `OpenTodoApp`.
enum MacWindow {
    static let id = "main"
}

#if DEBUG
/// Launch argument for UI tests: start on Today with the inspector shown, whatever
/// an earlier run left behind (`-OpenTodoResetNavigation YES`). Debug builds only: a
/// release build never reads it (audit I-14).
private let resetsNavigation = UserDefaults.standard.bool(forKey: "OpenTodoResetNavigation")
#else
private let resetsNavigation = false
#endif

/// What has keyboard focus in a window. Tab moves sidebar → list → inspector.
enum MacFocus: Hashable {
    case sidebar
    case list
    case title
    case notes
    /// The inspector's "Add subtask" field (issue #408).
    case subtask
}

struct MacShell: View {
    @State private var lists: TaskLists
    @State private var undoRegistrar: MacUndoRegistrar
    /// The menu bar's commands for this window, published while it is the key window.
    @State private var commands: MacWindowCommands
    /// Filters & Labels' rows and the inspected task, for the Task menu (audit F-1).
    @State private var shownTasks = MacShownTasks()
    /// The open project's list, while a project is selected.
    @State private var project: ProjectSectionsModel?
    /// The Completed list, while it is selected (#89).
    @State private var completed: CompletedModel?
    /// The open project's completed tasks, while its Show Completed is on (#168).
    @State private var projectCompleted: CompletedModel?
    /// Every project's Show Completed switch on this Mac (View › Show Completed, #168).
    @State private var completedVisibility: CompletedVisibility

    @State private var sidebarSelection: SidebarItem? = .today
    /// The list's selection: one task, or several with Shift- and Command-click (issue #194).
    @State private var selection: Set<TaskID> = []
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var quickAdd: QuickAddModel
    @State private var ramble: RamblePresenter
    @State private var hasRestored = false
    @State private var pendingProject: ProjectID?
    /// The task something outside the lists asked for, until it has been read.
    @State private var taskOpening = MacTaskOpening()
    /// The tasks Move to Project… (⇧⌘M) is moving, while its sheet is open.
    @State private var movingTasks: MovingTasks?
    /// The tasks the command palette (⌘K) was opened for, while it is open.
    @State private var palette: MacCommandPaletteRequest?
    /// The keyboard goes to the list when the palette closes; else it stays where it was.
    @State private var paletteReturnsToList = false
    /// Managing projects, sections and labels (issue #320): the open sheet or dialog.
    @State private var structureEditor: StructureEditorRoute?
    @State private var structureDeletion: StructureDeletion?
    @State private var sectionsProject: Project?
    @State private var structureFailure: StructureFailure?
    @State private var showsLabels = false
    /// Combined Lists is open (issue #57): one sheet for the sidebar's button and the View menu.
    @State private var showsCombinedLists = false
    /// Customize Sidebar is open, from the sidebar or the View menu.
    @State private var showsSidebarEditor = false
    /// What had the keyboard when it opened, and gets it back.
    @State private var focusBeforeEditor: MacFocus?
    /// The sign-in to a further server is open, from the sidebar's header or the File menu.
    @State private var showsAddServer = false
    /// Plan Today is open (issue #45).
    @State private var isPlanningToday = false
    /// Schedule › Pick Date… asks the inspector to open its When popover (issue #318):
    /// counts up on each request.
    @State private var whenRequest = 0
    /// Asks the list to scroll the selected row into view (issue #411): counts up on each
    /// request.
    @State private var revealRequest = 0
    /// Narrow windows close the inspector first, then the sidebar (docs/design.md).
    @State private var inspectorAutoHide = ColumnAutoHide(threshold: 860)
    @State private var sidebarAutoHide = ColumnAutoHide(threshold: 640)
    /// The widths the inspector needs room among, and the widths measured during layout
    /// passes, in one box that is no observed state: a live resize measures every frame,
    /// and state written with those measurements re-evaluated the window's whole body per
    /// frame, on top of AppKit's own layout — the resize ran into the updates. The box
    /// takes the measurements silently; state learns of them only when a decision flips
    /// (``inspectorFits``, ``ColumnAutoHide``).
    @State private var measuredWidths = MeasuredColumnWidths()
    /// Whether the inspector has room beside the list, with the sidebar shown or not
    /// (``InspectorRoom/fits(sidebarShown:)``): written when a measured width flips one
    /// of the two decisions, not with every measured width.
    @State private var inspectorFits = InspectorFit()
    /// The window is narrower than where the sidebar hides on its own.
    @State private var isSidebarNarrow = false

    @Binding private var storedSidebar: String
    @Binding private var showsInspector: Bool
    /// The inspector column: ``showsInspector`` where the list offers one and it fits
    /// (``canPresentInspector``), else closed (``syncInspectorColumn()``).
    ///
    /// The inspector gets this state's own binding, not one made of closures: SwiftUI keeps
    /// the inspector's binding with the split view's columns, which can outlive the window's
    /// views, and a closure binding keeps the whole window (its lists, undo stack and
    /// repository) with them (rest of audit VM-1). Nor does it get ``showsInspector``'s:
    /// SwiftUI writes the column it closes for the Trash or the project overview into the
    /// binding it kept from the list before, and the inspector stayed closed in every list
    /// after. Only a list that offers the inspector passes the column on.
    @State private var inspectorColumn = false
    /// The user hid the sidebar: the window opens without it again (audit F-11).
    @Binding private var hidesSidebar: Bool
    /// Weekend's day for Schedule › Weekend on several tasks (``WhenPreferences``).
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    @FocusState private var focus: MacFocus?
    @FocusState private var searchFocused: Bool
    /// The search field's text, kept in step with the lists' search query.
    @State private var searchText = ""
    /// Return in the search field waits for the results, then the keyboard goes to them.
    @State private var searchHandover = MacSearchHandover()
    /// The keyboard's way to the list, until that list has it (``focusList()``).
    private var listHandover: MacListHandover { shownTasks.listHandover }
    /// The Trash is open and has read its rows.
    @State private var isTrashLoaded = false
    @Environment(\.serverAccounts) private var serverAccounts
    @Environment(\.serverNavigation) private var serverNavigation
    @Environment(\.openSettings) private var openSettings
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.calendar) private var calendar
    @Environment(\.fixedNow) private var fixedNow
    @Environment(\.locale) private var locale
    /// Key or main: Services sends this window's selection then (``MacServices``).
    @Environment(\.appearsActive) private var appearsActive

    init(
        repository: any Repository, owner: RouteOwner = .fixtures, undoScope: RepositoryUndoScope? = nil,
        editDrafts: TaskEditDraftStore? = nil,
        storedSidebar: Binding<String>, showsInspector: Binding<Bool>, hidesSidebar: Binding<Bool>
    ) {
        _storedSidebar = storedSidebar
        _showsInspector = showsInspector
        _hidesSidebar = hidesSidebar
        let lists = TaskLists(
            repository: repository, owner: owner, editDrafts: editDrafts,
            toastDuration: TransientUIDuration.undoForLaunch)
        _lists = State(initialValue: lists)
        _completedVisibility = State(initialValue: CompletedVisibility(owner: owner))
        let registrar = MacUndoRegistrar(coordinator: lists.undo, scope: undoScope ?? RepositoryUndoScope())
        _undoRegistrar = State(initialValue: registrar)
        _commands = State(initialValue: MacWindowCommands(undo: registrar.menu))
        _quickAdd = State(initialValue: .forApp(lists: lists))
        _ramble = State(initialValue: RamblePresenter(lists: lists))
    }

    /// Filters & Labels and Reporting open a task beside the list they show.
    private func showInInspector(_ id: TaskID) {
        selection = [id]
        showInspector()
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            MacSidebar(
                lists: lists, selection: sidebarBinding,
                editor: $structureEditor, deletion: $structureDeletion,
                sectionsProject: $sectionsProject, failure: $structureFailure,
                showsCombinedLists: $showsCombinedLists, actions: sidebarActions)
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        NotificationBell(lists: lists, onOpen: { handle(.task($0)) })
                    }
                }
                .focused($focus, equals: .sidebar)
                .navigationSplitViewColumnWidth(min: 180, ideal: 248, max: 340)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    scheduleWidths { $0.sidebar = Double(width) }
                }
        } detail: {
            MacTaskListColumn(
                lists: lists,
                item: sidebarSelection,
                onOpenTask: showInInspector,
                project: project,
                projectCompleted: shownProjectCompleted,
                completed: completed,
                projectOverview: ProjectOverviewScreen(
                    lists: lists, editor: $structureEditor, deletion: $structureDeletion,
                    sectionsProject: $sectionsProject, failure: $structureFailure,
                    onOpen: { openProject($0) }, focus: $focus),
                isSearching: isSearching,
                selection: $selection,
                menuTasks: menuSelection ?? [],
                focus: $focus,
                onTrashLoadedChange: { isTrashLoaded = $0 },
                shownTasks: shownTasks,
                actions: listActions,
                revealRequest: revealRequest
            )
            .accessibilityLabel(title)
            // "Completed: Buy milk" with Undo at the bottom of the window (issue #410).
            .macUndoStatus(lists.undo) { [undoRegistrar] step in undoRegistrar.undo(step) }
            .navigationTitle(windowTitle)
            .navigationSubtitle(restrictWindowTitle ? Text(verbatim: "") : subtitle)
            .inspector(isPresented: $inspectorColumn) {
                MacInspector(
                    lists: lists,
                    taskID: selectedTaskID,
                    initialTask: selectedTask,
                    selectedCount: selectedTasks.count,
                    focus: $focus,
                    whenRequest: whenRequest,
                    shownTasks: shownTasks,
                    onOpenTask: showInInspector
                )
                .inspectorColumnWidth(min: 260, ideal: 320, max: 480)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    scheduleWidths { $0.inspector = Double(width) }
                }
            }
            .toolbar { toolbar }
        }
        // Back from the sheet, the keyboard is in the list again (issue #411).
        .sheet(item: $movingTasks, onDismiss: focusList) { moving in
            MacMoveToProjectSheet(tasks: moving.tasks, projects: lists.moveTargets) { target in
                move(moving.tasks, to: target)
            }
        }
        .sheet(item: $palette) {
            if paletteReturnsToList { focusList() }
        } content: { request in
            MacCommandPalette(state: paletteState(for: request)) { command, query in
                runFromPalette(command, query: query, for: request)
            }
        }
        .sheet(item: $structureEditor) { route in
            StructureEditorSheet(route: route, structure: lists.structure)
        }
        .sheet(item: $sectionsProject) { project in
            SectionsEditorSheet(project: project, lists: lists)
        }
        .sheet(isPresented: $showsLabels) {
            LabelsManagerSheet(lists: lists)
        }
        .combinedListsSheet(isPresented: $showsCombinedLists)
        .addServerSheet(isPresented: $showsAddServer)
        .sheet(isPresented: $showsSidebarEditor, onDismiss: returnFocusAfterEditor) {
            SidebarEditor(accounts: enrolled)
        }
        .planToday(isPresented: $isPlanningToday, lists: lists, onClose: focusList)
        .structureDeletion($structureDeletion, structure: lists.structure)
        .structureFailureAlert($structureFailure)
        .tellsRefusedDrops(lists)
        // The field gets a state's own binding, not one made of closures: SwiftUI keeps the
        // search field's binding after its window closed, and a closure binding kept the
        // whole window (its lists, undo stack and repository) with it (rest of audit VM-1).
        .searchable(text: $searchText, placement: .toolbar, prompt: Text("Search", tableName: "Mac"))
        .onChange(of: searchText) { _, text in search(text) }
        .onChange(of: lists.search.query) { _, query in
            if searchText != query { searchText = query }
        }
        // The store is searched once typing pauses; Return doesn't wait (#251), and takes the
        // keyboard to the results.
        .onSubmit(of: .search, submitSearch)
        .searchFocused($searchFocused)
        .onChange(of: searchProgress) { _, progress in handOverSearch(progress) }
        .onChange(of: searchFocused) { _, isFocused in
            if isFocused { listHandover.searchFieldFocused() }
        }
        .onChange(of: focus) { _, place in askForList(listHandover.focusChanged(to: place)) }
        .background { HostWindowReader(host: listHandover.host).accessibilityHidden(true) }
        .frame(minWidth: 480, minHeight: 360)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            scheduleWidths { $0.window = Double(width) }
        }
        .onChange(of: showsInspector) { _, shown in
            syncInspectorColumn()
            if shown {
                inspectorAutoHide.columnShown()
            } else {
                returnToListAfterInspector()
            }
        }
        .onChange(of: canPresentInspector, initial: true) { syncInspectorColumn() }
        .onChange(of: inspectorColumn) { _, shown in
            // The user closed or opened the column itself; elsewhere it is SwiftUI closing it.
            guard canPresentInspector else {
                if shown { syncInspectorColumn() }
                return
            }
            if shown != showsInspector { showsInspector = shown }
        }
        .onChange(of: columnVisibility) { _, visibility in
            if visibility != .detailOnly { sidebarAutoHide.columnShown() }
            if let hidden = Self.keptSidebarHidden(visibility, isNarrow: isSidebarNarrow) { hidesSidebar = hidden }
        }
        .onAppear(perform: restoreSidebar)
        // Quick Add (WP-12): draft restore, Edit ▸ Undo Add Task, Ramble and Shortcuts.
        .quickAddHost(quickAdd, ramble: ramble)
        .taskFeedback(lists)
        .task { await lists.run() }
        .endsLaunchSignpost(when: lists.today.hasLoaded)
        // Task rows name time sectors ("This week") from the account's first day of
        // the week, `user_prefs.week_start` (issue #188).
        .environment(\.accountFirstWeekday, lists.upcoming.firstWeekday)
        // Task rows and due labels say "Today" for the account's day, which begins at
        // `user_prefs.day_start`, as the lists count it (issue #218).
        .environment(\.accountDayStartMinutes, lists.upcoming.dayStartMinutes)
        // Shared projects, viewers and assignees (issue #159).
        .environment(\.teamModel, lists.team)
        // The account's own profile picture, for Assigned to me (issue #397).
        .ownAvatar(from: lists.team)
        .onChange(of: isListLoading) { _, isLoading in
            if !isLoading { askForList(listHandover.request) }
        }
        .onChange(of: isCovered) { _, isCovered in
            let click = NSApp.currentEvent?.type
            listHandover.setCovered(isCovered, byPointer: click == .leftMouseDown || click == .leftMouseUp)
            if !isCovered { askForList(listHandover.request) }
        }
        .task(id: sidebarSelection) { await observeProject() }
        .task(id: sidebarSelection) { await observeCompleted() }
        .task(id: shownCompletedProject) { await observeProjectCompleted() }
        .onAppear(perform: restore)
        .followsServerNavigation(lists) { request in
            switch request.action {
            case .browse:
                select(request.destination)
                // Without the sidebar the keyboard would be nowhere after View › Favorites.
                if columnVisibility == .detailOnly, !isCovered { focusList() }
            case let .task(id): handle(.task(id))
            case .capture, .resumeCapture:
                select(.inbox)
                quickAdd.present(in: .inbox)
            }
        }
        .onChange(of: lists.projects.hasLoaded) { _, loaded in
            if loaded { restorePendingProject() }
        }
        // A tapped reminder notification (issue #156): the task in its list with the
        // inspector, also from the Trash and the project overview, which have none.
        .opensReminderTasks { handle(.task($0)) }
        .reviewsReminderMoves(in: lists)
        .onChange(of: undoManager, initial: true) { _, manager in
            undoRegistrar.undoManager = manager
        }
        .onChange(of: lists.undo.failure) { _, failure in
            guard let failure else { return }
            ActionAnnouncement.failure(MacWriteFailureBanner.headline(for: failure)).post()
        }
        // Open Today, Open Inbox and a task picked in Spotlight (WP-50).
        .takesOpenRequests(handle)
        // The menus hear only of what they show; a command is worked out when it runs.
        .focusedSceneValue(\.macWindow, commands)
        .onChange(of: windowMenu, initial: true) { _, menu in
            commands.update(menu, perform: perform)
            commands.provideServicesText(servicesText)
        }
        // Services (audit F-20): the selected tasks of the window that appears active.
        .onChange(of: appearsActive, initial: true) { _, active in
            MacServices.shared.window(commands, appearsActive: active)
        }
        // The calendar the Schedule commands plan with.
        .onChange(of: calendar) {
            commands.update(windowMenu, perform: perform)
        }
        .onAppear {
            commands.update(windowMenu, undo: undoRegistrar.menu, perform: perform)
        }
        // A closed window's commands keep nothing of it.
        .onDisappear {
            commands.detach()
            taskOpening.cancel()
            listHandover.end()
        }
        // Outermost, so everything above that takes a request asks it.
        .leavesRequestsWhileStandingIn()
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let newTask = newTaskAction {
            ToolbarItem(placement: .primaryAction) {
                Button(action: newTask) {
                    Label {
                        Text("New Task", tableName: "Mac")
                    } icon: {
                        Image(systemName: "plus")
                    }
                    .onAccentLabel()
                }
                .buttonStyle(.glassProminent)
                .help(Text("New Task (⌘N)", tableName: "Mac"))
                .accessibilityIdentifier("toolbar-new-task")
                // Quick Add opens as a popover from Add (docs/design.md, "Capture").
                .quickAddPopover(quickAdd)
            }
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        if offersTodayControls {
            ToolbarItem(placement: .primaryAction) {
                TodayTimelineToggle()
            }
            ToolbarItem(placement: .primaryAction) {
                PlanTodayButton { isPlanningToday = true }
                    .help(Text("Plan Today", tableName: "PlanToday"))
                    .disabled(lists.today.buckets.isEmpty)
            }
        }
        // "Show tasks assigned to others" in Today and Upcoming (issue #159, owner
        // decision Q4), while a shared project has another member.
        if offersOthersTasksMenu {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    OthersTasksToggle(team: lists.team)
                } label: {
                    Label {
                        TeamText.showOthersTasks
                    } icon: {
                        Image(systemName: "person.2")
                    }
                }
                .help(TeamText.showOthersTasks)
                .accessibilityIdentifier("toolbar-others-tasks")
            }
        }
        // Those change the list; the inspector button opens a column of the window. Without
        // the gap the system draws them all on one piece of glass. A list without controls
        // of its own already has the gap after Add.
        if offersTodayControls || offersOthersTasksMenu {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                toggleInspector()
            } label: {
                Label {
                    inspectorColumn ? Text("Hide Inspector", tableName: "Mac") : Text("Show Inspector", tableName: "Mac")
                } icon: {
                    Image(systemName: "sidebar.trailing")
                }
            }
            .help(inspectorHelp)
            .accessibilityIdentifier("toolbar-inspector")
            .disabled(!offersInspector)
        }
    }

    private var offersTodayControls: Bool { sidebarSelection == .today && !isSearching }

    private var offersOthersTasksMenu: Bool {
        guard lists.team.offersOthersTasksSwitch, !isSearching else { return false }
        return sidebarSelection == .today || sidebarSelection == .upcoming
    }

    /// The Trash and the project overview list no task to inspect; search results do.
    private var offersInspector: Bool {
        isSearching || sidebarSelection?.hasInspector != false
    }

    /// Automatic closures must leave the user's preference intact for wider windows.
    private var canPresentInspector: Bool {
        offersInspector && (columnVisibility != .detailOnly ? inspectorFits.withSidebar : inspectorFits.withoutSidebar)
    }

    private func syncInspectorColumn() {
        let shown = showsInspector && canPresentInspector
        if inspectorColumn != shown { inspectorColumn = shown }
    }

    private var inspectorHelp: Text {
        inspectorColumn
            ? Text("Hide Inspector (⌥⌘I)", tableName: "Mac")
            : Text("Show Inspector (⌥⌘I)", tableName: "Mac")
    }

    // MARK: - State

    private var isSearching: Bool { !lists.search.trimmedQuery.isEmpty }

    private var restrictWindowTitle: Bool { serverAccounts?.sceneExposure(for: lists) == .restricted }

    private var windowTitle: Text {
        if restrictWindowTitle, !isSearching, case .project = sidebarSelection {
            return Text("Project", tableName: "Mac")
        }
        return title
    }

    private var title: Text {
        if isSearching { return Text("Search", tableName: "Mac") }
        switch sidebarSelection {
        case .inbox: return Text("Inbox", tableName: "Mac")
        case .today, nil: return Text("Today", tableName: "Mac")
        case .upcoming: return Text("Upcoming", tableName: "Mac")
        case .assigned: return TeamText.assignedToMe
        case .filters: return FiltersText.title
        case .reporting: return ReportingText.title
        case .projects: return Text("Projects", tableName: "Mac")
        case let .project(id):
            return StructureNamePresentation.text(.project, lists.projects.name(for: id)).map { Text(verbatim: $0) }
                ?? Text("Project", tableName: "Mac")
        case .completed: return CompletedText.title
        case .trash: return Text("Trash", tableName: "Trash")
        }
    }

    /// Under the title, once the list has loaded: Today says the date and the open count
    /// ("Wednesday, 11 March · 7 open", docs/ux-concept.md §3.3); the other lists say
    /// the open count.
    private var subtitle: Text {
        let isLoaded: Bool
        switch sidebarSelection {
        case .today: isLoaded = lists.today.hasLoaded
        case .inbox: isLoaded = lists.inbox.hasLoaded
        case .upcoming: isLoaded = lists.upcoming.hasLoaded
        case .assigned: isLoaded = lists.assigned.hasLoaded
        case .project: isLoaded = project?.hasLoaded ?? false
        case .completed: isLoaded = completed?.hasLoaded ?? false
        case .filters, .reporting, .projects, .trash, nil: isLoaded = false
        }
        // The empty data that stands in for an account says nothing about its open tasks.
        guard isLoaded, !isSearching, !lists.owner.standsInForAccount(of: gate) else { return Text(verbatim: "") }
        // All of them, those after Show More included (#168).
        if sidebarSelection == .completed { return CompletedText.count(completed?.totalCount ?? 0) }
        if sidebarSelection == .today {
            // The account's day, which begins at its day start, as the list does (issue #218).
            let day = DayStart(minutes: lists.upcoming.dayStartMinutes).accountTime(fixedNow ?? Date(), in: calendar)
            let date = day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(locale))
            return Text("\(date) · \(lists.today.tasks.count) open", tableName: "Mac")
        }
        // A project's completed rows (Show Completed) are not open tasks.
        var openCount = visibleTasks.count
        if sidebarSelection == .inbox { openCount = lists.inbox.tasks.count }
        if sidebarSelection == .upcoming { openCount = lists.upcoming.tasks.count }
        if case .project = sidebarSelection { openCount = project?.tasks.count ?? 0 }
        return Text("\(openCount) open tasks", tableName: "Mac")
    }

    /// The rows the list column shows, in display order. Today's and Upcoming's come from the
    /// window's outline the column shows (``DayOutline``), Upcoming's with the waiting tasks
    /// the column shows (``MacShownTasks/upcomingWaiting``), so that the Task menu, Services,
    /// the inspector and the selection after a removal never take a row that isn't on screen.
    private var visibleTasks: [TaskItem] {
        if isSearching { return lists.search.results }
        switch sidebarSelection {
        case .today: return lists.todayOutline.tasks
        case .inbox: return lists.inboxRows
        case .upcoming: return lists.upcomingOutline(showingWaiting: shownTasks.upcomingWaiting).tasks
        case .assigned: return lists.assigned.tasks
        case .project: return (project?.visibleTasks(in: lists.tree) ?? []) + (shownProjectCompleted?.tasks ?? [])
        case .completed: return completed?.tasks ?? []
        case .filters: return shownTasks.filterRows
        case .reporting, .projects, .trash, nil: return []
        }
    }

    /// The selected project, when its View › Show Completed is on (#168): its completed
    /// tasks are observed below the open ones.
    private var shownCompletedProject: ProjectID? {
        guard case let .project(id) = sidebarSelection, completedVisibility.showsCompleted(in: id) else { return nil }
        return id
    }

    /// The project selected in the sidebar, if any.
    private var selectedProjectID: ProjectID? {
        guard case let .project(id) = sidebarSelection else { return nil }
        return id
    }

    /// ``projectCompleted`` while it belongs to the selected project and its switch is on,
    /// so another project's rows never show for a moment after a switch.
    private var shownProjectCompleted: CompletedModel? {
        guard let id = shownCompletedProject, let projectCompleted, projectCompleted.scope == .project(id) else {
            return nil
        }
        return projectCompleted
    }

    private var selectedTask: TaskItem? {
        guard let selectedTaskID else { return nil }
        return visibleTasks.first { $0.id == selectedTaskID }
    }

    /// The one selected task's ID; `nil` with none or several. A single ID counts before its
    /// list has loaded (a task opened from a notification or Spotlight).
    private var selectedTaskID: TaskID? {
        if selection.count == 1 { return selection.first }
        let tasks = selectedTasks
        return tasks.count == 1 ? tasks[0].id : nil
    }

    /// The selected tasks the list shows, in display order (issue #194).
    private var selectedTasks: [TaskItem] {
        BulkSelection(selection, in: visibleTasks).tasks
    }

    private var sidebarBinding: Binding<SidebarItem?> {
        Binding {
            sidebarSelection
        } set: { item in
            guard item != sidebarSelection else { return }
            select(item)
        }
    }

    /// Searches for what the field says; starting or ending a search clears the selection.
    private func search(_ text: String) {
        guard lists.search.query != text else { return }
        // Someone who types has the keyboard where it belongs.
        listHandover.end()
        let wasSearching = isSearching
        lists.search.query = text
        if wasSearching != isSearching { selection = [] }
    }

    /// What ends or completes the wait of ``searchHandover``.
    private struct SearchProgress: Equatable {
        let query: String
        let phase: SearchModel.Phase
        let isFieldFocused: Bool
    }

    private var searchProgress: SearchProgress {
        SearchProgress(
            query: lists.search.trimmedQuery, phase: lists.search.phase, isFieldFocused: searchFocused)
    }

    /// Return in the search field. No row is selected: ↓ does that, as after a search from the
    /// command palette.
    private func submitSearch() {
        // Return right after the last letter can come before the text's change.
        search(searchText)
        lists.search.submit()
        if searchHandover.submit(lists.search.trimmedQuery, phase: lists.search.phase) { focusList() }
    }

    private func handOverSearch(_ progress: SearchProgress) {
        let isReady = searchHandover.update(
            progress.query, phase: progress.phase, isFieldFocused: progress.isFieldFocused && !isCovered)
        if isReady { focusList() }
    }

    /// A project chosen in the project overview: its list, with the keyboard in it.
    private func openProject(_ id: ProjectID) {
        select(.project(id))
        focusList()
    }

    private func select(_ item: SidebarItem?) {
        pendingProject = nil
        listHandover.end()
        taskOpening.cancel()
        sidebarSelection = item
        selection = []
        lists.search.query = ""
        if let item { store(item) }
    }

    /// The window's storage outlives this content: after a change of account it is the next
    /// account's (issue #54). So only content of the open account writes to it.
    private func store(_ item: SidebarItem) {
        if showsOpenAccount { storedSidebar = item.stored(for: lists.owner) }
    }

    /// Whether this content's account is the open one: not one that is on its way out of the
    /// window, and not what stands in until the account's data is open
    /// (``RouteOwner/standsInForAccount(of:)``). Always without accounts (previews, tests).
    private var showsOpenAccount: Bool {
        guard !lists.owner.standsInForAccount(of: gate) else { return false }
        guard let serverAccounts else { return true }
        return serverAccounts.repository as AnyObject === lists.repository as AnyObject
    }

    private func restore() {
        guard !hasRestored else { return }
        hasRestored = true
        if resetsNavigation {
            showsInspector = true
            storedSidebar = SidebarItem.today.rawValue
        }
        // A project is only restored for the owner that stored it (issue #54): another
        // account's project with the same ID is never opened in its place.
        let restored = SidebarItem.restoring(storedSidebar, for: lists.owner)
        let item = storedSidebar.isEmpty ? StartPage.choice(for: lists.owner) : restored.item
        if case let .project(id) = item {
            // A project stream itself is unfiltered. Wait for the scoped project
            // directory before opening a saved project, even for the same owner.
            pendingProject = id
            if lists.projects.hasLoaded { restorePendingProject() }
            return
        }
        sidebarSelection = item
        if restored.outcome != .restored { store(item) }
    }

    /// The sidebar as the user left it in this window (audit F-11); the UI tests' fresh
    /// start shows it.
    private func restoreSidebar() {
        if resetsNavigation { hidesSidebar = false }
        if hidesSidebar { columnVisibility = .detailOnly }
    }

    /// What a change of the columns says about the sidebar the window keeps (audit F-11):
    /// hidden or shown by the user; `nil` in a window too narrow for it, where it hides on
    /// its own and the user's choice stays.
    static func keptSidebarHidden(_ visibility: NavigationSplitViewVisibility, isNarrow: Bool) -> Bool? {
        isNarrow ? nil : visibility == .detailOnly
    }

    private func restorePendingProject() {
        guard let id = pendingProject else { return }
        if storedSidebar.isEmpty {
            select(StartPage.available(.project(id), in: lists.projects.rows))
        } else {
            select(lists.projects.project(id) == nil ? .today : .project(id))
        }
    }

    private func observeProject() async {
        guard case let .project(id) = sidebarSelection else {
            project = nil
            return
        }
        let model = lists.projectSectionsModel(id)
        project = model
        lists.undo.feedback.project = model
        await model.run()
    }

    private func observeCompleted() async {
        guard sidebarSelection == .completed else {
            completed = nil
            return
        }
        let model = lists.completedModel()
        completed = model
        await model.run()
    }

    /// Shows what an App Intent, Spotlight, a reminder or the notification bell asks for:
    /// Today or the Inbox, or a task in its list (its project, the Inbox, Today or Upcoming)
    /// with the inspector open. A task this device doesn't have is shown as not available
    /// (``SidebarItem/destination(opening:from:now:calendar:)``).
    private func handle(_ request: OpenRequest) {
        // A request taken as the window appears comes before the stored list is restored.
        restore()
        switch request {
        case .today:
            select(.today)
        case .inbox:
            select(.inbox)
        case .upcoming:
            select(.upcoming)
        case let .list(place):
            // The list of a tapped widget (issue #128), once it was looked up.
            guard let navigation = serverNavigation, let accounts = serverAccounts else { return }
            navigation.open(widgetList: place, in: lists, accounts: accounts) { select(.inbox) }
        case let .task(id):
            // The request was taken for this window's owner (issue #54), and the task is
            // read from this window's own repository.
            let (lists, calendar) = (lists, calendar)
            taskOpening.open {
                await lists.storedTask(id)
            } isCurrent: {
                showsOpenAccount
            } show: { task in
                select(.destination(opening: task, from: sidebarSelection, now: Date(), calendar: calendar))
                // The keyboard stays in Quick Add or a sheet that is open.
                reveal(id, focusing: isCovered ? nil : .list)
                // The list scrolls to the row, also one that is still loading (audit F-14).
                revealRequest += 1
            }
        }
    }

    /// Observes the selected project's completed tasks while its Show Completed is on.
    private func observeProjectCompleted() async {
        guard let id = shownCompletedProject else {
            projectCompleted = nil
            return
        }
        let model = lists.completedModel(.project(id))
        projectCompleted = model
        await model.run()
    }

    /// Records a width measured in a layout pass and applies it after the pass. Showing
    /// or hiding a column inside the pass that measured it changes the split view's sizes
    /// while AppKit updates them; a live resize applies only the latest widths.
    ///
    /// The measurements land in ``MeasuredColumnWidths``, not in observed state: during a
    /// live resize they arrive every frame, and state written with them re-evaluated the
    /// window's body per frame on top of AppKit's layout. Only the inspector's fit
    /// decision (``inspectorFits``) and the auto-hide thresholds (``adapt(toWidth:)``)
    /// write state, each once per crossing.
    private func scheduleWidths(_ change: (inout PendingColumnWidths) -> Void) {
        let widths = measuredWidths
        let isScheduled = !widths.pending.isEmpty
        change(&widths.pending)
        guard !isScheduled else { return }
        DispatchQueue.main.async {
            let pending = widths.pending
            widths.pending = PendingColumnWidths()
            var measured = false
            // A closed column keeps the width it had.
            if let sidebar = pending.sidebar, sidebar > 0 {
                widths.room.sidebarWidth = sidebar
                measured = true
            }
            if let inspector = pending.inspector, inspector > 0 {
                widths.room.inspectorWidth = inspector
                measured = true
            }
            if let window = pending.window {
                widths.room.windowWidth = window
                measured = true
                adapt(toWidth: window)
            }
            guard measured else { return }
            // The inspector shows only while it fits (crash on resize). Which way it
            // fits depends on the split view's shape, so both decisions are kept; only
            // a flip between them reaches state, not every measured width.
            let fits = InspectorFit(
                withSidebar: widths.room.fits(sidebarShown: true),
                withoutSidebar: widths.room.fits(sidebarShown: false))
            if fits != inspectorFits { inspectorFits = fits }
        }
    }

    private func toggleInspector() {
        if inspectorColumn {
            showsInspector = false
        } else {
            showInspector()
        }
    }

    /// The user opens the inspector. In a window too narrow for it beside the sidebar, the
    /// sidebar closes, as narrowing the window would have closed the inspector first.
    private func showInspector() {
        showsInspector = true
        guard columnVisibility != .detailOnly,
            !inspectorFits.withSidebar,
            inspectorFits.withoutSidebar
        else { return }
        columnVisibility = .detailOnly
    }

    /// Narrow windows: the inspector closes first, then the sidebar. Each comes back
    /// when the window is wide enough again, unless the user changed it meanwhile.
    private func adapt(toWidth width: Double) {
        let narrow = width < sidebarAutoHide.threshold
        if narrow != isSidebarNarrow { isSidebarNarrow = narrow }
        if let visible = inspectorAutoHide.update(width: width, isVisible: showsInspector) {
            showsInspector = visible
        }
        if let visible = sidebarAutoHide.update(width: width, isVisible: columnVisibility != .detailOnly) {
            columnVisibility = visible ? .all : .detailOnly
        }
    }

    // MARK: - Actions

    /// ⌘N, the toolbar's Add button and the empty states' Add task: Quick Add in the
    /// selected project, due today on Today, on the selected task's day (else tomorrow)
    /// in Upcoming, otherwise the Inbox.
    private var newTaskAction: (() -> Void)? {
        let context = captureContext
        return { [quickAdd] in quickAdd.present(in: context) }
    }

    /// File › New Task with Ramble… (issue #11), like the chip in Quick Add.
    private var newTaskWithRambleAction: (() -> Void)? {
        return { [ramble] in ramble.open() }
    }

    private var captureContext: QuickAddContext {
        guard !isSearching else { return .inbox }
        switch sidebarSelection {
        case .today: return .today
        case .upcoming: return .day(upcomingCaptureDay)
        // Not into a project the user may only view (issue #159, Q6).
        case let .project(id): return lists.team.isReadOnly(id) ? .inbox : .project(id)
        case .inbox, .assigned, .filters, .reporting, .projects, .completed, .trash, nil: return .inbox
        }
    }

    /// Upcoming captures on the day of the selected task, else on the first day the
    /// list offers (tomorrow), as Upcoming's Add task does on iPhone
    /// (docs/design.md, "Capture": "Upcoming day (that day)").
    private var upcomingCaptureDay: CalendarDay {
        let model = lists.upcoming
        if let selectedTaskID,
            let section = model.sections.first(where: { section in
                section.tasks.contains { $0.id == selectedTaskID }
            })
        {
            return section.day
        }
        return model.effectiveSelection
    }

    private var listActions: MacListActions {
        MacListActions(
            toggleCompletion: { toggleCompletion(of: $0) },
            retrySync: { Task { await lists.status.retryFailedChanges() } },
            editTitle: { editTitle(of: $0) },
            selectionCommands: { selectionCommands(for: $0) },
            newTask: newTaskAction
        )
    }

    /// What the menu bar shows for this window (``MacWindowCommands``).
    private var windowMenu: MacWindowMenu {
        MacWindowMenu(
            offersNewTask: true,
            offersRamble: newTaskWithRambleAction != nil,
            offersAddServer: serverAccounts?.session?.canAddServer == true,
            offersSidebarEditor: SidebarPreferences.isOffered(for: enrolled),
            offersAssignedToMe: lists.team.offersAssignedToMe,
            isCovered: isCovered,
            showsCompleted: selectedProjectID.map { completedVisibility.showsCompleted(in: $0) },
            isInspectorShown: inspectorColumn,
            offersInspector: offersInspector,
            canPrint: MacContentExport.isAllowed
                && MacListPrintout.isPrintable(sidebarSelection, isSearching: isSearching),
            selection: taskMenuCommands.map(MacSelectionMenu.init),
            project: isCovered ? nil : projectCommands.map(MacProjectMenu.init),
            canRetrySync: (lists.status.status?.failedChangeCount ?? 0) > 0,
            servers: serverMenu,
            workspaces: workspaceMenu)
    }

    private var enrolled: [StoredAccount] { serverAccounts?.session?.enrolledAccounts ?? [] }

    /// What the sidebar's header and context menus start here. They stay while a server opens,
    /// so each asks once more whether it may.
    private var sidebarActions: MacSidebarActions {
        var actions = MacSidebarActions()
        if serverAccounts?.session?.canAddServer == true {
            actions.addServer = { if !isCovered { showsAddServer = true } }
        }
        if SidebarPreferences.isOffered(for: enrolled) {
            actions.customize = { if !isCovered { customizeSidebar() } }
        }
        actions.manageServers = {
            UserDefaults.standard.set(SettingsPage.account.rawValue, forKey: SettingsLaunchOptions.macTabKey)
            openSettings()
        }
        return actions
    }

    private func customizeSidebar() {
        focusBeforeEditor = listHasKeyboard ? .list : focus
        showsSidebarEditor = true
    }

    /// The keyboard goes back to where it was: the sheet can open from the menu bar over any part
    /// of the window. The sidebar, when it was nowhere and is there to be looked at.
    private func returnFocusAfterEditor() {
        let previous = focusBeforeEditor ?? (columnVisibility == .detailOnly ? .list : .sidebar)
        focusBeforeEditor = nil
        Task {
            await Task.yield()
            focus = previous
        }
    }

    /// The signed-in servers for the View menu; `nil` with fewer than two.
    private var serverMenu: MacServerMenu? { MacServerMenu(serverAccounts, lists: lists) }

    /// The only server's workspaces for the View menu; `nil` with fewer than two.
    private var workspaceMenu: MacWorkspaceMenu? {
        MacWorkspaceMenu(serverAccounts, navigation: serverNavigation, lists: lists)
    }

    /// Runs a command of the menu bar, worked out from the window's state at this moment.
    /// A sheet or popover this view doesn't know, such as the When popover, is asked about
    /// when it runs (``MacSelectionKeys``).
    private func perform(_ command: MacWindowCommand) {
        switch command {
        case .newTask:
            MacSelectionKeys.perform { newTaskAction?() }
        case .newTaskWithRamble:
            MacSelectionKeys.perform { newTaskWithRambleAction?() }
        case .newProject:
            MacSelectionKeys.perform { structureEditor = .newProject(parent: nil) }
        case .manageLabels:
            MacSelectionKeys.perform { showsLabels = true }
        case .addServer:
            MacSelectionKeys.perform { showsAddServer = true }
        case .customizeSidebar:
            MacSelectionKeys.perform(customizeSidebar)
        case .focusSearch:
            MacSelectionKeys.perform {
                // No list on its way takes the keyboard from there.
                listHandover.end()
                searchHandover.end()
                searchFocused = true
            }
        case .commandPalette:
            MacSelectionKeys.perform(openPalette)
        case let .show(item):
            // View › Inbox to Trash: show the list and put the keyboard in it.
            MacSelectionKeys.perform {
                select(item)
                focusList()
            }
        case .toggleShowsCompleted:
            MacSelectionKeys.perform(toggleShowsCompleted)
        case .toggleInspector:
            MacSelectionKeys.perform(toggleInspector)
        case .print:
            MacSelectionKeys.perform(printList)
        case .retrySync:
            Task { await lists.status.retryFailedChanges() }
        case let .task(command):
            taskMenuCommands?.run(command)
        case let .project(command):
            if !isCovered { projectCommands?.run(command) }
        case let .server(command):
            MacSelectionKeys.perform { performServer(command) }
        case let .openWorkspace(id, owner):
            // Asks the account as it is now, as `performServer` does.
            MacSelectionKeys.perform {
                if !isCovered, workspaceMenu?.allows(id, of: owner) == true { chooseWorkspace(id) }
            }
        }
    }

    /// Shows another workspace of the open server, as the sidebar's header does.
    private func chooseWorkspace(_ id: WorkspaceID) {
        // The previous workspace's project is not in this one.
        if lists.workspaces.choose(id), selectedProjectID != nil { select(.inbox) }
        focusList()
    }

    /// View › Switch Server, Combined Lists and Favorites, as the sidebar does them. Asks the
    /// accounts as they are now: the menu can be older than a sign-out or a removed favorite.
    /// What opens another server is checked there again (``ServerNavigation``).
    private func performServer(_ command: MacServerCommand) {
        guard !isCovered, let serverAccounts, let menu = serverMenu, menu.allows(command) else { return }
        switch command {
        case let .openWorkspace(id, owner):
            guard owner == lists.owner else {
                serverNavigation?.open(.init(workspace: id, owner: owner), accounts: serverAccounts)
                return
            }
            chooseWorkspace(id)
        case let .switchServer(id):
            serverNavigation?.switchServer(to: id, accounts: serverAccounts)
        case .showCombinedLists:
            showsCombinedLists = true
        case let .openFavorite(ref, workspace):
            serverNavigation?.open(.init(project: ref, workspace: workspace), accounts: serverAccounts)
        }
    }

    /// File › Print… (audit F-20): the list as it stands now, in the print panel over this window.
    private func printList() {
        // Issue #81: a restricted session prints nothing; the menu item is dimmed already.
        guard MacContentExport.isAllowed else { return }
        let source = MacListPrintout(
            lists: lists, item: sidebarSelection, isSearching: isSearching, project: project,
            projectCompleted: shownProjectCompleted, completed: completed, filterRows: shownTasks.filterRows,
            now: fixedNow ?? Date(), calendar: calendar, locale: locale)
        guard let printout = source.printout() else { return }
        MacListPrinter.print(printout, in: NSApp.keyWindow)
    }

    /// What Services sends (audit F-20): the selected tasks the Task menu would act on, read
    /// only ones included, as text; `nil` without any, under Quick Add or a sheet, and while
    /// the session keeps the content in the windows (issue #81).
    private func servicesText() -> String? {
        guard !isCovered, MacContentExport.isAllowed else { return nil }
        let tasks = BulkSelection(selection, in: shownTasks.menuRows(visibleTasks, selection: selection)).tasks
        return tasks.isEmpty ? nil : TaskPrintout.servicesText(tasks, locale: locale)
    }

    /// View › Show Completed of the selected project (#168).
    private func toggleShowsCompleted() {
        guard let id = selectedProjectID else { return }
        // Completed rows leave the list with the switch: no selection is left on one.
        let leavesSelection = completedVisibility.showsCompleted(in: id) && selectedTask?.isCompleted == true
        completedVisibility.toggle(in: id)
        if leavesSelection, !isSearching { selection = [] }
    }

    /// The Task menu's actions on the selection; `nil` without one.
    private var taskMenuCommands: MacSelectionCommands? {
        menuSelection.map { tasks in
            var commands = selectionCommands(for: tasks)
            if tasks.count == 1, !isSearching {
                commands.reorder = .mac(
                    tasks[0], in: sidebarSelection, projectRows: project?.tasks ?? [], lists: lists)
            }
            // Task › Delete (⌘⌫) acts on the selection wherever the keyboard focus is in
            // the window (issue #422), except where ⌘⌫ deletes text: in a field with
            // the insertion point, and under a sheet or Quick Add. What this view knows
            // (the title, the notes, the search field, its own sheets) dims the item, so
            // the key goes to the field; the fields it doesn't know (a comment, a new
            // subtask) are asked about when the command runs (``MacSelectionKeys``).
            if isEditingKnownTextField || isCovered {
                commands.delete = nil
            } else if let deleteSelection = commands.delete {
                commands.delete = { MacSelectionKeys.delete(deleteSelection) }
            }
            // The sheets and popovers this view doesn't know, such as the When popover,
            // are asked about when a command runs.
            return commands.ifListIsInFront
        }
    }

    /// The Project menu's actions on the project selected in the sidebar, as far as the
    /// user's role allows: what its context menu there offers.
    private var projectCommands: MacProjectCommands? {
        guard let id = selectedProjectID, let project = lists.projects.project(id) else { return nil }
        let structure = lists.structure
        let rights = structure.rights(of: id)
        // The menu runs what is on screen at the click (``MacCommands``).
        let shown = structure.shown(id)
        var commands = MacProjectCommands()
        if rights.canEditProject {
            commands.edit = { structureEditor = .editProject(project) }
            commands.newSubproject = { structureEditor = .newProject(parent: project) }
            commands.move = { step in
                Task { structureFailure = await structure.moveProject(project, step, as: shown) }
            }
        }
        if rights.canEditSections { commands.sections = { sectionsProject = project } }
        // Not an archived project: its favorite would not show (``ServerFavorites``).
        if !project.isArchived,
            let pin = ProjectPin(
                project, workspace: lists.workspaces.scopeID, owner: lists.owner, accounts: serverAccounts)
        {
            commands.isFavorite = pin.isPinned
            commands.toggleFavorite = { pin.toggle() }
        }
        if rights.canArchiveProject { commands.archive = { structureDeletion = .archive(project, shown) } }
        if structure.canRestore(id) {
            commands.restore = { Task { structureFailure = await structure.restoreProject(project, as: shown) } }
        }
        if rights.canDeleteProject { commands.delete = { structureDeletion = .project(project, shown) } }
        return commands
    }

    /// The title, the notes, the "Add subtask" field or the search field has the insertion
    /// point.
    private var isEditingKnownTextField: Bool {
        focus == .title || focus == .notes || focus == .subtask || searchFocused
    }

    /// Quick Add or one of the window's sheets is in front of the list.
    private var isCovered: Bool {
        quickAdd.isPresented || ramble.model != nil || movingTasks != nil || palette != nil || structureEditor != nil
            || sectionsProject != nil || showsLabels || showsCombinedLists || isPlanningToday
            || showsSidebarEditor || showsAddServer
            || structureDeletion != nil || structureFailure != nil || lists.refusedDrop.isShown
    }

    /// The tasks the Task menu acts on: the selected one, or the selected ones the list
    /// shows; `nil` without any, with one in a project the user may only view (issue #159),
    /// and while Quick Add or a sheet hides the list. A task in the inspector that no list
    /// shows counts too: one Reporting opened, a subtask under a collapsed task (audit F-1).
    private var menuSelection: [TaskItem]? {
        shownSelection.menuTasks(in: lists.team.team, isCovered: isCovered)
    }

    /// The selected tasks the window shows, in a list or only in the inspector.
    private var shownSelection: BulkSelection {
        BulkSelection(selection, in: shownTasks.menuRows(visibleTasks, selection: selection))
    }

    // MARK: - Command palette

    private func openPalette() {
        paletteReturnsToList = listHasKeyboard
        palette = MacCommandPaletteRequest(taskIDs: Set(shownSelection.tasks.map(\.id)))
    }

    private func paletteState(for request: MacCommandPaletteRequest) -> MacCommandPaletteState {
        MacCommandPaletteState(
            opened: request.taskIDs, selection: shownSelection, team: lists.team.team, commands: selectionCommands)
    }

    /// Runs a command the palette chose, worked out from the window's state at this moment;
    /// `false` when the selection changed under the palette, or the window closed or
    /// changed accounts.
    private func runFromPalette(
        _ command: MacPaletteCommand, query: String, for request: MacCommandPaletteRequest
    ) -> Bool {
        guard palette?.id == request.id, commands.undo != nil else { return false }
        switch command {
        case let .task(command):
            let state = paletteState(for: request)
            guard state.allows(command) else { return false }
            selectionCommands(for: state.tasks).run(command)
        case .search:
            search(query)
            lists.search.submit()
            paletteReturnsToList = true
        }
        return true
    }

    /// The Task menu's and the context menu's actions on one task, or on several (issue
    /// #194).
    private func selectionCommands(for tasks: [TaskItem]) -> MacSelectionCommands {
        guard tasks.count == 1, let task = tasks.first else {
            return bulkCommands(for: BulkSelection(Set(tasks.map(\.id)), in: tasks))
        }
        let calendar = calendar
        return MacSelectionCommands(
            isCompleted: task.isCompleted,
            isSkipped: task.isSkippedOccurrence,
            sharedProject: SharedValue(task.projectID),
            projectOptions: lists.moveTargets,
            toggleCompletion: { toggleCompletion(of: task) },
            skip: task.canActOnOccurrence ? { Task { await lists.undo.skip(task) } } : nil,
            editTitle: { editTitle(of: task.id) },
            schedule: { option in Task { await lists.schedule(task, option, calendar: calendar) } },
            pickDate: { reveal(task.id, focusing: nil, pickingWhen: true) },
            move: { target in move([task], to: target) },
            pickProject: { movingTasks = MovingTasks(tasks: [task]) },
            priority: task.priority,
            setPriority: { level in Task { await lists.setPriority([task], level) } },
            delete: task.canDelete ? { delete(task) } : nil
        )
    }

    /// The actions on several selected tasks (issue #194): each applies to all of them as
    /// one Edit › Undo step, with one Retry when storing fails (``BulkSelection``,
    /// ``TaskLists/completeAll(_:)`` and the other bulk actions).
    private func bulkCommands(for selection: BulkSelection) -> MacSelectionCommands {
        let tasks = selection.tasks
        let offered = selection.commands
        let (calendar, weekend) = (calendar, weekend)
        var applyWhen: ((WhenChoice) -> Void)?
        if offered.contains(.when) {
            applyWhen = { choice in
                Task { await lists.applyWhenToAll(choice, to: tasks, calendar: calendar, weekend: weekend) }
            }
        }
        return MacSelectionCommands(
            isCompleted: selection.isAllCompleted,
            isSkipped: selection.isAllSkipped,
            canToggleCompletion: offered.contains(.complete) || offered.contains(.reopen),
            sharedProject: selection.sharedProject,
            projectOptions: lists.moveTargets,
            toggleCompletion: { toggleCompletion(of: selection) },
            applyWhen: applyWhen,
            move: { target in move(tasks, to: target) },
            pickProject: { movingTasks = MovingTasks(tasks: tasks) },
            priority: selection.sharedPriority,
            setPriority: { level in Task { await lists.setPriority(tasks, level) } },
            delete: offered.contains(.delete) ? { delete(selection) } : nil
        )
    }

    /// Moves one task, or several as one undo step (issue #194), to a project or out of
    /// every project. When they leave the list (the Inbox, or their project), the
    /// selection moves to the next surviving row and the keyboard stays in the list, as after
    /// Delete (issue #411).
    ///
    /// - Parameter target: As the menu, the sheet or the palette showed it (``ShownProject``).
    private func move(_ tasks: [TaskItem], to target: ShownProject?) {
        let leavesList = !isSearching && sidebarSelection?.losesTask(movedTo: target?.id) == true
        let rows = visibleTasks.map(\.id)
        Task {
            await lists.undo.asChosenNow {
                let removed = leavesList ? await lists.tasksRemoved(byMoving: tasks) : []
                let moved: Bool
                if tasks.count == 1, let task = tasks.first {
                    moved = await lists.move(task, to: target)
                } else {
                    moved = await lists.moveAll(tasks, to: target).succeeded
                }
                if moved { handOverSelection(from: removed, in: rows) }
            }
        }
    }

    /// `removed` left the list, which showed `rows` before: a selection that went with them
    /// moves to the next surviving row (``TaskSelection/afterRemoval(of:from:in:)``). Any
    /// other selection, and the keyboard focus with it, stays.
    private func handOverSelection(from removed: Set<TaskID>, in rows: [TaskID]) {
        let next = TaskSelection.afterRemoval(of: removed, from: selection, in: rows)
        guard next != selection else { return }
        if next.isDisjoint(with: selection) {
            selectNext(next.first)
        } else {
            selection = next
        }
    }

    /// The selected tasks left the list: the row that took their place is selected and
    /// the keyboard is in the list, so the next key acts on the next task (issue #411).
    private func selectNext(_ neighbour: TaskID?) {
        selection = neighbour.map { [$0] } ?? []
        // Not out of a text field the user is typing in, or from under a sheet.
        if !searchFocused, !isCovered { focusList() }
    }

    /// Puts the keyboard in the task list, once the current update is done, the list has loaded
    /// and nothing is in front of it. Completed, a project and the Trash read their rows when they
    /// open: asked before that, the keyboard would go nowhere. It would too while SwiftUI still
    /// counts the list that closes as focused, so the request stays open until that one has let go
    /// (``MacListHandover``). The user going anywhere else ends it.
    private func focusList() {
        listHandover.begin()
        askForList(listHandover.request)
    }

    private func askForList(_ request: MacListHandover.Request?) {
        listHandover.ask(request, focus: $focus) { !isListLoading }
    }

    /// The keyboard is in the list or on its way there.
    private var listHasKeyboard: Bool { focus == .list || listHandover.request != nil }

    /// The selected list reads its rows when it opens, and hasn't yet.
    private var isListLoading: Bool {
        guard !isSearching else { return false }
        switch sidebarSelection {
        case .completed: return completed?.hasLoaded != true
        case let .project(id): return project?.projectID != id || project?.hasLoaded != true
        case .trash: return !isTrashLoaded
        default: return false
        }
    }

    /// The inspector closed (⌥⌘I, the toolbar, or a narrow window): the selected row is
    /// scrolled into view, and the keyboard goes to the list when it was in the inspector,
    /// which is gone (issue #411). It stays in the sidebar and in the search field.
    private func returnToListAfterInspector() {
        revealRequest += 1
        guard focus != .sidebar, focus != .list, !searchFocused, !isCovered else { return }
        // The field that had the insertion point goes away with the inspector's animation and can
        // take the focus with it: the list is asked for again then.
        focusList()
    }

    /// Deletes several selected tasks, each with its subtree, as one undo step (issue
    /// #194). The selection moves to the next surviving row, as after one.
    private func delete(_ selected: BulkSelection) {
        let rows = visibleTasks.map(\.id)
        Task {
            let removed = await lists.tasksRemoved(byDeleting: selected.tasks)
            if await lists.deleteAll(selected.tasks).succeeded { handOverSelection(from: removed, in: rows) }
        }
    }

    /// Completes the open tasks of several selected ones, or reopens them when all are
    /// completed (issue #194), as one undo step. When they leave the list, the selection
    /// moves to the row below them, so Space can be pressed again.
    private func toggleCompletion(of selected: BulkSelection) {
        // A menu can be older than the user's role or the project's archive state.
        guard selected.isWritable(in: lists.team.team) else { return }
        let reopening = selected.isAllCompleted
        let inCompleted = sidebarSelection == .completed && !isSearching
        let keepsBoth = shownProjectCompleted != nil && !isSearching
        let leavesList = reopening ? inCompleted || keepsBoth : !keepsBoth && !inCompleted && !isSearching
        let ids = Set(selected.tasks.map(\.id))
        let rows = visibleTasks.map(\.id)
        Task {
            var removed = ids
            let outcome = reopening
                ? await lists.reopenAll(selected.tasks)
                : await lists.completeAll(selected.tasks) { removed = $0 }
            if outcome.succeeded, outcome.changed > 0, leavesList, selection == ids {
                handOverSelection(from: removed, in: rows)
            }
        }
    }

    /// Deletes a task with its subtree (issue #148): no confirmation, Edit › Undo Delete
    /// restores it. The selection moves to the next surviving row, not to a subtask that is
    /// deleted with it.
    private func delete(_ task: TaskItem) {
        let rows = visibleTasks.map(\.id)
        Task {
            let removed = await lists.tasksRemoved(byDeleting: [task])
            if await lists.delete(task) { handOverSelection(from: removed, in: rows) }
        }
    }

    /// Completes (or reopens) a task. When the selected task leaves the list, the
    /// selection moves to its neighbour, so Space can be pressed again.
    private func toggleCompletion(of task: TaskItem) {
        // Not in a project the user may only view (issue #159, Q6) or an archived one. The
        // write decides again from what is stored then (``ReopenDecision``).
        let reopening = task.isCompleted
        guard reopening ? lists.team.reopenDecision(for: task).isAllowed : !lists.team.isReadOnly(task) else { return }
        let inCompleted = sidebarSelection == .completed && !isSearching
        // A project with Show Completed on keeps both kinds of rows (#168).
        let keepsBoth = shownProjectCompleted != nil && !isSearching
        // Completed and a project's completed rows drop a reopened task: the next completed
        // row is selected, also when the heading the task went back to is folded. Every
        // other list drops a completed one, except Search and a project that shows it below.
        let leavesList = reopening ? inCompleted || keepsBoth : !keepsBoth && !inCompleted && !isSearching
        let rows = visibleTasks.map(\.id)
        Task {
            var removed: Set<TaskID> = [task.id]
            let stored = await lists.undo.toggleCompletion(of: task, playsFeedback: true) { removed = $0 }
            if stored, leavesList, selection == [task.id] {
                handOverSelection(from: removed, in: rows)
            }
        }
    }

    /// Return on a row: shows the inspector and puts the cursor in the title.
    private func editTitle(of id: TaskID) {
        reveal(id, focusing: .title)
    }

    /// Selects the task, shows the inspector and focuses one of its fields, or opens its
    /// When popover.
    private func reveal(_ id: TaskID, focusing field: MacFocus?, pickingWhen: Bool = false) {
        selection = [id]
        let wasShown = inspectorColumn
        showInspector()
        inspectorAutoHide.columnShown()
        // The list can be another one now (``handle(_:)``).
        if field == .list { listHandover.begin() } else if field != nil { listHandover.end() }
        let request = listHandover.request
        Task {
            // Let the inspector (or the new task's detail) appear first.
            if !wasShown { try? await Task.sleep(for: .milliseconds(200)) }
            await Task.yield()
            if field == .list { askForList(request) } else if let field { focus = field }
            if pickingWhen { whenRequest += 1 }
        }
    }
}

/// The tasks Move to Project… (⇧⌘M) moves: one, or several (issue #194).
struct MovingTasks: Identifiable {
    let id = UUID()
    let tasks: [TaskItem]
}

#Preview("Window") {
    MacRootView()
        .environment(\.repository, FixtureScenario.sample.makeRepository())
        .frame(width: 1_100, height: 700)
}

#Preview("Window, German") {
    MacRootView()
        .environment(\.repository, FixtureScenario.sample.makeRepository(language: .german))
        .environment(\.locale, Locale(identifier: "de_DE"))
        .frame(width: 1_100, height: 700)
}

#Preview("Narrow window") {
    MacRootView()
        .environment(\.repository, FixtureScenario.sample.makeRepository())
        .frame(width: 560, height: 600)
}

#Preview("Offline with cache, dark") {
    MacRootView()
        .environment(\.repository, FixtureScenario.offline.makeRepository())
        .previewVariant(PreviewVariant(colorScheme: .dark))
        .frame(width: 1_100, height: 700)
}

#Preview("Failed sync, increased contrast, reduced transparency") {
    MacRootView()
        .environment(\.repository, FixtureScenario.failingSync.makeRepository())
        .previewVariant(PreviewVariant(increasedContrast: true, reduceTransparency: true))
        .frame(width: 1_100, height: 700)
}

#Preview("Empty") {
    MacRootView()
        .environment(\.repository, FixtureScenario.empty.makeRepository())
        .frame(width: 1_100, height: 700)
}

/// Column widths measured during a layout pass, waiting to be applied after it.
private struct PendingColumnWidths {
    var window: Double?
    var sidebar: Double?
    var inspector: Double?

    var isEmpty: Bool { window == nil && sidebar == nil && inspector == nil }
}

/// The column and window widths of one window, measured during layout passes and applied
/// after them (``PendingColumnWidths``), with the room the inspector needs among them
/// (``InspectorRoom``).
///
/// No observed state on purpose: a live resize measures every frame, and `@State` written
/// with those measurements re-evaluated the window's whole body per frame while AppKit was
/// already laying it out. The box takes the measurements silently; the window learns of
/// them through the decisions they flip (``MacShell/inspectorFits``, ``ColumnAutoHide``).
private final class MeasuredColumnWidths {
    var room = InspectorRoom()
    var pending = PendingColumnWidths()
}

/// Whether the inspector has room beside the list, with the sidebar shown or not
/// (``InspectorRoom/fits(sidebarShown:)``): the two decisions ``MacShell`` takes from the
/// measured widths, kept as state so that only a flip between them re-evaluates the body.
private struct InspectorFit: Equatable {
    var withSidebar = false
    var withoutSidebar = false
}
#endif
