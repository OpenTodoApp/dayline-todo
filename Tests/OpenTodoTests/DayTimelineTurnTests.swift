#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// The current hour in Today's timeline while the iPad is turned, and while a notice above the hours comes
/// and goes (issue #81). In the evening the day ends before that hour is at the top. The page then opens at
/// its end, with earlier hours at the top. At fixed times, in real windows. Invented data only.
@Suite("Timeline in a window that changes", .serialized)
@MainActor
struct DayTimelineTurnTests {
    /// An iPad Pro 11": the page beside the sidebar, between the bars, and the notice after a restore. Measured
    /// on 26 December 2026, upright and on its side. There the header is 33.5 points higher than here. The page is
    /// that much lower instead, so as much of the hours shows as there.
    private enum Pad {
        static let upright = CGSize(width: 546, height: 1040 - 33.5)
        static let onItsSide = CGSize(width: 922, height: 664 - 33.5)
        static let notice: (upright: CGFloat, onItsSide: CGFloat) = (213, 193)
    }

    /// A day from its start to midnight.
    struct Day: CustomTestStringConvertible {
        var date = TimelinePage.day
        var startMinutes = 0
        let testDescription: String

        /// On the last two the clocks change in Central Europe: 23 and 25 hours. In a time zone where they don't,
        /// those are days like any other.
        static let all = [
            Day(testDescription: "from midnight"),
            Day(startMinutes: 6 * 60, testDescription: "from 6:00"),
            Day(date: CalendarDay(year: 2026, month: 3, day: 29), testDescription: "29 March 2026"),
            Day(date: CalendarDay(year: 2026, month: 10, day: 25), testDescription: "25 October 2026"),
        ]
    }

    /// The room for the page, and how tall the notice is in it.
    struct Window: CustomTestStringConvertible {
        let size: CGSize
        let notice: CGFloat
        let testDescription: String

        /// The larger iPad is worked out from the smaller one: the sidebar and the bars are the same.
        static let all = [
            Window(size: Pad.upright, notice: Pad.notice.upright, testDescription: "iPad 11\" upright"),
            Window(size: Pad.onItsSide, notice: Pad.notice.onItsSide, testDescription: "iPad 11\" on its side"),
            Window(size: CGSize(width: 744, height: 1172.5), notice: 193, testDescription: "iPad 13\" upright"),
            Window(size: CGSize(width: 1088, height: 828.5), notice: 193, testDescription: "iPad 13\" on its side"),
            Window(size: CGSize(width: 390, height: 620), notice: 213, testDescription: "iPhone"),
        ]
    }

    private nonisolated static let times = [
        WallTime(hour: 10, minute: 30), WallTime(hour: 15, minute: 10), WallTime(hour: 18, minute: 5),
        WallTime(hour: 22, minute: 5), WallTime(hour: 23, minute: 55),
    ]

    private static func page(
        _ kind: TimelinePage.Kind = .standard, on day: Day = Day.all[0], at time: WallTime, showsNotice: Bool = true
    ) async throws -> TimelinePage {
        let page = try await TimelinePage(
            size: Pad.upright, kind: kind, noticeHeight: Pad.notice.upright, showsNotice: showsNotice, day: day.date,
            dayStartMinutes: day.startMinutes, at: time)
        try await page.settle()
        return page
    }

    private static func turnOnItsSide(_ page: TimelinePage) async throws {
        page.look.noticeHeight = Pad.notice.onItsSide
        page.turn(to: Pad.onItsSide)
        try await page.settle()
    }

    private static func turnUpright(_ page: TimelinePage) async throws {
        page.look.noticeHeight = Pad.notice.upright
        page.turn(to: Pad.upright)
        try await page.settle()
    }

    /// Not the page in the expectation: a failure would print everything it holds.
    private static func expectHour(
        on page: TimelinePage, _ step: String = "Turned", sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let showsHour = page.showsHour
        #expect(showsHour, "\(step): \(page.place)", sourceLocation: sourceLocation)
    }

    /// The page kept its place, or went back to its end if it would have been past it. A day that is shorter than the
    /// window is at its top.
    private static func expectPlace(
        _ shown: CGFloat, on page: TimelinePage, _ step: String = "After Dismiss",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let end = max(page.height - page.visible.height, 0)
        let isInPlace = abs(page.visible.minY - min(shown, end)) < 1
        #expect(isInPlace, "\(step), from \(shown): \(page.place)", sourceLocation: sourceLocation)
    }

    // MARK: - The hour

    /// 22:05 is when it was found. At 18:05 the hour is at the top once the iPad is on its side, and at the
    /// other times the day still ends there.
    @Test(
        "In the evening the hour shows after a turn and after Dismiss",
        arguments: Day.all,
        [WallTime(hour: 18, minute: 5), WallTime(hour: 22, minute: 5), WallTime(hour: 23, minute: 55)])
    func evening(day: Day, time: WallTime) async throws {
        let page = try await Self.page(on: day, at: time)
        defer { page.close() }
        let opensAtEnd = page.showsEnd
        #expect(opensAtEnd, "The page opens at its end: \(page.place)")
        Self.expectHour(on: page, "Opened")

        try await Self.turnOnItsSide(page)
        Self.expectHour(on: page, "On its side")
        let height = page.visible.height
        await page.dismissNotice()
        try await page.settle()
        #expect(page.visible.height > height + 190, "The hours take the notice's room")
        Self.expectHour(on: page, "After Dismiss")
        try await Self.turnUpright(page)
        Self.expectHour(on: page, "Upright again")
        try await Self.turnOnItsSide(page)
        Self.expectHour(on: page, "On its side again")
    }

    @Test(
        "Earlier in the day the hour stays at the top",
        arguments: Day.all, [WallTime(hour: 10, minute: 30), WallTime(hour: 15, minute: 10)])
    func afternoon(day: Day, time: WallTime) async throws {
        let page = try await Self.page(on: day, at: time)
        defer { page.close() }
        let shown = page.visible.minY
        let opensAtEnd = page.showsEnd
        #expect(!opensAtEnd)
        Self.expectHour(on: page, "Opened")

        try await Self.turnOnItsSide(page)
        #expect(abs(page.visible.minY - shown) < 1, "On its side: \(page.place)")
        await page.dismissNotice()
        try await page.settle()
        #expect(abs(page.visible.minY - shown) < 1, "After Dismiss: \(page.place)")
        Self.expectHour(on: page, "After Dismiss")
    }

    @Test("In the evening the hour stays in view when a notice comes")
    func noticeComes() async throws {
        let page = try await Self.page(at: WallTime(hour: 22, minute: 5), showsNotice: false)
        defer { page.close() }
        Self.expectHour(on: page, "Opened")
        await page.showNotice()
        try await page.settle()
        Self.expectHour(on: page, "With the notice")
    }

    @Test("Opened in the afternoon, the page shows the hour of the evening it is turned in")
    func stillOpen() async throws {
        let page = try await Self.page(at: WallTime(hour: 17, minute: 5))
        defer { page.close() }
        let shown = page.visible
        page.look.now = try #require(page.day.instant(at: WallTime(hour: 22, minute: 5), in: .current))
        try await page.settle()
        #expect(page.visible == shown, "The time alone doesn't move the page")
        try await Self.turnOnItsSide(page)
        Self.expectHour(on: page)
    }

    @Test("At the largest text size the hour shows after a turn too")
    func largestText() async throws {
        let page = try await Self.page(.largestText, at: WallTime(hour: 22, minute: 5))
        defer { page.close() }
        let isAtTop = page.isAtTop
        #expect(isAtTop, "It opens at the notice")
        await page.dismissNotice()
        try await page.settle()
        Self.expectHour(on: page, "After Dismiss")
        try await Self.turnOnItsSide(page)
        Self.expectHour(on: page, "On its side")
    }

    /// The header then scrolls along above the hours.
    @Test("On an iPhone that is turned the hour shows too")
    func iPhone() async throws {
        let page = try await TimelinePage(
            size: CGSize(width: 390, height: 620), kind: .standard, noticeHeight: 0, showsNotice: false,
            at: WallTime(hour: 22, minute: 5))
        defer { page.close() }
        try await page.settle()
        Self.expectHour(on: page, "Opened")
        page.look.kind = .littleHeight
        page.turn(to: TimelinePage.Kind.littleHeight.size)
        try await page.settle()
        Self.expectHour(on: page, "On its side")
    }

    // MARK: - The user went somewhere else

    /// 12 hours up in the evening, and the end of the day while the hour is far above it. No finger did it, as when
    /// a dragged task or VoiceOver scrolls the page.
    @Test(
        "A page that was scrolled stays where it is",
        arguments: [(WallTime(hour: 22, minute: 5), CGFloat(500)), (WallTime(hour: 10, minute: 30), .infinity)])
    func scrolled(time: WallTime, to place: CGFloat) async throws {
        let page = try await Self.page(at: time, showsNotice: false)
        defer { page.close() }
        try page.scroll(to: min(place, page.height - page.visible.height))
        try await page.settle()
        let shown = page.visible.minY

        try await Self.turnOnItsSide(page)
        #expect(abs(page.visible.minY - shown) < 1, "On its side: \(page.place)")
        await page.showNotice()
        try await page.settle()
        #expect(abs(page.visible.minY - shown) < 1, "With the notice: \(page.place)")
        let call = TaskItem(id: "call", title: "Call back", due: .floating(page.day, hour: 21), createdAt: .distantPast)
        _ = try await page.repository.perform(.create(id: .generate(), task: call))
        page.look.now += 3600
        try await page.settle()
        #expect(abs(page.visible.minY - shown) < 1, "An hour later: \(page.place)")
    }

    @Test(
        "A window that grows moves the page only as far as it has to",
        arguments: [WallTime(hour: 10, minute: 30), WallTime(hour: 18, minute: 5), WallTime(hour: 22, minute: 5)],
        [CGFloat(500), .infinity])
    func grows(time: WallTime, from place: CGFloat) async throws {
        let page = try await Self.page(at: time, showsNotice: false)
        defer { page.close() }
        try await Self.turnOnItsSide(page)
        try page.scroll(to: min(place, page.height - page.visible.height))
        try await page.settle()
        let shown = page.visible.minY

        try await Self.turnUpright(page)
        let last = page.height - page.visible.height
        #expect(abs(page.visible.minY - min(shown, last)) < 1, "From \(shown): \(page.place)")
    }

    // MARK: - The header gets smaller

    /// Up to 221 points were empty below the last hour. The page isn't turned first.
    @Test("After Dismiss nothing is empty below the day", arguments: times, Window.all)
    func dismissed(time: WallTime, in window: Window) async throws {
        let page = try await TimelinePage(
            size: window.size, kind: .standard, noticeHeight: window.notice, showsNotice: true, at: time)
        defer { page.close() }
        try await page.settle()
        let shown = page.visible
        await page.dismissNotice()
        try await page.settle()
        #expect(page.visible.height > shown.height + 190, "The hours take the notice's room")
        Self.expectPlace(shown.minY, on: page)
    }

    @Test("Nor after the iPad was turned", arguments: times, [false, true])
    func turnedAndDismissed(time: WallTime, isUpright: Bool) async throws {
        let page = try await Self.page(at: time)
        defer { page.close() }
        try await Self.turnOnItsSide(page)
        if isUpright { try await Self.turnUpright(page) }
        let shown = page.visible.minY
        await page.dismissNotice()
        try await page.settle()
        Self.expectPlace(shown, on: page)
    }

    /// From where the day still fills the window, where it doesn't quite, and from its end. Never to the hour.
    @Test(
        "A page that was scrolled moves only as far as it has to after Dismiss",
        arguments: [WallTime(hour: 10, minute: 30), WallTime(hour: 22, minute: 5)], [CGFloat(500), 1000, .infinity])
    func scrolledAndDismissed(time: WallTime, from place: CGFloat) async throws {
        let page = try await Self.page(at: time)
        defer { page.close() }
        try page.scroll(to: min(place, page.height - page.visible.height))
        try await page.settle()
        let shown = page.visible.minY
        await page.dismissNotice()
        try await page.settle()
        Self.expectPlace(shown, on: page)
    }

    /// The latest start of a day there is, in a window as tall as on an external display.
    @Test("A day that is shorter than the window is at its top after Dismiss")
    func shortDay() async throws {
        let page = try await TimelinePage(
            size: CGSize(width: 900, height: 1500), kind: .standard, noticeHeight: 193, showsNotice: true,
            dayStartMinutes: 6 * 60, at: WallTime(hour: 22, minute: 5))
        defer { page.close() }
        try await page.settle()
        let opensAtEnd = page.showsEnd && page.visible.minY > 1
        #expect(opensAtEnd, "\(page.place)")
        await page.dismissNotice()
        try await page.settle()
        #expect(page.height < page.visible.height)
        #expect(abs(page.visible.minY) < 1, "\(page.place)")
    }

    /// The notice then scrolls along above the hours. What the user left behind doesn't bring the hour back.
    @Test("At the largest text size nothing is empty below the day either")
    func largestTextAtTheEnd() async throws {
        let page = try await Self.page(.largestText, at: WallTime(hour: 10, minute: 30))
        defer { page.close() }
        try page.scroll(to: page.height - page.visible.height)
        try await page.settle()
        await page.dismissNotice()
        try await page.settle()
        let end = page.height - page.visible.height
        #expect(abs(page.visible.minY - end) < 1, "\(page.place)")
    }

    @Test("Completing the last task without a time leaves nothing empty below the day")
    func trayGoes() async throws {
        let page = try await Self.page(at: WallTime(hour: 22, minute: 5), showsNotice: false)
        defer { page.close() }
        let shown = page.visible
        _ = try await page.repository.perform(
            .complete(id: .generate(), taskID: "bill", completedAt: page.look.now))
        try await page.wait("The header never got smaller") { page.visible.height > shown.height + 40 }
        try await page.settle()
        Self.expectPlace(shown.minY, on: page, "Completed")
    }

    // MARK: - The keyboard

    /// Only what it covers, at the lower edge. No keyboard is on screen.
    @Test("The keyboard doesn't move the page")
    func keyboard() async throws {
        let page = try await Self.page(at: WallTime(hour: 22, minute: 5))
        defer { page.close() }
        let shown = page.visible
        page.look.keyboard = 320
        try await page.settle()
        #expect(page.visible.height < shown.height - 300)
        #expect(abs(page.visible.minY - shown.minY) < 1, "\(page.place)")
        page.look.keyboard = 0
        try await page.settle()
        #expect(page.visible == shown)
    }

    @Test(
        "Scrolled to the end above the keyboard, the page ends at the lower edge without it", arguments: [false, true])
    func keyboardGoes(isDismissedFirst: Bool) async throws {
        let page = try await Self.page(at: WallTime(hour: 22, minute: 5))
        defer { page.close() }
        page.look.keyboard = 320
        try await page.settle()
        try page.scroll(to: page.height - page.visible.height)
        try await page.settle()
        var shown = page.visible.minY
        if isDismissedFirst {
            await page.dismissNotice()
            try await page.settle()
            Self.expectPlace(shown, on: page)
            shown = page.visible.minY
        }
        page.look.keyboard = 0
        try await page.settle()
        Self.expectPlace(shown, on: page, "Without the keyboard")
    }
}

/// Where the hours are in the page. They end at its lower edge, with the room below them.
extension TimelinePage {
    /// As the timeline scales it at the text size of ``Look/kind``.
    private var hourHeight: CGFloat {
        guard look.kind == .largestText else { return 72 }
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        return UIFontMetrics(forTextStyle: .subheadline).scaledValue(for: 72, compatibleWith: traits) * 1.5
    }

    private func y(of date: Date) -> CGFloat {
        let midnight = day.adding(days: 1).start(in: .current) ?? .distantFuture
        return height - 36 - midnight.timeIntervalSince(date) / 3600 * hourHeight
    }

    var showsEnd: Bool { visible.maxY > height - 1 }

    /// What the check on an iPad asks for: the time is in view, and the full hour before the last one is at the
    /// top, unless the day ends in view.
    var showsHour: Bool {
        let hour = y(of: firstHour) - visible.minY
        return (visible.minY...visible.maxY).contains(y(of: look.now))
            && ((-5...45).contains(hour) || y(of: firstHour) >= visible.minY && showsEnd)
    }

    private var firstHour: Date {
        let start = day.start(in: .current) ?? look.now
        return start + ((look.now.timeIntervalSince(start) - 3600) / 3600).rounded(.down) * 3600
    }

    var place: String {
        "\(visible) of \(height), now at \(y(of: look.now)), the hour at \(y(of: firstHour)), the header \(header)"
    }
}
#endif
