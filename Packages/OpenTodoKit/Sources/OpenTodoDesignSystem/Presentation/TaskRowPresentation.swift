import Foundation
import OpenTodoModel

/// What the list around a row already says, so the row leaves it out (docs/design.md
/// "Task row": each metadata item only when it adds information for this view).
///
/// - ``today``: Today names the day, so a due today shows only its time ("18:00"),
///   and an all-day due today shows nothing. Overdue rows still say "Overdue since
///   yesterday".
/// - ``upcoming(_:)``: under an Upcoming day heading, a due on that day shows only
///   its time, and a deadline on that day only "Deadline" (``DeadlinePresentation``).
///   Today keeps "Deadline today": its Overdue and This Evening groups don't name
///   the day.
/// - ``project(_:)``: inside a project's own list, its tasks show no project.
///   Tasks of a sub-project still show the sub-project.
/// - ``planned(_:)``: under a planned group of Upcoming ("This week", issue #188), a
///   sector the heading names ("This week" under This week) is left out; "Week 13" under
///   This month and "From week 10" under Carried over still show. VoiceOver keeps it.
public struct TaskRowContext: Hashable, Sendable {
    /// The day the list names, if any.
    public enum Day: Hashable, Sendable {
        /// Today, in the viewer's calendar at the row's `now`: the account's day
        /// (``DayStart``).
        case today
        /// A specific day, in the viewer's calendar.
        case date(CalendarDay)
    }

    /// Dues on this day show only their time.
    public var day: Day?
    /// Tasks of this project show no project.
    public var project: ProjectID?
    /// The planned group the list names (Upcoming's planned part): a sector named by
    /// that group's word shows no text.
    public var plannedGroup: SectorPlan.Group?

    /// The Overdue heading already supplies the status for the displayed due text.
    public var isUnderOverdueHeading: Bool

    public init(
        day: Day? = nil, project: ProjectID? = nil, plannedGroup: SectorPlan.Group? = nil,
        isUnderOverdueHeading: Bool = false
    ) {
        self.day = day
        self.project = project
        self.plannedGroup = plannedGroup
        self.isUnderOverdueHeading = isUnderOverdueHeading
    }

    /// A list that names neither day nor project (Inbox, Search): the row shows all
    /// its metadata.
    public static let standard = TaskRowContext()
    /// The Today list.
    public static let today = TaskRowContext(day: .today)
    public static let overdueGroup = TaskRowContext(day: .today, isUnderOverdueHeading: true)

    /// Under the Upcoming heading for `day`.
    public static func upcoming(_ day: CalendarDay) -> TaskRowContext {
        TaskRowContext(day: .date(day))
    }

    /// Inside the list of project `id`.
    public static func project(_ id: ProjectID) -> TaskRowContext {
        TaskRowContext(project: id)
    }

    /// Under the heading of a planned group in Upcoming ("This week", "Carried over").
    public static func planned(_ group: SectorPlan.Group) -> TaskRowContext {
        TaskRowContext(plannedGroup: group)
    }

    /// The named day as a calendar day; `now` is already moved back by the day start.
    func headingDay(now: Date, calendar: Calendar) -> CalendarDay? {
        switch day {
        case .today: CalendarDay(now, in: calendar)
        case let .date(day): day
        case nil: nil
        }
    }

    /// The day a heading right above the row names: an Upcoming day. Not Today, whose
    /// Overdue and This Evening groups have headings of their own.
    var headingDate: CalendarDay? {
        if case let .date(day) = day { return day }
        return nil
    }
}

/// What ``TaskRow`` shows and what VoiceOver reads for it. Pure, so the reading order
/// is tested on Linux.
///
/// VoiceOver reads the row as one element, in the order docs/design.md ("Task row",
/// "Design acceptance") requires: **title, notes preview, due date, deadline, project,
/// labels, priority, status** (the deadline after the due date, as on the metadata line,
/// docs/ux-concept.md §3.2). The notes preview is the muted line under the title
/// (``notesPreview``); it is left out when it only repeats the title. A task without a due date reads its time sector in the due
/// date's place (``SectorPresentation``, issue #188). The actions follow as named custom actions (``actionNames``):
/// "Complete" (or "Mark as not done") and, for a failed change, "Retry".
///
/// Status is the completion state ("Completed") and, when the task has local changes
/// that have not reached the server, the sync status ("Not synced, You're offline").
/// An open, synced task has no status to read, which keeps long lists quiet.
public struct TaskRowPresentation: Hashable, Sendable {
    /// The most label chips a row shows; more are summed up as "+n".
    public static let maximumLabelChips = 2

    /// The start of the task's notes as one line of plain text (``NotesPreview``), shown
    /// muted under the title; `nil` when the task has no notes, or they are end-to-end
    /// encrypted (never the ciphertext).
    public var notesPreview: String?
    /// `nil` when the task has no due date, or the list already says it (an all-day
    /// due on the list's day).
    public var due: DuePresentation?
    /// The time sector in the due date's place: `nil` when the task has a due date, no
    /// sector, or one this client cannot read (``SectorPresentation``, issue #188).
    public var sector: SectorPresentation?
    /// `false` when the list's heading already names the sector (``TaskRowContext/planned(_:)``):
    /// the row then shows no sector text, and VoiceOver still reads it.
    public var showsSector: Bool
    /// `nil` when the task has no deadline.
    public var deadline: DeadlinePresentation?
    /// The project name, if the row shows one.
    public var projectName: String?
    /// Who the task is assigned to, when it is someone other than the viewer (issue #159):
    /// a member's name or "Someone else"; `nil` shows none.
    public var assigneeName: String?
    /// The label names shown as chips, at most ``maximumLabelChips``.
    public var labelChips: [String]
    /// "+2" when the task has more labels than chips, otherwise `nil`.
    public var labelOverflow: String?
    /// `nil` for priority 4 ("no priority").
    public var priority: PriorityPresentation?
    /// "P1" / "P2" for the metadata line when Differentiate Without Color is on and
    /// the circle is tinted; otherwise `nil` (the circle's colour is then not the
    /// only signal anyway: P3 and P4 have no colour).
    public var priorityText: String?
    /// `nil` when the row shows no sync status (synced, unless asked otherwise).
    public var syncStatus: SyncStatusPresentation?
    public var completion: CompletionPresentation
    /// "Skipped" for a skipped occurrence record (``TaskItem/isSkippedOccurrence``, issue
    /// #417), shown first in the metadata line in place of the completed style; `nil` for
    /// every other task. VoiceOver reads it as the row's status.
    public var skippedText: String?
    /// The whole row for VoiceOver: title, notes preview, due, deadline, project,
    /// assignee, labels, priority, status.
    public var accessibilityLabel: String
    /// What Voice Control users say to tap the row (audit H-3), never the whole
    /// ``accessibilityLabel`` with its metadata: the title, and for a longer title also
    /// its first words (``inputLabels(for:)``). An encrypted title is its placeholder.
    public var inputLabels: [String]
    /// The name of the retry action, when a failed change can be retried.
    public var retryActionName: String?
    /// The row's named accessibility actions, in order: complete (or reopen), then
    /// retry when a failed change can be retried.
    public var actionNames: [String] {
        [completion.actionName, retryActionName].compactMap { $0 }
    }

    /// - Parameters:
    ///   - task: The task.
    ///   - projectName: The task's project name, or `nil` to show none.
    ///   - labelNames: The names of the task's labels, in display order. The caller
    ///     resolves `task.labelIDs`; empty shows no chips.
    ///   - context: What the surrounding list already says.
    ///   - now: The current instant.
    ///   - calendar: The viewer's calendar and time zone.
    ///   - locale: Language and formats.
    ///   - showsSyncedStatus: Also show "Synced" (the Watch shows all three stages).
    ///   - differentiateWithoutColor: The system setting; adds "P1"/"P2" as text.
    ///   - firstWeekday: The account's first day of the week (`user_prefs.week_start`)
    ///     for the time sector's "This week"; `nil` uses `calendar.firstWeekday`.
    ///   - dayStartMinutes: The account's day start (`user_prefs.day_start`, ``DayStart``):
    ///     the due date, the deadline, the sector and the list's Today count from the
    ///     account's day, as the lists do (issue #218). 0 is midnight.
    ///   - assigneeName: The name of the member the task is assigned to, when that is not
    ///     the viewer (issue #159); `nil` or empty shows none.
    public init(
        task: TaskItem,
        projectName: String?,
        labelNames: [String] = [],
        context: TaskRowContext = .standard,
        now: Date,
        calendar: Calendar,
        locale: Locale = .current,
        showsSyncedStatus: Bool = false,
        differentiateWithoutColor: Bool = false,
        firstWeekday: Int? = nil,
        dayStartMinutes: Int = 0,
        assigneeName: String? = nil,
        isAssignedToUser: Bool = false
    ) {
        let text = Localizer(locale: locale)
        // `now` on the account's day: every "today" of the row is the list's.
        let dayNow = DayStart(minutes: dayStartMinutes).accountTime(now, in: calendar)
        let headingDay = context.headingDay(now: dayNow, calendar: calendar)
        notesPreview = task.areNotesEncrypted ? nil : NotesPreview.cachedText(for: task.notes)
        due = task.due.flatMap {
            let due = DuePresentation(
                due: $0, now: now, calendar: calendar, locale: locale, isCompleted: task.isCompleted,
                omittingDay: headingDay, dayStartMinutes: dayStartMinutes,
                underOverdueHeading: context.isUnderOverdueHeading)
            return due.isImpliedByContext ? nil : due
        }
        // Upstream: "A task without a do-on date shows its time sector in the date slot; a
        // dated task never does" (web/src/app/TaskRow.tsx v1.17.0).
        sector =
            task.due == nil
            ? task.sector.flatMap {
                SectorPresentation(
                    sector: $0, now: dayNow, calendar: calendar, firstWeekday: firstWeekday, locale: locale)
            }
            : nil
        if let sector, let group = context.plannedGroup, !sector.isCarriedOver,
            let word = sector.relativeName, group.relativeName == word
        {
            showsSector = false
        } else {
            showsSector = true
        }
        deadline = task.deadline.map {
            DeadlinePresentation(
                deadline: $0, now: dayNow, calendar: calendar, locale: locale, isCompleted: task.isCompleted,
                omittingDay: context.headingDate, underOverdueHeading: context.isUnderOverdueHeading)
        }

        let isInContextProject = context.project != nil && context.project == task.projectID
        // Never the stored value of an encrypted name (``StructureNamePresentation``).
        self.projectName =
            isInContextProject
            ? nil
            : projectName.flatMap { name -> String? in
                name.isEmpty ? nil : StructureNamePresentation.text(.project, name, locale: locale) as String
            }
        self.assigneeName = assigneeName.flatMap { $0.isEmpty ? nil : $0 }

        let labels = labelNames.filter { !$0.isEmpty }.map { name -> String in
            StructureNamePresentation.text(.label, name, locale: locale)
        }
        labelChips = Array(labels.prefix(Self.maximumLabelChips))
        let hiddenLabels = labels.count - labelChips.count
        labelOverflow = hiddenLabels > 0 ? text(.labelOverflow, hiddenLabels) : nil

        priority = PriorityPresentation(priority: task.priority, locale: locale)
        priorityText = priority?.cueText(differentiateWithoutColor: differentiateWithoutColor)

        syncStatus = (task.syncState != .synced || showsSyncedStatus)
            ? SyncStatusPresentation(task.syncState, locale: locale)
            : nil
        completion = CompletionPresentation(task: task, locale: locale)
        skippedText = completion.isSkipped ? completion.statusText : nil
        retryActionName = syncStatus?.canRetry == true ? text(.retry) : nil

        // Never the stored value of an encrypted title (``TaskTitlePresentation``).
        let title = TaskTitlePresentation(task, locale: locale).text
        let parts: [String?] = [
            title,
            // After the title; not when it says the same again.
            notesPreview.flatMap { NotesPreview.duplicates($0, title: title) ? nil : text(.notesAccessibility, $0) },
            due?.accessibilityLabel,
            sector?.accessibilityLabel,
            deadline?.accessibilityLabel,
            self.projectName.map { text(.projectAccessibility, $0) },
            self.assigneeName.map { text(.assigneeAccessibility, $0) }
                ?? (isAssignedToUser ? text(.assignedToYouAccessibility) : nil),
            labels.isEmpty ? nil : text(.labelsAccessibility, labels.joined(separator: ", ")),
            priority?.accessibilityLabel,
            completion.statusText,
            syncStatus?.accessibilityLabel,
        ]
        accessibilityLabel = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        inputLabels = Self.inputLabels(for: title)
    }

    /// The most words of a title's short form for Voice Control.
    static let maximumShortTitleWords = 3

    /// The marks that end a title's first clause.
    private static let clauseMarks: Set<Character> = [":", ";", ",", ".", "!", "?", "–", "—", "(", ")"]
    private static let clauseMarksAndSpaces = CharacterSet(charactersIn: String(clauseMarks)).union(.whitespaces)

    /// What Voice Control calls a row with `title`: the title with single spaces, then its
    /// first words, up to ``maximumShortTitleWords`` and only up to the end of the first
    /// clause ("Renew passport" for "Renew passport: book an appointment"), unless they are
    /// the whole title. A row asks for this each time its `body` runs, and finding the words
    /// is most of the work of a plain row: the title is split only once.
    static func inputLabels(for title: String) -> [String] {
        let words = title.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        let whole = words.joined(separator: " ")
        var firstWords = words.prefix(maximumShortTitleWords)
        if let clauseEnd = firstWords.firstIndex(where: { $0.last.map(clauseMarks.contains) == true }) {
            firstWords = firstWords[...clauseEnd]
        }
        let short = firstWords.joined(separator: " ").trimmingCharacters(in: clauseMarksAndSpaces)
        return short.isEmpty || short == whole ? [whole] : [whole, short]
    }

    /// Whether the row has a metadata line at all.
    public var hasMetadata: Bool {
        skippedText != nil || due != nil || (sector != nil && showsSector) || deadline != nil || projectName != nil
            || assigneeName != nil || !labelChips.isEmpty || priorityText != nil || syncStatus != nil
    }
}
