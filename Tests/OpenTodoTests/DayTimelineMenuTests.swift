#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import OpenTodo

/// The menus of Today's timeline while the time moves on (issue #68). The timeline is drawn
/// again every minute. When a menu is drawn again with it, iOS replaces the items of an open
/// one, and a tap at that moment does nothing. Invented data only.
@Suite("Timeline menus while the time moves on", .serialized)
@MainActor
struct DayTimelineMenuTests {
    /// Twelve minutes, so that the free time around the block moves on as well.
    @Test("The minutes leave a block's open menu alone")
    func openMenu() async throws {
        let timeline = try await TimelineWindow()
        defer { timeline.close() }
        try timeline.openBlockMenu()
        try await timeline.wait("The menu never opened") { timeline.menuBuilds > 0 }

        // Just after its first drawing SwiftUI may draw a block again without asking whether it
        // changed. What counts is that this ends, well before the block begins at 8:00.
        var quietMinutes = 0
        for _ in 0..<90 where quietMinutes < 12 {
            let builds = timeline.menuBuilds
            try await timeline.nextMinute()
            quietMinutes = timeline.menuBuilds == builds ? quietMinutes + 1 : 0
        }
        #expect(quietMinutes == 12, "The open menu was built \(timeline.menuBuilds) times")
    }

    @Test("A block and a free time are drawn again for what they show, not for the time")
    func drawnAgain() throws {
        let task = Sample.notes
        let lists = TaskLists(repository: FixtureRepository())
        let model = DayTimelineModel(lists: lists, calendarEvents: nil)
        let actions = DayTimelineActions(lists: lists, complete: { _ in }, taskMenu: { _ in EmptyView() })
        func block(
            _ task: TaskItem, minute: Int = 11, actions: DayTimelineActions<EmptyView>
        ) throws -> DayTimelineTaskBlock<EmptyView> {
            let planner = DayTimelinePlanner(now: try Sample.time(minute: minute), calendar: .current)
            let day = try #require(planner.timeline(tasks: [task]))
            return DayTimelineTaskBlock(
                block: try #require(day.blocks.first), task: task, height: 36, day: day, model: model,
                actions: actions, edit: { _ in })
        }
        let first = try block(task, actions: actions)
        let later = try block(task, minute: 31, actions: actions)
        #expect(first.day.gaps != later.day.gaps)
        #expect(first == later)
        var renamed = task
        renamed.title = "Write more notes"
        #expect(try first != block(renamed, actions: actions))
        let newActions = DayTimelineActions(lists: lists, complete: { _ in }, taskMenu: { _ in EmptyView() })
        #expect(try first != block(task, actions: newActions), "The window made its actions again")

        let (start, end) = (try Sample.time(minute: 15), try Sample.time(minute: 55))
        let gap = DayTimelineGap(gap: start..<end, height: 36, tasks: [Sample.bill]) { _ in }
        #expect(gap == DayTimelineGap(gap: start..<end, height: 36, tasks: [Sample.bill]) { _ in })
        #expect(
            gap != DayTimelineGap(gap: start.addingTimeInterval(300)..<end, height: 36, tasks: [Sample.bill]) { _ in })
        #expect(gap != DayTimelineGap(gap: start..<end, height: 36, tasks: []) { _ in })
    }
}

/// 11 March 2026 with a task at 8:00 and one without a time.
private enum Sample {
    static let day = CalendarDay(year: 2026, month: 3, day: 11)
    static let notes = TaskItem(
        id: "notes", title: "Write notes", due: .floating(day, hour: 8), createdAt: .distantPast)
    static let bill = TaskItem(id: "bill", title: "Pay the bill", due: .allDay(day), createdAt: .distantPast)

    /// `minute` past 6:00.
    static func time(minute: Int) throws -> Date {
        try #require(day.instant(at: WallTime(hour: 6, minute: minute), in: .current))
    }
}

/// The timeline in a real window, from 6:11 on.
@MainActor
private final class TimelineWindow {
    private final class Time: Sendable {
        private let state: Mutex<Date>

        init(_ date: Date) { state = Mutex(date) }

        var date: Date {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    /// How often the block's menu was built. It starts with the first time it opens.
    private(set) var menuBuilds = 0
    /// How often the timeline was drawn: it asks for its banners each time.
    private var drawings = 0
    private let window: UIWindow
    private let time: Time
    private let clock: MinuteClock
    private let updates: Task<Void, Never>

    init() async throws {
        let time = Time(try Sample.time(minute: 11))
        let lists = TaskLists(repository: FixtureRepository(tasks: [Sample.notes, Sample.bill]), now: { time.date })
        self.time = time
        clock = MinuteClock(time: { time.date }, sleep: { _ in throw CancellationError() })
        updates = Task { await lists.run() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let actions = DayTimelineActions(
            lists: lists, complete: { _ in },
            taskMenu: { [weak self] _ in
                let _ = self?.countMenuBuild()
                Button(String("Complete")) {}
            })
        window.rootViewController = UIHostingController(
            rootView: DayTimelineView(actions: actions, calendarEvents: nil) { [weak self] in
                let _ = self?.countDrawing()
            }
            .environment(\.minuteClock, clock))
        window.makeKeyAndVisible()
        try await wait("The timeline never showed its menus") { blockMenu != nil }
    }

    func close() {
        updates.cancel()
        blockMenu?.contextMenuInteraction?.dismissMenu()
        window.isHidden = true
        window.rootViewController = nil
    }

    func openBlockMenu() throws { try #require(blockMenu).performPrimaryAction() }

    /// Moves the time on and waits until the timeline is drawn for it, and its open menu, which
    /// follows with a later turn of the run loop.
    func nextMinute() async throws {
        let before = drawings
        time.date += 60
        await clock.run()
        try await wait("The timeline does not follow the clock") { drawings > before }
        for _ in 0..<2 {
            await withCheckedContinuation { turn in
                RunLoop.main.perform(inModes: [.common]) { turn.resume() }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        Issue.record(problem)
        throw CancellationError()
    }

    private func countMenuBuild() { menuBuilds += 1 }
    private func countDrawing() { drawings += 1 }

    /// At the trailing edge; the free time's menus begin beside the hours.
    private var blockMenu: UIButton? {
        func buttons(in view: UIView) -> [UIButton] {
            (view as? UIButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        return buttons(in: window).first {
            $0.showsMenuAsPrimaryAction && $0.convert($0.bounds, to: window).minX > window.bounds.midX
        }
    }
}
#endif
