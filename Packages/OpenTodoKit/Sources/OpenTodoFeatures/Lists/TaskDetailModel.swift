import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The detail of one task. Edits save immediately and can be undone (docs/design.md,
/// "View and edit details"): title and notes when the user finishes editing them; due
/// date, When, deadline, priority, project, section, labels and completion as soon as
/// they change; a subtask when it is added.
///
/// Finding the task: the model follows ``Repository/task(_:)`` (issue #136), which finds
/// every task that is not deleted, open or completed, however it is planned: parked in
/// Someday without a project or deferred. A task that is
/// unknown, deleted or in a deleted project is ``Phase/missing``, also when it disappears
/// while the screen is open (deleted on another device).
///
/// **Subtasks** (`parent_id`, docs/server-contract.md "Trees") come from
/// ``Repository/subtasks(of:)`` (issue #125): every direct subtask, open or completed,
/// however it is planned. A completed one stays in the checklist, struck through, so it
/// can be reopened. Moving the task to another project moves its whole subtree along
/// (``moveToProject(_:)``); completing it completes its open subtasks too, unless the
/// account keeps them (``toggleCompletion()``). ``commitSubtask()`` adds a subtask from
/// the checklist's "Add subtask" field. The screen lists ``checklist``: under a completed task that
/// is everything below it, because no list shows its open subtasks (issue #136).
///
/// **Rows** below the subtasks (WP-37, issue #66) are ``rows(calendar:)``. For them the
/// model also follows the sections of the task's project, the labels, the saved
/// locations and the task's reminders while ``run()`` runs.
@Observable
@MainActor
public final class TaskDetailModel {
    public enum Phase: Hashable, Sendable {
        /// Still looking for the task.
        case loading
        /// The task is here. Its sections, the labels, the saved locations, the subtasks
        /// and the reminders are followed on their own and can arrive a moment later:
        /// ``rows(calendar:)`` and ``chips(calendar:)`` show them as soon as they do.
        case loaded
        /// The task is unknown, deleted, or in a deleted project.
        case missing
    }

    /// The task shown: the one it was opened with, or the copy that took its place after a
    /// move into or out of a shared project (issue #334, ``Repository/replacement(of:)``).
    public private(set) var taskID: TaskID
    /// The task as last seen, `nil` until found.
    public private(set) var task: TaskItem?
    public private(set) var origin: TaskOrigin = .absent
    public private(set) var phase: Phase = .loading

    /// The title being edited. Saved by ``commitTitle()``. Follows the stored title
    /// (for example after an undo) as long as it has no unsaved edits.
    public var titleDraft = ""
    /// The notes being edited. Saved by ``commitNotes()``, with the same rule, unless the
    /// stored note changed under the edit (``noteConflict``) or became read-only
    /// (``unsavedNoteDraft``).
    public var notesDraft = ""
    /// The title of the subtask being typed in the checklist's "Add subtask" field.
    /// Added by ``commitSubtask()``.
    public var subtaskDraft = ""
    /// The direct subtasks, open and completed, in list order `(position, id)`.
    public private(set) var subtasks: [TaskItem] = []
    /// What the screen lists under Subtasks (``Repository/subtaskChecklist(of:)``): ``subtasks``, or
    /// below a completed task the whole tree, also in other projects.
    public private(set) var checklist: [SubtaskChecklist.Row] = []
    /// The sections of the task's project (not deleted, in list order); empty without a
    /// project.
    public private(set) var sections: [ProjectSection] = []
    /// Every label that is not deleted.
    public private(set) var labels: [TaskLabel] = []
    /// The saved locations, for a task location linked to one.
    public private(set) var places: [Place] = []
    /// The task's reminders that are not deleted.
    public private(set) var reminders: [Reminder] = []
    /// What the server refused, while "Keep Server's Version" shows it
    /// (``showRefusedChange(calendar:)``, issue #299); `nil` otherwise.
    public private(set) var refusedChange: RefusedChangeSummary?
    /// The last "Keep Server's Version" did not work; the sheet says so and stays open.
    public private(set) var keepServerVersionFailed = false
    /// Text the user typed into the notes that could not be saved because the note became
    /// read-only while it was edited (issue #27): it turned into a document or was
    /// encrypted on another device, or the user may now only view its project. Offered
    /// for copying while the task is still in the user's reach; the stored note is left
    /// as it is. `nil` without such text.
    public private(set) var unsavedNoteDraft: String?

    /// The device had already saved this edit before the web app converted the
    /// previous text to a document. It can coexist with a newer, unsaved draft.
    public struct OfflineNote: Equatable, Sendable {
        public let id: String
        public let text: String
    }

    public private(set) var offlineNote: OfflineNote?
    public private(set) var discardOfflineNoteFailed = false
    @ObservationIgnored private var offlineNoteObserver: Task<Void, Never>?
    @ObservationIgnored private var offlineNoteTaskID: TaskID?

    /// The stored note that ``notesDraft`` is an edit of: the draft has unsaved text
    /// while the two differ.
    private var notesDraftBase = ""
    /// The draft came back from ``NoteDraftShelf``: it waits for the user's choice even
    /// when the stored note is the one it started from again.
    private var isNotesDraftHeld = false

    /// The title as it was when the detail found the task: a date it already named is
    /// not suggested (``whenSuggestion(calendar:)``).
    private var openedTitle: String?
    /// The words of the suggestion the user applied or dismissed.
    private var settledSuggestionWords: [String]?
    /// The title that a restored ``titleDraft`` was an edit of, when the task has another
    /// one by now: the draft is in the field, and only the user leaving the field saves it.
    /// Also the title the user was typing over when it changed elsewhere (audit C-4).
    private var heldTitleBase: String?
    /// The title ``commitTitle()`` is writing: when it arrives, that is no change elsewhere.
    private var titleBeingSaved: String?

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    /// The account's team: the Assignee row and whether the task can be edited (issue
    /// #159); `nil` outside teams.
    public let team: TeamModel?
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var editQueue: Task<Void, Never>?
    /// Where a draft this detail must not save on its own outlives it; `nil` keeps it in
    /// this model only.
    @ObservationIgnored private let heldNoteDrafts: NoteDraftShelf?
    /// This model put the task's entry on ``heldNoteDrafts`` or took it over, so it is
    /// the one that removes it.
    @ObservationIgnored private var hasShelvedNoteDraft = false
    /// The notes this model is writing, until a snapshot shows them or the write ends:
    /// that snapshot is this model's own change, not another device's.
    @ObservationIgnored private var notesBeingSaved: String?
    /// Follows the sections of ``sectionsProjectID`` while ``run()`` runs.
    @ObservationIgnored private var sectionsObserver: Task<Void, Never>?
    @ObservationIgnored private var sectionsProjectID: ProjectID?
    /// The projects of the tasks above the task, as of its last snapshot
    /// (``offersSubtaskEntry(under:)``).
    private var inheritedProjectIDs: Set<ProjectID> = []
    private var explicitChainFor: TaskID?
    /// How many ``run()`` calls are in flight: the detail's and those of the screens
    /// pushed over it (issue #396).
    @ObservationIgnored private var runCount = 0
    private var isRunning: Bool { runCount > 0 }
    /// Where unsaved text survives the app ending; `nil` keeps it in this model only.
    @ObservationIgnored private let editDrafts: TaskEditDraftStore?
    let editorID = UUID()
    @ObservationIgnored private var hasAdoptedDrafts = false
    /// The task shown, once it is known which one has the ID (issue #81). When its keys change, the ID
    /// stands for another task than the one shown before.
    @ObservationIgnored private var opened: OpenedTask?
    var withheldKeys: Set<String>? { opened?.withheldKeys }
    /// What a change made now is about. Until that is known, only the account's own task.
    var shownTask: OpenedTask { opened ?? OpenedTask(taskID) }
    /// ``shownTask`` when the edit that is being written was asked for (``serially(_:)``).
    @ObservationIgnored private var editedTask: OpenedTask?
    /// How often ``startOver()`` ran: an edit asked for before it is not about the task shown now.
    @ObservationIgnored private var startOvers = 0
    /// The last ``settleDrafts(of:isGone:)``: the next one reads after it.
    @ObservationIgnored private var settling: Task<Bool?, Never>?
    /// ``typedText`` when a snapshot arrived, until it is known whose task the snapshot has. The
    /// fields already follow that task's values then.
    @ObservationIgnored private var typedBeforeSnapshot: TypedText?
    /// Out of ``subtaskDraft`` and not stored yet: still unsaved when the app ends now.
    @ObservationIgnored private var subtaskBeingAdded: TaskEditDraft.StartedSubtask?
    /// A refusal can arrive after the next title has already been typed. Keep the two
    /// drafts separate so that neither one replaces the other.
    @ObservationIgnored private var deferredSubtasks: [String] = []
    /// The ``UndoCoordinator/withdrawnFailure`` of before the task was shown last. Its text went
    /// with the task it was about, or into that task's drafts.
    @ObservationIgnored private var settledFailureID: WriteFailure.ID?
    /// Edits that were asked for and have not finished.
    @ObservationIgnored private var editsInProgress = 0

    /// - Parameters:
    ///   - taskID: The task to show.
    ///   - initialTask: The task as the list showed it, so the screen has content
    ///     before the first snapshot arrives.
    ///   - noteDrafts: Where an unsettled note draft outlives the detail (issue #27).
    ///   - editDrafts: Where unsaved text outlives the app.
    ///   - now: The clock for completion times, When choices and today's date.
    public init(
        taskID: TaskID,
        initialTask: TaskItem? = nil,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        team: TeamModel? = nil,
        noteDrafts: NoteDraftShelf? = nil,
        editDrafts: TaskEditDraftStore? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.taskID = taskID
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.team = team
        self.heldNoteDrafts = noteDrafts
        self.editDrafts = editDrafts
        self.now = now
        if let initialTask, initialTask.id == taskID {
            update(initialTask)
        }
    }

    /// The projects a task can be moved to, in display order: not the ones the user may
    /// only view (issue #334, ``TeamModel/taskTargets(_:)``).
    public var projectOptions: [ProjectRow] { team?.taskTargets(projects.rows) ?? projects.rows }

    /// The labels the Labels row offers: every label that is not deleted, in list order.
    public var labelOptions: [TaskLabel] { labels.filter { !$0.isDeleted }.sortedForList() }

    /// The checklist offers "Add subtask": the task is found and open. (A subtask added
    /// under a completed task would be kept out of every list at once.)
    public var canAddSubtask: Bool { phase == .loaded && task?.isCompleted == false }

    /// A shared parent needs an explicit project on every ancestor for the approval.
    /// The repository validates the full chain again before displaying the prompt.
    public func offersSubtaskEntry(under privacy: IntegrationPrivacy) -> Bool {
        guard canAddSubtask, !isReadOnly else { return false }
        if privacy.encryption == .off { return true }
        if isInSharedProject {
            return task?.parentID == nil || explicitChainFor == task?.id
        }
        return !inheritedProjectIDs.contains { team?.isShared($0) == true }
    }

    /// The name of the task's project, `nil` without one.
    public var projectName: String? { projects.name(for: task?.projectID) }

    // MARK: Teams (issue #159)

    /// `true` when the user may only view the task's project (a viewer): the detail shows
    /// the task without edit controls; the user's own reminders stay possible (owner
    /// decision Q6).
    public var isReadOnly: Bool {
        guard let task, let team else { return false }
        return team.isReadOnly(task)
    }

    /// Whether the user may complete or reopen `subtask`, a row of ``checklist``: its own project
    /// decides, which can be another one than the task's.
    public func canChange(_ subtask: TaskItem) -> Bool { team?.isReadOnly(subtask) != true }

    /// `true` when the task's project is archived (issue #418): read-only, with a note
    /// that says so.
    public var isInArchivedProject: Bool {
        guard let id = task?.projectID else { return false }
        return projects.project(id)?.isArchived ?? false
    }

    /// `true` when the task's project is shared: the project row shows the people symbol.
    public var isInSharedProject: Bool {
        team?.isShared(task?.projectID) ?? false
    }

    /// The Assignee row: shown while the account shares a project or the task has an
    /// assignee; `nil` otherwise and until the task is found.
    public var assignment: TaskAssignment? {
        guard let task, let team else { return nil }
        guard team.team.sharesProjects || task.assigneeID != nil else { return nil }
        return team.team.assignment(of: task)
    }

    /// The assignee as a member of the task's project (issue #397): their name for the
    /// initial and their role there, so the Assignee chip can say who they are without a
    /// picture. `nil` for an unassigned task; a name or role the memberships do not give
    /// is empty or `nil` (a personal project, someone who left).
    public var assigneeMember: ProjectMember? {
        guard let task, let id = task.assigneeID else { return nil }
        let team = team?.team
        return ProjectMember(
            id: id, name: team?.member(id, in: task.projectID)?.name ?? "",
            role: team?.role(of: id, in: task.projectID), avatarVersion: team?.avatarVersion(of: id))
    }

    /// Why the task cannot move to `projectID`, `nil` when it can: out of or into a project
    /// the user may only view. Into or out of a shared project it moves as a copy (issue
    /// #334).
    public func moveRefusal(to projectID: ProjectID?) -> UnsupportedWrite? {
        guard let task, task.projectID != projectID else { return nil }
        return team?.moveRefusal(of: task, to: projectID)
    }

    /// Assigns the task to `user`, or unassigns it (`nil`), undoable. The server checks the
    /// assignee: someone who is not a member of the project is refused (`not_a_member`),
    /// and the row shows the server's assignee again with the refusal.
    public func assign(to user: UserID?) async {
        await serially { [self] in
            guard let task, let command = Command.assign(task, to: user) else { return }
            await perform(command, action: .assigneeChanged)
        }
    }

    /// The property rows (When, Deadline, Priority, Project, Section, Labels, Reminder)
    /// of the task as last seen; `nil` until it is found.
    /// - Parameter calendar: The user's calendar and time zone; today is the account's day
    ///   of the model's clock in it (``today(in:)``).
    public func rows(calendar: Calendar) -> TaskDetailRows? {
        guard let task else { return nil }
        return TaskDetailRows(
            task: task, projectName: projectName, sections: sections, labels: labels, places: places,
            reminders: reminders, today: today(in: calendar), calendar: calendar)
    }

    /// A When planner on the model's clock with the account's day start
    /// (``Repository/dayStartMinutes``): the days of the detail's date editors (the When
    /// and Deadline sheets, the Mac inspector's due date) are the When picker's.
    /// - Parameters:
    ///   - calendar: The user's calendar and time zone.
    ///   - weekStart: The week start for Next Week.
    ///   - weekend: The day Weekend sets.
    public func whenPlanner(
        calendar: Calendar, weekStart: WhenWeekStart = .system, weekend: WhenWeekendDay = .default
    ) -> WhenPlanner {
        WhenPlanner(
            now: now(), calendar: calendar, weekStart: weekStart, weekend: weekend,
            dayStartMinutes: repository.dayStartMinutes)
    }

    /// Today in `calendar`: the account's day of the model's clock, which begins at the day
    /// start, as in the Today list.
    public func today(in calendar: Calendar) -> CalendarDay {
        whenPlanner(calendar: calendar).today
    }

    /// Follows the task until the calling task is cancelled.
    ///
    /// Calls may overlap: a screen pushed over the task detail runs the model too, because
    /// the detail's own run ends while it is covered, and the pushed screen would otherwise
    /// keep showing the state it opened with after a sync (issue #396). The model follows
    /// the task while at least one call runs.
    public func run() async {
        runCount += 1
        if runCount == 1 {
            observeSections(of: task?.projectID)
            if phase == .loaded { observeOfflineNote(for: task) }
        }
        editDrafts?.register(self)
        await withDiscardingTaskGroup { group in
            group.addTask { await self.followTask() }
            group.addTask { await self.observeLabels() }
            group.addTask { await self.observePlaces() }
        }
        runCount -= 1
        guard runCount == 0 else { return }
        observeOfflineNote(for: nil)
        sectionsObserver?.cancel()
        sectionsObserver = nil
        sectionsProjectID = nil
        // The screen is gone: what it could not save waits for the task's next detail.
        editDrafts?.record(self)
    }

    // MARK: - Edits

    /// Saves the title draft. A blank title is never saved; the draft goes back to
    /// the stored title. So does one that is again the title it was typed over, when that
    /// changed elsewhere meanwhile: nothing typed is left to save over the newer title.
    /// Line breaks become spaces.
    public func commitTitle() async {
        await serially { [self] in
            guard let task else { return }
            // An encrypted title is never in the draft and can't be replaced (issue #401).
            guard task.canEditTitle else {
                heldTitleBase = nil
                titleDraft = task.editableTitle
                return
            }
            let title = Self.normalizedTitle(titleDraft)
            guard !title.isEmpty, !isTitleTakenBack, title != task.title else {
                heldTitleBase = nil
                titleDraft = task.title
                return
            }
            titleDraft = title
            var edited = task
            edited.title = title
            guard let command = Command.update(task, to: edited) else { return }
            titleBeingSaved = title
            defer { titleBeingSaved = nil }
            await perform(command, action: .retitled)
        }
    }

    /// Saves the notes draft. Blank notes are stored as no notes.
    ///
    /// Nothing is saved over a version the user has not seen (issue #27): while another
    /// device's revision stands against the draft (``noteConflict``) both are kept until
    /// ``resolveNoteConflict(_:keeping:)``, and a draft of a note that became read-only
    /// is set aside for copying (``unsavedNoteDraft``). A draft that is again the note it
    /// started from has nothing typed left: the field shows the stored note, also another
    /// device's revision, and nothing is saved. A task that is gone or out of the user's
    /// reach takes no write.
    public func commitNotes() async {
        await serially { [self] in
            guard let task, phase == .loaded else { return }
            defer { shelveNoteDraft() }
            // An encrypted note is never in the draft, so the empty draft must not clear
            // it; a note that is a document is read-only here (issue #401), as is every
            // note of a project the user may only view.
            guard task.canEditNotes, !isReadOnly else {
                setAsideUnsavedNotes(showing: task.editableNotes)
                return
            }
            guard noteConflict == nil else { return }
            guard notesDraft != notesDraftBase else { return followNotes(of: task, isFirst: false) }
            await saveNotesDraft(over: task)
        }
    }

    // MARK: Note drafts and other devices (issue #27)

    /// The stored note changed while the user was editing it: another device saved a
    /// revision of the same text (or the user undid an earlier save while typing on).
    /// Both versions, until the user chooses (``resolveNoteConflict(_:keeping:)``); until
    /// then ``commitNotes()`` saves nothing, the draft stays in the field and can still
    /// be edited. `nil` without unsaved text, when the stored note is the draft's own
    /// start or equal to the draft, and for a note that can't be edited here
    /// (``unsavedNoteDraft`` then).
    public var noteConflict: NoteDraftConflict? {
        guard phase == .loaded, let task, task.canEditNotes, !isReadOnly, notesDraft != notesDraftBase
        else { return nil }
        let stored = task.editableNotes
        guard stored != (Self.savedNotes(notesDraft) ?? ""), stored != notesDraftBase || isNotesDraftHeld
        else { return nil }
        return NoteDraftConflict(draft: notesDraft, storedNotes: stored)
    }

    /// Settles `conflict` as the user chose. Keeping the draft saves it in place of the
    /// stored version, as one undoable change (Undo brings the other version back);
    /// keeping the stored version drops the draft.
    ///
    /// Does nothing when `conflict` is no longer ``noteConflict``: the note changed
    /// again, or the draft did, and the user chooses between the versions that are there
    /// now.
    public func resolveNoteConflict(_ conflict: NoteDraftConflict, keeping version: NoteDraftVersion) async {
        await serially { [self] in
            guard let task, conflict == noteConflict else { return }
            defer { shelveNoteDraft() }
            switch version {
            case .stored:
                isNotesDraftHeld = false
                notesDraftBase = conflict.storedNotes
                notesDraft = conflict.storedNotes
            case .draft:
                // followNotes advances the base when the write succeeds. Until then,
                // keep the conflict so a failed save survives closing the detail.
                await saveNotesDraft(over: task)
            }
        }
    }

    /// Drops ``unsavedNoteDraft``: the user copied it or does not need it.
    public func discardUnsavedNoteDraft() {
        unsavedNoteDraft = nil
        shelveNoteDraft()
        editDrafts?.record(self)
    }

    /// Sets the due day as `calendar` counts days, keeping an existing time and time zone;
    /// `nil` removes the due date.
    public func setDueDay(_ day: CalendarDay?, calendar: Calendar) async {
        await serially { [self] in
            guard let task else { return }
            var edited = task
            edited.due = DueEditing.due(task.due, on: day, calendar: calendar)
            guard let command = Command.update(task, to: edited) else { return }
            await perform(command, action: .dueChanged)
        }
    }

    /// Applies a choice of the When sheet (WP-37b) as one undoable command
    /// (``WhenPlanner/command(for:choice:time:id:)``), with today from the model's clock
    /// and the account's day start (``Repository/dayStartMinutes``).
    /// - Parameters:
    ///   - calendar: The user's calendar and time zone.
    ///   - weekend: The day Weekend sets (``WhenPreferences/weekendDay``).
    ///   - weekStart: The week start for Next Week; `nil` reads the account's
    ///     (``Repository/currentWeekStart()``).
    public func applyWhen(
        _ choice: WhenChoice, time: WhenTime = .keep, calendar: Calendar, weekend: WhenWeekendDay = .default,
        weekStart: WhenWeekStart? = nil
    ) async {
        await serially { [self] in
            guard let task else { return }
            var resolvedWeekStart = weekStart ?? .system
            if weekStart == nil, choice == .nextWeek {
                resolvedWeekStart = await repository.currentWeekStart()
            }
            let planner = whenPlanner(calendar: calendar, weekStart: resolvedWeekStart, weekend: weekend)
            guard let command = planner.command(for: task, choice: choice, time: time) else { return }
            await perform(command, action: .scheduled(choice))
        }
    }

    // MARK: When suggestion (issue #350)

    /// The date or time the title being edited names, offered as a suggestion: "Set When:
    /// Fri 14:00?". The title is never changed; ``applyWhenSuggestion(calendar:)`` sets
    /// When on a tap.
    ///
    /// Offered only for words that came with this visit's editing (a title that already
    /// said "Friday" when the detail opened suggests nothing), while the suggestion would
    /// change the plan, on an open task the user may edit, and until it is applied or
    /// dismissed. The words are read on the device (``TitleWhenSuggestion``).
    /// - Parameter calendar: The user's calendar and time zone.
    public func whenSuggestion(calendar: Calendar) -> TitleWhenSuggestion? {
        guard let task, phase == .loaded, !isReadOnly, let openedTitle else { return nil }
        let planner = whenPlanner(calendar: calendar)
        guard let suggestion = TitleWhenSuggestion(title: titleDraft, task: task, planner: planner),
            suggestion.words != settledSuggestionWords
        else { return nil }
        let opened = LocalDuePhrase(
            in: openedTitle, now: planner.now, calendar: planner.calendar, dayStart: planner.dayStart)
        return suggestion.words == opened?.words ? nil : suggestion
    }

    /// Sets When to the title's suggestion, as one undoable command like a choice of the
    /// When sheet. The title stays as typed and is saved as it is.
    public func applyWhenSuggestion(calendar: Calendar) async {
        guard let suggestion = whenSuggestion(calendar: calendar) else { return }
        settledSuggestionWords = suggestion.words
        let started = startOvers
        await commitTitle()
        guard started == startOvers else { return }
        await serially { [self] in
            guard let task else { return }
            let planner = whenPlanner(calendar: calendar)
            guard let command = planner.command(for: task, choice: suggestion.choice, time: suggestion.time)
            else { return }
            await perform(command, action: .scheduled(suggestion.choice))
        }
    }

    /// Hides the title's suggestion until the title names another date or time.
    public func dismissWhenSuggestion(calendar: Calendar) {
        guard let suggestion = whenSuggestion(calendar: calendar) else { return }
        settledSuggestionWords = suggestion.words
    }

    /// Sets the priority: 1 (highest) to 3, or 4 for no priority
    /// (``TaskItem/defaultPriority``). Other values are ignored.
    public func setPriority(_ priority: Int) async {
        guard (1...TaskItem.defaultPriority).contains(priority) else { return }
        await serially { [self] in
            guard let task else { return }
            var edited = task
            edited.priority = priority
            guard let command = Command.update(task, to: edited) else { return }
            await perform(command, action: .priorityChanged(priority: priority))
        }
    }

    /// Sets the deadline (WP-27b `deadline`), or removes it (`nil`). The due date and the
    /// rest of the plan stay as they are ("Editing `due` never changes it", and the other
    /// way round).
    public func setDeadline(_ day: CalendarDay?) async {
        await serially { [self] in
            guard let task, let command = Command.setDeadline(task, to: day) else { return }
            await perform(command, action: .deadlineChanged)
        }
    }

    /// What the Repeat row offers (issue #312): the presets from the task's due date (today
    /// without one, as the web app builds them), which one is the task's rule, and the
    /// rule in words. `nil` without a task.
    public func repeatChoices(calendar: Calendar) -> RepeatChoices? {
        guard let task else { return nil }
        let base = task.due?.local(in: calendar).date ?? today(in: calendar)
        return RepeatChoices(stored: task.serverFacts.recurrence, base: base)
    }

    /// The chips below the notes (issue #318): the values that are set, the assignee
    /// (issue #159), and what the + chip offers. `nil` without a task.
    public func chips(calendar: Calendar) -> TaskDetailChips? {
        guard let task, let rows = rows(calendar: calendar) else { return nil }
        return TaskDetailChips(
            task: task, rows: rows, repeatChoices: repeatChoices(calendar: calendar), labelOptions: labelOptions,
            assignment: assignment, isReadOnly: isReadOnly)
    }

    /// "Project › Section" above the title (issue #318). `nil` without a task.
    public func breadcrumb(calendar: Calendar) -> TaskDetailBreadcrumb? {
        guard let task, let rows = rows(calendar: calendar) else { return nil }
        return TaskDetailBreadcrumb(rows: rows, hasProject: task.projectID != nil)
    }

    /// The × of a chip (issue #318): clears what the chip shows, as one undoable change.
    /// The plan: a due date goes (No Date, which also ends a repetition), a Someday or a
    /// start day is lifted. Does nothing for a chip that can't be cleared
    /// (``TaskDetailChips/canClear(_:)``).
    public func clear(_ chip: TaskDetailChips.Chip, calendar: Calendar) async {
        switch chip {
        case .when:
            guard let task else { return }
            if task.due != nil {
                await applyWhen(.noDate, calendar: calendar)
            } else {
                await serially { [self] in
                    guard let task = self.task, task.start != nil, let command = Command.setStart(task, to: nil)
                    else { return }
                    await perform(command, action: .scheduled(.noDate))
                }
            }
        case .deadline: await setDeadline(nil)
        case .repeat: await setRepeat(nil, calendar: calendar)
        case .priority: await setPriority(TaskItem.defaultPriority)
        case let .label(label): await setLabel(label.id, isOn: false)
        case .location:
            guard task?.canEditLocation == true else { return }
            await setLocation(nil)
        case let .locationReminder(reminder): await removeReminder(reminder.id)
        case .assignee: await assign(to: nil)
        case .otherReminders: break
        }
    }

    /// Sets, changes or stops (`nil`) the task's repeat rule (issue #312,
    /// ``Command/setRepeat(_:to:today:id:)``): a task without a due date gets the rule's
    /// first date from today on. Does nothing for a task that cannot repeat here
    /// (``TaskItem/canEditRepeat``).
    public func setRepeat(_ rule: RepeatRule?, calendar: Calendar) async {
        await serially { [self] in
            guard let task, task.canEditRepeat || rule == nil,
                let command = Command.setRepeat(task, to: rule, today: today(in: calendar))
            else { return }
            await perform(command, action: rule == nil ? .repeatStopped : .repeatChanged)
        }
    }

    /// Adds the label `labelID` to the task (`isOn`) or takes it off. The task's labels
    /// are one value on the server, replaced as a whole, so this writes the whole list:
    /// IDs this client hides (unknown or deleted labels) are kept as they are.
    public func setLabel(_ labelID: LabelID, isOn: Bool) async {
        await serially { [self] in
            guard let task else { return }
            var edited = task
            if isOn {
                guard !task.labelIDs.contains(labelID) else { return }
                edited.labelIDs.append(labelID)
            } else {
                edited.labelIDs.removeAll { $0 == labelID }
            }
            guard let command = Command.update(task, to: edited) else { return }
            await perform(command, action: .labelsChanged)
        }
    }

    // MARK: - Where and location reminders (issue #93)

    /// The saved locations a task can be linked to: not deleted and readable, in list
    /// order.
    public var savedPlaceOptions: [Place] {
        places.filter { !$0.isDeleted && $0.isReadable }.sortedForList()
    }

    /// A model for the Where editor (``LocationEditorModel``) on this model's repository.
    /// - Parameter language: The interface language for search results, such as `en`.
    public func locationEditor(language: String) -> LocationEditorModel {
        LocationEditorModel(repository: repository, language: language)
    }

    /// Sets the task's location (one whole value, ``Command/setLocation(_:to:id:)``), or
    /// removes it (`nil`). One undo step: "Location changed" or "Location removed". A value
    /// this client may not write (an encrypted account, an invalid location) is refused and
    /// reported as a write failure; the editor offers only what can be written.
    public func setLocation(_ location: TaskLocation?) async {
        await serially { [self] in
            guard let task, let command = Command.setLocation(task, to: location) else { return }
            await perform(command, action: location == nil ? .locationRemoved : .locationChanged)
        }
    }

    /// Links the task to a saved location: a copy of its values with its ID
    /// (``Command/setLocation(_:toPlace:id:)``), so the task follows the place.
    public func linkPlace(_ place: Place) async {
        await serially { [self] in
            guard let task else { return }
            do {
                guard let command = try Command.setLocation(task, toPlace: place) else { return }
                await perform(command, action: .locationChanged)
            } catch {
                // A deleted or unreadable place: the editor does not offer one.
            }
        }
    }

    /// Adds a location reminder from the form (``LocationReminderDraft``) to the task.
    public func addLocationReminder(_ draft: LocationReminderDraft) async {
        await serially { [self] in
            guard let task, phase == .loaded else { return }
            let command = draft.addCommand(to: task, at: now())
            await performReminder(command, action: .reminderAdded)
        }
    }

    /// Changes a location reminder's direction and radius to the form's; a change also arms
    /// a dismissed reminder again (``LocationReminderDraft/changeCommand(for:id:)``).
    public func changeLocationReminder(_ id: ReminderID, to draft: LocationReminderDraft) async {
        await serially { [self] in
            guard let reminder = liveReminder(id), let command = draft.changeCommand(for: reminder) else { return }
            await performReminder(command, action: .reminderChanged)
        }
    }

    /// Arms a dismissed location reminder again (`dismissed_at: null`).
    public func armAgain(_ id: ReminderID) async {
        await serially { [self] in
            guard let reminder = liveReminder(id), let command = Command.rearmReminder(reminder) else { return }
            await performReminder(command, action: .reminderArmedAgain)
        }
    }

    /// Removes a location reminder (its tombstone). Undo restores it.
    public func removeReminder(_ id: ReminderID) async {
        await serially { [self] in
            guard let reminder = liveReminder(id) else { return }
            await performReminder(.removeReminder(reminder), action: .reminderRemoved)
        }
    }

    /// Adds ``subtaskDraft`` as a new subtask at the end of the checklist, in the task's
    /// project and section, and empties the field for the next one. One undo step; undo
    /// deletes the subtask again. A blank draft adds nothing. Retry holds the same subtask
    /// after a storage error. A refusal without Retry returns the title to the draft.
    /// - Returns: `true` when the subtask was stored.
    @discardableResult
    public func commitSubtask() async -> Bool {
        var stored = false
        await serially { [self] in
            // The account switch parked this draft. A departing field can lose focus
            // after its store has closed, when it can no longer clear the saved copy.
            guard editDrafts?.isClosed != true else { return }
            let original = subtaskDraft
            let title = Self.normalizedTitle(original)
            guard !title.isEmpty else {
                subtaskDraft = ""
                return
            }
            guard canAddSubtask, let task else { return }
            var subtask = TaskItem(
                id: .generate(), title: title, projectID: task.projectID, sectionID: task.sectionID,
                parentID: task.id, createdAt: now())
            // After the last subtask, also when the clock has not moved on since it was
            // added (the creation time is the default position).
            if let last = subtasks.map(\.position).max(), last >= subtask.position {
                subtask.position = last + 1
            }
            subtaskDraft = ""
            let started = startOvers
            subtaskBeingAdded = TaskEditDraft.StartedSubtask(id: subtask.id, title: title)
            let outcome = await undo.performOne(
                .create(id: .generate(), task: subtask), action: .subtaskAdded(title: title), on: changedTask)
            stored = outcome == .stored
            subtaskBeingAdded = nil
            // The ID stands for another task by now, whose field gets none of this. The title is on
            // the device (``settleDrafts(of:isGone:)``).
            guard started == startOvers else { return }
            if outcome == .keptAway || (!stored && isRefused(subtask.id)) {
                if subtaskDraft.isEmpty {
                    subtaskDraft = original
                } else {
                    deferredSubtasks.append(title)
                }
            } else if stored, subtaskDraft.isEmpty, !deferredSubtasks.isEmpty {
                subtaskDraft = deferredSubtasks.removeFirst()
            }
        }
        return stored
    }

    /// The subtask was not stored, and Retry won't add it.
    private func isRefused(_ subtask: TaskID) -> Bool {
        guard let failure = undo.failure, !failure.canRetry || !isWrittenByRetry,
            case let .perform(.create(_, refused), _) = failure.operation
        else { return false }
        return refused.id == subtask
    }

    /// Moves the task to the top level of a project, or out of every project (`nil`).
    /// When the project changes, its subtasks at any depth move along, in the same undo
    /// step (``TaskLists/move(_:to:)``).
    ///
    /// For what a menu or a sheet showed: when another owner has that project by now, nothing is moved
    /// (issue #81). The window and this detail hear of it in no fixed order, and the write compares only
    /// with what the detail knew when the user acted (``OpenedTask/mark``).
    public func move(to target: ShownProject?) async {
        await serially { [self] in
            await undo.moving(to: target, heard: changedTask.mark) { await moveNow(toProject: target?.id) }
        }
    }

    /// ``move(to:)`` into the project that has the ID now. Not for the app, as
    /// ``TaskLists/move(_:toProject:)``.
    package func moveToProject(_ projectID: ProjectID?) async {
        await serially { [self] in await moveNow(toProject: projectID) }
    }

    private func moveNow(toProject projectID: ProjectID?) async {
        guard let before = task, let command = Command.move(before, toProject: projectID) else { return }
        let started = startOvers
        let stored = await SubtreeMove.perform(
            before, toProject: projectID, undo: undo,
            action: .moved(projectName: projects.name(for: projectID)), on: changedTask)
        if stored, started == startOvers { showIfUnreported(command, before: before) }
    }

    /// Moves the task to a section of its project, or out of every section (`nil`),
    /// keeping its project and parent. The undo toast names "Project › Section".
    public func moveToSection(_ sectionID: SectionID?) async {
        await serially { [self] in
            guard let task, task.projectID != nil else { return }
            var placement = task.placement
            placement.sectionID = sectionID
            guard let command = Command.move(task, to: placement) else { return }
            let section = sections.first { $0.id == sectionID }
            let name = [projectName, section?.name].compactMap { $0 }
                .joined(separator: UndoAction.headingSeparator)
            await perform(command, action: .moved(projectName: name.isEmpty ? nil : name))
        }
    }

    /// Completes or reopens the task. The checkmark stays on screen and plays the haptic.
    /// Completing also completes its open subtasks at any depth, in the same undo step,
    /// unless the account keeps them (``UndoCoordinator/complete(_:at:playsFeedback:)``);
    /// reopening reopens only the task.
    ///
    /// A tap on a repeating task acts on the occurrence the screen showed when it was made.
    /// A second tap waits for the first (``serially``), and by then the task stands on its
    /// next occurrence, which the user never saw here: that tap is dropped (C-3).
    public func toggleCompletion() async {
        let shown = task
        await serially { [self] in
            guard let task, let shown, task.standsOnOccurrence(of: shown) else { return }
            if task.isCompleted {
                guard let command = Command.uncomplete(task) else { return }
                await perform(command, action: .reopened(title: task.title))
            } else {
                let date = now()
                let started = startOvers
                guard await undo.complete(task, at: date, on: changedTask), started == startOvers else { return }
                showIfUnreported(.complete(task, at: date), before: task)
            }
        }
    }

    /// Skips the current occurrence of a repeating task (issue #221): the server moves the
    /// task on to its next date without completing it, and the toast offers Undo. Does
    /// nothing for a task without one (``TaskItem/canActOnOccurrence``), and, like the
    /// checkmark, nothing for an occurrence other than the one shown on the tap (C-3).
    public func skipOccurrence() async {
        let shown = task
        await serially { [self] in
            guard let task, let shown, task.canActOnOccurrence, task.standsOnOccurrence(of: shown) else { return }
            await undo.skip(task, on: changedTask)
        }
    }

    /// Completes or reopens a subtask of the checklist. A completed subtask stays in the
    /// checklist, struck through, so it can be reopened. Completing it also completes its
    /// own open subtasks, like any completion. A repeating subtask is completed only on the
    /// occurrence `subtask`, its row on the tap, showed (C-3).
    ///
    /// Only the tasks that completing `subtask` in a list would complete go with it: those below it
    /// in its project. Others in ``checklist`` stay as they are.
    public func toggleSubtask(_ subtask: TaskItem) async {
        await serially { [self] in
            let listed = checklist.first { $0.id == subtask.id }?.task
            guard subtask.parentID == taskID || listed != nil else { return }
            let current = subtasks.first { $0.id == subtask.id } ?? listed ?? subtask
            guard canChange(current), current.standsOnOccurrence(of: subtask) else { return }
            if current.isCompleted {
                guard let reopen = Command.uncomplete(current) else { return }
                await undo.perform(reopen, action: .reopened(title: current.title), on: changedTask)
            } else {
                await undo.complete(current, at: now(), on: changedTask)
            }
        }
    }

    /// Deletes the task with its whole subtree, in one undo step with the "Deleted" toast
    /// (``TaskLists/delete(_:)``, issue #148). Waits for edits in progress first. The
    /// screen then shows the task as missing; the iPhone closes it.
    /// - Returns: `true` when every deletion was stored.
    @discardableResult
    public func delete() async -> Bool {
        let (started, asked) = (startOvers, shownTask)
        await editQueue?.value
        guard started == startOvers, let task else { return false }
        return await SubtreeDelete.perform(
            task, at: now(), undo: undo, on: asked.id == taskID ? asked : shownTask)
    }

    /// Retries changes that failed to sync.
    public func retrySync() async {
        await status.retryFailedChanges()
    }

    // MARK: - Refused changes (issue #299)

    /// The task says "Change refused": the notice offers "Keep Server's Version".
    public var canKeepServerVersion: Bool {
        if case .rejected = task?.syncState { return true }
        return false
    }

    /// Reads what the server refused of the task and its reminders, with the user's values
    /// (``Repository/rejectedChange(of:)``), into ``refusedChange``, which the screen then
    /// shows. When nothing can be read, the summary has no items and the screen says so;
    /// keeping the server's version still works.
    /// - Parameter calendar: The user's calendar and time zone, for the user's When.
    public func showRefusedChange(calendar: Calendar) async {
        guard let task else { return }
        keepServerVersionFailed = false
        let reason: String
        if case let .rejected(latest) = task.syncState { reason = latest } else { reason = "" }
        let started = startOvers
        let change = try? await repository.rejectedChange(of: taskID)
        guard started == startOvers else { return }
        guard let change else {
            refusedChange = RefusedChangeSummary(taskID: taskID, reason: reason, items: [])
            return
        }
        refusedChange = RefusedChangeSummary(
            change, projects: projects.projects, sections: sections, labels: labels, places: places,
            today: today(in: calendar), calendar: calendar)
    }

    /// Closes what ``showRefusedChange(calendar:)`` showed, keeping the user's values.
    public func hideRefusedChange() {
        refusedChange = nil
        keepServerVersionFailed = false
    }

    /// "Keep Server's Version": removes the refused changes of the task and its reminders
    /// from this device (``Repository/discardRejectedChanges(of:)``). The task keeps the
    /// server's values and no longer says "Change refused". Not undoable: the server would
    /// refuse the same change again.
    /// - Returns: `true` when they were removed; on `false`, ``refusedChange`` stays shown.
    @discardableResult
    public func keepServerVersion() async -> Bool {
        guard (try? await repository.discardRejectedChanges(on: shownTask)) == true else {
            keepServerVersionFailed = true
            return false
        }
        keepServerVersionFailed = false
        refusedChange = nil
        return true
    }

    // MARK: - Private

    static func normalizedTitle(_ text: String) -> String {
        let singleLine = text.components(separatedBy: .newlines).joined(separator: " ")
        return TaskDraft(title: singleLine).trimmedTitle
    }

    /// The notes a draft is saved as: as typed, or no notes (`nil`) for a blank draft.
    static func savedNotes(_ draft: String) -> String? {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
    }

    /// Writes the notes draft over the notes of `task`, the task as last seen.
    private func saveNotesDraft(over task: TaskItem) async {
        let notes = Self.savedNotes(notesDraft)
        if notes == nil { notesDraft = "" }
        var edited = task
        edited.notes = notes
        guard let command = Command.update(task, to: edited) else {
            // Nothing to write: the draft is the stored note.
            notesDraftBase = task.editableNotes
            return
        }
        notesBeingSaved = notes ?? ""
        await perform(command, action: .notesChanged)
        // A write that failed shows nothing: a later revision with this text is not it.
        notesBeingSaved = nil
    }

    /// Follows the stored note of `new`, the task about to be shown (issue #27). A draft
    /// without unsaved text shows the stored note, as after an undo or a sync. One with
    /// unsaved text stays as typed: saved here, it is no longer unsaved, and what was typed
    /// during the save, also back to the note before it, is an edit of the saved note; a
    /// note that became read-only sets it aside (``unsavedNoteDraft``); otherwise it
    /// remains an edit of the note it started from, which makes another device's revision a
    /// ``noteConflict`` instead of something to write over.
    private func followNotes(of new: TaskItem, isFirst: Bool) {
        let stored = new.editableNotes
        // This model's own save, also when the user typed on while it was written.
        let isOwnSave = stored == notesBeingSaved
        if isOwnSave { notesBeingSaved = nil }
        if isFirst || (notesDraft == notesDraftBase && !isOwnSave) {
            notesDraft = stored
            notesDraftBase = stored
            isNotesDraftHeld = false
        } else if !new.canEditNotes || team?.isReadOnly(new) == true {
            // The drafts hold what the fields may show: never an encrypted value (issue
            // #401), and not typed text in place of a document.
            setAsideUnsavedNotes(showing: stored)
        } else if stored == notesDraft || isOwnSave {
            notesDraftBase = stored
            isNotesDraftHeld = false
        }
    }

    /// The note can't take the draft: its unsaved text, if any, leaves the field for
    /// ``unsavedNoteDraft``, after text set aside earlier, and the field shows `stored`.
    private func setAsideUnsavedNotes(showing stored: String) {
        if notesDraft != notesDraftBase, Self.savedNotes(notesDraft) != nil, unsavedNoteDraft != notesDraft {
            unsavedNoteDraft = [unsavedNoteDraft, notesDraft].compactMap { $0 }.joined(separator: "\n\n")
        }
        notesDraft = stored
        notesDraftBase = stored
        isNotesDraftHeld = false
    }

    /// Takes over what an earlier detail of `task` kept on the shelf, once the task is
    /// found: an unsettled draft returns to the field with the note it started from, so
    /// ``noteConflict`` shows it against the note as stored now; for a note that is
    /// read-only by now it can only be copied. A draft the stored note equals is saved
    /// and kept no longer.
    private func adoptHeldNoteDraft(for task: TaskItem) {
        guard let held = heldNoteDrafts?.draft(of: task.id) else { return }
        hasShelvedNoteDraft = true
        // Typed into another task that had this ID (issue #81): it leaves the shelf with the next
        // look at it (``shelveNoteDraft()``). ``TaskEditDraftStore`` has the text.
        guard held.withheldKeys == withheldKeys ?? [] else { return }
        unsavedNoteDraft = held.unsaved
        if let draft = held.draft { restoreNotes(draft, base: held.base, over: task) }
    }

    /// Puts an unsaved draft back into the field, as an edit of `base` that waits for the
    /// user's choice.
    private func restoreNotes(_ draft: String, base: String, over task: TaskItem) {
        guard (Self.savedNotes(draft) ?? "") != task.editableNotes else { return }
        notesDraft = draft
        notesDraftBase = base
        if !task.canEditNotes || isReadOnly {
            setAsideUnsavedNotes(showing: task.editableNotes)
        } else {
            isNotesDraftHeld = true
        }
    }

    /// Puts what this detail must not save on its own where the next detail of the task
    /// finds it (``NoteDraftShelf``): the draft of an unsettled ``noteConflict`` and
    /// ``unsavedNoteDraft``. Nothing else is kept: a draft that was saved, settled or
    /// dropped leaves the shelf.
    private func shelveNoteDraft() {
        guard let heldNoteDrafts else { return }
        let conflict = noteConflict
        if conflict != nil || unsavedNoteDraft != nil {
            heldNoteDrafts.hold(
                HeldNoteDraft(
                    draft: conflict?.draft, base: notesDraftBase, unsaved: unsavedNoteDraft,
                    withheldKeys: withheldKeys ?? []),
                for: taskID)
            hasShelvedNoteDraft = true
        } else if hasShelvedNoteDraft {
            heldNoteDrafts.hold(nil, for: taskID)
            hasShelvedNoteDraft = false
        }
    }

    /// The task is gone or out of the user's reach (deleted, or its shared project left
    /// the account): its note drafts go with it. They hold text of a note the user may
    /// no longer read, so nothing of them is kept or offered (issue #27).
    private func dropNoteDrafts() {
        notesDraft = ""
        notesDraftBase = ""
        isNotesDraftHeld = false
        unsavedNoteDraft = nil
        if hasShelvedNoteDraft {
            heldNoteDrafts?.hold(nil, for: taskID)
            hasShelvedNoteDraft = false
        }
    }

    /// The title changed elsewhere, and the draft is again the one it was typed over: the
    /// user took the typing back, so the draft is no edit of the newer title.
    private var isTitleTakenBack: Bool {
        guard let heldTitleBase else { return false }
        return Self.normalizedTitle(titleDraft) == Self.normalizedTitle(heldTitleBase)
    }

    /// Runs edits one after another, so an edit always starts from the state the
    /// previous one left (a title committed on Return and again on losing focus is
    /// saved once). One that waited while the model started over is dropped: it was asked
    /// for on another task (issue #81).
    private func serially(_ edit: @escaping @MainActor () async -> Void) async {
        let previous = editQueue
        let (started, asked) = (startOvers, shownTask)
        editsInProgress += 1
        let current = Task {
            await previous?.value
            if started == startOvers {
                editedTask = asked
                await edit()
                editedTask = nil
            }
            editsInProgress -= 1
            // Off the device's drafts once saved, on them when the write failed.
            editDrafts?.record(self)
        }
        editQueue = current
        await current.value
    }

    /// What the edit that is being written is about: the task as it was when the edit was asked for,
    /// or the copy that took its place since (issue #334).
    private var changedTask: OpenedTask { editedTask.flatMap { $0.id == taskID ? $0 : nil } ?? shownTask }

    // MARK: Unsaved text when the app ends

    /// The screen closes: saves what was typed, as leaving each field does.
    public func leave() {
        // Counted at once: a detail of the same task that opens meanwhile must not take
        // over the text that is being saved here.
        editsInProgress += 1
        Task {
            await finishEdits(addsSubtask: true)
            editsInProgress -= 1
            editDrafts?.record(self)
        }
    }

    /// The window goes to the background: titles and notes are saved. A subtask being typed
    /// stays in its field and is kept on the device (``TaskEditDraftStore``).
    public func enterBackground() {
        editDrafts?.record(self)
        Task { await finishEdits(addsSubtask: false) }
    }

    /// Takes over what an earlier detail of the task could not save, also one of an earlier
    /// launch. An edit of the value that is still stored is saved now, as it would have
    /// been; one that meets another value is put into its field and waits for the user.
    /// What has no place here stays on the device. Waits until ``withheldKeys`` say which task this is.
    private func adoptRecordedDrafts() {
        guard !hasAdoptedDrafts, isRunning, phase == .loaded, withheldKeys != nil, let task, let editDrafts
        else { return }
        hasAdoptedDrafts = true
        let drafts = editDrafts.drafts(of: task.id, for: self)
        guard drafts.contains(where: { $0.startedSubtasks != nil }) else { return adopt(drafts, over: task) }
        // A subtask whose write had started may be stored by now (audit C-6): looked up
        // first, so it is not added twice.
        Task {
            await editDrafts.removeStoredSubtasks(of: task.id, for: self, in: repository)
            guard isRunning, phase == .loaded, let current = self.task, current.id == task.id else { return }
            adopt(editDrafts.drafts(of: current.id, for: self), over: current)
        }
    }

    private func adopt(_ drafts: [TaskEditDraft], over task: TaskItem) {
        guard !drafts.isEmpty, let editDrafts else { return }
        for draft in drafts {
            var rest = draft
            if let title = draft.title, !adoptTitle(title, over: task) { rest.title = nil }
            if let notes = draft.notes, !adoptNotes(notes, over: task) { rest.notes = nil }
            if let unsaved = draft.unsavedNotes, unsavedNoteDraft == nil || unsavedNoteDraft == unsaved {
                unsavedNoteDraft = unsaved
                rest.unsavedNotes = nil
            }
            rest.subtasks.removeAll { $0 == unstoredSubtask?.title }
            if canAddSubtask, !isReadOnly, subtaskDraft.isEmpty, !rest.subtasks.isEmpty {
                subtaskDraft = rest.subtasks.removeFirst()
            }
            editDrafts.adopted(draft, leaving: rest, by: self)
        }
        shelveNoteDraft()
        Task { await finishEdits(addsSubtask: false) }
    }

    /// - Returns: `true` when the edit has no place here and stays on the device.
    private func adoptTitle(_ edit: TaskEditDraft.Edit, over task: TaskItem) -> Bool {
        let title = Self.normalizedTitle(edit.text)
        // Equal to its base: typing that was taken back, as earlier builds kept it.
        guard !task.isTitleEncrypted, title != task.title, title != Self.normalizedTitle(edit.base),
            edit.text != titleDraft
        else { return false }
        guard task.canEditTitle, !isReadOnly, titleDraft == task.editableTitle else { return true }
        titleDraft = edit.text
        heldTitleBase = edit.base == task.title ? nil : edit.base
        return false
    }

    /// - Returns: `true` when the edit has no place here and stays on the device.
    private func adoptNotes(_ edit: TaskEditDraft.Edit, over task: TaskItem) -> Bool {
        guard edit.text != notesDraft, edit.text != unsavedNoteDraft else { return false }
        guard notesDraft == notesDraftBase, unsavedNoteDraft == nil else { return true }
        restoreNotes(edit.text, base: edit.base, over: task)
        // The note is still the one that was edited: nothing to ask, it is saved.
        if edit.base == task.editableNotes, !edit.isHeld { isNotesDraftHeld = false }
        return false
    }

    /// A subtask of this task whose write failed and can be retried, or could until a restore that
    /// this detail hasn't heard of yet.
    private var unstoredSubtask: TaskEditDraft.StartedSubtask? {
        // Under a foreign copy of the ID the failed write is still the other task's.
        guard isWrittenByRetry else { return nil }
        let withdrawn = undo.withdrawnFailure.flatMap { $0.id == settledFailureID ? nil : $0 }
        for case let failure? in [undo.failure, withdrawn] where failure.canRetry {
            guard case let .perform(.create(_, subtask), _) = failure.operation, subtask.parentID == taskID,
                // And one made on another task that had the ID is not this one's.
                failure.opened?.withheldKeys ?? [] == withheldKeys ?? [],
                // Stored by a Retry that has not finished.
                !subtasks.contains(where: { $0.id == subtask.id })
            else { continue }
            return TaskEditDraft.StartedSubtask(id: subtask.id, title: subtask.title)
        }
        return nil
    }

    /// `false` while something is kept aside under the task's ID: Retry then writes nothing about it
    /// (``Repository/isKeptAway(tasks:projects:since:)``), also not for the task that is shown.
    private var isWrittenByRetry: Bool { !shownTask.isBesideWithheld }

    /// The task's reminder `id` as last seen, unless deleted.
    private func liveReminder(_ id: ReminderID) -> Reminder? {
        reminders.first { $0.id == id && !$0.isDeleted && $0.taskID == taskID }
    }

    /// Performs a reminder command and shows its result at once, before
    /// ``Repository/reminders(of:)`` reports it.
    private func performReminder(_ command: Command, action: UndoAction) async {
        let current = command.reminderID.flatMap { id in reminders.first { $0.id == id } }
        let started = startOvers
        guard await undo.perform(command, action: action, on: changedTask), started == startOvers else { return }
        guard let id = command.reminderID, reminders.first(where: { $0.id == id }) == current,
            let updated = try? command.applyToReminder(current, at: now())
        else { return }
        var list = reminders.filter { $0.id != id }
        if !updated.isDeleted { list.append(updated) }
        reminders = list.sortedForList()
    }

    private func perform(_ command: Command, action: UndoAction) async {
        guard let before = task else { return }
        let started = startOvers
        guard await undo.perform(command, action: action, on: changedTask), started == startOvers else { return }
        showIfUnreported(command, before: before)
    }

    /// If ``Repository/task(_:)`` has not reported the stored `command` yet, shows it from
    /// the command, so the screen never shows the old state after an edit. A newer
    /// snapshot always wins.
    private func showIfUnreported(_ command: Command, before: TaskItem) {
        if task == before, let updated = try? command.apply(to: before, at: now()) {
            update(updated)
        }
    }

    private func update(_ new: TaskItem) {
        let old = task
        if old == nil { openedTitle = new.title }
        // The drafts hold what the fields may show: never an encrypted value (issue #401).
        // The title before this model's own save is typed text too: the user took the edit
        // back while it was being saved.
        let isOwnSave = new.editableTitle == titleBeingSaved
        // Keep the draft's original base until the write succeeds. A failed write must
        // still let the user take the edit back without overwriting a remote revision.
        if isOwnSave { heldTitleBase = nil }
        if old == nil || !new.canEditTitle || titleDraft == heldTitleBase
            || (titleDraft == old?.editableTitle && !isOwnSave)
        {
            titleDraft = new.editableTitle
        } else if let old, heldTitleBase == nil, new.editableTitle != old.editableTitle, !isOwnSave {
            // The title changed elsewhere while the user typed over it (audit C-4): the draft
            // is an edit of the old one, so only the user leaving the field saves it.
            heldTitleBase = old.editableTitle
        }
        // Back to what the draft was typed over: nothing newer stands against it.
        if titleDraft == new.editableTitle || heldTitleBase == new.editableTitle { heldTitleBase = nil }
        followNotes(of: new, isFirst: old == nil)
        task = new
        phase = .loaded
        if old == nil { adoptHeldNoteDraft(for: new) }
        shelveNoteDraft()
        if isRunning { observeOfflineNote(for: new) }
        if isRunning, new.projectID != sectionsProjectID {
            observeSections(of: new.projectID)
        }
    }

    /// A snapshot of ``Repository/task(_:)``: the task as stored, or `nil` when it is
    /// unknown or gone. The drafts on the device are settled before (``settleDrafts(of:isGone:)``).
    private func receive(_ found: TaskItem?) {
        guard let found else {
            phase = .missing
            observeOfflineNote(for: nil)
            dropNoteDrafts()
            return
        }
        if found != task || phase != .loaded {
            update(found)
        }
    }

    /// Puts the drafts on the device where they belong now (``TaskEditDraftStore/settle(_:withheldKeys:isGone:)``),
    /// and starts over when the ID stands for another task than the one shown: its project was kept
    /// aside or came back after a server restore (issue #81).
    ///
    /// - Returns: `true` when it started over; `nil` when the snapshot is outdated: it had no task and
    ///   there is one again, or the model went on to another task meanwhile.
    private func settleDrafts(of id: TaskID, isGone: Bool) async -> Bool? {
        // One after another, so that what was read last also counts last.
        let (previous, started) = (settling, startOvers)
        let current = Task { () async -> Bool? in
            _ = await previous?.value
            let reading = await repository.readWithheldKeys(of: id, isGone: isGone)
            guard reading != .outdated, started == startOvers, id == taskID else { return nil }
            return settle(reading, isGone: isGone)
        }
        settling = current
        return await current.value
    }

    private func settle(_ reading: WithheldKeysReading, isGone: Bool) -> Bool {
        let isAnother = task != nil && reading.keys.map { $0 != withheldKeys ?? [] } == true
        // The device keeps what it had for the task shown before the snapshot. An edit that is being
        // written can still fail, and then has no field to go back to: it goes on the device too.
        if isAnother {
            let typed = typedBeforeSnapshot ?? typedText
            let isSaving = typed.isSaving || isSavingEdits
            editDrafts?.keep((isSaving ? typed.edit : nil) ?? typed.recorded, of: self)
        }
        editDrafts?.settle(taskID, withheldKeys: reading.keys, isGone: isGone)
        guard let found = reading.opened else { return false }
        if isGone || isAnother || opened == nil || phase != .loaded {
            settledFailureID = undo.withdrawnFailure?.id
        }
        if isAnother { startOver() }
        // Also when no task was shown: the next one has drafts of its own.
        if found.withheldKeys != withheldKeys { hasAdoptedDrafts = false }
        opened = found
        return isAnother
    }

    /// Forgets the task shown, what is typed into its fields and every edit that waits: nothing of it
    /// goes into another task that has its ID. ``followTask()`` then reads everything anew.
    private func startOver() {
        startOvers += 1
        typedBeforeSnapshot = nil
        dropNoteDrafts()
        notesBeingSaved = nil
        titleDraft = ""
        titleBeingSaved = nil
        heldTitleBase = nil
        openedTitle = nil
        settledSuggestionWords = nil
        subtaskDraft = ""
        subtaskBeingAdded = nil
        deferredSubtasks = []
        subtasks = []
        checklist = []
        reminders = []
        origin = .absent
        inheritedProjectIDs = []
        explicitChainFor = nil
        observeOfflineNote(for: nil)
        hideRefusedChange()
        task = nil
        phase = .loading
    }

    /// This copy belongs to the old task. Never follow a move across a sharing boundary.
    private func observeOfflineNote(for item: TaskItem?) {
        let id = item.flatMap { $0.serverFacts.hasNoteDocument && !$0.areNotesEncrypted ? $0.id : nil }
        guard offlineNoteTaskID != id else { return }
        offlineNoteObserver?.cancel()
        offlineNoteObserver = nil
        offlineNoteTaskID = id
        offlineNote = nil
        discardOfflineNoteFailed = false
        guard let id, let live = repository.unscoped as? LiveRepository else { return }
        let notes = live.recoveredNotes(for: id)
        offlineNoteObserver = Task { [weak self] in
            for await note in notes {
                guard !Task.isCancelled, let self, self.taskID == id else { return }
                offlineNote = note.map { OfflineNote(id: $0.id, text: $0.text) }
                discardOfflineNoteFailed = false
            }
        }
    }

    /// Discard just the version shown when the user pressed the button. The
    /// observation removes the notice in every window after the write commits.
    public func discardOfflineNote(_ note: OfflineNote) async {
        let id = taskID
        guard offlineNote == note, offlineNoteTaskID == id, let live = repository.unscoped as? LiveRepository else {
            return
        }
        do {
            try await live.discardRecoveredNote(for: id, id: note.id)
        } catch {
            if taskID == id, offlineNote == note { discardOfflineNoteFailed = true }
        }
    }

    /// Follows the sections of `projectID` (none without a project) instead of the
    /// previous project's.
    private func observeSections(of projectID: ProjectID?) {
        sectionsObserver?.cancel()
        sectionsProjectID = projectID
        guard let projectID else {
            sectionsObserver = nil
            if !sections.isEmpty { sections = [] }
            return
        }
        let stream = repository.sections(projectID)
        sectionsObserver = Task { [weak self] in
            for await sections in stream {
                guard !Task.isCancelled, let self, self.sectionsProjectID == projectID else { return }
                if sections != self.sections { self.sections = sections }
            }
        }
    }

    /// Follows the task, its subtasks and its reminders; when the task is replaced by a
    /// copy (a move into or out of a shared project, issue #334), follows the copy instead,
    /// and starts again when the ID stands for another task (``startOver()``).
    private func followTask() async {
        while !Task.isCancelled {
            let id = taskID
            let replaced = await withTaskGroup(of: Bool.self) { group in
                group.addTask { await self.observeTask(id) }
                group.addTask { await self.observeReach(id) }
                group.addTask {
                    await self.observeOrigin(id)
                    return false
                }
                group.addTask {
                    await self.observeSubtasks(id)
                    return false
                }
                group.addTask {
                    await self.observeChecklist(id)
                    return false
                }
                group.addTask {
                    await self.observeReminders(id)
                    return false
                }
                var replaced = false
                while let next = await group.next() {
                    guard next else { continue }
                    replaced = true
                    group.cancelAll()
                }
                return replaced
            }
            guard replaced else { return }
        }
    }

    /// Follows the task with `id`; returns `true` once a live copy took its place
    /// (``taskID`` is then the copy's) or the model started over: the next subscription reads
    /// the task again, and only that one takes over drafts.
    private func observeTask(_ id: TaskID) async -> Bool {
        let started = startOvers
        for await found in repository.task(id) {
            guard started == startOvers else { return true }
            if found == nil, let copy = await liveReplacement(of: id) {
                let reading = await repository.readWithheldKeys(of: copy, isGone: false)
                guard started == startOvers else { return true }
                let keys = reading.keys
                // The copy is the same task to the user: a draft kept for it follows.
                if hasShelvedNoteDraft, var held = heldNoteDrafts?.draft(of: id) {
                    held.withheldKeys = keys ?? []
                    heldNoteDrafts?.hold(held, for: copy)
                    heldNoteDrafts?.hold(nil, for: id)
                }
                editDrafts?.move(id, to: copy, withheldKeys: keys)
                opened = reading.opened
                origin = .absent
                observeOfflineNote(for: nil)
                taskID = copy
                return true
            }
            // The task on screen follows its snapshots at once. A first one, and one without the
            // task, wait until it is known what becomes of the drafts. The drafts always wait: this
            // can be another task's snapshot, and typed text does not conflict with that one.
            let isShown = found != nil && task != nil && phase == .loaded
            if isShown {
                typedBeforeSnapshot = typedText
                receive(found)
            }
            let isAnother = await settleDrafts(of: id, isGone: found == nil)
            typedBeforeSnapshot = nil
            guard started == startOvers else {
                // Without a task there is nothing to read again.
                if isAnother == true, found == nil { receive(nil) }
                return true
            }
            guard isAnother != nil else { continue }
            if !isShown { receive(found) }
            adoptRecordedDrafts()
            // A retried write or a sync may have stored what the draft holds.
            editDrafts?.refresh(self)
            await readInheritedProjects(above: found)
        }
        return false
    }

    /// Looks again which task has the ID whenever something is kept aside or comes back: another
    /// project's task can have the same values as the one shown, and then no snapshot says so (issue
    /// #81). Returns `true` once the model started over.
    private func observeReach(_ id: TaskID) async -> Bool {
        for await _ in repository.undoReachChanges() where task != nil && phase == .loaded {
            if await settleDrafts(of: id, isGone: false) == true { return true }
        }
        return false
    }

    private func readInheritedProjects(above task: TaskItem?) async {
        var projects: Set<ProjectID> = []
        var seen: Set<TaskID> = []
        var next = task?.parentID
        var explicit = true
        while !Task.isCancelled, seen.count < 64, let id = next, seen.insert(id).inserted,
            let parent = try? await repository.currentTask(id)
        {
            if parent.projectID == nil || parent.projectID != task?.projectID || parent.deletedAt != nil {
                explicit = false
            }
            if let project = parent.projectID { projects.insert(project) }
            next = parent.parentID
        }
        // A closed detail's reads end early and would forget them.
        guard !Task.isCancelled else { return }
        explicitChainFor = explicit && next == nil ? task?.id : nil
        if projects != inheritedProjectIDs { inheritedProjectIDs = projects }
    }

    /// The task that took `id`'s place, while it is live.
    private func liveReplacement(of id: TaskID) async -> TaskID? {
        guard let copy = await repository.replacement(of: id) else { return nil }
        return try? await repository.currentTask(copy)?.id
    }

    private func observeLabels() async {
        for await labels in repository.labels() where labels != self.labels {
            self.labels = labels
        }
    }

    private func observePlaces() async {
        for await places in repository.places() where places != self.places {
            self.places = places
        }
    }

    private func observeOrigin(_ id: TaskID) async {
        for await value in repository.taskOrigin(id) {
            guard !Task.isCancelled, taskID == id else { return }
            origin = value
        }
    }

    private func observeSubtasks(_ id: TaskID) async {
        for await subtasks in repository.subtasks(of: id) where subtasks != self.subtasks {
            self.subtasks = subtasks
            // A subtask whose write failed may have been added by Retry.
            editDrafts?.refresh(self)
        }
    }

    private func observeChecklist(_ id: TaskID) async {
        for await rows in repository.subtaskChecklist(of: id) where rows != checklist {
            guard !Task.isCancelled, taskID == id else { return }
            checklist = rows
        }
    }

    private func observeReminders(_ id: TaskID) async {
        for await reminders in repository.reminders(of: id) where reminders != self.reminders {
            self.reminders = reminders
        }
    }
}

// MARK: - Unsaved text (``TaskEditDraftStore``)

extension TaskDetailModel: TaskEditor {
    var isEditorOpen: Bool { isRunning }
    var isSavingEdits: Bool { editsInProgress > 0 }

    /// What is typed and not saved. Never text of an encrypted title or note, which is not
    /// written to the device in the clear, and nothing of a task that is gone.
    var unfinishedEdit: TaskEditDraft? {
        guard let task, phase == .loaded else { return nil }
        var draft = TaskEditDraft(id: editorID, taskID: taskID, withheldKeys: withheldKeys)
        let title = Self.normalizedTitle(titleDraft)
        if task.canEditTitle, !title.isEmpty, title != task.title, titleDraft != task.editableTitle,
            !isTitleTakenBack
        {
            draft.title = TaskEditDraft.Edit(text: titleDraft, base: heldTitleBase ?? task.editableTitle)
        }
        if !task.areNotesEncrypted {
            if notesDraft != notesDraftBase, (Self.savedNotes(notesDraft) ?? "") != task.editableNotes {
                draft.notes = TaskEditDraft.Edit(
                    text: notesDraft, base: notesDraftBase, isHeld: noteConflict != nil)
            }
            draft.unsavedNotes = unsavedNoteDraft
        }
        // With the IDs of those whose write started, so they are not added twice (audit C-6).
        var started = [unstoredSubtask].compactMap { $0 }
        if let subtaskBeingAdded, subtaskBeingAdded.id != unstoredSubtask?.id { started.append(subtaskBeingAdded) }
        draft.subtasks = (started.map(\.title) + [Self.normalizedTitle(subtaskDraft)]).filter { !$0.isEmpty }
        draft.subtasks += deferredSubtasks
        draft.startedSubtasks = started.isEmpty ? nil : started
        return draft.isEmpty ? nil : draft
    }

    /// The unsaved text of the task shown, in the fields and on the device.
    private struct TypedText {
        var edit: TaskEditDraft?
        /// An edit is being written.
        var isSaving: Bool
        /// What the device has of this editor.
        var recorded: TaskEditDraft?
    }

    private var typedText: TypedText {
        TypedText(edit: unfinishedEdit, isSaving: isSavingEdits, recorded: editDrafts?.recorded(of: self))
    }

    /// Saves the title and the notes as leaving their field does, after the edits in
    /// progress. A cleared title is left as it is, so the user can go on typing, and so is
    /// a title or a note draft that meets another version.
    public func finishEdits(addsSubtask: Bool) async {
        if heldTitleBase == nil, !isReadOnly, !Self.normalizedTitle(titleDraft).isEmpty { await commitTitle() }
        // Always, also without a change: it waits for the edits before it.
        await commitNotes()
        if addsSubtask, !isReadOnly, !Self.normalizedTitle(subtaskDraft).isEmpty { await commitSubtask() }
    }
}
