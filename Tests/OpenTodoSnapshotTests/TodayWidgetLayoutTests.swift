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
/// signed out, before the app wrote anything and withheld (issue #81). Its text keeps its lines and is never
/// shrunk (``TodayWidgetContentView``), so a layout that does not fit measures taller or
/// wider than the widget instead of being quietly cut short.
@MainActor
@Suite("Today widget layout")
struct TodayWidgetLayoutTests {
    @Test("The content fits the widget at every text size", arguments: TodayWidgetSize.allCases)
    func fitsTheWidget(_ size: TodayWidgetSize) throws {
        let fixture = ScreenFixture()
        let strings = try ScreenFixture.widgetStrings()
        let room = size.contentSize
        var overflows: [String] = []
        for scenario in TodayWidgetScenario.all(rows: fixture.todayWidgetRows()) {
            for typeSize in DynamicTypeSize.allCases {
                let view = TodayWidgetContentView(
                    content: scenario.content, date: Fixtures.referenceDate, size: size, bundle: strings,
                    calendar: fixture.calendar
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
}

// MARK: - Shared with the screen snapshots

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
