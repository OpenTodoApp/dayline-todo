#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The iPhone shell (docs/design.md, "Platform layouts"; docs/ux-concept.md §3.2): the
/// system's floating glass tab bar with Inbox · Today · Upcoming · Projects and Search
/// in the search role, opening on Today by default. The bar minimises while a list scrolls down;
/// the bottom accessory holds Add task and Undo for the latest change.
/// Each tab has its own navigation stack. The selected tab, every tab's path, the
/// search text and each list's scroll position survive tab switches and relaunches
/// (scene storage).
///
/// At regular width (an iPad, the iPhone Duo open; issue #314) the same shell shows the
/// system's sidebar with the lists and projects instead of the tab bar, and the open task in
/// an inspector beside its list (``WideSidebarLayout``), on the same navigation state. On iPad
/// it also answers the menu bar (``PadCommands``).
///
/// One account control stands in every tab and above the sidebar: it opens Settings, or with
/// several servers or workspaces the menu that switches between them (``AccountMenuItems``).
struct PhoneRootView: View {
    @Environment(\.repository) private var repository
    @Environment(\.routeOwner) private var owner
    @Environment(\.repositoryUndoScope) private var undoScope
    @Environment(\.taskEditDrafts) private var editDrafts

    var body: some View {
        PhoneShell(repository: repository, owner: owner, undoScope: undoScope, editDrafts: editDrafts)
    }
}

/// Launch argument for UI tests: start from Today with empty paths instead of the
/// stored navigation (`-OpenTodoResetNavigation YES`). Debug builds only: in Release the
/// stored navigation always comes back, whatever the launch arguments (audit I-14).
#if DEBUG
private let resetsNavigation = UserDefaults.standard.bool(forKey: "OpenTodoResetNavigation")
#else
private let resetsNavigation = false
#endif

struct PhoneShell: View {
    @State private var lists: TaskLists
    @State private var quickAdd: QuickAddModel
    @State private var ramble: RamblePresenter
    @State private var navigation = NavigationState()
    @State private var hasRestored = false
    @State private var pendingStartProject: ProjectID?
    /// The task a notification or Spotlight opened before the workspace was known.
    @State private var requestedTask: TaskID?
    /// Settings, Combined Lists and the sidebar's editor.
    @State private var sheets = ShellSheets()
    @State private var nativeUndo: NativeUndoRegistrar
    /// Gives the focus back to a list's row when a task's detail closes (issue #411).
    @State private var rowFocus = RowFocusModel()
    @State private var hiddenQuickAddConfirmation: CommandID?
    /// A list is in Select mode, whose bar takes the place of the tab bar's accessory.
    @State private var isSelecting = false
    /// What to do once the Settings sheet has closed: Sign Out, Show Welcome or Connect a
    /// Server (the demo data, issue #193) each act over the shell, not over the sheet.
    @State private var afterSettings: SettingsFollowUp?
    /// The open detail's model and edited field, kept while the window is resized.
    @State private var continuity: TaskDetailContinuity
    /// The Task menu's actions on the open task.
    @State private var taskActions: OpenTaskActions
    @State private var searchField: SearchFieldRequest
    /// The sheets and dialogs over the window, which dim the menu bar's commands (audit E-1).
    @State private var presentations: PresentationTracker
    /// What the lists beside the open task and the menu bar do.
    @State private var commands: ShellCommands
    /// What the window shows again after a relaunch. Read and written through
    /// ``storedNavigation`` and ``store(_:)``.
    @SceneStorage("phone.navigation") private var sceneNavigation = Data()
    /// Takes the place of the scene's storage in the tests, whose windows have no SwiftUI scene.
    private let navigationStore: Binding<Data>?
    /// The user's choice to show the sidebar, per window.
    @SceneStorage("phone.sidebar") private var prefersSidebar = true

    @AppStorage(UndoButtonPreference.key) private var showsUndoButton = UndoButtonPreference.defaultValue
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?
    @Environment(OnboardingModel.self) private var onboarding: OnboardingModel?
    @Environment(\.serverAccounts) private var serverAccounts
    @Environment(\.serverNavigation) private var serverNavigation
    @Environment(\.switchNotice) private var switchNotice
    @Environment(\.takesRequests) private var takesRequests

    init(
        repository: any Repository, owner: RouteOwner = .fixtures, undoScope: RepositoryUndoScope? = nil,
        editDrafts: TaskEditDraftStore? = nil, navigationStore: Binding<Data>? = nil
    ) {
        self.navigationStore = navigationStore
        let lists = TaskLists(
            repository: repository, owner: owner, editDrafts: editDrafts,
            toastDuration: TransientUIDuration.undoForLaunch)
        _lists = State(initialValue: lists)
        _nativeUndo = State(initialValue: NativeUndoRegistrar(scope: undoScope ?? RepositoryUndoScope()))
        let continuity = TaskDetailContinuity()
        _continuity = State(initialValue: continuity)
        let taskActions = OpenTaskActions(continuity: continuity)
        _taskActions = State(initialValue: taskActions)
        let quickAdd = QuickAddModel.forApp(lists: lists)
        _quickAdd = State(initialValue: quickAdd)
        _ramble = State(initialValue: RamblePresenter(lists: lists))
        let searchField = SearchFieldRequest()
        _searchField = State(initialValue: searchField)
        let presentations = PresentationTracker()
        _presentations = State(initialValue: presentations)
        _commands = State(
            initialValue: ShellCommands(
                task: taskActions, owner: owner, quickAdd: quickAdd, searchField: searchField,
                presentations: presentations))
    }

    var body: some View {
        Group {
            if hasRestored {
                layout.opensReminderTasks(openTask)
                    .reviewsReminderMoves(
                        in: lists, isBlocked: sheets.isPresenting || quickAdd.isPresented || ramble.model != nil)
            } else {
                // Let the window register the new content before deciding who takes
                // a waiting link. A second window can finish opening first.
                Color.clear.task(id: takesRequests) {
                    await Task.yield()
                    guard !Task.isCancelled, !hasRestored else { return }
                    restore()
                }
            }
        }
        .quickAddSheet(quickAdd, ramble: ramble)
        .writeFailureBanners(lists.undo)
        .tellsRefusedDrops(lists)
        .task { await lists.run() }
        .task(id: lists.projects.hasLoaded && pendingStartProject != nil) {
            if lists.projects.hasLoaded { await openStartProject() }
        }
        .endsLaunchSignpost(when: lists.today.hasLoaded)
        // Task rows name time sectors ("This week") from the account's first day of
        // the week, `user_prefs.week_start` (issue #188).
        .environment(\.accountFirstWeekday, lists.upcoming.firstWeekday)
        // Task rows and due labels say "Today" for the account's day, which begins at
        // `user_prefs.day_start`, as the lists count it (issue #218).
        .environment(\.accountDayStartMinutes, lists.upcoming.dayStartMinutes)
        // Task rows name assignees and turn read-only in a viewer's project; project rows
        // show the people symbol (issue #159).
        .environment(\.teamModel, lists.team)
        // The account's own profile picture, for the account button, Settings and
        // Assigned to me (issue #397).
        .ownAvatar(from: lists.team)
        .environment(\.phoneUndo, nativeUndo)
        .environment(\.rowFocus, rowFocus)
        .environment(\.shellSheets, sheets)
        .keepsAccountMenuContent(for: lists.workspaces)
        .environment(\.editsProjectsTab, editsProjectsTab)
        // "Sign in again" and the sync status say which of several servers they mean.
        .environment(\.accountBannerName, place.server)
        .background {
            if undoManager == nil {
                PhoneUndoWindow(registrar: nativeUndo)
                    .accessibilityHidden(true)
            }
        }
        .background {
            ShellKeyboardUndo(undo: lists.undo, quickAdd: quickAdd, nativeUndo: nativeUndo)
        }
        .background {
            // On iPad ⌘N is File › New Task (``PadCommands``).
            if !PadCommands.isAvailable {
                ShellKeyboardNewTask(
                    quickAdd: quickAdd, context: quickAddContext(navigation.selection),
                    isEnabled: showsAccessory && !sheets.isPresenting && !presentations.isCovered)
            }
        }
        .openTaskSheets(taskActions, lists: lists)
        .taskDetailSheets(continuity, lists: lists)
        .focusedSceneValue(\.padWindow, commands)
        .onChange(of: shownToCommands, initial: true) { _, shown in commands.update(shown) }
        // The shell decides before the layout is replaced: the detail on the other side goes
        // on editing the same field.
        .onChange(of: horizontalSizeClass) { continuity.layoutWillChange() }
        // Signing out forgets the window's last search and where it was: the sign-in
        // flow replaces the shell, which clears what it stored as it goes.
        .onDisappear {
            if let gate, gate.account == nil { store(Data()) }
        }
        .onChange(of: navigation) { old, state in
            if state.selection != .today || !state.paths.isEmpty { pendingStartProject = nil }
            storeNavigation(state)
            if state.openTask != old.openTask {
                commands.openTaskChanged(to: state.openTask)
                continuity.follow(state.openTask)
                taskActions.handOver.cancel()
            }
            // Back from a task's detail: VoiceOver continues on its row, or on the next
            // one when the task was completed or deleted there (issue #411). An open
            // detail has the focus itself.
            if let closed = state.closedTask(since: old) {
                rowFocus.restore(closed)
            } else if state.openTask != nil || state.workspace != old.workspace {
                rowFocus.cancel()
            }
        }
        // Every way the workspace changes: the switcher of either layout, another window,
        // a workspace that is gone, and the first one known after restoring. One known sooner
        // is left to `restore()`: entering it here would store the default navigation over the
        // place that is still to be read.
        .onChange(of: lists.workspaces.scopeID) { old, _ in
            if hasRestored { enterWorkspace() }
            if old != nil, let workspace = lists.workspaces.currentWorkspace {
                switchNotice?.workspaceChanged(to: WorkspaceText.plainName(of: workspace))
            }
        }
        .followsServerNavigation(lists) { request in
            pendingStartProject = nil
            requestedTask = nil
            navigation = StartPage.navigation(to: request.destination, workspace: request.workspace)
            switch request.action {
            case .browse: break
            case let .task(id): openTask(id)
            case .capture, .resumeCapture: quickAdd.present(in: .inbox)
            }
        }
        .onChange(of: undoStatusWaits, initial: true) { _, waits in
            lists.undo.autoDismissesToast = !waits
        }
        .onChange(of: undoManager, initial: true) { _, manager in
            if let manager { nativeUndo.undoManager = manager }
        }
        .onAppear {
            lists.undo.registerSteps(with: nativeUndo, quickAdd: quickAdd)
            quickAdd.registerUndo(on: nativeUndo, with: lists.undo)
        }
        .onChange(of: quickAdd.undoFailure) { _, failure in
            guard failure != nil else { return }
            let text =
                quickAdd.lastUndone == nil
                ? String(localized: "Couldn't undo", table: "QuickAdd")
                : String(localized: "Couldn't redo the change", table: "Status")
            ActionAnnouncement.failure(text).post()
        }
        .task(id: quickAdd.lastSaved?.id) {
            // Only the confirmation text times out. Its Undo button stays available.
            guard let id = quickAdd.lastSaved?.id else { return }
            try? await Task.sleep(for: TransientUIDuration.undoForLaunch)
            guard !Task.isCancelled, !undoStatusWaits, quickAdd.lastSaved?.id == id else { return }
            hiddenQuickAddConfirmation = id
        }
        .task(id: quickAdd.lastUndone?.id) {
            guard let id = quickAdd.lastUndone?.id else { return }
            try? await Task.sleep(for: TransientUIDuration.undoForLaunch)
            guard !Task.isCancelled, !undoStatusWaits, quickAdd.lastUndone?.id == id else { return }
            quickAdd.dismissUndone()
        }
        .taskFeedback(lists)
        // Outermost, so every sheet of the shell reports to it, and what those sheets present.
        .environment(\.presentationTracker, presentations)
        .leavesRequestsWhileStandingIn()
    }

    /// VoiceOver users need Undo to stay until they reach it.
    private var undoStatusWaits: Bool { voiceOverEnabled && showsUndoButton }

    /// The tab bar, or in a wide window the sidebar (issue #314). Both read and write
    /// `navigation`, so switching between them (folding and unfolding an iPhone Duo)
    /// keeps the list, the open task and the search text; Quick Add's draft lives here.
    private var layout: some View {
        Group {
            if horizontalSizeClass == .regular {
                WideSidebarLayout(
                    lists: lists, navigation: $navigation, account: gate?.account,
                    accessory: showsAccessory ? accessory : nil, continuity: continuity,
                    prefersSidebar: $prefersSidebar, onOpenTask: openTask
                ) {
                    sheets.showSettings()
                }
                .environment(\.wideTaskList, commands)
            } else {
                // Select mode has its own bar instead of Add Task (audit E-15/H-6).
                PhoneTabs(
                    lists: lists, navigation: $navigation, account: gate?.account,
                    accessory: accessory, showsAccessory: showsAccessory && !isSelecting, continuity: continuity,
                    onOpenTask: openTask
                ) {
                    sheets.showSettings()
                }
                .onPreferenceChange(TaskSelectionActiveKey.self) { isActive in isSelecting = isActive }
            }
        }
        .environment(\.searchFieldRequest, searchField)
        .environment(\.openTaskDetail, OpenTaskDetailAction(commands))
        .sheet(item: $sheets.settings, onDismiss: followUpAfterSettings) { request in
            settings(from: request.page)
        }
        .combinedListsSheet(isPresented: $sheets.showsCombinedLists)
        .sidebarEditorSheet(isPresented: $sheets.editsSidebar)
        // Open Today, Open Inbox and a task picked in Spotlight (WP-50). Only once
        // restored, so the stored navigation never overwrites the request.
        .takesOpenRequests(openRequest)
    }

    private func openRequest(_ request: OpenRequest) {
        sheets.dismissAll()
        pendingStartProject = nil
        if case let .task(id) = request { noteRequest(id) }
        if case let .list(place) = request { return openWidgetList(place) }
        navigation = navigation.opening(request)
    }

    /// The list of a tapped widget (issue #128). A place of its own only once it was looked up: until
    /// then, and when it is gone, the window stays where it is.
    private func openWidgetList(_ place: WidgetListPlace) {
        guard let serverNavigation, let accounts = serverAccounts else { return }
        serverNavigation.open(widgetList: place, in: lists, accounts: accounts) {
            navigation = navigation.opening(.inbox)
        }
    }

    private var accessory: PhoneAccessory {
        PhoneAccessory(
            context: quickAddContext(navigation.selection), undo: lists.undo,
            hidesQuickAddConfirmation: hiddenQuickAddConfirmation != nil
                && hiddenQuickAddConfirmation == quickAdd.lastSaved?.id)
    }

    private func settings(from page: SettingsPage?) -> SettingsSheet {
        SettingsSheet(
            account: gate?.account, status: lists.status, onSignOut: signOutAction, onSignIn: signInAction,
            onboarding: onboardingActions, start: page)
    }

    // MARK: - Servers and workspaces

    private var place: AccountPlace {
        AccountPlace(account: gate?.account, accounts: serverAccounts, workspaces: lists.workspaces)
    }

    /// An iPhone's rows are the Projects tab's. An iPad has a sidebar, whatever the window's
    /// width is now; so has an iPhone while it is wide.
    private var editsProjectsTab: Bool {
        horizontalSizeClass != .regular && UIDevice.current.userInterfaceIdiom != .pad
    }

    /// What the menu bar's items for servers act on.
    private var windowServers: WindowServers? {
        guard let serverAccounts, let serverNavigation else { return nil }
        return WindowServers(accounts: serverAccounts, navigation: serverNavigation, workspaces: lists.workspaces)
    }

    // MARK: - Accessory and Quick Add

    /// A pushed task detail and Trash use the full content area. Active task lists keep the
    /// accessory, including a pushed project, and at regular width also beside an open task.
    private var showsAccessory: Bool {
        !navigation.path(for: navigation.selection).contains { route in
            switch route {
            case .task: horizontalSizeClass != .regular
            case .trash: true
            default: false
            }
        }
    }

    /// Where Quick Add captures from a tab: the open project, else due today on Today,
    /// else the marked day on Upcoming, else the Inbox. Never a project the user may only
    /// view (issue #159): capture from there lands in the Inbox.
    private func quickAddContext(_ destination: Destination) -> QuickAddContext {
        var context = QuickAddContext(destination: destination, path: navigation.path(for: destination))
        if lists.team.isReadOnly(context.initialProjectID) { context = .inbox }
        if destination == .upcoming, context.initialProjectID == nil {
            return .day(lists.upcoming.effectiveSelection)
        }
        return context
    }

    // MARK: - The regular-width layout and the menu bar

    /// What the lists and the menu bar's commands depend on (``ShellCommands``).
    private var shownToCommands: ShellCommands.Shown {
        ShellCommands.Shown(
            isActive: hasRestored && !sheets.isPresenting,
            isRegular: horizontalSizeClass == .regular,
            newTaskContext: showsAccessory ? quickAddContext(navigation.selection) : nil,
            supportsMultipleWindows: supportsMultipleWindows)
    }

    // MARK: - Settings

    /// Sign Out in Settings closes the sheet first, then asks (the sign-in gate's
    /// question, which names unsent changes) over the shell. `nil` without a gate.
    private var signOutAction: (@MainActor () -> Void)? {
        // On the demo data there is no account to sign out of (issue #193).
        guard gate != nil, onboarding?.usesDemoData != true || gate?.account != nil else { return nil }
        return closeSettings(then: .signOut)
    }

    /// "Sign In Again…" of a server: the sign-in opens over the shell, so Settings closes first.
    private var signInAction: (@MainActor (StoredAccount.ID) -> Void)? {
        guard serverAccounts != nil, serverNavigation != nil else { return nil }
        return { id in closeSettings(then: .signIn(id))() }
    }

    /// Show Welcome, and Connect a Server on the demo data (issue #193); `nil` without the
    /// onboarding (previews).
    private var onboardingActions: SettingsOnboardingActions? {
        guard let onboarding else { return nil }
        return SettingsOnboardingActions(
            isDemo: onboarding.usesDemoData && gate?.account == nil,
            showWelcome: closeSettings(then: .showWelcome),
            connectServer: closeSettings(then: .connectServer))
    }

    /// Closes the sheet and remembers what to do once it has closed.
    private func closeSettings(then followUp: SettingsFollowUp) -> @MainActor () -> Void {
        let sheets = sheets
        let afterSettings = $afterSettings
        return {
            afterSettings.wrappedValue = followUp
            sheets.settings = nil
        }
    }

    private func followUpAfterSettings() {
        guard let followUp = afterSettings else { return }
        afterSettings = nil
        switch followUp {
        case .signOut:
            // Counted fresh from the store, refused changes included (issue #154), like the Mac,
            // with what the share sheet and the widgets saved and the app has not taken in (audit 1).
            let (repository, gate) = (lists.repository, gate)
            Task {
                await gate?.requestSignOut(counting: { await UnsentChanges.count(in: repository) })
            }
        case let .signIn(server):
            if let serverAccounts { serverNavigation?.switchServer(to: server, accounts: serverAccounts) }
        case .showWelcome:
            onboarding?.showAgain(isSignedIn: gate?.account != nil)
        case .connectServer:
            onboarding?.connectServer()
        }
    }

    // MARK: - Navigation state

    private var storedNavigation: Data { navigationStore?.wrappedValue ?? sceneNavigation }

    private func store(_ data: Data) {
        if let navigationStore { navigationStore.wrappedValue = data } else { sceneNavigation = data }
    }

    private var sceneExposure: AccountContentExposure {
        serverAccounts?.sceneExposure(for: lists) ?? .allowed
    }

    /// The window's storage outlives this content: after a change of account it is the next
    /// account's (issue #54). So only content of the open account writes to it.
    private func storeNavigation(_ state: NavigationState) {
        if showsOpenAccount { store(state.encoded(for: lists.owner, exposure: sceneExposure) ?? Data()) }
    }

    /// Whether this content's account is the open one: not one that is on its way out of the
    /// window, and not what stands in until the account's data is open
    /// (``RouteOwner/standsInForAccount(of:)``). Always without accounts (previews, tests).
    private var showsOpenAccount: Bool {
        guard !lists.owner.standsInForAccount(of: gate) else { return false }
        guard let serverAccounts else { return true }
        return serverAccounts.repository as AnyObject === lists.repository as AnyObject
    }

    /// A tapped reminder notification (issue #156): the task's detail on top of the open
    /// tab, unless it is already there.
    private func openTask(_ id: TaskID) {
        noteRequest(id)
        navigation = navigation.opening(.task(id))
    }

    /// Until the workspace is known, the next ``enterWorkspace()`` can drop what was
    /// restored; the task just asked for has to outlast that.
    private func noteRequest(_ id: TaskID) {
        pendingStartProject = nil
        if lists.workspaces.scopeID == nil { requestedTask = id }
    }

    /// Closes what another workspace's lists left open, in every tab.
    private func enterWorkspace() {
        guard let workspace = lists.workspaces.scopeID else { return }
        navigation = navigation.entering(workspace, keeping: requestedTask)
        requestedTask = nil
    }

    private func openStartProject() async {
        guard let id = pendingStartProject else { return }
        // The switcher and projects observe independently. Get the scope even when
        // the switcher hasn't received its first value yet.
        let scope: WorkspaceScope
        if let scoped = lists.repository as? WorkspaceScopedRepository {
            guard let current = try? await scoped.currentScope() else { return }
            scope = current
        } else {
            scope = .everything
        }
        guard !Task.isCancelled, pendingStartProject == id else { return }
        pendingStartProject = nil
        guard let project = lists.projects.project(id), !project.isArchived, scope.contains(project),
            navigation.selection == .today, navigation.paths.isEmpty
        else { return }
        navigation = StartPage.navigation(to: .project(id), workspace: scope.current ?? scope.workspaces.first?.id)
    }

    private func restore() {
        if !resetsNavigation && storedNavigation.isEmpty {
            let item = StartPage.choice(for: lists.owner)
            if case let .project(id) = item {
                pendingStartProject = id
            } else {
                navigation = StartPage.navigation(to: item)
            }
        } else if !resetsNavigation {
            // Projects, tasks and labels come back only for the owner that stored them
            // (issue #54): another account's object with the same ID is never opened.
            navigation = NavigationState.decoded(from: storedNavigation, for: lists.owner, exposure: sceneExposure)
        }
        enterWorkspace()
        #if DEBUG
        // Exercise the same Inbox restoration with and without a sign-in notice.
        if resetsNavigation, ProcessInfo.processInfo.arguments.contains("--fixtures"),
            let anchor = UserDefaults.standard.string(forKey: "OpenTodoFixtureInboxAnchor")
        {
            navigation.selection = .inbox
            navigation.setScrollAnchor(anchor, for: .inbox)
        }
        #endif
        // Start the split view with its final columns. Delivering this in the first
        // layout's onAppear can let its initial sidebar state close the new inspector.
        if takesRequests, showsOpenAccount, let request = AppIntentBridge.shared.takeOpenRequest(for: lists.owner) {
            openRequest(request)
        }
        // Another owner's search text is gone from the window now, not at the next change.
        storeNavigation(navigation)
        lists.search.query = navigation.searchQuery
        commands.attach(navigation: $navigation, openWindow: openWindow, sheets: sheets, servers: windowServers)
        hasRestored = true
    }
}

extension UndoCoordinator {
    /// Registers every change with the window's undo stack (⌘Z, Shake to Undo) and reads it
    /// out.
    /// - Parameter quickAdd: The shell's, whose confirmation makes way for a newer change.
    func registerSteps(with nativeUndo: NativeUndoRegistrar, quickAdd: QuickAddModel? = nil) {
        onPerform = { [weak self, nativeUndo] step in
            quickAdd?.dismissConfirmation()
            let message = UndoActionText.announcement(for: step.action)
            // Completions in a row are one step: it replaces the one before (issue #410).
            nativeUndo.register(step.id, name: message, replacesPrevious: step.mergesPrevious) {
                [weak self] id, isRedo in
                await self?.revert(id, action: step.action, isRedo: isRedo)
            }
            ActionAnnouncement.success(message).post()
        }
        // A deletion whose item was restored from the Trash leaves ⌘Z and Shake to Undo too.
        onWithdraw = { [nativeUndo] id in nativeUndo.withdraw(id) }
        onRevert = { action, isRedo in
            quickAdd?.dismissUndone()
            TaskActionFeedback.postReversal(of: action, isRedo: isRedo)
        }
    }
}

extension QuickAddModel {
    /// Registers every save with the window's undo stack and reads it out, as `registerSteps`
    /// does for the other changes.
    func registerUndo(on nativeUndo: NativeUndoRegistrar, with undo: UndoCoordinator) {
        onSave = { [weak self, weak undo, nativeUndo] saved in
            guard let self else { return }
            undo?.dismissLatestUndo()
            let message = QuickAddStatusText.announcement(for: saved, in: self)
            nativeUndo.register(saved.id, name: String(localized: "Add Task", table: "QuickAdd")) {
                [weak self, weak undo] id, isRedo in
                guard let inverse = await self?.undo(id) else { return nil }
                // What an earlier undo took back is not what Redo does next.
                undo?.dismissUndone()
                if isRedo, undo?.latestUndo == nil {
                    self?.confirmRedo(of: QuickAddSavedTask(id: inverse, task: saved.task))
                }
                let text = TaskActionFeedback.reversal(message, isRedo: isRedo, locale: TaskActionFeedback.appLocale)
                ActionAnnouncement.success(text).post()
                return inverse
            }
            ActionAnnouncement.success(message).post()
        }
    }
}

/// Undo on a pushed task detail, where the accessory is off. Undo stays in the toolbar
/// after its navigation subtitle ("Deadline changed", issue #178) expires, and then names the
/// change before it undoes it, as in the accessory (``UndoOfferButton``, issue #135). The
/// subtitle is also what UI tests read, because XCUITest
/// does not expose a toolbar button's accessibility value.
struct DetailUndo: ViewModifier {
    let undo: UndoCoordinator

    @AppStorage(UndoButtonPreference.key) private var showsUndoButton = UndoButtonPreference.defaultValue
    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    func body(content: Content) -> some View {
        // Where a saved task went is said on the list it was added from.
        let offer = UndoOffer.current(undo: undo, quickAdd: quickAdd, hidesQuickAddConfirmation: true)
        content
            // An empty subtitle shows none (as in the Inbox).
            .navigationSubtitle(offer.flatMap { $0.showsText ? $0.text : nil } ?? Text(verbatim: ""))
            .toolbar {
                if showsUndoButton, let offer {
                    ToolbarItem(placement: .topBarTrailing) {
                        UndoOfferButton(
                            offer: offer,
                            control: CaptureStatusPlacement.UndoControl(
                                isEnabled: true, showsText: offer.showsText, isVoiceOverRunning: voiceOverEnabled),
                            undo: undo
                        ) {
                            Label {
                                offer.title
                            } icon: {
                                Image(systemName: offer.symbolName)
                            }
                        }
                        .accessibilityValue(offer.text)
                    }
                }
            }
    }
}

/// ⌘Z on a hardware keyboard, for the whole shell (issue #385).
///
/// The visible Undo buttons carry the shortcut too, but they live in the tab bar's
/// bottom accessory and in a pushed detail's toolbar, which the system hosts apart from
/// the shell's own view tree. Back on a list after the detail closed on Delete, ⌘Z did
/// nothing in the UI test, while the button itself worked. This button is part of the
/// shell itself, so the shortcut does not depend on which bar shows Undo. It is not
/// shown, not hit and not read out; it does what the visible buttons do, on the same
/// undo stack, and is off while there is nothing to undo, so ⌘Z stays with a text field
/// then. It works the same without the Undo button (``UndoButtonPreference``).
struct ShellKeyboardUndo: View {
    let undo: UndoCoordinator
    let quickAdd: QuickAddModel?
    let nativeUndo: NativeUndoRegistrar

    var body: some View {
        Button {
            guard nativeUndo.isActive, !nativeUndo.undo() else { return }
            Task {
                if undo.latestUndo != nil { await undo.undo() } else { await quickAdd?.undoLastSave() }
            }
        } label: {
            Text("Undo")
        }
        .keyboardShortcut("z", modifiers: .command)
        .disabled(undo.latestUndo == nil && quickAdd?.lastSaved == nil)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// ⌘N on a hardware keyboard opens Quick Add for the list on screen, as the Add Task
/// control does and as on the Mac (issue #413). Like ``ShellKeyboardUndo`` it is part of
/// the shell, since the tab bar's accessory is hosted apart from it; it is not shown, not
/// hit and not read out. Off where Add Task is off (a task's detail, Trash), under
/// Settings and while Quick Add is open. Holding ⌘ lists it as "Add Task".
private struct ShellKeyboardNewTask: View {
    let quickAdd: QuickAddModel
    let context: QuickAddContext
    let isEnabled: Bool

    var body: some View {
        Button {
            quickAdd.present(in: context, from: QuickAddAccessoryButton.sourceID)
        } label: {
            Text("Add Task", tableName: "QuickAdd")
        }
        .keyboardShortcut("n", modifiers: .command)
        .disabled(!isEnabled || quickAdd.isPresented)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var phoneUndo: NativeUndoRegistrar?
}

#Preview("Shell") {
    PhoneShell(repository: FixtureScenario.sample.makeRepository())
}

// iPhone Duo (issue #187): the simulator shows only the cover display (folded); the
// inner display (open) is checked here and in the design system's DuoSnapshotTests. The
// size classes are an assumption until checked on a device (DuoDisplay).
#Preview("iPhone Duo, folded (466 × 678 pt)", traits: .fixedLayout(width: 466, height: 678)) {
    PhoneShell(repository: FixtureScenario.sample.makeRepository())
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, .regular)
}

#Preview("iPhone Duo, open (951 × 669 pt)", traits: .fixedLayout(width: 951, height: 669)) {
    PhoneShell(repository: FixtureScenario.sample.makeRepository())
        .environment(\.horizontalSizeClass, .regular)
        .environment(\.verticalSizeClass, .regular)
}

#Preview("iPhone Duo, open, German, largest text", traits: .fixedLayout(width: 951, height: 669)) {
    PhoneShell(repository: FixtureScenario.sample.makeRepository(language: .german))
        .environment(\.locale, Locale(identifier: "de_DE"))
        .environment(\.horizontalSizeClass, .regular)
        .environment(\.verticalSizeClass, .regular)
        .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Shell, German, largest text") {
    PhoneShell(repository: FixtureScenario.sample.makeRepository(language: .german))
        .environment(\.locale, Locale(identifier: "de_DE"))
        .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Offline with cache, dark, largest text") {
    PhoneShell(repository: FixtureScenario.offline.makeRepository())
        .previewVariant(PreviewVariant(colorScheme: .dark, dynamicTypeSize: PreviewVariant.largestTextSize))
}

#Preview("Failed sync, increased contrast") {
    PhoneShell(repository: FixtureScenario.failingSync.makeRepository())
        .previewVariant(PreviewVariant(increasedContrast: true, reduceTransparency: true))
}

#Preview("Empty") {
    PhoneShell(repository: FixtureScenario.empty.makeRepository())
}

#Preview("Settings") {
    let lists = TaskLists(repository: FixtureScenario.failingSync.makeRepository())
    SettingsSheet(account: .placeholder, status: lists.status, onSignOut: {})
        .task { await lists.run() }
}

#Preview("Task detail, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        TaskDetailScreen(lists: lists, taskID: "fixture-en-long-title", initialTask: nil)
    }
    .task { await lists.run() }
    .dynamicTypeSize(PreviewVariant.largestTextSize)
}
#endif
