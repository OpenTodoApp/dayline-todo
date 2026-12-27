#if os(iOS)
import Darwin
import Dispatch
import Observation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import OpenTodo

/// The menus of Today's timeline while the time moves on (issue #68). The timeline is drawn
/// again every minute. When a menu is drawn again with it, iOS replaces an open one, and a tap
/// at that moment does nothing. Invented data only.
@Suite("Timeline menus while the time moves on", .serialized)
@MainActor
struct DayTimelineMenuTests {
    /// While SwiftUI doesn't know the timeline's types yet, as just after a launch, and for all menus at a
    /// stretch: afterwards it knows them (``UnknownTypes``). Twelve minutes, so that the free time before
    /// the block moves on as well.
    @Test("The minutes leave an open menu alone")
    func openMenu() async throws {
        let types = try await UnknownTypes()
        defer { types.release() }
        for menu in TimelineWindow.Menu.allCases {
            let timeline = try await TimelineWindow()
            defer { timeline.close() }
            let freeTime = try timeline.startOfFreeTime
            try await timeline.open(menu)
            let builds = timeline.menuBuilds

            var replacedIn: [Int] = []
            for minute in 1...12 {
                let before = MenuReplacements.count
                try await timeline.nextMinute()
                if MenuReplacements.count != before { replacedIn.append(minute) }
            }
            #expect(replacedIn.isEmpty, "The minutes in which iOS replaced the open menu: \(menu)")
            #expect(timeline.menuBuilds == builds, "The open menu was built again: \(menu)")
            #expect(timeline.isMenuOpen, "\(menu)")
            #expect(try timeline.startOfFreeTime > freeTime, "The hours did not follow the time")
        }
        #expect(try await types.areUnknown, "SwiftUI worked out the types meanwhile, so this showed nothing")
    }

    @Test("A view is drawn again when it changes, not when only what is around it does")
    func redrawnWhenChanged() async throws {
        let types = try await UnknownTypes()
        defer { types.release() }
        let parent = RedrawParent()
        let window = try HostWindow(
            RedrawParentView(parent: parent) { (row: RedrawRow<Never>) in row.redrawnWhenChanged() })
        defer { window.close() }
        try await window.wait("Nothing was drawn") { parent.rows == ["Write notes"] }
        for _ in 0..<12 { try await parent.redraw(in: window) }
        #expect(parent.rows == ["Write notes"])
        parent.title = "Write more notes"
        try await window.wait("The change was not drawn") { parent.rows.count > 1 }
        #expect(parent.rows == ["Write notes", "Write more notes"])
        #expect(try await types.areUnknown, "SwiftUI worked out the types meanwhile, so this showed nothing")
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
    static let notes = {
        var task = TaskItem(id: "notes", title: "Write notes", due: .floating(day, hour: 8), createdAt: .distantPast)
        task.projectID = garden.id
        return task
    }()
    static let bill = TaskItem(id: "bill", title: "Pay the bill", due: .allDay(day), createdAt: .distantPast)
    static let garden = Project(id: ProjectID("garden"), name: "Garden")

    /// `minute` past 6:00.
    static func time(minute: Int) throws -> Date {
        try #require(day.instant(at: WallTime(hour: 6, minute: minute), in: .current))
    }
}

/// Draws a row of its title each time ``step`` changes.
@Observable
@MainActor
private final class RedrawParent {
    var step = 0
    var title = "Write notes"
    @ObservationIgnored private(set) var drawings = 0
    /// The titles the row was drawn with.
    @ObservationIgnored var rows: [String] = []

    func countDrawing() { drawings += 1 }

    func redraw(in window: HostWindow) async throws {
        let before = drawings
        step += 1
        try await window.wait("The parent was not drawn again") { drawings > before }
    }
}

private struct RedrawParentView<Kind, Row: View>: View {
    let parent: RedrawParent
    let guarded: (RedrawRow<Kind>) -> Row

    var body: some View {
        let step = parent.step
        let _ = parent.countDrawing()
        guarded(
            RedrawRow(title: parent.title) { [parent] title in
                _ = step
                parent.rows.append(title)
            })
    }
}

/// `Kind` only makes another type of it.
private struct RedrawRow<Kind>: View, Equatable {
    let title: String
    let drawn: (String) -> Void

    var body: some View {
        let _ = drawn(title)
        Text(verbatim: title)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.title == rhs.title }
}

/// Keeps SwiftUI from working out the types of views and values it meets for the first time, which it does
/// one after the other in the background. On a busy device that takes seconds after a launch. Until then it
/// doesn't ask a view's `==`, and a value in the environment can be new each time it is set.
@MainActor
private final class UnknownTypes {
    private enum Next<Kind> {}
    /// Another one each time: SwiftUI knows a type until the process ends.
    private static var kind: Any.Type = Never.self

    private let threads = HeldThreads()
    private var parent = RedrawParent()
    private var window: HostWindow?

    init() async throws {
        do {
            try await waitUntilHeld()
        } catch {
            release()
            throw error
        }
    }

    func release() {
        window?.close()
        window = nil
        threads.release()
    }

    /// Whether a view is drawn again although it is equal.
    var areUnknown: Bool {
        get async throws {
            let window = try #require(window)
            let before = parent.rows.count
            try await parent.redraw(in: window)
            return parent.rows.count > before
        }
    }

    /// What SwiftUI has begun it still finishes, with the types it meets meanwhile. It does so at a lower priority
    /// than the main thread's: on a busy device a type can stay unknown for as long as it is watched here, and be
    /// worked out later all the same. So that work goes on at the main thread's priority for as long.
    private func waitUntilHeld() async throws {
        let raised = RaisedThreads()
        defer { raised.lower() }
        for _ in 0..<40 {
            if !threads.areAllTaken { threads.takeMore() }
            raised.raise()
            let begun = threads.begun
            try watchNewType()
            for _ in 0..<10 where try await areUnknown { try await Task.sleep(for: .milliseconds(20)) }
            // A block that began meanwhile has the thread of work that ended, maybe SwiftUI's.
            if try await areUnknown, threads.areAllTaken, threads.begun == begun { return }
        }
        Issue.record(
            """
            SwiftUI could not be kept from working out types, with \(threads.begun) threads taken: \
            does it still use Dispatch's global queues?
            """)
        throw CancellationError()
    }

    private func watchNewType() throws {
        window?.close()
        parent = RedrawParent()
        func view<Kind>(of _: Kind.Type) -> AnyView {
            Self.kind = Next<Kind>.self
            return AnyView(RedrawParentView(parent: parent) { (row: RedrawRow<Next<Kind>>) in row.equatable() })
        }
        window = try HostWindow(view(of: Self.kind))
    }
}

/// Blocks that wait on Dispatch's default queue. While one of them is left without a thread, so is all work that
/// comes to the global queues later with the same or a lower priority, as SwiftUI's does.
private final class HeldThreads: Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let blocks = Mutex((queued: 0, begun: 0))

    /// How many blocks have a thread.
    var begun: Int { blocks.withLock { $0.begun } }

    /// Whether a block is left without a thread. How many there are is up to Dispatch.
    var areAllTaken: Bool { blocks.withLock { $0.begun < $0.queued } }

    func takeMore() {
        let more = 128
        blocks.withLock { $0.queued += more }
        for _ in 0..<more {
            DispatchQueue.global().async { [self] in
                blocks.withLock { $0.begun += 1 }
                gate.wait()
            }
        }
    }

    func release() {
        for _ in 0..<blocks.withLock({ $0.queued }) { gate.signal() }
    }
}

/// Threads of the app that do background work, at the main thread's priority until ``lower()``.
@MainActor
private final class RaisedThreads {
    private var overrides: [pthread_t: pthread_override_t] = [:]

    /// Also those that came since the last time.
    func raise() {
        var ports: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        let app = task_self_trap()
        guard task_threads(app, &ports, &count) == KERN_SUCCESS, let ports else { return }
        for port in UnsafeBufferPointer(start: ports, count: Int(count)) {
            if let thread = pthread_from_mach_thread_np(port), overrides[thread] == nil, isInBackground(thread) {
                overrides[thread] = pthread_override_qos_class_start_np(thread, QOS_CLASS_USER_INTERACTIVE, 0)
            }
            mach_port_deallocate(app, port)
        }
        vm_deallocate(app, vm_address_t(bitPattern: ports), vm_size_t(Int(count) * MemoryLayout<thread_act_t>.stride))
    }

    func lower() {
        for override in overrides.values { pthread_override_qos_class_end_np(override) }
        overrides = [:]
    }

    private func isInBackground(_ thread: pthread_t) -> Bool {
        var priority = QOS_CLASS_UNSPECIFIED
        pthread_get_qos_class_np(thread, &priority, nil)
        return priority == QOS_CLASS_UTILITY || priority == QOS_CLASS_BACKGROUND
    }
}

/// Counts how often the menu of one button is replaced while it is open.
@MainActor
private enum MenuReplacements {
    static var count = 0
    /// Counting goes through ``UIContextMenuInteraction/countedUpdate(_:)`` while there is one.
    static weak var counted: UIContextMenuInteraction? {
        willSet {
            guard (newValue == nil) != (counted == nil) else { return }
            let original = #selector(UIContextMenuInteraction.updateVisibleMenu(_:))
            guard let update = class_getInstanceMethod(UIContextMenuInteraction.self, original),
                let counting = class_getInstanceMethod(
                    UIContextMenuInteraction.self, #selector(UIContextMenuInteraction.countedUpdate(_:)))
            else { return }
            method_exchangeImplementations(update, counting)
        }
    }
}

extension UIContextMenuInteraction {
    /// Takes the place of `updateVisibleMenu(_:)`, which has this name meanwhile.
    @objc fileprivate func countedUpdate(_ change: (UIMenu) -> UIMenu) {
        if self === MenuReplacements.counted { MenuReplacements.count += 1 }
        countedUpdate(change)
    }
}

/// A view in a real window.
@MainActor
private final class HostWindow {
    let window: UIWindow

    init(_ view: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        show(view)
        window.makeKeyAndVisible()
    }

    func show(_ view: some View) { window.rootViewController = UIHostingController(rootView: view) }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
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
}

/// The timeline in a real window, from 6:11 on.
@MainActor
final class TimelineWindow {
    /// The menus the time does not change.
    enum Menu: CaseIterable {
        /// The projects to choose from.
        case filter
        case block
        /// The one after the block; the one before it begins now.
        case freeTime
    }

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
    private let host: HostWindow
    private let time: Time
    private let clock: MinuteClock
    private let updates: Task<Void, Never>
    private var opened: UIContextMenuInteraction?

    init() async throws {
        let time = Time(try Sample.time(minute: 11))
        let repository = FixtureRepository(projects: [Sample.garden], tasks: [Sample.notes, Sample.bill])
        let lists = TaskLists(repository: repository, now: { time.date })
        self.time = time
        clock = MinuteClock(time: { time.date }, sleep: { _ in throw CancellationError() })
        updates = Task { await lists.run() }
        host = try HostWindow(EmptyView())
        let actions = DayTimelineActions(
            lists: lists, complete: { _ in },
            taskMenu: { [weak self] _ in
                let _ = self?.countMenuBuild()
                Button(String("Complete")) {}
            })
        let view = DayTimelineView(actions: actions, calendarEvents: nil) { [weak self] in
            let _ = self?.countDrawing()
        }
        host.show(view.environment(\.minuteClock, clock))
        // The filter, two free times and the block between them.
        try await host.wait("The timeline never showed its menus") { menus.count == 4 }
    }

    func close() {
        updates.cancel()
        opened?.dismissMenu()
        MenuReplacements.counted = nil
        host.close()
    }

    /// Opens a menu as a tap does, and counts from then on how often it is replaced.
    func open(_ kind: Menu) async throws {
        let button =
            switch kind {
            case .filter: menus.first
            case .block: menus.first { frame($0).minX > host.window.bounds.midX }
            // Beside the hours.
            case .freeTime: menus.last { frame($0).minX < host.window.bounds.midX }
            }
        opened = try #require(button?.contextMenuInteraction)
        button?.performPrimaryAction()
        try await host.wait("The menu never opened") { isMenuOpen }
        MenuReplacements.counted = opened
    }

    /// Not while counting minutes: asking for the open menu replaces it.
    var isMenuOpen: Bool {
        var isOpen = false
        opened?.updateVisibleMenu {
            isOpen = true
            return $0
        }
        return isOpen
    }

    /// How far down the first free time begins.
    var startOfFreeTime: CGFloat {
        get throws { frame(try #require(menus.dropFirst().first)).minY }
    }

    /// Moves the time on and waits until the timeline is drawn for it, and its open menu, which
    /// follows with a later turn of the run loop.
    func nextMinute() async throws {
        let before = drawings
        time.date += 60
        await clock.run()
        try await host.wait("The timeline does not follow the clock") { drawings > before }
        for _ in 0..<2 {
            await withCheckedContinuation { turn in
                RunLoop.main.perform(inModes: [.common]) { turn.resume() }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    private func countMenuBuild() { menuBuilds += 1 }
    private func countDrawing() { drawings += 1 }

    /// The buttons with a menu, from top to bottom.
    private var menus: [UIButton] {
        func buttons(in view: UIView) -> [UIButton] {
            (view as? UIButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        return buttons(in: host.window).filter(\.showsMenuAsPrimaryAction).sorted { frame($0).minY < frame($1).minY }
    }

    private func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: host.window) }
}
#endif
