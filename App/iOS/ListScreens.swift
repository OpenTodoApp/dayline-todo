#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Today: Overdue at the top, the day's tasks, then This Evening below them (WP-27b,
/// ``TodayModel/sections``). Overdue is said in text on each row ("Overdue since
/// yesterday"), not only by colour.
struct TodayScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?

    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The account's day start: the subtitle names the day the list shows.
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes
    /// The device's calendar events above the tasks, when turned on (issue #322).
    @Environment(\.calendarEvents) private var calendarEvents

    private var model: TodayModel { lists.today }

    /// The open server and workspace, which the subtitle names after the date.
    @Environment(\.accountPlace) private var place
    @Environment(\.locale) private var locale

    /// The snapshot tests' fixed time (``EnvironmentValues/fixedNow``); `nil` (the clock)
    /// in the app.
    @Environment(\.fixedNow) private var fixedNow

    /// Plan Today is open (issue #45).
    @State private var isPlanning = false
    /// The list or the timeline (issue #68).
    @AppStorage(TodayLayout.key, store: TodayLayoutPreference.store) private var layout = TodayLayout.list
    @Environment(\.wideTaskList) private var wideTaskList

    /// Now on the account's day (``DayStart``): the subtitle names the day the list shows.
    private var accountNow: Date {
        DayStart(minutes: dayStartMinutes).accountTime(fixedNow ?? Date(), in: calendar)
    }

    private var abbreviatesDate: Bool {
        guard let place, !typeSize.isAccessibilitySize else { return typeSize.isAccessibilitySize }
        return !place.leavesRoom(for: accountNow.formatted(HeaderDateFormat.full.locale(locale)), at: typeSize)
    }

    /// The account's today (``UpcomingModel/today``, which follows the day start).
    private var today: CalendarDay { lists.upcoming.today }

    var body: some View {
        let events = calendarEvents?.occurrences(on: today) ?? []
        // The rows, Select mode, the iPad's selection and arrow keys, the focus given back after
        // a detail and the scroll position take the same outline, worked out once per state of
        // the list and of the window's open subtasks (U6).
        let outline = lists.todayOutline
        let phase = model.phase.showingCalendarEvents(!events.isEmpty)
        Group {
            // Loading, unavailable and empty look the same either way.
            if layout == .timeline, phase == .content {
                timeline
            } else {
                list(outline, events: events, phase: phase)
            }
        }
        .calendarEventDays(calendarEvents, through: today)
        .navigationTitle(Text("Today"))
        // At the accessibility text sizes the weekday and month are abbreviated, so the
        // one-line subtitle never cuts the month ("Samstag, 12. Dezem…", issue #409);
        // VoiceOver reads the full date. The open server or workspace after it needs the room
        // as well.
        .listSubtitle(
            Text(accountNow, format: HeaderDateFormat.style(isAccessibilitySize: abbreviatesDate)),
            spoken: Text(accountNow, format: HeaderDateFormat.full)
        )
        // Plan Today (issue #45), Select (issue #366) and, while someone else shares a
        // project, "Show tasks assigned to others" (issue #159).
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ListMoreMenu(
                    team: lists.team, planToday: model.buckets.isEmpty ? nil : { isPlanning = true },
                    layout: $layout)
            }
        }
        .planToday(isPresented: $isPlanning, lists: lists)
        // When sheet (WP-37b) for Overdue › Reschedule and the rows' Schedule.
        .whenPickerHost(lists: lists)
        .phoneTaskSelection(lists: lists, rows: outline.tasks)
    }

    /// The day's tasks as rows, with the calendar's events above them.
    private func list(
        _ outline: DayOutline<TodayGroup>, events: [CalendarEventOccurrence], phase: ListPhase
    ) -> some View {
        TaskListScaffold(
            phase: phase,
            status: lists.status,
            rowIDs: outline.rowIDs,
            taskIDs: outline.taskIDs,
            scrollAnchor: $scrollAnchor
        ) {
            CaptureEmptyState(kind: .today, context: .today)
        } rows: {
            // The day's events first, read-only, as in Things (issue #322).
            if !events.isEmpty {
                Section {
                    CalendarEventListRows(occurrences: events)
                }
                .accessibilityIdentifier("today-calendar-events")
            }
            if !events.isEmpty && model.buckets.isEmpty { CalendarDayFinish() }
            ForEach(outline.sections) { section in
                Section {
                    rows(section)
                } header: {
                    header(for: section.group)
                }
                // No hairline above the first row where the day's tasks have no heading
                // (design review L-6).
                .listSectionSeparator(.hidden, edges: .top)
            }
        }
    }

    /// The day on its hours (issue #68), with the same banners as the list. The iPad's open
    /// task follows it as it follows a list (``WideTaskListActions``).
    private var timeline: some View {
        let ids = model.tasks.map(\.id)
        let actions = DayTimelineActions(lists: lists) { task in
            Task { await model.toggleCompletion(of: task) }
        } taskMenu: { task in
            timelineMenu(task)
        }
        return DayTimelineView(actions: actions, calendarEvents: calendarEvents) {
            AccountPlaceLine()
                .padding(.horizontal, Spacing.l)
            SignInAgainBanners()
            ListStatusBanners(status: lists.status)
        }
        .id(lists.owner)
        .onAppear { wideTaskList?.listAppeared(with: ids) }
        .onChange(of: ids) { _, ids in wideTaskList?.rowsChanged(to: ids) }
    }

    /// What a block's menu offers besides its time; the task's detail has the rest.
    @ViewBuilder
    private func timelineMenu(_ task: TaskItem) -> some View {
        if !lists.team.isReadOnly(task) {
            Button {
                Task { await model.toggleCompletion(of: task) }
            } label: {
                Label {
                    Text("Complete", tableName: "Timeline")
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            }
        }
        OpenTaskInWindowButton(task: task.id)
    }

    /// Overdue and This Evening always have a heading. The title already says Today,
    /// so the day's tasks get one only to separate them from Overdue above.
    @ViewBuilder
    private func header(for group: TodayGroup) -> some View {
        switch group {
        case .overdue:
            WhenOverdueHeader(tasks: model.buckets.overdue, lists: lists, title: Text("Overdue"))
        case .today:
            if !model.buckets.overdue.isEmpty {
                ListHeading(Text("Today"))
            }
        case .evening:
            ListHeading(Text("This Evening"), symbol: "moon.stars")
                .accessibilityIdentifier("today-evening-heading")
        }
    }

    /// The rows of a group. The day's tasks and This Evening are ordered by hand (issue
    /// #390): drag a row, or Move Up and Move Down in its menu and for VoiceOver; the
    /// order is the account's day order, shared with the web app, and the first move
    /// under another order switches Today to it. Overdue keeps its order.
    @ViewBuilder
    private func rows(_ section: DayOutline<TodayGroup>.Section) -> some View {
        let outline = section.rows
        if section.group == .overdue {
            ForEach(outline) { entry in
                let task = entry.task
                TaskOutlineRow(entry: entry, tree: lists.tree) {
                    row(task, context: entry.depth == 0 ? .overdueGroup : .standard)
                }
            }
        } else {
            ForEach(outline) { entry in
                let task = entry.task
                TaskOutlineRow(entry: entry, tree: lists.tree) {
                    row(task, context: entry.depth == 0 ? .today : .standard)
                        .dayOrdering(task, lists: lists)
                }
            }
            .taskInsertDestination(lists: lists) { task, index in
                _ = await lists.dropInDay(task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks)
            }
            .taskMove(outline.map(\.task)) { task, index in
                _ = await lists.dropInDay(task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks)
            }
        }
    }

    /// Every row has the row actions (#64), Schedule included. The title says Today, so
    /// a due today shows only its time (`TaskRowContext.today`); the Overdue group uses its shorter dates.
    private func row(_ task: TaskItem, context: TaskRowContext) -> some View {
        let project = task.projectID.flatMap { lists.projects.project($0) }
        return TaskListRow(
            task: task,
            projectName: project?.name,
            projectColor: project?.color,
            labelNames: lists.labels.names(for: task),
            context: context,
            onToggleCompletion: { await model.toggleCompletion(of: task) },
            onRetrySync: { await lists.status.retryFailedChanges() }
        )
    }
}

/// Inbox: tasks without a project and without a plan, where capture lands.
struct InboxScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?

    private var model: InboxModel { lists.inbox }

    var body: some View {
        TaskListScaffold(
            phase: model.phase,
            status: lists.status,
            rowIDs: lists.inboxRows.map(\.id.rawValue),
            scrollAnchor: $scrollAnchor
        ) {
            CaptureEmptyState(kind: .inbox, context: .inbox)
        } rows: {
            Section {
                let outline = model.outline(in: lists.tree)
                ForEach(outline.rows) { entry in
                    let task = entry.task
                    TaskOutlineRow(entry: entry, tree: lists.tree) {
                        // Inbox tasks have no project.
                        TaskListRow(
                            task: task,
                            projectName: nil,
                            labelNames: lists.labels.names(for: task),
                            onToggleCompletion: { await model.toggleCompletion(of: task) },
                            onRetrySync: { await lists.status.retryFailedChanges() }
                        )
                        // Drag to reorder, or Move Up and Move Down (issues #336, #390).
                        .taskOrdering(task, lists: lists, heading: model.headingOrder)
                    }
                }
                .taskInsertDestination(lists: lists) { task, index in
                    let destination = outline.rows.insertionIndex(index, in: model.tasks)
                    _ = await lists.drop(task, at: destination, in: model.tasks, heading: .inbox)
                }
                .taskMove(outline.tasks) { task, index in
                    let destination = outline.rows.insertionIndex(index, in: model.tasks)
                    _ = await lists.drop(task, at: destination, in: model.tasks, heading: .inbox)
                }
            }
            // A list without a heading has no hairline above its first row (design review L-6).
            .listSectionSeparator(.hidden, edges: .top)
        }
        .navigationTitle(Text("Inbox"))
        .listSubtitle(model.tasks.isEmpty ? nil : Text("\(model.tasks.count) to sort"))
        // Select (issue #366).
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ListMoreMenu()
            }
        }
        .phoneTaskSelection(lists: lists, rows: lists.inboxRows)
    }
}

/// The empty Today and Inbox with their own Add Task button (``EmptyState``).
///
/// At the accessibility text sizes the symbol, title and sentence are taller than the
/// screen and scroll, and the button at their end would start out under the shell's Add
/// Task accessory, which offers the same capture in the same list and never scrolls away.
/// So while that accessory is shown, the empty state leaves its own button out at those
/// sizes. Without the accessory (and at every other text size) the button stays.
private struct CaptureEmptyState: View {
    let kind: EmptyState.Kind
    let context: QuickAddContext

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.showsCaptureAccessory) private var showsCaptureAccessory

    var body: some View {
        EmptyState(kind, onAddTask: addTask)
    }

    private var addTask: (() -> Void)? {
        guard let quickAdd, !(typeSize.isAccessibilitySize && showsCaptureAccessory) else { return nil }
        return { quickAdd.present(in: context) }
    }
}

extension EnvironmentValues {
    /// `true` where the iPhone shell shows its Add Task and Undo accessory below the list
    /// (``PhoneTabs``, ``WideSidebarLayout``); `false` outside the shell and where the
    /// accessory is off.
    @Entry var showsCaptureAccessory = false
}

#endif
