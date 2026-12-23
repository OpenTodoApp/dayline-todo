import SwiftUI

/// Where a view of the timeline goes (``DayTimelineLayout``).
enum DayTimelineSlot: Equatable {
    /// Beside the hours, centred on a time.
    case label(Date)
    /// Across the day, centred on a time.
    case line(Date)
    /// From one time to another, in one of `count` columns.
    case block(Range<Date>, lane: Int, count: Int)
    /// On the lower edge of a block, in the middle of its column.
    case handle(Date, lane: Int, count: Int)
}

private struct DayTimelineSlotKey: LayoutValueKey {
    static let defaultValue: DayTimelineSlot? = nil
}

extension View {
    /// Puts this view of a ``DayTimelineLayout`` in its place.
    func timelineSlot(_ slot: DayTimelineSlot) -> some View {
        layoutValue(key: DayTimelineSlotKey.self, value: slot)
    }
}

/// Which time is at which height. In elapsed time, so the day the clocks change has 23 or 25
/// hours and nothing overlaps.
struct DayTimelineScale: Equatable {
    /// Room for the half of the first and the last hour's label that is outside the hours.
    static let inset: CGFloat = 12

    let window: Range<Date>
    let hourHeight: CGFloat

    var height: CGFloat { y(window.upperBound) + Self.inset }

    func y(_ date: Date) -> CGFloat {
        Self.inset + CGFloat(date.timeIntervalSince(window.lowerBound) / 3600) * hourHeight
    }

    func date(atY y: CGFloat) -> Date {
        window.lowerBound.addingTimeInterval(seconds(y - Self.inset))
    }

    /// The time in a distance.
    func seconds(_ height: CGFloat) -> TimeInterval {
        TimeInterval(height / hourHeight) * 3600
    }

    /// How high `range` is.
    func height(_ range: Range<Date>) -> CGFloat { y(range.upperBound) - y(range.lowerBound) }
}

/// The hours of a day from top to bottom: labels in a column at the leading edge, everything
/// else beside it at its time. SwiftUI mirrors it for right-to-left languages.
struct DayTimelineLayout: Layout {
    let scale: DayTimelineScale
    /// The width of the column with the hours.
    let gutter: CGFloat

    /// Between blocks at the same or at touching times.
    private static let spacing: CGFloat = 1

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.replacingUnspecifiedDimensions().width, height: scale.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let left = bounds.minX + gutter
        let width = max(bounds.width - gutter, 0)
        for subview in subviews {
            guard let slot = subview[DayTimelineSlotKey.self] else { continue }
            switch slot {
            case let .label(date):
                subview.place(
                    at: CGPoint(x: bounds.minX, y: bounds.minY + scale.y(date)), anchor: .leading,
                    proposal: ProposedViewSize(width: gutter, height: nil))
            case let .line(date):
                subview.place(
                    at: CGPoint(x: left, y: bounds.minY + scale.y(date)), anchor: .leading,
                    proposal: ProposedViewSize(width: width, height: nil))
            case let .block(range, lane, count):
                let column = width / CGFloat(max(count, 1))
                subview.place(
                    at: CGPoint(x: left + CGFloat(lane) * column, y: bounds.minY + scale.y(range.lowerBound)),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(
                        width: max(column - Self.spacing, 0), height: max(scale.height(range) - Self.spacing, 0)))
            case let .handle(date, lane, count):
                let column = width / CGFloat(max(count, 1))
                subview.place(
                    at: CGPoint(x: left + (CGFloat(lane) + 0.5) * column, y: bounds.minY + scale.y(date)),
                    anchor: .center, proposal: .unspecified)
            }
        }
    }
}
