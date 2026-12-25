import Foundation
import Observation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// What a performed command did, for the undo toast ("Completed: Buy milk").
public enum UndoAction: Hashable, Sendable {
    case completed(title: String)
    /// The current occurrence of a repeating task completed, with the date of the next one
    /// (issue #410): "Completed: Water the plants (Tue 8 Dec). Next: Wed 9 Dec". Made by
    /// ``UndoCoordinator`` from a ``completed(title:)`` once the series has moved on.
    case completedOccurrence(RepeatCompletion)
    case reopened(title: String)
    /// The current occurrence of a repeating task skipped (issue #221).
    case skipped(title: String)
    case retitled
    case notesChanged
    case dueChanged
    /// Moved to a project, or out of every project (`nil`).
    case moved(projectName: String?)
    /// A task moved to another place in its list's manual order: a drag, or VoiceOver's Move
    /// Up and Move Down (issue #336, ``TaskLists/reorder(_:in:_:)``).
    case reordered
    /// The priority of one or several tasks set to `priority`: 1 (highest) to 3, or 4
    /// for no priority (``TaskItem/defaultPriority``). The old priorities are not
    /// carried: with several tasks there is no single one, and the texts don't need it.
    case priorityChanged(priority: Int)
    /// A task deleted with its subtree (issue #148, ``TaskLists/delete(_:)``).
    case deleted(title: String)
    /// One or several tasks planned with a choice of the When picker (issue #121): "Moved
    /// to Tomorrow", "Moved to Someday". ``dueChanged`` stays for due-date edits that are
    /// not a When choice (the Mac's Schedule menu, the detail's date picker).
    case scheduled(WhenChoice)
    /// The task given another time today, or none, in the timeline (issue #68,
    /// ``DayTimelineModel``), maybe with another estimate in the same change.
    case timeChanged
    /// The task's estimate set, changed or removed in the timeline (issue #68).
    case durationChanged
    /// The deadline set, changed or removed (WP-37, ``TaskDetailModel/setDeadline(_:)``).
    case deadlineChanged
    /// A repeat rule set or changed (issue #312, ``TaskDetailModel/setRepeat(_:calendar:)``).
    case repeatChanged
    /// A task's repetition stopped (issue #312).
    case repeatStopped
    /// A label added to or taken off a task (WP-37, ``TaskDetailModel/setLabel(_:isOn:)``).
    case labelsChanged
    /// A subtask added in the task detail's checklist (WP-37,
    /// ``TaskDetailModel/commitSubtask()``).
    case subtaskAdded(title: String)
    /// Tasks saved from Ramble in one step (issue #11, ``RambleModel/save()``): the first
    /// one's title and how many more ("Buy milk (+2)").
    case tasksAdded(title: String)
    /// The task's location set or changed in the Where editor (issue #93,
    /// ``TaskDetailModel/setLocation(_:)``).
    case locationChanged
    /// The task's location removed (issue #93).
    case locationRemoved
    /// A location reminder added (issue #93, ``TaskDetailModel/addLocationReminder(_:)``).
    case reminderAdded
    /// A location reminder's direction or radius changed (issue #93).
    case reminderChanged
    /// A dismissed location reminder armed again (issue #93).
    case reminderArmedAgain
    /// A location reminder removed (issue #93).
    case reminderRemoved
    /// A comment written in the task detail (issue #159, ``TaskCommentsModel/send()``).
    case commentAdded
    /// One of the user's own comments deleted (issue #159).
    case commentDeleted
    /// Several selected tasks completed at once (the Mac's multi-selection, issue #194);
    /// `count` is the number of selected tasks, at least 2 (their subtasks not counted).
    case completedTasks(count: Int)
    /// Several selected tasks marked as not done at once (issue #194), at least 2.
    case reopenedTasks(count: Int)
    /// Several selected tasks deleted at once, each with its subtree (issue #194), at
    /// least 2.
    case deletedTasks(count: Int)
    /// The task assigned to someone, or unassigned (issue #159,
    /// ``TaskDetailModel/assign(to:)``).
    case assigneeChanged
    /// A project, section or label added, changed, deleted or moved (issue #320).
    case structure(StructureUndo)
    /// A project archived with its sub-projects (issue #418).
    case projectArchived(name: String)
    /// An archived project restored (issue #418).
    case projectRestored(name: String)
}

/// A completed occurrence of a repeating task (``UndoAction/completedOccurrence(_:)``).
public struct RepeatCompletion: Hashable, Sendable {
    public var title: String
    /// The occurrence that was completed: the date the series stood on.
    public var date: CalendarDay
    /// The occurrence the series moved on to; `nil` when the completed one was its last.
    public var next: CalendarDay?

    public init(title: String, date: CalendarDay, next: CalendarDay?) {
        self.title = title
        self.date = date
        self.next = next
    }
}

extension UndoAction {
    /// A completion of one or several tasks: what the Mac shows a short status with Undo
    /// for at the bottom of the window (issue #410), as the iPhone's accessory does.
    public var isCompletion: Bool {
        switch self {
        case .completed, .completedOccurrence, .completedTasks: true
        default: false
        }
    }

    /// Whether its text can name a task, project, section or label. `false` only for the changes
    /// that one step can make to several tasks and that name none of them.
    var namesItem: Bool {
        switch self {
        case .completedTasks, .reopenedTasks, .deletedTasks, .moved(projectName: nil), .reordered, .scheduled,
            .dueChanged, .deadlineChanged, .timeChanged, .durationChanged, .priorityChanged, .labelsChanged,
            .assigneeChanged:
            false
        default: true
        }
    }

    /// One task completed from a list, a row action or the detail: such steps made in
    /// quick succession are offered as one (``UndoCoordinator``, "Completions in a row").
    var isSingleCompletion: Bool {
        switch self {
        case .completed, .completedOccurrence: true
        default: false
        }
    }
}

/// What a structure change did (issue #320), for the undo toast and Edit › Undo.
public struct StructureUndo: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        case project
        case section
        case label
    }

    public enum Change: String, Hashable, Sendable, CaseIterable {
        case added
        case changed
        case deleted
        case moved
    }

    public var kind: Kind
    public var change: Change
    /// The name of the project, section or label (the new one after a rename).
    public var name: String

    public init(_ kind: Kind, _ change: Change, name: String) {
        self.kind = kind
        self.change = change
        self.name = name
    }
}

/// The undo toast for the most recent command.
public struct UndoToast: Identifiable, Hashable, Sendable {
    /// The command that Undo reverts.
    public let id: CommandID
    public let action: UndoAction
    /// `true` when this step took in the step offered just before it, which had the same
    /// ``id``: completions in a row, now "Completed 3 tasks" (issue #410). Whoever keeps
    /// its own undo stack (``UndoCoordinator/onPerform``) replaces that step with this one.
    public let mergesPrevious: Bool

    public init(id: CommandID, action: UndoAction, mergesPrevious: Bool = false) {
        self.id = id
        self.action = action
        self.mergesPrevious = mergesPrevious
    }
}

/// A write or undo that could not even be stored locally. The user's input is kept:
/// the failed command is retried as it was.
public struct WriteFailure: Identifiable, Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        /// Classified failure; Retry may succeed.
        case error(AppError)
        /// The change no longer fits the task (for example it was deleted or already
        /// changed back elsewhere). Retrying would fail the same way.
        case conflict
        /// This client does not make that write (``CommandError/unsupported(_:_:)``, issue
        /// #77), for example moving a repeating task onto a date that already has one of
        /// its occurrences (``UnsupportedWrite/seriesDateTaken``). Retrying would fail the
        /// same way.
        case unsupported(UnsupportedWrite)
        /// The change needs the server, which could not be reached (`offline`, `certificate`,
        /// `tunnelUnavailable`, `timeout`). Only the work on a repeating task's occurrences
        /// does (completing, skipping, and undoing either before its result was pulled;
        /// issue #221): every other write is stored on the device and synced later. Nothing
        /// was changed; Retry sends it again (issue #223).
        case needsConnection(AppError)
        /// OpenTodo refused the change with `403 forbidden`: the account's role in the
        /// task's shared project does not allow it, for example a viewer completing an
        /// occurrence (docs/server-contract.md, "401 and 403" and "Repeating tasks";
        /// issue #223). Retrying would fail the same way.
        case readOnly
        /// This device's storage could not be read or written: a full disk, an I/O error, a
        /// damaged value (``StorageFailure``). Nothing was changed; Retry may succeed.
        case storage
        /// A move between two shared projects of an encrypted account, or its undo, stopped
        /// halfway (issue #81): the task can be in both projects, and nothing was deleted.
        /// Not retryable: another attempt could add a second copy.
        case incompleteMove
        /// A move needs a successful sync, but an encrypted change is blocking uploads.
        case transferPaused
        /// A task or subtask has a note addition that has not been merged into its document.
        case unmergedNote

        /// How a failed write is reported: an ``AppError`` as it is, or as
        /// ``needsConnection(_:)`` when the server could not be reached;
        /// ``CommandError/unsupported(_:_:)`` as ``unsupported(_:)``; an
        /// `OpenTodoRefusal` with `forbidden` as ``readOnly``; a failure of the local store as
        /// ``storage``; a move between shared projects that could not start for want of a
        /// complete sync as that sync's ``error(_:)`` and one that stopped halfway as
        /// ``incompleteMove``; anything else (a task that is gone, a series that moved on
        /// elsewhere) as ``conflict``.
        public init(_ error: any Error) {
            switch error {
            case let error as AppError:
                switch error {
                case .offline, .certificate, .tunnelUnavailable, .timeout: self = .needsConnection(error)
                default: self = .error(error)
                }
            case let CommandError.unsupported(_, write):
                self = .unsupported(write)
            case let refusal as OpenTodoRefusal where refusal.code == .forbidden:
                self = .readOnly
            case let SharedDisclosureError.unreachable(error):
                // Not ``needsConnection(_:)``, whose text is about repeating tasks.
                self = .error(error)
            case SharedDisclosureError.incompleteMove:
                self = .incompleteMove
            case SharedDisclosureError.transferPaused:
                self = .transferPaused
            case SharedDisclosureError.unmergedNote:
                self = .unmergedNote
            case let error where StorageFailure.isCause(of: error):
                self = .storage
            default:
                self = .conflict
            }
        }

        /// `true` when trying the same change again may succeed.
        public var isRetryable: Bool {
            switch self {
            case .error, .needsConnection, .storage: true
            case .conflict, .unsupported, .readOnly, .incompleteMove, .transferPaused, .unmergedNote: false
            }
        }
    }

    public enum Operation: Hashable, Sendable {
        case perform(Command, UndoAction)
        /// Several changes of one undo step that were not stored by a bulk action on the
        /// Mac's selection (issue #194). Each unit is one
        /// task's change with what follows from it (``UndoCoordinator/perform(units:action:playsCompletionFeedback:)``).
        /// Retry performs them again, as one undo step of its own.
        case performBatch([[Command]], UndoAction)
        /// Completing or skipping the current occurrence of a repeating task through the
        /// server (issue #221). Retry sends the same action.
        case occurrence(OccurrenceAction, UndoAction)
        /// Several commands of one step that were not stored (issue #136): the failed
        /// ones, or the whole step when it depends on its first command and that one
        /// failed (a subtree's move, completion or deletion). Retry performs them as one
        /// undo step, ``UndoCoordinator/perform(_:action:playsCompletionFeedback:dependsOnFirst:)``
        /// with `dependsOnFirst`.
        case performAll([Command], UndoAction, dependsOnFirst: Bool)
        /// Changes of tasks whose subtrees could not be read, so nothing of them was
        /// written, and the units of the same step that were read but not stored (as in
        /// ``performBatch(_:_:)``). Retry reads the subtrees again and performs everything as
        /// one undo step.
        case subtrees([SubtreeChange], units: [[Command]], UndoAction)
        case undo(CommandID, UndoAction)
        /// Redo of an undone command: reverting the inverse command that the undo
        /// stored (the Mac's Edit › Redo).
        case redo(CommandID, UndoAction)
    }

    public let id: UUID
    public let reason: Reason
    public let operation: Operation
    /// How many tasks' changes were not stored: 1 for a single change; for a batch
    /// (``Operation/performBatch(_:_:)``, ``Operation/performAll(_:_:dependsOnFirst:)``)
    /// every change that failed, also those that
    /// Retry can't help (``reason`` is then the first retryable one's, so Retry is offered
    /// for the rest).
    public let changeCount: Int
    /// What a server restore had kept aside when the change was made (issue #81). Retry must not
    /// write it into another owner's project that has the same ID since. The default is older than
    /// every restore.
    private(set) var mark = RestoreMark()
    /// The open task the change was made on, when it was made in its detail (issue #81). ``mark`` is
    /// then this one's.
    private(set) var opened: OpenedTask?

    public init(id: UUID = UUID(), reason: Reason, operation: Operation, changeCount: Int = 1) {
        self.id = id
        self.reason = reason
        self.operation = operation
        self.changeCount = changeCount
    }

    /// Made at `mark`, or on the screen that has `opened` open.
    func made(at mark: RestoreMark, on opened: OpenedTask?) -> WriteFailure {
        var failure = self
        failure.mark = opened?.mark ?? mark
        failure.opened = opened
        return failure
    }

    /// The commands Retry sends again, as far as they are known: not those of
    /// ``Operation/subtrees(_:units:_:)`` whose subtree is still to be read. Empty for an
    /// occurrence action, an undo or a redo.
    public var commands: [Command] {
        switch operation {
        case let .perform(command, _): [command]
        case let .performBatch(units, _): units.flatMap { $0 }
        case let .performAll(commands, _, _): commands
        case let .subtrees(_, units, _): units.flatMap { $0 }
        case .occurrence, .undo, .redo: []
        }
    }

    /// The tasks and projects that Retry would write to. None for an undo or a redo: the
    /// repository decides about those (``Repository/undosOutOfReach(among:)``).
    var targets: (tasks: Set<TaskID>, projects: Set<ProjectID>) {
        var tasks: Set<TaskID> = []
        var projects: Set<ProjectID> = []
        func add(_ place: TaskPlacement) {
            if let project = place.projectID { projects.insert(project) }
            if let parent = place.parentID { tasks.insert(parent) }
        }
        for command in commands {
            tasks.insert(command.taskID)
            switch command {
            case let .create(_, task): add(task.placement)
            case let .move(_, _, _, to): add(to)
            default: break
            }
        }
        switch operation {
        case let .occurrence(action, _): tasks.insert(action.seriesID)
        case let .subtrees(changes, _, _):
            for change in changes {
                tasks.insert(change.task.id)
                if case let .move(_, project?) = change { projects.insert(project) }
            }
        case .perform, .performBatch, .performAll, .undo, .redo: break
        }
        return (tasks, projects)
    }

    /// `true` when a change kept for Retry completes one of `tasks` that repeats: such a
    /// completion goes through the server and needs a connection (issue #221), which the
    /// failure banner says when several tasks were completed at once (issue #194).
    public func completesRepeatingTask(among tasks: [TaskItem]) -> Bool {
        let repeating = Set(tasks.filter(\.isRecurring).map(\.id))
        if case let .occurrence(action, _) = operation { return repeating.contains(action.seriesID) }
        return commands.contains { command in
            guard case let .complete(_, taskID, _, _) = command else { return false }
            return repeating.contains(taskID)
        }
    }

    /// `true` when the failed operation was an undo.
    public var isUndo: Bool {
        if case .undo = operation { return true }
        return false
    }

    /// `true` when the failed operation was a redo.
    public var isRedo: Bool {
        if case .redo = operation { return true }
        return false
    }

    /// `true` when Retry is offered.
    public var canRetry: Bool { reason.isRetryable }

    /// What was asked for when a completion or skip of a repeating task was refused
    /// (``UnsupportedWrite/recurringCompletion``).
    public enum RefusedOccurrence: Hashable, Sendable {
        /// Completing a series without a date: it has no occurrence to complete.
        case undated
        /// Completing an occurrence, which has a date. An encrypted account is refused this
        /// for a series with other encrypted details, such as a place, and for one in a shared
        /// project that the user can't be asked about (issue #81).
        case completion
        /// Skipping an occurrence, refused for the same reasons.
        case skip
    }

    /// Tells the refusals of ``UnsupportedWrite/recurringCompletion`` apart; `nil` for every
    /// other reason. The repository has one refusal for them all, but a completion names the
    /// occurrence it was made for (``Command/occurrence``), and only a series without a date
    /// has none. Of several changes, ``reason`` is the first one's.
    public var refusedOccurrence: RefusedOccurrence? {
        guard reason == .unsupported(.recurringCompletion) else { return nil }
        switch operation {
        case let .occurrence(occurrence, _):
            return occurrence.kind == .skip ? .skip : .completion
        // Only a step that was stored before is undone or redone, so it had a date.
        case .undo(_, .skipped), .redo(_, .skipped): return .skip
        case .undo, .redo: return .completion
        case .perform, .performBatch, .performAll, .subtrees:
            return commands.first?.occurrence == nil ? .undated : .completion
        }
    }
}

/// Performs every user command, offers undo for the most recent one, and keeps
/// failed writes for Retry (docs/design.md, "Complete and undo"; docs/architecture.md,
/// "Undo"). One instance is shared by all screens of a window, so the toast follows
/// the user across tabs.
///
/// Undo calls ``Repository/undo(_:)``: the repository cancels the pending operation
/// if it hasn't been sent, or sends the inverse command if it has.
///
/// Several commands performed together (``perform(_:action:)`` with an array, such as a
/// priority set on several selected tasks) are one undo step: one toast and one Edit ›
/// Undo entry, named by the ID of the group's first command. Undoing that ID undoes
/// every command of the group, and the ID it returns names the group of their inverse
/// commands, so redo is one step too. Screens never see the group: they keep passing a
/// single ``CommandID`` around.
///
/// **Completions in a row** (issue #410). A single task's completion that is stored
/// within ``completionCoalescingWindow`` of the one before it, while that one's toast is
/// still offered, joins it: one toast ("Completed 3 tasks") whose Undo reopens them all,
/// under the first completion's ID (``UndoToast/mergesPrevious``). Any other change, an
/// undo, or a pause ends the run.
///
/// **A repeating task** (issue #410). Completing its current occurrence is offered as
/// ``UndoAction/completedOccurrence(_:)``, which names the occurrence and the next one:
/// the server plans that date, so it is read from the series once the completion's
/// result is stored. When it can't be read, the toast is the plain "Completed: …".
///
/// **A double tap** (C-3). A completion, reopening or skip of a task while another one of
/// the same task is still being stored is dropped: it returns `false` at once and keeps no
/// failure. A completion or skip is also dropped when the task as stored no longer stands
/// where the screen showed it: already completed, or a repeating task on another
/// occurrence. Otherwise a second tap, the Mac's Space key pressed twice or a row and the
/// detail at once would send another change made from the same, outdated value: the
/// server would complete or skip the next occurrence too, or refuse the change, and the
/// failure banner would blame the user for a change that was made. Each window has a
/// coordinator of its own, so two windows completing the same occurrence at once both get
/// past these checks; every completion and skip names the occurrence the screen showed
/// (``Command/occurrence``, `OccurrenceAction.date`), and the repository drops the second one
/// (``CommandError/occurrenceMoved(_:)``, C-3b). That drop keeps no failure either.
///
/// **After a server restore** (issue #81), or when an access ended, steps can be about tasks and
/// projects that this account must not show any more. ``followReach()`` withdraws them, whether
/// Undo or Redo is on offer, and drops a failed write about them. The repository refuses to undo
/// them anyway; this takes away their names. All other steps stay.
///
/// A change made on a screen that has a task open names that task (``OpenedTask``), because another
/// one can have its ID when the change is written. Then nothing is written, and as after such a Retry
/// no failure is kept: its text would name what is on screen no more. The same goes for a move into a
/// project that another owner has since the window showed it (``moving(to:heard:_:)``) or since the
/// user chose it (``asChosenNow(_:)``).
@Observable
@MainActor
public final class UndoCoordinator {
    public let feedback = TaskFeedback()
    /// The toast for the most recent command, until it is undone, dismissed or times out.
    public private(set) var toast: UndoToast?
    /// The latest offered Undo stays reachable after its status text expires.
    public private(set) var latestUndo: UndoToast?
    /// What the latest undo took back, for as long as a toast shows: the iPhone says so and
    /// offers Redo (issue #135). Its ``UndoToast/id`` is the inverse command, whose revert is
    /// the redo. Any newer change, a redo and a withdrawal end it.
    public private(set) var undone: UndoToast?
    /// The most recent write that failed, for an error banner with Retry.
    public private(set) var failure: WriteFailure?
    /// The failed write that Retry is trying now, or the latest one that went because a restore
    /// keeps aside what it is about. That one is never offered again. The detail still counts the
    /// text of a subtask in it as unsaved until it heard of the restore (``TaskDetailModel``):
    /// ``failure`` was the only one to hold it.
    @ObservationIgnored private(set) var withdrawnFailure: WriteFailure?
    /// Increases each time a task is completed from a list, to trigger the completion
    /// haptic there (the row itself leaves the list, so it can't play it).
    public private(set) var completionFeedbackCount = 0
    /// Whether the toast hides itself after ``toastDuration``. The iPhone turns this
    /// off while VoiceOver runs, so the Undo button stays reachable.
    public var autoDismissesToast = true
    /// Called after every command that was stored, including a retried one, with what
    /// it did. The Mac registers each one with the window's `UndoManager`, so Edit ›
    /// Undo names the action. Not called for undo and redo themselves.
    @ObservationIgnored public var onPerform: (@MainActor (UndoToast) -> Void)?
    /// Called with the ID of a step that was withdrawn (``withdrawUndo(where:)``,
    /// ``followReach()``), so that whoever keeps its own undo stack takes the step off it too:
    /// Edit › Undo, ⌘Z and Shake to Undo must not offer what the visible Undo no longer does.
    /// It is the ID ``onPerform`` had, also when the step was undone and Redo is on offer.
    @ObservationIgnored public var onWithdraw: (@MainActor (CommandID) -> Void)?
    /// Emitted once after a successful reversal, including a group or a retry.
    @ObservationIgnored public var onRevert: (@MainActor (UndoAction, _ isRedo: Bool) -> Void)?
    /// Called after ``toggleCompletion(of:playsFeedback:)`` completed a task, with the task
    /// as it was before: the completion of the list screens and row actions (the detail
    /// completes with ``complete(_:at:playsFeedback:)``). ``TaskLists`` uses it to offer
    /// completing the task's parent too (``ParentCompletionOffer``, issue #148).
    @ObservationIgnored public var onCompletedFromList: (@MainActor (TaskItem) async -> Void)?

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let toastDuration: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    @ObservationIgnored private var reversing: Set<CommandID> = []
    /// Commands that undo as one step, by the ID that names the step (the first stored
    /// command's ID): the commands of a ``perform(_:action:)`` with several commands, or
    /// the inverse commands that undoing such a step stored.
    @ObservationIgnored private var groups: [CommandID: [CommandID]] = [:]
    /// Every step the shell's undo stack can still hold, for undo or for redo, oldest first. It
    /// has no limit, like that stack: a name must be found in it however old it is.
    @ObservationIgnored private var steps: [Step] = []
    /// The completions in a row that are offered as one step so far.
    @ObservationIgnored private var completionRun: CompletionRun?
    /// The occurrence a completion being stored completes, by the ID of its first command,
    /// until the completion is offered (also after a Retry).
    @ObservationIgnored private var occurrences: [CommandID: CompletedOccurrence] = [:]
    /// The tasks whose completion, reopening or skip is being stored (``exclusively(_:_:)``,
    /// "A double tap" in the type's notes).
    @ObservationIgnored private var changingCompletion: Set<TaskID> = []
    /// What ``followReach()`` last heard of a server restore, for a change that fails
    /// (``WriteFailure/mark``). Until then a change is older than every restore.
    @ObservationIgnored private(set) var restoreMark = RestoreMark()
    /// What ``asChosenNow(_:)`` and ``moving(to:heard:_:)`` run.
    @TaskLocal private static var choice: Choice?
    /// The projects the window offers for a move. A choice among them is from the time they were read.
    @ObservationIgnored weak var projects: ProjectsModel?
    @ObservationIgnored private let coalescingWindow: Duration

    /// How soon after a completion the next one still joins its undo step (issue #410):
    /// long enough for ticking off a few rows one after the other, each of which stays
    /// in its list for a moment first.
    public static let completionCoalescingWindow: Duration = .seconds(4)

    /// A place that the user chose for a task.
    private struct Choice {
        /// When the user chose it.
        var mark: RestoreMark
        /// The project the user meant is out of the account, and the window lists none with its ID. The
        /// next one that has the ID can be another owner's.
        var isGone = false
    }

    private struct Step {
        /// The step's ID in ``onPerform``.
        let id: CommandID
        let action: UndoAction
        /// What the next undo or redo of it reverts: `id`, then each inverse command.
        var current: CommandID
    }

    private struct CompletionRun {
        /// The step's ID: the first completion's.
        var id: CommandID
        /// How many tasks' completions the step holds.
        var count: Int
        /// When the latest of them was offered.
        var latest: Date
    }

    private struct CompletedOccurrence {
        var seriesID: TaskID
        var date: CalendarDay
    }

    /// - Parameters:
    ///   - repository: Where commands go.
    ///   - toastDuration: How long the toast stays.
    ///   - coalescingWindow: How soon a completion must follow another to join its undo
    ///     step; zero or less turns that off.
    ///   - now: The clock for completion times and for the completions in a row.
    ///   - sleep: Waits for the toast timeout. Injected so tests control time.
    public init(
        repository: any Repository,
        toastDuration: Duration = TransientUIDuration.undo,
        coalescingWindow: Duration = UndoCoordinator.completionCoalescingWindow,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.toastDuration = toastDuration
        self.coalescingWindow = coalescingWindow
        self.now = now
        self.sleep = sleep
    }

    /// Runs `change` as one that the user chose now. A drop and a move of several tasks read the store
    /// before they write, and ``followReach()`` can hear meanwhile that the chosen project has another
    /// owner since a restore (issue #81). Inside another one, the choice stays the outer one's.
    public func asChosenNow<R: Sendable>(_ change: () async -> R) async -> R {
        await Self.$choice.withValue(projectChoice) { await change() }
    }

    /// Runs `move` as one into `target`, chosen now from what a menu, a sheet or the sidebar shows. Not run
    /// when the window has heard since it showed `target` that another owner has it: the user meant the
    /// earlier one. While no project has the ID, nothing is written and the user is told, as when the
    /// write finds it gone. Whether another owner gets it until the write, the repository decides
    /// (``Repository/perform(_:chosenAt:)``).
    /// - Parameter heard: What else the screen knows of a restore. It can be more than the projects say.
    /// - Returns: `nil` when `move` was not run. No failure is kept then.
    func moving<R: Sendable>(
        to target: ShownProject?, heard: RestoreMark? = nil, _ move: () async -> R
    ) async -> R? {
        var choice = projectChoice
        if let target, target.isReplaced(at: choice.mark) || heard.map(target.isReplaced(at:)) == true {
            guard projects?.project(target.id) == nil else { return nil }
            choice.isGone = true
        }
        return await Self.$choice.withValue(choice) { await move() }
    }

    /// Of a project chosen now. The list of projects and ``followReach()`` hear of a restore in no fixed
    /// order, so the mark is that of the list the user chose from.
    private var projectChoice: Choice { Self.choice ?? Choice(mark: projects?.mark ?? restoreMark) }

    /// Of a change that starts now.
    private var choiceMark: RestoreMark { Self.choice?.mark ?? restoreMark }

    /// Performs `command` and offers to undo it. A completion the repository drops keeps
    /// no failure ("A double tap" in the type's notes).
    /// - Parameter opened: The task the screen had open when the user acted.
    /// - Returns: `true` when the command was stored.
    @discardableResult
    public func perform(
        _ command: Command,
        action: UndoAction,
        playsCompletionFeedback: Bool = false,
        on opened: OpenedTask? = nil
    ) async -> Bool {
        await performOne(command, action: action, playsCompletionFeedback: playsCompletionFeedback, on: opened)
            == .stored
    }

    /// What became of one command (``performOne(_:action:playsCompletionFeedback:writer:on:)``).
    enum OneOutcome {
        case stored
        /// A failed write, a cancelled call or a declined sharing prompt.
        case failed
        /// Dropped by the repository, without a failure (``CommandError/occurrenceMoved(_:)``).
        case dropped
        /// The same, because of a restore (``KeptAway``).
        case keptAway
    }

    func performOne(
        _ command: Command, action: UndoAction, playsCompletionFeedback: Bool = false, writer: Writer? = nil,
        since mark: RestoreMark? = nil, on opened: OpenedTask? = nil
    ) async -> OneOutcome {
        let mark = mark ?? choiceMark
        let before = feedback.snapshot([command])
        do {
            let id = try await store(command, with: writer, chosenAt: mark, on: opened)
            clearFailure(ifPerformed: command)
            if playsCompletionFeedback { completionFeedbackCount += 1 }
            feedback.stored(action, [command], before: before)
            await offer(id, action)
            return .stored
        } catch is CancellationError, SharedDisclosureError.declined {
            return .failed
        } catch CommandError.occurrenceMoved {
            occurrences[command.id] = nil
            return .dropped
        } catch is KeptAway {
            occurrences[command.id] = nil
            return .keptAway
        } catch {
            fail(
                WriteFailure(reason: Self.reason(for: error), operation: .perform(command, action)), since: mark,
                on: opened)
            return .failed
        }
    }

    /// Stores `command`. One that reopens a task is decided again first, from the role and
    /// the archive state stored now (``ReopenDecision/check(_:in:)``): the row, the menu or
    /// the Retry it comes from may be older. This covers one task, a bulk action and Retry.
    /// - Parameters:
    ///   - mark: For Retry, of the failed change: the repository decides in the write itself what
    ///     ``isOutOfReach(_:)`` asked before, as a sync can apply a restore in between.
    ///   - opened: For Retry of a change made on an open task.
    private func store(
        _ command: Command, againSince mark: RestoreMark? = nil, madeOn opened: OpenedTask? = nil
    ) async throws -> CommandID {
        if command.kind == .uncomplete {
            try await ReopenDecision.check(command.taskID, in: repository)
        }
        guard let mark else { return try await repository.perform(command) }
        guard let id = try await repository.performUnlessKeptAway(command, since: mark, on: opened) else {
            throw KeptAway()
        }
        return id
    }

    /// Stores `command`, made on the screen that has `opened` open.
    private func store(_ command: Command, on opened: OpenedTask) async throws -> CommandID {
        if command.kind == .uncomplete {
            do {
                try await ReopenDecision.check(command.taskID, in: repository)
            } catch {
                // It was decided from the task that has the ID now.
                guard try await repository.openedTask(opened.id).withheldKeys == opened.withheldKeys else {
                    throw KeptAway()
                }
                throw error
            }
        }
        guard let id = try await repository.perform(command, on: opened) else { throw KeptAway() }
        return id
    }

    /// Offers Retry of a change made at `mark`, or on the screen that had `opened` open.
    private func fail(_ failure: WriteFailure, since mark: RestoreMark, on opened: OpenedTask? = nil) {
        self.failure = failure.made(at: mark, on: opened)
    }

    /// A restore keeps aside what a change is about that is tried again, or that was made on an open
    /// task, or another owner has the project chosen for a move. Nothing of it was written.
    private struct KeptAway: Error {}

    /// Stores a command in place of ``store(_:againSince:)``: for new tasks whose place is checked
    /// together with the write (``performCreates(_:writing:action:)``), and for Retry.
    typealias Writer = @MainActor (Command) async throws -> CommandID

    private func store(
        _ command: Command, with writer: Writer?, chosenAt mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID {
        // The repository's error for it.
        if command.kind == .move, Self.choice?.isGone == true { throw StructureError.cannotMoveTask }
        if let writer { return try await writer(command) }
        if let opened { return try await store(command, on: opened) }
        guard command.kind == .move else { return try await store(command) }
        guard let id = try await repository.perform(command, chosenAt: mark) else { throw KeptAway() }
        return id
    }

    /// Performs several commands as one undo step (one toast, one Edit › Undo entry),
    /// for example the same priority on several selected tasks. One command is the same
    /// as ``perform(_:action:playsCompletionFeedback:)``.
    ///
    /// Each command is stored on its own, in order. A command that fails is kept as the
    /// failure for Retry, like any write, and the others are still stored. With
    /// `dependsOnFirst`, a failed first command stores nothing, and the whole step is kept
    /// for Retry.
    ///
    /// Retry (issue #136) performs every command of the step that was not stored, with the
    /// times they carry, as an undo step of its own (``WriteFailure/Operation/performAll(_:_:dependsOnFirst:)``
    /// when there are several). It does not join the original step: that step may already
    /// be undone or redone by then (Edit › Undo on the Mac), and each step's Undo then
    /// reverts exactly the writes it made. When the first command of a dependent step
    /// failed nothing was stored, so Retry is the whole step: a parent's completion or
    /// deletion retried still cascades to its subtree.
    ///
    /// - Parameters:
    ///   - playsCompletionFeedback: Trigger the list's completion haptic once when
    ///     anything was stored (``completionFeedbackCount``).
    ///   - dependsOnFirst: The other commands follow from the first, as in a cascade over a
    ///     task's subtree (the parent first): when the first is not stored, none of the
    ///     others is performed, and Retry performs them all.
    /// - Returns: `true` when every command was stored (or there was none).
    @discardableResult
    public func perform(
        _ commands: [Command],
        action: UndoAction,
        playsCompletionFeedback: Bool = false,
        dependsOnFirst: Bool = false
    ) async -> Bool {
        await performUnits(
            dependsOnFirst ? [commands] : commands.map { [$0] }, playsCompletionFeedback: playsCompletionFeedback,
            retryAs: .commands(dependsOnFirst: dependsOnFirst)
        ) { _ in action }.storedAll
    }

    /// Performs several **units** as one undo step (one toast, one Edit › Undo entry): a
    /// bulk action on the Mac's selection (issue #194), where each unit is one selected
    /// task's change followed by what it cascades to (its subtree, the task first).
    ///
    /// - A unit whose first command is not stored is not performed further; the whole
    ///   unit is kept for Retry. A later command of a unit that fails is kept on its own.
    /// - Every other unit is still stored. Everything that failed is **one** failure
    ///   (``WriteFailure/Operation/performBatch(_:_:)``, or ``WriteFailure/Operation/perform(_:_:)``
    ///   for a single command) with one Retry, which performs it as one undo step of its own.
    ///   When some failures can be retried (a connection, a timeout) and others can't (this
    ///   client refuses the write), Retry sends the retryable ones;
    ///   ``WriteFailure/changeCount`` counts them all.
    /// - Returns: `true` when every command was stored (or there was none).
    @discardableResult
    public func perform(
        units: [[Command]],
        action: UndoAction,
        playsCompletionFeedback: Bool = false
    ) async -> Bool {
        await performUnits(units, playsCompletionFeedback: playsCompletionFeedback) { _ in action }.storedAll
    }

    /// How a failure of ``performUnits(_:playsCompletionFeedback:retryAs:action:)`` is kept,
    /// so Retry repeats the call that failed.
    enum RetryShape: Hashable, Sendable {
        /// ``perform(units:action:playsCompletionFeedback:)``: ``WriteFailure/Operation/performBatch(_:_:)``.
        case units
        /// ``perform(_:action:playsCompletionFeedback:dependsOnFirst:)``:
        /// ``WriteFailure/Operation/performAll(_:_:dependsOnFirst:)``.
        case commands(dependsOnFirst: Bool)
    }

    /// What ``performUnits(_:playsCompletionFeedback:retryAs:action:)`` stored.
    struct UnitsOutcome: Hashable, Sendable {
        /// Units whose every command was stored.
        var stored = 0
        /// Units with a command that was not stored.
        var failed = 0
        /// A cancelled call or declined confirmation stopped this and later units.
        var notTried = 0
        /// Units whose first command the repository dropped, without a failure: the task as
        /// stored no longer stood on the occurrence the screen showed
        /// (``CommandError/occurrenceMoved(_:)``, "A double tap" in the type's notes).
        var dropped = 0
        /// A restore keeps aside what the units are about: they count as dropped or not tried.
        var isKeptAway = false

        var storedAll: Bool { failed == 0 && notTried == 0 && dropped == 0 }
    }

    /// ``perform(units:action:playsCompletionFeedback:)``, counting the units.
    /// - Parameter action: What the step did, named by the indexes (in `units`) of the
    ///   units it holds: called once for the stored step and once for what is kept for
    ///   Retry, so "Completed 3 tasks" counts the tasks that were completed, and Retry's
    ///   step the ones it completes.
    /// - Parameter opened: The task the screen had open when the user acted.
    func performUnits(
        _ units: [[Command]],
        playsCompletionFeedback: Bool = false,
        retryAs: RetryShape = .units,
        on opened: OpenedTask? = nil,
        action: ([Int]) -> UndoAction
    ) async -> UnitsOutcome {
        await performUnits(
            units, unread: [], reason: nil, playsCompletionFeedback, retryAs, nil, since: choiceMark, on: opened,
            action)
    }

    /// Creates tasks as one undo step, each stored by `writer` (Ramble, issue #11): it checks
    /// for every task that the account and the workspace are still the ones the user saw. What
    /// failed is in ``failure`` like any write; the caller retries it with the same checks and
    /// dismisses that one.
    func performCreates(
        _ commands: [Command], writing writer: @escaping Writer, action: ([Int]) -> UndoAction
    ) async -> UnitsOutcome {
        await performUnits(
            commands.map { [$0] }, unread: [], reason: nil, false, .units, writer, since: restoreMark, on: nil, action)
    }

    /// ``performUnits(_:playsCompletionFeedback:retryAs:action:)`` for the units of `plan`.
    /// The changes whose subtree could not be read count as failed units, with the indexes
    /// after the others, and are kept for Retry together with what else failed.
    func performUnits(
        _ plan: SubtreePlan,
        playsCompletionFeedback: Bool = false,
        retryAs: RetryShape = .units,
        writing writer: Writer? = nil,
        since mark: RestoreMark? = nil,
        on opened: OpenedTask? = nil,
        action: ([Int]) -> UndoAction
    ) async -> UnitsOutcome {
        await performUnits(
            plan.units.map(\.commands), unread: plan.unread, reason: plan.unreadReason, playsCompletionFeedback,
            retryAs, writer, since: mark ?? choiceMark, on: opened, action)
    }

    private func performUnits(
        _ units: [[Command]],
        unread: [SubtreeChange],
        reason unreadReason: WriteFailure.Reason?,
        _ playsCompletionFeedback: Bool,
        _ retryAs: RetryShape,
        _ writer: Writer?,
        since mark: RestoreMark,
        on opened: OpenedTask?,
        _ action: ([Int]) -> UndoAction
    ) async -> UnitsOutcome {
        var outcome = UnitsOutcome(failed: unread.count)
        let all = units.enumerated().filter { !$0.element.isEmpty }
        if unread.isEmpty, all.count == 1, all[0].element.count == 1 {
            switch await performOne(
                all[0].element[0], action: action([all[0].offset]), playsCompletionFeedback: playsCompletionFeedback,
                writer: writer, since: mark, on: opened)
            {
            case .stored: outcome.stored = 1
            case .failed: outcome.failed = 1
            case .dropped: outcome.dropped = 1
            case .keptAway:
                outcome.dropped = 1
                outcome.isKeptAway = true
            }
            return outcome
        }
        let before = feedback.snapshot(units.flatMap { $0 })
        var successful: [Command] = []
        var stored: [CommandID] = []
        var storedUnits: [Int] = []
        var failures: [Failed] = []
        units: for (position, (unitIndex, unit)) in all.enumerated() {
            var unitFailed = false
            var unitDropped = false
            for (index, command) in unit.enumerated() {
                do {
                    stored.append(try await store(command, with: writer, chosenAt: mark, on: opened))
                    successful.append(command)
                    if storedUnits.last != unitIndex { storedUnits.append(unitIndex) }
                    clearFailure(ifPerformed: command)
                } catch is CancellationError, SharedDisclosureError.declined {
                    outcome.notTried = all.count - position
                    break units
                } catch is KeptAway {
                    // The Retry goes as a whole, as when ``isOutOfReach(_:)`` finds it. What was
                    // stored before stays.
                    occurrences[command.id] = nil
                    outcome.notTried = all.count - position
                    outcome.isKeptAway = true
                    break units
                } catch CommandError.occurrenceMoved {
                    // Dropped, not failed: nothing for Retry. Without its first command
                    // the unit's cascade does not follow.
                    occurrences[command.id] = nil
                    if index == 0 {
                        unitDropped = true
                        break
                    }
                } catch {
                    unitFailed = true
                    let reason = Self.reason(for: error)
                    if index == 0 {
                        failures.append(Failed(unit: unitIndex, commands: unit, reason: reason, isWholeUnit: true))
                        break
                    }
                    failures.append(Failed(unit: unitIndex, commands: [command], reason: reason, isWholeUnit: false))
                }
            }
            if unitDropped {
                outcome.dropped += 1
            } else if unitFailed {
                outcome.failed += 1
            } else {
                outcome.stored += 1
            }
        }
        if outcome.isKeptAway {
            // The step's text can name what is kept aside.
            guard !action(storedUnits).namesItem else { return outcome }
        } else if unread.isEmpty {
            if let failed = Self.failure(for: failures, retryAs: retryAs, action: action) {
                fail(failed, since: mark, on: opened)
            }
        } else {
            let retryable = failures.filter(\.reason.isRetryable)
            let kept = retryable.map(\.unit) + unread.indices.map { units.count + $0 }
            fail(
                WriteFailure(
                    reason: unreadReason ?? .storage,
                    operation: .subtrees(unread, units: retryable.map(\.commands), action(kept)),
                    changeCount: failures.reduce(unread.count) { $0 + $1.commands.count }),
                since: mark, on: opened)
        }
        guard let first = stored.first else { return outcome }
        if stored.count > 1 { groups[first] = stored }
        if playsCompletionFeedback { completionFeedbackCount += 1 }
        let result = action(storedUnits)
        feedback.stored(result, successful, before: before)
        await offer(first, result)
        return outcome
    }

    /// Commands of one unit that were not stored, and why.
    private struct Failed {
        var unit: Int
        var commands: [Command]
        var reason: WriteFailure.Reason
        /// The unit's first command failed, so none of it was tried.
        var isWholeUnit: Bool
    }

    /// One failure for everything of one step that was not stored: a single command as
    /// ``WriteFailure/Operation/perform(_:_:)``, more as a batch that keeps the retryable
    /// ones when there are any.
    private static func failure(
        for failures: [Failed], retryAs: RetryShape, action: ([Int]) -> UndoAction
    ) -> WriteFailure? {
        guard !failures.isEmpty else { return nil }
        let retryable = failures.filter(\.reason.isRetryable)
        let kept = retryable.isEmpty ? failures : retryable
        var units: [Int] = []
        for failed in kept where !units.contains(failed.unit) { units.append(failed.unit) }
        let changeCount = failures.reduce(0) { $0 + $1.commands.count }
        if failures.count == 1, kept[0].commands.count == 1 {
            return WriteFailure(reason: kept[0].reason, operation: .perform(kept[0].commands[0], action(units)))
        }
        let operation: WriteFailure.Operation
        switch retryAs {
        case .units:
            operation = .performBatch(kept.map(\.commands), action(units))
        case let .commands(dependsOnFirst):
            // A dependent step has one unit: when its first command failed, nothing was
            // stored and Retry is the whole step.
            operation = .performAll(
                kept.flatMap(\.commands), action(units), dependsOnFirst: dependsOnFirst && kept[0].isWholeUnit)
        }
        return WriteFailure(reason: kept[0].reason, operation: operation, changeCount: changeCount)
    }

    /// Completes an open task with its open subtasks (``complete(_:at:playsFeedback:)``)
    /// or reopens a completed one (only that task). Does nothing while a completion,
    /// reopening or skip of the task is still being stored ("A double tap" in the type's
    /// notes).
    /// - Parameters:
    ///   - task: The task as the screen showed it.
    ///   - playsFeedback: Trigger the list's completion haptic
    ///     (``completionFeedbackCount``). Detail screens keep the checkmark on screen,
    ///     which plays its own.
    /// - Returns: `true` when the change was stored; `false` also when it was dropped.
    @discardableResult
    public func toggleCompletion(
        of task: TaskItem, playsFeedback: Bool, onCompleted: ((Set<TaskID>) -> Void)? = nil
    ) async -> Bool {
        if task.isCompleted {
            guard let command = Command.uncomplete(task) else { return false }
            return await exclusively(task.id) { await perform(command, action: .reopened(title: task.title)) }
        }
        let stored = await complete(task, at: now(), playsFeedback: playsFeedback, onCompleted: onCompleted)
        if stored { await onCompletedFromList?(task) }
        return stored
    }

    /// Completes `task` at `date` and, unless the account keeps open subtasks
    /// (``Repository/keepsOpenSubtasks()``), every open subtask at any depth with the same
    /// time (issue #136, ``SubtreeCompletion``). One undo step with the task's completion
    /// toast; Undo reopens exactly the tasks this completion wrote. Never asks. The toast
    /// of a repeating task names the occurrence and the next one, and completions in a
    /// row share one toast (see the type's notes).
    ///
    /// Nothing is written, and no failure kept, while a completion, reopening or skip of
    /// the task is still being stored, or when the task as stored is already completed or
    /// a repeating task stands on another occurrence than `task`, also when only the
    /// repository finds that, as with two windows at once ("A double tap" in the type's
    /// notes).
    /// - Parameters:
    ///   - task: The task as the screen showed it.
    ///   - opened: The task the screen had open when the user acted.
    /// - Returns: `true` when every completion was stored; `false` also when it was dropped.
    @discardableResult
    public func complete(
        _ task: TaskItem, at date: Date, playsFeedback: Bool = false, on opened: OpenedTask? = nil,
        onCompleted: ((Set<TaskID>) -> Void)? = nil
    ) async -> Bool {
        await exclusively(task.id) {
            guard await standsAsShown(task, completing: true) else { return false }
            return await perform(
                .complete(task, at: date), action: .completed(title: task.title),
                playsCompletionFeedback: playsFeedback, on: opened
            ) { commands in onCompleted?(Set(commands.map(\.taskID))) }
        }
    }

    /// Runs `change`, a completion, reopening or skip of the task `id`, unless one of them
    /// is still being stored: then returns `false` at once, without a failure (C-3). The
    /// task's ID is taken before the first suspension, so a second call that comes in
    /// while the first one waits for the store or the server finds it.
    private func exclusively(_ id: TaskID, _ change: @MainActor () async -> Bool) async -> Bool {
        guard changingCompletion.insert(id).inserted else { return false }
        defer { changingCompletion.remove(id) }
        return await change()
    }

    /// `false` when the task as stored no longer stands where `shown`, the task as the
    /// screen showed it, did: completed meanwhile (when `completing`), or a repeating
    /// task on another occurrence or ended. A completion or skip made from `shown` is then
    /// dropped (C-3): the change it asked for was made, here or elsewhere, and the screen
    /// will show it. Acting on the stored task instead would complete or skip an
    /// occurrence the user never saw. A task that is gone, deleted or can't be read is
    /// left to the write, which reports that.
    private func standsAsShown(_ shown: TaskItem, completing: Bool) async -> Bool {
        guard let stored = try? await repository.currentTask(shown.id), !stored.isDeleted else { return true }
        if completing, stored.isCompleted { return false }
        return stored.standsOnOccurrence(of: shown)
    }

    /// Performs a change of a task and, with it, of its subtree as stored now, as one undo
    /// step that depends on the task's own change
    /// (``perform(_:action:playsCompletionFeedback:dependsOnFirst:)``).
    ///
    /// When the subtree cannot be read, nothing is written, and the change is kept for
    /// Retry, which reads it again (``WriteFailure/Operation/subtrees(_:units:_:)``).
    /// - Parameters:
    ///   - opened: The task the screen had open when the user acted.
    ///   - onStored: Called with the commands when every one was stored.
    ///   - writer: Stores the commands; `nil` for the usual way.
    /// - Returns: `true` when every command was stored (or there was none).
    @discardableResult
    func perform(
        _ change: SubtreeChange,
        action: UndoAction,
        playsCompletionFeedback: Bool = false,
        on opened: OpenedTask? = nil,
        onStored: (([Command]) -> Void)? = nil,
        writing writer: Writer? = nil,
        since mark: RestoreMark? = nil
    ) async -> Bool {
        let mark = mark ?? choiceMark
        let plan = await SubtreePlan.read([change], from: repository)
        guard plan.cancelled == 0 else { return false }
        let commands = plan.units.flatMap(\.commands)
        if case let .complete(task, _) = change, let occurrence = task.currentOccurrence, let first = commands.first {
            occurrences[first.id] = CompletedOccurrence(seriesID: task.id, date: occurrence)
        }
        let outcome = await performUnits(
            plan, playsCompletionFeedback: playsCompletionFeedback, retryAs: .commands(dependsOnFirst: true),
            writing: writer, since: mark, on: opened
        ) { _ in action }
        if outcome.storedAll {
            // Made after all: Retry would make the same change twice.
            if case let .subtrees(failed, units, _) = failure?.operation, units.isEmpty,
                failed.map(\.task.id) == [change.task.id]
            {
                failure = nil
            }
            onStored?(commands)
        }
        return outcome.storedAll
    }

    /// Skips the current occurrence of a repeating task through the server (issue #221,
    /// ``Repository/actOnOccurrence(_:)``) and offers to undo it ("Skipped: …"). Needs a
    /// connection; a failure is kept for Retry like any write.
    ///
    /// Like a completion, it is dropped while a completion, reopening or skip of the task is
    /// still being stored, or when the task as stored stands on another occurrence than
    /// `task` ("A double tap" in the type's notes).
    /// - Parameters:
    ///   - task: The task as the screen showed it.
    ///   - opened: The task the screen had open when the user acted.
    /// - Returns: `true` when the server stored it; `false` also for a task without a
    ///   current occurrence (``TaskItem/canActOnOccurrence``), and when it was dropped.
    @discardableResult
    public func skip(_ task: TaskItem, on opened: OpenedTask? = nil) async -> Bool {
        guard let action = OccurrenceAction.skip(task, at: now()) else { return false }
        return await exclusively(task.id) {
            guard await standsAsShown(task, completing: false) else { return false }
            guard let opened else { return await act(action, action: .skipped(title: task.title)) }
            return await act(action, action: .skipped(title: task.title), since: opened.mark, on: opened) {
                [repository] in
                try await repository.actOnOccurrence(action, on: opened)
            }
        }
    }

    /// Sends an occurrence action and offers to undo it, like
    /// ``perform(_:action:playsCompletionFeedback:)``. One the repository drops
    /// (``CommandError/occurrenceMoved(_:)``) keeps no failure either.
    @discardableResult
    public func act(_ occurrence: OccurrenceAction, action: UndoAction) async -> Bool {
        await act(occurrence, action: action, since: restoreMark) { [repository] in
            try await repository.actOnOccurrence(occurrence)
        }
    }

    /// - Parameter send: Sends `occurrence`; `nil` when a restore keeps its series aside.
    private func act(
        _ occurrence: OccurrenceAction, action: UndoAction, since mark: RestoreMark, on opened: OpenedTask? = nil,
        send: @MainActor () async throws -> CommandID?
    ) async -> Bool {
        do {
            guard let id = try await send() else { return false }
            if case let .occurrence(failed, _) = failure?.operation, failed.id == occurrence.id {
                failure = nil
            }
            await offer(id, action)
            return true
        } catch is CancellationError, SharedDisclosureError.declined {
            return false
        } catch CommandError.occurrenceMoved {
            return false
        } catch {
            fail(
                WriteFailure(reason: Self.reason(for: error), operation: .occurrence(occurrence, action)), since: mark,
                on: opened)
            return false
        }
    }

    /// Undoes the latest offered command, even after its toast expires.
    public func undo() async {
        guard let latestUndo else { return }
        await undo(latestUndo.id, action: latestUndo.action, isRedo: false)
    }

    /// Undoes the command with `commandID`, whether or not it is the toast's. Undoing
    /// the ID that an earlier call returned redoes the original command
    /// (``Repository/undo(_:)``). A failure is kept for Retry, like any write.
    ///
    /// - Parameters:
    ///   - commandID: The command to revert.
    ///   - action: What the original command did, for the failure banner.
    ///   - isRedo: `true` when this reverts an undo (Edit › Redo on the Mac).
    /// - Returns: The ID of the inverse command, which reverts this revert; `nil` when
    ///   it failed or the command was already undone.
    @discardableResult
    public func revert(_ commandID: CommandID, action: UndoAction, isRedo: Bool = false) async -> CommandID? {
        await undo(commandID, action: action, isRedo: isRedo)
    }

    /// Retries the failed write, undo or redo, with the same command.
    public func retry() async {
        guard let failure = takeFailure() else { return }
        await retry(failure)
    }

    /// Takes the failure off its offer. What is in it isn't stored yet.
    private func takeFailure() -> WriteFailure? {
        guard let failure, failure.canRetry else { return nil }
        withdrawnFailure = failure
        self.failure = nil
        return failure
    }

    private func retry(_ failure: WriteFailure) async {
        do {
            // The change is from before a restore that keeps its task or project aside.
            guard try await !isOutOfReach(failure) else { return }
        } catch {
            // It can't be told now, so nothing is written and the change stays on offer.
            if self.failure == nil { self.failure = failure }
            withdrawnFailure = nil
            return
        }
        var isKeptAway = false
        // Every write checks that again in its own transaction. A change that fails once more is
        // still the earlier one.
        let (mark, opened) = (failure.mark, failure.opened)
        let again: Writer = { [self] in try await store($0, againSince: mark, madeOn: opened) }
        switch failure.operation {
        case let .perform(command, action):
            isKeptAway =
                await performOne(command, action: action, writer: again, since: mark, on: opened) == .keptAway
        case let .performBatch(units, action):
            _ = await performUnits(
                units, unread: [], reason: nil, false, .units, again, since: mark, on: opened
            ) { _ in action }
        case let .occurrence(occurrence, action):
            _ = await act(occurrence, action: action, since: mark, on: opened) { [repository] in
                try await repository.actOnOccurrenceUnlessKeptAway(occurrence, since: mark, on: opened)
            }
        case let .performAll(commands, action, dependsOnFirst):
            _ = await performUnits(
                dependsOnFirst ? [commands] : commands.map { [$0] }, unread: [], reason: nil, false,
                .commands(dependsOnFirst: dependsOnFirst), again, since: mark, on: opened
            ) { _ in action }
        case let .subtrees(changes, units, action):
            if units.isEmpty, changes.count == 1 {
                await perform(changes[0], action: action, on: opened, writing: again, since: mark)
            } else {
                await retry(changes, units: units, action: action, writing: again, since: mark)
            }
        case let .undo(commandID, action):
            await undo(commandID, action: action, isRedo: false)
        case let .redo(commandID, action):
            await undo(commandID, action: action, isRedo: true)
        }
        if !isKeptAway { withdrawnFailure = nil }
        // A new failure can come after ``followReach()`` heard of a restore.
        try? await dropFailureOutOfReach()
    }

    private func retry(
        _ changes: [SubtreeChange], units: [[Command]], action: UndoAction, writing writer: @escaping Writer,
        since mark: RestoreMark
    ) async {
        let plan = await SubtreePlan.read(changes, from: repository)
        _ = await performUnits(
            units + plan.units.map(\.commands), unread: plan.unread, reason: plan.unreadReason, false, .units, writer,
            since: mark, on: nil
        ) { _ in action }
    }

    /// Like ``retry()``, but returns at once: the failure is cleared before this
    /// returns, so the alert that offered Retry can close without coming back, and the
    /// command runs in a task. A new failure shows again as ``failure``.
    public func startRetry() {
        guard let failure = takeFailure() else { return }
        Task { await retry(failure) }
    }

    /// Hides the failure banner. The failed change is not stored.
    public func dismissFailure() {
        failure = nil
    }

    /// Hides the toast, or what the latest undo took back. The command stays as it is.
    public func dismissToast() {
        dismissTask?.cancel()
        dismissTask = nil
        toast = nil
        undone = nil
    }

    /// Quick Add's save was undone or redone after ``undone``: Redo no longer does that one.
    public func dismissUndone() {
        if undone != nil { dismissToast() }
    }

    /// Another kind of action, such as Quick Add, has taken over the visible Undo button.
    public func dismissLatestUndo() {
        latestUndo = nil
        dismissToast()
    }

    /// Withdraws the newest step still on offer whose action `matches`, because what it
    /// would undo was put right another way (a deleted item restored from the Trash,
    /// issue #393). The visible Undo goes when it is that step, and ``onWithdraw`` tells
    /// the shell to take the step off its undo stack, wherever it is in it. Nothing is
    /// undone, and older steps that match stay.
    /// - Returns: The ID of the withdrawn step; `nil` when no step matches.
    @discardableResult
    public func withdrawUndo(where matches: (UndoAction) -> Bool) -> CommandID? {
        guard let step = steps.last(where: { $0.current == $0.id && matches($0.action) }) else { return nil }
        withdraw(step)
        return step.id
    }

    /// Withdraws every step, and drops a failed write, that is about something this account can't
    /// reach any more or that a server restore keeps aside (issue #81). Now, and after every
    /// change of that, until the calling task is cancelled. Each window follows for itself, and
    /// whether the notice of the restore was dismissed makes no difference.
    public func followReach() async {
        for await _ in repository.undoReachChanges() {
            while !Task.isCancelled {
                do {
                    try await withdrawOutOfReach(among: Set(steps.flatMap { members(of: $0.current) }))
                    try await dropFailureOutOfReach()
                    restoreMark = try await repository.restoreMark()
                    break
                } catch {
                    // The names would stay until the next change.
                    do { try await sleep(.seconds(1)) } catch { return }
                }
            }
        }
    }

    // MARK: - Private

    private func withdraw(_ step: Step) {
        steps.removeAll { $0.id == step.id }
        if completionRun?.id == step.id { completionRun = nil }
        endOffer(of: step.current)
        switch failure?.operation {
        case let .undo(failed, _), let .redo(failed, _):
            if failed == step.current { failure = nil }
        case .perform, .performBatch, .performAll, .subtrees, .occurrence, nil:
            break
        }
        onWithdraw?(step.id)
    }

    /// The commands that reverting `id` reverts.
    private func members(of id: CommandID) -> [CommandID] { groups[id] ?? [id] }

    /// Withdraws the steps out of reach whose commands are all in `asked`: any other one changed
    /// while the repository was asked, and is checked for itself (``checkReach(of:)``).
    ///
    /// A step of several commands goes with the first one out of reach when its text names an
    /// item. One like "Completed 3 tasks" stays while anything of it can be undone.
    private func withdrawOutOfReach(among asked: Set<CommandID>) async throws {
        guard !asked.isEmpty else { return }
        let gone = try await repository.undosOutOfReach(among: asked)
        guard !gone.isEmpty else { return }
        for step in steps {
            let commands = Set(members(of: step.current))
            guard commands.isSubset(of: asked), !commands.isDisjoint(with: gone) else { continue }
            if step.action.namesItem || commands.isSubset(of: gone) { withdraw(step) }
        }
    }

    /// Checks the step that was just offered, undone or redone: a restore may have been applied
    /// while its command ran, before ``followReach()`` could find it.
    private func checkReach(of id: CommandID) {
        let commands = Set(members(of: id))
        Task { [weak self] in try? await self?.withdrawOutOfReach(among: commands) }
    }

    private func dropFailureOutOfReach() async throws {
        // A move that stopped halfway can't be retried. That the task may be in both projects still
        // has to be said, and the text names neither.
        guard let failure, failure.reason != .incompleteMove, try await isOutOfReach(failure),
            self.failure?.id == failure.id
        else { return }
        withdrawnFailure = failure
        self.failure = nil
    }

    /// Whether a restore keeps aside what Retry would write to, or another owner has it since the
    /// change. For several tasks one is enough: the text of the step they become again can name it.
    private func isOutOfReach(_ failure: WriteFailure) async throws -> Bool {
        let targets = failure.targets
        if !targets.tasks.isEmpty,
            try await repository.isKeptAway(
                tasks: targets.tasks, projects: targets.projects, since: failure.mark)
        {
            return true
        }
        // The project of the open task it was made on can also have come back since, in place of
        // another owner's, or have got another owner.
        guard let opened = failure.opened else { return false }
        return try await repository.openedTask(opened.id).withheldKeys != opened.withheldKeys
    }

    /// Clears the failure once `command` was stored: the failed write it names was made
    /// after all. A failure of several commands goes with the last of them.
    private func clearFailure(ifPerformed command: Command) {
        switch failure?.operation {
        case let .perform(failed, _):
            if failed.id == command.id { failure = nil }
        case let .performAll(failed, _, _):
            if failed.last?.id == command.id { failure = nil }
        case let .performBatch(units, _):
            if units.last?.last?.id == command.id { failure = nil }
        case .subtrees, .occurrence, .undo, .redo, nil:
            break
        }
    }

    @discardableResult
    private func undo(_ commandID: CommandID, action: UndoAction, isRedo: Bool) async -> CommandID? {
        guard reversing.insert(commandID).inserted else { return nil }
        defer { reversing.remove(commandID) }
        let previousUndo = latestUndo
        let inverseID = await reverse(commandID, action: action, isRedo: isRedo)
        if let inverseID {
            if let index = steps.firstIndex(where: { $0.current == commandID }) {
                steps[index].current = inverseID
            } else {
                // Withdrawn while the command ran. What shows it again below is checked again.
                steps.append(Step(id: commandID, action: action, current: inverseID))
            }
            if isRedo {
                if latestUndo == previousUndo { show(UndoToast(id: inverseID, action: action)) }
            } else if latestUndo == nil {
                showUndone(UndoToast(id: inverseID, action: action))
            }
            feedback.reversed(action, isRedo: isRedo)
            onRevert?(action, isRedo)
            checkReach(of: inverseID)
        }
        return inverseID
    }

    private func reverse(_ commandID: CommandID, action: UndoAction, isRedo: Bool) async -> CommandID? {
        if let members = groups[commandID] {
            return await undoGroup(commandID, members: members, action: action, isRedo: isRedo)
        }
        do {
            let inverseID = try await repository.undo(commandID)
            switch failure?.operation {
            case let .undo(failed, _), let .redo(failed, _):
                if failed == commandID { failure = nil }
            case .perform, .performBatch, .performAll, .subtrees, .occurrence, nil:
                break
            }
            endOffer(of: commandID)
            return inverseID
        } catch is CancellationError, SharedDisclosureError.declined {
            return nil
        } catch CommandError.alreadyUndone {
            endOffer(of: commandID)
            return nil
        } catch {
            let operation: WriteFailure.Operation = isRedo ? .redo(commandID, action) : .undo(commandID, action)
            failure = WriteFailure(reason: Self.reason(for: error), operation: operation)
            endOffer(of: commandID)
            return nil
        }
    }

    /// Undoes every command of a group, last first. When all are undone, the inverse
    /// commands become the group that redoes them, named by the first one's ID.
    ///
    /// Commands that were already undone are skipped. When some fail, the group keeps
    /// only those, the failure is kept for Retry (which undoes the rest), and `nil` is
    /// returned, so no redo is offered: the commands that were undone stay undone.
    private func undoGroup(
        _ groupID: CommandID,
        members: [CommandID],
        action: UndoAction,
        isRedo: Bool
    ) async -> CommandID? {
        var inverses: [CommandID] = []
        var remaining: [CommandID] = []
        var firstError: (any Error)?
        for member in members.reversed() {
            do {
                inverses.append(try await repository.undo(member))
            } catch is CancellationError, SharedDisclosureError.declined {
                remaining.append(member)
            } catch CommandError.alreadyUndone {
                continue
            } catch {
                remaining.append(member)
                if firstError == nil { firstError = error }
            }
        }
        guard remaining.isEmpty else {
            groups[groupID] = remaining.reversed()
            if let firstError {
                let operation: WriteFailure.Operation = isRedo ? .redo(groupID, action) : .undo(groupID, action)
                failure = WriteFailure(reason: Self.reason(for: firstError), operation: operation)
                endOffer(of: groupID)
            }
            return nil
        }
        groups[groupID] = nil
        endOffer(of: groupID)
        switch failure?.operation {
        case let .undo(failed, _), let .redo(failed, _):
            if failed == groupID { failure = nil }
        case .perform, .performBatch, .performAll, .subtrees, .occurrence, nil:
            break
        }
        inverses.reverse()
        guard let inverseID = inverses.first else { return nil }
        if inverses.count > 1 { groups[inverseID] = inverses }
        return inverseID
    }

    /// Performs a structure change (issue #320) and offers Undo for it, like a task
    /// command. Unlike a task command, a refusal is not kept for Retry: it comes from the
    /// stored rows or the user's role (``StructureError``) and is shown where the change
    /// was asked for.
    /// - Parameter project: The project as it was when the user began the change. When another owner has it
    ///   by now, nothing is written, and it ends as ``SharedDisclosureError/changed`` (issue #81).
    /// - Returns: `nil` when the change was stored, else the error that stopped it.
    @discardableResult
    public func perform(
        _ command: StructureCommand, enteredFor project: ShownProject? = nil, action: UndoAction
    ) async -> (any Error)? {
        do {
            let id: CommandID
            if let project {
                guard let stored = try await repository.perform(command, enteredFor: project.id, at: project.listedAt)
                else { return SharedDisclosureError.changed }
                id = stored
            } else {
                id = try await repository.perform(command)
            }
            await offer(id, action)
            return nil
        } catch {
            return error
        }
    }

    /// Performs a task command and then a structure change as **one** undo step (one
    /// toast, one Edit › Undo entry): a task dropped at a line in another day of
    /// Upcoming gets the day and its place in the day order (issue #390; upstream "a
    /// line in another day … writes the date and the place in one batch, with one
    /// Undo"). Undo reverts the structure change, then the task's.
    ///
    /// A failed task command stores nothing and is kept for Retry like any write (Retry
    /// then stores the task's change alone). A structure change that is refused or has
    /// nothing to write (the place already agrees) leaves the task's change as the step.
    /// - Returns: `true` when the task command was stored.
    @discardableResult
    public func perform(_ command: Command, then structure: StructureCommand, action: UndoAction) async -> Bool {
        let mark = restoreMark
        let before = feedback.snapshot([command])
        let first: CommandID
        do {
            first = try await repository.perform(command)
            clearFailure(ifPerformed: command)
        } catch is CancellationError, SharedDisclosureError.declined {
            return false
        } catch {
            fail(WriteFailure(reason: Self.reason(for: error), operation: .perform(command, action)), since: mark)
            return false
        }
        if let second = try? await repository.perform(structure) { groups[first] = [first, second] }
        feedback.stored(action, [command], before: before)
        await offer(first, action)
        return true
    }

    /// Performs task commands and then the places of several tasks in the day order as
    /// **one** undo step: several selected tasks dropped at a line of Today or Upcoming
    /// (``perform(_:then:action:)`` for one). `commands` is empty when they only change
    /// places.
    ///
    /// Commands that fail are one failure with one Retry, which stores them alone. A place
    /// that already agrees or is refused is left out. The place of a task whose command
    /// was not stored is not written either.
    /// - Returns: `true` when every command was stored and, without commands, no place
    ///   failed for another reason than that it already agrees.
    @discardableResult
    func perform(_ commands: [Command], placing places: [StructureCommand], action: UndoAction) async -> Bool {
        let mark = restoreMark
        let before = feedback.snapshot(commands)
        var successful: [Command] = []
        var stored: [CommandID] = []
        var failures: [Failed] = []
        for (index, command) in commands.enumerated() {
            do {
                stored.append(try await store(command))
                successful.append(command)
                clearFailure(ifPerformed: command)
            } catch is CancellationError, SharedDisclosureError.declined {
                break
            } catch {
                failures.append(
                    Failed(unit: index, commands: [command], reason: Self.reason(for: error), isWholeUnit: true))
            }
        }
        if let failed = Self.failure(for: failures, retryAs: .units, action: { _ in action }) {
            fail(failed, since: mark)
        }
        let unplanned = Set(commands.map(\.taskID)).subtracting(successful.map(\.taskID))
        var placesFailed = false
        for place in places {
            if case let .placeInDayOrder(id, _, _, _, _) = place.intent, unplanned.contains(id) { continue }
            do {
                stored.append(try await repository.perform(place))
            } catch {
                if (error as? StructureError) != .cannotMove { placesFailed = true }
            }
        }
        if let first = stored.first {
            if stored.count > 1 { groups[first] = stored }
            if !successful.isEmpty { feedback.stored(action, successful, before: before) }
            await offer(first, action)
        }
        return commands.isEmpty ? !placesFailed : successful.count == commands.count
    }

    /// Offers Undo for a stored step: the toast, and ``onPerform``. A completion of a
    /// repeating task gets its dates first, and a completion that follows another closely
    /// joins it (see the type's notes).
    private func offer(_ id: CommandID, _ action: UndoAction) async {
        let action = await namingOccurrence(action, of: id)
        let step = joiningCompletionRun(id, action) ?? UndoToast(id: id, action: action)
        steps.removeAll { $0.id == step.id }
        steps.append(Step(id: step.id, action: step.action, current: step.id))
        show(step)
        onPerform?(step)
        checkReach(of: step.id)
    }

    /// `action` with the completed occurrence and the next one, for the completion of a
    /// repeating task (``complete(_:at:playsFeedback:)``); `action` itself for anything
    /// else, and when the series can't be read or has not moved on.
    private func namingOccurrence(_ action: UndoAction, of id: CommandID) async -> UndoAction {
        guard case let .completed(title) = action, let occurrence = occurrences.removeValue(forKey: id)
        else { return action }
        guard let series = try? await repository.currentTask(occurrence.seriesID) else { return action }
        if series.isCompleted {
            return .completedOccurrence(RepeatCompletion(title: title, date: occurrence.date, next: nil))
        }
        guard let next = series.currentOccurrence, next > occurrence.date else { return action }
        return .completedOccurrence(RepeatCompletion(title: title, date: occurrence.date, next: next))
    }

    /// The step that holds the completions in a row including this one, when `action` is a
    /// completion that joins the run; `nil` when the step stands on its own (it then starts
    /// a run, or ends the current one).
    private func joiningCompletionRun(_ id: CommandID, _ action: UndoAction) -> UndoToast? {
        guard action.isSingleCompletion, coalescingWindow > .zero else {
            completionRun = nil
            return nil
        }
        let time = now()
        guard let run = completionRun, run.id != id, run.id == latestUndo?.id, toast?.id == run.id,
            !reversing.contains(run.id), time >= run.latest,
            Duration.seconds(time.timeIntervalSince(run.latest)) <= coalescingWindow
        else {
            completionRun = CompletionRun(id: id, count: 1, latest: time)
            return nil
        }
        groups[run.id] = (groups[run.id] ?? [run.id]) + (groups.removeValue(forKey: id) ?? [id])
        completionRun = CompletionRun(id: run.id, count: run.count + 1, latest: time)
        return UndoToast(id: run.id, action: .completedTasks(count: run.count + 1), mergesPrevious: true)
    }

    private func show(_ newToast: UndoToast) {
        latestUndo = newToast
        toast = newToast
        undone = nil
        startTimeout(of: newToast.id)
    }

    private func showUndone(_ step: UndoToast) {
        undone = step
        startTimeout(of: step.id)
    }

    /// The Undo or Redo on offer for `id` ends: it ran, failed or was withdrawn.
    private func endOffer(of id: CommandID) {
        if latestUndo?.id == id || undone?.id == id { dismissLatestUndo() }
    }

    private func startTimeout(of id: CommandID) {
        dismissTask?.cancel()
        let duration = toastDuration
        let sleep = sleep
        dismissTask = Task { [weak self] in
            // Re-checks after each interval, so turning VoiceOver off later still
            // lets the toast go.
            while true {
                do { try await sleep(duration) } catch { return }
                guard let self, (self.toast ?? self.undone)?.id == id else { return }
                if self.autoDismissesToast {
                    self.toast = nil
                    self.undone = nil
                    return
                }
            }
        }
    }

    private static func reason(for error: any Error) -> WriteFailure.Reason {
        WriteFailure.Reason(error)
    }
}

extension TaskItem {
    /// `true` unless `shown`, this task as a screen showed it, stood on an occurrence of a
    /// repeating task that this value no longer stands on: completed or skipped since, or
    /// moved on or ended elsewhere. A tap made on `shown` acts on that occurrence or not at
    /// all, never on the next one (C-3).
    func standsOnOccurrence(of shown: TaskItem) -> Bool {
        shown.currentOccurrence == nil || currentOccurrence == shown.currentOccurrence
    }
}
