#if canImport(SwiftUI)
import SwiftUI

/// Lays out a task row's metadata items (``MetadataFlow``): side by side while they fit,
/// a whole item on the next line when it doesn't, never an item squeezed below its
/// one-line width; one item per line when `stacked`. The items of a line share their
/// first text baseline.
///
/// Every pass works from the width it is given, in `sizeThatFits` and in
/// `placeSubviews` alike, so a row that is measured at one width and placed at another
/// (a list cell resizing, iPhone Duo folding) never ends up with squeezed items.
///
/// Measuring the items is the row's most frequent work — a live window resize re-measures
/// every visible row on every frame — so the arrangement is measured once and kept: the
/// cache holds it for the inputs it was worked out for (``Cache/Key``), and the placement
/// reuses what the measurement of the same pass arranged instead of measuring every item
/// a second time. A measurement never outlives what it measured:
/// ``updateCache(_:subviews:)`` empties the cache when the layout or its subviews change,
/// and `sizeThatFits` — the measurement a changed row's new size travels through — always
/// arranges anew, so even a runtime that placed changed subviews without measuring them
/// first could not read a stale arrangement.
struct MetadataFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 12
    var verticalSpacing: CGFloat = 4
    var stacked = false

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    /// The layout or its subviews changed: what the cache holds was arranged for the old
    /// ones. `sizeThatFits` arranges anew on its own; emptying the cache here also spares
    /// `placeSubviews` a placement that would otherwise reuse a measurement of changed
    /// subviews where the engine places without measuring first.
    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.key = nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        // Arranged anew, never read from the cache: this is the measurement a changed
        // row's new size travels through, and it may only ever see today's subviews.
        let lines = arrange(subviews, lineWidth: proposal.width)
        cache.key = key(for: subviews, lineWidth: proposal.width)
        cache.lines = lines
        guard !lines.isEmpty else { return .zero }
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + verticalSpacing * CGFloat(lines.count - 1)
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let lines = cache.placement(for: key(for: subviews, lineWidth: bounds.width)) {
            arrange(subviews, lineWidth: bounds.width)
        }
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            for item in line.items {
                subviews[item.index].place(
                    at: CGPoint(x: x, y: y + line.ascent - item.ascent),
                    anchor: .topLeading,
                    proposal: item.proposal)
                x += item.width + horizontalSpacing
            }
            y += line.height + verticalSpacing
        }
    }

    /// Everything the arrangement reads besides the subviews' content, which
    /// ``updateCache(_:subviews:)`` covers: a changed width, setting or item count
    /// arranges anew on its own.
    private func key(for subviews: Subviews, lineWidth: CGFloat?) -> Cache.Key {
        Cache.Key(
            lineWidth: lineWidth, stacked: stacked, horizontalSpacing: horizontalSpacing,
            count: subviews.count)
    }

    struct Cache {
        /// What ``lines`` were arranged for; `nil` when nothing is stored.
        var key: Key?
        var lines: [Line] = []

        mutating func placement(for requested: Key, arrange: () -> [Line]) -> [Line] {
            if key == requested { return lines }
            if var measured = key, let width = requested.lineWidth,
                width < (measured.lineWidth ?? .infinity)
            {
                // Narrowing cannot join lines. If each line still fits at its original
                // item proposals, neither the breaks nor the baseline measurements change.
                measured.lineWidth = width
                if measured == requested && lines.allSatisfy({ $0.fits(width, spacing: requested.horizontalSpacing) }) {
                    return lines
                }
            }
            lines = arrange()
            key = requested
            return lines
        }

        struct Key: Equatable {
            var lineWidth: CGFloat?
            var stacked: Bool
            var horizontalSpacing: CGFloat
            var count: Int
        }
    }

    struct Item {
        var index: Int
        var proposal: ProposedViewSize
        var width: CGFloat
        var ascent: CGFloat
        var descent: CGFloat
    }

    struct Line {
        var items: [Item]
        var ascent: CGFloat
        var height: CGFloat
        var width: CGFloat

        func fits(_ limit: CGFloat, spacing: CGFloat) -> Bool {
            var used: CGFloat = 0
            for (index, item) in items.enumerated() {
                guard let proposed = item.proposal.width else { return false }
                used += (index == 0 ? 0 : spacing) + proposed
                if used > limit { return false }
            }
            return true
        }
    }

    /// The lines for `lineWidth` (`nil` or infinite: no limit), with each item's
    /// proposal: its one-line width, or the line's width when it is wider than a line.
    private func arrange(_ subviews: Subviews, lineWidth: CGFloat?) -> [Line] {
        let limit = lineWidth.flatMap { $0.isFinite ? $0 : nil }
        let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
        let ranges = MetadataFlow.lines(
            itemWidths: ideals.map { Double($0) }, lineWidth: limit.map { Double($0) } ?? .infinity,
            spacing: Double(horizontalSpacing), stacked: stacked)
        return ranges.map { range in
            let items = range.map { index in
                let width = limit.map { min(ideals[index], $0) } ?? ideals[index]
                let proposal = ProposedViewSize(width: width, height: nil)
                let dimensions = subviews[index].dimensions(in: proposal)
                let ascent = dimensions[VerticalAlignment.firstTextBaseline]
                return Item(
                    index: index, proposal: proposal, width: dimensions.width,
                    ascent: ascent, descent: dimensions.height - ascent)
            }
            let ascent = items.map(\.ascent).max() ?? 0
            let descent = items.map(\.descent).max() ?? 0
            let width = items.map(\.width).reduce(0, +) + horizontalSpacing * CGFloat(max(items.count - 1, 0))
            return Line(items: items, ascent: ascent, height: ascent + descent, width: width)
        }
    }
}

/// One metadata item whose text has a full and maybe a short form
/// (``MetadataItemText``): the full text on one line when it fits, else the short form on
/// one line, else ``MetadataItemText/wrappingText`` wrapping between words: the short
/// form when there is one, as its words are shorter (issue #225). Never a word broken in
/// two unless a single word is wider than the whole row.
struct MetadataText<Content: View>: View {
    let text: MetadataItemText
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(text.full)
                .lineLimit(1)
            if let short = text.short {
                content(short)
                    .lineLimit(1)
            }
            content(text.wrappingText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The labels of a task row's metadata: the icon, then the title, on the title's first
/// baseline, the same in a `List` as anywhere else.
///
/// In a `List` row a `Label` in the default style takes the list's look (a wide icon
/// column, the row separator starting at its title), and measured without a width, as
/// ``MetadataFlowLayout`` and ``ViewThatFits`` measure, it came out about as wide as its
/// icon: in the plain Today list (iPhone Duo snapshots, issue #187) every metadata title
/// was blank. With its own style the label measures and looks as in a stack.
///
/// The icon sits at the leading edge of a slot as wide as the widest metadata symbol
/// (`calendar.badge.exclamationmark`) in the label's font, centred on it vertically, so
/// the titles of stacked items line up and a custom icon (the project dot) sits where a
/// symbol would.
struct MetadataLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "calendar.badge.exclamationmark")
                .hidden()
                .accessibilityHidden(true)
                .overlay(alignment: .leading) {
                    configuration.icon
                }
            configuration.title
        }
    }
}
#endif
