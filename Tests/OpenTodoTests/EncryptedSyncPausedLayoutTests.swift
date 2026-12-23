#if os(iOS)
import OpenTodoFeatures
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// "Encrypted sync paused" over the account's content (issues #81 and #35), as the app
/// places it, in real windows the size of compact iPhones. A test-only button style
/// exposes each button's frame and action through a transparent background. This checks
/// the layout and actions without changing the simulator's accessibility settings.
@Suite("Encrypted sync paused layout", .serialized)
@MainActor
struct EncryptedSyncPausedLayoutTests {
    @Test("Copying a review requires a new pasteboard entry with text")
    func copyingReview() {
        var revision = 2
        let refused = BlockedGroupText.checkedCopy(changeCount: { revision }, hasText: { true }, write: {})
        #expect(!refused)
        let empty = BlockedGroupText.checkedCopy(
            changeCount: { revision }, hasText: { false }, write: { revision += 1 })
        #expect(!empty)
        let written = BlockedGroupText.checkedCopy(
            changeCount: { revision }, hasText: { true }, write: { revision += 1 })
        #expect(written)
        let text = "enc: call Bob"
        #expect(BlockedGroupText.value(.text(text), Locale(identifier: "en")) == text)
    }

    /// iPhone SE with Larger Text display zoom, iPhone SE, the narrowest current iPhone, and
    /// iPhone SE on its side.
    private nonisolated static let screens = [
        CGSize(width: 320, height: 568), CGSize(width: 375, height: 667), CGSize(width: 390, height: 844),
        CGSize(width: 667, height: 375),
    ]
    private nonisolated static let languages = ["en", "de", "ar"]

    @Test("Both actions scroll into view at the largest text size", arguments: screens, languages)
    func everythingIsReachable(size: CGSize, language: String) async throws {
        let session = PausedSession(edit: UUID())
        let screen = try BannerScreen(size: size, language: language, reason: .valueTooLarge, session: session)
        defer { screen.close() }

        let banner = try await screen.settledBanner()
        #expect(screen.window.bounds.contains(banner.frame), "The banner is at \(banner.frame)")
        #expect(
            banner.frame.height <= size.height * EncryptedSyncPausedBanner.maximumHeightShare + 0.5,
            "The banner is \(banner.frame.height) points tall")
        #expect(screen.taskAreaHeight >= size.height / 2, "The tasks have \(screen.taskAreaHeight) points")
        #expect(
            banner.scrollView.contentSize.height > banner.frame.height,
            "The banner doesn't scroll, so this isn't the largest text size")
        #expect(banner.scrollView.contentSize.width <= banner.frame.width + 0.5, "The banner scrolls sideways")

        for button in [BannerScreen.Item.review, BannerScreen.Item.retry] {
            let frame = try await screen.expectReachable(button)
            #expect(frame.width >= 43.5 && frame.height >= 43.5, "\(button) is \(frame.size), too small to tap")
            // With display zoom the German button is taller than the banner: it shows in two parts.
            if size.width >= 375 {
                #expect(frame.height <= banner.frame.height, "\(button) never shows whole: \(frame)")
            }
        }
    }

    @Test("At the standard text size the whole banner shows without scrolling", arguments: languages)
    func standardSizeFits(language: String) async throws {
        let session = PausedSession(edit: UUID())
        let screen = try BannerScreen(
            size: CGSize(width: 390, height: 844), language: language, textSize: .large, reason: .valueTooLarge,
            session: session)
        defer { screen.close() }

        let banner = try await screen.settledBanner()
        #expect(banner.scrollView.contentSize.height <= banner.frame.height + 0.5)
        for button in [BannerScreen.Item.review, BannerScreen.Item.retry] {
            let frame = try await screen.settledFrame(of: button)
            #expect(banner.frame.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(button) is at \(frame)")
        }
    }

    @Test(
        "Review and Try Again act on this edit, and a failed review stays on the screen",
        arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], languages)
    func actions(textSize: UIContentSizeCategory, language: String) async throws {
        let edit = UUID()
        let session = PausedSession(edit: edit)
        let screen = try BannerScreen(
            size: CGSize(width: 375, height: 667), language: language, textSize: textSize, reason: .valueTooLarge,
            session: session)
        defer { screen.close() }
        let initialHeight = try await screen.settledBanner().scrollView.contentSize.height

        // The answer is `nil`: the edit can't be loaded. The banner grows by the message.
        try await screen.expectReachable(BannerScreen.Item.review)
        try screen.activate(BannerScreen.Item.review)
        try await screen.wait("The failed review shows no message") { screen.contentHeight > initialHeight }
        #expect(try await screen.settledBanner().scrollView.contentSize.height > initialHeight)
        #expect(session.reviewed == [edit])
        for item in [BannerScreen.Item.review, BannerScreen.Item.retry] {
            try await screen.expectReachable(item)
        }

        try screen.activate(BannerScreen.Item.retry)
        try await screen.wait("Try Again does nothing") { session.retries > 0 }
        #expect(session.retries == 1)
        #expect(session.discarded == 0)
    }

    @Test(
        "Changes that can only be reviewed together have the same two actions, and a failed review stays",
        arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge], ["en", "de"])
    func groupActions(textSize: UIContentSizeCategory, language: String) async throws {
        let group = UUID()
        let session = PausedSession(group: group)
        let screen = try BannerScreen(
            size: CGSize(width: 375, height: 667), language: language, textSize: textSize, reason: .unsupportedWrite,
            session: session)
        defer { screen.close() }
        let initialHeight = try await screen.settledBanner().scrollView.contentSize.height
        for button in [BannerScreen.Item.review, BannerScreen.Item.retry] {
            let frame = try await screen.expectReachable(button)
            #expect(frame.width >= 43.5 && frame.height >= 43.5, "\(button) is \(frame.size), too small to tap")
        }

        try await screen.expectReachable(BannerScreen.Item.review)
        try screen.activate(BannerScreen.Item.review)
        try await screen.wait("The failed review shows no message") { screen.contentHeight > initialHeight }
        #expect(session.reviewed == [group])
        for item in [BannerScreen.Item.review, BannerScreen.Item.retry] {
            try await screen.expectReachable(item)
        }
        try screen.activate(BannerScreen.Item.retry)
        try await screen.wait("Try Again does nothing") { session.retries == 1 }
        #expect(session.discarded == 0)
    }

    @Test("An answer for an edit that is no longer blocked shows nothing")
    func lateAnswer() async throws {
        let session = PausedSession(edit: UUID())
        session.holdsReviews = true
        let screen = try BannerScreen(
            size: CGSize(width: 390, height: 844), language: "en", textSize: .large, reason: .valueTooLarge,
            session: session)
        defer { screen.close() }
        let initialHeight = try await screen.settledBanner().scrollView.contentSize.height

        _ = try await screen.settledFrame(of: BannerScreen.Item.review)
        try screen.activate(BannerScreen.Item.review)
        try await screen.wait("Review never asked for the edit") { session.reviewed.count == 1 }
        session.blockedEditID = UUID()
        session.answerReviews()
        // Try Again's answer comes after the review's: by then the message would be there.
        try screen.activate(BannerScreen.Item.retry)
        try await screen.wait("Try Again does nothing") { session.retries == 1 }
        #expect(try await screen.settledBanner().scrollView.contentSize.height == initialHeight)
        #expect(screen.frame(of: BannerScreen.Item.review) != nil)
    }
}

/// A session with one blocked edit, or one group of blocked changes, that can't be loaded.
@MainActor
@Observable
private final class PausedSession: PausedSyncSession {
    var blockedEditID: UUID?
    var blockedGroupID: UUID?
    var holdsReviews = false
    private(set) var reviewed: [UUID] = []
    private(set) var discarded = 0
    private(set) var retries = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(edit: UUID) {
        blockedEditID = edit
    }

    init(group: UUID) {
        blockedGroupID = group
    }

    func reviewBlockedEdit(_ id: UUID) async -> BlockedEditReview? {
        reviewed.append(id)
        if holdsReviews { await withCheckedContinuation { waiting.append($0) } }
        return nil
    }

    func answerReviews() {
        for review in waiting { review.resume() }
        waiting = []
    }

    func discardBlockedEdit(_ review: BlockedEditReview) async -> Bool {
        discarded += 1
        return false
    }

    func holdAutomaticSync(reviewing id: UUID) async -> SyncHold? { nil }

    func reviewBlockedGroup(_ id: UUID) async -> BlockedGroupReview? {
        reviewed.append(id)
        return nil
    }

    func discardBlockedGroup(_ review: BlockedGroupReview) async -> Bool {
        discarded += 1
        return false
    }

    func retryPausedSync() async { retries += 1 }
}

/// A window with an empty task area and the banner below it.
@MainActor
private final class BannerScreen {
    enum Item: Int { case review, retry }
    var contentHeight: CGFloat { Self.scrollView(in: host.view)?.contentSize.height ?? 0 }

    struct Banner {
        let scrollView: UIScrollView
        /// Of what shows, in the window.
        let frame: CGRect
    }

    let window: UIWindow
    private(set) var taskAreaHeight: CGFloat = 0
    private let host: UIViewController

    init(
        size: CGSize, language: String, textSize: UIContentSizeCategory = .accessibilityExtraExtraExtraLarge,
        reason: EncryptedSessionStatus.Pause, session: PausedSession
    ) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = textSize
        let area = TaskArea()
        let host = UIHostingController(
            rootView: Color.clear
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    area.height = $0
                }
                .encryptedSyncPausedBanner(.transferPaused(reason), session: session)
                .environment(\.locale, Locale(identifier: language))
                .environment(\.layoutDirection, language == "ar" ? .rightToLeft : .leftToRight)
                .buttonStyle(BannerButtonStyle())
                .environment(\.scenePhase, .active))
        // The simulator's own status bar and home indicator don't change the result.
        host.safeAreaRegions = []
        self.host = host
        area.changed = { [weak self] in self?.taskAreaHeight = $0 }
        window.rootViewController = host
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    // MARK: Layout

    /// The banner once three layout passes agree.
    func settledBanner() async throws -> Banner {
        var previous: [CGRect] = []
        var matching = 0
        var found: Banner?
        try await wait("The banner never settled") {
            guard let scrollView = Self.scrollView(in: host.view) else { return false }
            let frame = scrollView.convert(scrollView.bounds, to: window)
            let current = [frame, CGRect(origin: scrollView.contentOffset, size: scrollView.contentSize)]
            matching = !frame.isEmpty && current == previous ? matching + 1 : 0
            previous = current
            found = Banner(scrollView: scrollView, frame: frame)
            return matching >= 2
        }
        return try #require(found)
    }

    /// Scrolls the banner until `item` shows and returns its frame in the window. An item
    /// taller than the banner has to show its first and its last line in turn.
    @discardableResult
    func expectReachable(_ item: Item) async throws -> CGRect {
        let banner = try await settledBanner()
        let start = try await settledFrame(of: item)
        #expect(!start.isEmpty, "\(item) has no size")
        let scrollView = banner.scrollView
        let top = start.minY - banner.frame.minY + scrollView.contentOffset.y
        let last = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        // Only offsets that a person can scroll to.
        scrollView.contentOffset.y = min(max(0, top), last)
        let first = try await settledFrame(of: item)
        let visible = banner.frame.insetBy(dx: -0.5, dy: -0.5)
        #expect(
            first.minX >= visible.minX && first.maxX <= visible.maxX, "\(item) is cut off at the side: \(first)")
        #expect(first.minY >= visible.minY && first.minY < visible.maxY, "The top of \(item) never shows: \(first)")
        if first.height <= banner.frame.height {
            #expect(first.maxY <= visible.maxY, "\(item) is cut off: \(first), banner \(banner.frame)")
            return first
        }
        scrollView.contentOffset.y = min(max(0, top + first.height - scrollView.bounds.height), last)
        let end = try await settledFrame(of: item)
        #expect(end.maxY <= visible.maxY && end.maxY > visible.minY, "The end of \(item) never shows: \(end)")
        return end
    }

    func settledFrame(of item: Item) async throws -> CGRect {
        _ = try await settledBanner()
        try await wait(
            "Expected a button for \(item)"
        ) { frame(of: item) != nil }
        return try #require(frame(of: item))
    }

    private static func scrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView { return scrollView }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }

    // MARK: Buttons

    func frame(of item: Item) -> CGRect? {
        button(item).map { $0.convert($0.bounds, to: window) }
    }

    func activate(_ item: Item) throws {
        let button = try #require(button(item))
        button.trigger()
    }

    private func button(_ item: Item) -> BannerButtonMarker? {
        func markers(in view: UIView) -> [BannerButtonMarker] {
            if let marker = view as? BannerButtonMarker { return [marker] }
            return view.subviews.flatMap { markers(in: $0) }
        }
        let buttons = markers(in: host.view)
        guard buttons.count == 2 else { return nil }
        return buttons.sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }[
            item.rawValue]
    }

    // MARK: Waiting

    func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        throw NotReady(problem: problem)
    }

    private struct NotReady: Error, CustomStringConvertible {
        let problem: Comment
        var description: String { problem.rawValue }
    }

    /// The task area's height, from the view's geometry to the screen.
    private final class TaskArea {
        var changed: ((CGFloat) -> Void)?
        var height: CGFloat = 0 {
            didSet { changed?(height) }
        }
    }
}

@MainActor
private final class BannerButtonMarker: UIView {
    var trigger: () -> Void = {}
}

private struct BannerButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.automatic)
            .background(Marker(configuration: configuration).allowsHitTesting(false))
    }

    private struct Marker: UIViewRepresentable {
        let configuration: PrimitiveButtonStyleConfiguration

        func makeUIView(context: Context) -> BannerButtonMarker { BannerButtonMarker() }

        func updateUIView(_ uiView: BannerButtonMarker, context: Context) {
            uiView.trigger = { configuration.trigger() }
        }
    }
}
#endif
