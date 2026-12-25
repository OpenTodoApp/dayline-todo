import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension DayTimeline {
    /// The full hours shown, in elapsed time: 23 or 25 on the days the clocks change.
    func hours(in calendar: Calendar) -> [Date] {
        guard var hour = day.start(in: calendar) else { return [] }
        var hours: [Date] = []
        while hour < window.upperBound {
            if hour >= window.lowerBound { hours.append(hour) }
            hour.addTimeInterval(3600)
        }
        return hours
    }

    /// The day without what moves on with the time.
    var withoutGaps: DayTimeline {
        var day = self
        day.gaps = []
        return day
    }

    /// The hour to show first: the one before `now`, so that what is going on is in view.
    func firstHour(at now: Date, calendar: Calendar) -> Date? {
        let hours = hours(in: calendar)
        return hours.last { $0 <= now.addingTimeInterval(-3600) } ?? hours.first
    }
}

#if os(iOS)
/// A part of the hours, across their whole width.
private struct DayTimelineItemPlace: Shape {
    let top: CGFloat
    let height: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: height))
    }
}
#endif

/// The hours of the day with everything that has a time.
struct DayTimelineHours<TaskMenu: View>: View {
    let day: DayTimeline
    let now: Date
    let model: DayTimelineModel
    let actions: DayTimelineActions<TaskMenu>
    let edit: (TaskItem) -> Void

    /// What the day shows from top to bottom, which is also VoiceOver's order.
    private enum Item: Identifiable {
        enum ID: Hashable {
            case block(DayTimeline.Block.ID)
            /// By its end: the start of the first one moves on with the time.
            case gap(until: Date)
        }

        case block(DayTimeline.Block)
        case gap(Range<Date>)

        var id: ID {
            switch self {
            case let .block(block): .block(block.id)
            case let .gap(gap): .gap(until: gap.upperBound)
            }
        }

        var start: Date {
            switch self {
            case let .block(block): block.shown.lowerBound
            case let .gap(gap): gap.lowerBound
            }
        }
    }

    /// A task whose lower edge is being pulled.
    private struct Resizing: Equatable {
        var id: TaskID
        var minutes: Int
    }

    /// Where a task dragged over the hours would start.
    @State private var target: Date?
    @GestureState private var resizing: Resizing? = nil
    /// The new length until it is stored, so that the block does not jump back.
    @State private var settling: Resizing?
    @ScaledMetric(relativeTo: .subheadline) private var hourHeight: CGFloat = 72
    @ScaledMetric(relativeTo: .caption) private var gutter: CGFloat = 60
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.taskHapticsEnabled) private var haptics

    // At accessibility sizes a half-hour block needs space for two lines of its title.
    private var scale: DayTimelineScale {
        DayTimelineScale(window: day.window, hourHeight: typeSize.isAccessibilitySize ? hourHeight * 1.5 : hourHeight)
    }

    var body: some View {
        if #available(iOS 27, macOS 27, *) {
            hours.onDropSessionUpdated { session in
                switch session.phase {
                case .entering, .active: target = start(atY: session.location.y)
                default: target = nil
                }
            }
        } else {
            // The drop location is available on 26, but there is no live hover preview.
            hours
        }
    }

    private var hours: some View {
        let text = DayTimelineText(locale: locale, calendar: calendar)
        let placeable = day.untimed.filter { model.canReschedule($0) }
        return DayTimelineLayout(scale: scale, gutter: typeSize.isAccessibilitySize ? gutter * 0.6 : gutter) {
            hourLines(text)
            ForEach(items) { item in
                switch item {
                case let .block(block): self.block(block)
                case let .gap(gap):
                    DayTimelineGap(gap: gap, height: scale.height(gap), tasks: placeable) { task in
                        place(task, at: gap.lowerBound)
                    }
                    .redrawnWhenChanged()
                    .timelineSlot(.block(gap, lane: 0, count: 1))
                }
            }
            // Above the blocks, and beside them rather than in them: pulling a length must not
            // start the drag that moves the task.
            ForEach(day.blocks.filter(canPull)) { block in
                handle(block)
            }
            if day.window.contains(now) {
                DayTimelineMark(color: .red)
                    .timelineSlot(.line(now))
            }
            if let target {
                DayTimelineMark(text: text.clock(target))
                    .timelineSlot(.line(target))
            }
        }
        .contentShape(.rect)
        .dropDestination(for: TaskDragItem.self) { (items: [TaskDragItem], session: DropSession) in
            drop(items, atY: session.location.y)
        }
        #if os(iOS)
        .contentShape(.accessibility, firstItemPlace)
        #endif
        .sensoryFeedback(.selection, trigger: target) { _, new in haptics && new != nil }
    }

    private var items: [Item] {
        (day.gaps.map(Item.gap) + day.blocks.map(Item.block)).sorted { $0.start < $1.start }
    }

    #if os(iOS)
    /// SwiftUI gives an element that is alone in the hours, as the free time of a day without other items, the
    /// frame of all of them. It then also was under the bar above the hours, and everything in the bar counted
    /// as covered. With more items each has its own frame, and this changes nothing.
    private var firstItemPlace: DayTimelineItemPlace {
        switch items.first {
        case let .gap(gap):
            DayTimelineItemPlace(
                top: scale.y(gap.lowerBound), height: DayTimelineGap.labelHeight(in: scale.height(gap)))
        case let .block(block):
            DayTimelineItemPlace(top: scale.y(block.shown.lowerBound), height: scale.height(block.shown))
        case nil:
            DayTimelineItemPlace(top: 0, height: 0)
        }
    }
    #endif

    private func hourLines(_ text: DayTimelineText) -> some View {
        ForEach(day.hours(in: calendar), id: \.self) { hour in
            Text(verbatim: text.axisLabel(hour, compact: typeSize.isAccessibilitySize))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.trailing, Spacing.s)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityHidden(true)
                .id(hour)
                .timelineSlot(.label(hour))
            Rectangle()
                .fill(.separator)
                .frame(height: 1)
                .accessibilityHidden(true)
                .timelineSlot(.line(hour))
        }
    }

    // MARK: - Blocks

    @ViewBuilder
    private func block(_ block: DayTimeline.Block) -> some View {
        let shown = shown(block)
        let slot = DayTimelineSlot.block(shown, lane: block.lane, count: block.laneCount)
        switch block.content {
        case let .task(task):
            DayTimelineTaskBlock(
                block: self.resized(block), task: task, height: scale.height(shown), day: day, model: model,
                actions: actions, edit: edit
            )
            .redrawnWhenChanged()
            .id(task.id)
            .timelineSlot(slot)
        case .hiddenTask:
            DayTimelineBusyBlock(block: block)
                .timelineSlot(slot)
        case let .event(occurrence):
            DayTimelineEventBlock(occurrence: occurrence)
                .padding(.horizontal, Spacing.xs)
                .padding(.vertical, Spacing.xxs)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.fill.quaternary, in: .rect(cornerRadius: Radius.small))
                .timelineSlot(slot)
        }
    }

    /// `block` with the length it is being pulled to.
    private func resized(_ block: DayTimeline.Block) -> DayTimeline.Block {
        guard let resizing = resizing ?? settling, block.id == .task(resizing.id) else { return block }
        let start = block.time.lowerBound
        var result = block
        result.time = start..<start.addingTimeInterval(TimeInterval(resizing.minutes * 60))
        result.hasLength = true
        return result
    }

    private func shown(_ block: DayTimeline.Block) -> Range<Date> {
        let resized = resized(block)
        guard resized != block else { return block.shown }
        let end = min(resized.time.upperBound, day.window.upperBound)
        return block.shown.lowerBound..<max(end, block.shown.lowerBound.addingTimeInterval(60))
    }

    // MARK: - Pulling the length

    private func canPull(_ block: DayTimeline.Block) -> Bool {
        guard let task = block.task else { return false }
        return model.canResize(task)
    }

    private func handle(_ block: DayTimeline.Block) -> some View {
        Capsule()
            .fill(.secondary)
            .frame(width: 24, height: 4)
            .frame(width: 44, height: 20)
            .contentShape(.rect)
            #if os(macOS)
            .pointerStyle(.frameResize(position: .bottom))
            #endif
            // It wins over scrolling: the handle does nothing else.
            .highPriorityGesture(pull(block))
            // The block's own actions change the length for assistive technologies.
            .accessibilityHidden(true)
            .timelineSlot(.handle(shown(block).upperBound, lane: block.lane, count: block.laneCount))
    }

    private func pull(_ block: DayTimeline.Block) -> some Gesture {
        // In the window's coordinates: the handle itself moves with the length.
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .updating($resizing) { value, state, _ in
                state = pulled(block, by: value.translation.height)
            }
            .onEnded { value in
                guard let result = pulled(block, by: value.translation.height) else { return }
                settling = result
                let model = model
                Task {
                    await model.apply(DayTimelineEdit(length: .minutes(result.minutes)), to: result.id)
                    settling = nil
                }
            }
    }

    private func pulled(_ block: DayTimeline.Block, by distance: CGFloat) -> Resizing? {
        guard case let .task(id) = block.id else { return nil }
        let end = min(block.time.upperBound, day.window.upperBound).addingTimeInterval(scale.seconds(distance))
        return Resizing(id: id, minutes: model.minutes(from: block.time.lowerBound, to: end, in: day))
    }

    // MARK: - Moving

    private func start(atY y: CGFloat) -> Date {
        model.start(near: scale.date(atY: y), in: day)
    }

    /// The task starts where the line was.
    private func drop(_ items: [TaskDragItem], atY y: CGFloat) {
        let start = start(atY: y)
        target = nil
        let model = model
        actions.lists.performDrop(items) { task in
            _ = await model.apply(DayTimelineEdit(start: .at(start)), to: task.id)
        }
    }

    private func place(_ task: TaskItem, at start: Date) {
        let model = model
        Task { await model.apply(DayTimelineEdit(start: .at(start)), to: task.id) }
    }
}

/// A line across the day: now, or where a dragged task would start.
private struct DayTimelineMark: View {
    var color: Color?
    var text: String?

    var body: some View {
        HStack(spacing: 0) {
            Circle()
                .frame(width: 8, height: 8)
            Rectangle()
                .frame(height: 2)
        }
        .foregroundStyle(color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint))
        .overlay(alignment: .topLeading) {
            if let text {
                Text(verbatim: text)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, Spacing.xxs)
                    .background(.background, in: .capsule)
                    .overlay { Capsule().strokeBorder(.tint, lineWidth: 1) }
                    .fixedSize()
                    .alignmentGuide(.top) { $0[.bottom] + Spacing.xs }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
