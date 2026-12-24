#if os(macOS)
import CoreGraphics

/// Where a window can be dragged by its title bar: beside its controls and beside the alerts
/// of the system.
///
/// Fixed distances from the window's left edge don't work. Which of them lie on a control
/// depends on the width of the sidebar, and that is not the same in every run: the sidebar's
/// own button ends at the sidebar's edge, and the bell starts right behind it. With the
/// narrowest sidebar the distances 100 and 160 are on these two, and 770 and 1082 are on the
/// search field. A control keeps the drag for itself, and the window stays where it is.
///
/// An alert in the middle of the screen can cover the title and everything else that is wide.
/// Then only two places are left, both 12 points wide: behind the window's buttons, and
/// between New Task and Timeline.
///
/// Only frames, so that ``MacTitleBarTests`` can check it without an app or a screen.
struct MacTitleBar {
    /// How far below the window's top edge a drag starts.
    static let gripDepth: CGFloat = 10
    /// How far down a control counts: at least the window's buttons, which are lower than the
    /// grip in a tall title bar, but not Settings' tabs, which have a row of their own.
    static let rowHeight: CGFloat = 24
    /// The room left on both sides of a control. macOS takes up to 3 points more than a
    /// divider's own width, and nothing beyond the frame of any other control.
    static let controlMargin: CGFloat = 4
    /// The room left on both sides of a system alert, more than the path itself needs.
    static let alertMargin: CGFloat = 10
    /// The room left at the window's corners, where a drag resizes it. More than what is in
    /// front of the window's buttons, so that this is never taken for a gap.
    static let edgeMargin: CGFloat = 20
    /// What has to be left of a gap without these margins. They already keep the press off
    /// its neighbors, so this is only for a press that lands up to a point beside the middle.
    /// The 7 to 9 points between the window's own buttons stay too narrow.
    static let narrowestGap: CGFloat = 2

    /// The window, in the screen's coordinates like everything below.
    let window: CGRect
    /// The window's controls and dividers. Those that reach into the grip's row count.
    let controls: [CGRect]

    /// What the pointer passes over when it drags `window` from `x` points right of its left
    /// edge until its top edge is at `target`, upwards or downwards.
    static func path(of window: CGRect, at x: CGFloat, to target: CGFloat) -> CGRect {
        CGRect(
            x: window.minX + x - 5, y: min(window.minY, target) + gripDepth - 5,
            width: 10, height: abs(target - window.minY) + 10)
    }

    /// The distances from the window's left edge at which it can be dragged to `target`, the
    /// one with the most room first. Empty when there is none: the window must not be dragged.
    func grips(to target: CGFloat, clearOf alerts: [CGRect]) -> [CGFloat] {
        let gaps = freeSpans(to: target, clearOf: alerts).sorted { $0.length > $1.length }
        let middles = gaps.map { $0.start + $0.length / 2 }
        // A second place in a wide gap, in case something in its middle takes the drag.
        let others = gaps.filter { $0.length >= 60 }.flatMap {
            [$0.start + $0.length / 4, $0.start + $0.length * 3 / 4]
        }
        return middles + others
    }

    private struct Span {
        var start: CGFloat
        var end: CGFloat
        var length: CGFloat { end - start }
    }

    private func freeSpans(to target: CGFloat, clearOf alerts: [CGRect]) -> [Span] {
        let path = Self.path(of: window, at: 0, to: target)
        let inTheWay = alerts.filter { $0.minY < path.maxY && $0.maxY > path.minY }
        let row = window.minY..<window.minY + Self.rowHeight
        let taken =
            controls.filter { $0.minY < row.upperBound && $0.maxY > row.lowerBound }.map {
                span(of: $0, margin: Self.controlMargin)
            }
            + inTheWay.map { span(of: $0, margin: Self.alertMargin) }

        var free: [Span] = []
        var start = Self.edgeMargin
        for span in taken.sorted(by: { $0.start < $1.start }) {
            free.append(Span(start: start, end: span.start))
            start = max(start, span.end)
        }
        free.append(Span(start: start, end: window.width - Self.edgeMargin))
        return free.map { Span(start: $0.start, end: min($0.end, window.width - Self.edgeMargin)) }
            .filter { $0.length >= Self.narrowestGap }
    }

    private func span(of frame: CGRect, margin: CGFloat) -> Span {
        Span(start: frame.minX - window.minX - margin, end: frame.maxX - window.minX + margin)
    }
}
#endif
