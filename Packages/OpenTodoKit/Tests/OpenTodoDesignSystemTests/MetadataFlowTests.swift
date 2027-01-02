import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// How a task row's metadata items share lines (issue #187), and where the Upcoming
/// week strip's days go around a reserved span (the fold or a camera on iPhone Duo).
@Suite("Metadata flow")
struct MetadataFlowTests {
    @Test("Everything on one line while it fits")
    func oneLine() {
        #expect(MetadataFlow.lines(itemWidths: [80, 120, 60], lineWidth: 300, spacing: 12) == [0..<3])
        // Exactly the line's width fits, with room for rounding.
        #expect(MetadataFlow.lines(itemWidths: [100, 100], lineWidth: 211.8, spacing: 12) == [0..<2])
        // Without a limit (the row's ideal width) everything is on one line.
        #expect(MetadataFlow.lines(itemWidths: [500, 500], lineWidth: .infinity, spacing: 12) == [0..<2])
    }

    @Test("An item that doesn't fit moves to the next line as a whole")
    func wholeItemsMove() {
        // 466 pt cover display: "Thursday" and "Deadline passed yesterday" no longer
        // fit beside each other; the deadline moves down instead of breaking words.
        #expect(MetadataFlow.lines(itemWidths: [180, 150, 110], lineWidth: 280, spacing: 12) == [0..<1, 1..<3])
        #expect(MetadataFlow.lines(itemWidths: [180, 150, 110, 40], lineWidth: 280, spacing: 12)
            == [0..<1, 1..<3, 3..<4])
        // Order is kept: a later small item doesn't jump back to an earlier line.
        #expect(MetadataFlow.lines(itemWidths: [200, 100, 20], lineWidth: 250, spacing: 12) == [0..<1, 1..<3])
    }

    @Test("An item wider than a line gets a line of its own")
    func wideItem() {
        #expect(MetadataFlow.lines(itemWidths: [400, 50], lineWidth: 300, spacing: 12) == [0..<1, 1..<2])
        #expect(MetadataFlow.lines(itemWidths: [50, 400, 50], lineWidth: 300, spacing: 12)
            == [0..<1, 1..<2, 2..<3])
    }

    @Test("Stacked: one item per line, even when they would fit")
    func stacked() {
        #expect(MetadataFlow.lines(itemWidths: [40, 40, 40], lineWidth: 1000, spacing: 12, stacked: true)
            == [0..<1, 1..<2, 2..<3])
    }

    @Test("No items, no lines; one item, one line")
    func edgeCases() {
        #expect(MetadataFlow.lines(itemWidths: [], lineWidth: 300, spacing: 12).isEmpty)
        #expect(MetadataFlow.lines(itemWidths: [10], lineWidth: 0, spacing: 12) == [0..<1])
    }

    // MARK: Reserved spans

    typealias Span = ReservedSpanSlots.Span
    typealias Slot = ReservedSpanSlots.Slot

    @Test("Without reserved spans the items share the width evenly")
    func even() {
        let slots = ReservedSpanSlots.slots(count: 4, width: 400, reserved: [])
        #expect(slots == [0, 100, 200, 300].map { Slot(minX: $0, width: 100) })
        // A span outside the row changes nothing.
        #expect(ReservedSpanSlots.slots(count: 4, width: 400, reserved: [Span(minX: 500, maxX: 520)]) == slots)
    }

    @Test("A fold across the middle: the days go to both sides, none in the fold")
    func fold() {
        // 951 pt wide, the fold 20 pt wide in the middle; seven days.
        let slots = ReservedSpanSlots.slots(
            count: 7, width: 951, reserved: [Span(minX: 465.5, maxX: 485.5)], minimumWidth: 44)
        #expect(slots.count == 7)
        for slot in slots {
            #expect(slot.minX + slot.width <= 465.5 + 0.001 || slot.minX >= 485.5 - 0.001)
        }
        // In order, the sides get four and three days in proportion to their width.
        #expect(slots.map(\.minX) == slots.map(\.minX).sorted())
        #expect(slots.filter { $0.minX < 465.5 }.count == 4)
        #expect(slots.first?.minX == 0)
        #expect(abs((slots.last.map { $0.minX + $0.width } ?? 0) - 951) < 0.001)
    }

    @Test("A camera at the edge: the days leave it free")
    func occlusionAtEdge() {
        let slots = ReservedSpanSlots.slots(count: 7, width: 669, reserved: [Span(minX: 600, maxX: 700)])
        #expect(slots.count == 7)
        #expect(slots.allSatisfy { $0.minX + $0.width <= 600 + 0.001 })
    }

    @Test("Overlapping spans are merged")
    func overlapping() {
        let free = ReservedSpanSlots.freeStretches(
            width: 400, reserved: [Span(minX: 100, maxX: 150), Span(minX: 140, maxX: 200), Span(minX: -10, maxX: 10)])
        #expect(free == [Span(minX: 10, maxX: 100), Span(minX: 200, maxX: 400)])
    }

    @Test("Too little room around the spans: the spans are ignored, never tiny buttons")
    func tooLittleRoom() {
        let slots = ReservedSpanSlots.slots(
            count: 7, width: 320, reserved: [Span(minX: 20, maxX: 300)], minimumWidth: 44)
        #expect(slots == ReservedSpanSlots.slots(count: 7, width: 320, reserved: []))
        // A span covering everything, too.
        #expect(ReservedSpanSlots.slots(count: 3, width: 300, reserved: [Span(minX: 0, maxX: 300)]).count == 3)
    }

    @Test("No items or no width: no slots")
    func empty() {
        #expect(ReservedSpanSlots.slots(count: 0, width: 300, reserved: []).isEmpty)
        #expect(ReservedSpanSlots.slots(count: 3, width: 0, reserved: []).isEmpty)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension MetadataFlowTests {
    @MainActor
    @Test("Placement reuses a fitting measurement but remeasures after wrapping or invalidation")
    func placementMeasurements() {
        let items = (0..<2).map {
            MetadataFlowLayout.Item(
                index: $0, proposal: ProposedViewSize(width: 100, height: nil),
                width: 100, ascent: 10, descent: 2)
        }
        let line = MetadataFlowLayout.Line(items: items, ascent: 10, height: 12, width: 212)
        var key = MetadataFlowLayout.Cache.Key(lineWidth: 600, stacked: false, horizontalSpacing: 12, count: 2)
        var cache = MetadataFlowLayout.Cache(key: key, lines: [line])
        var measurements = 0
        key.lineWidth = 212
        let placed = cache.placement(for: key) {
            measurements += 1
            return []
        }
        #expect(placed.first?.width == 212)
        #expect(measurements == 0)
        key.lineWidth = 200
        _ = cache.placement(for: key) {
            measurements += 1
            return []
        }
        #expect(measurements == 1)
        cache.key = nil
        _ = cache.placement(for: key) {
            measurements += 1
            return []
        }
        #expect(measurements == 2)
    }
}
#endif
