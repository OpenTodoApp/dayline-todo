#if os(macOS)
import AppKit
import Observation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// Quick Entry (WP-43, docs/ux-concept.md §3.3): Quick Add in a floating panel over
/// whatever app is in front, so a task can be captured from anywhere on the Mac.
///
/// - **Opens from** the keyboard shortcut recorded in Settings › Shortcuts (``shortcut``, a
///   global hot key, issue #309; ⌃⌥⌘Space unless the user changed it), the New Task App
///   Shortcut (`OpenQuickAddIntent`, which runs in the background on the Mac and is routed
///   here by ``QuickAddIntentBridge``), which the user can also bind to a key in the
///   Shortcuts app (docs/help/mac-quick-entry.md), from File › Quick Entry, and from the
///   optional menu bar item (``QuickEntryMenuBarItem``, off by default).
/// - **Signed out** (``QuickAddIntentBridge`` has no repository): the panel says "Sign in
///   to OpenTodo first" and offers Open OpenTodo (``QuickEntrySignInView``).
/// - **The form** is the app's ``QuickAddView`` on its own ``QuickAddModel``, on the
///   same repository as the windows (``QuickAddIntentBridge/repository``, the account's):
///   one `create` command, to the Inbox or the chosen project. No other data path.
///   Return saves and closes; Esc closes (asking first for an edited draft, like
///   Quick Add everywhere). The draft has its own file, so it survives the app being
///   terminated without touching the windows' Quick Add draft. Like that one, it belongs
///   to the account (``AppQuickAddDraft/quickEntryStore``, in the account's data folder):
///   sign-out deletes it, and another account never sees it (issue #123). When the app sets
///   another repository, the panel closes and its ``QuickEntrySession`` ends at once; the
///   next one starts on the new account. Typing writes
///   it at most twice a second (issue #253); the panel writes what is still only in
///   memory when it closes or stops being the key window, and the app when it resigns
///   active or terminates (``AppQuickAddDraft/flush()``). The panel takes typing while
///   OpenTodo itself stays inactive, so no change of the app's scene phase or
///   activation covers it; quitting does, however OpenTodo is quit (⌘Q, the Dock, logging
///   out), since the app writes the drafts before it terminates.
/// - **An encrypted account** (issue #81) has the form only while its session is unlocked and
///   the Mac's screen is not locked, as Siri may add tasks then (``showsForm(for:in:)``). The
///   account's policy stays unknown meanwhile, so nothing else outside the windows shows or
///   exports anything of it. The panel asks at every opening, for the open account's own
///   repository. When the session is not unlocked any more, the form goes at once and its
///   ``QuickEntrySession`` ends (``sessionDidLock()``). The draft is never written to disk: the
///   account's store keeps it in memory (`AccountDrafts`), so it is back after an unlock, and
///   gone with the account or the app.
/// - **An interrupted save** (issue #59): the app can end after a task was stored and before
///   its draft was removed. The panel asks about a draft left on disk as soon as the account
///   is open, not only when it is shown (``checkStoredDraft()``), as a window's Quick Add does.
/// - **Services** › New Task in Dayline (audit F-20, ``MacServiceProvider``) opens the panel
///   with the selected text's first line added to the title and the rest attached as the
///   task's notes (``QuickAddModel/attachedNotes``). Those notes are never written to
///   the draft's file. They go when the task is saved, when the panel closes or is
///   cancelled, and with the session when the account changes.
///   What a Service sends while a task is being saved waits for that save, so it is part of
///   the next task and not lost with the one before.
/// - **Another server** (issue #59): the form's destination menu opens another account
///   (``switchDestination(_:workspace:model:)``). The form takes no typing meanwhile: what is
///   typed belongs to the server that was chosen, not to the draft of the one before. When
///   that server or workspace can't be opened, the panel comes back and says so
///   (``QuickEntrySwitch/problem``), next to where a task goes now.
/// - **Undo** (issue #106): every saved task is handed to a window (``undoHandoff``);
///   the active window registers it like its own Quick Add's, so Edit › Undo Add Task
///   (⌘Z) there removes it and Redo brings it back, until the account changes or locks.
/// - **The panel** is an `NSPanel` with the `.nonactivatingPanel` style. AppKit:
///   "The window is a panel or a subclass of NSPanel that does not activate the owning
///   app" (`NSWindow.StyleMask.nonactivatingPanel`). It is made key without
///   activating OpenTodo, so typing goes to it while the app the user was in stays
///   active, and closing it leaves the keyboard focus there; the main window is not
///   brought forward. The borderless panel opts into keyboard focus (`canBecomeKey`).
///   It keeps its window title and accessibility identifier for UI tests and window
///   capture (ux-concept §8, F5). Panels hide when their app deactivates unless told otherwise
///   (`NSWindow.hidesOnDeactivate`: "the default value for NSPanel is true"), so it is
///   switched off: the panel is shown while another app is active. Hiding the app (⌘H)
///   hides every window that can hide (`NSWindow.canHide`), and the shortcut would then
///   show nothing until OpenTodo is unhidden; the panel doesn't hide (audit F-7).
/// - **Screens** (U4, issue #47): the panel opens on the screen the user works on, inside
///   its visible frame, and its content never grows past that frame: what doesn't fit
///   scrolls (``QuickEntryPlacement``, ``QuickEntryRoom``). When its content grows, a
///   display is disconnected or the Dock moves, it moves back inside a visible frame; when
///   it is opened again from another screen, it moves there. Only its frame changes: what
///   was typed, the focus and the field's undo stay.
/// - **⌘Z** undoes the typing in the panel's text first, while there is typing to undo
///   (``QuickEntryPanel``); with none, Edit › Undo acts as everywhere else.
@MainActor
final class QuickEntryController {
    static let shared = QuickEntryController()
    weak var accounts: AppAccounts?

    /// The floating panel has no window's ServerNavigation. Its old form is
    /// invalidated by the bridge and a fresh one opens on the selected account.
    func switchDestination(_ target: StoredAccount, workspace: WorkspaceID?, model: QuickAddModel) {
        guard let accounts, let active = accounts.session, session?.model === model,
            !model.isEdited, !model.isSaving, model.attachedNotes == nil
        else { return }
        let source = active.account?.id
        switchDestination {
            let problem = await self.open(target, workspace: workspace, in: active)
            // Another account was opened from elsewhere meanwhile: that choice stands.
            let current = active.account?.id
            return current == source || current == target.id ? .shown(problem) : .superseded
        }
    }

    /// How a change of server from the panel ended.
    enum SwitchResult {
        /// The panel shows where a task goes now, with what went wrong, if anything did.
        case shown(Text?)
        /// Something else was opened meanwhile; the panel stays as that left it.
        case superseded
    }

    /// Runs `change` while the form takes no typing, then shows the panel again.
    func switchDestination(_ change: @escaping @MainActor () async -> SwitchResult) {
        guard !destination.isChanging else { return }
        destination.problem = nil
        destination.isChanging = true
        Task {
            let result = await change()
            destination.isChanging = false
            guard case let .shown(problem) = result else { return }
            // The same form is still there after a refusal, without the keyboard focus it had.
            if let panel, panel.isVisible, shownContent == .form { install(.form, in: panel) }
            await present(from: .menu)
            guard let problem, shownContent == .form else { return }
            destination.problem = problem
            NSSound.beep()
        }
    }

    /// Opens `target` and `workspace` there.
    /// - Returns: Why they are not open; `nil` when they are.
    private func open(_ target: StoredAccount, workspace: WorkspaceID?, in active: AccountSession) async -> Text? {
        guard !active.isInTransition, !active.isChangingServer, !active.gate.isRenewingSignIn else {
            return ServerSwitchProblem.busy.message
        }
        guard active.canShowCombinedLists, active.enrolledAccounts.contains(target),
            target.account.encryptionEnabled == false
        else { return ServerSwitchProblem.unavailable.message }
        guard target.status == .active else { return ServerSwitchProblem.signIn.message }
        do {
            try await active.switchServer(to: target.id)
        } catch {
            return ServerSwitchProblem(error).message
        }
        await active.waitUntilOpened()
        guard active.account == target, active.canShowCombinedLists,
            let scoped = bridge.repository as? WorkspaceScopedRepository
        else { return ServerSwitchProblem.unavailable.message }
        guard let workspace else { return nil }
        let request = ServerNavigation.Request(workspace: workspace, owner: .account(target.id))
        guard let scope = try? await scoped.currentScope(), active.account == target,
            bridge.repository as AnyObject? === scoped,
            ServerNavigation.canOpen(request, owner: .account(target.id), scope: scope)
        else { return Text("This server or workspace is no longer available.", tableName: "Servers") }
        scoped.selection.choose(workspace)
        return nil
    }

    /// What opened the panel.
    enum Source {
        /// File › Quick Entry, inside the app.
        case menu
        /// The New Task App Shortcut, usually from a key bound in Shortcuts.
        case shortcut
        /// The menu bar item.
        case menuBarItem
        /// New Task in the Dock menu (``MacDockMenu``).
        case dockMenu
        /// The global keyboard shortcut from Settings (issue #309), pressed in any app.
        case globalShortcut
        /// Services › New Task in Dayline, chosen in another app with text selected (audit
        /// F-20, ``MacServices``).
        case service
    }

    /// The panel's identifier, for UI tests and the accessibility tree.
    static let panelIdentifier = "quick-entry"

    /// Tasks saved from the panel, until a window takes them onto its undo stack
    /// (`quickAddHost(_:)`).
    let undoHandoff = QuickAddUndoHandoff()

    /// The global keyboard shortcut (issue #309); Settings › Shortcuts records it. Registered
    /// from launch, since the commands hold this controller.
    let shortcut: QuickEntryShortcutModel

    /// The open repository's Quick Entry, from the first time the panel shows its form, or from
    /// the start when a draft was left on disk (``checkStoredDraft()``), until the app sets
    /// another repository or the encrypted account it belongs to locks.
    private(set) var session: QuickEntrySession?
    /// What takes the undo steps of ``undoHandoff``'s saves off the windows' stacks again.
    var undoScope: RepositoryUndoScope? { session?.undoScope }

    private(set) var panel: NSPanel?
    /// How large the panel's content may get on its screen (U4).
    let room = QuickEntryRoom()
    /// A change of server from the panel's destination menu.
    let destination = QuickEntrySwitch()
    /// Follows the lock of the encrypted account that had a form (``followLock(of:)``), until
    /// the app sets another repository.
    private var lockFollower: (target: IntentTarget, task: Task<Void, Never>)?
    private var resignKeyObserver: (any NSObjectProtocol)?
    private var frameObservers: [any NSObjectProtocol] = []
    private let screens: QuickEntryScreens
    private let bridge: QuickAddIntentBridge
    private let draftStore: @MainActor () -> any QuickAddDraftStore
    private var openedFrom: Source?
    private var openedAt = Date.distantPast
    private let activation = ActivationTracker()
    private let menuBarItem = QuickEntryMenuBarItem()

    /// - Parameters:
    ///   - bridge: Says which repository is open, and when it changes.
    ///   - draftStore: The open account's Quick Entry draft, read when a session starts.
    ///   - shortcut: The global shortcut's model.
    ///   - screens: The screens the panel goes on: the system's, or a test's.
    init(
        bridge: QuickAddIntentBridge, draftStore: @escaping @MainActor () -> any QuickAddDraftStore,
        shortcut: QuickEntryShortcutModel, screens: QuickEntryScreens = .system
    ) {
        self.bridge = bridge
        self.draftStore = draftStore
        self.shortcut = shortcut
        self.screens = screens
        bridge.onRepositoryChange = { [weak self] in self?.repositoryDidChange() }
    }

    isolated deinit {
        lockFollower?.task.cancel()
        let center = NotificationCenter.default
        if let resignKeyObserver { center.removeObserver(resignKeyObserver) }
        for observer in frameObservers { center.removeObserver(observer) }
    }

    private convenience init() {
        let registrar = CarbonShortcutRegistrar()
        self.init(
            bridge: .shared, draftStore: { AppQuickAddDraft.quickEntryStore },
            shortcut: QuickEntryShortcutModel(store: UserDefaultsQuickEntryShortcutStore(), registrar: registrar))
        activation.start()
        menuBarItem.onOpen = { [weak self] in self?.show(from: .menuBarItem) }
        menuBarItem.start()
        registrar.onPress = { [weak self] in self?.show(from: .globalShortcut) }
        shortcut.start()
    }

    /// Shows the panel with the title focused, or brings it back if it is already
    /// shown, to the screen the user works on. `title` goes into the title, after anything
    /// already typed there, and `notes` are attached to the task, after any attached already
    /// (Services).
    func show(from source: Source, title: String? = nil, notes: QuickAddNotes? = nil) {
        Task { await present(from: source, title: title, notes: notes) }
    }

    /// Whether Quick Entry may show its form on `target` (issue #81).
    ///
    /// Where the session's policy (``QuickAddIntentBridge/applyPrivacy(_:)``) lets the
    /// account's projects be listed outside the windows, it only has to accept writes.
    /// ``IntegrationPrivacy/legacy``, every ordinary launch, always does. So does the policy of an
    /// account that was reported as encrypted: nothing of it is listed for the system, but the
    /// panel is Dayline's own and its draft stays in reach.
    ///
    /// An encrypted account's policy withholds everything, unlocked or not, and stays so. The
    /// panel is Dayline's own, so it asks the session itself, as the intents do: `target` has
    /// to be the open account's own repository, its session unlocked right now, and the screen
    /// not locked (``QuickAddIntentBridge/allowsWrites(in:)``).
    static func showsForm(for target: IntentTarget, in bridge: QuickAddIntentBridge) -> Bool {
        guard bridge.isEncrypted(target) else {
            return target.isSame(as: bridge.intentTarget) && bridge.privacy.allowsWrites(for: target.owner)
        }
        return bridge.isSessionUnlocked?(target) == true && bridge.allowsWrites(in: target)
    }

    /// The panel's title once `text` is added to `typed`: the draft is never replaced, the
    /// text follows it after a space.
    static func title(_ typed: String, adding text: String) -> String {
        let kept = typed.trimmingCharacters(in: .whitespaces)
        return kept.isEmpty ? text : kept + " " + text
    }

    // MARK: - Showing and closing

    /// ``show(from:title:notes:)``, until the panel is on screen. Signed out, `title` and
    /// `notes` are dropped with the form.
    func present(from source: Source, title: String? = nil, notes: QuickAddNotes? = nil) async {
        // Whose form was asked for.
        let asked = bridge.intentTarget
        let askedEncrypted = isEncrypted(asked)
        // Without a repository (signed out) the panel says so and offers to open the app,
        // rather than saving into a placeholder. A database that is still opening is not
        // "signed out": the panel waits for it.
        await bridge.waitForAccount?()
        guard await waitForSession(from: source) else { return }
        if title != nil || notes != nil { await waitForForm() }
        let content: Content
        // Read after the suspension so an intervening account switch wins.
        if isFormWithheld {
            // Issue #81: the panel floats over other apps and would show the account's
            // project names and draft while the session keeps its content in the windows
            // (locked, paused or still verifying). Nothing is read or kept: text sent by
            // Services is dropped, as it is signed out.
            content = .unavailable
        } else if let target = bridge.intentTarget {
            let entry = form(on: target)
            entry.model.present(in: .inbox)
            // Text sent to an encrypted account never moves on to another one, whose draft may
            // be a file, nor does text move into an encrypted account.
            let isSameAccount = asked == nil || target.isSame(as: asked)
            if isSameAccount || (!askedEncrypted && !isEncrypted(target)) {
                if let title { entry.model.title = Self.title(entry.model.title, adding: title) }
                if let notes { entry.model.attachNotes(notes) }
            }
            content = .form
        } else {
            content = .signIn
        }
        display(content, from: source)
    }

    /// Puts `content` on the panel and the panel in front.
    private func display(_ content: Content, from source: Source) {
        let panel = panel ?? makePanel()
        self.panel = panel
        if panel.isVisible {
            if content != shownContent { install(content, in: panel) }
            // Shown already, perhaps on another screen or half off one: it comes to the
            // screen the user works on, with what was typed.
            keepReachable(panel, movingTo: screens.active())
        } else {
            openedFrom = source
            openedAt = Date()
            // The room first, so the content's first size already fits the screen.
            let screen = screens.active() ?? screens.all().first
            if let screen { fitRoom(to: screen) }
            // A fresh view each time, so the title gets the focus again.
            install(content, in: panel)
            place(panel, on: screen)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Whether the open account's form may not be shown outside the windows now.
    private var isFormWithheld: Bool {
        bridge.intentTarget.map { !Self.showsForm(for: $0, in: bridge) } ?? false
    }

    /// Whether the policy keeps what `target` holds in the app: an encrypted account.
    private func isEncrypted(_ target: IntentTarget?) -> Bool {
        target.map { bridge.isEncrypted($0) } ?? false
    }

    /// Right after the app started, an encrypted account is only known to be unlocked after its
    /// first exchange. The panel says at once that it has no form yet, since offline there is
    /// none, and waits for that briefly (``QuickAddIntentBridge/waitForSession``).
    /// - Returns: `false` when the panel was closed meanwhile: it does not come back by itself.
    private func waitForSession(from source: Source) async -> Bool {
        guard isFormWithheld, isEncrypted(bridge.intentTarget), let wait = bridge.waitForSession else { return true }
        display(.unavailable, from: source)
        await wait()
        return panel?.isVisible == true
    }

    /// Until the open account's form takes text for a new task: no save is running, and a
    /// stored draft that was saved already is out of the way.
    private func waitForForm() async {
        while !isFormWithheld, let target = bridge.intentTarget {
            let entry = form(on: target)
            await entry.model.waitUntilReady()
            // Not the form of an account that was left, or locked, meanwhile.
            if session === entry { return }
        }
    }

    /// Hides the panel. If OpenTodo became active just to show it (for example when
    /// the system launched the app for the App Shortcut), the app the user was in
    /// becomes active again.
    func close() {
        close(returningFocus: true)
    }

    private func close(returningFocus: Bool) {
        // Text Services sent goes with this task only: not into the next time the panel opens.
        session?.model.removeAttachedNotes()
        guard let panel, panel.isVisible else { return }
        session?.flushDraft()
        removeContent(from: panel)
        if returningFocus, openedFrom == .shortcut || openedFrom == .globalShortcut || openedFrom == .service,
            NSApp.isActive,
            let previous = activation.appActiveBeforeOpenTodo(activatedAround: openedAt)
        {
            NSApp.yieldActivation(to: previous)
            _ = previous.activate(from: NSRunningApplication.current, options: [])
        }
        openedFrom = nil
    }

    /// The app set another repository, or none: the panel closes and its session ends, so
    /// opening it again starts on the new account. Also while the panel is hidden with the
    /// app, since unhiding would bring the old form back. The focus stays where it is: the
    /// user is signing in or out in OpenTodo.
    private func repositoryDidChange() {
        lockFollower?.task.cancel()
        lockFollower = nil
        endSession()
        if let panel { removeContent(from: panel) }
        openedFrom = nil
        // Not before this returns: the app names the account's draft store after its repository.
        Task { [weak self] in self?.checkStoredDraft() }
    }

    /// The encrypted account of the form is not unlocked any more (issue #81): its session ends,
    /// and a panel that shows the form says instead that the account's content stays in the
    /// windows. What was typed stays in the account's memory for the next unlock. Notes that
    /// Services sent go, as at every end of a session.
    private func sessionDidLock() {
        endSession()
        guard let panel, shownContent == .form else { return }
        guard panel.isVisible else {
            removeContent(from: panel)
            return
        }
        // "Discard this task?" belongs to the form.
        if let sheet = panel.attachedSheet { panel.endSheet(sheet) }
        destination.problem = nil
        install(.unavailable, in: panel)
    }

    private func endSession() {
        let ended = session
        session = nil
        ended?.invalidate()
    }

    /// Starts the session of an account that has a stored Quick Entry draft, which compares it
    /// with the stored task (``QuickAddModel``, "Saved once"). Left until the panel is shown,
    /// the user could rename, move or delete that task first; its old text would then differ
    /// from it, be offered as an unsaved task and be added a second time.
    ///
    /// Nothing is read while the account's form is withheld (issue #81); the panel then asks
    /// when it is shown.
    private func checkStoredDraft() {
        guard session == nil, !isFormWithheld, let target = bridge.intentTarget,
            draftStore().load()?.isEdited == true
        else { return }
        _ = form(on: target)
    }

    private func removeContent(from panel: NSPanel) {
        // "Discard this task?" is a sheet of the panel; left attached, it would come back
        // with the next content.
        if let sheet = panel.attachedSheet { panel.endSheet(sheet) }
        panel.orderOut(nil)
        panel.contentViewController = nil
        shownContent = nil
        destination.problem = nil
        installation += 1
    }

    /// "Open OpenTodo" in the signed-out message: closes the panel and brings the
    /// app forward with a window (a reopen, so a window opens if none is left), where
    /// the user can sign in.
    private func openApp() {
        close(returningFocus: false)
        Self.reopenApp()
    }

    /// Brings a window of Dayline forward for its question about a shared project
    /// (``QuickEntrySession/sharesTask(of:)``). A save that waits for the answer goes on without
    /// the panel, which floats over the window; refused, its draft is there the next time.
    private func openSharingWindow() {
        if session?.model.isSaving == true { close(returningFocus: false) }
        Self.reopenApp()
    }

    /// Brings the app forward, with a window if none is left, as a click on its Dock icon
    /// does.
    static func reopenApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: Bundle.main.bundleURL, configuration: configuration, completionHandler: nil)
    }

    // MARK: - Panel

    /// What the panel shows.
    enum Content {
        /// The Quick Add form.
        case form
        /// "Sign in to OpenTodo first" with Open OpenTodo.
        case signIn
        /// "Open Dayline to add tasks": the session keeps the account's content in the
        /// windows (issue #81), so the panel shows no form, project or draft.
        case unavailable
    }

    private(set) var shownContent: Content?
    /// Counts the contents, so a form that is gone can't close the panel of the next one: a
    /// form asks to close in a task of its own after its model was saved or discarded.
    private var installation = 0

    private func install(_ content: Content, in panel: NSPanel) {
        installation += 1
        let close: @MainActor () -> Void = { [weak self, installation] in
            guard let self, self.installation == installation else { return }
            // Opened again since its task was saved or discarded: the form is in use.
            if content == .form, self.session?.model.isPresented == true { return }
            self.close()
        }
        let hosting: NSViewController
        switch content {
        case .form:
            guard let session else { return }
            var openWindow: (@MainActor () -> Void)?
            if isEncrypted(session.target) { openWindow = { [weak self] in self?.openSharingWindow() } }
            hosting = hostingController(
                // Outside the app's scenes nothing else sets it, and the When picker would
                // read the placeholder's week start and tasks instead of the account's.
                QuickEntryView(
                    model: session.model, room: room, destination: destination, openSharingWindow: openWindow,
                    onClose: close
                )
                .environment(\.serverAccounts, accounts)
                .environment(\.repository, session.repository))
        case .signIn:
            let openApp: @MainActor () -> Void = { [weak self] in self?.openApp() }
            hosting = hostingController(QuickEntrySignInView(room: room, openApp: openApp, onClose: close))
        case .unavailable:
            let openApp: @MainActor () -> Void = { [weak self] in self?.openApp() }
            hosting = hostingController(
                QuickEntrySignInView(room: room, reason: .unavailable, openApp: openApp, onClose: close))
        }
        panel.contentViewController = hosting
        panel.setContentSize(hosting.view.fittingSize)
        shownContent = content
    }

    /// The panel is its own window, outside the app's scenes, so it sets the accent the
    /// user chose itself (`View.appAccent()`), as the windows do; without it Quick Add's
    /// chips and buttons would take the system's accent (issue #296).
    private func hostingController(_ view: some View) -> NSViewController {
        let hosting = NSHostingController(rootView: view.appAccent())
        hosting.sizingOptions = [.minSize, .intrinsicContentSize, .maxSize]
        return hosting
    }

    private func makePanel() -> NSPanel {
        let panel = QuickEntryPanel(
            contentRect: NSRect(x: 0, y: 0, width: QuickEntryView.width, height: 160),
            // A hidden title bar still adds to the hosting controller's minimum
            // window size. This panel has no chrome and uses its full frame.
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        panel.title = String(localized: "Quick Entry", table: "QuickEntry")
        panel.identifier = NSUserInterfaceItemIdentifier(Self.panelIdentifier)
        panel.setAccessibilityIdentifier(Self.panelIdentifier)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.becomesKeyOnlyIfNeeded = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isRestorable = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .utilityWindow
        // Over the app in front, on every Space and over full-screen apps.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Clicking into another app leaves the panel on screen but no longer key: what was
        // typed goes to disk now, as when the app leaves the foreground (issue #253).
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.flushDraft() }
        }
        // U4: content that grew (a long title, a failure, Services adding text while it is
        // open) and screens that changed (a display disconnected, the Dock moved or
        // resized) leave the panel inside a visible frame. A move alone (the user dragging it)
        // doesn't: the user may put it where they like.
        let center = NotificationCenter.default
        frameObservers = [
            center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.screensDidChange() }
            },
            center.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.screensDidChange() }
            },
        ]
        return panel
    }

    /// Centred, in the upper part of the screen the user is working on, inside its visible
    /// frame (``QuickEntryPlacement/openingFrame(for:)``).
    private func place(_ panel: NSPanel, on screen: QuickEntryScreen?) {
        guard let screen else {
            panel.center()
            return
        }
        panel.setFrame(screen.placement.openingFrame(for: panel.frame.size), display: false)
    }

    /// The panel's size or the screens changed: a shown panel stays where the user can
    /// reach it (``keepReachable(_:movingTo:)``).
    func screensDidChange() {
        guard let panel else { return }
        keepReachable(panel)
    }

    /// Keeps a shown panel where the user can reach it: on a screen that is still there,
    /// inside that screen's visible frame, and on `target` when that is another screen (it
    /// was opened again from there). Only its frame changes: its content stays, with what
    /// was typed, the focus, the field's undo and an open "Discard this task?".
    private func keepReachable(_ panel: NSPanel, movingTo target: QuickEntryScreen? = nil) {
        guard panel.isVisible else { return }
        let all = screens.all()
        let current = QuickEntryPlacement.screen(for: panel.frame, among: all)
        let frame: CGRect
        if let current, target == nil || target == current {
            fitRoom(to: current)
            frame = current.placement.reachable(panel.frame)
        } else if let screen = target ?? screens.active() ?? all.first {
            // Another screen, or none shows the panel any more (its display is gone).
            fitRoom(to: screen)
            frame = screen.placement.openingFrame(for: panel.frame.size)
        } else {
            return
        }
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    /// Lets the content grow as large as `screen` has room for. Set only on a change: each
    /// setting updates the panel's views.
    private func fitRoom(to screen: QuickEntryScreen) {
        let size = screen.placement.maxSize
        if room.maxSize != size { room.maxSize = size }
    }

    // MARK: - Repository and session

    /// The session of `target`: the open one, or a new one. ``repositoryDidChange()`` ends a
    /// session before another account's can start; one that is not of this very owner and
    /// repository would end here, before its form is used.
    private func form(on target: IntentTarget) -> QuickEntrySession {
        if let session, session.target.isSame(as: target) { return session }
        endSession()
        let made = QuickEntrySession(target: target, draftStore: draftStore(), undoHandoff: undoHandoff)
        made.model.allowsSaving = { [bridge] in Self.showsForm(for: target, in: bridge) }
        session = made
        followLock(of: target)
        return made
    }

    /// Ends the session of an encrypted account as soon as the account's own session stops being
    /// unlocked, whether or not the panel is shown. Unlocked again, a draft left from an
    /// interrupted save is checked, as when an account opens (``checkStoredDraft()``).
    private func followLock(of target: IntentTarget) {
        if let lockFollower, lockFollower.target.isSame(as: target) { return }
        lockFollower?.task.cancel()
        lockFollower = nil
        guard isEncrypted(target) else { return }
        let bridge = bridge
        let states = Observations { @MainActor in bridge.isSessionUnlocked?(target) == true }
        let task = Task { [weak self] in
            for await isUnlocked in states {
                guard !Task.isCancelled, let self else { return }
                if isUnlocked { self.checkStoredDraft() } else { self.sessionDidLock() }
            }
        }
        lockFollower = (target, task)
    }
}

/// Quick Entry's panel, where ⌘Z and ⇧⌘Z undo and redo the typing first (U4): while the
/// text that has the keyboard (the title) has typing to undo or redo, the keys act on it,
/// as in any text field. Edit › Undo could otherwise choose a window's newer task change
/// (``MacUndoMenu``), which is not in sight while the user types here. Without typing to
/// undo, the keys go on to Edit › Undo as before.
final class QuickEntryPanel: NSPanel {
    // Borderless windows need to opt in to receiving keyboard input.
    override var canBecomeKey: Bool { true }

    /// What a key equivalent does to the typing.
    enum TypingUndo: Equatable {
        case undo
        case redo

        /// The action Edit › Undo and Redo send along the responder chain.
        var selector: Selector {
            switch self {
            case .undo: Selector(("undo:"))
            case .redo: Selector(("redo:"))
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let action = Self.typingUndo(for: event), let text = firstResponder as? NSTextView, text.allowsUndo,
            let manager = text.undoManager, action == .undo ? manager.canUndo : manager.canRedo,
            text.tryToPerform(action.selector, with: self)
        {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘Z undoes, ⇧⌘Z redoes; any other key or modifier is not about the typing.
    static func typingUndo(for event: NSEvent) -> TypingUndo? {
        guard event.type == .keyDown, event.charactersIgnoringModifiers?.lowercased() == "z" else { return nil }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch modifiers {
        case .command: return .undo
        case [.command, .shift]: return .redo
        default: return nil
        }
    }
}

/// Remembers which app was active before OpenTodo, so closing a panel the App
/// Shortcut opened can give the focus back to it.
@MainActor
private final class ActivationTracker {
    private var lastActive: NSRunningApplication?
    private var beforeOpenTodo: NSRunningApplication?
    private var openTodoActivatedAt = Date.distantPast
    private var observer: (any NSObjectProtocol)?

    isolated deinit {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    func start() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current {
            lastActive = front
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.activated(app) }
        }
    }

    private func activated(_ app: NSRunningApplication?) {
        guard let app else { return }
        if app == .current {
            beforeOpenTodo = lastActive
            openTodoActivatedAt = Date()
        } else {
            lastActive = app
        }
    }

    /// The app that was active before OpenTodo, if OpenTodo became active close to
    /// `date` (shortly before the panel opened, or while it was opening).
    func appActiveBeforeOpenTodo(activatedAround date: Date) -> NSRunningApplication? {
        let offset = openTodoActivatedAt.timeIntervalSince(date)
        guard offset > -5, offset < 2, let app = beforeOpenTodo, !app.isTerminated else { return nil }
        return app
    }
}
#endif
