import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the window around the timeline does with a task.
struct DayTimelineActions<TaskMenu: View> {
    /// New whenever the window makes them again: closures can't be compared.
    let id = UUID()
    let lists: TaskLists
    /// Completes the task, with the window's Undo.
    let complete: (TaskItem) -> Void
    /// The window's own items for a task, below the timeline's.
    @ViewBuilder let taskMenu: (TaskItem) -> TaskMenu
    #if os(macOS)
    /// The window's selected tasks, which the Task menu and the inspector follow.
    let selection: Binding<Set<TaskID>>
    let focus: FocusState<MacFocus?>.Binding
    /// Return or a double-click: edits the title in the inspector.
    let editTitle: (TaskID) -> Void

    func select(_ id: TaskID) {
        selection.wrappedValue = [id]
        focus.wrappedValue = .list
    }

    func isSelected(_ id: TaskID) -> Bool { selection.wrappedValue.contains(id) }
    #endif
}

/// Today on the hours of the day (issue #68, docs/timeline.md): the tasks with a time and the
/// events of the shown calendars as blocks, the free time between them, and above them the
/// tasks without a time.
///
/// A task is moved by dragging it to an hour or into free time, and gets a length by pulling
/// its lower edge. Both have equals without a drag: the block's menu, VoiceOver's actions, the
/// editor (``DayTimelineEditor``), on the Mac the keyboard, and the menu of a free time, which
/// places a task in it. The rules are ``DayTimelinePlanner``'s.
struct DayTimelineView<Banners: View, TaskMenu: View>: View {
    private let actions: DayTimelineActions<TaskMenu>
    @ViewBuilder private let banners: () -> Banners

    @State private var model: DayTimelineModel
    /// The task in the editor.
    @State private var editing: DayTimelineDraft?
    /// What the editor saved, written once its sheet is gone.
    @State private var saved: DayTimelineDraft?
    /// Only what happens reads it, so the page isn't drawn again when it changes.
    @State private var opening = DayTimelineOpening()
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif

    init(
        actions: DayTimelineActions<TaskMenu>, calendarEvents: CalendarEventsModel?,
        @ViewBuilder banners: @escaping () -> Banners
    ) {
        self.actions = actions
        self.banners = banners
        _model = State(initialValue: DayTimelineModel(lists: actions.lists, calendarEvents: calendarEvents))
    }

    var body: some View {
        page
            .sheet(item: $editing, onDismiss: save) { draft in
                DayTimelineEditor(
                    draft: draft, day: model.currentDay,
                    project: model.project(of: draft.task),
                    canReschedule: model.canReschedule(draft.task),
                    canResize: model.canResize(draft.task),
                    keepsDeadline: { model.keepsDeadline($0) }
                ) { draft in
                    saved = draft
                    editing = nil
                }
            }
            #if os(iOS)
        // The iPad's menu bar commands are dimmed under it (audit E-1).
        .coversWindow(while: editing != nil)
            #endif
    }

    /// Writes once the sheet is gone: an encrypted account may have to ask before a change in
    /// a shared project, and nothing may cover that question.
    private func save() {
        guard let saved else { return }
        self.saved = nil
        let model = model
        Task { await model.save(saved) }
    }

    private func edit(_ task: TaskItem) {
        editing = model.draft(for: task)
    }

    // MARK: - The page

    /// The minutes only draw what is in the page again. What they draw must not set the environment of a
    /// menu, as a scroll view or the language does: with a new environment iOS replaces an open menu, and
    /// until SwiftUI has worked out a value's type, it is new every time (``DayTimelineRedraw``).
    private var page: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if !pinsHeader {
                        header
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(Self.headerID)
                            .onScrollVisibilityChange(threshold: 0.01) { opening.headerShows($0) }
                    }
                    eachMinute { day, now in
                        DayTimelineHours(day: day, now: now, model: model, actions: actions, edit: edit)
                            .padding(.horizontal, Spacing.l)
                            #if os(iOS)
                        .onGeometryChange(for: DayTimelineHourPlace?.self) { [calendar] hours in
                            DayTimelineHourPlace(in: day, at: now, calendar: calendar, height: hours.size.height)
                        } action: {
                            opening.hour = $0
                        }
                            #endif
                            .onAppear { opening.pageAppears() }
                            .task(id: opensAtNotice) {
                                // Let the hours take their places first.
                                await Task.yield()
                                guard opening.isFollowed else { return }
                                if opensAtNotice {
                                    proxy.scrollTo(Self.headerID, anchor: .top)
                                } else if let hour = day.firstHour(at: now, calendar: calendar) {
                                    proxy.scrollTo(hour, anchor: .top)
                                }
                            }
                    }
                    .typesettingLanguage(locale.language)
                }
                .padding(.bottom, DayTimelineOpening.bottomSpace)
                #if os(iOS)
                .id(Self.pageID)
                #endif
            }
            #if os(iOS)
            .onScrollGeometryChange(for: DayTimelineReach.self, of: DayTimelineReach.init) { old, new in
                opening.reaches = [old, new]
                if new.leavesRoomEmpty(after: old) { proxy.scrollTo(Self.pageID, anchor: .bottom) }
            }
            .onGeometryChange(for: DayTimelineRoom.self, of: DayTimelineRoom.init) { old, new in
                guard !opensAtNotice, let hour = opening.hourCutOff(from: old, to: new) else { return }
                proxy.scrollTo(hour, anchor: .top)
            }
            #endif
            .pinnedHeader(isPinned: pinsHeader) { header }
            // Before the page is laid out without the notice.
            .onChange(of: opensAtNotice) { opening.noticeChanges(waits: opensAtNotice) }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { opening.userScrolls() }
            }
            #if os(iOS)
            .syncRefreshable()
            #else
            .modifier(DayTimelineKeyboard(model: model, actions: actions, edit: edit, scroll: proxy))
            #endif
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("day-timeline")
    }

    /// `content` of the day, drawn again once a minute.
    private func eachMinute<Content: View>(
        @ViewBuilder _ content: @escaping (DayTimeline, Date) -> Content
    ) -> some View {
        MinuteTimeline { now in
            if let day = model.timeline(at: now) {
                content(day, now)
            }
        }
    }

    /// The tasks without a time stay above the hours, so that they can be dragged to any of
    /// them; with little height or large text they scroll along instead.
    private var pinsHeader: Bool {
        #if os(iOS)
        if verticalSizeClass == .compact { return false }
        #endif
        return !typeSize.isAccessibilitySize
    }

    private static var headerID: String { "timeline-header" }
    #if os(iOS)
    /// All that scrolls, with the room below the last hour.
    private static var pageID: String { "timeline-page" }
    #endif

    /// Whether a notice scrolls along that says once what a server did, until Dismiss: at the hour it
    /// would be far out of sight. Not the sync status, which comes and goes by itself and would keep the
    /// timeline from the hour for as long as the device is offline.
    private var opensAtNotice: Bool {
        let status = actions.lists.status
        return !pinsHeader
            && (status.restoreAccessNotice != nil || status.stoppedMoveNotice != nil || status.purgeNotice != nil)
    }

    private var header: some View {
        eachMinute { day, _ in
            VStack(alignment: .leading, spacing: Spacing.s) {
                banners()
                DayTimelineFilterPicker(day: day, model: model)
                    .redrawnWhenChanged()
                    .padding(.horizontal, Spacing.l)
                DayTimelineTray(day: day, model: model, actions: actions, edit: edit)
                    .redrawnWhenChanged()
            }
            .padding(.vertical, Spacing.s)
        }
    }
}

/// Where the page shows by itself: at the hour, or at a notice that scrolls along above it, as a list
/// does. Only until the user goes somewhere else; what comes or goes then doesn't move the page.
struct DayTimelineOpening: Equatable {
    /// Below the last hour.
    static var bottomSpace: CGFloat { Spacing.xl }

    #if os(iOS)
    /// The hour to go to now.
    var hour: DayTimelineHourPlace?
    /// Whether the page was at its end, before and after that or its size last changed.
    var reaches: [DayTimelineReach] = []
    #endif
    /// Whether the page still goes where it opens.
    private(set) var isFollowed = true
    private var hasScrolled = false
    private var showsHeader = false

    mutating func pageAppears() {
        isFollowed = true
        hasScrolled = false
    }

    mutating func userScrolls() { hasScrolled = true }

    /// The header with the notice came into view or left it.
    mutating func headerShows(_ shows: Bool) { showsHeader = shows }

    /// The first notice came or the last one went. A long one has to be scrolled to its Dismiss, so
    /// the user is still at it while the header shows, and goes on to the hour from there.
    mutating func noticeChanges(waits: Bool) {
        isFollowed = waits ? !hasScrolled : showsHeader
        if isFollowed { hasScrolled = false }
    }

    #if os(iOS)
    /// The hour to go to again when the room for the hours got smaller: the window was turned or resized, or the
    /// header above them grew.
    ///
    /// The page then keeps what is at its top, which is the hour. Not so in the evening: the page ends before
    /// the hour is at the top, so it opened at its end, with earlier hours above. Those would stay, and the
    /// hour would be cut off. Only for a page that is still at its end: wherever else the user went, it stays.
    func hourCutOff(from old: DayTimelineRoom, to new: DayTimelineRoom) -> Date? {
        guard let hour, new.height < old.height, old.visible >= hour.rest,
            // SwiftUI may already have told how it is at the new size.
            reaches.last(where: { $0.visible == old.visible })?.isEnd == true
        else { return nil }
        return hour.date
    }
    #endif
}

#if os(iOS)
/// The hour a timeline opens at, and how much of the page there is from it on.
struct DayTimelineHourPlace: Equatable {
    let date: Date
    let rest: CGFloat

    /// - Parameter height: of all hours of `day`.
    init?(in day: DayTimeline, at now: Date, calendar: Calendar, height: CGFloat) {
        guard let hour = day.firstHour(at: now, calendar: calendar) else { return nil }
        let hours = CGFloat(day.window.upperBound.timeIntervalSince(day.window.lowerBound) / 3600)
        let scale = DayTimelineScale(window: day.window, hourHeight: (height - 2 * DayTimelineScale.inset) / hours)
        date = hour
        rest = scale.height - scale.y(hour) + DayTimelineOpening.bottomSpace
    }
}

/// How much room the hours have.
struct DayTimelineRoom: Equatable {
    let visible: CGFloat
    /// With what the keyboard covers, so it doesn't change this.
    let height: CGFloat

    init(_ page: GeometryProxy) {
        visible = page.size.height
        height = visible + page.safeAreaInsets.bottom
    }
}

/// Whether the page is scrolled to its end, with as much of it as shows.
struct DayTimelineReach: Equatable {
    let visible: CGFloat
    let isEnd: Bool
    /// Scrolled further than that. Not a page that is shorter than the room for it, at its top.
    let isPastEnd: Bool

    init(_ page: ScrollGeometry) {
        // Without the insets.
        visible = page.containerSize.height
        let top = page.contentOffset.y + page.contentInsets.top
        isEnd = top + visible > page.contentSize.height - 1
        isPastEnd = top > 1 && top + visible > page.contentSize.height + 1
    }

    /// Whether there is now more room than the rest of the page fills. The page keeps what is at its top when the
    /// header above the hours gets smaller, as after Dismiss, even if the day then ends far above the lower edge.
    ///
    /// Only the room counts: a page that is pulled past its end with a finger goes back by itself.
    func leavesRoomEmpty(after old: DayTimelineReach) -> Bool { isPastEnd && visible > old.visible }
}
#endif

/// Which project's tasks are named. Nothing while no task of Today is in a project.
private struct DayTimelineFilterPicker: View {
    let day: DayTimeline
    let model: DayTimelineModel

    var body: some View {
        @Bindable var model = model
        let projects = model.filterProjects(in: day)
        if !projects.isEmpty || model.filter != .all {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Picker(selection: $model.filter) {
                    Text("All Projects", tableName: "Timeline").tag(DayTimelineFilter.all)
                    ForEach(projects) { project in
                        Text(verbatim: StructureText.shownName(.project, project.name))
                            .tag(DayTimelineFilter.project(project.id))
                    }
                    if day.hasTasksWithoutProject || model.filter == .noProject {
                        Text("No Project", tableName: "Timeline").tag(DayTimelineFilter.noProject)
                    }
                } label: {
                    Text("Show", tableName: "Timeline")
                }
                .pickerStyle(.menu)
                .fixedSize()
                .accessibilityIdentifier("timeline-filter")
                if model.filter != .all {
                    Text("Other tasks with a time are shown as busy.", tableName: "Timeline")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

extension DayTimelineFilterPicker: Equatable {
    /// Keeps its open menu like ``DayTimelineTaskBlock``.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.day.withoutGaps == rhs.day.withoutGaps && lhs.model === rhs.model
    }
}

// MARK: - Without a time

/// The day's all-day events and the tasks of Today without a time on this day, side by side;
/// below each other at the accessibility text sizes.
private struct DayTimelineTray<TaskMenu: View>: View {
    let day: DayTimeline
    let model: DayTimelineModel
    /// Outside the main actor only `==` reads it, and only its ID, which never changes.
    nonisolated(unsafe) let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !day.untimed.isEmpty || !day.allDayEvents.isEmpty {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Without a Time", tableName: "Timeline")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Spacing.l)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Spacing.s) { cards }
                        .padding(.horizontal, Spacing.l)
                } else {
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: Spacing.s) { cards }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Spacing.l)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("timeline-untimed")
        }
    }

    @ViewBuilder
    private var cards: some View {
        ForEach(day.allDayEvents) { occurrence in
            DayTimelineEventBlock(occurrence: occurrence)
                .modifier(DayTimelineCardShape())
        }
        ForEach(day.untimed) { task in
            DayTimelineCard(task: task, day: day, model: model, actions: actions, edit: edit)
                .redrawnWhenChanged()
                .id(task.id)
        }
    }
}

extension DayTimelineTray: Equatable {
    /// Keeps the cards' open menus like ``DayTimelineTaskBlock``: their scroll view sets the environment.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.day.withoutGaps == rhs.day.withoutGaps && lhs.model === rhs.model && lhs.actions.id == rhs.actions.id
    }
}

/// The size and the surface of one card.
private struct DayTimelineCardShape: ViewModifier {
    var isSelected = false

    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 220
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content
            .padding(Spacing.s)
            .frame(width: typeSize.isAccessibilitySize ? nil : width, alignment: .topLeading)
            .frame(
                maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, maxHeight: .infinity, alignment: .topLeading
            )
            .background(.fill.tertiary, in: .rect(cornerRadius: Radius.small))
            .modifier(DayTimelineSelection(isSelected: isSelected))
    }
}

/// A task without a time: complete it, open it, drag it to an hour, or give it a time in the
/// editor.
private struct DayTimelineCard<TaskMenu: View>: View {
    let task: TaskItem
    let day: DayTimeline
    let model: DayTimelineModel
    /// Outside the main actor only `==` reads it, and only its ID, which never changes.
    nonisolated(unsafe) let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let text = DayTimelineText(locale: locale, calendar: calendar)
        let project = model.project(of: task)
        let canReschedule = model.canReschedule(task)
        HStack(alignment: .top, spacing: Spacing.s) {
            CompletionButton(isCompleted: false, priority: task.priority) { actions.complete(task) }
                .disabled(actions.lists.team.isReadOnly(task))
            DayTimelineTaskLink(task: task, actions: actions) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(taskTitle: task.title, locale: locale)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(3)
                    if let project {
                        DayTimelineProjectName(project: project)
                    }
                    ForEach(text.dates(of: task, today: day.day), id: \.self) { date in
                        Text(verbatim: date)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                    if let minutes = task.estimateMinutes {
                        Text(verbatim: text.length(minutes: minutes))
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .accessibilityActions {
                if canReschedule {
                    Button {
                        edit(task)
                    } label: {
                        Text("Set a Time…", tableName: "Timeline")
                    }
                }
            }
            if canReschedule {
                Button {
                    edit(task)
                } label: {
                    Image(systemName: "clock")
                        .foregroundStyle(.tint)
                        .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Set a time for \(text.title(of: task))", tableName: "Timeline"))
                .accessibilityIdentifier("timeline-schedule-\(task.id.rawValue)")
                #if os(macOS)
                .help(Text("Set a Time…", tableName: "Timeline"))
                #endif
            }
        }
        .modifier(DayTimelineCardShape(isSelected: isSelected))
        .contextMenu {
            DayTimelineTaskMenu(task: task, day: day, model: model, actions: actions, edit: edit)
        }
        .modifier(DayTimelineDragging(task: task, lists: actions.lists, isEnabled: canReschedule))
        .typesettingLanguage(locale.language)
    }

    private var isSelected: Bool {
        #if os(macOS)
        actions.isSelected(task.id)
        #else
        false
        #endif
    }
}

extension DayTimelineCard: Equatable {
    /// Keeps its open menu like ``DayTimelineTaskBlock``.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.task == rhs.task && lhs.day.withoutGaps == rhs.day.withoutGaps && lhs.model === rhs.model
            && lhs.actions.id == rhs.actions.id
    }
}
