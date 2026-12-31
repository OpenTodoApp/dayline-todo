#if os(iOS)
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// Upcoming while it scrolls and refreshes (issue #132), in a real window of the app's scene:
/// free days are short and the week strip makes the bar tall, so the list puts the heading of
/// a day that has gone back to its place in the list, which is still on the screen, above the
/// bar. Invented data only.
@Suite("Upcoming scrolls under its bar", .serialized)
@MainActor
struct UpcomingScrollTests {
    /// The window draws only the app: whatever is above the bar's buttons is a heading or a
    /// row that shows where the status bar has the time.
    @Test(
        "Nothing of the list shows in the status bar, however far it is scrolled",
        arguments: [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraLarge])
    func statusBarStaysClear(textSize: UIContentSizeCategory) async throws {
        let screen = try await UpcomingWindow(textSize: textSize)
        defer { screen.close() }

        for offset in stride(from: 0, through: 640, by: 16) {
            try await screen.scroll(to: CGFloat(offset))
            let ink = try screen.statusBarInk()
            // A heading there has the full contrast of its text, what the edge effect leaves of
            // a row at most 0.14.
            #expect(ink < 0.35, "Something shows in the status bar at \(offset) pt: \(ink)")
        }
    }

    /// Up, back down, pulled past the start and up again: on the way headings leave the list at
    /// both ends and come back.
    @Test("The marked day is the one whose heading is below the week strip")
    func markFollowsTheHeadingBelowTheStrip() async throws {
        let screen = try await UpcomingWindow(textSize: .large)
        defer { screen.close() }
        let upcoming = screen.lists.upcoming

        let up = Array(stride(from: 0, through: 640, by: 40))
        for (step, offset) in (up + up.reversed() + [-160] + up + [0, 640, 200]).enumerated() {
            upcoming.userDidScroll()
            try await screen.scroll(to: CGFloat(offset))
            let section = try #require(screen.headingsBelowTheBar().first)
            #expect(upcoming.effectiveSelection == upcoming.sections[section].day, "Step \(step), at \(offset) pt")
        }
    }

    /// Pulled down, a large title moves with the list into the week strip, which stays with
    /// the bar.
    @Test("Pulled down to refresh, the title and the bar stay where they are")
    func titleStaysInTheBar() async throws {
        let screen = try await UpcomingWindow(textSize: .large)
        defer { screen.close() }

        try await screen.scroll(to: 0)
        let inset = screen.list.adjustedContentInset.top
        let initialTitle = screen.title
        let title = try #require(initialTitle, "The Upcoming title must be visible before pulling")
        for pull in [30, 90, 160] {
            try await screen.scroll(to: -CGFloat(pull))
            #expect(screen.title == title, "Pulled \(pull) pt")
            #expect(screen.list.adjustedContentInset.top == inset, "Pulled \(pull) pt")
        }
        for offset in [60, 400, 0] {
            try await screen.scroll(to: CGFloat(offset))
            #expect(screen.title == title, "Scrolled to \(offset) pt")
            #expect(screen.list.adjustedContentInset.top == inset, "Scrolled to \(offset) pt")
        }
    }
}

/// The Upcoming screen as the iPhone's tab has it, with a task in five days, one in twelve and
/// otherwise free days, in a window the size of the display.
@MainActor
private final class UpcomingWindow {
    let lists: TaskLists
    let list: UICollectionView
    private let window: UIWindow
    /// The list's offset at its start, before anything was scrolled.
    private let start: CGFloat
    private let observing: Task<Void, Never>

    init(textSize: UIContentSizeCategory) async throws {
        let calendar = Fixtures.referenceCalendar
        let now = Fixtures.referenceDate
        let today = CalendarDay(now, in: calendar)
        let repository = FixtureRepository(
            tasks: [
                TaskItem(id: "plants", title: "Water the plants", due: .allDay(today.adding(days: 5)), createdAt: now),
                TaskItem(id: "seeds", title: "Buy seeds", due: .allDay(today.adding(days: 12)), createdAt: now),
            ], calendar: calendar, now: { now })
        let lists = TaskLists(repository: repository, now: { now }, calendar: calendar)
        let observing = Task { await lists.run() }
        self.lists = lists
        self.observing = observing
        let quickAdd = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: calendar, now: { now })

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.traitOverrides.preferredContentSizeCategory = textSize
        window.traitOverrides.userInterfaceStyle = .light
        window.rootViewController = UIHostingController(
            rootView: NavigationStack {
                UpcomingScreen(lists: lists, scrollAnchor: .constant(nil))
            }
            .environment(\.quickAdd, quickAdd)
            .environment(\.syncRefresh, SyncRefreshAction(sync: SyncScheduler()))
            .environment(\.fixedNow, now)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone))
        window.makeKeyAndVisible()
        self.window = window

        // The placeholders shown until the tasks arrive are a list too.
        var found: UICollectionView?
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            window.layoutIfNeeded()
            found = Self.all(UICollectionView.self, in: window).first
            if lists.upcoming.hasLoaded, let found, found.numberOfSections >= 8 { break }
        }
        let list = try #require(found, "The list never came")
        try #require(list.numberOfSections >= 8, "The list has no days")
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        self.list = list
        start = list.contentOffset.y
    }

    func close() {
        observing.cancel()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Where the title is in the window: the large one, else the one in the bar.
    var title: CGRect? {
        let expected = String(localized: "Upcoming", table: "Upcoming")
        let labels = Self.all(UILabel.self, in: window).filter { $0.text == expected && !$0.isHidden }
        let shown = labels.max { $0.font.pointSize < $1.font.pointSize }
        return shown.map { $0.convert($0.bounds, to: window) }
    }

    /// Scrolls the list `offset` points up from its start, in steps as a finger does; down for
    /// a negative one.
    func scroll(to offset: CGFloat) async throws {
        let from = list.contentOffset.y
        for step in 1...4 {
            list.contentOffset.y = from + (start + offset - from) * CGFloat(step) / 4
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()
    }

    /// The sections with a heading that shows below the bar, or is being pushed out under it.
    func headingsBelowTheBar() -> [Int] {
        let kind = UICollectionView.elementKindSectionHeader
        let edge = list.adjustedContentInset.top
        return list.indexPathsForVisibleSupplementaryElements(ofKind: kind).filter { path in
            guard let heading = list.supplementaryView(forElementKind: kind, at: path) else { return false }
            return heading.convert(heading.bounds, to: window).maxY > edge + 1
        }.map(\.section).sorted()
    }

    /// How far the darkest point of the status bar's area is from the background, 0 to 1.
    func statusBarInk() throws -> Double {
        try #require(window.safeAreaInsets.top > 20, "The display has no status bar")
        let area = CGRect(x: 0, y: 0, width: window.bounds.width, height: window.safeAreaInsets.top)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: area, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let drawn = try #require(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: drawn.width * drawn.height)
        let isDrawn = pixels.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: drawn.width, height: drawn.height, bitsPerComponent: 8,
                    bytesPerRow: drawn.width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(drawn, in: CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height))
            return true
        }
        try #require(isDrawn)
        return Double(try #require(pixels.max()) - (try #require(pixels.min()))) / 255
    }

    private static func all<View: UIView>(_ type: View.Type, in view: UIView) -> [View] {
        (view as? View).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) }
    }
}
#endif
