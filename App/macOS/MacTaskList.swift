#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Scrolling the selected row into view (issue #411) also when its list hasn't shown it
/// yet (audit F-14): a task opened from a notification is selected while its list still
/// loads, and the list scrolls to it once its row is there.
struct MacRowReveal {
    /// The selected task whose row is awaited.
    private(set) var pending: TaskID?

    /// A reveal was asked for. Returns the row to scroll to now: the first selected row
    /// shown. Without one, the one selected task waits for its row.
    mutating func request(shown: TaskID?, selection: Set<TaskID>) -> TaskID? {
        pending = nil
        if let shown { return shown }
        if selection.count == 1 { pending = selection.first }
        return nil
    }

    /// The list's rows changed: the awaited row, once it is there, and only once. A task no
    /// longer selected is awaited no more.
    mutating func rowsChanged(_ rows: [TaskID], selection: Set<TaskID>) -> TaskID? {
        guard let id = pending else { return nil }
        guard selection == [id] else {
            pending = nil
            return nil
        }
        guard rows.contains(id) else { return nil }
        pending = nil
        return id
    }
}

/// Return in the toolbar's search field: the keyboard goes to the results, so ⌘F, Return, ↓
/// and Space find and complete a task. The results' list isn't on screen while the search
/// runs, and never without a match, so the keyboard waits in the field until they are there
/// and stays in it when nothing was found.
struct MacSearchHandover {
    /// The submitted query whose results are awaited.
    private(set) var pending: String?

    /// Return was pressed on `query`. Returns whether the keyboard goes to the results now.
    mutating func submit(_ query: String, phase: SearchModel.Phase) -> Bool {
        pending = query
        return update(query, phase: phase, isFieldFocused: true)
    }

    /// The query, its search or the keyboard changed. Returns whether the keyboard goes to
    /// the results now, once per Return. Typing on, or leaving the field, ends the wait: the
    /// keyboard is never taken from where the user put it.
    mutating func update(_ query: String, phase: SearchModel.Phase, isFieldFocused: Bool) -> Bool {
        guard let submitted = pending else { return false }
        guard query == submitted, isFieldFocused, phase == .searching || phase == .results else {
            pending = nil
            return false
        }
        guard phase == .results else { return false }
        pending = nil
        return true
    }

    /// The user asked for the field again (⌘F): the keyboard stays there.
    mutating func end() { pending = nil }
}

/// What rows and empty states can do, supplied by the window.
struct MacListActions {
    let toggleCompletion: (TaskItem) -> Void
    let retrySync: () -> Void
    /// Return or double-click on a row: edit its title in the inspector.
    let editTitle: (TaskID) -> Void
    /// The context menu's actions on one task or several (issue #194).
    let selectionCommands: ([TaskItem]) -> MacSelectionCommands
    /// Add task in empty states; `nil` until Quick Add exists.
    let newTask: (() -> Void)?
}

/// The middle column: the selected sidebar list, or search results while the toolbar
/// search field has text. Handles every state of docs/design.md: placeholders on
/// first load, "unavailable" without a local copy, empty, and content with the sync
/// banner and the failed-write banner above the rows. "Sign in again" sits above all of
/// it, below the toolbar, and does not scroll with the rows (issue #311,
/// ``SignInAgainBanner``).
///
/// Keyboard: ↑/↓ move the selection, Space completes the selected task, Return (or a
/// double-click) edits its title in the inspector, → and ← show and hide the selected task's
/// subtasks, and ← on a subtask goes up to its task.
///
/// Several tasks (issue #194): Shift-click selects a range, Command-click adds or removes
/// a row, ⌘A selects every row (the list's own Select All) and Esc clears the selection.
/// Space and the context menu then act on all selected tasks, one undo step each, and a
/// drag takes all of them along (``TaskLists/dragged(with:selection:in:)``). ⌘C copies their
/// titles.
struct MacTaskListColumn: View {
    let lists: TaskLists
    let item: SidebarItem?
    let onOpenTask: (TaskID) -> Void
    @Environment(\.quickAdd) private var quickAdd
    let project: ProjectSectionsModel?
    /// The open project's completed tasks, while its View › Show Completed is on (#168).
    let projectCompleted: CompletedModel?
    /// The Completed list, while it is selected (#89).
    let completed: CompletedModel?
    /// The page of the sidebar's Projects row; the window has its sheets.
    let projectOverview: ProjectOverviewScreen
    let isSearching: Bool
    @Binding var selection: Set<TaskID>
    /// The selected tasks the menu bar's commands act on; none while Quick Add or a sheet is
    /// in front of the list (``BulkSelection/menuTasks(in:isCovered:)``).
    let menuTasks: [TaskItem]
    var focus: FocusState<MacFocus?>.Binding
    /// The Trash read its rows, or closed.
    let onTrashLoadedChange: (Bool) -> Void
    /// The rows of Filters & Labels and the inspected task, for the Task menu (audit F-1).
    let shownTasks: MacShownTasks
    let actions: MacListActions
    /// Counts up when the selected row should be scrolled into view: the inspector closed
    /// and the list is wider (issue #411).
    var revealRequest = 0

    /// A reveal waiting for its row (audit F-14).
    @State private var rowReveal = MacRowReveal()
    /// The device's calendar events above Today's and each Upcoming day's tasks, when
    /// turned on (issue #322).
    @Environment(\.calendarEvents) private var calendarEvents
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    /// Today's list or timeline (issue #68), chosen in the toolbar.
    @AppStorage(TodayLayout.key, store: TodayLayoutPreference.store) private var todayLayout = TodayLayout.list

    var body: some View {
        VStack(spacing: 0) {
            SignInAgainBanners(padding: EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))
            // Here, not in each list: a task opened from a notification switches the list,
            // and the new list's rows come later (audit F-14).
            ScrollViewReader { proxy in
                column
                    // Without an anchor the list scrolls only as far as the row needs.
                    .onChange(of: revealRequest) {
                        if let id = rowReveal.request(shown: selectedTasks.first?.id, selection: selection) {
                            proxy.scrollTo(id)
                        }
                    }
                    .onChange(of: visibleRowIDs) { _, rows in
                        guard let id = rowReveal.rowsChanged(rows, selection: selection) else { return }
                        // After the list has its new rows.
                        Task {
                            await Task.yield()
                            proxy.scrollTo(id)
                        }
                    }
            }
        }
        // The banner's wrapped text above the list made the column's minimum size depend
        // on its width. The split view then asked for one more Update Constraints pass
        // after another until AppKit ended the app, at launch with "Sign in again" shown.
        // The column never needs a minimum of its own; the window's minimum covers it.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        // A container of its own: an identifier on a plain stack goes to the elements
        // inside it and replaced the banner's "signInAgain" (issue #105).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-list-column")
        // "Complete the parent too?" after completing a parent's last open subtask (#148).
        .parentCompletionOffer(lists.parentOffer)
        // When popover (WP-37b): ⌘S for the selection, Overdue › Reschedule All….
        // With several tasks selected, ⌘S plans their open ones (issue #194).
        .whenPickerHost(lists: lists, selectedTasks: menuTasks)
    }

    /// The list, search results or the hint to choose a list.
    @ViewBuilder
    private var column: some View {
        Group {
            if isSearching {
                search
            } else {
                switch item {
                case .today: today
                case .inbox: inbox
                case .upcoming: upcoming
                case .assigned: assignedList
                case .filters:
                    FiltersAndLabelsView(
                        lists: lists, window: FiltersWindowList(selection: $selection, focus: focus, shown: shownTasks),
                        onOpen: onOpenTask)
                case .reporting:
                    ReportingView(lists: lists, onOpen: onOpenTask).id(lists.owner)
                        .focused(focus, equals: .list)
                case .projects: projectOverview
                case .project:
                    projectList
                        .id(project?.projectID)
                        .onDisappear { [project] in
                            if let project { quickAdd?.leaveInlineEditor(in: project.projectID) }
                        }
                case .completed: completedList
                case .trash:
                    TrashScreen(lists: lists, onLoadedChange: onTrashLoadedChange)
                        .focused(focus, equals: .list)
                case nil:
                    ContentUnavailableView {
                        Text("Choose a list in the sidebar", tableName: "Mac")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Lists

    /// The list, or the timeline while it is chosen and there is something to show. Loading,
    /// unavailable and empty look the same either way.
    @ViewBuilder
    private var today: some View {
        let hasEvents = calendarEvents?.occurrences(on: lists.upcoming.today).isEmpty == false
        if todayLayout == .timeline, lists.today.phase.showingCalendarEvents(hasEvents) == .content {
            todayTimeline
        } else {
            todayList
        }
    }

    /// The day on its hours (issue #68), with the list's banners, selection and menu.
    private var todayTimeline: some View {
        let timelineActions = DayTimelineActions(
            lists: lists, complete: actions.toggleCompletion, taskMenu: { task in timelineMenu(task) },
            selection: $selection, focus: focus, editTitle: actions.editTitle)
        return DayTimelineView(actions: timelineActions, calendarEvents: calendarEvents) {
            if hasBanners {
                PinnedStatusBanners {
                    banners
                        .padding(.horizontal)
                }
            }
        }
        .id(lists.owner)
        .onCopyCommand(perform: copySelection)
        .onDeleteCommand(perform: deleteSelection)
        .calendarEventDays(calendarEvents, through: lists.upcoming.today)
    }

    /// The list's context menu of one task, below the timeline's own items.
    @ViewBuilder
    private func timelineMenu(_ task: TaskItem) -> some View {
        if isReadOnly(task) {
            copyItem([task])
        } else {
            singleTaskMenu(task)
        }
    }

    /// Overdue, the day's tasks, then This Evening below them, as on iPhone (WP-27b,
    /// ``TodayModel/sections``). The day's tasks and This Evening are ordered by hand
    /// (issue #390): drag a row, or Move Up and Move Down; the first move under another
    /// order switches Today to the day order. Overdue keeps its order.
    private var todayList: some View {
        let model = lists.today
        let today = lists.upcoming.today
        let events = calendarEvents?.occurrences(on: today) ?? []
        // The rows, the selection, ← and → and the window's Task menu take the same outline,
        // worked out once per state of the list and of the window's open subtasks (U6).
        let outline = lists.todayOutline
        return scaffold(phase: model.phase.showingCalendarEvents(!events.isEmpty)) {
            EmptyState(.today, onAddTask: actions.newTask)
        } rows: {
            // The day's events first, read-only, as in Things (issue #322).
            if !events.isEmpty {
                Section {
                    CalendarEventListRows(occurrences: events)
                }
            }
            if !events.isEmpty && model.buckets.isEmpty { CalendarDayFinish() }
            ForEach(outline.sections) { section in
                Section {
                    if section.group == .overdue {
                        rows(section.rows, of: section.tasks, context: .overdueGroup)
                    } else {
                        rows(section.rows, of: section.tasks, context: .today, drops: .dayOrder)
                    }
                } header: {
                    todayHeader(section.group)
                }
            }
        }
        .calendarEventDays(calendarEvents, through: today)
    }

    @ViewBuilder
    private func todayHeader(_ group: TodayGroup) -> some View {
        switch group {
        case .overdue:
            // Reschedule (WP-37b): Move All to Today, or the When popover for all.
            WhenOverdueHeader(tasks: lists.today.buckets.overdue, lists: lists, title: Text("Overdue", tableName: "Mac"))
        case .today:
            ListHeading(Text("Today", tableName: "Mac"))
        case .evening:
            ListHeading(Text("This Evening", tableName: "Mac"), symbol: "moon.stars")
            .accessibilityIdentifier("today-evening-heading")
        }
    }

    private var inbox: some View {
        scaffold(phase: lists.inbox.phase) {
            EmptyState(.inbox, onAddTask: actions.newTask)
        } rows: {
            rows(
                lists.inbox.outline(in: lists.tree).rows, of: lists.inbox.tasks, context: .standard,
                drops: .inbox(lists.inbox.headingOrder))
        }
    }

    /// Open tasks after today by day (``UpcomingModel/sections``): the next seven days
    /// always, free ones with "Nothing planned", later days only with tasks or calendar
    /// events (issue #322). A task with a deadline but no due date is listed on its
    /// deadline day (``UpcomingGrouping``).
    ///
    /// Then **Time sectors** (issue #188, ``UpcomingModel/planned``): the tasks planned by
    /// a week, month or quarter and no date, under upstream's groups with their counts,
    /// shown whether or not the account has time sectors on. Rows leave out a sector the
    /// heading names; the context menu adds Do Today, and a "2 waiting" row switches a
    /// group to its tasks that can't be worked on yet.
    private var upcoming: some View {
        let model = lists.upcoming
        // The days with tasks and the fixed week, and the later days with only calendar
        // events (issue #322).
        let sections = model.sections(addingEventDays: calendarEvents?.eventDays(after: model.today) ?? [])
        let hasEvents = calendarEvents?.hasEvents(on: sections.map(\.day)) ?? false
        // The rows, the selection, ← and → and the window's Task menu take the same outline,
        // worked out once per state of the list, of the window's open subtasks and of the
        // waiting tasks shown (U6).
        let outline = lists.upcomingOutline(showingWaiting: showsWaiting)
        // Build each date and action once across all Upcoming sections.
        let targets = moveTargets()
        return scaffold(phase: model.phase.showingCalendarEvents(hasEvents)) {
            ContentUnavailableView {
                Label {
                    Text("Nothing planned for the next days", tableName: "Mac")
                } icon: {
                    Image(systemName: "calendar")
                        .accessibilityHidden(true)
                }
            } description: {
                Text(
                    "Tasks with a date after today, or planned for a week, month or quarter, show up here.",
                    tableName: "Mac")
            } actions: {
                if let newTask = actions.newTask {
                    Button(action: newTask) {
                        Label {
                            Text("Add Task", tableName: "Mac")
                        } icon: {
                            Image(systemName: "plus")
                        }
                        .onAccentLabel()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } rows: {
            ForEach(sections) { section in
                let events = calendarEvents?.occurrences(on: section.day) ?? []
                Section {
                    // The day's events first, read-only (issue #322); a day with events
                    // is not "Nothing planned".
                    CalendarEventListRows(occurrences: events)
                    if section.tasks.isEmpty {
                        if events.isEmpty {
                            Text("Nothing planned", tableName: "Mac")
                                .font(.subheadline)
                                .foregroundStyle(.secondaryText)
                                .selectionDisabled()
                                .tasksDropDestination(lists: lists) { tasks in
                                    _ = await lists.drop(tasks, onDay: section.day)
                                }
                        }
                    } else {
                        rows(
                            outline.rows(of: .day(section.day)), of: section.tasks, context: .upcoming(section.day),
                            drops: .day(section.day),
                            targets: targets.compactMap { $0.day == section.day ? nil : $0.target })
                    }
                } header: {
                    MacDayHeading(day: section.day, today: model.today)
                        // A task dropped on a day moves there, its time kept (issue #336).
                        .tasksDropDestination(lists: lists) { tasks in _ = await lists.drop(tasks, onDay: section.day) }
                }
            }
            if !model.planned.isEmpty {
                Section {
                    Text("Time sectors", tableName: "Mac")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("upcoming-planned")
                        .padding(.top, 8)
                        .selectionDisabled()
                }
                ForEach(model.planned) { group in
                    plannedSection(group, rows: outline.rows(of: .planned(group.group)))
                }
            }
        }
        // The events through the last day the list shows for tasks (a later day with only
        // events is not read).
        .calendarEventDays(calendarEvents, through: model.sections.last?.day ?? model.today)
    }

    /// A planned group (issue #188): its heading with the count, `outline`, the rows of its
    /// available tasks (or of its waiting ones) in Upcoming's outline, and the "2 waiting"
    /// switch.
    private func plannedSection(_ group: SectorPlanGroup, rows outline: [TaskTree.Row]) -> some View {
        let waiting = group.showsWaiting(in: showsWaiting)
        return Section {
            rows(outline, of: waiting ? group.waiting : group.tasks, context: .planned(group.group))
            if !group.waiting.isEmpty {
                Button {
                    // The rows the switch hides, open subtasks included, leave the selection.
                    selection = Self.selection(selection, hiding: outline.map(\.task))
                    // The window's, so that its Task menu takes the rows shown (MacShell).
                    if waiting {
                        shownTasks.upcomingWaiting.remove(group.group)
                    } else {
                        shownTasks.upcomingWaiting.insert(group.group)
                    }
                } label: {
                    Label {
                        waiting
                            ? Text("Show the Available Tasks", tableName: "Mac")
                            : Text("\(group.waiting.count) Waiting", tableName: "Mac")
                    } icon: {
                        Image(systemName: waiting ? "list.bullet" : "hourglass")
                    }
                    .font(.subheadline)
                    // The link in the accent's text colour (issue #413).
                    .foregroundStyle(.accentText)
                }
                .buttonStyle(.link)
                .selectionDisabled()
                .accessibilityIdentifier("upcoming-waiting-\(group.group.rawValue)")
            }
        } header: {
            MacPlannedHeading(group: group.group, count: group.tasks.count)
        }
    }

    /// The selection after a planned group stopped showing `hidden`: without them, so the
    /// Task menu never acts on a task that isn't shown (audit F-3).
    static func selection(_ selection: Set<TaskID>, hiding hidden: [TaskItem]) -> Set<TaskID> {
        selection.subtracting(hidden.map(\.id))
    }

    /// Assigned to me (issue #159, owner decision Q3): the open tasks assigned to the user
    /// in this workspace, by due date, then priority (``AssignedModel``).
    private var assignedList: some View {
        let model = lists.assigned
        return scaffold(phase: model.phase) {
            ContentUnavailableView {
                Label {
                    TeamText.assignedToMe
                } icon: {
                    Image(systemName: "person.crop.circle")
                        .accessibilityHidden(true)
                }
            } description: {
                TeamText.nothingAssigned
            }
        } rows: {
            rows(model.tasks, context: .standard)
        }
    }

    @ViewBuilder
    private var projectList: some View {
        if let project {
            if project.isMissing {
                // Deleted from this window (issue #393): say so and where it can be
                // restored, instead of guessing that another device deleted it.
                let deletedHere = lists.structure.projectsDeletedHere.contains(project.projectID)
                ContentUnavailableView {
                    Label {
                        if deletedHere {
                            Text("Project deleted", tableName: "Structure")
                        } else {
                            Text("Project not available", tableName: "Mac")
                        }
                    } icon: {
                        Image(systemName: deletedHere ? "trash" : "folder.badge.questionmark")
                            .accessibilityHidden(true)
                    }
                } description: {
                    if deletedHere {
                        Text("You can restore it from the Trash.", tableName: "Structure")
                    } else {
                        Text("It may have been deleted on another device.", tableName: "Mac")
                    }
                }
            } else {
                scaffold(phase: projectPhase(project)) {
                    ContentUnavailableView {
                        Label {
                            Text("No open tasks", tableName: "Mac")
                        } icon: {
                            Image(systemName: "checklist")
                                .accessibilityHidden(true)
                        }
                    } description: {
                        Text("Open tasks in this project show up here.", tableName: "Mac")
                    } actions: {
                        if let newTask = actions.newTask {
                            Button(action: newTask) {
                                Label {
                                    Text("Add Task", tableName: "Mac")
                                } icon: {
                                    Image(systemName: "plus")
                                }
                                .onAccentLabel()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                } rows: {
                    Section {
                        EmptyView()
                    } header: {
                        // The full name, wrapped: the window title can't show long names.
                        // A shared project has the people symbol (issue #159, Q5), one the
                        // user may only view the viewer note (Q6).
                        if let name = project.project?.name {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(projectName: name)
                                        .font(.title2.bold())
                                        .foregroundStyle(DesignColor.headingText)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityAddTraits(.isHeader)
                                    if lists.team.isShared(project.projectID) {
                                        SharedProjectSymbol()
                                    }
                                }
                                if lists.team.isReadOnly(project.projectID) {
                                    ViewerNote(isArchived: lists.team.isArchived(project.projectID))
                                }
                            }
                        }
                    }
                    ForEach(project.sections) { group in
                        Section {
                            if group.showsHeading {
                                ProjectSectionHeader(model: project, item: group)
                                    .selectionDisabled()
                                    .listRowSeparator(.hidden)
                                    .tasksDropDestination(lists: lists, isEnabled: lists.acceptsDrop(in: project.projectID)) { tasks in
                                        _ = await lists.drop(tasks, onHeading: .section(project.projectID, group.section?.id),
                                                             list: group.tasks)
                                    }
                            }
                            if project.isExpanded(group) {
                                rows(project.outline(in: lists.tree).rows(of: group.section?.id), of: group.tasks,
                                     context: .project(project.projectID),
                                     drops: .project(project.projectID, group.section?.id,
                                                     project.headingOrders(of: group)))
                                SectionCapture(model: project, item: group, lists: lists)
                                    .selectionDisabled()
                                    .listRowSeparator(.hidden)
                            }
                        }
                    }
                    if let projectCompleted, projectCompleted.hasLoaded {
                        projectCompletedSection(projectCompleted, in: project.projectID)
                    }
                }
            }
        } else {
            MacLocalLoadingList(status: lists.status)
        }
    }

    /// The open list's phase, except that completed tasks shown under an empty project
    /// are content, not "No open tasks".
    private func projectPhase(_ project: ProjectSectionsModel) -> ListPhase {
        if project.phase == .empty, let projectCompleted, !projectCompleted.tasks.isEmpty { return .content }
        return project.phase
    }

    /// View › Show Completed (#168): the project's own completed tasks below the open
    /// ones, newest first, a page at a time, as on iPhone. The circle (or Space) reopens a
    /// task with Edit › Undo.
    private func projectCompletedSection(_ model: CompletedModel, in projectID: ProjectID) -> some View {
        Section {
            if model.tasks.isEmpty {
                CompletedText.noneInProject
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .selectionDisabled()
                    .accessibilityIdentifier("project-completed-empty")
            } else {
                ForEach(model.tasks) { task in
                    completedRow(task, context: .project(projectID))
                }
                if model.hasMore {
                    CompletedShowMoreButton(model: model)
                        .selectionDisabled()
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CompletedText.title.foregroundStyle(DesignColor.headingText)
                Spacer(minLength: 8)
                Text(model.totalCount, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CompletedText.headingLabel(count: model.totalCount))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("project-completed-heading")
        }
    }

    /// Every completed task, newest first, under day headings (#89, ``CompletedModel``).
    /// The circle (or Space) reopens a task with Edit › Undo where ``ReopenDecision`` allows
    /// it; a task this client cannot reopen says why under its row.
    @ViewBuilder
    private var completedList: some View {
        if let completed {
            scaffold(phase: completed.phase) {
                ContentUnavailableView {
                    Label {
                        CompletedText.emptyTitle
                    } icon: {
                        Image(systemName: "checkmark.circle")
                            .accessibilityHidden(true)
                    }
                } description: {
                    CompletedText.emptyMessage
                }
            } rows: {
                let today = completed.today
                ForEach(completed.days) { day in
                    Section {
                        ForEach(day.tasks) { task in
                            completedRow(task)
                        }
                    } header: {
                        CompletedDayHeading(day: day.day, today: today)
                    }
                }
                Section {
                    // A page at a time (issue #168).
                    if completed.hasMore {
                        CompletedShowMoreButton(model: completed)
                            .selectionDisabled()
                    }
                    CompletedText.footer
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectionDisabled()
                        .accessibilityIdentifier("completed-footer")
                }
            }
        } else {
            MacLocalLoadingList(status: lists.status)
        }
    }

    private func completedRow(_ task: TaskItem, context: TaskRowContext = .standard) -> some View {
        let project = task.projectID.flatMap { lists.projects.project($0) }
        let decision = lists.team.reopenDecision(for: task)
        return VStack(alignment: .leading, spacing: 2) {
            MacTaskRow(
                task: task,
                projectName: project?.name,
                projectColor: project?.color,
                labelNames: lists.labels.names(for: task),
                assigneeName: TeamText.rowName(of: lists.team.rowAssignee(of: task)),
                assigneeAvatar: lists.team.rowAvatar(of: task),
                context: context,
                isSelected: selection.contains(task.id),
                isCompletionEnabled: decision.isAllowed,
                onToggleCompletion: { actions.toggleCompletion(task) },
                onRetrySync: actions.retrySync,
                commands: isReadOnly(task) ? nil : actions.selectionCommands([task]),
                onOpen: { actions.editTitle(task.id) }
            )
            if let refusal = decision.explanation {
                CompletedText.refusal(refusal)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, CompletionButton.titleInset)
                    .padding(.bottom, 4)
                    .accessibilityIdentifier("completed-refusal-\(task.id.rawValue)")
            }
        }
        .tag(task.id)
    }

    @ViewBuilder
    private var search: some View {
        let model = lists.search
        switch model.phase {
        case .idle:
            MacLocalLoadingList(status: lists.status)
        case .searching where model.results.isEmpty:
            MacLocalLoadingList(status: lists.status)
        case .noResults:
            ContentUnavailableView.search(text: model.trimmedQuery)
        case .searching, .results:
            taskList {
                if model.isOffline {
                    Section {
                        Label {
                            Text("You're offline. Results come from the copy on this Mac.", tableName: "Mac")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "wifi.slash")
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondaryText)
                        .selectionDisabled()
                    }
                }
                rows(model.results, context: .standard)
            }
        }
    }

    // MARK: - Building blocks

    /// Placeholders, unavailable, empty or rows, by `phase`, with the banners.
    @ViewBuilder
    private func scaffold<Empty: View, Rows: View>(
        phase: ListPhase,
        @ViewBuilder empty: () -> Empty,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        switch phase {
        case .loading:
            MacLocalLoadingList(status: lists.status)
        case let .unavailable(error):
            MacUnavailableView(error: error) { await lists.status.retryFailedChanges() }
        case .waitingForSignIn:
            WaitingForSignInView()
        case .empty:
            VStack(spacing: 0) {
                if hasBanners {
                    PinnedStatusBanners {
                        banners
                            .padding()
                    }
                }
                empty()
                    .scrollsWhenTooTall()
            }
        case .content:
            taskList(rows: rows)
        }
    }

    /// The failed-write banner, the shared projects lost in a server restore and a stopped move
    /// between shared projects (issue #81), the purge notice (issue #299), the refused changes to
    /// projects, sections and labels (issue #26) and the sync banner, if any.
    @ViewBuilder
    private var banners: some View {
        if hasBanners {
            VStack(spacing: 8) {
                if let failure = lists.undo.failure {
                    MacWriteFailureBanner(failure: failure, undo: lists.undo, tasks: visibleRows)
                }
                MacLocalDataBanner(status: lists.status)
                if let notice = lists.status.restoreAccessNotice {
                    MacRestoreAccessNoticeBanner(notice: notice) {
                        await lists.status.dismissRestoreAccessNotice(notice)
                    }
                }
                if let notice = lists.status.stoppedMoveNotice {
                    MacStoppedMoveNoticeBanner { await lists.status.dismissStoppedMoveNotice(notice) }
                }
                if let notice = lists.status.purgeNotice {
                    MacPurgeNoticeBanner(notice: notice) { await lists.status.dismissPurgeNotice() }
                }
                ForEach(lists.status.refusedStructureChanges) { change in
                    MacRefusedStructureBanner(status: lists.status, change: change)
                }
                if let banner = lists.status.banner {
                    MacStatusBanner(banner: banner) { await lists.status.retryFailedChanges() }
                }
            }
        }
    }

    private var hasBanners: Bool {
        lists.status.banner != nil || lists.undo.failure != nil || lists.status.purgeNotice != nil
            || !lists.status.refusedStructureChanges.isEmpty || lists.status.localDataNotice != nil
            || lists.status.restoreAccessNotice != nil || lists.status.stoppedMoveNotice != nil
    }

    private func taskList<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        // A disclosure button can still own the keyboard after a row click.
        // Transfer focus on list input only, leaving inspector-driven changes alone.
        // The split view can retain this binding after close. Capturing the whole column
        // would keep its lists, Quick Add and the account's repository alive with it.
        let rowSelection = Binding(
            get: { [selection = $selection] in selection.wrappedValue },
            set: { [selection = $selection, focus] ids in
                selection.wrappedValue = ids
                if !ids.isEmpty { focus.wrappedValue = .list }
            })
        return List(selection: rowSelection) {
            if hasBanners {
                Section {
                    banners
                        .selectionDisabled()
                        .listRowSeparator(.hidden)
                }
            }
            rows()
        }
        // A completed row, its circle filled and its title struck through from the tap (TaskRow),
        // animates out once the completion is stored (issue #36); with Reduce Motion the list
        // doesn't animate.
        .animation(reduceMotion ? nil : .default, value: visibleRowIDs)
        .focused(focus, equals: .list)
        .contextMenu(forSelectionType: TaskID.self) { ids in
            // The Task menu's actions, in the order of the iPhone's swipe actions
            // (docs/design.md, "View and edit details", Row actions).
            let tasks = BulkSelection(ids, in: visibleRows).tasks
            if tasks.contains(where: { isReadOnly($0) }) {
                // A project the user may only view (issue #159, Q6): no edit actions.
                copyItem(tasks)
            } else if tasks.count == 1, let task = tasks.first {
                singleTaskMenu(task)
            } else if tasks.count > 1 {
                severalTasksMenu(tasks)
            }
        } primaryAction: { ids in
            // Return or double-click.
            guard ids.count == 1, let id = ids.first else { return }
            actions.editTitle(id)
        }
        .onKeyPress(.space) {
            let tasks = selectedTasks
            guard !tasks.isEmpty, !tasks.contains(where: { isReadOnly($0) }) else { return .ignored }
            if tasks.count == 1, let task = tasks.first {
                actions.toggleCompletion(task)
            } else {
                let commands = actions.selectionCommands(tasks)
                guard commands.canToggleCompletion else { return .ignored }
                commands.toggleCompletion()
            }
            return .handled
        }
        // ← and → hide and show the selected task's subtasks (audit F-6).
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.isEmpty else { return .ignored }
            return outlineKey(press.key)
        }
        .onCopyCommand(perform: copySelection)
        .onDeleteCommand(perform: deleteSelection)
        // Esc clears the selection (issue #194), as in Finder's and Mail's lists.
        .onKeyPress(.escape) {
            guard !selection.isEmpty else { return .ignored }
            selection = []
            return .handled
        }
        .accessibilityIdentifier("task-list")
    }

    /// ← and → on the selected row (``OutlineKeyAction``): the subtasks toggle of its outline,
    /// or up to its parent task. Ignored elsewhere, so the list keeps the key.
    private func outlineKey(_ key: KeyEquivalent) -> KeyPress.Result {
        guard selection.count == 1, let id = selection.first,
            let (entry, parent) = outlineEntries.outlineKeyTarget(id)
        else { return .ignored }
        guard
            let action = OutlineKeyAction(
                forward: OutlineKeyAction.isForward(key, layoutDirection: layoutDirection),
                hasOpenSubtasks: entry.total > entry.done, isExpanded: entry.expanded, parent: parent)
        else { return .ignored }
        switch action {
        case .expand, .collapse:
            withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) { lists.tree.toggle(id) }
        case let .select(parent):
            selection = [parent]
        }
        return .handled
    }

    /// The outline rows the list shows, its sections' rows one after the other, as the rows
    /// have them; none for a list without an outline.
    private var outlineEntries: [TaskTree.Row] {
        guard !isSearching else { return [] }
        switch item {
        case .today:
            return lists.todayOutline.rows
        case .upcoming:
            return lists.upcomingOutline(showingWaiting: showsWaiting).rows
        case .project:
            return project?.outline(in: lists.tree).rows ?? []
        case .inbox:
            return lists.inbox.outline(in: lists.tree).rows
        default:
            return []
        }
    }

    /// Copy: the titles as text, a line each, as Edit › Copy (⌘C) does. Not offered while the
    /// session keeps the content in the windows (issue #81, ``MacContentExport``).
    @ViewBuilder
    private func copyItem(_ tasks: [TaskItem]) -> some View {
        if MacContentExport.isAllowed {
            Button {
                guard MacContentExport.isAllowed else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(TaskTitlePresentation.lines(tasks, locale: locale), forType: .string)
            } label: {
                Text("Copy", tableName: "Mac")
            }
        }
    }

    /// Edit › Copy (⌘C) for the selected tasks; `nil` (dimmed) without any, and while the
    /// session keeps the content in the windows (issue #81).
    private var copySelection: (() -> [NSItemProvider])? {
        let tasks = selectedTasks
        guard !tasks.isEmpty, MacContentExport.isAllowed else { return nil }
        let text = TaskTitlePresentation.lines(tasks, locale: locale)
        return { [NSItemProvider(object: text as NSString)] }
    }

    /// Edit › Delete and ⌫ for the selected tasks: Task › Delete (⌘⌫), so also one undo
    /// step. `nil` (dimmed) when none can be deleted.
    private var deleteSelection: (() -> Void)? {
        let tasks = selectedTasks
        guard !tasks.isEmpty, !tasks.contains(where: { isReadOnly($0) }) else { return nil }
        return actions.selectionCommands(tasks).delete
    }

    /// The context menu of one task.
    @ViewBuilder
    private func singleTaskMenu(_ task: TaskItem) -> some View {
        let commands = actions.selectionCommands([task])
        Button {
            actions.toggleCompletion(task)
        } label: {
            // A skipped occurrence is reopened like a done one, as Undo Skip (issue #417).
            if task.isSkippedOccurrence {
                Text("Undo Skip", tableName: "Mac")
            } else if task.isCompleted {
                Text("Mark as Not Done", tableName: "Mac")
            } else {
                Text("Complete", tableName: "Mac")
            }
        }
        // Issue #188: a task planned by a time sector, in Upcoming's planned part.
        // Schedule › Today's command: the sector is cleared in the same change.
        if item == .upcoming, !isSearching, !task.isCompleted, task.due == nil, task.sector != nil,
            let schedule = commands.schedule
        {
            Button {
                schedule(.today)
            } label: {
                Text("Do Today", tableName: "Mac")
            }
        }
        if let skip = commands.skip {
            Button(action: skip) {
                Text("Skip", tableName: "Mac")
            }
        }
        Menu {
            MacScheduleMenuItems(selection: commands)
        } label: {
            Text("Schedule", tableName: "Mac")
        }
        Menu {
            MacMoveMenuItems(selection: commands)
        } label: {
            Text("Move to Project", tableName: "Mac")
        }
        Menu {
            MacPriorityMenuItems(selection: commands)
        } label: {
            Text("Priority", tableName: "Mac")
        }
        // Move Up and Move Down where the list is ordered by hand (issue #390).
        if !isSearching, item != .today || todayLayout == .list,
            let reorder = TaskReorderActions.mac(task, in: item, projectRows: project?.tasks ?? [], lists: lists)
        {
            TaskReorderMenuItems(actions: reorder)
        }
        Divider()
        Button {
            actions.editTitle(task.id)
        } label: {
            Text("Edit Title", tableName: "Mac")
        }
        copyItem([task])
        if let delete = commands.delete {
            Divider()
            Button(role: .destructive, action: delete) {
                Text("Delete", tableName: "TaskTrees")
            }
        }
    }

    /// The context menu of several selected tasks (issue #194): each item acts on all of
    /// them as one Edit › Undo step.
    @ViewBuilder
    private func severalTasksMenu(_ tasks: [TaskItem]) -> some View {
        let commands = actions.selectionCommands(tasks)
        if commands.canToggleCompletion {
            Button(action: commands.toggleCompletion) {
                if commands.isSkipped {
                    Text("Undo Skip", tableName: "Mac")
                } else if commands.isCompleted {
                    Text("Mark as Not Done", tableName: "Mac")
                } else {
                    Text("Complete", tableName: "Mac")
                }
            }
        }
        if commands.applyWhen != nil {
            Menu {
                MacScheduleMenuItems(selection: commands)
            } label: {
                Text("Schedule", tableName: "Mac")
            }
        }
        Menu {
            MacMoveMenuItems(selection: commands)
        } label: {
            Text("Move to Project", tableName: "Mac")
        }
        Menu {
            MacPriorityMenuItems(selection: commands)
        } label: {
            Text("Priority", tableName: "Mac")
        }
        Divider()
        copyItem(tasks)
        if let delete = commands.delete {
            Divider()
            Button(role: .destructive, action: delete) {
                Text("Delete", tableName: "TaskTrees")
            }
        }
    }

    /// Flat lists, including search results even when searching from the Inbox.
    private func rows(_ tasks: [TaskItem], context: TaskRowContext) -> some View {
        rows(lists.tree.flatRows(tasks), of: tasks, context: context)
    }

    /// `outline`, the rows of `tasks` as the list shows them: Today's, Upcoming's and a project's
    /// from the window's outline (``DayOutline``). Every open task can be dragged (to the sidebar, for
    /// example); `drops` says what a drop between the rows does and which moves VoiceOver
    /// offers (issue #336).
    @ViewBuilder
    private func rows(
        _ outline: [TaskTree.Row], of tasks: [TaskItem], context: TaskRowContext, drops: MacRowDrops = .keepsOrder,
        targets: [TaskMoveTarget] = []
    ) -> some View {
        if case .keepsOrder = drops {
            taskRows(outline, tasks: tasks, context: context, drops: drops, targets: targets)
        } else {
            taskRows(outline, tasks: tasks, context: context, drops: drops, targets: targets)
                .tasksInsertDestination(lists: lists) { dropped, index in
                    await drop(dropped, at: outline.insertionIndex(index, in: tasks), in: tasks, drops)
                }
        }
    }

    private func taskRows(
        _ outline: [TaskTree.Row], tasks: [TaskItem], context: TaskRowContext, drops: MacRowDrops,
        targets: [TaskMoveTarget]
    ) -> some DynamicViewContent {
        ForEach(outline) { entry in
            let task = entry.task
            let heading = drops.heading(of: task)
            // Keep one list row per task. The ordering modifiers branch on the task's
            // permissions. Exposing those branches to List makes it build offscreen rows
            // to count them when opening a large day in Upcoming.
            HStack(spacing: 0) {
                TaskOutlineRow(entry: entry, tree: lists.tree) {
                    let project = task.projectID.flatMap { lists.projects.project($0) }
                    MacTaskRow(
                        task: task,
                        projectName: project?.name,
                        projectColor: project?.color,
                        labelNames: lists.labels.names(for: task),
                        assigneeName: TeamText.rowName(of: lists.team.rowAssignee(of: task)),
                        assigneeAvatar: lists.team.rowAvatar(of: task),
                        context: entry.depth == 0 || context.project != nil ? context : .standard,
                        isSelected: selection.contains(task.id),
                        isCompletionEnabled: !isReadOnly(task),
                        onToggleCompletion: { actions.toggleCompletion(task) },
                        onRetrySync: actions.retrySync,
                        commands: isReadOnly(task) ? nil : actions.selectionCommands([task]),
                        onOpen: { actions.editTitle(task.id) }
                    )
                }
                .macOrdering(
                    task, lists: lists, dayOrder: drops.dayOrder,
                    heading: heading, targets: targets,
                    dragged: { lists.dragged(with: task, selection: selection, in: visibleRows) })
            }
            .tag(task.id)
        }
    }

    // MARK: - Drag and drop (issue #336)

    /// What a drop between the rows of a list does.
    enum MacRowDrops {
        /// Nothing: the list keeps its own order (Today, search, time sectors).
        case keepsOrder
        /// The Inbox's manual order (``InboxModel/headingOrder``).
        case inbox(HeadingOrder)
        /// One project heading, including the unsectioned group, with its tasks by the
        /// heading a row moves in (``ProjectSectionsModel/headingOrders(of:)``).
        case project(ProjectID, SectionID?, HeadingOrders)
        /// A day of Upcoming: the task takes its place in the day order and, from another
        /// day, moves to it (issue #390).
        case day(CalendarDay)
        /// Today's day's tasks or This Evening: the account's day order (issue #390).
        case dayOrder

        /// The page whose day order the rows are in: Today, a day of Upcoming, or none.
        var dayOrder: DayOrderPage? {
            switch self {
            case .dayOrder: .today
            case .day: .upcoming
            case .keepsOrder, .inbox, .project: nil
            }
        }

        /// The rows Move Up and Move Down move `task` among: the Inbox's, or its own heading's
        /// in a project; none where the list keeps its own order.
        func heading(of task: TaskItem) -> HeadingOrder? {
            switch self {
            case let .inbox(order): order
            case let .project(_, _, orders): orders.order(of: task)
            case .keepsOrder, .day, .dayOrder: nil
            }
        }
    }

    private func drop(_ dropped: [TaskItem], at index: Int, in tasks: [TaskItem], _ drops: MacRowDrops) async {
        switch drops {
        case .keepsOrder: break
        case .inbox: _ = await lists.drop(dropped, at: index, in: tasks, heading: .inbox)
        case let .project(id, section, _): _ = await lists.drop(dropped, at: index, in: tasks, heading: .section(id, section))
        case let .day(day): _ = await lists.dropInUpcoming(dropped, at: index, in: tasks, day: day)
        case .dayOrder: _ = await lists.dropInDay(dropped, at: index, in: tasks)
        }
    }

    private func moveTargets() -> [(day: CalendarDay, target: TaskMoveTarget)] {
        lists.upcoming.stripDays.compactMap { entry in
            let day = entry.day
            guard let date = day.start(in: calendar) else { return nil }
            let target = TaskMoveTarget(
                id: day.description, title: Text(date, format: .dateTime.weekday(.wide).day().month(.wide)),
                move: { task in _ = await lists.drop(task, onDay: day) })
            return (day, target)
        }
    }

    /// Upcoming's planned groups switched to their waiting tasks (issue #188), kept with the
    /// window so that its Task menu takes the rows the list shows
    /// (``MacShownTasks/upcomingWaiting``).
    private var showsWaiting: Set<SectorPlan.Group> { shownTasks.upcomingWaiting }

    /// Reuse the day outline's ordered IDs for both row reveal and list animation.
    /// Search replaces the list even when the sidebar still selects a day.
    private var visibleRowIDs: [TaskID] {
        if !isSearching {
            switch item {
            case .today: return lists.todayOutline.taskIDs
            case .upcoming: return lists.upcomingOutline(showingWaiting: showsWaiting).taskIDs
            default: break
            }
        }
        return visibleRows.map(\.id)
    }

    /// The rows this column shows, in display order: Today's and Upcoming's from the
    /// window's outline, as the rows and the window (``MacShell``) take them.
    private var visibleRows: [TaskItem] {
        if isSearching { return lists.search.results }
        switch item {
        case .today: return lists.todayOutline.tasks
        case .inbox: return lists.inboxRows
        case .upcoming: return lists.upcomingOutline(showingWaiting: showsWaiting).tasks
        case .assigned: return lists.assigned.tasks
        case .project: return (project?.visibleTasks(in: lists.tree) ?? []) + (projectCompleted?.tasks ?? [])
        case .completed: return completed?.tasks ?? []
        case .filters, .reporting, .projects, .trash, nil: return []
        }
    }

    /// Whether the task is in a project the user may only view (issue #159).
    private func isReadOnly(_ task: TaskItem) -> Bool {
        lists.team.isReadOnly(task)
    }

    /// The selected tasks among the rows, in display order (``BulkSelection``).
    private var selectedTasks: [TaskItem] {
        BulkSelection(selection, in: visibleRows).tasks
    }
}

extension TaskReorderActions {
    /// Move Up and Move Down of `task` for the Task menu and the context menu: in the Inbox,
    /// in its heading of a project, and in the day order of Today and of Upcoming's days;
    /// none in the other lists. A search has none either.
    /// - Parameter projectRows: The open project's tasks, while one is selected.
    @MainActor
    static func mac(
        _ task: TaskItem, in item: SidebarItem?, projectRows: [TaskItem], lists: TaskLists
    ) -> TaskReorderActions? {
        guard !task.isCompleted else { return nil }
        switch item {
        case .today:
            return .day(task, lists: lists)
        case .inbox:
            return .list(task, in: lists.inbox.headingOrder, lists: lists)
        case .project:
            return .list(task, in: TaskLists.headingRows(of: task, in: projectRows), lists: lists)
        case .upcoming:
            return .day(task, lists: lists, page: .upcoming)
        case .assigned, .filters, .reporting, .projects, .completed, .trash, nil:
            return nil
        }
    }
}

/// A planned group's heading in Upcoming (issue #188): "This week  3 tasks", a header for
/// VoiceOver.
private struct MacPlannedHeading: View {
    let group: SectorPlan.Group
    let count: Int

    @Environment(\.locale) private var locale

    var body: some View {
        ListHeading(
            Text(verbatim: SectorPresentation.groupName(group, locale: locale)),
            detail: Text("\(count) tasks", tableName: "Mac"))
        .accessibilityIdentifier("upcoming-planned-\(group.rawValue)")
    }
}

/// A day heading in Upcoming, named as on iPhone (``UpcomingSchedule/title(for:today:)``):
/// "Tomorrow  12 Mar", "Friday  13 Mar", and for later days "21 March  Sat" (with the
/// year when it is not this year's). VoiceOver reads the short date and weekday in full.
private struct MacDayHeading: View {
    let day: CalendarDay
    let today: CalendarDay

    @Environment(\.calendar) private var calendar

    var body: some View {
        if let date = day.start(in: calendar) {
            let title = UpcomingSchedule.title(for: day, today: today)
            ListHeading(titleText(title, date), detail: detailText(title, date))
            .accessibilityIdentifier("upcoming-day-\(day)")
        }
    }

    private func titleText(_ title: UpcomingDayTitle, _ date: Date) -> Text {
        switch title {
        case .tomorrow:
            Text("Tomorrow", tableName: "Mac")
        case .weekday:
            Text(date, format: .dateTime.weekday(.wide))
        case let .date(showsYear):
            showsYear
                ? Text(date, format: .dateTime.day().month(.wide).year())
                : Text(date, format: .dateTime.day().month(.wide))
        }
    }

    private func detailText(_ title: UpcomingDayTitle, _ date: Date) -> Text {
        switch title {
        case .tomorrow, .weekday:
            Text(date, format: .dateTime.day().month(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.day().month(.wide)))
        case .date:
            Text(date, format: .dateTime.weekday(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide)))
        }
    }
}
#endif
