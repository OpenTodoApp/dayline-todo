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
    /// The day order can't change there (``EncryptedSession``).
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    private var model: TodayModel { lists.today }

    /// The snapshot tests' fixed time (``EnvironmentValues/fixedNow``); `nil` (the clock)
    /// in the app.
    @Environment(\.fixedNow) private var fixedNow

    /// Plan Today is open (issue #45).
    @State private var isPlanning = false

    /// Now on the account's day (``DayStart``): the subtitle names the day the list shows.
    private var accountNow: Date {
        DayStart(minutes: dayStartMinutes).accountTime(fixedNow ?? Date(), in: calendar)
    }

    /// The account's today (``UpcomingModel/today``, which follows the day start).
    private var today: CalendarDay { lists.upcoming.today }

    var body: some View {
        let events = calendarEvents?.occurrences(on: today) ?? []
        // The rows, Select mode, the iPad's selection and arrow keys, the focus given back after
        // a detail and the scroll position take the same outline, worked out once per state of
        // the list and of the window's open subtasks (U6).
        let outline = lists.todayOutline
        TaskListScaffold(
            phase: model.phase.showingCalendarEvents(!events.isEmpty),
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
        .calendarEventDays(calendarEvents, through: today)
        .navigationTitle(Text("Today"))
        // At the accessibility text sizes the weekday and month are abbreviated, so the
        // one-line subtitle never cuts the month ("Samstag, 12. Dezem…", issue #409);
        // VoiceOver reads the full date.
        .navigationSubtitle(
            Text(accountNow, format: HeaderDateFormat.style(isAccessibilitySize: typeSize.isAccessibilitySize))
                .accessibilityLabel(Text(accountNow, format: HeaderDateFormat.full))
        )
        // Plan Today (issue #45), Select (issue #366) and, while someone else shares a
        // project, "Show tasks assigned to others" (issue #159).
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ListMoreMenu(
                    team: lists.team, planToday: model.buckets.isEmpty ? nil : { isPlanning = true })
            }
        }
        .planToday(isPresented: $isPlanning, lists: lists)
        // When sheet (WP-37b) for Overdue › Reschedule and the rows' Schedule.
        .whenPickerHost(lists: lists)
        .phoneTaskSelection(lists: lists, rows: outline.tasks)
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
        } else if isEncryptedSession {
            orderedRows(outline)
        } else {
            orderedRows(outline)
                .taskInsertDestination(lists: lists) { task, index in
                    _ = await lists.dropInDay(
                        task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks)
                }
                .taskMove(outline.map(\.task)) { task, index in
                    _ = await lists.dropInDay(
                        task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks)
                }
        }
    }

    /// The rows of the day's tasks or This Evening.
    private func orderedRows(_ outline: [TaskTree.Row]) -> some DynamicViewContent {
        ForEach(outline) { entry in
            let task = entry.task
            TaskOutlineRow(entry: entry, tree: lists.tree) {
                row(task, context: entry.depth == 0 ? .today : .standard)
                    .dayOrdering(task, lists: lists)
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
                let outline = lists.tree.rows(model.tasks)
                ForEach(outline) { entry in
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
                        .taskOrdering(task, lists: lists, list: model.tasks)
                    }
                }
                .taskInsertDestination(lists: lists) { task, index in
                    _ = await lists.drop(task, at: outline.insertionIndex(index, in: model.tasks), in: model.tasks, heading: .inbox)
                }
                .taskMove(outline.map(\.task)) { task, index in
                    _ = await lists.drop(task, at: outline.insertionIndex(index, in: model.tasks), in: model.tasks, heading: .inbox)
                }
            }
            // A list without a heading has no hairline above its first row (design review L-6).
            .listSectionSeparator(.hidden, edges: .top)
        }
        .navigationTitle(Text("Inbox"))
        .navigationSubtitle(model.tasks.isEmpty ? Text(verbatim: "") : Text("\(model.tasks.count) to sort"))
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
