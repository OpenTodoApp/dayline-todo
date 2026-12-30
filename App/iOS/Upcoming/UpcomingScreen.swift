#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import SwiftUI

/// Upcoming (docs/design.md, "Upcoming"; docs/ux-concept.md §3.2): open tasks listed
/// after today, by day, from the local copy (`Repository.upcoming()`). The next seven
/// days are always listed, free ones with "Nothing planned"; later days only when
/// they have tasks (``UpcomingSchedule``) or calendar events (issue #322). A task with a deadline but no due date is
/// listed on its deadline day (``UpcomingGrouping``). Rows leave out the date the
/// heading names (`TaskRowContext.upcoming`).
///
/// After the days, **Time sectors**: the tasks planned by a week, month or quarter and no
/// date, under upstream's groups (``UpcomingPlannedSections``, issue #188).
///
/// The week strip sits in the top bar slot: tapping a day scrolls the list there, and
/// scrolling moves the mark to the first day below the strip (``UpcomingModel/select(_:)``,
/// ``UpcomingModel/visibleDaysChanged(_:)``). The marked day is where the accessory's
/// Add task captures; each day also has its own Add task row.
///
/// The title is always inline (issue #132): a large title belongs to the list and moves with
/// it when it is pulled down to refresh, while the strip stays with the bar, so the title ran
/// into the strip.
struct UpcomingScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?

    @State private var scrollRequest: String?
    /// The days whose headings the list has on screen, also under the bar.
    @State private var listedDays: Set<CalendarDay> = []
    /// The days whose headings were last seen under the bar. Kept apart from
    /// ``listedDays``: a heading that leaves the list and comes back in the same place reports
    /// no change of its geometry.
    @State private var daysUnderBar: Set<CalendarDay> = []
    /// Where the week strip ends, in the window: a heading above it is under the bar.
    @State private var barEdge: CGFloat = 0
    @State private var showsWaiting: Set<SectorPlan.Group> = []
    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.calendar) private var calendar
    /// The device's calendar events above each day's tasks, when turned on (issue #322).
    @Environment(\.calendarEvents) private var calendarEvents

    private var model: UpcomingModel { lists.upcoming }

    /// The days the list shows: those with tasks and the fixed week, and the later days
    /// that list only calendar events (issue #322).
    private var sections: [UpcomingSection] {
        model.sections(addingEventDays: calendarEvents?.eventDays(after: model.today) ?? [])
    }

    /// The list's phase: a week without tasks but with events is not empty.
    private func phase(of sections: [UpcomingSection]) -> ListPhase {
        model.phase.showingCalendarEvents(calendarEvents?.hasEvents(on: sections.map(\.day)) ?? false)
    }

    var body: some View {
        let sections = sections
        let phase = phase(of: sections)
        // The rows, Select mode, the iPad's selection and arrow keys, the focus given back after
        // a detail and the scroll position take the same outline, worked out once per state of
        // the list, of the window's open subtasks and of the waiting tasks shown (U6).
        let outline = lists.upcomingOutline(showingWaiting: showsWaiting)
        TaskListScaffold(
            phase: phase,
            status: lists.status,
            rowIDs: outline.rowIDs,
            taskIDs: outline.taskIDs,
            scrollAnchor: $scrollAnchor,
            scrollRequest: $scrollRequest
        ) {
            emptyState
        } rows: {
            ForEach(sections) { section in
                daySection(section, rows: outline.rows(of: .day(section.day)))
            }
            // Issue #188: tasks planned by a time sector and no date, after the days.
            UpcomingPlannedSections(lists: lists, showsWaiting: $showsWaiting, barEdge: barEdge)
        }
        // "Shows the specified content as a custom bar beside the modified view. …
        // Additionally, it extends the edge effect of any scroll views affected by the
        // inset safe area." (SwiftUI documentation, `safeAreaBar(edge:alignment:spacing:content:)`)
        .safeAreaBar(edge: .top) {
            if phase == .content {
                UpcomingWeekStrip(days: model.stripDays, selection: model.effectiveSelection) { day in
                    model.select(day)
                    scrollRequest = Self.sectionID(day)
                } onDrop: { [lists] day, items in
                    // A task dropped on a day moves there, its time kept (issue #336).
                    lists.performDrop(items) { task in _ = await lists.drop(task, onDay: day) }
                }
                .onGeometryChange(for: CGFloat.self) { strip in
                    strip.frame(in: .global).maxY
                } action: { barEdge = $0 }
            }
        }
        .onChange(of: listedDays.subtracting(daysUnderBar)) { _, days in
            model.visibleDaysChanged(days)
        }
        // Only a drag hands the mark back to the scroll position; the scroll to a
        // tapped day is `.animating`, a tap on a row only `.tracking`.
        .onScrollPhaseChange { _, phase in
            if phase == .interacting {
                model.userDidScroll()
            }
        }
        // The events through the last day the list shows for tasks (a later day with only
        // events is not read).
        .calendarEventDays(calendarEvents, through: model.sections.last?.day ?? model.today)
        .navigationTitle(Text("Upcoming", tableName: "Upcoming"))
        .toolbarTitleDisplayMode(.inline)
        .listSubtitle(monthSubtitle)
        // Select (issue #366) and, while someone else shares a project, "Show tasks
        // assigned to others" (issue #159).
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ListMoreMenu(team: lists.team)
            }
        }
        .phoneTaskSelection(lists: lists, rows: outline.tasks)
    }

    /// `section` with `outline`, its rows in Upcoming's outline (none for a day with only
    /// calendar events).
    private func daySection(_ section: UpcomingSection, rows outline: [TaskTree.Row]) -> some View {
        let events = calendarEvents?.occurrences(on: section.day) ?? []
        return Section {
            // The day's events first, read-only, as in Things (issue #322); a day with
            // events is not "Nothing planned".
            CalendarEventListRows(occurrences: events)
            if section.tasks.isEmpty {
                if events.isEmpty {
                    Text("Nothing planned", tableName: "Upcoming")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                        .accessibilityIdentifier(Self.freeRowID(section.day))
                        .id(Self.freeRowID(section.day))
                        .taskDropDestination(lists: lists) { task in _ = await lists.drop(task, onDay: section.day) }
                }
            } else {
                ForEach(outline) { entry in
                    let task = entry.task
                    TaskOutlineRow(entry: entry, tree: lists.tree) {
                        // The heading names the day: the row leaves the date out (a timed
                        // task keeps its time) and a deadline on it only says "Deadline".
                        TaskListRow(
                            task: task,
                            projectName: model.projectName(for: task),
                            projectColor: task.projectID.flatMap { lists.projects.project($0) }?.color,
                            labelNames: lists.labels.names(for: task),
                            context: entry.depth == 0 ? .upcoming(section.day) : .standard,
                            onToggleCompletion: { await model.toggleCompletion(of: task) },
                            onRetrySync: { await lists.status.retryFailedChanges() }
                        )
                        // Drag within the day or to another day, Move Up and Move Down in the
                        // day order Upcoming shares with Today (issue #390), or Move to… a day
                        // of the week strip (issue #336).
                        .taskOrdering(
                            task, lists: lists, heading: nil, targets: dayTargets(except: section.day), dayOrder: .upcoming)
                    }
                }
                // A drop among a day's rows places the task there in the day order; from
                // another day it also moves to this day, as one undo step.
                .taskInsertDestination(lists: lists) { task, index in
                    _ = await lists.dropInUpcoming(task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks, day: section.day)
                }
                .taskMove(outline.map(\.task)) { task, index in
                    _ = await lists.dropInUpcoming(task, at: outline.insertionIndex(index, in: section.tasks), in: section.tasks, day: section.day)
                }
            }
            if let quickAdd {
                UpcomingAddTaskRow(day: section.day) {
                    model.select(section.day)
                    quickAdd.present(in: .day(section.day))
                }
            }
        } header: {
            UpcomingDayHeading(day: section.day, title: model.title(for: section.day))
                .taskDropDestination(lists: lists) { task in _ = await lists.drop(task, onDay: section.day) }
                .hiddenUnderBar(endingAt: barEdge)
                .onGeometryChange(for: Bool.self) { [barEdge] heading in
                    heading.isBelowBar(endingAt: barEdge)
                } action: { isBelow in
                    if isBelow { daysUnderBar.remove(section.day) } else { daysUnderBar.insert(section.day) }
                }
                .onAppear { listedDays.insert(section.day) }
                .onDisappear { listedDays.remove(section.day) }
        }
        .id(Self.sectionID(section.day))
    }

    /// Move to…: the week strip's days but the row's own (issue #336).
    private func dayTargets(except current: CalendarDay) -> [TaskMoveTarget] {
        TaskMoveChoices.days(model.stripDays.map(\.day), except: current).compactMap { day in
            guard let date = day.start(in: calendar) else { return nil }
            return TaskMoveTarget(
                id: day.description, title: Text(date, format: .dateTime.weekday(.wide).day().month(.wide)),
                move: { task in _ = await lists.drop(task, onDay: day) })
        }
    }

    /// No task after today and none planned by a time sector: one sentence and Add task
    /// (on tomorrow).
    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text("Nothing planned for the next days", tableName: "Upcoming")
            } icon: {
                Image(systemName: "calendar")
            }
        } description: {
            Text("Tasks with a date after today, or planned for a week, month or quarter, show up here.",
                 tableName: "Upcoming")
        } actions: {
            if let quickAdd {
                Button {
                    quickAdd.present(in: .day(model.effectiveSelection))
                } label: {
                    Label {
                        Text("Add Task", tableName: "Upcoming")
                    } icon: {
                        Image(systemName: "plus")
                    }
                    .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("upcoming-empty-add")
            }
        }
    }

    /// "March 2026": the month of the marked day.
    private var monthSubtitle: Text? {
        guard let date = model.effectiveSelection.start(in: calendar) else { return nil }
        return Text(date, format: .dateTime.month(.wide).year())
    }

    static func sectionID(_ day: CalendarDay) -> String { "upcoming-day-\(day)" }
    static func freeRowID(_ day: CalendarDay) -> String { "upcoming-free-\(day)" }
}

#Preview("Upcoming") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        UpcomingScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}

#Preview("Upcoming, German, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        UpcomingScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Upcoming, empty") {
    let lists = TaskLists(repository: FixtureScenario.empty.makeRepository())
    NavigationStack {
        UpcomingScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}
#endif
