import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

// How the app presents Quick Add. One `QuickAddModel` per window:
//
//   iPhone (PhoneShell):
//     content.quickAddSheet(quickAdd, ramble: ramble)       // sheet + everything below
//     tabView.quickAddAccessory(context: …)                 // the "Add Task" accessory
//   Mac (window root and toolbar):
//     content.quickAddHost(quickAdd, ramble: ramble)        // restore, undo, Ramble, Shortcuts
//     addButton.quickAddPopover(quickAdd)                   // popover from the Add button
//     quickAdd.present(in: context)                         // ⌘N and the Add button
//
// Views below `quickAddHost` find the model as `@Environment(\.quickAdd)`.

/// Launch arguments for Quick Add.
///
/// `-OpenTodoResetQuickAddDraft YES` (and `-OpenTodoResetNavigation YES`, which UI tests pass
/// for a clean start): forget a stored draft at launch. Debug builds only: in Release both are
/// always off (audit I-14).
enum QuickAddLaunchOptions {
    #if DEBUG
    static let resetsDraft =
        UserDefaults.standard.bool(forKey: "OpenTodoResetQuickAddDraft")
        || UserDefaults.standard.bool(forKey: "OpenTodoResetNavigation")
    #else
    static let resetsDraft = false
    #endif
}

/// The draft stores Quick Add uses, which follow the account like the repository does
/// (issue #123): the signed-in account's drafts in its data folder, deleted at sign-out
/// (`AccountSession.quickAddDraftStore` and `quickEntryDraftStore`), or the fixtures' own
/// files. `AppAccounts` sets them from `OpenTodoApp.init()` and whenever the account's
/// repository changes, before the windows and the Mac's Quick Entry panel are rebuilt on
/// the new repository.
///
/// Every window's Quick Add shares one `CoalescingQuickAddDraftStore` around the account's
/// store, and the Mac's Quick Entry panel has one of its own (`QuickAddDraftSlot`), so
/// typing writes the file at most twice a second, not on every keystroke (WP-61, issue #32;
/// issue #253). Each window's Quick Add keeps a draft of its own on it
/// (`QuickAddWindowDrafts`, audit E-8). `flush()` writes both at
/// once: when the app leaves the foreground or resigns active (`AppAccounts.scenePhaseChanged`,
/// `OpenTodoApp`) and before it terminates (`OpenTodoApp`). The Quick Entry panel, which
/// takes typing while the app stays inactive, also writes its draft when it closes or
/// stops being the key window (`QuickEntrySession.flushDraft()`).
@MainActor
enum AppQuickAddDraft {
    private static let windows = QuickAddDraftSlot()
    private static let quickEntry = QuickAddDraftSlot()

    /// The windows' Quick Add draft.
    static var store: CoalescingQuickAddDraftStore { windows.store }
    /// The draft of the Mac's Quick Entry panel, apart from the windows' one.
    static var quickEntryStore: CoalescingQuickAddDraftStore { quickEntry.store }

    /// Quick Add's drafts go to `windows` and Quick Entry's to `quickEntry` from now on.
    /// What the previous stores have not written yet is written first, each into its own
    /// account (a closed account's store drops it).
    static func use(windows: any QuickAddDraftStore, quickEntry: any QuickAddDraftStore) {
        self.windows.use(windows)
        self.quickEntry.use(quickEntry)
    }

    /// Writes the drafts that are only in memory: the windows' and Quick Entry's.
    static func flush() {
        windows.flush()
        quickEntry.flush()
    }

    /// Where the app kept its one draft before issue #123, outside any account.
    static var unscopedFile: URL { applicationSupport.appendingPathComponent("QuickAdd/draft.json") }
    /// Where the Mac kept Quick Entry's draft before it followed the account, outside any
    /// account.
    static var unscopedQuickEntryFile: URL {
        applicationSupport.appendingPathComponent("QuickAdd/quick-entry-draft.json")
    }

    fileprivate static var applicationSupport: URL {
        (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
    }
}

extension FileQuickAddDraftStore {
    /// The draft file on fixture data, apart from every account's. Forgets the draft once
    /// at launch when a launch argument asks for it (``QuickAddLaunchOptions/resetsDraft``).
    static let fixtures: FileQuickAddDraftStore = {
        let store = FileQuickAddDraftStore(
            url: AppQuickAddDraft.applicationSupport.appendingPathComponent("OpenTodo/Fixtures/QuickAdd/draft.json"))
        if QuickAddLaunchOptions.resetsDraft {
            store.save(nil)
            store.discardEarlier()
        }
        return store
    }()

    /// Quick Entry's draft file on fixture data, next to ``fixtures`` and apart from every
    /// account's. Forgotten at launch under the same launch arguments.
    static let quickEntryFixtures: FileQuickAddDraftStore = {
        let store = FileQuickAddDraftStore(
            url: AppQuickAddDraft.applicationSupport.appendingPathComponent(
                "OpenTodo/Fixtures/QuickAdd/quick-entry-draft.json"))
        if QuickAddLaunchOptions.resetsDraft {
            store.save(nil)
            store.discardEarlier()
        }
        return store
    }()
}

extension QuickAddModel {
    /// Quick Add for one window, on the window's repository and projects, with the
    /// account's draft (``AppQuickAddDraft``) and the shared parser selection (issue #350).
    static func forApp(lists: TaskLists) -> QuickAddModel {
        let model = QuickAddModel(
            repository: lists.repository, projects: lists.projects, store: AppQuickAddDraft.store,
            parsing: QuickAddRecognition.parser(for: lists.repository),
            recognitionEnabled: { QuickAddRecognitionPreference.isEnabled() })
        // No project the user may only view is offered (issue #159).
        model.team = lists.team
        // A saved task's row comes in with a motion in this window only (audit U3).
        model.arrival = lists.undo.feedback.arrival
        return model
    }
}

extension EnvironmentValues {
    /// The window's Quick Add, set by `quickAddHost(_:ramble:)`. `nil` outside it.
    var quickAdd: QuickAddModel? {
        get { self[QuickAddKey.self] }
        set { self[QuickAddKey.self] = newValue }
    }

    /// The namespace the Add task control and the sheet share for the zoom transition.
    var quickAddNamespace: Namespace.ID? {
        get { self[QuickAddNamespaceKey.self] }
        set { self[QuickAddNamespaceKey.self] = newValue }
    }
}

private struct QuickAddKey: EnvironmentKey {
    static var defaultValue: QuickAddModel? { nil }
}

private struct QuickAddNamespaceKey: EnvironmentKey {
    static var defaultValue: Namespace.ID? { nil }
}

extension View {
    /// The window-level parts of Quick Add, on both platforms: the model in the
    /// environment, a draft left when the app was terminated opens again, the Ramble
    /// chip and sheet (issue #11), Shortcuts' Open Quick Add, and on
    /// the Mac Edit ▸ Undo Add Task, also for tasks saved from the Quick Entry panel
    /// (issue #106). Presenting is separate: `quickAddSheet(_:)` on
    /// iPhone, `quickAddPopover(_:)` on the Mac's Add button.
    func quickAddHost(_ model: QuickAddModel, ramble: RamblePresenter) -> some View {
        modifier(QuickAddHostModifier(model: model, ramble: ramble))
    }

    /// iPhone: ``quickAddHost(_:ramble:)`` plus the Quick Add sheet, as tall as its content and
    /// sitting on the keyboard (``QuickAddView`` sets the detent), growing from the Add
    /// task accessory.
    func quickAddSheet(_ model: QuickAddModel, ramble: RamblePresenter) -> some View {
        modifier(QuickAddSheetModifier(model: model)).quickAddHost(model, ramble: ramble)
    }

    /// Mac: Quick Add as a popover from this view, the toolbar's Add button. Return
    /// saves, Esc cancels (asking first for an edited draft).
    func quickAddPopover(_ model: QuickAddModel) -> some View {
        modifier(QuickAddPopoverModifier(model: model))
    }
}

/// Implements `View.quickAddHost(_:ramble:)`.
private struct QuickAddHostModifier: ViewModifier {
    let model: QuickAddModel
    let ramble: RamblePresenter

    @Namespace private var namespace
    @State private var bridge = QuickAddIntentBridge.shared
    @Environment(\.takesRequests) private var takesRequests
    @Environment(\.repository) private var repository
    #if os(macOS)
    @Environment(\.undoManager) private var undoManager
    @Environment(\.repositoryUndoScope) private var repositoryUndoScope
    @Environment(\.appearsActive) private var appearsActive
    private let quickEntrySaves = QuickEntryController.shared.undoHandoff
    #endif

    /// Restores a draft in one window only, once per launch.
    @MainActor private static var didRestore = false

    func body(content: Content) -> some View {
        content
            .environment(\.quickAdd, model)
            .environment(\.quickAddNamespace, namespace)
            .rambleSheet(ramble)
            .onAppear(perform: setUp)
            .onChange(of: bridge.openRequestCount) { _, _ in openForShortcut() }
            // The request can arrive before its window is in front.
            .onChange(of: takesRequests) { _, _ in openForShortcut() }
            .onChange(of: model.lastSaved, registerUndo)
            #if os(macOS)
            .onChange(of: quickEntrySaves.pendingCount, initial: true) { old, new in
                takeQuickEntrySaves(asSaved: new > old)
            }
            .onChange(of: appearsActive) { takeQuickEntrySaves(asSaved: false) }
            #endif
    }

    private func setUp() {
        QuickAddIntentBridge.shared.register(repository)
        if model.rambleAction == nil {
            model.rambleAction = { [weak ramble] in ramble?.openAfterQuickAdd() }
        }
        if !Self.didRestore {
            Self.didRestore = true
            model.presentRestoredDraft()
        }
        openForShortcut()
    }

    private func openForShortcut() {
        guard takesRequests, QuickAddIntentBridge.shared.consumeOpenRequest() else { return }
        model.present(in: .inbox)
    }

    /// On the Mac, a saved task goes onto the window's undo stack (Edit ▸ Undo Add
    /// Task). The iPhone shows the confirmation in its accessory instead.
    private func registerUndo(_ old: QuickAddSavedTask?, _ saved: QuickAddSavedTask?) {
        #if os(macOS)
        guard let saved, let undoManager else { return }
        QuickAddUndoTarget(
            undo: { [model] in await model.undo($0) }, undoManager: undoManager, scope: repositoryUndoScope
        ).register(saved.id)
        #endif
    }

    #if os(macOS)
    /// Tasks saved from the Quick Entry panel go onto the undo stack of the window the
    /// user works in, like tasks saved from its own Quick Add: the active window takes
    /// what the panel saved, when the panel saves or once a window becomes active (the
    /// panel may have saved over another app, or with no window open). Only one window
    /// takes each task (``QuickAddUndoHandoff``). The steps leave the stack when the panel's
    /// account changes (``QuickEntrySession/undoScope``).
    ///
    /// The panel belongs to no window, so its saves move no row of their own: the window that
    /// takes a task as the panel saves it (`asSaved`) moves its row, like one saved from its own
    /// Quick Add, and no other window does (audit U3). A window that takes it later, once it
    /// becomes active or opens, lists it like any task added elsewhere.
    private func takeQuickEntrySaves(asSaved: Bool) {
        guard appearsActive, let undoManager, quickEntrySaves.pendingCount > 0,
            let scope = QuickEntryController.shared.undoScope
        else { return }
        let entries = quickEntrySaves.take()
        for entry in entries {
            QuickAddUndoTarget(undo: entry.undo, undoManager: undoManager, scope: scope).register(entry.saved.id)
        }
        if asSaved, let latest = entries.last { model.arrival?.show(latest.saved.task.id) }
    }
    #endif
}

/// Implements `View.quickAddSheet(_:ramble:)`. Reads the namespace that `quickAddHost(_:ramble:)`,
/// applied outside it, provides.
private struct QuickAddSheetModifier: ViewModifier {
    @Bindable var model: QuickAddModel

    @Environment(\.quickAddNamespace) private var namespace
    @Environment(\.serverAccounts) private var accounts

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.showsModal) {
                QuickAddView(model: model, style: .sheet)
                    // The sheet stays open while it saves, so the question has to be over it.
                    .asksBeforeSharingTasks(accounts?.session?.disclosurePrompt)
                    .interactiveDismissDisabled(model.isEdited || model.isSaving)
                    .modifier(ZoomTransition(sourceID: model.sourceID, namespace: namespace))
            }
            .quickAddSignpost(isPresented: model.isPresented)
    }
}

/// Implements `View.quickAddPopover(_:)`.
private struct QuickAddPopoverModifier: ViewModifier {
    @Bindable var model: QuickAddModel

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $model.showsModal, arrowEdge: .bottom) {
                QuickAddView(model: model, style: .popover)
                    .frame(width: 440)
                    .interactiveDismissDisabled(model.isEdited || model.isSaving)
            }
            .quickAddSignpost(isPresented: model.isPresented)
    }
}

/// How the Quick Add sheet comes in on iPhone (WP-18, docs/design.md "Motion").
///
/// The Add task control and the sheet are glass of two layers: the tab bar's accessory and a
/// presentation of its own. A `glassEffectID` morph needs both shapes in one
/// `GlassEffectContainer`, which can't reach into a sheet; the zoom transition is the system's
/// morph from a glass control into the sheet it presents, so the sheet's glass grows out of
/// the control's. With Reduce Motion nothing grows or moves: the sheet cross-fades (iOS 27),
/// or comes in as a standard sheet where the system has no cross-fade for sheets (iOS 26).
enum QuickAddSheetMotion: Equatable {
    /// Grows out of the control that opened it.
    case zoom
    /// Fades in where it sits (Reduce Motion).
    case crossFade
    /// The system's own sheet presentation.
    case standard

    init(hasSource: Bool, reduceMotion: Bool, supportsCrossFade: Bool) {
        if reduceMotion {
            self = supportsCrossFade ? .crossFade : .standard
        } else {
            self = hasSource ? .zoom : .standard
        }
    }
}

/// Lets the sheet grow out of the control that opened it (iPhone), or cross-fade in with
/// Reduce Motion (``QuickAddSheetMotion``).
private struct ZoomTransition: ViewModifier {
    let sourceID: String?
    let namespace: Namespace.ID?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        #if os(iOS)
        switch QuickAddSheetMotion(
            hasSource: sourceID != nil && namespace != nil, reduceMotion: reduceMotion,
            supportsCrossFade: Self.supportsCrossFade)
        {
        case .zoom:
            if let sourceID, let namespace {
                content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
            } else {
                content
            }
        case .crossFade:
            if #available(iOS 27, *) {
                content.navigationTransition(.crossFade)
            } else {
                content
            }
        case .standard:
            content
        }
        #else
        content
        #endif
    }

    private static var supportsCrossFade: Bool {
        if #available(iOS 27, *) { true } else { false }
    }
}

/// Marks the view the Quick Add sheet zooms out of.
struct QuickAddTransitionSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(macOS)
/// Registers the creation of a task with the window's `UndoManager`, so Edit ▸ Undo
/// Add Task (⌘Z) removes it and Redo (⇧⌘Z) brings it back. The repository gives
/// every undo a fresh command ID, so each step waits for the ID of the step before.
/// Every step reverts through `undo`: ``QuickAddModel/undo(_:)`` of the model that
/// saved the task (the window's, or the Quick Entry panel's). With a `scope`, the steps
/// leave the stack, and a waiting one does nothing, once that scope is invalidated.
@MainActor
final class QuickAddUndoTarget {
    private let undo: @MainActor @Sendable (CommandID) async -> CommandID?
    private weak var undoManager: UndoManager?
    private let scope: RepositoryUndoScope?

    init(
        undo: @escaping @MainActor @Sendable (CommandID) async -> CommandID?, undoManager: UndoManager,
        scope: RepositoryUndoScope?
    ) {
        self.undo = undo
        self.undoManager = undoManager
        self.scope = scope
    }

    private var isActive: Bool { scope?.isActive ?? true }

    func register(_ commandID: CommandID) {
        register(Task<CommandID?, Never> { commandID })
    }

    private func register(_ command: Task<CommandID?, Never>) {
        guard isActive, let undoManager else { return }
        scope?.track(self, in: undoManager)
        // A save is registered after its asynchronous write, outside the event that
        // started it, and the Quick Entry panel's saves can be registered several at
        // once. So each gets an undo group of its own, with event grouping paused while
        // it is built (as in `MacUndoRegistrar`); otherwise one ⌘Z would remove them
        // all. While an undo or redo runs, its group is already open and the step
        // becomes the opposite one in it.
        let needsGroup = undoManager.groupingLevel == 0
        let groupsByEvent = undoManager.groupsByEvent
        if needsGroup {
            undoManager.groupsByEvent = false
            undoManager.beginUndoGrouping()
        }
        // The handler keeps this target alive while the step is on the stack.
        undoManager.registerUndo(withTarget: self) { _ in
            MainActor.assumeIsolated { self.revert(command) }
        }
        undoManager.setActionName(String(localized: "Add Task", table: "QuickAdd"))
        if needsGroup {
            undoManager.endUndoGrouping()
            undoManager.groupsByEvent = groupsByEvent
        }
    }

    /// Runs while undoing or redoing, so the step registered here becomes the
    /// opposite one (Redo after an Undo, and the other way round).
    private func revert(_ command: Task<CommandID?, Never>) {
        let undo = undo
        register(
            Task<CommandID?, Never> { @MainActor in
                guard let id = await command.value, self.isActive else { return nil }
                return await undo(id)
            })
    }
}
#endif
