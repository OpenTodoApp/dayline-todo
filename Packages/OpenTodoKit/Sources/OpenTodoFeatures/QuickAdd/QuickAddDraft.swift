import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Where Quick Add was opened, which decides where a task lands unless the user picks
/// something else (docs/design.md, "Capture"): the open project, Today (due today),
/// an Upcoming day (due that day), otherwise the Inbox.
public enum QuickAddContext: Hashable, Sendable, Codable {
    /// No project, no due date: the task lands in the Inbox.
    case inbox
    /// No project, due today (all-day): the task lands in Today.
    case today
    /// No project, due on this day (all-day): for a day in Upcoming.
    case day(CalendarDay)
    /// The task lands in this project, without a due date.
    case project(ProjectID)

    /// The context of a screen: the innermost project on the navigation path, else
    /// Today for the Today destination, else the Inbox (Inbox, Projects, Search).
    public init(destination: Destination, path: [ListRoute]) {
        for route in path.reversed() {
            if case let .project(id) = route {
                self = .project(id)
                return
            }
        }
        self = destination == .today ? .today : .inbox
    }

    /// The project a new task in this context starts with.
    public var initialProjectID: ProjectID? {
        if case let .project(id) = self { return id }
        return nil
    }

    /// The due date a new task in this context starts with, on `today`.
    public func initialDue(today: CalendarDay) -> Due? {
        switch self {
        case .today: .allDay(today)
        case let .day(day): .allDay(day)
        case .inbox, .project: nil
        }
    }
}

/// What a stored draft can't tell from its line about the `#words` in it (issue #81). Only where they are.
struct QuickAddTypedNames: Hashable, Sendable, Codable {
    /// The name that gave the draft its project, and each project of this device that was typed in front of it since.
    /// If none gave it one, every project of a line that names several. Nobody has said which one counts. So in a form
    /// that is opened again they hold the task back until somebody does, or the user names a project again.
    var open: [Range<Int>] = []
    /// The names that the user picked from the suggestions. They count beside another one, also if they are open.
    var picked: [Range<Int>] = []
}

/// The task being captured, as Quick Add keeps it while the user types and as it is
/// stored so it survives the app being terminated.
///
/// It keeps the IDs of the task and of its `create` command from the first keystroke
/// until it is saved or discarded, so retrying a failed save sends the same command
/// (docs/architecture.md, "Data flow": IDs are generated once and stay stable).
public struct QuickAddDraft: Hashable, Sendable, Codable {
    /// Where capture started.
    public var context: QuickAddContext
    public var title: String {
        didSet { if title != oldValue { heldProject = nil } }
    }
    /// `nil`: no project.
    public var projectID: ProjectID? {
        didSet { if projectID != QuickAddModel.untoldProject { heldProject = nil } }
    }
    /// A section belongs to exactly one project. A different target never inherits it.
    public var initialSection: ProjectSection?
    public var section: ProjectSection? {
        guard initialSection?.projectID == projectID else { return nil }
        return initialSection
    }
    /// The workspace the draft was begun in, as it was then (issue #59): the task is saved
    /// there or not at all. Kept with its name, to say where the draft belongs once the
    /// account has left the workspace. `nil` while nothing is typed, before the account's
    /// workspaces are known, without a ``WorkspaceScopedRepository``, and in drafts stored
    /// before this existed; ``QuickAddModel`` fills it in.
    public var workspace: Workspace?
    /// `nil`: no due date.
    public var due: Due?
    public var deadline: CalendarDay?
    /// Listed under This Evening in Today: the When chip's This Evening (issue #121). A
    /// context never starts with it, so `true` is an edit.
    public var evening: Bool
    /// `start`: Someday from the When chip (issue #121), else `nil`. A context never
    /// starts with one, so a value is an edit.
    public var start: StartValue?
    /// 1 (highest) to 4 (no priority, the default).
    public var priority: Int
    /// The repeat rule (issue #312), canonical (``RepeatRule/canonical``) or as the
    /// server's parse route wrote it; `nil` for none. A context never starts with one, so
    /// a value is an edit. Saved only with a due date (``taskDraft``).
    public var recurrence: String?
    /// The labels the line's `@name` words name, in the order typed. A context never
    /// starts with one, so a label is an edit.
    public var labelIDs: [LabelID]
    /// The project the context started with; a different ``projectID`` is an edit.
    public var initialProjectID: ProjectID?
    /// The due date the context started with; a different ``due`` is an edit.
    public var initialDue: Due?
    /// What a server restore had kept aside when the draft got its ``projectID`` (issue #81): the
    /// ID can be another owner's project since. `nil` when that is not known, which counts as
    /// before every restore, as in drafts stored before this existed.
    var projectMark: RestoreMark?
    /// The same for ``initialProjectID``.
    var initialProjectMark: RestoreMark?
    /// The same for the `#words` of ``title``, of the oldest one: the line can be stored before it is read, and
    /// opened after a restore. `nil` without any, when it is not known, and in drafts stored before this existed.
    var typedMark: RestoreMark?
    /// Which projects the window listed when the `#words` of ``title`` were typed, of the oldest one, as a hash of
    /// their IDs (``ListedProjects/fingerprint``). It tells whether a project that has the name when the draft is
    /// opened can have come since. `nil` without any `#word`, when it is not known, and in drafts stored before
    /// this existed.
    var typedAmong: UInt64?
    /// Which `#words` of ``title`` nobody has read together, and which ones the user picked. `nil` without any `#word`,
    /// and in drafts stored before this existed. Every other word in front of the one that such a draft shows can have
    /// been typed since, so it counts as open (``QuickAddModel/resumeTyping()``).
    var typedNames: QuickAddTypedNames?
    /// Whether every project that words gave the draft was one this device had when they were typed (issue #81).
    /// `false` only in a draft from the store that doesn't say so: earlier versions also took one that only the
    /// server knew, and noted nothing of it. Opening the draft settles it (``holdUnprovenProject()``).
    private(set) var isProjectProven = true
    /// The project that ``holdUnprovenProject()`` took out, while the line stays as it was and waits. Only to recognise
    /// a task that was stored from this draft (``QuickAddModel/settleStoredDraft()``), also when the app ends before
    /// that is known: the draft is written without the project by then. Nothing is ever saved into it for this.
    private(set) var heldProject: ProjectID?
    public var taskID: TaskID
    public var commandID: CommandID
    /// Recognised words in ``title``, highlighted and left out of the saved title.
    /// Empty without parsing.
    public var tokens: [QuickAddToken]
    /// Words the user kept as text (× on a chip): parsing that finds them again is
    /// ignored, so they stay in the title.
    public var keptAsText: [QuickAddToken]
    /// The `#words` that held the task back until another project of the line took it (issue #81). They are text
    /// beside that one, and hold the task back again once it is deleted, also after a relaunch. Not once they were
    /// typed again, or the user chose a project or the Inbox by hand.
    var waitingBeside: [QuickAddToken] = []
    /// Where ``title`` has what was in it already when ``waitingBeside`` began to wait: a project named there doesn't
    /// take the text once the other one is deleted. `nil` without such words, and in drafts stored before this existed.
    var typedBeforeWait: [Range<Int>]?
    /// Whether another project has the text of ``waitingBeside``, also one picked before the line was read with it.
    var isWaitingBeside: Bool {
        let untold = QuickAddModel.untoldProject
        return projectID != untold && (!waitingBeside.isEmpty || tokens.contains { $0.value == .project(untold) })
    }
    /// The options that recognised words set, as opposed to the context or the user.
    public var optionsFromWords: Set<QuickAddOption>
    /// Dayline 1.0 rejects the whole draft if a known array contains a new enum case.
    /// Keep the original line and every older token readable, including the saved copies.
    private struct DeadlineWords: Hashable, Codable, Sendable {
        var tokens: [QuickAddToken]
        var kept: [QuickAddToken]
        var recognised: Bool
    }
    private var deadlineWords: DeadlineWords?

    var forFile: Self {
        var copy = self
        copy.sentCopy = sentCopy?.map(\.forFile)
        copy.foundCopy = foundCopy?.map(\.forFile)
        if optionsFromWords.contains(.deadline) || tokens.contains(where: { $0.option == .deadline })
            || keptAsText.contains(where: { $0.option == .deadline })
        {
            copy.deadlineWords = DeadlineWords(
                tokens: tokens, kept: keptAsText, recognised: optionsFromWords.contains(.deadline))
            copy.tokens.removeAll { $0.option == .deadline }
            copy.keptAsText.removeAll { $0.option == .deadline }
            copy.optionsFromWords.remove(.deadline)
        }
        return copy
    }

    /// The draft as its last save sent it, stored with the draft before the task is written;
    /// `nil` when no save got that far, and in drafts stored before this existed. When the app
    /// ends before the draft is removed, it tells a draft that was left alone from one edited
    /// since, whatever became of the task meanwhile (issue #59). It does not say that the task
    /// was stored: only the repository knows that.
    var sent: QuickAddDraft? {
        get { sentCopy?.first }
        set {
            guard var copy = newValue else {
                sentCopy = nil
                return
            }
            (copy.sentCopy, copy.foundCopy) = (nil, nil)
            sentCopy = [copy]
        }
    }
    /// ``sent``, in an array because a struct can't hold itself.
    private var sentCopy: [QuickAddDraft]?
    /// The draft as the store had it, once the app alone has read its line otherwise since: recognition is off now, or
    /// "tomorrow" is another day. `nil` as soon as the user changes anything. Only to recognise a task that was stored
    /// from the draft (``QuickAddModel/settleStoredDraft()``), also when the app ends before that is known. Nothing of
    /// it goes back into the draft or into a task.
    var found: QuickAddDraft? {
        get { foundCopy?.first }
        set {
            guard var copy = newValue else {
                foundCopy = nil
                return
            }
            (copy.sentCopy, copy.foundCopy) = (nil, nil)
            foundCopy = [copy]
        }
    }
    /// ``found``, as ``sentCopy``.
    private var foundCopy: [QuickAddDraft]?

    public init(
        context: QuickAddContext,
        title: String = "",
        projectID: ProjectID? = nil,
        due: Due? = nil,
        deadline: CalendarDay? = nil,
        evening: Bool = false,
        start: StartValue? = nil,
        priority: Int = TaskItem.defaultPriority,
        recurrence: String? = nil,
        labelIDs: [LabelID] = [],
        initialProjectID: ProjectID? = nil,
        initialDue: Due? = nil,
        taskID: TaskID = .generate(),
        commandID: CommandID = .generate(),
        tokens: [QuickAddToken] = [],
        keptAsText: [QuickAddToken] = [],
        optionsFromWords: Set<QuickAddOption> = []
    ) {
        self.context = context
        self.title = title
        self.projectID = projectID
        self.due = due
        self.deadline = deadline
        self.evening = evening
        self.start = start
        self.priority = priority
        self.recurrence = recurrence
        self.labelIDs = labelIDs
        self.initialProjectID = initialProjectID
        self.initialDue = initialDue
        self.taskID = taskID
        self.commandID = commandID
        self.tokens = tokens
        self.keptAsText = keptAsText
        self.optionsFromWords = optionsFromWords
    }

    /// Reads drafts stored before recognised words, `evening`, `start`, `recurrence`,
    /// `labelIDs`, `workspace`, ``projectMark``, ``typedMark``, ``typedAmong``, ``typedNames``, ``isProjectProven``,
    /// ``heldProject``, ``waitingBeside``, ``typedBeforeWait``, ``sent`` and ``found`` existed, too.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        context = try container.decode(QuickAddContext.self, forKey: .context)
        title = try container.decode(String.self, forKey: .title)
        initialSection = try container.decodeIfPresent(ProjectSection.self, forKey: .initialSection)
        projectID = try container.decodeIfPresent(ProjectID.self, forKey: .projectID)
        workspace = try container.decodeIfPresent(Workspace.self, forKey: .workspace)
        due = try container.decodeIfPresent(Due.self, forKey: .due)
        deadline = try container.decodeIfPresent(CalendarDay.self, forKey: .deadline)
        evening = try container.decodeIfPresent(Bool.self, forKey: .evening) ?? false
        start = try container.decodeIfPresent(StartValue.self, forKey: .start)
        priority = try container.decode(Int.self, forKey: .priority)
        recurrence = try container.decodeIfPresent(String.self, forKey: .recurrence)
        labelIDs = try container.decodeIfPresent([LabelID].self, forKey: .labelIDs) ?? []
        initialProjectID = try container.decodeIfPresent(ProjectID.self, forKey: .initialProjectID)
        initialDue = try container.decodeIfPresent(Due.self, forKey: .initialDue)
        projectMark = try container.decodeIfPresent(RestoreMark.self, forKey: .projectMark)
        initialProjectMark = try container.decodeIfPresent(RestoreMark.self, forKey: .initialProjectMark)
        typedMark = try container.decodeIfPresent(RestoreMark.self, forKey: .typedMark)
        typedAmong = try container.decodeIfPresent(UInt64.self, forKey: .typedAmong)
        typedNames = try container.decodeIfPresent(QuickAddTypedNames.self, forKey: .typedNames)
        // The first versions with the hash didn't say it, but went by it.
        isProjectProven =
            try container.decodeIfPresent(Bool.self, forKey: .isProjectProven) ?? (typedAmong != nil)
        heldProject = try container.decodeIfPresent(ProjectID.self, forKey: .heldProject)
        taskID = try container.decode(TaskID.self, forKey: .taskID)
        commandID = try container.decode(CommandID.self, forKey: .commandID)
        tokens = try container.decodeIfPresent([QuickAddToken].self, forKey: .tokens) ?? []
        keptAsText = try container.decodeIfPresent([QuickAddToken].self, forKey: .keptAsText) ?? []
        waitingBeside = try container.decodeIfPresent([QuickAddToken].self, forKey: .waitingBeside) ?? []
        typedBeforeWait = try container.decodeIfPresent([Range<Int>].self, forKey: .typedBeforeWait)
        optionsFromWords = try container.decodeIfPresent(Set<QuickAddOption>.self, forKey: .optionsFromWords) ?? []
        if let words = try container.decodeIfPresent(DeadlineWords.self, forKey: .deadlineWords) {
            tokens = words.tokens
            keptAsText = words.kept
            if words.recognised { optionsFromWords.insert(.deadline) }
        }
        sentCopy = try container.decodeIfPresent([QuickAddDraft].self, forKey: .sentCopy)
        foundCopy = try container.decodeIfPresent([QuickAddDraft].self, forKey: .foundCopy)
    }

    /// A fresh, unedited draft for `context`, with the context's project and due date.
    public static func new(for context: QuickAddContext, today: CalendarDay) -> QuickAddDraft {
        let project = context.initialProjectID
        let due = context.initialDue(today: today)
        return QuickAddDraft(
            context: context, projectID: project, due: due, initialProjectID: project, initialDue: due)
    }

    /// `true` when the project, the plan (due date, This Evening, Someday), the
    /// priority, the repeat rule or the labels differ from how the context started.
    public var hasChangedOptions: Bool {
        projectID != initialProjectID || due != initialDue || deadline != nil || evening || start != nil
            || priority != TaskItem.defaultPriority || recurrence != nil || !labelIDs.isEmpty
    }

    /// `true` when the user typed a title or changed an option: closing then asks
    /// "Discard this task?", and the draft is stored to survive termination. Blank
    /// titles don't count.
    public var isEdited: Bool {
        !taskDraft.trimmedTitle.isEmpty || hasChangedOptions
    }

    /// The title that is saved: ``title`` without the recognised words.
    public var savedTitle: String {
        QuickAddLine.title(title, removing: tokens)
    }

    /// The draft as the model's ``TaskDraft``. The repeat rule is saved in the form a 1.0
    /// client reads when one means the same (``RepeatRule/stored(due:)``), and only with a
    /// due date; a rule this client cannot read is saved as the server wrote it.
    public var taskDraft: TaskDraft {
        let rule = due.flatMap { due in
            recurrence.map { RepeatRule.parse($0)?.stored(due: due.date) ?? $0 }
        }
        return TaskDraft(
            title: savedTitle, due: due, deadline: deadline, priority: priority, projectID: projectID,
            evening: evening, start: start,
            recurrence: rule, labelIDs: labelIDs)
    }

    /// The tokens recognised for `option`.
    public func tokens(for option: QuickAddOption) -> [QuickAddToken] {
        tokens.filter { $0.option == option }
    }

    /// Keeps the recognised words for `option` as text: no longer highlighted, saved in
    /// the title, and ignored when parsing finds them again. The option itself stays as
    /// it is; the caller sets it.
    mutating func keepWordsAsText(for option: QuickAddOption) {
        keptAsText += tokens(for: option)
        tokens.removeAll { $0.option == option }
        optionsFromWords.remove(option)
        if option == .project { waitingBeside = [] }
    }

    /// For a draft from the store, before it is shown: a project that its words gave it, and that this device may not
    /// have had then, has to be named again by the user. Until then the words stand for
    /// ``QuickAddModel/untoldProject``, as when they are read now. A project chosen by hand stays, and so does the
    /// one the form was opened in, which was here.
    /// - Returns: The project it had, now ``heldProject``; `nil` when the draft stays as it is.
    @discardableResult
    mutating func holdUnprovenProject() -> ProjectID? {
        defer { isProjectProven = true }
        guard !isProjectProven, optionsFromWords.contains(.project), let project = projectID,
            project != initialProjectID, project != QuickAddModel.untoldProject
        else { return nil }
        projectID = QuickAddModel.untoldProject
        for index in tokens.indices where tokens[index].option == .project {
            tokens[index].value = .project(QuickAddModel.untoldProject)
        }
        heldProject = project
        return project
    }

    /// Takes the draft to another workspace, which the user chose. Labels belong to one
    /// workspace: their words stay in the title and are read again there.
    mutating func move(to workspace: Workspace?) {
        self.workspace = workspace
        tokens.removeAll { $0.option == .labels }
        optionsFromWords.remove(.labels)
        labelIDs = []
    }

    /// Sets `option` back to how the context started.
    mutating func resetToContext(_ option: QuickAddOption) {
        switch option {
        case .due:
            due = initialDue
            evening = false
            start = nil
        case .deadline: deadline = nil
        case .priority: priority = TaskItem.defaultPriority
        case .project: (projectID, projectMark) = (initialProjectID, initialProjectMark)
        case .recurrence: recurrence = nil
        case .labels: labelIDs = []
        }
    }

    /// Plans the draft with a When choice (Quick Add's date chip, issue #121): the fields
    /// ``WhenChoice`` lists for a task, with one difference: a dated choice other than
    /// This Evening turns `evening` off, because a new task has no day part of its own to
    /// keep; the latest choice is the plan.
    mutating func apply(_ choice: WhenChoice, time: WhenTime, planner: WhenPlanner) {
        switch choice {
        case .someday:
            // Parking a task ends its repetition, and a rule needs a due date (upstream
            // docs/recurrence.md v1.15.0).
            due = nil
            evening = false
            start = .someday
            recurrence = nil
        case .noDate:
            due = nil
            evening = false
            start = nil
            recurrence = nil
        case .today, .thisEvening, .tomorrow, .weekend, .nextWeek, .date:
            guard let newDue = planner.due(for: choice, time: time, existing: due) else { return }
            due = newDue
            evening = choice == .thisEvening
            start = nil
        }
    }

    /// The task the `create` command creates.
    /// - Parameter notes: Its notes (``QuickAddModel/attachedNotes``), which the draft does
    ///   not hold; `nil` or blank for none.
    public func task(createdAt: Date, notes: String? = nil) -> TaskItem {
        var draft = taskDraft
        draft.notes = notes?.allSatisfy(\.isWhitespace) == false ? notes : nil
        var task = TaskItem(draft: draft, id: taskID, createdAt: createdAt)
        task.sectionID = section?.id
        return task
    }

    /// Whether `stored` is the task this draft creates, with everything Quick Add sets and
    /// nothing changed since.
    /// - Parameter notes: The notes it is created with; `nil` when they are not known, as for
    ///   a draft from the store, which has none.
    func isStored(as stored: TaskItem, notes: String? = nil) -> Bool {
        let own = task(createdAt: stored.createdAt, notes: notes)
        guard own.notes == nil || own.notes == stored.notes else { return false }
        return own.id == stored.id && own.title == stored.title && own.due == stored.due
            && own.deadline == stored.deadline
            && own.priority == stored.priority && own.evening == stored.evening && own.start == stored.start
            && own.serverFacts.recurrence == stored.serverFacts.recurrence && own.projectID == stored.projectID
            && own.sectionID == stored.sectionID && Set(own.labelIDs) == Set(stored.labelIDs)
    }
}

/// A task that Quick Add has just created, for the confirmation with Undo.
public struct QuickAddSavedTask: Identifiable, Hashable, Sendable {
    /// The ID of the `create` command, which Undo reverts.
    public let id: CommandID
    /// The task as created.
    public let task: TaskItem

    public init(id: CommandID, task: TaskItem) {
        self.id = id
        self.task = task
    }
}

/// Recognises dates and tokens typed into the title (docs/design.md, "Capture").
/// ``QuickAddRecognition`` selects how the app parses. A line that was not read yet is read
/// on the device before it is saved (``QuickAddDeviceReading``); a save waits for the server
/// only as ``QuickAddModel`` says.
public protocol QuickAddParsing: Sendable {
    /// What was recognised in `line`, or `nil` for nothing.
    func parse(_ line: String) async throws -> QuickAddParseResult?
}

/// A parser that can read a line on the device alone (issue #4), so that a task saved
/// before typing paused is read without waiting for the network.
public protocol QuickAddDeviceReading: QuickAddParsing {
    /// What the device reads in `line`, without the network; `nil` for nothing.
    func preview(_ line: String) async -> QuickAddParseResult?
}

/// What a ``QuickAddParsing`` recognised in one line, mapped to Quick Add's own shape.
public struct QuickAddParseResult: Hashable, Sendable {
    /// The recognised words, each with what it sets and where it is in the line.
    public var tokens: [QuickAddToken]
    /// Words that look like an option but were not applied, with the reason (issue #427).
    public var hints: [QuickAddHint]

    public init(tokens: [QuickAddToken] = [], hints: [QuickAddHint] = []) {
        self.tokens = tokens
        self.hints = hints
    }
}

/// Why a `#project` or `@label` in the line was not applied (issue #427): the words stay in the title,
/// and Quick Add says why instead of dropping them silently.
public struct QuickAddHint: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        /// No project has that name.
        case noProject
        /// Several projects fit; their names, at most four.
        case severalProjects([String])
        /// The line names more than one project.
        case severalReferences
        /// The project exists, but the user may only view it (issue #334); its name.
        case viewOnly(String)
        /// No label has that name (`@name`).
        case noLabel
        /// Several labels fit; their names, at most four.
        case severalLabels([String])

        /// `true` for a reason about a `@label`, `false` for one about a `#project`.
        public var isAboutLabel: Bool {
            switch self {
            case .noLabel, .severalLabels: true
            case .noProject, .severalProjects, .severalReferences, .viewOnly: false
            }
        }
    }

    /// The words as typed, `#` or `@` included.
    public var text: String
    /// Where the words are in the line, counted in `Character`s.
    public var range: Range<Int>
    public var reason: Reason

    public init(text: String, range: Range<Int>, reason: Reason) {
        self.text = text
        self.range = range
        self.reason = reason
    }
}
