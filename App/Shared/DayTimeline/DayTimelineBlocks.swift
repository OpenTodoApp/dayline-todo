import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// MARK: - Tasks

/// A task at its time: its title, the time, and with enough height its project and deadline.
struct DayTimelineTaskBlock<TaskMenu: View>: View {
    let block: DayTimeline.Block
    let task: TaskItem
    /// How high the block is, to leave out what does not fit.
    let height: CGFloat
    let day: DayTimeline
    let model: DayTimelineModel
    /// Outside the main actor only `==` reads it, and only its ID, which never changes.
    nonisolated(unsafe) let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void

    @ScaledMetric(relativeTo: .subheadline) private var lineHeight: CGFloat = 20
    @ScaledMetric(relativeTo: .subheadline) private var barWidth: CGFloat = 4
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let text = DayTimelineText(locale: locale, calendar: calendar)
        let project = model.project(of: task)
        let isEditable = model.canReschedule(task)
        HStack(alignment: .top, spacing: 0) {
            DayTimelineTaskLink(task: task, actions: actions) {
                HStack(alignment: .top, spacing: Spacing.s) {
                    Capsule()
                        .fill(UserColorStyle(project?.color))
                        .frame(width: barWidth)
                    lines(text, project: project)
                }
                .padding(.vertical, Spacing.xxs)
                .padding(.leading, Spacing.xs)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                Text(
                    verbatim: text.label(
                        of: block, task: task,
                        projectName: project.map { StructureText.shownName(.project, $0.name) }))
            )
            .accessibilityActions {
                DayTimelineTimeItems(task: task, day: day, model: model, edit: edit)
                if isEditable {
                    Button {
                        actions.complete(task)
                    } label: {
                        Text("Complete", tableName: "Timeline")
                    }
                }
            }
            .accessibilityIdentifier("timeline-block-\(task.id.rawValue)")
            // In a narrow column the title needs the room; the context menu has the same items.
            if isEditable, block.laneCount < 3 {
                menu(text)
            }
        }
        .background(.fill.secondary, in: .rect(cornerRadius: Radius.small))
        .modifier(DayTimelineSelection(isSelected: isSelected))
        .contextMenu {
            DayTimelineTaskMenu(task: task, day: day, model: model, actions: actions, edit: edit)
        }
        .modifier(DayTimelineDragging(task: task, owner: actions.lists.owner, isEnabled: isEditable))
    }

    private func lines(_ text: DayTimelineText, project: Project?) -> some View {
        // The title's own line, the time, then the project and the deadline.
        let count = Int(height / lineHeight)
        let titleLines = typeSize.isAccessibilitySize && count >= 2 || count >= 4 ? 2 : 1
        return VStack(alignment: .leading, spacing: 0) {
            Text(taskTitle: task.title, locale: locale)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.primary)
                .lineLimit(titleLines)
            if count > titleLines {
                Text(verbatim: text.time(of: block))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
            }
            if count >= titleLines + 2, let project {
                DayTimelineProjectName(project: project)
            }
            if count >= 5, let deadline = task.deadline {
                Text(verbatim: text.deadline(deadline))
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    private func menu(_ text: DayTimelineText) -> some View {
        Menu {
            DayTimelineTaskMenu(task: task, day: day, model: model, actions: actions, edit: edit)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondaryText)
                .frame(width: CompletionButton.minimumHitSize)
                .frame(height: min(height, CompletionButton.minimumHitSize))
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text("Options for \(text.title(of: task))", tableName: "Timeline"))
        .accessibilityIdentifier("timeline-options-\(task.id.rawValue)")
    }

    private var isSelected: Bool {
        #if os(macOS)
        actions.isSelected(task.id)
        #else
        false
        #endif
    }
}

extension DayTimelineTaskBlock: Equatable {
    /// The same block is not drawn again when only the time has moved on, as it does every minute:
    /// iOS builds an open menu again with it, and a tap at that moment does nothing.
    ///
    /// The free time is not shown here. `edit` is always the timeline's own.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.task == rhs.task && lhs.height == rhs.height
            && lhs.day.withoutGaps == rhs.day.withoutGaps && lhs.model === rhs.model
            && lhs.actions.id == rhs.actions.id
    }
}

/// A project's colour and name under a task's title.
struct DayTimelineProjectName: View {
    let project: Project

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            ProjectColorDot(project.color)
            Text(verbatim: StructureText.shownName(.project, project.name))
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
        }
    }
}

/// Opens a task: on iPhone and iPad its detail, as a list row does; on the Mac a click selects
/// it for the inspector and the Task menu, a double-click edits its title.
struct DayTimelineTaskLink<TaskMenu: View, Label: View>: View {
    let task: TaskItem
    let actions: DayTimelineActions<TaskMenu>
    @ViewBuilder let label: () -> Label

    var body: some View {
        #if os(iOS)
        TaskRowLink(task: task.id) {
            label()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        #else
        // No Button: on the Mac it keeps the mouse, and the task could not be dragged by it.
        label()
            .contentShape(.rect)
            .onTapGesture(count: 2) {
                actions.select(task.id)
                actions.editTitle(task.id)
            }
            .simultaneousGesture(TapGesture().onEnded { actions.select(task.id) })
            .accessibilityAddTraits(actions.isSelected(task.id) ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { actions.select(task.id) }
        #endif
    }
}

/// The selected task on the Mac.
struct DayTimelineSelection: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Radius.small)
                    .strokeBorder(.tint, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Lets a task be dragged: to an hour here, or to the sidebar as from any list.
struct DayTimelineDragging: ViewModifier {
    let task: TaskItem
    let owner: RouteOwner
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(TaskDragItem(task, owner: owner))
        } else {
            content
        }
    }
}

// MARK: - Menus

/// Everything a drag does, as buttons: in the block's menu, in its context menu and as
/// VoiceOver's actions. A step goes to the next quarter hour; one that would leave the day is
/// left out.
struct DayTimelineTimeItems: View {
    let task: TaskItem
    let day: DayTimeline
    let model: DayTimelineModel
    let edit: (TaskItem) -> Void

    var body: some View {
        let canReschedule = model.canReschedule(task)
        let canResize = model.canResize(task)
        let hasTime = day.blocks.contains { $0.id == .task(task.id) }
        if canReschedule || canResize {
            Button {
                edit(task)
            } label: {
                Label {
                    Text("Edit Time and Duration…", tableName: "Timeline")
                } icon: {
                    Image(systemName: "clock")
                }
            }
        }
        if canReschedule, hasTime {
            step(.earlier, Text("Move Earlier", tableName: "Timeline"), symbol: "arrow.up")
            step(.later, Text("Move Later", tableName: "Timeline"), symbol: "arrow.down")
        }
        if canResize, hasTime {
            step(.longer, Text("Make Longer", tableName: "Timeline"), symbol: "plus")
            step(.shorter, Text("Make Shorter", tableName: "Timeline"), symbol: "minus")
        }
        if canReschedule, hasTime {
            Button {
                let model = model
                Task { await model.apply(DayTimelineEdit(start: .untimed), to: task.id) }
            } label: {
                Label {
                    Text("Remove Time", tableName: "Timeline")
                } icon: {
                    Image(systemName: "clock.badge.xmark")
                }
            }
        }
    }

    @ViewBuilder
    private func step(_ step: DayTimelineModel.Step, _ title: Text, symbol: String) -> some View {
        if model.canStep(task, step, in: day) {
            Button {
                let model = model
                Task { await model.step(task.id, step) }
            } label: {
                Label {
                    title
                } icon: {
                    Image(systemName: symbol)
                }
            }
        }
    }
}

/// The timeline's items, then the window's own.
struct DayTimelineTaskMenu<TaskMenu: View>: View {
    let task: TaskItem
    let day: DayTimeline
    let model: DayTimelineModel
    let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void

    var body: some View {
        Section {
            DayTimelineTimeItems(task: task, day: day, model: model, edit: edit)
        }
        Section {
            actions.taskMenu(task)
        }
    }
}

// MARK: - Busy time

/// A calendar event at its time, or as a card when it is all day. Read-only: a tap opens it in
/// Calendar, as its row in the list does (``CalendarEventRow``).
struct DayTimelineEventBlock: View {
    let occurrence: CalendarEventOccurrence

    @Environment(\.openURL) private var openURL
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var barWidth: CGFloat = 4

    var body: some View {
        let title = CalendarEventStrings.title(occurrence.event, locale: locale)
        let time = CalendarEventStrings.time(CalendarEventTimeLine(occurrence), locale: locale, calendar: calendar)
        Button {
            CalendarApp.open(occurrence.event, openURL: openURL, calendar: calendar)
        } label: {
            HStack(alignment: .top, spacing: Spacing.s) {
                Capsule()
                    .fill(UserColorStyle(occurrence.event.color))
                    .frame(width: barWidth)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title)
                        .font(.subheadline)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(verbatim: time)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(
                verbatim: CalendarEventStrings.accessibilityLabel(
                    title: title, time: time, calendarTitle: occurrence.event.calendarTitle, locale: locale))
        )
        .accessibilityHint(Text("Opens the event in Calendar", tableName: "CalendarEvents"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { CalendarApp.open(occurrence.event, openURL: openURL, calendar: calendar) }
        .accessibilityIdentifier("timeline-event-\(occurrence.event.id)")
    }
}

/// A task the filter leaves out: only that its time is taken, not which one it is.
struct DayTimelineBusyBlock: View {
    let block: DayTimeline.Block

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let time = DayTimelineText(locale: locale, calendar: calendar).time(of: block)
        Text("Busy", tableName: "Timeline")
            .font(.subheadline)
            .foregroundStyle(.secondaryText)
            .lineLimit(1)
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .background(.fill.quaternary, in: .rect(cornerRadius: Radius.small))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Busy, \(time)", tableName: "Timeline"))
            .accessibilityIdentifier("timeline-busy")
    }
}

// MARK: - Free time

/// Free time: how long it is, and a menu of the tasks without a time to put into it.
struct DayTimelineGap: View {
    let gap: Range<Date>
    let height: CGFloat
    /// The tasks without a time that can get one.
    let tasks: [TaskItem]
    let place: (TaskItem) -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let text = DayTimelineText(locale: locale, calendar: calendar)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Radius.small)
                .strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .accessibilityHidden(true)
            if tasks.isEmpty {
                label(text, showsAdd: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: text.label(ofGap: gap)))
            } else {
                Menu {
                    Section {
                        ForEach(tasks) { task in
                            Button {
                                place(task)
                            } label: {
                                Text(verbatim: text.title(of: task))
                                if let note = note(on: task, text) {
                                    Text(verbatim: note)
                                }
                            }
                        }
                    } header: {
                        Text("Start at \(text.clock(gap.lowerBound))", tableName: "Timeline")
                    }
                } label: {
                    label(text, showsAdd: true)
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: text.label(ofGap: gap)))
                .accessibilityHint(Text("Chooses a task to do then", tableName: "Timeline"))
                .accessibilityIdentifier("timeline-gap")
            }
        }
    }

    private func label(_ text: DayTimelineText, showsAdd: Bool) -> some View {
        HStack(spacing: Spacing.xs) {
            if showsAdd {
                Image(systemName: "plus.circle")
                    .foregroundStyle(.tint)
            }
            Text("\(text.length(gap)) free", tableName: "Timeline")
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .font(.footnote)
        .padding(.horizontal, Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.labelHeight(in: height))
        .contentShape(.rect)
    }

    /// How much of a free time this tall the label with its menu takes, from the top.
    static func labelHeight(in height: CGFloat) -> CGFloat { min(height, 44) }

    /// The task's length, and whether it is too long for this free time. It can be placed
    /// anyway: the day may overlap.
    private func note(on task: TaskItem, _ text: DayTimelineText) -> String? {
        guard let minutes = task.estimateMinutes else { return nil }
        let length = text.length(minutes: minutes)
        guard TimeInterval(minutes * 60) > gap.upperBound.timeIntervalSince(gap.lowerBound) else { return length }
        return String(localized: "\(length), longer than this free time", table: "Timeline", locale: locale)
    }
}

extension DayTimelineGap: Equatable {
    /// Keeps its open menu like ``DayTimelineTaskBlock``. `place` puts a task at the start of `gap`.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.gap == rhs.gap && lhs.height == rhs.height && lhs.tasks == rhs.tasks
    }
}

#if os(macOS)
// MARK: - The Mac's keyboard

/// The timeline with the keyboard, like the lists: ↑ and ↓ choose a task, Space completes it,
/// Return edits its title, Esc clears the selection. ⌥↑ and ⌥↓ move it by a quarter hour, with
/// Shift they make it shorter and longer, and ⌥Return opens the editor for both.
struct DayTimelineKeyboard<TaskMenu: View>: ViewModifier {
    let model: DayTimelineModel
    let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void
    let scroll: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused(actions.focus, equals: .list)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                arrow(press)
            }
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard let task = selected else { return .ignored }
                if press.modifiers.contains(.option) { edit(task) } else { actions.editTitle(task.id) }
                return .handled
            }
            .onKeyPress(.space) {
                guard let task = selected, !actions.lists.team.isReadOnly(task) else { return .ignored }
                actions.complete(task)
                return .handled
            }
            .onKeyPress(.escape) {
                guard !actions.selection.wrappedValue.isEmpty else { return .ignored }
                actions.selection.wrappedValue = []
                return .handled
            }
    }

    /// The tasks from the first without a time to the last of the day.
    private var tasks: [TaskItem] {
        guard let day = model.currentDay else { return [] }
        return day.untimed + day.blocks.compactMap(\.task)
    }

    private var selected: TaskItem? {
        let selection = actions.selection.wrappedValue
        guard selection.count == 1 else { return nil }
        return tasks.first { selection.contains($0.id) }
    }

    private func arrow(_ press: KeyPress) -> KeyPress.Result {
        let isUp = press.key == .upArrow
        if press.modifiers.contains(.command) || press.modifiers.contains(.control) { return .ignored }
        if press.modifiers.contains(.option) {
            guard let task = selected else { return .ignored }
            let resizes = press.modifiers.contains(.shift)
            guard resizes ? model.canResize(task) : model.canReschedule(task) else { return .ignored }
            let step: DayTimelineModel.Step = resizes ? (isUp ? .shorter : .longer) : (isUp ? .earlier : .later)
            let model = model
            Task { await model.step(task.id, step) }
            return .handled
        }
        let tasks = tasks
        guard !tasks.isEmpty else { return .ignored }
        let current = selected.flatMap { task in tasks.firstIndex { $0.id == task.id } }
        let next = current.map { isUp ? max($0 - 1, 0) : min($0 + 1, tasks.count - 1) } ?? (isUp ? tasks.count - 1 : 0)
        actions.selection.wrappedValue = [tasks[next].id]
        scroll.scrollTo(tasks[next].id)
        return .handled
    }
}
#endif
