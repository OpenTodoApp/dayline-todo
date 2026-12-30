import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// One-step capture (docs/design.md, "Capture"): a title first; due date, priority and
/// project optional. Used by the iPhone sheet (opened from the tab bar's bottom
/// accessory) and the Mac popover (⌘N); each window has one.
///
/// - **Context:** ``present(in:)`` starts from the context's project and due date
///   (``QuickAddContext``), so "Buy milk" from the Inbox needs nothing but the title.
/// - **Save:** ``save()`` performs one `create` command on the ``Repository``. A
///   blank title can't be saved. A save that fails keeps the draft and says why
///   (``Phase/failed(_:)``); retrying sends the same command.
/// - **Undo:** the created task can be undone like every other command
///   (``undoLastSave()``, or ``undo(_:)`` for the Mac's `UndoManager`). A model without
///   a window of its own (the Mac's Quick Entry panel) hands its saves to a window with
///   ``onSave`` and ``QuickAddUndoHandoff``.
/// - **Discard:** closing an edited draft asks first (``cancel()``,
///   ``isConfirmingDiscard``); an unedited one just closes.
/// - **Drafts survive termination:** every change of an edited draft is written to the
///   ``QuickAddDraftStore``; a new model starts from the stored draft, unless another
///   window's Quick Add holds it: each window keeps a draft of its own
///   (``QuickAddWindowDrafts``, audit E-8). The app's store
///   puts the file write off by up to half a second (``CoalescingQuickAddDraftStore``),
///   so typing never waits for the disk. A draft that could not be written, read or
///   removed is reported in ``draftProblem`` (issue #39) with ``retryDraft()`` and
///   ``discardEarlierDraft()``; typing and saving go on.
/// - **Saved once:** the app can end, or the account change, after a task was stored and
///   before its draft was removed. That draft is not offered as an unsaved task again, also
///   when the task was changed or deleted since: the draft is compared with what was sent,
///   which is stored with it (``QuickAddDraft/sent``). Text added to it becomes a task of its
///   own (``settleStoredDraft()``, issue #59). A command is only ever repeated for the same
///   task: the repository takes a second one with its ID for stored, so changed text goes
///   under a new ID. ``waitUntilReady()`` says when text from outside can be added.
/// - **Recognised words:** with a ``QuickAddParsing``, the line is parsed while the user types; recognised words set their
///   option, are highlighted (``tokens``) and are left out of the saved title. Choosing
///   an option by hand, or ``clear(_:)``, keeps the words as text.
/// - **The device first, the server within a budget (issue #427):** with a
///   ``QuickAddStagedParsing`` the device's reading is applied as soon as typing pauses;
///   the server's answer replaces it when it arrives, at most one request a second. An
///   answer later than ``serverBudget`` is dropped when the user chose an option by hand
///   meanwhile; one for a line that has changed is always dropped. A line that was not read
///   yet (Return right after typing or pasting) is read on the device before it is saved
///   (issue #4). Saving waits for the server only for a `#word` that the device can't settle,
///   and at most ``serverWait`` (``readBeforeSaving(in:since:)``, issue #81).
///   What the server read stays while its words stay: the device's reading at the next
///   pause does not take it away, so an option does not come and go while the user types.
/// - **One workspace per draft (issue #59):** on a ``WorkspaceScopedRepository`` a draft
///   belongs to the workspace it was begun in (``draftWorkspace``) and is saved there or not
///   at all. While this device shows another one the draft waits as it is: its words are not
///   read with the other workspace's projects and labels, no context changes it, and a save
///   is refused (``workspaceFailure``). It can be saved once its workspace is shown again, or
///   once the user chose a project or the Inbox where they are now (``projectID``).
/// - **The project the user meant (issue #81):** a server restore can keep the chosen project aside
///   and list another owner's under its ID. The draft remembers when its project was chosen
///   (``QuickAddDraft/projectMark``), also over a relaunch. Such a project counts as unavailable:
///   nothing is saved until the user chooses again, and that other project can be the choice. A
///   project picked from a menu or a suggestion is the one shown there (``shownProject``,
///   ``accept(_:of:)``), however long it was open. A `#project` typed by hand is the one of the time
///   its word was typed, however long the user types on before the line is read (``QuickAddTyping``).
///   A restore can also bring another project with the name under an ID of its own. The words don't
///   move on to that one either, until they are typed again (``earlierProject(than:in:isOnDevice:)``).
///   When nothing tells what the words mean, they name no project of this device, which counts as
///   unavailable, too (``untoldProject``).
/// - **A project this device didn't have yet (issue #81):** a `#project` that only the server knows takes
///   no task. The text stays in the form until the project came with a sync *and* the user named it after
///   that: typed its name again, or chose it. Neither the sync, typing on, Add nor a relaunch does that
///   (``unconfirmedProject(in:line:isOnDevice:)``).
/// - **A project that is gone (issue #81):** once this device knows that the access to the chosen
///   project ended, or that it was deleted, nothing is saved into it, and the text doesn't go to the
///   Inbox instead.
/// - **Why a `#project` was not applied:** ``projectHint``.
/// - **Notes:** Quick Add has no notes field; text for the notes can be attached
///   (``attachedNotes``, the Mac's Services › New Task in Dayline). They are never part of
///   the stored draft and go with the next task saved.
@Observable
@MainActor
public final class QuickAddModel {
    public enum Phase: Hashable, Sendable {
        /// Editing; Save is offered when the title isn't blank.
        case editing
        /// The `create` command is being stored.
        case saving
        /// The last save failed. The draft is kept; Save tries again.
        case failed(Failure)
    }

    /// Why a save or an undo failed.
    public enum Failure: Hashable, Sendable {
        /// Classified failure (offline storage, expired access, …); retrying may help.
        case error(AppError)
        /// The change doesn't fit the local state (for example the task already
        /// exists or was already undone). Retrying won't help.
        case conflict
        /// This device's storage could not be read or written; retrying may help.
        case storage
        /// The draft's section was deleted, or its project takes no tasks any more. Another
        /// target is needed; nothing is redirected without the user.
        case sectionUnavailable
        /// The draft's project is gone, archived or view-only. Another target is needed.
        case projectUnavailable
        /// This device shows another workspace than the draft's (``draftWorkspace``). Showing
        /// that one again, or choosing a target here, lets the draft be saved (issue #59).
        case otherWorkspace
        /// The account is not in the draft's workspace any more. Another target is needed.
        case workspaceUnavailable

        /// `true` when choosing another target is the way on, not trying again.
        public var needsAnotherTarget: Bool {
            switch self {
            case .sectionUnavailable, .projectUnavailable, .otherWorkspace, .workspaceUnavailable: true
            case .error, .conflict, .storage: false
            }
        }

        /// `true` when the draft's workspace is what is wrong.
        public var isAboutWorkspace: Bool { self == .otherWorkspace || self == .workspaceUnavailable }
    }

    /// The task being captured.
    public private(set) var draft: QuickAddDraft
    public private(set) var phase: Phase = .editing
    /// Whether the capture sheet is shown. Set by ``present(in:)``, cleared by a
    /// successful save or a discard; bind the sheet to it.
    public var isPresented = false {
        didSet { if !isPresented { inlineHeading = nil } }
    }
    /// The heading whose inline editor is open; `nil` for the sheet or popover. While it is
    /// set, the model follows the heading: when its section is deleted or its project takes
    /// no tasks any more, an edited draft moves to the sheet (``leaveLostHeading()``).
    public private(set) var inlineHeading: TaskListHeading? {
        didSet {
            guard inlineHeading != oldValue else { return }
            leavesInlineAfterSave = false
            followInlineHeading()
        }
    }

    public var showsModal: Bool {
        get { isPresented && inlineHeading == nil }
        set { if inlineHeading == nil { isPresented = newValue } }
    }

    /// Share the window's draft, recognition and undo. Never redirect an earlier edit.
    public func presentInline(in project: ProjectID, section: ProjectSection?) {
        guard !isPresented, acceptsTasks(project),
              section == nil || (section?.projectID == project && section?.deletedAt == nil) else { return }
        openStoredDraft()
        if draft.isEdited && (draft.projectID != project || draft.section?.id != section?.id) {
            presentRestoredDraft()
            return
        }
        if !draft.isEdited {
            adopt(.project(project))
            draft.initialSection = section
        }
        // The heading takes tasks again (restored, or access given back).
        if failure?.needsAnotherTarget == true { phase = .editing }
        inlineHeading = .section(project, section?.id)
        openedIn = .project(project)
        sourceID = nil
        isConfirmingDiscard = false
        isPresented = true
    }

    /// The inline editor's heading was folded or its screen left: closes it and keeps the
    /// draft. While a save runs it closes with the save; when that fails, the draft opens in
    /// the sheet, since the editor that would say so is gone.
    public func leaveInlineEditor(in project: ProjectID) {
        guard case let .section(id, _) = inlineHeading, id == project else { return }
        guard !isSaving else {
            leavesInlineAfterSave = true
            return
        }
        isConfirmingDiscard = false
        isPresented = false
    }

    /// Whether the window's own lists let the user add tasks to `project`. A project they
    /// have not loaded yet counts as writable; ``save()`` checks the stored data.
    private func acceptsTasks(_ project: ProjectID) -> Bool {
        guard team?.canWriteTasks(in: project) != false else { return false }
        guard projects.hasLoaded else { return true }
        return projects.project(project)?.isArchived == false
    }

    /// Watches the inline editor's heading while it is open.
    private func followInlineHeading() {
        for follower in inlineFollowers { follower.cancel() }
        inlineFollowers = []
        guard case let .section(project, section) = inlineHeading else { return }
        let accepting = Observations { @MainActor [weak self] in self?.acceptsTasks(project) ?? true }
        inlineFollowers.append(
            Task { [weak self] in
                for await accepts in accepting where !accepts {
                    guard !Task.isCancelled else { return }
                    self?.leaveLostHeading()
                }
            })
        guard let section else { return }
        let snapshots = repository.sections(project)
        inlineFollowers.append(
            Task { [weak self] in
                for await current in snapshots
                where !current.contains(where: { $0.id == section && $0.deletedAt == nil }) {
                    guard !Task.isCancelled else { return }
                    self?.leaveLostHeading()
                }
            })
    }

    /// The inline editor's heading is gone from the list, and the editor with it. An edited
    /// draft opens in the sheet, with its text and options, so that the user sees it and picks
    /// another target; an unedited one closes. A running save is left to finish first.
    private func leaveLostHeading() {
        guard case let .section(project, section) = inlineHeading else { return }
        guard !isSaving else {
            leavesInlineAfterSave = true
            return
        }
        isConfirmingDiscard = false
        guard draft.isEdited else {
            isPresented = false
            return
        }
        // Words such as "#Home" may have given the draft another target, which still stands.
        if draft.projectID == project, draft.section?.id == section {
            // The window shows another workspace: the heading itself still takes tasks.
            phase = .failed(workspaceFailure ?? Self.unavailableTarget(of: draft))
        }
        sourceID = nil
        inlineHeading = nil
    }

    /// Whether "Discard this task?" is shown. Bind the confirmation dialog to it.
    public var isConfirmingDiscard = false
    /// The task created by the most recent save, until it is undone or the
    /// confirmation is dismissed.
    public private(set) var lastSaved: QuickAddSavedTask?
    /// The save that the latest undo took back, with the inverse command as its ID, whose undo
    /// is the redo. The iPhone says so and offers Redo (issue #135).
    public private(set) var lastUndone: QuickAddSavedTask?
    /// Set when undoing ``lastSaved`` failed.
    public private(set) var undoFailure: Failure?
    /// Identifies the control that opened capture, so the sheet can grow from it
    /// (a zoom transition). Opaque to the model.
    public private(set) var sourceID: String?
    /// Quick Entry verifies the repository and lock again after asynchronous lookups.
    @ObservationIgnored public var allowsSaving: (@MainActor () -> Bool)?

    /// Called after every successful save with the saved task, once ``lastSaved`` is
    /// set. The Mac's Quick Entry panel hands it on to a window's undo stack
    /// (``QuickAddUndoHandoff``); windows observe ``lastSaved`` instead.
    @ObservationIgnored public var onSave: (@MainActor (QuickAddSavedTask) -> Void)?
    /// Where a saved task's row comes in with a motion: the arrival of the window this Quick
    /// Add belongs to (``TaskFeedback/arrival``), so no other window moves it (audit U3).
    /// `nil` moves no row, as for the Mac's Quick Entry panel, whose saves come in only in the
    /// window that takes them (``QuickAddUndoHandoff``).
    @ObservationIgnored public weak var arrival: NewTaskArrival?
    /// Words of the line that look like an option but were not applied, with the reason
    /// (issue #427): a `#name` that names no project, several, or one the user may only view.
    public private(set) var hints: [QuickAddHint] = []

    /// The projects the user can pick, and their names.
    public let projects: ProjectsModel
    /// The account's team (issue #159): a project the user may only view is not offered,
    /// and capture from it starts without a project. `nil` offers every project.
    public var team: TeamModel?
    /// Recognises typed dates and tokens. The app uses ``QuickAddRecognition`` to select
    /// the parser. `nil` (the default) recognises and highlights nothing.
    @ObservationIgnored public let parsing: (any QuickAddParsing)?

    @ObservationIgnored private let repository: any Repository
    /// ``repository`` when it shows one workspace of the account; `nil` for any other, where
    /// no draft has a workspace.
    @ObservationIgnored private let scoped: WorkspaceScopedRepository?
    /// The workspaces, projects and choice as last delivered; `nil` until known.
    private var workspaceScope: WorkspaceScope?
    @ObservationIgnored private var scopeFollower: Task<Void, Never>?
    /// What a server restore keeps aside, as last heard; of an unknown time until then (issue #81).
    private(set) var restoreMark = RestoreMark()
    @ObservationIgnored private var restoreFollower: Task<Void, Never>?
    /// ``restoreMark`` and the projects when the characters of the line were typed, for a project they
    /// name: they are read later.
    @ObservationIgnored private var typing = QuickAddTyping()
    /// `#words` of this form that the server read as a project, and that project, if this device didn't read them so:
    /// it isn't here yet, or is found under these words only by the server. Typed once more, they wait for the sync
    /// or the server again, also when they are saved before the server has read them again. Never stored.
    @ObservationIgnored private var serverOnlyWords: [String: ProjectID] = [:]
    /// The ``projectWords(in:of:)`` that the server's last answer is about, with their ``ProjectWord/key`` and
    /// ``ProjectWord/name``. It takes the first word it has a project for and says nothing of the ones after that.
    @ObservationIgnored private var answeredWords: Set<String> = []
    /// The ``answeredWords`` that name a project of this device, but none of the server: a later one counted.
    @ObservationIgnored private var passedWords: Set<String> = []
    /// The line of the server's last answer, until it is typed on.
    @ObservationIgnored private var answeredLine: String?
    /// The `#words` of this form that the server read as a project, that project, and whether the window listed it
    /// then. A server that passes over them later has lost it, maybe before this device heard of that.
    @ObservationIgnored private var takenWords: [String: (project: ProjectID, wasListed: Bool)] = [:]
    /// For a `#word` that the server took and that had to be named again, the ones in front of it that the server passed
    /// over, as typed. Typed again, it counts beside these.
    @ObservationIgnored private var wordsBeforeHeld: [String: Set<String>] = [:]
    /// `#words` that stand for ``untoldProject`` only because the server didn't answer before they were saved.
    /// Its next answer settles them.
    @ObservationIgnored private var unansweredWords: Set<String> = []
    /// What the server was asked last. A save can wait for the same answer.
    @ObservationIgnored private var question: Question?
    /// The save that waits for the server, if one does.
    @ObservationIgnored private var waiting: AsyncStream<QuickAddParseResult>.Continuation?
    /// What this device showed when the edited draft was begun, until the account's
    /// workspaces are known and the draft has its own (``bindDraft(in:)``).
    @ObservationIgnored private var beginning: Beginning?
    /// The line was not read because this device shows another workspace than the draft's.
    @ObservationIgnored private var readingWaits = false
    /// What may be stored already under the draft's IDs: the draft came from the store, or a
    /// save of it was sent and did not succeed. `nil` for a draft that is new.
    @ObservationIgnored private var unsettled: Attempt?
    /// The draft as the store had it, until the user changes something: what is different by then is only how the app
    /// reads the line (``QuickAddDraft/found``). `nil` for a draft that didn't come from the store.
    @ObservationIgnored private var untouched: QuickAddDraft?
    /// The running check of ``settleStoredDraft()``. Whoever cancels one takes its place or
    /// clears it, so a cancelled check never says anything about the draft that came after it.
    @ObservationIgnored private var settling: Task<Void, Never>? {
        didSet { isSettling = settling != nil }
    }
    /// Whether ``settling`` runs, for ``waitUntilReady()``.
    private var isSettling = false
    /// Where the user opened capture; `nil` when only a stored draft opened it.
    @ObservationIgnored private var openedIn: QuickAddContext?
    /// The project ``lostProject(in:found:gone:)`` or ``earlierProject(than:in:isOnDevice:)`` kept: the
    /// line's words named it once, and no reading of the line finds it now.
    private var keptProject: ProjectID?
    /// Every label this Quick Add has seen in the account, so that one that is gone is told
    /// from one that only the server knows yet.
    @ObservationIgnored private var seenLabels: Set<LabelID> = []
    @ObservationIgnored private let store: any QuickAddDraftStore
    /// The Quick Add of every window on ``store`` (audit E-8).
    @ObservationIgnored private let windows: QuickAddWindowDrafts
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let recognitionEnabled: @MainActor () -> Bool
    @ObservationIgnored private let parseDelay: Duration
    @ObservationIgnored private let serverBudget: Duration
    @ObservationIgnored private let serverInterval: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    /// The longest time that one save waits for the server to say what the line's `#words` name.
    static let serverWait = Duration.seconds(3)
    @ObservationIgnored private var parseTask: Task<Void, Never>?
    @ObservationIgnored private var inlineFollowers: [Task<Void, Never>] = []
    /// The inline editor went away while a save ran (``leaveInlineEditor(in:)``).
    @ObservationIgnored private var leavesInlineAfterSave = false
    /// When the last request that may reach the server started.
    @ObservationIgnored private(set) var lastParseStart: ContinuousClock.Instant?
    /// Counts the options chosen by hand, so a late server answer can tell that one was.
    @ObservationIgnored private var handEdits = 0
    /// The value of ``handEdits`` when each option was last chosen by hand, so an answer
    /// can tell which options were chosen after its line was read.
    @ObservationIgnored private var handEditOfOption: [QuickAddOption: Int] = [:]
    /// The words the line had when each option was last chosen by hand, while they stay in it.
    /// The ones for that option are text, also when they are only read after the choice.
    @ObservationIgnored private var wordsAtHandEdit: [QuickAddOption: Set<String>] = [:]
    /// The line the options and tokens were last read from; `nil` once it was edited, or
    /// when nothing was read yet.
    @ObservationIgnored private var readLine: String?
    /// What the server's last answer read that the device did not read the same way (words
    /// only the server knows, or words it reads otherwise). While those words stay in the
    /// line, the device's reading at the next pause keeps them (``keepingServerWords(_:)``).
    @ObservationIgnored private var serverTokens: [QuickAddToken] = []
    /// Reads the account's labels for ``completion(caret:)``.
    @ObservationIgnored private var labelLoad: Task<Void, Never>?
    /// The account's labels as last read, for suggestions while `@name` is typed.
    public private(set) var knownLabels: [TaskLabel] = []
    /// The names ``completion(caret:)`` searched last, prepared for the next key.
    @ObservationIgnored private var searchNames = QuickAddSearchNames()

    /// - Parameters:
    ///   - repository: Where the `create` command goes.
    ///   - projects: The window's projects (``TaskLists/projects``), already observed.
    ///   - store: Keeps the draft across termination. The model starts from its draft.
    ///   - parsing: Typed-date recognition; `nil` for none (see ``parsing``).
    ///   - parseDelay: How long typing pauses before the line is parsed.
    ///   - serverBudget: How long after its request a server answer is applied without
    ///     asking whether the user chose an option by hand meanwhile.
    ///   - serverInterval: The shortest time between two requests that may reach the server.
    ///   - sleep: How a save waits until it gives up on the server (tests control it).
    ///   - calendar: The user's calendar and time zone, for "today".
    ///   - now: The clock, for "today" and the creation time.
    public init(
        repository: any Repository,
        projects: ProjectsModel,
        store: any QuickAddDraftStore,
        parsing: (any QuickAddParsing)? = nil,
        recognitionEnabled: @escaping @MainActor () -> Bool = { true },
        parseDelay: Duration = .milliseconds(250),
        serverBudget: Duration = .milliseconds(800),
        serverInterval: Duration = .seconds(1),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.repository = repository
        scoped = repository as? WorkspaceScopedRepository
        self.projects = projects
        self.store = store
        self.parsing = parsing
        self.recognitionEnabled = recognitionEnabled
        self.parseDelay = parseDelay
        self.serverBudget = serverBudget
        self.serverInterval = serverInterval
        self.sleep = sleep
        self.calendar = calendar
        self.now = now
        let windows = QuickAddWindowDrafts.on(store)
        self.windows = windows
        // Another window's draft stays that window's (audit E-8).
        let stored = store.load().flatMap { windows.isHeld($0) ? nil : $0 }
        var opened = stored ?? .new(for: .inbox, today: CalendarDay(now(), in: calendar))
        opened.holdUnprovenProject()
        draft = opened
        if stored != nil { untouched = opened.found ?? opened }
        resumeTyping()
        windows.join(self, storing: stored != nil)
        bindDraft(in: nil)
        followWorkspaces()
        followRestores()
        if stored != nil { settleStoredDraft() }
    }

    deinit {
        scopeFollower?.cancel()
        restoreFollower?.cancel()
        settling?.cancel()
        for follower in inlineFollowers { follower.cancel() }
        labelLoad?.cancel()
    }

    // MARK: - Editing

    /// The line being typed, recognised words included (see ``savedTitle``).
    public var title: String {
        get { draft.title }
        set {
            guard newValue != draft.title else { return }
            typing.change(to: newValue, at: restoreMark, among: typedAmong)
            edit { draft in
                draft.title = newValue
                draft.tokens = QuickAddLine.relocate(draft.tokens, in: newValue)
                draft.waitingBeside = QuickAddLine.relocate(draft.waitingBeside, in: newValue)
                draft.keptAsText.removeAll { !newValue.contains($0.text) }
            }
            hints.removeAll { !newValue.contains($0.text) }
            serverTokens.removeAll { !newValue.contains($0.text) }
            wordsBeforeHeld = wordsBeforeHeld.mapValues { $0.filter(newValue.contains) }
            // Words deleted and typed again are new ones: they are read, also after an ×.
            let words = QuickAddLine.words(newValue)
            wordsAtHandEdit = wordsAtHandEdit.mapValues { $0.intersection(words) }
            (readLine, answeredLine) = (nil, nil)
            scheduleParse()
        }
    }

    /// The title that is saved: ``title`` without the recognised words.
    public var savedTitle: String { draft.savedTitle }

    /// Recognised words in ``title``, sorted by position, for highlighting. Always empty
    /// without ``parsing``.
    public var tokens: [QuickAddToken] { draft.tokens }

    /// The user chose `options` by hand: a chip's menu or picker, or its ×.
    private func choseByHand(_ options: QuickAddOption...) {
        handEdits += 1
        let words = QuickAddLine.words(draft.title)
        for option in options {
            handEditOfOption[option] = handEdits
            wordsAtHandEdit[option] = words
        }
    }

    /// Why a `#name` of the line set no project; `nil` when there is nothing to say. It
    /// is shown while the project is the context's or was set by other words of the line
    /// ("#Work #nowhere" applies Work and still explains `#nowhere`), and goes once the
    /// user chose a project by hand.
    public var projectHint: QuickAddHint? {
        let chosenByHand = draft.projectID != draft.initialProjectID && !draft.optionsFromWords.contains(.project)
        return chosenByHand ? nil : hints.first { !$0.reason.isAboutLabel }
    }

    /// Why an `@name` of the line set no label: it names none or several. The words stay
    /// in the title; no label is created.
    public var labelHint: QuickAddHint? {
        hints.first { $0.reason.isAboutLabel }
    }

    /// The labels the line's `@name` words set, with their names, in the order typed.
    public var labels: [(id: LabelID, name: String)] {
        var seen: Set<LabelID> = []
        return draft.tokens.compactMap { token in
            guard case let .label(id, name) = token.value, seen.insert(id).inserted else { return nil }
            return (id, name)
        }
    }

    /// `true` when `option` was set by recognised words; its chip's × then keeps the
    /// words as text. Not for a project that is gone: the words name nothing any more, and
    /// the form says that the project is unavailable, not "Inbox".
    public func isRecognised(_ option: QuickAddOption) -> Bool {
        if option == .project, isProjectKeptAside { return false }
        if option == .project, let project = draft.projectID, projectName == nil {
            if project == keptProject || project == Self.untoldProject || projects.hasLoaded { return false }
        }
        return draft.optionsFromWords.contains(option)
    }

    /// The recognised words that set `option`, as typed; `nil` when the user or the
    /// context set it.
    public func recognisedWords(for option: QuickAddOption) -> String? {
        guard isRecognised(option) else { return nil }
        let words = draft.tokens(for: option).map(\.text)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// The chosen project; `nil` for none (the Inbox, unless there is a due date).
    /// Choosing one keeps recognised project words as text. Choosing a project leaves the
    /// section, also the same project again once its section is gone. Choosing a project of
    /// another workspace, or the Inbox (`nil`) while another workspace is shown, takes the
    /// draft there, also when it had no project before.
    ///
    /// Set here, it is the project that has the ID now. For one the user picks where it is listed, set
    /// ``shownProject``.
    public var projectID: ProjectID? {
        get { draft.projectID }
        set { choose(newValue, knowing: restoreMark) }
    }

    /// ``projectID`` for the menu that offers ``projectOptions``: the project as a row shows it
    /// (``ProjectRow/shown``). A menu that was open during a server restore still passes on the earlier
    /// project, which counts as unavailable once another owner's has its ID (issue #81). While the
    /// draft has the earlier one, this is not the row of the other.
    public var shownProject: ShownProject? {
        get {
            guard let id = draft.projectID, let listed = projects.shown(id) else { return nil }
            let chosen = ShownProject(id, listedAt: draft.projectMark ?? RestoreMark())
            return [restoreMark, projects.mark].contains(where: chosen.isReplaced(at:)) ? chosen : listed
        }
        set { choose(newValue?.id, knowing: newValue?.listedAt ?? restoreMark) }
    }

    /// - Parameter mark: What was known of a restore when the user was offered `project`.
    private func choose(_ project: ProjectID?, knowing mark: RestoreMark) {
        choseByHand(.project)
        let lostSection = failure == .sectionUnavailable
        let workspace = workspaceChosen(with: project)
        let moves = workspace?.id != draft.workspace?.id
        let names = unreadNames
        edit {
            $0.keepWordsAsText(for: .project)
            $0.keptAsText += names
            if project != $0.projectID || lostSection { $0.initialSection = nil }
            $0.projectID = project
            $0.projectMark = mark
            if moves { $0.move(to: workspace) }
        }
        guard moves else { return }
        serverTokens = []
        readLine = nil
        scheduleParse()
    }

    /// The names of projects in the line that set none, as this device takes none of several. They are text as well
    /// once the user chose a project or the Inbox, also after a relaunch, when only one of them is left.
    private var unreadNames: [QuickAddToken] {
        guard parsing != nil, recognitionEnabled(), let listed = typedAmong else { return [] }
        return projectReferences(in: draft.title).compactMap { reference in
            ProjectMatcher.token(at: reference.lowerBound, in: draft.title, among: listed.projects)
        }.filter { name in
            !(draft.tokens + draft.keptAsText).contains { $0.option == .project && $0.text == name.text }
        }
    }

    /// The chosen due date; `nil` for none. Choosing one keeps recognised date words as
    /// text. A due date ends Someday; no due date ends This Evening.
    public var due: Due? {
        get { draft.due }
        set {
            if newValue == nil { choseByHand(.due, .recurrence) } else { choseByHand(.due) }
            edit {
                $0.keepWordsAsText(for: .due)
                $0.due = newValue
                if newValue == nil {
                    // A rule needs a due date (upstream docs/recurrence.md v1.15.0).
                    $0.keepWordsAsText(for: .recurrence)
                    $0.evening = false
                    $0.recurrence = nil
                } else if $0.start == .someday {
                    $0.start = nil
                }
            }
        }
    }

    /// `true` when the task will be listed under This Evening (the When chip's This
    /// Evening).
    public var evening: Bool { draft.evening }

    /// `true` when the task will be parked in Someday (the When chip's Someday).
    public var isSomeday: Bool { draft.start == .someday }

    /// Plans the task with a choice of the When chip (issue #121): every quick choice of
    /// the task picker, This Evening and Someday included, a calendar day or No Date.
    /// Today comes from the model's clock and calendar and the account's day start
    /// (``today``). Recognised date words are kept as text, as when choosing a date by hand.
    /// - Parameters:
    ///   - weekStart: The account's week start, for Next Week (``Repository/weekStart()``).
    ///   - weekend: The day Weekend sets (``WhenPreferences/weekendDay``).
    public func applyWhen(
        _ choice: WhenChoice, time: WhenTime = .keep, weekStart: WhenWeekStart = .system,
        weekend: WhenWeekendDay = .default
    ) {
        let planner = planner(weekStart: weekStart, weekend: weekend)
        if choice == .someday || choice == .noDate { choseByHand(.due, .recurrence) } else { choseByHand(.due) }
        edit {
            $0.keepWordsAsText(for: .due)
            if choice == .someday || choice == .noDate { $0.keepWordsAsText(for: .recurrence) }
            $0.apply(choice, time: time, planner: planner)
        }
    }

    /// The repeat rule (issue #312): canonical, or as the server's parse route wrote it;
    /// `nil` for none.
    public var recurrence: String? { draft.recurrence }

    /// What the Repeat chip offers: the presets from the due date (today without one) and
    /// the current rule in words (``RepeatChoices``).
    public var repeatChoices: RepeatChoices {
        RepeatChoices(stored: draft.recurrence, base: draft.due?.local(in: calendar).date ?? today)
    }

    /// Repeats the task with `rule` (the Repeat chip, issue #312), or not at all (`nil`).
    /// A draft without a due date gets the rule's first date from ``today`` on, as the web
    /// app does for a rule typed in Quick Add; Someday ends. Recognised repeat words are
    /// kept as text, as when choosing a date by hand.
    public func setRepeat(_ rule: RepeatRule?) {
        let today = today
        choseByHand(.recurrence)
        edit { draft in
            draft.keepWordsAsText(for: .recurrence)
            draft.recurrence = rule?.canonical
            guard let rule, draft.due == nil else { return }
            draft.keepWordsAsText(for: .due)
            draft.due = .allDay(rule.firstOccurrence(onOrAfter: today))
            draft.start = nil
        }
    }

    /// The chip shows a value for an explicit p4 too, so its words can be kept as text.
    public var showsPriorityValue: Bool { priority < TaskItem.defaultPriority || isRecognised(.priority) }

    /// The chosen priority: 1 (highest) to 3, or 4 for none. Choosing one keeps
    /// recognised priority words as text.
    public var priority: Int {
        get { draft.priority }
        set {
            choseByHand(.priority)
            edit {
                $0.keepWordsAsText(for: .priority)
                $0.priority = min(max(newValue, 1), TaskItem.defaultPriority)
            }
        }
    }

    /// × on a chip: removes the option (no date, no priority, no project). Words that
    /// set it stay in the title as plain text and aren't recognised again.
    public func clear(_ option: QuickAddOption) {
        // Without a date there is no rule either (below).
        if option == .due { choseByHand(.due, .recurrence) } else { choseByHand(option) }
        let names = option == .project ? unreadNames : []
        edit { draft in
            draft.keepWordsAsText(for: option)
            draft.keptAsText += names
            switch option {
            case .due:
                draft.due = nil
                draft.evening = false
                draft.start = nil
                // A rule needs a due date.
                draft.keepWordsAsText(for: .recurrence)
                draft.recurrence = nil
            case .deadline: draft.deadline = nil
            case .priority: draft.priority = TaskItem.defaultPriority
            case .project:
                draft.projectID = nil
                draft.initialSection = nil
            case .labels: draft.labelIDs = []
            case .recurrence:
                draft.recurrence = nil
                // The rule's first date goes with it when no words of the line chose it.
                if draft.optionsFromWords.contains(.due), draft.tokens(for: .due).isEmpty {
                    draft.optionsFromWords.remove(.due)
                    draft.resetToContext(.due)
                }
            }
        }
    }

    /// Replacing a recognised deadline consumes its old words, just as saving would. So does
    /// picking the recognised day itself: left to its words, a server answer that is still on
    /// its way could change or remove the day the user just chose.
    /// Removing the deadline keeps them as plain text, like the chip’s clear action.
    public func setDeadline(_ day: CalendarDay?) {
        guard day != draft.deadline || isRecognised(.deadline) else { return }
        guard let day else {
            clear(.deadline)
            return
        }
        let line = QuickAddLine.title(title, removing: draft.tokens(for: .deadline))
        choseByHand(.deadline)
        edit {
            $0.keepWordsAsText(for: .deadline)
            $0.deadline = day
        }
        title = line
    }

    /// Sets an all-day due date on `day`, or removes the due date (`nil`).
    public func setDueDay(_ day: CalendarDay?) {
        due = day.map { .allDay($0) }
    }

    /// Today in the user's calendar, from the account's day start on
    /// (``Repository/dayStartMinutes``): with 04:30, at 02:00 it is still yesterday, as in
    /// the Today list, so a task captured from Today lands there (issue #139).
    public var today: CalendarDay { planner().today }

    /// The model's clock moved back by the day start (``WhenPlanner/dayNow``): what the
    /// date chip's text is relative to, so a due on ``today`` reads "Today".
    public var dayNow: Date { planner().dayNow }

    /// Tomorrow in the user's calendar: the day after ``today``.
    public var tomorrow: CalendarDay { today.adding(days: 1) }

    /// A planner on the model's clock and calendar, with the account's day start.
    private func planner(weekStart: WhenWeekStart = .system, weekend: WhenWeekendDay = .default) -> WhenPlanner {
        WhenPlanner(
            now: now(), calendar: calendar, weekStart: weekStart, weekend: weekend,
            dayStartMinutes: repository.dayStartMinutes)
    }

    // MARK: - Attached notes

    /// Notes for the task being captured, which Quick Add has no field for: on the Mac, the
    /// text Services › New Task in Dayline sends (``QuickAddNotes``). `nil` for none.
    ///
    /// They go into the created task's notes (``TaskDraft/notes``) and are dropped once it is
    /// saved, and when the draft is discarded or the model ends (``invalidate()``). They are
    /// not part of the ``draft``: never stored with it, so never written to disk, and never
    /// shown in another window's Quick Add.
    public private(set) var attachedNotes: QuickAddNotes?

    /// Adds `notes` to the notes of the task being captured, after a blank line when some are
    /// attached already (the title, too, keeps what was there). Blank notes add nothing; an
    /// ended model takes none.
    public func attachNotes(_ notes: QuickAddNotes) {
        guard !invalidated, !notes.isBlank else { return }
        attachedNotes = attachedNotes.map { $0.appending(notes) } ?? notes
    }

    /// Leaves the attached notes out of the task: the × of Quick Add's line about them.
    public func removeAttachedNotes() {
        attachedNotes = nil
    }

    /// `true` when Save is offered: the title isn't blank and no save is running.
    public var canSave: Bool { !invalidated && draft.taskDraft.canSave && phase != .saving }

    /// `true` while a save runs.
    public var isSaving: Bool { phase == .saving }

    /// `true` when closing asks "Discard this task?" first.
    public var isEdited: Bool { draft.isEdited }

    /// The failure of the last save, if it failed.
    public var failure: Failure? {
        if case let .failed(failure) = phase { return failure }
        return nil
    }

    /// The projects to pick from, in display order with their depth; not the ones the user
    /// may only view (issue #159, ``TeamModel/taskTargets(_:)``).
    public var projectOptions: [ProjectRow] {
        guard let team else { return projects.rows }
        return team.taskTargets(projects.rows)
    }

    /// The chosen project's name; `nil` without a project (or an unknown one, or one kept aside
    /// since: another owner's has its ID). Also of a project in the draft's own workspace while
    /// the window shows another one.
    public var projectName: String? {
        guard !isProjectKeptAside else { return nil }
        if let name = projects.name(for: draft.projectID) { return name }
        guard draft.workspace != nil, let id = draft.projectID else { return nil }
        return workspaceScope?.allProjects.first { $0.id == id }?.name
    }

    // MARK: - Server restores

    /// Whether a server restore keeps the draft's project aside since it was chosen (issue #81),
    /// as far as heard. ``save()`` finds out with the write.
    private var isProjectKeptAside: Bool {
        guard let project = draft.projectID else { return false }
        return restoreMark.keepsAside(project, chosenAt: draft.projectMark ?? RestoreMark())
    }

    private func followRestores() {
        restoreFollower = Task { [weak self, repository] in
            for await _ in repository.undoReachChanges() {
                guard let mark = try? await repository.restoreMark() else { continue }
                guard !Task.isCancelled, let self else { return }
                if mark != restoreMark { restoreMark = mark }
            }
        }
    }

    // MARK: - The draft's workspace

    /// The workspace the task goes to (issue #59): the one the draft was begun in, with its
    /// current name, or the name it had when the account is no longer in it. With nothing
    /// typed, the one a task typed now would go to. `nil` until known, and on a repository or
    /// server without workspaces.
    public var draftWorkspace: Workspace? {
        guard scoped != nil else { return nil }
        let scope = liveScope
        guard let own = draft.workspace else { return scope.flatMap { Self.workspace(for: draft, in: $0) } }
        return scope?.workspaces.first { $0.id == own.id } ?? own
    }

    /// Whether ``draftWorkspace`` is worth showing: the account has several workspaces, or
    /// the draft can't be saved where this device is.
    public var showsDraftWorkspace: Bool {
        draftWorkspace != nil && (workspaceScope?.isPartitioned == true || workspaceFailure != nil)
    }

    /// Why the draft can't be saved in the workspace this device shows, known before any
    /// save: ``Failure/otherWorkspace`` or ``Failure/workspaceUnavailable``; `nil` when it
    /// can, or when it is not known yet. ``save()`` checks again with the account's own data.
    public var workspaceFailure: Failure? {
        guard draft.workspace != nil, let scope = liveScope else { return nil }
        return scope.problem(placing: draft.workspace).map { Self.failure(for: $0) }
    }

    private struct Beginning {
        /// ``WorkspaceSelection/chosen`` at the time.
        var choice: WorkspaceID?
    }

    /// ``workspaceScope`` with the choice as it is now, which the lists follow a moment later.
    private var liveScope: WorkspaceScope? {
        guard let scoped, let known = workspaceScope else { return nil }
        return Self.scope(known, choosing: scoped.selection.chosen)
    }

    private static func scope(_ known: WorkspaceScope, choosing chosen: WorkspaceID?) -> WorkspaceScope {
        guard known.isPartitioned, WorkspaceScope.resolve(chosen, in: known.workspaces) != known.current else {
            return known
        }
        return WorkspaceScope(workspaces: known.workspaces, projects: known.allProjects, chosen: chosen)
    }

    /// Where a draft begun in `scope` belongs: its project's workspace, else the one shown.
    private static func workspace(for draft: QuickAddDraft, in scope: WorkspaceScope) -> Workspace? {
        if let project = draft.projectID, scope.partition.knows(project) {
            let id = scope.partition.workspace(ofProject: project)
            if let workspace = scope.workspaces.first(where: { $0.id == id }) { return workspace }
        }
        return scope.home
    }

    /// The draft's workspace once the user chose `project`, or the Inbox: the project's, else
    /// the one shown. Unchanged for a draft that has none yet.
    private func workspaceChosen(with project: ProjectID?) -> Workspace? {
        guard draft.workspace != nil, let scope = liveScope else { return draft.workspace }
        var chosen = draft
        chosen.projectID = project
        return Self.workspace(for: chosen, in: scope)
    }

    /// Gives an edited draft the workspace it was begun in, once: what this device showed at
    /// the first edit, also when the account's workspaces are only known later. A draft with
    /// nothing in it belongs nowhere.
    /// - Returns: `true` when the draft got its workspace now.
    @discardableResult
    private func bindDraft(in scope: WorkspaceScope?) -> Bool {
        guard let scoped else { return false }
        guard draft.isEdited else {
            beginning = nil
            if draft.workspace != nil { draft.workspace = nil }
            return false
        }
        guard draft.workspace == nil else { return false }
        let begun = beginning ?? Beginning(choice: scoped.selection.chosen)
        beginning = begun
        guard let scope, let workspace = Self.workspace(for: draft, in: Self.scope(scope, choosing: begun.choice))
        else { return false }
        draft.workspace = workspace
        beginning = nil
        return true
    }

    /// ``bindDraft(in:)`` outside an edit: the stored draft gets its workspace too, unless the
    /// store holds another window's.
    private func bindStoredDraft(in scope: WorkspaceScope?) {
        guard bindDraft(in: scope), windows.writer === self else { return }
        store.save(draft)
    }

    /// Opens with `stored`, a draft of the store that no window holds.
    private func take(_ stored: QuickAddDraft) {
        var stored = stored
        stored.holdUnprovenProject()
        draft = stored
        untouched = stored.found ?? stored
        windows.stored(self)
        beginning = nil
        resumeTyping()
        bindStoredDraft(in: workspaceScope)
        settleStoredDraft()
    }

    /// Goes on with the line of the draft as it was stored.
    private func resumeTyping() {
        typing = QuickAddTyping(
            stored: draft.title, among: typedAmong, typedAt: draft.typedMark, fingerprint: draft.typedAmong)
        typing.resumeWaiting(in: draft)
        typing.resume(
            draft.typedNames ?? unnotedNames,
            wasDecided: projectFromWords != nil || draft.projectID == Self.untoldProject)
    }

    /// ``QuickAddDraft/typedNames`` for a draft that doesn't have it. Which names were read together isn't known, nor
    /// whether one was picked. So every other `#word` in front of the one that gave the draft its project is open,
    /// also if no project has the name now. If that one can't be told, because it was changed or the line was not
    /// read, all of them are.
    private var unnotedNames: QuickAddTypedNames {
        guard draft.projectID != Self.untoldProject else { return QuickAddTypedNames() }
        let project = projectFromWords
        let words = projectReferences(in: draft.title).filter { word in
            !isProjectText(Self.text(of: word, in: draft.title))
                && !draft.waitingBeside.contains { $0.range.overlaps(word) }
        }
        guard let project, let named = draft.tokens.last(where: { $0.value == .project(project) })?.range else {
            return QuickAddTypedNames(open: words.count > 1 ? words : [])
        }
        let before = words.filter { $0.upperBound <= named.lowerBound }
        return QuickAddTypedNames(open: before.isEmpty ? [] : before + [named])
    }

    private func followWorkspaces() {
        guard let scopes = scoped?.scopes() else { return }
        scopeFollower = Task { [weak self] in
            for await scope in scopes {
                guard !Task.isCancelled else { return }
                self?.follow(scope)
            }
        }
    }

    private func follow(_ scope: WorkspaceScope) {
        guard !invalidated else { return }
        workspaceScope = scope
        bindStoredDraft(in: scope)
        guard !isSaving, workspaceFailure == nil else { return }
        // The draft's workspace is shown again.
        if failure?.isAboutWorkspace == true { phase = .editing }
        if readingWaits { scheduleParse() }
    }

    /// Whether the line may be read with the projects and labels this device shows: they are
    /// the draft's workspace's. Not before the workspaces are known.
    private var readsDraftWorkspace: Bool {
        guard scoped != nil, draft.workspace != nil else { return true }
        return workspaceScope != nil && workspaceFailure == nil
    }

    /// Whether an edited draft may take over `context`: only within its own workspace.
    private func isInDraftWorkspace(_ context: QuickAddContext) -> Bool {
        guard let scoped, draft.isEdited else { return true }
        guard let scope = liveScope else {
            return draft.workspace == nil && beginning?.choice == scoped.selection.chosen
        }
        guard let own = draft.workspace else { return true }
        return Self.workspace(for: .new(for: context, today: today), in: scope)?.id == own.id
    }

    /// Checks the draft's workspace against the account and this device's choice as they are
    /// now, for ``save()``.
    /// - Returns: What it was checked against; `nil` without workspaces to check.
    /// - Throws: ``WorkspaceScopeError`` when the draft can't be saved here.
    private func confirmWorkspace() async throws -> WorkspaceScope? {
        guard let scoped else { return nil }
        // Saved before the first delivery. Only a project needs the account's projects.
        if workspaceScope == nil, draft.projectID != nil {
            let scope = try await scoped.currentScope()
            if workspaceScope == nil { workspaceScope = scope }
        }
        let placement = try await scoped.placementScope()
        if draft.workspace == nil { bindStoredDraft(in: draft.projectID == nil ? placement : workspaceScope) }
        if let problem = placement.problem(placing: draft.workspace) { throw problem }
        return placement
    }

    // MARK: - Presenting

    /// Opens capture in `context` (see ``adopt(_:)``).
    /// - Parameter sourceID: The control that opened it, for the sheet's transition.
    public func present(in context: QuickAddContext, from sourceID: String? = nil) {
        openStoredDraft()
        inlineHeading = nil
        if !draft.isEdited || draft.initialSection == nil { adopt(context) }
        openedIn = context
        self.sourceID = sourceID
        isConfirmingDiscard = false
        isPresented = true
        refreshLabels()
    }

    /// Search may find a draft that was saved before the last app exit. Applying
    /// the query before that check would clear it along with the completed draft.
    public func presentFromSearch(title: String, from sourceID: String) async {
        guard !isPresented, !invalidated, !Task.isCancelled else { return }
        let destination = scoped?.selection.chosen
        await waitUntilReady()
        guard !isPresented, !invalidated, !Task.isCancelled, scoped?.selection.chosen == destination else { return }
        present(in: .inbox, title: title, from: sourceID)
    }

    /// Reads the account's labels again, for suggestions; one read at a time.
    public func refreshLabels() {
        guard labelLoad == nil else { return }
        let repository = repository
        labelLoad = Task { [weak self] in
            let labels = (try? await repository.currentLabels()) ?? []
            guard let self else { return }
            if labels != self.knownLabels { self.knownLabels = labels }
            self.seenLabels.formUnion(labels.map(\.id))
            self.labelLoad = nil
        }
    }

    /// What to suggest while an `@label` or `#project` is typed with the insertion point
    /// at `caret` (``QuickAddCompletion``); `nil` without recognition or when nothing fits,
    /// and while the line waits for its own workspace: names of the one shown would not be read.
    /// Projects are the ones the user can add tasks to (``projectOptions``).
    public func completion(caret: Int) -> QuickAddCompletion? {
        guard parsing != nil, recognitionEnabled(), readsDraftWorkspace else { return nil }
        return QuickAddCompletion.suggestions(
            in: draft.title, caret: caret, labels: knownLabels, projects: projectOptions.map(\.project),
            known: projects.rows.map(\.project), names: &searchNames, shown: { projects.shown($0) })
    }

    /// Writes `item` in place of the typed reference. A project is the draft's at once, as it was
    /// suggested: read later, its name would be the one of another owner's that came with a server
    /// restore since (issue #81).
    /// - Returns: Where the insertion point goes.
    public func accept(_ item: QuickAddCompletion.Item, of completion: QuickAddCompletion) -> Int {
        let result = completion.accepting(item, in: title)
        let start = min(completion.range.lowerBound, title.count)
        title = result.line
        if let project = item.project {
            // The text can be a path: the project below its parent.
            let parent = item.detail.map { Project(id: ProjectID("parent of \(project.id.rawValue)"), name: $0) }
            let picked = Project(id: project.id, name: item.name, parentID: parent?.id)
            typing.pick(
                start..<start + 1 + item.text.count, among: [parent, picked].compactMap(\.self),
                shownAt: project.listedAt)
            // What the server read in these words before was another choice.
            serverTokens.removeAll { $0.option == .project }
        }
        // Of several projects in a line the last one counts, as when it is read.
        let isLast = !tokens.contains { $0.option == .project && $0.range.lowerBound > completion.range.lowerBound }
        if let project = item.project, isLast {
            edit {
                ($0.projectID, $0.projectMark) = (project.id, project.listedAt)
                $0.optionsFromWords.insert(.project)
            }
        }
        return result.caret
    }

    /// Makes `context` the draft's context. The draft takes the context's project and
    /// due date unless the user already chose a project or date; a typed title is
    /// always kept. So an unsaved draft is never changed behind the user's back. A context of
    /// another workspace than the draft's changes nothing (issue #59).
    public func adopt(_ context: QuickAddContext) {
        guard !draft.hasChangedOptions, draft.initialSection == nil || !draft.isEdited else { return }
        guard isInDraftWorkspace(context) else { return }
        draft.initialSection = nil
        // Opened again with nothing typed: it is about the project as it is now (issue #81).
        if !draft.isEdited { (draft.projectMark, draft.initialProjectMark) = (restoreMark, restoreMark) }
        let fresh = QuickAddDraft.new(for: context, today: today)
        let unchanged =
            draft.context == context && draft.initialProjectID == fresh.initialProjectID
            && draft.initialDue == fresh.initialDue
        guard !unchanged else { return }
        edit { draft in
            draft.context = context
            draft.projectID = fresh.projectID
            draft.due = fresh.due
            draft.initialProjectID = fresh.initialProjectID
            draft.initialDue = fresh.initialDue
            (draft.projectMark, draft.initialProjectMark) = (restoreMark, restoreMark)
        }
    }

    /// Shows the sheet again for a draft restored from the store, for example after
    /// the app was terminated while the user was typing.
    /// - Returns: `true` when there was an edited draft to show.
    @discardableResult
    public func presentRestoredDraft() -> Bool {
        guard draft.isEdited else { return false }
        openedIn = nil
        sourceID = nil
        isPresented = true
        return true
    }

    // MARK: - The stored draft

    /// What is wrong with the draft kept on the device; `nil` when nothing is (issue #39).
    public var draftProblem: QuickAddDraftProblem? { store.problem }

    /// Tries again to store the current draft and to read an earlier one. The earlier draft
    /// opens when nothing has been typed; typed text is never replaced.
    public func retryDraft() {
        guard !isSaving else { return }
        if draft.isEdited {
            store.save(draft)
            windows.stored(self)
        }
        store.retry()
        guard !draft.isEdited, let earlier = store.load(), earlier.isEdited,
            !windows.isHeld(earlier, byOtherThan: self)
        else { return }
        take(earlier)
        readLine = nil
        scheduleParse()
    }

    /// Looks for a stored draft, as every opening of capture does: again for one that could
    /// not be read or written, then for one that no window holds.
    private func openStoredDraft() {
        if draftProblem != nil { retryDraft() }
        takeFreeDraft()
    }

    /// With nothing typed here, takes the stored draft when no window holds it any more: its
    /// window was closed, or built anew (audit E-8). Another window's draft stays there.
    private func takeFreeDraft() {
        guard !draft.isEdited, !isSaving, let stored = store.load(), stored.isEdited,
            !windows.isHeld(stored, byOtherThan: self)
        else { return }
        take(stored)
        readLine = nil
        scheduleParse()
    }

    /// Finds out whether the draft was saved already: the app ended, or the account changed,
    /// between storing the task and removing its draft, or its last save failed only on the
    /// way back. Such a draft is dropped. Text its task does not have stays, as a draft with
    /// IDs of its own: under the old ones the repository would take the task for stored and
    /// drop the text. What only the app has read otherwise since is no such text (``QuickAddDraft/found``).
    ///
    /// ``save()`` asks again when this has no answer yet, and ``waitUntilReady()``, too.
    private func settleStoredDraft() {
        let opened = draft
        let found = opened.found ?? opened
        let notes = attachedNotes
        let edits = handEdits
        // Asked again, it is still about what was sent first.
        if unsettled?.draft.commandID != opened.commandID {
            unsettled =
                if let sent = opened.sent {
                    Attempt(draft: sent, notes: nil, wasSent: true)
                } else {
                    Attempt(draft: found, notes: notes?.text, wasSent: false)
                }
            // The words wait for the user to name the project again. A task saved from the draft is there.
            if let project = found.heldProject { unsettled?.hold(project) }
        }
        settling?.cancel()
        settling = Task { [weak self, repository] in
            let answer = try? await Self.earlierSave(of: opened, in: repository)
            guard let self, !Task.isCancelled else { return }
            settling = nil
            guard !invalidated, !isSaving, let attempt = unsettled, attempt.draft.commandID == opened.commandID,
                let earlier = answer
            else { return }
            // Not stored: the save asks once more, as a write of the last session can still end.
            if case .none = earlier { return }
            // Use the same comparison as an immediate retry. A shorter title or a changed
            // project still needs its own draft even when the previous task exists.
            guard draft.title == opened.title, handEdits == edits, attachedNotes == notes,
                isStored(opened, notes: notes?.text, by: earlier, of: attempt)
            else {
                renewIDs()
                return
            }
            let context = openedIn
            reset()
            isConfirmingDiscard = false
            if let context { adopt(context) } else { isPresented = false }
        }
    }

    /// A draft as it was when it may have been stored as a task.
    private struct Attempt {
        var draft: QuickAddDraft
        /// Unknown, so `nil`, for a draft that came from the store.
        var notes: String?
        /// Whether a save sent `draft` just so. Otherwise it is only what the store held, which
        /// can have been edited after the save.
        var wasSent: Bool
        /// The project of a stored draft that waits for the user to name it again.
        var held: ProjectID?

        mutating func hold(_ project: ProjectID) {
            held = project
            draft = asStored(draft)
        }

        /// `other` with the project it had in the store, unless the line was changed since.
        func asStored(_ other: QuickAddDraft) -> QuickAddDraft {
            guard let held, other.projectID == untoldProject, other.title == draft.title else { return other }
            var other = other
            other.projectID = held
            return other
        }

        /// Whether `other` is the same task in the same place. Only that may be sent under the
        /// same IDs again.
        func isRepeated(by other: QuickAddDraft, notes: String?) -> Bool {
            let other = asStored(other)
            if let own = draft.workspace, let workspace = other.workspace, own.id != workspace.id { return false }
            return notes == self.notes && other.isStored(as: draft.task(createdAt: .distantPast, notes: notes))
        }
    }

    /// What the repository knows of a draft's `create` command.
    private enum EarlierSave {
        case none
        /// It was stored. The task as it is now; `nil` when it was deleted since.
        case stored(TaskItem?)
        /// The server refused the task, and it is gone from the device: nobody deleted it, and
        /// the draft may be all that is left of its text.
        case refused
    }

    /// - Throws: When the device's data cannot be read, which says nothing about the draft.
    private static func earlierSave(
        of draft: QuickAddDraft, in repository: any Repository
    ) async throws -> EarlierSave {
        // Outcomes are kept for a while only; the task itself says it, too.
        if let task = try await repository.currentTask(draft.taskID) { return .stored(task) }
        switch try await repository.commandSyncStateSnapshot(draft.commandID) {
        case .unknown: return .none
        case .rejected: return .refused
        case .pending, .sent, .confirmed, .failed, .cancelled: return .stored(nil)
        }
    }

    /// Waits until text from outside (the Mac's Services) can be added: it goes into the next
    /// task then, and not into one that is stored. No save runs, and the repository was asked
    /// about a draft that may have been saved already, also when that draft took the place of
    /// another one or its save failed meanwhile.
    ///
    /// Opens a stored draft first, as ``present(in:from:)`` does. Taken only there, it would
    /// get the text before it was known whether it is stored. So call that, and add the text,
    /// without waiting for anything in between.
    ///
    /// Returns at once when the model has ended (``invalidate()``), and not early when the
    /// calling task is cancelled.
    public func waitUntilReady() async {
        var asked: CommandID?
        while !invalidated {
            if isBusy {
                await waitWhileBusy()
                continue
            }
            openStoredDraft()
            guard !isBusy else { continue }
            // There may be no answer: the data could not be read, or a save ran. "Not stored"
            // can be outdated, too, since a write of the last session ended.
            guard let unsettled, unsettled.draft.commandID != asked else { return }
            asked = unsettled.draft.commandID
            settleStoredDraft()
        }
    }

    /// A save or a check of the draft runs. Never for a model that has ended: neither changes
    /// it any more, and the answer of an account that was left can take long.
    private var isBusy: Bool { !invalidated && (isSaving || isSettling) }

    private func waitWhileBusy() async {
        let states = Observations { @MainActor [weak self] in self?.isBusy ?? false }
        // In a task of its own: in a cancelled one the states end at once.
        await Task { for await isBusy in states where !isBusy { return } }.value
    }

    /// For ``save()``: whether `saving` was stored before, exactly as it is now. When only
    /// something like it was, or may still be, the draft gets new IDs and is a task of its own.
    private func wasSaved(_ saving: QuickAddDraft, notes: String?) async throws -> Bool {
        guard let attempt = unsettled, attempt.draft.commandID == saving.commandID else { return false }
        let earlier = try await Self.earlierSave(of: saving, in: repository)
        if isStored(saving, notes: notes, by: earlier, of: attempt) { return true }
        // A write that has not ended yet is stored once, whichever comes first, but only with
        // the text of the first.
        if case .none = earlier, attempt.isRepeated(by: saving, notes: notes) { return false }
        // Not of an ended session, and not of a draft that gave way meanwhile.
        if !invalidated, draft.commandID == saving.commandID { renewIDs() }
        return false
    }

    /// For ``save()``, before it reads the line again: whether an earlier save sent `opened` just
    /// so, and it was stored. The line can read differently by now: a label or project of it is
    /// gone, or "tomorrow" is another day.
    private func wasSentBefore(_ opened: QuickAddDraft, notes: String?) async throws -> Bool {
        guard let attempt = unsettled, attempt.wasSent, attempt.isRepeated(by: opened, notes: notes) else {
            return false
        }
        let earlier = try await Self.earlierSave(of: opened, in: repository)
        return isStored(opened, notes: notes, by: earlier, of: attempt)
    }

    /// Whether `attempt`, of which the repository knows `earlier`, stored `draft` with `notes`.
    /// What was sent counts, not the task as it is now: the task, its section or a label of it
    /// can have been changed or deleted since, also on another device, and the same draft would
    /// bring that back. Only without knowing what was sent does the task have to say it. A draft that
    /// the user left alone counts as the store had it, however the app reads its line now.
    private func isStored(
        _ draft: QuickAddDraft, notes: String?, by earlier: EarlierSave, of attempt: Attempt
    ) -> Bool {
        guard case let .stored(task) = earlier else { return false }
        let draft = attempt.asStored(draft.found ?? draft)
        if attempt.wasSent, attempt.isRepeated(by: draft, notes: notes) { return true }
        return task.map { isStored(draft, notes: notes, as: $0) } ?? false
    }

    /// Whether `task` is what saving `draft` with `notes` stores. An Inbox task is another one
    /// in another workspace, which the user can have chosen since.
    private func isStored(_ draft: QuickAddDraft, notes: String?, as task: TaskItem) -> Bool {
        if draft.projectID == nil, let own = draft.workspace, let scope = workspaceScope, scope.isPartitioned,
            scope.partition.own(own.id) != scope.partition.own(task.workspaceID)
        {
            return false
        }
        return draft.isStored(as: task, notes: notes)
    }

    /// Makes the draft a task of its own, apart from the one stored under its old IDs.
    private func renewIDs() {
        (unsettled, untouched) = (nil, nil)
        (draft.sent, draft.found) = (nil, nil)
        draft.taskID = .generate()
        draft.commandID = .generate()
        keepDraft()
    }

    /// Deletes the earlier draft that can't be read. What is being typed stays.
    public func discardEarlierDraft() {
        store.discardEarlier()
    }

    // MARK: - Recognising

    /// Reconcile an open or restored draft with the device's current choice.
    public func recognitionPreferenceChanged() {
        cancelReading()
        readLine = nil
        // Until now it may have been this device alone that answered.
        answeredWords = []
        if recognitionEnabled() {
            if !title.isEmpty { scheduleParse() }
        } else {
            clearRecognisedOptions()
        }
    }

    private func clearRecognisedOptions() {
        serverTokens = []
        (serverOnlyWords, answeredWords, unansweredWords) = ([:], [], [])
        (takenWords, passedWords, wordsBeforeHeld) = ([:], [], [:])
        guard !draft.optionsFromWords.isEmpty || !draft.tokens.isEmpty || !hints.isEmpty else { return }
        apply(nil, to: title, keepingLostProject: false)
        readLine = nil
    }

    /// Parses the line after typing pauses (``parseDelay``). The device's reading needs no
    /// network and is never held back; a request that may reach the server starts at most
    /// once a second (docs/design.md, "Capture": at most 60 parse requests a minute per
    /// account; the account's repository keeps that budget across all its windows,
    /// ``Repository/parseQuickAdd(_:today:now:)``).
    private func scheduleParse() {
        guard parsing != nil, recognitionEnabled() else { return }
        cancelReading()
        parseTask = Task { [weak self, parseDelay] in
            try? await Task.sleep(for: parseDelay)
            guard !Task.isCancelled else { return }
            await self?.parse(paced: true)
        }
    }

    /// Parses the line now and applies what was recognised: recognised words set their
    /// option, and an option set by words that are gone returns to how the context
    /// started. With a ``QuickAddStagedParsing`` the device's reading is applied first and
    /// the server's when it answers. Nothing changes when parsing fails, answers for a
    /// line that has changed since, or there is no ``parsing``; the line is then saved as
    /// typed, or with what the device read.
    public func parseNow() async {
        await parse(paced: false)
    }

    private func parse(paced: Bool) async {
        guard let parsing, recognitionEnabled() else { return }
        let line = draft.title
        func isCurrent() -> Bool {
            !Task.isCancelled && recognitionEnabled() && draft.title == line && !isSaving && canRead()
        }
        /// Not with another workspace's projects and labels; read once the draft's is back.
        func canRead() -> Bool {
            readingWaits = !readsDraftWorkspace
            return !readingWaits
        }
        /// Waits until ``serverInterval`` (a second) has passed since the last request that
        /// may reach the server.
        func pace() async {
            guard paced, let lastParseStart else { return }
            let wait = serverInterval - lastParseStart.duration(to: .now)
            if wait > .zero { try? await Task.sleep(for: wait) }
        }
        if line.allSatisfy(\.isWhitespace) {
            serverTokens = []
            apply(nil, to: line)
            return
        }
        guard canRead() else { return }
        // Before the device's reading and the wait for the server's turn: an option chosen
        // by hand during either is "in the meantime" for a late answer.
        let editsAtStart = handEdits
        guard let staged = parsing as? any QuickAddStagedParsing else {
            await pace()
            guard isCurrent() else { return }
            lastParseStart = .now
            let isOnDevice = parsing is any QuickAddDeviceReading
            var result: QuickAddParseResult?
            do {
                result = try await parsing.parse(line)
            } catch {
                return
            }
            if isOnDevice { result = keepingServerWords(result, in: line) }
            let gone = await goneProject(notIn: result)
            let earlier = await standIn(for: result, in: line, isOnDevice: isOnDevice)
            guard isCurrent() else { return }
            apply(
                keepingChoicesByHand(result, since: editsAtStart, in: line), to: line, gone: gone, earlier: earlier)
            return
        }
        let preview = await staged.preview(line)
        let gone = await goneProject(notIn: preview)
        let shown = keepingServerWords(preview, in: line)
        let earlier = await standIn(for: shown, in: line)
        guard isCurrent() else { return }
        apply(
            keepingChoicesByHand(shown, since: editsAtStart, in: line), to: line, gone: gone, earlier: earlier)

        await pace()
        guard isCurrent() else { return }
        // Where nobody is asked, what is shown is the answer.
        let question = ask(staged, about: line, preview: staged.asksServer ? preview : shown)
        let refined: QuickAddParseResult?
        do {
            refined = try await question.answer.value
        } catch {
            // Offline, refused or too slow: what the device read stands.
            if self.question?.answer == question.answer { self.question = nil }
            return
        }
        // Given up meanwhile, or applied by a save already.
        guard self.question?.answer == question.answer else { return }
        let stillGone = await goneProject(notIn: refined)
        // Names that are open since the line was stored: without a server it is the device that takes none of them.
        let isOnDevice = !staged.asksServer && !typing.openRanges.isEmpty
        let stillEarlier = await standIn(
            for: refined, in: line, isOnDevice: isOnDevice, asksServer: staged.asksServer)
        guard isCurrent() else { return }
        // A late answer never overrides what the user chose by hand in the meantime.
        if question.asked.duration(to: .now) > serverBudget, handEdits != editsAtStart { return }
        apply(
            answer: refined, beside: preview, to: line, since: editsAtStart, gone: stillGone, earlier: stillEarlier)
    }

    /// Applies what the server read in `line`.
    /// - Parameters:
    ///   - preview: The device's reading of the line.
    ///   - edits: ``handEdits`` when the line was read.
    private func apply(
        answer: QuickAddParseResult?, beside preview: QuickAddParseResult?, to line: String, since edits: Int,
        gone: ProjectID? = nil, earlier: EarlierProject?
    ) {
        serverTokens = (answer?.tokens ?? []).filter { !(preview?.tokens.contains($0) ?? false) }
        if let earlier {
            serverTokens.removeAll { $0.option == .project }
            serverTokens.append(earlier.words)
        }
        noteServerWords(in: answer, beside: preview, of: line, standingFor: earlier?.words)
        answeredLine = line
        // Words that only waited for this answer don't go on to wait when it names no project.
        let isSettled = draft.tokens.contains {
            $0.value == .project(Self.untoldProject) && unansweredWords.contains(ProjectMatcher.folded($0.text))
        }
        apply(
            keepingChoicesByHand(answer, since: edits, in: line), to: line, keepingLostProject: !isSettled,
            gone: gone, earlier: earlier)
        unansweredWords = []
    }

    // MARK: - Asking the server

    private struct Question {
        let line: String
        let asked: ContinuousClock.Instant
        let answer: Task<QuickAddParseResult?, any Error>
    }

    /// Asks the server about `line` after `delay`.
    private func ask(
        _ staged: any QuickAddStagedParsing, about line: String, preview: QuickAddParseResult?,
        after delay: Duration = .zero
    ) -> Question {
        let question = Question(
            line: line, asked: .now + delay,
            answer: Task { [weak self] in
                if delay > .zero { try await Task.sleep(for: delay) }
                // One that is given up before its turn takes no turn.
                self?.lastParseStart = .now
                return try await staged.refined(line, preview: preview)
            })
        self.question = question
        return question
    }

    private func cancelReading() {
        parseTask?.cancel()
        question?.answer.cancel()
        question = nil
        waiting?.finish()
    }

    /// The server's reading of `line` for a save, from the request that is on its way or a new one; `nil` when
    /// there is none before `limit` ends, it failed, or the line was changed.
    private func answer(
        of staged: any QuickAddStagedParsing, about line: String, preview: QuickAddParseResult?,
        within limit: Task<Void, Never>
    ) async -> QuickAddParseResult? {
        let question =
            question.flatMap { $0.line == line ? $0 : nil }
            ?? ask(
                staged, about: line, preview: preview,
                after: max(.zero, lastParseStart.map { serverInterval - $0.duration(to: .now) } ?? .zero))
        // Not a task group, which would wait for a request that doesn't end when it is cancelled.
        let (answers, continuation) = AsyncStream.makeStream(of: QuickAddParseResult.self)
        waiting = continuation
        let asking = Task {
            if case let .success(reading) = await question.answer.result {
                continuation.yield(reading ?? QuickAddParseResult())
            }
            continuation.finish()
        }
        let timer = Task {
            await limit.value
            continuation.finish()
        }
        defer {
            asking.cancel()
            timer.cancel()
            waiting = nil
        }
        for await answer in answers { return answer }
        question.answer.cancel()
        if self.question?.answer == question.answer { self.question = nil }
        return nil
    }

    /// A `#word` of the line that can name a project.
    private struct ProjectWord {
        /// What this device reads: "#Garden" of "#Garden&Shed", and all of "#Paper Work" if it has that project.
        var text: String
        var range: Range<Int>
        /// The project that it names on this device.
        var project: ProjectID?
        /// The word as the server reads it (``endOfServerWord(from:in:)``), folded.
        var key: String
        /// ``key``, or what this device reads if that is longer, with the next word if a name could go on there.
        var name: String
        /// Whether more than a punctuation mark follows what this device reads, before the next space.
        var goesOn: Bool
        /// Whether the server can read a longer name there than this device (``canBelongToName(_:)``).
        var canBeLonger: Bool
        /// Whether only the server can say what it names: none or several projects here, the start of one's name, or
        /// a whole name that goes on, as in "#Garden&Shed" and "#Paper Work".
        var isOpen: Bool
    }

    /// The `#words` of `line` that can name a project, from left to right, going by the device's `reading`. Not the
    /// ones the user keeps as text.
    private func projectWords(in reading: QuickAddParseResult?, of line: String) -> [ProjectWord] {
        guard let reading else { return [] }
        let characters = Array(line)
        let read = reading.tokens.map(\.range) + reading.hints.map(\.range)
        func word(_ text: String, _ range: Range<Int>, naming project: ProjectID? = nil) -> ProjectWord? {
            guard range.upperBound <= characters.count, !isProjectText(text) else { return nil }
            let next = Self.endOfNextWord(after: range.upperBound, in: characters).flatMap { end in
                let word = range.upperBound..<end
                let isName = characters[word].contains { $0.isLetter || $0.isNumber }
                return isName && !read.contains { $0.overlaps(word) } ? end : nil
            }
            let end = Self.endOfServerWord(from: range.lowerBound, in: characters)
            let rest = end > range.upperBound ? characters[range.upperBound..<end] : []
            let goesOn = !rest.allSatisfy { ",.;:!?)".contains($0) }
            let isWhole = project.map { id in
                projects.name(for: id).map { ProjectMatcher.isSpelledOut($0, by: text) } ?? true
            }
            return ProjectWord(
                text: text, range: range, project: project,
                key: ProjectMatcher.folded(String(characters[range.lowerBound..<end])),
                name: ProjectMatcher.folded(
                    String(characters[range.lowerBound..<(next ?? max(end, range.upperBound))])),
                goesOn: goesOn, canBeLonger: Self.canBelongToName(rest),
                isOpen: isWhole != true || goesOn || next != nil)
        }
        let named = reading.tokens.compactMap { token -> ProjectWord? in
            guard case let .project(id) = token.value else { return nil }
            return word(token.text, token.range, naming: id)
        }
        let unnamed = reading.hints.compactMap { hint -> ProjectWord? in
            switch hint.reason {
            // Of several names that it has, this device takes none, but the server takes the first.
            case .noProject, .severalProjects, .severalReferences: word(hint.text, hint.range)
            default: nil
            }
        }
        return (named + unnamed).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Whether the user keeps the `#word` `words` as text: a project or the Inbox was chosen by hand since.
    private func isProjectText(_ words: String) -> Bool {
        wordsAtHandEdit[.project]?.isSuperset(of: QuickAddLine.words(words)) == true
            || draft.keptAsText.contains { $0.option == .project && $0.text == words }
    }

    /// Where the `#words` of `line` are that this device reads as names of projects, up to the first space.
    private func projectReferences(in line: String) -> [Range<Int>] {
        guard line.contains("#") else { return [] }
        return LocalQuickAddGrammar(line: line, today: today).phrases().projects.map { reference in
            let start = line.distance(from: line.startIndex, to: reference.range.lowerBound)
            return start..<start + line[reference.range].count
        }
    }

    private static func text(of range: Range<Int>, in line: String) -> String {
        String(line.dropFirst(range.lowerBound).prefix(range.count))
    }

    /// The project that words of the line gave the draft; `nil` while they only wait for one.
    private var projectFromWords: ProjectID? {
        draft.optionsFromWords.contains(.project) && draft.projectID != Self.untoldProject ? draft.projectID : nil
    }

    /// For ``QuickAddDraft/typedNames``.
    private var typedNames: QuickAddTypedNames? {
        guard draft.title.contains("#") else { return nil }
        let undecided = undecidedNames.filter { !typing.isOpen($0) }
        return QuickAddTypedNames(open: typing.openRanges + undecided, picked: typing.pickedRanges)
    }

    /// The names of the line that nobody has read together. If one of them gave the draft its project, that is this
    /// one and the ones in front of it: the ones that ``lostProject(beside:in:isOnDevice:)`` would look at if the
    /// server named that project now. If none did, it is every project of the line, if there are several: this device
    /// takes none of them. Not if they wait, unless names of the line are open already.
    private var undecidedNames: [Range<Int>] {
        let line = draft.title
        guard line.count(where: { $0 == "#" }) > 1 else { return [] }
        let words = projectReferences(in: line).filter { word in
            !isProjectText(Self.text(of: word, in: line))
                && !draft.waitingBeside.contains { $0.range.overlaps(word) }
        }
        /// The projects that the window listed under the name `word` when the characters at `range` were typed; `nil`
        /// when it had no list.
        func projects(as word: Range<Int>, at range: Range<Int>) -> Set<QuickAddToken.Value>? {
            let lists = typing.moments(of: range).compactMap { $0.window ?? self.projects.firstListed }
            guard !lists.isEmpty else { return nil }
            return Set(
                lists.compactMap { ProjectMatcher.token(at: word.lowerBound, in: line, among: $0.projects)?.value })
        }
        guard let project = projectFromWords.map(QuickAddToken.Value.project) else {
            let named = words.map { (range: $0, projects: projects(as: $0, at: $0) ?? []) }
            // One that names nothing any more, typed again beside a name that is still open.
            let isAnyOpen = !typing.openRanges.isEmpty
            let isWaiting = draft.projectID == Self.untoldProject || !draft.waitingBeside.isEmpty
            let isSeveral = Set(named.flatMap(\.projects)).count > 1 && (isAnyOpen || !isWaiting)
            return named.filter { $0.projects.isEmpty ? isAnyOpen && typing.wasOpen($0.range) : isSeveral }.map(\.range)
        }
        // A letter of it can have been typed again since it was read.
        let named =
            draft.tokens.last { $0.value == project }?.range
            ?? words.last { projects(as: $0, at: $0)?.contains(project) != false }
        guard let named else { return [] }
        /// Whether `word` named another project when the characters at `range` were typed; `nil` when nothing tells.
        func isOther(_ word: Range<Int>, at range: Range<Int>) -> Bool? {
            projects(as: word, at: range).map { $0.contains { $0 != project } }
        }
        let before = words.filter { word in
            guard word.upperBound <= named.lowerBound else { return false }
            if typing.isOpen(named), typing.wasOpen(word) { return true }
            return typing.contains(word) { $0.mark != nil }
                && !answeredWords.contains(serverWord(at: word.lowerBound, in: line))
                && (isOther(word, at: word) != false || isOther(word, at: named) == true)
        }
        return before.isEmpty ? [] : before + [named]
    }

    /// The `#words` of `line` for which the server may know a project that this device doesn't have, and that it has
    /// not spoken of yet. The first word that it has a project for counts, so none after that one is open.
    private func openWords(in reading: QuickAddParseResult?, of line: String) -> [ProjectWord] {
        let characters = Array(line)
        var open: [ProjectWord] = []
        // It names a project of this device, and nobody said yet whether the server has that one, too.
        var unasked: ProjectWord?
        for word in projectWords(in: reading, of: line) {
            if let known = serverOnlyProject(of: word, in: characters) {
                // Typed again once the project is here, only the server can read it.
                let isRead = draft.tokens.contains {
                    // Or a word in front of it holds it back since the server's answer.
                    let isHeld =
                        $0.value == .project(Self.untoldProject)
                        && (answeredLine == line || typing.isFromBeforeWait(word.range))
                    return ($0.range.overlaps(word.range) || isHeld) && isServerToken($0)
                }
                if let unasked { open.append(unasked) } else if isListed(known.project), !isRead { open.append(word) }
                break
            }
            if word.isOpen, !answeredWords.contains(word.name) { open.append(word) }
            if isTaken(word) { break }
            if unasked == nil, word.project != nil, !answeredWords.contains(word.key) { unasked = word }
        }
        return open
    }

    /// Whether the server's last answer took this word, for the project that it names here.
    private func isTaken(_ word: ProjectWord) -> Bool {
        word.project != nil && answeredWords.contains(word.key) && !passedWords.contains(word.key)
    }

    private func isServerToken(_ token: QuickAddToken) -> Bool {
        serverTokens.contains { $0.value == token.value && $0.text == token.text }
    }

    /// Where the server ends the `#word` that begins at `start`: at the next space, without a comma or semicolon
    /// before it. Any other mark is part of the name.
    private static func endOfServerWord(from start: Int, in characters: [Character]) -> Int {
        let word = characters[start...].prefix { !$0.isWhitespace }
        return word.lastIndex { !",;".contains($0) }.map { $0 + 1 } ?? word.endIndex
    }

    /// Whether `rest`, which follows the words that this device reads without a space, can be more of the name, like
    /// "&Shed" of "#Garden&Shed" and "++" of "#C++". Marks that end a sentence, a quote or a bracket can't. Chinese and
    /// Japanese go on behind them without a space.
    private static func canBelongToName(_ rest: ArraySlice<Character>) -> Bool {
        guard let first = rest.first, !"、。，．；：！？）」』】〉》".contains(first) else { return false }
        return !rest.allSatisfy { character in
            guard !",.;:!?…،؛؟।\"'".contains(character) else { return true }
            return character.unicodeScalars.allSatisfy {
                switch $0.properties.generalCategory {
                case .closePunctuation, .initialPunctuation, .finalPunctuation, .dashPunctuation: true
                default: false
                }
            }
        }
    }

    /// Where the word after the space at `end` ends, without punctuation marks behind it; `nil` when there is none.
    private static func endOfNextWord(after end: Int, in characters: [Character]) -> Int? {
        let start = characters[end...].prefix(while: \.isWhitespace).endIndex
        let word = characters[start...].prefix { !$0.isWhitespace }
        guard start > end, let last = word.lastIndex(where: { !",.;:!?)".contains($0) }) else { return nil }
        return last + 1
    }

    /// The project the line's words set when `reading` doesn't name it again and this device
    /// doesn't have it any more, as stored now: the window's list can be behind (issue #81).
    private func goneProject(notIn reading: QuickAddParseResult?) async -> ProjectID? {
        guard let project = draft.projectID, draft.optionsFromWords.contains(.project),
            reading?.tokens.contains(where: { $0.value == .project(project) }) != true,
            let stored = try? await (scoped?.base ?? repository).currentProjects(),
            !stored.contains(where: { $0.id == project })
        else { return nil }
        return project
    }

    /// The projects that a `#project` typed now can mean: the ones of the draft's workspace, also while the
    /// window shows another one. `nil` before the window has a list.
    private var typedAmong: ListedProjects? {
        guard projects.hasLoaded else { return nil }
        var listed = ListedProjects(projects: projects.projects, mark: projects.mark)
        if let scope = liveScope, let shown = scope.current, let own = draft.workspace?.id,
            scope.workspaces.contains(where: { $0.id == own }), own != shown
        {
            listed.projects = scope.allProjects.filter { scope.partition.workspace(ofProject: $0.id) == own }
        }
        return listed
    }

    /// The project that words of the line named until now, with what was known of a restore then.
    private typealias EarlierProject = (words: QuickAddToken, mark: RestoreMark?)

    /// Stands for the project of words when nothing tells which one they mean, or not yet: a server was restored
    /// since they were typed, or could have been, or they name a project that this device didn't have then. No
    /// project has this ID, so the draft can't be saved until the user chooses or types again, or the next
    /// readings tell that the words mean a project this device had.
    nonisolated static let untoldProject = ProjectID("dayline.untold-since-restore")

    /// The project that the words named when they were typed, or read last, when `reading` takes them for
    /// another one only because the first is gone or a server was restored since (issue #81). They go on to
    /// mean the first one, however long the user types on next to them. `nil` when `reading` stands.
    ///
    /// The names are looked up in the list the window had then. Nobody is asked, and the store is read only
    /// when the words name another project than the draft's, or one that this list didn't have. When a server was
    /// restored since they were typed, that list can't always tell: a line from the store is opened with a later
    /// one, it may have had no project of the name, and some names only the server knows. Then it is
    /// ``untoldProject``, also when the draft has the project already: the server can have named it before this
    /// device knew of the restore.
    /// - Parameter isOnDevice: Whether this device read the line. The server can name a project that this device
    ///   doesn't have yet: a new one, or one that a restore brought. Both look the same until the next sync. If
    ///   the words are short for another one here, it is ``untoldProject`` until then.
    private func earlierProject(
        than reading: QuickAddParseResult?, in line: String, isOnDevice: Bool = true
    ) async -> EarlierProject? {
        guard draft.title == line,
            let now = reading?.tokens.last(where: { $0.option == .project })
                .flatMap({ QuickAddToken(value: $0.value, range: $0.range, in: line) }),
            case let .project(nowNamed) = now.value,
            !(nowNamed == draft.projectID && draft.optionsFromWords.contains(.project) && draft.tokens.contains(now)
                && (nowNamed == Self.untoldProject || typing.contains(now.range) { wasListed(nowNamed, at: $0) }))
        else { return nil }
        // A list that comes while the store is read says nothing of the line.
        let firstListed = projects.firstListed
        // Read after the line was, so a restore that `reading` knows of counts here, too.
        let heard = try? await repository.restoreMark()
        guard draft.title == line else { return nil }
        let (project, projectMark) = (draft.projectID.map(QuickAddToken.Value.project), draft.projectMark)
        // Read as it already, also when only the server knows the name.
        let isFromWords = draft.optionsFromWords.contains(.project)
        let untold = QuickAddToken(value: .project(Self.untoldProject), range: now.range, text: now.text)
        var read = draft.tokens.last {
            $0.value == project && $0.range == now.range && isFromWords && $0.value != untold.value
        }
        let byServer = serverTokens.last {
            $0.option == .project && $0.text == now.text && $0.value != untold.value
        }
        if read == nil, let byServer { read = QuickAddToken(value: byServer.value, range: now.range, text: now.text) }
        var known: (moment: QuickAddTyping.Moment, words: QuickAddToken?)?
        func named(at moment: QuickAddTyping.Moment) -> QuickAddToken? {
            if let known, known.moment === moment { return known.words }
            let listed = moment.listed ?? firstListed
            let mark = heard ?? restoreMark
            let typedMark = moment.mark == nil ? typing.storedMark : listed?.mark ?? mark
            let isRestored = mark.isAfterRestore(since: typedMark)
            var words = read
            if let read, case let .project(id) = read.value {
                // A project this device didn't have then can have come with the restore.
                if isRestored, !wasListed(id, at: moment) { words = untold }
            } else {
                words = ProjectMatcher.token(at: now.range.lowerBound, in: line, among: listed?.projects ?? [])
                if (listed?.mark ?? mark).isAfterRestore(since: typedMark) || (words == nil && isRestored) {
                    words = untold
                }
            }
            known = (moment, words)
            return words
        }
        // A name that meant nothing yet has to be typed again as a whole.
        let typed = typing.moment(
            of: now.range,
            isNew: { moment in
                let words = named(at: moment)?.value
                return project != now.value && project != words && words != untold.value
            },
            isReplaced: { named(at: $0).map { $0.value != now.value } ?? false })
        guard let typed, let words = named(at: typed), words.value != now.value,
            case let .project(id) = words.value
        else { return nil }
        let isDrafts = words.value == project
        let earlier = (words, isDrafts ? projectMark : typed.mark)
        let listed = typed.listed ?? firstListed
        if !isOnDevice {
            let name = listed?.projects.first { $0.id == id }?.name
            let isSpelledOut = name.map { ProjectMatcher.isSpelledOut($0, by: words.text) } ?? false
            if isSpelledOut || byServer?.value == words.value { return earlier }
        }
        guard let mark = heard, let stored = try? await (scoped?.base ?? repository).currentProjects()
        else { return earlier }
        if !isOnDevice, !stored.contains(where: { $0.id == nowNamed }) { return (untold, typed.mark) }
        // A line from the store can be older than every list of this window, and is if its time isn't known.
        let isTimeKnown = projectMark != nil && projectMark != RestoreMark()
        let isOlder = isDrafts && (isTimeKnown ? projectMark != mark : typed.mark == nil)
        return isOlder || listed?.mark != mark || !stored.contains { $0.id == id } ? earlier : nil
    }

    /// Whether the window listed `project` at `moment`. If not, a sync brought it since, or only the server knows it.
    /// `true` when that isn't known: in a line from the store, and without a list.
    private func wasListed(_ project: ProjectID, at moment: QuickAddTyping.Moment) -> Bool {
        guard moment.mark != nil, let listed = moment.listed ?? projects.firstListed else { return true }
        return listed.projects.contains { $0.id == project }
    }

    /// What the words that `reading` takes for a project stand for instead; `nil` when `reading` stands. Words that
    /// wait already (``untoldProject``) go on to wait: a project of this device never takes their place here.
    /// - Parameters:
    ///   - isOnDevice: Whether this device read the line.
    ///   - asksServer: Whether a server says which of several names counts. If none does, what stands behind the name
    ///     that is left holds the text back, too, as it did when this device read the line.
    private func standIn(
        for reading: QuickAddParseResult?, in line: String, isOnDevice: Bool = true, asksServer: Bool = true
    ) async -> EarlierProject? {
        let named = reading?.tokens.last { $0.option == .project }
        guard let named, named.value != .project(Self.untoldProject) else { return nil }
        let own = await ownStandIn(for: named, of: reading, in: line, isOnDevice: isOnDevice)
        guard own?.words.value != .project(Self.untoldProject) else { return own }
        let words = own?.words ?? named
        if let lost = await lostProject(beside: words, in: line, isOnDevice: isOnDevice) { return lost }
        guard !isOnDevice, !asksServer else { return own }
        return await lostProject(beside: words, in: line, isOnDevice: true) ?? own
    }

    /// ``standIn(for:in:isOnDevice:asksServer:)`` for what `reading` names, whatever stands beside it.
    private func ownStandIn(
        for named: QuickAddToken, of reading: QuickAddParseResult?, in line: String, isOnDevice: Bool
    ) async -> EarlierProject? {
        let earlier = await earlierProject(than: reading, in: line, isOnDevice: isOnDevice)
        if let earlier, isOnDevice || earlier.words.range.upperBound >= named.range.upperBound { return earlier }
        // "#Paper&Work" doesn't mean the "Paper" of this device when the server has a project of the whole name.
        if let new = await unconfirmedProject(in: reading, line: line, isOnDevice: isOnDevice) { return new }
        guard let earlier, draft.title == line,
            typing.contains(named.range, where: { restoreMark.isAfterRestore(since: $0.mark ?? typing.storedMark) })
        else { return nil }
        // Nor does it after a restore, which can have given the longer name to another project.
        return (QuickAddToken(value: .project(Self.untoldProject), range: named.range, text: named.text), earlier.mark)
    }

    /// The other `#word` of `line` that a project of this device had while `named` was in the line, if it names that one
    /// no more: the project is gone, or has another name (issue #81). The line went there, or to none of several. That
    /// it now names only the project of `named` is nothing the user did, and others can see that one. So the words keep
    /// the draft: with the project it has from them, else as ``untoldProject``. `nil` when `named` stands: it is what
    /// the draft shows already, or the user typed its whole name since, or deleted the other word.
    ///
    /// The server can have lost the project before this device hears of it. Its answer looks the same for one that was
    /// made here and isn't sent yet. So the words wait for both, until the user names a project again.
    ///
    /// In a form that was opened again, a word that nobody has read with `named` counts also if no project has the name
    /// any more, and in front of a `named` that the form shows for this device, too (``QuickAddTypedNames/open``).
    ///
    /// Nobody is asked. The store is read only when the server passes over a name that it wouldn't find anyway, or that
    /// stands in front of one the user picked or typed again.
    /// - Parameter isOnDevice: Whether this device read the line. It takes none of several names, the server the first.
    ///   So for the server only the words in front of `named` count, also one that was typed there while the draft
    ///   showed `named`.
    private func lostProject(
        beside named: QuickAddToken, in line: String, isOnDevice: Bool
    ) async -> EarlierProject? {
        let isFromWords = draft.optionsFromWords.contains(.project)
        let project = draft.projectID
        let isShown = named.value == project.map(QuickAddToken.Value.project)
        let isPicked = typing.isPicked(named.range)
        let isOpen = !isPicked && typing.isOpen(named.range)
        guard draft.title == line, line.count(where: { $0 == "#" }) > 1,
            // Where the form was opened says nothing of the words.
            !isShown || (isFromWords ? !isOnDevice || isOpen : project == draft.initialProjectID)
        else { return nil }
        let first = projects.firstListed
        let typed = typing.moments(of: named.range)
        // Every letter of the name is newer than the wait of the line, if there is one.
        let isNew = !named.range.dropFirst().contains { typing.isFromBeforeWait($0..<$0 + 1) }
        let waiting = (draft.tokens + draft.waitingBeside).filter { $0.value == .project(Self.untoldProject) }
        let beforeHeld = wordsBeforeHeld[serverWord(at: named.range.lowerBound, in: line)] ?? []
        var stored: [Project]?
        for word in projectReferences(in: line)
        where !word.overlaps(named.range)
            && ((isOnDevice && !(isShown && isFromWords)) || word.upperBound <= named.range.lowerBound)
        {
            let key = serverWord(at: word.lowerBound, in: line)
            let isUnread =
                isOpen && typing.wasOpen(word)
                && (word.upperBound <= named.range.lowerBound || (isOnDevice && !isShown))
            // Typed in front of what the draft shows, the word counts, until the server has spoken of it.
            if isShown, isFromWords, !isUnread,
                isPicked || answeredWords.contains(key) || !typing.contains(word, where: { $0.mark != nil })
            {
                continue
            }
            let held = draft.tokens.last {
                isFromWords && $0.value == project.map(QuickAddToken.Value.project)
                    && $0.value != .project(Self.untoldProject) && $0.range.overlaps(word)
            }
            func name(among listed: [Project]) -> QuickAddToken? {
                ProjectMatcher.token(at: word.lowerBound, in: line, among: listed)
            }
            /// The words with the project that they had at `moment`.
            func had(at moment: QuickAddTyping.Moment) -> QuickAddToken? {
                // A line from the store is as old as what the draft has from it.
                let isStored = moment.mark == nil
                if let held, isStored { return held }
                let listed = (moment.window ?? first)?.projects ?? []
                if let held, let project {
                    let isHere =
                        isProjectKeptAside
                        ? restoreMark.keepsAside(project, chosenAt: moment.mark ?? RestoreMark())
                        : ProjectDestinations.projects(in: listed).contains { $0.id == project }
                    if isHere { return held }
                }
                guard isStored else { return name(among: listed) }
                // It had one when it was typed, whatever that is called by now.
                return name(among: listed) ?? name(among: first?.projects ?? [])
                    ?? (isUnread ? Self.waiting(word, in: line) : nil)
            }
            // Typed after `named`, the word can have a project that came in between.
            let last = typing.moments(of: word).max { $0.number < $1.number }
            let beside = typed.lazy.compactMap { moment in
                had(at: moment) ?? last.flatMap { $0.number > moment.number ? had(at: $0) : nil }
            }.first
            guard let beside, beside.value != named.value, !beside.range.overlaps(named.range),
                case let .project(lost) = beside.value,
                !isProjectText(beside.text), !isProjectText(Self.text(of: word, in: line))
            else { continue }
            // This device also finds "Budget 2027" by "#2027". The server finds only the start of a name.
            let start = ProjectMatcher.normalized(beside.text.split(separator: "/").last ?? "")
            let isStart = projects.name(for: lost).map { ProjectMatcher.normalized($0).hasPrefix(start) } ?? true
            // Typed after the user saw that the line waits, `named` is chosen.
            let isNamedAgain =
                beforeHeld.contains { ProjectMatcher.folded($0) == key }
                || (isNew && waiting.contains { $0.range.overlaps(word) })
            if !isOnDevice, takenWords[key]?.project != lost, isPicked || isNamedAgain || !isStart {
                // As long as the project is here, nothing says that it is lost.
                let current: [Project]
                if let stored { current = stored } else { current = (try? await repository.currentProjects()) ?? [] }
                stored = current
                guard draft.title == line else { return nil }
                if name(among: current)?.value == beside.value { continue }
            }
            if let held { return (held, draft.projectMark) }
            let mark = typing.moment(of: beside.range, isNew: { _ in false }, isReplaced: { _ in false })?.mark
            return (QuickAddToken(value: .project(Self.untoldProject), range: beside.range, text: beside.text), mark)
        }
        return nil
    }

    /// ``untoldProject`` for the first name in front of `named` that nobody has read with it since the form was opened
    /// again (``QuickAddTypedNames/open``), or that was typed since; `nil` when there is none.
    private func openWord(before named: QuickAddToken, in line: String) -> QuickAddToken? {
        guard typing.isOpen(named.range), !typing.isPicked(named.range) else { return nil }
        return projectReferences(in: line).first { word in
            word.upperBound <= named.range.lowerBound && !isProjectText(Self.text(of: word, in: line))
                && (typing.wasOpen(word)
                    || (typing.contains(word) { $0.mark != nil }
                        && ProjectMatcher.token(
                            at: word.lowerBound, in: line, among: projects.firstListed?.projects ?? []) != nil))
        }.map { Self.waiting($0, in: line) }
    }

    /// ``untoldProject`` for the words at `range`.
    private static func waiting(_ range: Range<Int>, in line: String) -> QuickAddToken {
        QuickAddToken(value: .project(untoldProject), range: range, text: text(of: range, in: line))
    }

    /// The word that begins at `start` as the server reads it, as in ``takenWords``.
    private func serverWord(at start: Int, in line: String) -> String {
        let characters = Array(line)
        return ProjectMatcher.folded(String(characters[start..<Self.endOfServerWord(from: start, in: characters)]))
    }

    /// ``untoldProject`` for words that `reading` takes for a project this device didn't have when they were
    /// typed: only the server knew it. The user has to name it once it is here, by typing the whole `#word` again
    /// or choosing the project (issue #81). `nil` when `reading` stands.
    ///
    /// The project's ID decides, and the window's list when the `#word` was typed. So a project that this device
    /// had under another name is no new one. A line from the store has only the hash of that list: if projects came
    /// or went since, it can't tell which, and a name that was not read before counts as one that this device
    /// didn't have. So it does without the hash, as in a line of an earlier version.
    private func unconfirmedProject(
        in reading: QuickAddParseResult?, line: String, isOnDevice: Bool
    ) async -> EarlierProject? {
        guard
            let now = reading?.tokens.last(where: { $0.option == .project })
                .flatMap({ QuickAddToken(value: $0.value, range: $0.range, in: line) }),
            case let .project(id) = now.value, id != Self.untoldProject
        else { return nil }
        let first = projects.firstListed
        var current = typedAmong
        if current == nil, let stored = try? await repository.currentProjects() {
            current = ListedProjects(projects: stored, mark: restoreMark)
        }
        let named = draft.optionsFromWords.contains(.project) ? draft.projectID : nil
        guard draft.title == line, named != id else { return nil }
        let isWaiting = named == Self.untoldProject
        // Not one that waits only because nobody had said which name counts. What stands in front of it is looked at
        // on its own (``lostProject(beside:in:isOnDevice:)``).
        let isHeld =
            !(typing.wasDecided && typing.isOpen(now.range))
            && (draft.tokens + draft.waitingBeside).contains {
                $0.value == .project(Self.untoldProject) && $0.range.overlaps(now.range)
            }
        let isNamedElsewhere = draft.tokens.contains { $0.option == .project && !$0.range.overlaps(now.range) }
        func has(_ listed: ListedProjects?) -> Bool { listed?.projects.contains { $0.id == id } == true }
        let isHere = isOnDevice || has(current)

        var known: (moment: QuickAddTyping.Moment, had: Bool)?
        /// Whether this device had the project when a part of the line was typed.
        func had(at moment: QuickAddTyping.Moment) -> Bool {
            if let known, known.moment === moment { return known.had }
            let isStored = moment.mark == nil
            let had: Bool
            if isStored, isHeld || typing.storedFingerprint == nil {
                // The words waited for a sync when the draft was stored, and still do. Or the draft doesn't say what
                // there was: a project of the same name can have taken the place of the one that was meant.
                had = false
            } else if isStored, let typed = typing.storedFingerprint {
                had = [moment.listed, first, current].contains { has($0) && $0?.fingerprint == typed }
            } else if !isStored, let listed = moment.listed ?? first {
                had = has(listed)
            } else {
                // Nothing tells what there was.
                had = isHere && !isWaiting
            }
            known = (moment, had)
            return had
        }
        // Words that named another project when they were read, and were typed on since, are a new name. Not the ones
        // that wait for a sync: finishing or correcting them doesn't confirm the project.
        func isNew(since moment: QuickAddTyping.Moment) -> Bool {
            guard !isWaiting, !isNamedElsewhere else { return false }
            let listed = moment.listed ?? first
            let then = ProjectMatcher.token(at: now.range.lowerBound, in: line, among: listed?.projects ?? [])
            return then?.value != named.map(QuickAddToken.Value.project)
        }
        let typed = typing.moment(of: now.range, isNew: isNew(since:), isReplaced: { !had(at: $0) })
        guard typed.map(had(at:)) != true else { return nil }
        return (QuickAddToken(value: .project(Self.untoldProject), range: now.range, text: now.text), typed?.mark)
    }

    /// Reads the line on the device when that has not happened since the last change, so
    /// that a task saved at once is the same as one saved after a pause (issue #4). A line
    /// that was read is left alone: what its chips show, the server's reading included, is
    /// what is saved. Only a project that a restore put in question since is not: the last
    /// check is about what the draft has by then (``standIn(for:in:isOnDevice:asksServer:)``, issue #81).
    ///
    /// The server is asked, or its answer waited for, only when it reads lines for this account
    /// and has not said yet what a `#word` names that the device can't settle
    /// (``openWords(in:of:)``): it may be a project that isn't here yet (issue #81). That takes
    /// at most ``serverWait``. Without an answer, words that name a project here mean that one,
    /// if no other of the line does, and a number is text, like the one of a ticket. Any other
    /// word keeps the task in the form until the server answers or the user chooses, also in
    /// front of a project of this device, and so does a longer name that begins with one
    /// (``unansweredProject(_:in:of:)``).
    /// - Parameters:
    ///   - placement: What ``confirmWorkspace()`` checked.
    ///   - started: When Add was pressed.
    /// - Throws: ``WorkspaceScopeError`` when this device shows another workspace by the time
    ///   the line was read; that reading is not applied.
    private func readBeforeSaving(in placement: WorkspaceScope?, since started: ContinuousClock.Instant) async throws {
        let device = parsing as? any QuickAddDeviceReading
        // One for the whole save, however often the line changes meanwhile.
        var limit: Task<Void, Never>?
        defer { limit?.cancel() }
        /// The line of which this save asked the server everything it could.
        var asked: String?
        var isChecked = false
        while let device, recognitionEnabled(), !isChecked || readLine != draft.title, !Task.isCancelled {
            let line = draft.title
            let edits = handEdits
            let isRead = readLine == line
            let server = (device as? any QuickAddStagedParsing).flatMap { $0.asksServer ? $0 : nil }
            var preview: QuickAddParseResult?
            var open: [ProjectWord] = []
            if !isRead || (server != nil && asked != line && line.contains("#")) {
                preview = await device.preview(line)
                guard draft.title == line else { continue }
                if server != nil { open = openWords(in: preview, of: line) }
            }
            // Last, what the draft has by now.
            isChecked = isRead && open.isEmpty
            var answer: QuickAddParseResult?
            if let server, !open.isEmpty {
                let left = Self.serverWait - started.duration(to: .now)
                let running = limit ?? Task { [sleep] in try? await sleep(left) }
                limit = running
                answer = await self.answer(of: server, about: line, preview: preview, within: running)
                // Quick Entry can have ended its account session meanwhile.
                if invalidated { return }
                // What was read is about the earlier line.
                guard draft.title == line else { continue }
            }
            // What is shown stays when the server says nothing.
            var reading = answer
            if reading == nil {
                reading =
                    isRead
                    ? QuickAddParseResult(tokens: draft.tokens, hints: hints) : keepingServerWords(preview, in: line)
            }
            var unanswered = answer == nil ? unansweredProject(open, in: reading, of: line) : nil
            // Words that waited before, or had a project that isn't read any more, are not up to the missing answer.
            let waiting = unanswered == nil ? nil : waitingWords(in: line, beside: reading)
            if let waiting { unanswered = (waiting, draft.projectMark) }
            if let unanswered {
                reading?.hints.removeAll { $0.range == unanswered.words.range }
                reading?.tokens.append(unanswered.words)
            }
            let earlier: EarlierProject? =
                if let unanswered { unanswered } else {
                    await standIn(for: reading, in: line, isOnDevice: answer == nil)
                }
            // Typed on, switched off or cancelled meanwhile: look again.
            guard recognitionEnabled(), draft.title == line, !Task.isCancelled else { continue }
            if isChecked, earlier == nil { continue }
            if let scoped, let placement,
                let problem = Self.scope(placement, choosing: scoped.selection.chosen).problem(placing: draft.workspace)
            {
                throw problem
            }
            asked = line
            if let answer {
                apply(answer: answer, beside: preview, to: line, since: edits, earlier: earlier)
            } else if !isRead || earlier != nil {
                apply(keepingChoicesByHand(reading, since: edits, in: line), to: line, earlier: earlier)
            }
            if let unanswered, waiting == nil {
                unansweredWords.insert(ProjectMatcher.folded(unanswered.words.text))
            }
        }
        if !recognitionEnabled() { clearRecognisedOptions() }
    }

    /// ``untoldProject`` for the words that held the draft back before the save (``heldWords(in:gone:)``), or gave it a
    /// project that `reading` doesn't find any more; `nil` when there are none, or when they only wait for an answer
    /// (``unansweredWords``).
    ///
    /// The server's next answer settles only words that wait for nothing else. Taken for some of those, a `#project`
    /// that an earlier version stored would become text of an Inbox task once the server says that it has none.
    private func waitingWords(in line: String, beside reading: QuickAddParseResult?) -> QuickAddToken? {
        let read = reading?.tokens ?? []
        guard var words = lostProject(in: line, found: read.filter { $0.option != .project }, gone: nil),
            case let .project(id) = words.value, !unansweredWords.contains(ProjectMatcher.folded(words.text)),
            // One of this device gives way to another one that the line names.
            !isListed(id) || !read.contains(where: { $0.option == .project })
        else {
            return heldWords(in: line, gone: nil).last { word in
                !read.contains { $0.option != .project && $0.range.overlaps(word.range) }
            }
        }
        words.value = .project(Self.untoldProject)
        return words
    }

    /// ``untoldProject`` for the first of the `open` words that the server, which didn't answer, could take for a project
    /// other than the one that `reading` finds in the line, if it finds any. Not for a number.
    ///
    /// The server takes the first word that it has a project for, and all of the word. So "#Haus #Work" can mean a Haus
    /// that isn't here yet instead of the Work that is, and "#Garden&Shed" a project of that name instead of Garden.
    /// A word behind a project of this device changes nothing, and neither do more words behind its name.
    private func unansweredProject(
        _ open: [ProjectWord], in reading: QuickAddParseResult?, of line: String
    ) -> EarlierProject? {
        let read = reading?.tokens ?? []
        let named = read.last { $0.option == .project }
        guard named?.value != .project(Self.untoldProject) else { return nil }
        let found = open.first { word in
            let name = word.project == nil ? word.text : word.key
            guard name.contains(where: \.isLetter),
                !read.contains(where: { $0.option != .project && $0.range.overlaps(word.range) })
            else { return false }
            guard let named else { return true }
            // Not if it is what the server read there before.
            if word.range.overlaps(named.range) {
                return word.canBeLonger && word.project.map(QuickAddToken.Value.project) == named.value
            }
            return word.range.lowerBound < named.range.lowerBound
        }
        guard let found else { return nil }
        let mark = typing.moment(of: found.range, isNew: { _ in false }, isReplaced: { _ in false })?.mark
        guard found.project != nil, found.canBeLonger else {
            return (QuickAddToken(value: .project(Self.untoldProject), range: found.range, text: found.text), mark)
        }
        // The whole word, so that "#Garden" is another one once the rest is deleted.
        let characters = Array(line)
        let start = found.range.lowerBound
        let words = start..<Self.endOfServerWord(from: start, in: characters)
        return (
            QuickAddToken(value: .project(Self.untoldProject), range: words, text: String(characters[words])), mark
        )
    }

    /// `result` without the words for an option the user chose by hand after `edits`, that
    /// is, after the line was read, and without the words that were already in the line when
    /// the user chose their option (picked before typing paused). Choosing an option by hand
    /// keeps its recognised words as text; these words are the same case, only that their
    /// recognition arrives after the choice. They are kept as text too, so the next parse
    /// does not bring them back.
    ///
    /// A late answer is dropped whole before it gets here (``serverBudget``). This applies
    /// to an answer in time, and to the device's own reading.
    private func keepingChoicesByHand(_ result: QuickAddParseResult?, since edits: Int, in line: String)
        -> QuickAddParseResult?
    {
        guard !handEditOfOption.isEmpty, var result else { return result }
        func isText(_ token: QuickAddToken) -> Bool {
            (handEditOfOption[token.option] ?? 0) > edits
                || wordsAtHandEdit[token.option]?.isSuperset(of: QuickAddLine.words(token.text)) == true
        }
        let late = result.tokens.filter(isText)
            .compactMap { QuickAddToken(value: $0.value, range: $0.range, in: line) }
        guard !late.isEmpty else { return result }
        result.tokens.removeAll(where: isText)
        edit(byReading: true) { draft in
            for token in late
            where !draft.keptAsText.contains(where: { $0.option == token.option && $0.text == token.text }) {
                draft.keptAsText.append(token)
            }
        }
        return result
    }

    /// The device's reading with what the server read in its last answer, for words that
    /// are still in the line as they were (``QuickAddDraft/tokens`` follows the words as
    /// the line changes and drops a token whose words are gone).
    ///
    /// Without this, a word only the server reads lost its option at every pause until the
    /// server answered again, and for good when it did not: the chip came and went, and a
    /// task saved in between had lost what the chip had shown. The server's reading stands
    /// in for the device's of exactly the same words, and is added where the device read
    /// neither the option nor any of the words. The server's next answer replaces it all.
    private func keepingServerWords(_ preview: QuickAddParseResult?, in line: String) -> QuickAddParseResult? {
        let preview = keepingServerOnlyWords(preview, in: line)
        let held = draft.tokens.filter(isServerToken)
        guard !held.isEmpty else { return preview }
        var result = preview ?? QuickAddParseResult()
        for token in held {
            if let index = result.tokens.firstIndex(where: { $0.option == token.option && $0.range == token.range }) {
                result.tokens[index] = token
            } else if !result.tokens.contains(where: { $0.option == token.option || $0.range.overlaps(token.range) }),
                !result.hints.contains(where: { $0.range.overlaps(token.range) })
            {
                result.tokens.append(token)
            }
        }
        return result
    }

    /// Remembers what the server's answer says of the `#words` of `line`. It takes the first one it has a project for.
    /// Every other one is `unmatched`, also if it has a project for that one, too (docs/server-contract.md, "Quick-add
    /// parse"). So the words before the first have no project there, and nothing is known of the ones after it.
    /// - Parameters:
    ///   - preview: The device's reading of the line.
    ///   - words: What stands for them instead (``standIn(for:in:isOnDevice:asksServer:)``).
    private func noteServerWords(
        in answer: QuickAddParseResult?, beside preview: QuickAddParseResult?, of line: String,
        standingFor words: QuickAddToken?
    ) {
        // If the server found none, it is the one this device reads. The words after that count as unknown, too.
        let taken = answer?.tokens.last { $0.option == .project }
        (answeredWords, passedWords) = ([], [])
        let characters = Array(line)
        var before: Set<String> = []
        for word in projectWords(in: preview, of: line) {
            if let taken, taken.range.lowerBound < word.range.lowerBound { break }
            answeredWords.formUnion([word.key, word.name])
            if taken?.range.lowerBound == word.range.lowerBound { break }
            serverOnlyWords[word.key] = nil
            if word.project != nil { passedWords.insert(word.key) }
            let start = word.range.lowerBound
            before.insert(String(characters[start..<Self.endOfServerWord(from: start, in: characters)]))
        }
        let waits = QuickAddToken.Value.project(Self.untoldProject)
        guard let taken, taken.value != waits, case let .project(id) = taken.value else { return }
        let end =
            taken.text.contains(where: \.isWhitespace)
            ? taken.range.upperBound : Self.endOfServerWord(from: taken.range.lowerBound, in: characters)
        let key = ProjectMatcher.folded(String(characters[taken.range.lowerBound..<end]))
        takenWords[key] = (id, isListed(id))
        // Not if only a word in front of it holds it back (``lostProject(beside:in:isOnDevice:)``).
        if let words, words.value == waits, words.range.overlaps(taken.range) { wordsBeforeHeld[key] = before }
        let isReadHere = preview?.tokens.contains { $0.value == taken.value && $0.range.overlaps(taken.range) } == true
        let isOnlyThere = (words == nil || words?.value == waits) && !(isReadHere && isListed(id))
        serverOnlyWords[key] = isOnlyThere ? id : nil
    }

    /// The project of ``serverOnlyWords`` that the server reads in `word`, and its words, the longest that fit. `nil`
    /// if this device reads the same project there.
    private func serverOnlyProject(
        of word: ProjectWord, in characters: [Character]
    ) -> (words: Range<Int>, project: ProjectID)? {
        guard !serverOnlyWords.isEmpty else { return nil }
        let start = word.range.lowerBound
        var ends = [Self.endOfServerWord(from: start, in: characters)]
        if !word.goesOn { ends.append(word.range.upperBound) }
        let most = serverOnlyWords.keys.map { $0.split(whereSeparator: \.isWhitespace).count }.max() ?? 1
        var end = word.range.upperBound
        for _ in 1..<max(most, 1) {
            guard let next = Self.endOfNextWord(after: end, in: characters) else { break }
            ends.append(next)
            end = next
        }
        for end in ends.sorted(by: >) where end >= word.range.upperBound {
            let words = ProjectMatcher.folded(String(characters[start..<end]))
            guard let project = serverOnlyWords[words] else { continue }
            return project == word.project ? nil : (start..<end, project)
        }
        return nil
    }

    /// The device's reading of `line` with what the server said of its `#words` instead, for the first one that it had
    /// a project for: ``untoldProject`` as long as that one has to be named again, else the project. Saved at once
    /// after a change of the line, it would otherwise be text of an Inbox task, or go to a project of this device that
    /// the words are short for or begin with, or that is named beside it.
    private func keepingServerOnlyWords(_ preview: QuickAddParseResult?, in line: String) -> QuickAddParseResult? {
        guard var reading = preview else { return preview }
        let characters = Array(line)
        for word in projectWords(in: preview, of: line) {
            if let token = serverToken(for: word, in: characters, beside: reading) {
                reading.tokens.removeAll { $0.option == .project || $0.range.overlaps(token.range) }
                reading.hints.removeAll { $0.range.overlaps(token.range) }
                reading.tokens.append(token)
                return reading
            }
            if isTaken(word) { break }
        }
        return preview
    }

    /// What the server said of `word`, as far as this device doesn't read the same there.
    private func serverToken(
        for word: ProjectWord, in characters: [Character], beside reading: QuickAddParseResult
    ) -> QuickAddToken? {
        let known = serverOnlyProject(of: word, in: characters)
        let asksServer = (parsing as? any QuickAddStagedParsing)?.asksServer == true
        // The words as they were read. What this device names by all of them is looked at later (``standIn``).
        if let held = draft.tokens.last(where: { $0.option == .project && $0.range.overlaps(word.range) }),
            case let .project(id) = held.value,
            word.project == nil || held.range.upperBound > word.range.upperBound
        {
            // Of a stored line nothing else is known. It gives way only to a new reading of the same words. Once the
            // server has no project for them, or where it isn't asked, also to another one whose whole name was typed
            // since.
            let isStored = !typing.contains(held.range) { $0.mark != nil }
            let isUpToServer = asksServer && !answeredWords.contains(word.name)
            let stands =
                if id == Self.untoldProject {
                    known != nil
                        || (isStored
                            && reading.tokens.contains { token in
                                token.option == .project
                                    && (isUpToServer || typing.contains(token.range) { $0.mark == nil })
                            })
                } else {
                    isListed(id) && (isServerToken(held) || (isStored && word.project != nil))
                }
            if stands { return held }
        }
        // Typed again. The device alone can't read it even if the project is here by now, so the server is asked.
        guard let known, asksServer || !isListed(known.project) else { return nil }
        // It was here and is gone: it gives way to another project that the user named since.
        if takenWords[ProjectMatcher.folded(String(characters[known.words]))]?.wasListed == true,
            !isListed(known.project), let other = reading.tokens.last(where: { $0.option == .project }),
            !other.range.overlaps(known.words),
            !typing.contains(other.range, where: { wasListed(known.project, at: $0) })
        {
            return nil
        }
        return QuickAddToken(
            value: .project(Self.untoldProject), range: known.words, text: String(characters[known.words]))
    }

    /// Whether the window lists the project, in the draft's workspace.
    private func isListed(_ id: ProjectID) -> Bool {
        typedAmong?.projects.contains { $0.id == id } == true
    }

    /// The words that set the draft's project, when they are still in `line` but were not
    /// read as a project again (`found`), although the project was not given up by the user:
    /// it is gone or takes no tasks any more, or the draft is being saved with what its chip
    /// shows. They keep the project, so that ``save()`` says it is unavailable instead of
    /// putting the task into the Inbox (issue #59). One kept aside after a restore is gone, too. In a form that was
    /// opened again, a name in front of them that nobody has read with them waits instead (``openWord(before:in:)``).
    /// - Parameter gone: What ``goneProject(notIn:)`` says of this reading.
    private func lostProject(in line: String, found: [QuickAddToken], gone: ProjectID?) -> QuickAddToken? {
        guard let projectID = draft.projectID, draft.optionsFromWords.contains(.project),
            let token = QuickAddLine.relocate(draft.tokens, in: line).last(where: { $0.value == .project(projectID) }),
            !found.contains(where: { $0.option == .project || $0.range.overlaps(token.range) }),
            Self.endsWord(token, in: line)
        else { return nil }
        guard isSaving || isProjectLost(gone: gone) else { return nil }
        return openWord(before: token, in: line) ?? token
    }

    /// Whether the words of `token` end there in `line`: "#Work" typed on to "#Workshop" names something else.
    private static func endsWord(_ token: QuickAddToken, in line: String) -> Bool {
        let rest = line.dropFirst(token.range.upperBound)
        return rest.first.map { $0.isWhitespace || ",.;:!?)".contains($0) } ?? true
    }

    /// Whether the draft's project is gone or takes no tasks any more, as far as known.
    private func isProjectLost(gone: ProjectID?) -> Bool {
        guard let projectID = draft.projectID else { return false }
        if isProjectKeptAside || gone == projectID { return true }
        let project: Project?
        if draft.workspace != nil {
            project = workspaceScope?.allProjects.first { $0.id == projectID }
        } else {
            // Not known yet: the save, which reads the line again, decides.
            guard projects.hasLoaded else { return false }
            project = projects.project(projectID)
        }
        return project?.isArchived != false || team?.canWriteTasks(in: projectID) == false
    }

    /// The words of `line` that hold the draft back, or did before another project of the line took the text
    /// (``QuickAddDraft/waitingBeside``), each as ``untoldProject``. The other project settles nothing about them: they
    /// were neither typed again nor chosen. Not the ones that wait only for an answer (``unansweredWords``).
    /// - Parameter gone: What ``goneProject(notIn:)`` says of this reading.
    private func heldWords(in line: String, gone: ProjectID?) -> [QuickAddToken] {
        // Without recognition they are text.
        guard recognitionEnabled() else { return [] }
        let isLost = draft.optionsFromWords.contains(.project) && isProjectLost(gone: gone)
        let project = isLost ? draft.projectID : nil
        let words = draft.tokens.filter {
            guard case let .project(id) = $0.value else { return false }
            return id == Self.untoldProject || id == project
        }
        let held = (draft.waitingBeside + words).map {
            QuickAddToken(value: .project(Self.untoldProject), range: $0.range, text: $0.text)
        }
        return QuickAddLine.relocate(held, in: line).filter {
            Self.endsWord($0, in: line) && !unansweredWords.contains(ProjectMatcher.folded($0.text))
        }
    }

    private func apply(
        _ result: QuickAddParseResult?, to line: String, keepingLostProject: Bool = true, gone: ProjectID? = nil,
        earlier: EarlierProject? = nil
    ) {
        readLine = line
        let team = team
        var found = result?.tokens ?? []
        var hints = result?.hints ?? []
        // Not when the user has chosen a project by hand since.
        let earlier = found.contains { $0.option == .project } ? earlier : nil
        if let earlier { found.removeAll { $0.option == .project || $0.range.overlaps(earlier.words.range) } }
        // A `#project` the user may only view is not applied (below); say so.
        for token in found {
            guard case let .project(id) = token.value, let team, !team.canWriteTasks(in: id) else { continue }
            hints.append(
                QuickAddHint(text: token.text, range: token.range, reason: .viewOnly(projects.name(for: id) ?? "")))
        }
        self.hints = hints.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var writable = found.filter { token in
            guard case let .project(id) = token.value, let team else { return true }
            return team.canWriteTasks(in: id)
        }
        let held = heldWords(in: line, gone: gone)
        // Behind words that wait, a project that was there before they did is no choice, whatever the server says now.
        // Nor is it once the one beside them, which had the text meanwhile, is deleted.
        if earlier == nil, draft.projectID == Self.untoldProject || draft.isWaitingBeside,
            let named = writable.last(where: { $0.option == .project }), typing.isFromBeforeWait(named.range),
            held.contains(where: { $0.range.upperBound <= named.range.lowerBound })
        {
            writable.removeAll { $0.option == .project }
        }
        var lost = earlier?.words ?? (keepingLostProject ? lostProject(in: line, found: writable, gone: gone) : nil)
        // The project that took the text from them is not in the line any more.
        lost = lost ?? held.last { word in
            !writable.contains { $0.option == .project || $0.range.overlaps(word.range) }
        }
        if let lost { found = writable + [lost] }
        keptProject = lost.flatMap { if case let .project(id) = $0.value { id } else { nil } }
        // This reading says which name counts, or the draft waits.
        if let named = lost ?? writable.last(where: { $0.option == .project }),
            named.value != .project(Self.untoldProject)
        {
            self.typing.settle()
        }
        let (typing, restoreMark) = (typing, restoreMark)
        edit(byReading: true) { draft in
            let (project, mark) = (draft.projectID, draft.projectMark)
            let tokens = found.compactMap { QuickAddToken(value: $0.value, range: $0.range, in: line) }
                .filter { token in
                    !draft.keptAsText.contains { $0.option == token.option && $0.text == token.text }
                }
                // A `#project` the user may only view is not applied: the server would
                // refuse the task there (issue #334). Its words stay in the title, as
                // for a name that matches no project.
                .filter { token in
                    guard case let .project(id) = token.value, let team, token.value != lost?.value else { return true }
                    return team.canWriteTasks(in: id)
                }
            let placed = QuickAddLine.relocate(tokens, in: line)
            // A due date the user chose by hand stays, also when a repeat rule is typed.
            let dueByHand = draft.due != draft.initialDue && !draft.optionsFromWords.contains(.due)
            for option in draft.optionsFromWords where !placed.contains(where: { $0.option == option }) {
                draft.resetToContext(option)
            }
            draft.optionsFromWords = []
            // Every `@name` adds its label, once.
            draft.labelIDs = []
            // The last words for an option win.
            for token in placed {
                switch token.value {
                case let .due(due):
                    draft.due = due
                    if draft.start == .someday { draft.start = nil }
                case let .deadline(day): draft.deadline = day
                case let .priority(level): draft.priority = min(max(level, 1), TaskItem.defaultPriority)
                case let .project(id): draft.projectID = id
                case let .label(id, _):
                    if !draft.labelIDs.contains(id) { draft.labelIDs.append(id) }
                case let .recurrence(rule, firstDue):
                    draft.recurrence = rule
                    // The rule's first date, when no words chose a date (upstream: "A rule
                    // set on a task without a due date gives it one").
                    if let firstDue, !dueByHand, !placed.contains(where: { $0.option == .due }) {
                        draft.due = firstDue
                        draft.evening = false
                        draft.start = nil
                        draft.optionsFromWords.insert(.due)
                    }
                }
                draft.optionsFromWords.insert(token.option)
            }
            if let earlier, placed.contains(where: { $0.value == earlier.words.value }) {
                draft.projectMark = earlier.mark
            } else if let words = placed.last(where: { $0.option == .project }), let named = draft.projectID {
                func isReplaced(since mark: RestoreMark?) -> Bool {
                    restoreMark.keepsAside(named, chosenAt: mark ?? RestoreMark())
                }
                let typed = typing.moment(
                    of: words.range, isNew: { _ in named != project }, isReplaced: { isReplaced(since: $0.mark) })?.mark
                // Read again, the words still mean the project they named first, until the whole word is typed
                // again after the restore.
                let isKept =
                    typed == nil || isReplaced(since: typed)
                    || draft.tokens.contains { $0.value == words.value }
                draft.projectMark = named == project && isKept ? mark : typed
            }
            draft.tokens = placed
            draft.waitingBeside = held.filter { word in !placed.contains { $0.range.overlaps(word.range) } }
        }
        self.typing.wasRead()
        // Beside words that go on to wait, what was typed since is still new, also while another project has the text.
        let isWaiting = draft.projectID == Self.untoldProject
        if isWaiting ? held.isEmpty : !draft.isWaitingBeside { self.typing.setWaiting(isWaiting) }
    }

    // MARK: - Saving

    /// Saves the draft as a new task in one step and closes capture.
    ///
    /// The draft is kept until the task is stored, and stays when the save fails, so
    /// the user's text is never lost. A line typed or pasted just before is read first
    /// (``readBeforeSaving(in:since:)``).
    /// - Returns: `true` when the task was created.
    @discardableResult
    public func save() async -> Bool {
        guard canSave else { return false }
        // The server may be reading this line already. A save that needs its answer waits for that one.
        if question?.line != draft.title { cancelReading() }
        // From here on no parse that is still running changes the draft.
        phase = .saving
        let started = ContinuousClock.now
        do {
            // The line is read with the shown workspace's projects and labels, so not before
            // that is known to be the draft's.
            let placement = try await confirmWorkspace()
            let opened = draft
            if try await wasSentBefore(opened, notes: attachedNotes?.text) { return endStoredSave(of: opened) }
            try await readBeforeSaving(in: placement, since: started)
            cancelReading()
        } catch {
            return endSave(error is CancellationError || invalidated ? nil : Self.failure(for: error))
        }
        await dropLostLabels()
        guard !invalidated, !Task.isCancelled, draft.taskDraft.canSave else { return endSave(nil) }
        var saving = draft
        // Read with the draft: from here on this task is saved as it was when Add was pressed.
        let notes = attachedNotes?.text
        // A draft can outlive its section, its project or the right to write there.
        let takesTask: Bool
        do {
            if try await wasSaved(saving, notes: notes) { return endStoredSave(of: saving) }
            (saving.taskID, saving.commandID) = (draft.taskID, draft.commandID)
            takesTask = try await isTargetAvailable(for: saving)
        } catch {
            return endSave(error is CancellationError || invalidated ? nil : Self.failure(for: error))
        }
        // Quick Entry may have ended its account session during the lookup.
        guard !invalidated, !Task.isCancelled, draft.taskDraft.canSave else { return endSave(nil) }
        // The projects are the shown workspace's: after a switch meanwhile none is the draft's.
        guard takesTask else { return endSave(workspaceFailure ?? Self.unavailableTarget(of: saving)) }
        guard allowsSaving?() != false else { return endSave(nil) }
        let task = saving.task(createdAt: now(), notes: notes)
        // If the app ends before the draft is removed, the stored one says what was saved, also
        // when it is edited meanwhile.
        draft.sent = saving
        if windows.writer === self {
            store.save(draft)
            store.flush()
        }
        // An error or a cancellation from here on does not say that nothing was stored. Only a
        // refused target does: this attempt does not count then.
        let earlier = unsettled
        unsettled = Attempt(draft: saving, notes: notes, wasSent: true)
        do {
            let id = try await create(task, from: saving)
            guard !invalidated else { return false }
            let saved = QuickAddSavedTask(id: id, task: task)
            lastSaved = saved
            lastUndone = nil
            undoFailure = nil
            // What was typed while the task was written is not part of it (audit D-9).
            reset(keeping: Self.typedWhileSaving(saving, line: draft.title))
            isPresented = false
            arrival?.show(task.id)
            onSave?(saved)
            return true
        } catch is CancellationError {
            return endSave(nil)
        } catch CommandError.unsupported(_, .readOnlyProject) {
            // The repository knows of a lost role before the window's team does.
            unsettled = earlier
            return endSave(Self.unavailableTarget(of: saving))
        } catch {
            let failure = Self.failure(for: error)
            if failure.needsAnotherTarget { unsettled = earlier }
            return endSave(failure)
        }
    }

    /// Ends a save of `saving`, which an earlier one stored already: there is nothing to write,
    /// and nothing this session could undo.
    /// - Returns: `true`, for ``save()``; `false` when the model has ended meanwhile.
    private func endStoredSave(of saving: QuickAddDraft) -> Bool {
        guard !invalidated else { return false }
        reset(keeping: Self.typedWhileSaving(saving, line: draft.title))
        isPresented = false
        return true
    }

    /// Labels the account no longer has are not saved. Their words stay in the title with a
    /// hint, as for an `@name` that names no label. All workspaces count: the lists follow
    /// the shown one a moment later.
    private func dropLostLabels() async {
        guard !seenLabels.isDisjoint(with: draft.labelIDs),
            let current = try? await (scoped?.base ?? repository).currentLabels()
        else { return }
        let lost = seenLabels.intersection(draft.labelIDs).subtracting(current.map(\.id))
        guard !lost.isEmpty else { return }
        func isLost(_ token: QuickAddToken) -> Bool {
            if case let .label(id, _) = token.value { lost.contains(id) } else { false }
        }
        hints += draft.tokens.filter(isLost).map { QuickAddHint(text: $0.text, range: $0.range, reason: .noLabel) }
        serverTokens.removeAll(where: isLost)
        edit(byReading: true) { draft in
            draft.tokens.removeAll(where: isLost)
            draft.labelIDs.removeAll(where: lost.contains)
            if draft.labelIDs.isEmpty { draft.optionsFromWords.remove(.labels) }
        }
    }

    /// Stores the task, in the draft's workspace or not at all: the last check and the write
    /// go together (``WorkspaceScopedRepository/create(_:id:in:chosenAt:isKnown:)``). This device had the
    /// draft's project a moment ago, so it is gone when it is missing then.
    private func create(_ task: TaskItem, from draft: QuickAddDraft) async throws -> CommandID {
        let mark = draft.projectMark ?? RestoreMark()
        guard let scoped else {
            return try await repository.create(task, id: draft.commandID, chosenAt: mark, isKnown: true)
        }
        return try await scoped.create(task, id: draft.commandID, in: draft.workspace, chosenAt: mark, isKnown: true)
    }

    /// Ends a save that created nothing. The draft stays, and stays in sight: when the inline
    /// editor is gone, or its heading takes no tasks any more, it opens in the sheet.
    /// - Returns: `false`, for ``save()``.
    private func endSave(_ failure: Failure?) -> Bool {
        phase = failure.map(Phase.failed) ?? .editing
        let target = draft.projectID.map { TaskListHeading.section($0, draft.section?.id) }
        let lostHeading = failure?.needsAnotherTarget == true && target == inlineHeading
        if leavesInlineAfterSave || lostHeading {
            isConfirmingDiscard = false
            sourceID = nil
            inlineHeading = nil
        }
        return false
    }

    /// Whether `draft` can be saved where it points, from the data stored on the device,
    /// without a network request. A project that is not here is gone, or did not come with a
    /// sync yet, and takes nothing. The project is read last, and the window's own lists after
    /// it, so as little as possible can change before the write.
    /// - Throws: When that data cannot be read, which says nothing about the target.
    private func isTargetAvailable(for draft: QuickAddDraft) async throws -> Bool {
        guard let projectID = draft.projectID else { return true }
        if let section = draft.section {
            let current = try await repository.currentSections(projectID)
            guard
                current.contains(where: {
                    $0.id == section.id && $0.projectID == projectID && $0.deletedAt == nil
                })
            else { return false }
        }
        let current = try await repository.currentProjects()
        guard current.first(where: { $0.id == projectID })?.isArchived == false else { return false }
        return team?.canWriteTasks(in: projectID) != false
    }

    private static func unavailableTarget(of draft: QuickAddDraft) -> Failure {
        draft.section == nil ? .projectUnavailable : .sectionUnavailable
    }

    private var invalidated = false

    /// A detached Quick Entry view may still deliver a queued action after an account switch.
    public func invalidate() {
        invalidated = true
        cancelReading()
        scopeFollower?.cancel()
        restoreFollower?.cancel()
        settling?.cancel()
        settling = nil
        onSave = nil
        allowsSaving = nil
        lastSaved = nil
        lastUndone = nil
        attachedNotes = nil
        isPresented = false
    }

    // MARK: - Closing

    /// Cancel: closes right away when nothing was edited, otherwise asks "Discard this
    /// task?" (``isConfirmingDiscard``). Does nothing while a save runs.
    public func cancel() {
        guard !isSaving else { return }
        if draft.isEdited {
            isConfirmingDiscard = true
        } else {
            discard()
        }
    }

    /// Throws the draft away and closes capture.
    public func discard() {
        guard !isSaving else { return }
        reset()
        isConfirmingDiscard = false
        isPresented = false
    }

    /// Answers "Discard this task?" with "Keep Editing".
    public func keepEditing() {
        isConfirmingDiscard = false
    }

    // MARK: - Ramble

    /// Switches from typing to Ramble, several tasks from one spoken or typed note (issue
    /// #11). `nil` where there is no window to show it, as in the Mac's Quick Entry panel;
    /// then no Ramble button is shown (no UI that does nothing).
    public var rambleAction: (@MainActor () -> Void)?

    /// `true` when capture offers the Ramble button.
    public var showsRambleButton: Bool { rambleAction != nil }

    /// Leaves typing for Ramble. Capture closes without asking: an edited draft is
    /// kept (and stored), so it is still there the next time capture opens.
    public func startRamble() {
        guard let rambleAction, !isSaving else { return }
        isConfirmingDiscard = false
        isPresented = false
        rambleAction()
    }

    // MARK: - Undo

    /// Undoes the task created by the most recent save.
    /// - Returns: `true` when it was undone.
    @discardableResult
    public func undoLastSave() async -> Bool {
        guard let saved = lastSaved else { return false }
        return await undo(saved.id) != nil
    }

    /// Undoes the command `commandID` through ``Repository/undo(_:)``: the `create`
    /// of a saved task, or, to redo, the inverse returned by an earlier undo.
    /// - Returns: The ID of the inverse command (undo that to redo), or `nil` when the
    ///   undo failed (``undoFailure``).
    @discardableResult
    public func undo(_ commandID: CommandID) async -> CommandID? {
        guard !invalidated else { return nil }
        do {
            let inverse = try await repository.undo(commandID)
            if let saved = lastSaved {
                if saved.id == commandID {
                    lastSaved = nil
                    lastUndone = QuickAddSavedTask(id: inverse, task: saved.task)
                }
            } else {
                lastUndone = nil
            }
            undoFailure = nil
            return inverse
        } catch is CancellationError {
            return nil
        } catch {
            undoFailure = Self.failure(for: error)
            return nil
        }
    }

    /// Confirms a save again that was undone and redone. For the iPhone, whose accessory offers
    /// Undo for it; the Mac's undo stack already has the step.
    public func confirmRedo(of saved: QuickAddSavedTask) {
        guard !invalidated, lastSaved == nil else { return }
        lastSaved = saved
        lastUndone = nil
    }

    /// Hides the confirmation of the last save. The task stays.
    public func dismissConfirmation() {
        lastSaved = nil
        lastUndone = nil
        undoFailure = nil
    }

    /// Hides what the latest undo took back.
    public func dismissUndone() {
        lastUndone = nil
    }

    // MARK: - Private

    /// Changes the draft and stores it: an edited draft is kept, an unedited one
    /// removed.
    /// - Parameter byReading: The app reads the line, and the user did nothing. Whatever the user does makes the
    ///   draft another one than the store had, also typing a word again or choosing what was chosen.
    private func edit(byReading: Bool = false, _ change: (inout QuickAddDraft) -> Void) {
        let (project, section, workspace) = (draft.projectID, draft.section?.id, draft.workspace?.id)
        let mark = draft.projectMark
        change(&draft)
        if !byReading {
            untouched = nil
            if draft.found != nil { draft.found = nil }
        } else if draft.found == nil, let untouched, !draft.isStored(as: untouched.task(createdAt: .distantPast)) {
            draft.found = untouched
        }
        bindDraft(in: workspaceScope)
        // Another target was chosen: what was wrong with the last one no longer applies.
        if failure?.needsAnotherTarget == true,
            (project, section, workspace) != (draft.projectID, draft.section?.id, draft.workspace?.id)
                || mark != draft.projectMark
        {
            phase = .editing
        }
        keepDraft()
    }

    /// Stores the draft while it is edited, and removes it once it is not, unless the store
    /// holds another window's draft by then (audit E-8).
    private func keepDraft() {
        if draft.isEdited {
            draft.typedMark = typing.oldestMark
            draft.typedAmong = typing.oldestFingerprint
            draft.typedNames = typedNames
            draft.typedBeforeWait = draft.isWaitingBeside ? typing.rangesFromBeforeWait : nil
            store.save(draft)
            windows.stored(self)
        } else if windows.writer === self {
            store.save(nil)
            windows.stored(nil)
        }
    }

    /// A fresh draft in the same context, with new IDs; or the earlier draft that waited for
    /// this one to be finished (``QuickAddDraftProblem/earlierWaiting``). Without attached
    /// notes: they belonged to the task that was saved or discarded.
    /// - Parameter typed: Text the user typed meanwhile: the fresh draft starts with it, and
    ///   the earlier draft waits on, as it waits while any task is typed.
    private func reset(keeping typed: String = "") {
        cancelReading()
        attachedNotes = nil
        hints = []
        serverTokens = []
        handEditOfOption = [:]
        wordsAtHandEdit = [:]
        readLine = nil
        readingWaits = false
        beginning = nil
        (unsettled, untouched) = (nil, nil)
        settling?.cancel()
        settling = nil
        keptProject = nil
        (serverOnlyWords, answeredWords, unansweredWords) = ([:], [], [])
        (takenWords, passedWords, wordsBeforeHeld) = ([:], [], [:])
        // What was typed on belongs where the saved task was typed.
        let (workspace, section) = typed.isEmpty ? (nil, nil) : (draft.workspace, draft.initialSection)
        let mark = draft.initialProjectMark
        // What was typed on keeps its time. Without any, the next line has nothing of the saved one.
        typing.change(to: typed, at: restoreMark, among: typedAmong)
        draft = .new(for: draft.context, today: today)
        (draft.projectMark, draft.initialProjectMark) = (mark, mark)
        draft.workspace = workspace
        draft.initialSection = section
        phase = .editing
        // Only this window's draft is removed; another window's unsaved one takes its place
        // in the store, so it survives the app ending (audit E-8).
        if windows.writer === self {
            store.save(nil)
            windows.stored(nil)
        }
        if windows.writer == nil, let other = windows.edited(otherThan: self) {
            store.save(other.draft)
            windows.stored(other)
        }
        guard typed.isEmpty else {
            title = typed
            return
        }
        if let earlier = store.load(), !windows.isHeld(earlier, byOtherThan: self) { take(earlier) }
    }

    /// What was typed into `line` while `saved` was being written: what follows the saved
    /// line, the next task typed on after Return; or the whole line when the saved text was
    /// changed. Empty when nothing was typed.
    private static func typedWhileSaving(_ saved: QuickAddDraft, line: String) -> String {
        // A deadline picked meanwhile only took its words out of the saved line (``setDeadline(_:)``).
        let shortened = QuickAddLine.title(saved.title, removing: saved.tokens(for: .deadline))
        guard line != saved.title, line != shortened else { return "" }
        guard line.hasPrefix(saved.title) else { return line }
        return String(line.dropFirst(saved.title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func failure(for error: any Error) -> Failure {
        if let error = error as? AppError { return .error(error) }
        switch error as? WorkspaceScopeError {
        case .notShown?: return .otherWorkspace
        case .gone?: return .workspaceUnavailable
        case .unavailable?, nil: break
        }
        if StorageFailure.isCause(of: error) { return .storage }
        return .conflict
    }
}

/// The Quick Add of the app's windows that share one draft store (audit E-8). Each window
/// keeps a draft of its own: none opens with another window's draft, writes over it or
/// removes it.
///
/// The store holds one draft: the one typed last (``writer``). When that window's task is
/// saved or discarded, another window's unsaved draft is stored in its place, so it
/// survives the app ending. A stored draft that no window holds any more (its window was
/// closed) opens in the next Quick Add that has nothing typed.
@MainActor
final class QuickAddWindowDrafts {
    private struct Window {
        weak var model: QuickAddModel?
    }

    private static var stores: [ObjectIdentifier: QuickAddWindowDrafts] = [:]

    /// The windows on `store`.
    static func on(_ store: any QuickAddDraftStore) -> QuickAddWindowDrafts {
        // A store goes with its last model, which holds it.
        stores = stores.filter { $0.value.windows.contains { $0.model != nil } }
        let key = ObjectIdentifier(store)
        if let windows = stores[key] { return windows }
        let windows = QuickAddWindowDrafts()
        stores[key] = windows
        return windows
    }

    private var windows: [Window] = []
    /// The window whose draft the store holds; `nil` when it holds none of an open window.
    private(set) weak var writer: QuickAddModel?

    /// `model` is a window's Quick Add; `isStored`: it opened with the stored draft.
    func join(_ model: QuickAddModel, storing isStored: Bool) {
        windows = windows.filter { $0.model != nil } + [Window(model: model)]
        if isStored { writer = model }
    }

    /// Whether `draft` is a window's draft, other than `model`'s.
    func isHeld(_ draft: QuickAddDraft, byOtherThan model: QuickAddModel? = nil) -> Bool {
        windows.contains { $0.model.map { $0 !== model && $0.draft.commandID == draft.commandID } ?? false }
    }

    /// The store holds `model`'s draft now, or none of an open window's (`nil`).
    func stored(_ model: QuickAddModel?) {
        writer = model
    }

    /// Another window whose draft is edited.
    func edited(otherThan model: QuickAddModel) -> QuickAddModel? {
        windows.lazy.compactMap(\.model).first { $0 !== model && $0.draft.isEdited }
    }
}
