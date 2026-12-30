#if os(iOS)
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// The Today widget never needs more room than the widget has: nothing is cut off at its
/// edges (TestFlight report TF-7: the large widget's header and "… more" were cut off;
/// issue #38: counts at accessibility sizes).
///
/// The widget's content is laid out at the pinned iPhone 17's widget sizes (as the screen
/// snapshots draw it) at every text size from the smallest to AX5, in the test run's
/// language (CI runs this bundle in English and in German), with 0, 1, 12 and 112 tasks in
/// a list of today, of an earlier day ("As of …") and one too old ("Open the app …"),
/// signed out, before the app wrote anything and withheld (issue #81), and for the Inbox and a
/// project (issue #128) with a long name. Its text keeps its lines and is never
/// shrunk (``TodayWidgetContentView``), so a layout that does not fit measures taller or
/// wider than the widget instead of being quietly cut short.
@MainActor
@Suite("Today widget layout")
struct TodayWidgetLayoutTests {
    @Test("The content fits the widget at every text size", arguments: TodayWidgetSize.allCases)
    func fitsTheWidget(_ size: TodayWidgetSize) throws {
        let rows = ScreenFixture().todayWidgetRows()
        try expectFit(size, TodayWidgetScenario.all(rows: rows))
    }

    @Test("The Inbox and a project fit too, whatever they are called", arguments: TodayWidgetSize.allCases)
    func listsFitTheWidget(_ size: TodayWidgetSize) throws {
        try expectFit(size, TodayWidgetScenario.lists(rows: ScreenFixture().todayWidgetRows()))
    }

    @Test(
        "So does every other text size and row spacing (issue #128)", arguments: TodayWidgetSize.allCases,
        TodayWidgetStyle.others)
    func stylesFitTheWidget(_ size: TodayWidgetSize, _ style: TodayWidgetStyle) throws {
        let rows = ScreenFixture().todayWidgetRows()
        let scenarios = (TodayWidgetScenario.all(rows: rows) + TodayWidgetScenario.lists(rows: rows))
            .filter { $0.content.rows.count != 1 }
        try expectFit(size, scenarios, style)
    }

    private func expectFit(
        _ size: TodayWidgetSize, _ scenarios: [TodayWidgetScenario], _ style: TodayWidgetStyle = .standard
    ) throws {
        let fixture = ScreenFixture()
        let strings = try ScreenFixture.widgetStrings()
        let room = size.contentSize
        var overflows: [String] = []
        for scenario in scenarios {
            for typeSize in DynamicTypeSize.allCases {
                let view = TodayWidgetContentView(
                    content: scenario.content, date: Fixtures.referenceDate, size: size, style: style,
                    bundle: strings, calendar: fixture.calendar
                ) { _, circle in
                    circle
                }
                .environment(\.locale, Locale.current)
                .environment(\.calendar, fixture.calendar)
                .environment(\.timeZone, fixture.calendar.timeZone)
                .dynamicTypeSize(typeSize)
                let needed = UIHostingController(rootView: view).sizeThatFits(in: room)
                if needed.width > room.width + 0.5 || needed.height > room.height + 0.5 {
                    overflows.append("\(scenario.name) at \(typeSize): \(needed.width) × \(needed.height)")
                }
            }
        }
        #expect(
            overflows.isEmpty,
            "Larger than the \(size) widget's \(room.width) × \(room.height) points:\n\(overflows.joined(separator: "\n"))")
    }

    // MARK: - How many tasks fit (issue #128)

    /// The rows the widget draws, counted in its picture: each circle is marked, and only what is drawn
    /// counts, not what was measured and left out. Every mark is as high as the first one, so none is cut.
    private func shownRows(
        _ size: TodayWidgetSize, _ style: TodayWidgetStyle, at typeSize: DynamicTypeSize = .large
    ) throws -> Int {
        let fixture = ScreenFixture()
        let rows = (0..<24).map { index in
            WidgetTodayContent.Row(
                id: TaskID("row-\(index)"), title: "Synthetic \(index)", due: nil, deadline: nil, isOverdue: false,
                isEvening: false, priority: TaskItem.defaultPriority, isCompleted: false, canComplete: true)
        }
        let frame = size.widgetFrame
        let view = TodayWidgetContentView(
            content: WidgetTodayContent(status: .ready, rows: rows, openCount: rows.count),
            date: Fixtures.referenceDate, size: size, style: style, bundle: try ScreenFixture.widgetStrings(),
            calendar: fixture.calendar
        ) { _, circle in
            // As high as the symbol, without the tap area around it, which reaches to the next row's.
            circle.overlay { Color(red: 1, green: 0, blue: 1).padding(.vertical, style.spacing / 2) }
        }
        .padding(TodayWidgetSize.margin)
        .frame(width: frame.width, height: frame.height)
        .background(.white)
        .environment(\.colorScheme, .light)
        .environment(\.locale, Locale.current)
        .dynamicTypeSize(typeSize)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let marks = try MarkedRuns(#require(renderer.cgImage), column: Int(TodayWidgetSize.margin * 2) + 8).lengths
        for mark in marks { #expect(abs(mark - marks[0]) <= 2, "A row is cut off: \(marks)") }
        return marks.count
    }

    @Test("Smaller text and closer rows each show more tasks, together the most", arguments: TodayWidgetSize.allCases)
    func showsMore(_ size: TodayWidgetSize) throws {
        let standard = try shownRows(size, .standard)
        let small = try shownRows(size, TodayWidgetStyle(textSize: .small))
        let close = try shownRows(size, TodayWidgetStyle(rowSpacing: .compact))
        let both = try shownRows(size, TodayWidgetStyle(textSize: .small, rowSpacing: .compact))
        print("Rows in the \(size) widget: standard \(standard), small \(small), compact \(close), both \(both)")
        #expect(standard == size.mostRows(in: .standard), "As before there was a choice")
        #expect(small > standard)
        #expect(close > standard)
        #expect(both > max(small, close))
    }

    @Test("The medium widget still shows a task with accessibility text")
    func mediumShowsTask() throws {
        #expect(try shownRows(.medium, .standard, at: .accessibility2) >= 1)
    }

    @Test("An outdated list with no rows does not promise zero open tasks")
    func outdatedCount() {
        let old = WidgetTodayContent(status: .ready, freshness: .outdated)
        #expect(old.headingCount == nil)
        #expect(WidgetTodayContent(status: .ready).headingCount == 0)
    }

    @Test("A previous day's date remains visible at the largest text size")
    func mediumAge() throws {
        let fixture = ScreenFixture()
        let rows = fixture.todayWidgetRows()
        for listed in [[], rows] {
            func picture(daysAgo: Int) throws -> Data {
                let content = WidgetTodayContent(
                    status: .ready, rows: listed, openCount: listed.count,
                    updatedAt: Fixtures.referenceDate.addingTimeInterval(-86_400 * Double(daysAgo)),
                    freshness: .earlierDay)
                return try render(content, size: .medium, fixture: fixture)
            }
            // Only the update date changes. A header alone would yield identical images.
            let yesterday = try picture(daysAgo: 1)
            let earlier = try picture(daysAgo: 2)
            #expect(yesterday != earlier)
        }
    }

    private func render(
        _ content: WidgetTodayContent, size: TodayWidgetSize, fixture: ScreenFixture, privacy: Bool = false
    ) throws -> Data {
        let room = size.contentSize
        let view = TodayWidgetContentView(
            content: content, date: Fixtures.referenceDate, size: size, bundle: try ScreenFixture.widgetStrings(),
            calendar: fixture.calendar
        ) { _, circle in circle }
        .frame(width: room.width, height: room.height)
        .dynamicTypeSize(.accessibility5)
        .redacted(reason: privacy ? .privacy : [])
        .padding(TodayWidgetSize.margin)
        .background(.white)
        .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try #require(renderer.uiImage?.pngData())
    }

    @Test("A private widget hides the encrypted count at the largest text size")
    func privateWidgets() throws {
        let fixture = ScreenFixture()
        func countImage(_ number: Int, privacy: Bool) throws -> Data {
            try render(
                WidgetTodayContent(status: .withheld, withheldCount: number),
                size: .small, fixture: fixture, privacy: privacy)
        }
        let visible = try countImage(12, privacy: false)
        let hidden = try countImage(12, privacy: true)
        let otherHidden = try countImage(13, privacy: true)
        #expect(visible != hidden)
        #expect(hidden == otherHidden)

        // A completed task beyond the displayed rows would change the "more" footer.
        // At AX5 that footer overlaps the privacy bars, so it must stay out of the picture.
        var list = WidgetTodayContent(status: .ready, rows: fixture.todayWidgetRows(), openCount: 112)
        let before = try render(list, size: .large, fixture: fixture, privacy: true)
        list.rows[list.rows.count - 1].isCompleted.toggle()
        let after = try render(list, size: .large, fixture: fixture, privacy: true)
        #expect(before == after)
    }

    @Test("The date of an earlier list fits the Lock Screen at larger text sizes")
    func lockScreenAge() {
        let task = WidgetTodayContent.Row(
            id: TaskID("one"), title: "Pay the electricity bill", due: nil, deadline: nil, isOverdue: false,
            isEvening: false, priority: TaskItem.defaultPriority, isCompleted: false, canComplete: true)
        let date = Fixtures.referenceDate
        let content = WidgetTodayContent(
            status: .ready, rows: [task], openCount: 1,
            updatedAt: date.addingTimeInterval(-86_400), freshness: .earlierDay)
        let room = CGSize(width: 160, height: 60)
        let view = TodayAccessoryView(content: content, date: date).dynamicTypeSize(.accessibility2)
        let needed = UIHostingController(rootView: view).sizeThatFits(in: room)
        #expect(needed.height <= room.height + 0.5)
    }

    @Test("Larger text on the device makes the small text larger too", arguments: TodayWidgetSize.allCases)
    func followsDynamicType(_ size: TodayWidgetSize) throws {
        let style = TodayWidgetStyle(textSize: .small, rowSpacing: .compact)
        let rows = try [DynamicTypeSize.large, .xxxLarge, .accessibility5].map { try shownRows(size, style, at: $0) }
        #expect(rows[0] > rows[1])
        #expect(rows[1] > rows[2])
    }
}

/// The runs of ``TodayWidgetLayoutTests``' mark in one column of a picture, in pixels.
private struct MarkedRuns {
    private(set) var lengths: [Int] = []

    init(_ image: CGImage, column: Int) throws {
        let (width, height) = (image.width, image.height)
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = [UInt8](
            UnsafeRawBufferPointer(start: try #require(context.data), count: width * height * 4))
        var length = 0
        for row in 0...height {
            let offset = (row * width + column) * 4
            if row < height, pixels[offset] > 200, pixels[offset + 1] < 60, pixels[offset + 2] > 200 {
                length += 1
            } else if length > 0 {
                lengths.append(length)
                length = 0
            }
        }
    }
}

extension TodayWidgetStyle {
    /// Every style but the standard one.
    static let others: [TodayWidgetStyle] = TodayWidgetTextSize.allCases.flatMap { textSize in
        TodayWidgetRowSpacing.allCases.map { TodayWidgetStyle(textSize: textSize, rowSpacing: $0) }
    }.filter { $0 != .standard }
}

/// What the widget can show, for ``TodayWidgetLayoutTests``.
struct TodayWidgetScenario {
    let name: String
    let content: WidgetTodayContent

    /// Not ready, signed out and withheld with and without a number, then 0, 1, 12 and 112 open tasks (the twelve `rows`
    /// listed) in a list of today, of the day before and one too old.
    static func all(rows: [WidgetTodayContent.Row]) -> [TodayWidgetScenario] {
        var scenarios = [
            TodayWidgetScenario(name: "not ready", content: WidgetTodayContent(status: .notReady)),
            TodayWidgetScenario(name: "signed out", content: WidgetTodayContent(status: .signedOut)),
            TodayWidgetScenario(name: "withheld", content: WidgetTodayContent(status: .withheld)),
            TodayWidgetScenario(
                name: "withheld, 12 tasks", content: WidgetTodayContent(status: .withheld, withheldCount: 12)),
            TodayWidgetScenario(
                name: "withheld, 112 tasks", content: WidgetTodayContent(status: .withheld, withheldCount: 112)),
        ]
        let yesterday = Fixtures.referenceDate.addingTimeInterval(-86_400)
        let ages: [(String, TodaySnapshot.Freshness, Date)] = [
            ("today's", .current, Fixtures.referenceDate),
            ("yesterday's", .earlierDay, yesterday),
            ("outdated", .outdated, yesterday),
        ]
        for (age, freshness, updatedAt) in ages {
            for count in [0, 1, 12, 112] {
                let listed = Array(rows.prefix(count))
                scenarios.append(
                    TodayWidgetScenario(
                        name: "\(count) tasks, \(age) list",
                        content: WidgetTodayContent(
                            status: .ready, account: SharedAccount(id: "account-1"), rows: listed, openCount: count,
                            updatedAt: updatedAt, freshness: freshness)))
            }
        }
        return scenarios
    }

    /// The Inbox of a workspace and a project (issue #128) with open tasks, without any, from the day
    /// before, and why they can't be shown.
    static func lists(rows: [WidgetTodayContent.Row]) -> [TodayWidgetScenario] {
        let account = SharedAccount(id: "account-1")
        let project = WidgetListID(account: account.id, place: .project("p1", namesake: nil))
        let inbox = WidgetListID(account: account.id, place: .inbox("w1"))
        let long = "Kitchen renovation, contractors, deliveries and everything that still has to be decided"
        let sources: [(String, WidgetTodayContent.Source)] = [
            ("project", .list(project, .project(long))), ("unnamed project", .list(project, .project(nil))),
            ("inbox", .list(inbox, .inbox(workspace: long))), ("only inbox", .list(inbox, .inbox(workspace: nil))),
        ]
        let states: [(String, WidgetTodayContent.Status)] = [
            ("not ready", .notReady), ("signed out", .signedOut), ("withheld", .withheld),
            ("in another account", .otherAccount), ("gone", .gone),
        ]
        let yesterday = Fixtures.referenceDate.addingTimeInterval(-86_400)
        var scenarios: [TodayWidgetScenario] = []
        for (name, source) in sources {
            for (state, status) in states {
                scenarios.append(
                    TodayWidgetScenario(
                        name: "\(name) \(state)", content: WidgetTodayContent(status: status, source: source)))
            }
            for (listed, open) in [(0, 0), (12, 12), (12, 11_112), (12, 88_888)] {
                for freshness in [TodaySnapshot.Freshness.current, .earlierDay] {
                    scenarios.append(
                        TodayWidgetScenario(
                            name: "\(name) with \(open) tasks, \(freshness)",
                            content: WidgetTodayContent(
                                status: .ready, account: account, rows: Array(rows.prefix(listed)), openCount: open,
                                updatedAt: yesterday, freshness: freshness, source: source)))
                }
            }
        }
        return scenarios
    }
}

// MARK: - Shared with the screen snapshots

/// One of several widgets on a screen.
struct TodayWidgetSample: Identifiable {
    let size: TodayWidgetSize
    let content: WidgetTodayContent
    var style = TodayWidgetStyle.standard
    var id: TodayWidgetSize { size }
}

extension TodayWidgetSize {
    /// The widget's size on the pinned iPhone 17: 170 × 170, 364 × 170 and 364 × 382 points.
    var widgetFrame: CGSize {
        switch self {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .large: CGSize(width: 364, height: 382)
        }
    }

    /// The system's content margins on the iPhone.
    static let margin: CGFloat = 16

    /// The room inside the margins.
    var contentSize: CGSize {
        CGSize(width: widgetFrame.width - 2 * Self.margin, height: widgetFrame.height - 2 * Self.margin)
    }
}

extension ScreenFixture {
    /// The widget extension's bundle, with its "Widgets" strings.
    static func widgetStrings() throws -> Bundle {
        let plugIns = try #require(Bundle.main.builtInPlugInsURL)
        return try #require(Bundle(url: plugIns.appendingPathComponent("OpenTodoWidgets.appex")))
    }

    /// Twelve rows of the sample tasks, the long title among the first: two overdue, the
    /// fifth one that the widget cannot complete (a repeating task).
    func todayWidgetRows() -> [WidgetTodayContent.Row] {
        let keys: [Fixtures.SampleTask] = [
            .expenseReport, .renewPassport, .longTitle, .callPlumber, .standUpNotes, .tokyoCall, .buyMilk,
            .labelBoxes, .onboardingGuide, .weekendIdeas, .electricityBill, .prepareSlides,
        ]
        return keys.enumerated().map { index, key in
            let task = task(key)
            return WidgetTodayContent.Row(
                id: task.id, title: task.title, due: task.due, deadline: task.deadline, isOverdue: index < 2,
                isEvening: false, priority: task.priority, isCompleted: false, canComplete: index != 4)
        }
    }

    /// The same tasks once more, as others: a row's ID is in a list once.
    func todayWidgetRows(after count: Int) -> [WidgetTodayContent.Row] {
        todayWidgetRows().enumerated().map { index, row in
            var row = row
            row.id = TaskID("again-\(count + index)")
            return row
        }
    }
}

/// An approximation of how a Home Screen draws the widget (``ScreenSnapshotTests``): in
/// full colour on the widget's background, or on a tinted or clear Home Screen in one
/// colour that keeps only the content's opacity (the content as a mask). The system draws
/// the accent group in the tint and the rest in white; one colour for both is close enough
/// to show that no circle keeps its priority colour.
struct TodayWidgetHomeScreen: ViewModifier {
    let appearance: ScreenSnapshotTests.TodayWidgetAppearance

    /// The tint a tinted Home Screen could have (a warm yellow).
    private static let tint = Color(red: 1, green: 0.84, blue: 0.55)

    func body(content: Content) -> some View {
        switch appearance {
        case .fullColor:
            content
        case .tinted:
            Self.tint.mask { content.environment(\.colorScheme, .dark) }
        case .clear:
            Color.white.mask { content.environment(\.colorScheme, .dark) }
        }
    }

    /// The widget's own background: the system's in full colour, a dark tinted or a light
    /// glass stand-in otherwise.
    @ViewBuilder static func background(_ appearance: ScreenSnapshotTests.TodayWidgetAppearance) -> some View {
        switch appearance {
        case .fullColor: Color(uiColor: .secondarySystemBackground)
        case .tinted: Color(red: 0.17, green: 0.14, blue: 0.09)
        case .clear: Color.white.opacity(0.18)
        }
    }

    /// Behind the widget: the screen's background, or a stand-in wallpaper for the clear
    /// Home Screen's glass to sit on.
    @ViewBuilder static func wallpaper(_ appearance: ScreenSnapshotTests.TodayWidgetAppearance) -> some View {
        switch appearance {
        case .fullColor: Color(uiColor: .systemBackground)
        case .tinted: Color.black
        case .clear:
            LinearGradient(
                colors: [Color(red: 0.16, green: 0.30, blue: 0.45), Color(red: 0.22, green: 0.38, blue: 0.30)],
                startPoint: .top, endPoint: .bottom)
        }
    }
}
#endif
