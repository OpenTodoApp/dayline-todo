import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// The warning about shared projects after a server restore (issue #81) in Today's timeline: whole
/// above the hours where there is room, and in view where it scrolls along with them. At 15:10, so
/// that the hour the timeline opens at is far below. On the Mac in a window that never comes on
/// screen. Invented data only.
@Suite("Timeline with a notice", .serialized)
@MainActor
struct DayTimelineNoticeTests {
    /// Between the bars: the narrowest current iPhone, and the iPad beside its sidebar.
    private nonisolated static let pages = [CGSize(width: 390, height: 620), CGSize(width: 546, height: 1040)]
    /// Where the header scrolls along: the largest text, on the iPhone also little height.
    private nonisolated static let scrolling: [TimelinePage.Kind] = {
        #if os(iOS)
        [.largestText, .littleHeight]
        #else
        [.largestText]
        #endif
    }()

    @Test("Above the hours the notice shows whole", arguments: pages)
    func pinned(size: CGSize) async throws {
        let page = try await TimelinePage(size: size, kind: .standard, noticeHeight: 213, showsNotice: true)
        defer { page.close() }
        try await page.wait("The notice is cut off") { abs(page.notice.height - 213) < 1 }
        try await page.settle()
        #expect(abs(page.notice.height - 213) < 1, "\(page.notice)")
        #expect(page.notice.minY >= 0 && page.notice.maxY < size.height / 2, "\(page.notice)")
    }

    @Test(
        "The timeline opens at the notice, and at the hour once it is dismissed", arguments: scrolling, [0, 700])
    func opensAtNotice(kind: TimelinePage.Kind, scrolled: CGFloat) async throws {
        let page = try await TimelinePage(kind: kind, noticeHeight: 1200, showsNotice: true)
        defer { page.close() }
        try await page.settle()
        #expect(page.isAtTop, "The header is at \(page.header)")
        #expect(abs(page.notice.height - 1200) < 1, "It scrolls with the page: \(page.notice)")

        // Down to Dismiss, which is at the notice's end.
        try page.scroll(to: scrolled)
        try await page.settle()
        #expect(page.header.minY < 100 - scrolled)
        await page.dismissNotice()
        try await page.wait("The hour never showed") { page.isAtHour }
        try await page.settle()
        #expect(page.isAtHour, "The header is at \(page.header)")
    }

    @Test("A notice that comes after the timeline opened is brought into view", arguments: scrolling)
    func noticeComesLater(kind: TimelinePage.Kind) async throws {
        let page = try await TimelinePage(kind: kind, noticeHeight: 1200, showsNotice: false)
        defer { page.close() }
        try await page.wait("The timeline didn't open at the hour") { page.isAtHour }
        try await page.settle()

        await page.showNotice()
        try await page.wait("The notice never came into view") { page.isAtTop && page.notice.height > 0 }
        try await page.settle()
        #expect(page.isAtTop, "The header is at \(page.header)")
    }

    @Test("Behind the user, a notice that goes leaves the page where it is", arguments: scrolling)
    func noticeLeftBehind(kind: TimelinePage.Kind) async throws {
        let page = try await TimelinePage(kind: kind, noticeHeight: 400, showsNotice: true)
        defer { page.close() }
        try await page.settle()
        try page.scroll(to: 1100)
        try await page.settle()
        let shown = page.header.minY
        #expect(shown < -1000)

        // Dismissed in another window.
        await page.dismissNotice()
        try await page.settle()
        #expect(abs(page.header.minY - shown) < 1, "The header went from \(shown) to \(page.header.minY)")
    }

    @Test("The sync status doesn't keep the timeline from the hour", arguments: scrolling)
    func offline(kind: TimelinePage.Kind) async throws {
        let page = try await TimelinePage(kind: kind, noticeHeight: 1200, showsNotice: false, isOffline: true)
        defer { page.close() }
        try await page.wait("The timeline didn't open at the hour") { page.isAtHour }
        try await page.settle()
        #expect(page.isAtHour, "The header is at \(page.header)")
    }

    // MARK: - The user goes somewhere else

    @Test("A notice doesn't move a page the user scrolled, until the page opens again")
    func scrolledHours() {
        var opening = DayTimelineOpening()
        #expect(opening.isFollowed)
        opening.headerShows(false)
        opening.userScrolls()
        opening.noticeChanges(waits: true)
        #expect(!opening.isFollowed)
        // Dealt with in another window.
        opening.noticeChanges(waits: false)
        #expect(!opening.isFollowed)
        opening.pageAppears()
        #expect(opening.isFollowed)
    }

    @Test("Dismissed where it is, the notice makes way for the hour. Left behind, it doesn't")
    func scrolledNotice() {
        var opening = DayTimelineOpening()
        opening.headerShows(true)
        opening.noticeChanges(waits: true)
        opening.userScrolls()
        var left = opening
        opening.noticeChanges(waits: false)
        #expect(opening.isFollowed)
        // At the hour again: the next notice is brought into view.
        opening.noticeChanges(waits: true)
        #expect(opening.isFollowed)

        left.headerShows(false)
        left.noticeChanges(waits: false)
        #expect(!left.isFollowed)
    }
}

/// The app's timeline with a notice as tall as the test says, on 11 March 2026 at 15:10 unless it says otherwise.
@MainActor
final class TimelinePage {
    enum Kind: Sendable {
        /// The header stays above the hours.
        case standard
        case largestText
        #if os(iOS)
        /// An iPhone on its side.
        case littleHeight
        #endif

        var size: CGSize {
            switch self {
            case .standard, .largestText: CGSize(width: 546, height: 1040)
            #if os(iOS)
            case .littleHeight: CGSize(width: 844, height: 280)
            #endif
            }
        }
    }

    /// What a test changes while the page is open.
    @Observable
    @MainActor
    final class Look {
        var kind: Kind
        var noticeHeight: CGFloat
        var now: Date
        /// What the keyboard covers at the bottom.
        var keyboard: CGFloat = 0

        init(kind: Kind, noticeHeight: CGFloat, now: Date) {
            self.kind = kind
            self.noticeHeight = noticeHeight
            self.now = now
        }
    }

    /// The header's first line, and the notice.
    fileprivate(set) var header = CGRect.null
    fileprivate(set) var notice = CGRect.null
    let look: Look
    let day: CalendarDay
    let repository: FixtureRepository
    private let lists: TaskLists
    private let updates: Task<Void, Never>
    nonisolated static let day = CalendarDay(year: 2026, month: 3, day: 11)

    /// 14 hours up, or at least 1,000 points.
    var isAtHour: Bool { header.minY < -1000 }
    var isAtTop: Bool { (0..<100).contains(header.minY) }

    init(
        size: CGSize? = nil, kind: Kind, noticeHeight: CGFloat, showsNotice: Bool, isOffline: Bool = false,
        day: CalendarDay = TimelinePage.day, dayStartMinutes: Int = 0,
        at time: WallTime = WallTime(hour: 15, minute: 10)
    ) async throws {
        let now = try #require(day.instant(at: time, in: .current))
        look = Look(kind: kind, noticeHeight: noticeHeight, now: now)
        self.day = day
        repository = FixtureRepository(
            tasks: [
                TaskItem(id: "notes", title: "Write notes", due: .floating(day, hour: 8), createdAt: .distantPast),
                TaskItem(id: "bill", title: "Pay the bill", due: .allDay(day), createdAt: .distantPast),
            ], now: { now }, dayStartMinutes: dayStartMinutes)
        let lists = TaskLists(repository: repository, now: { now })
        self.lists = lists
        updates = Task { await lists.run() }
        host = try Host(size: size ?? kind.size)
        if showsNotice { await showNotice() }
        if isOffline {
            await repository.setOffline(true)
            try await wait("The status never came") { lists.status.banner != nil }
        }
        try await wait("The tasks never came") { !lists.today.tasks.isEmpty }
        host.show(TimelinePageContent(page: self, lists: lists))
        try await wait("The timeline never showed") { !header.isNull }
    }

    func close() {
        updates.cancel()
        host.close()
    }

    func showNotice() async {
        await repository.simulateRestoreAccessLoss(
            RestoreAccessNotice(id: UUID(), hasUnconfirmedOwnership: true, hasRemovedProjects: false))
        try? await wait("The notice never came") { lists.status.restoreAccessNotice != nil }
    }

    func dismissNotice() async {
        guard let notice = lists.status.restoreAccessNotice else { return }
        await lists.status.dismissRestoreAccessNotice(notice)
    }

    func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            host.layOut()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(16))
        } while ContinuousClock.now < deadline
        Issue.record("\(problem): the header is at \(header), the notice at \(notice)")
        throw CancellationError()
    }

    /// Until nothing has moved for a while.
    func settle() async throws {
        var previous: [CGRect] = []
        var matching = 0
        try await wait("The page never came to rest") {
            let current = [header, notice, host.visible]
            matching = current == previous ? matching + 1 : 0
            previous = current
            return matching >= 12
        }
    }

    // MARK: - The window

    private let host: Host

    func scroll(to y: CGFloat) throws { try host.scroll(to: y) }

    #if os(iOS)
    /// The part of the page below its bar, in the page, and how high the whole page is.
    var visible: CGRect { host.visible }
    var height: CGFloat { host.page?.contentSize.height ?? 0 }

    /// The window as after the device was turned.
    func turn(to size: CGSize) { host.resize(to: size) }
    #endif

    #if os(iOS)
    @MainActor
    private final class Host {
        private let window: UIWindow

        init(size: CGSize) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
        }

        func show(_ view: some View) {
            let host = UIHostingController(rootView: view)
            // The simulator's own status bar and home indicator don't change the result.
            host.safeAreaRegions = []
            window.rootViewController = host
            window.makeKeyAndVisible()
        }

        func layOut() { window.layoutIfNeeded() }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        func resize(to size: CGSize) { window.frame.size = size }

        /// The highest of the scroll views. The bar above the hours can have others.
        var page: UIScrollView? {
            func all(in view: UIView) -> [UIScrollView] {
                ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            return all(in: window).max { $0.contentSize.height < $1.contentSize.height }
        }

        var visible: CGRect {
            guard let page else { return .null }
            return page.bounds.inset(by: page.adjustedContentInset)
        }

        func scroll(to y: CGFloat) throws {
            let page = try #require(page)
            page.contentOffset.y = y - page.adjustedContentInset.top
        }
    }
    #else
    @MainActor
    private final class Host {
        private let window: NSWindow

        init(size: CGSize) throws {
            _ = NSApplication.shared
            window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
        }

        func show(_ view: some View) {
            let size = window.frame.size
            window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        }

        func layOut() { window.contentView?.layoutSubtreeIfNeeded() }

        /// Only the header is measured here.
        var visible: CGRect { .null }

        func close() {
            window.contentView = nil
            window.close()
        }

        /// The page is the outermost scroll view.
        func scroll(to y: CGFloat) throws {
            func first(in view: NSView) -> NSScrollView? {
                view as? NSScrollView ?? view.subviews.lazy.compactMap { first(in: $0) }.first
            }
            let page = try #require(window.contentView.flatMap { first(in: $0) })
            page.contentView.scroll(to: CGPoint(x: 0, y: y))
            page.reflectScrolledClipView(page.contentView)
        }
    }
    #endif
}

private struct TimelinePageContent: View {
    let page: TimelinePage
    let lists: TaskLists

    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #else
    @State private var selection: Set<TaskID> = []
    @FocusState private var focus: MacFocus?
    #endif

    var body: some View {
        timeline
            .environment(\.fixedNow, page.look.now)
            .dynamicTypeSize(page.look.kind == .largestText ? .accessibility5 : .large)
            #if os(iOS)
        .environment(\.verticalSizeClass, page.look.kind == .littleHeight ? .compact : verticalSizeClass)
        .safeAreaPadding(.bottom, page.look.keyboard)
            #endif
    }

    private var timeline: some View {
        DayTimelineView(actions: actions, calendarEvents: nil) {
            Color.clear.frame(height: 1)
                .onGeometryChange(for: CGRect.self) {
                    $0.frame(in: .global)
                } action: {
                    page.header = $0
                }
            if lists.status.restoreAccessNotice != nil {
                PinnedStatusBanners { Color.gray.frame(height: page.look.noticeHeight) }
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .global)
                    } action: {
                        page.notice = $0
                    }
            }
        }
    }

    private var actions: DayTimelineActions<EmptyView> {
        #if os(macOS)
        DayTimelineActions(
            lists: lists, complete: { _ in }, taskMenu: { _ in EmptyView() }, selection: $selection, focus: $focus,
            editTitle: { _ in })
        #else
        DayTimelineActions(lists: lists, complete: { _ in }, taskMenu: { _ in EmptyView() })
        #endif
    }
}
