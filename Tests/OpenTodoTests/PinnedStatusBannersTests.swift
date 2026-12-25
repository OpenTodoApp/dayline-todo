#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// The longest status banner, about shared projects after a server restore (issue #81), above
/// content it can't scroll with, in real windows the size of compact iPhones.
@Suite("Pinned status banners", .serialized)
@MainActor
struct PinnedStatusBannersTests {
    /// iPhone SE with display zoom, iPhone SE, the narrowest current iPhone, and that one on its
    /// side.
    private nonisolated static let screens = [
        CGSize(width: 320, height: 568), CGSize(width: 375, height: 667), CGSize(width: 390, height: 844),
        CGSize(width: 844, height: 390),
    ]
    private nonisolated static let languages = ["en", "de", "ru"]

    @Test(
        "At the largest text size Dismiss scrolls into view and the content keeps half", arguments: screens, languages)
    func largestText(size: CGSize, language: String) async throws {
        let screen = try Screen(size: size, textSize: .accessibilityExtraExtraExtraLarge) { screen in
            VStack(spacing: 0) {
                PinnedStatusBanners { Notice(.both, language, dismiss: screen.dismiss).padding() }
                Color.clear.background(Marker(place: screen.content))
            }
        }
        defer { screen.close() }

        let banners = try await screen.settledScrollView(around: screen.dismiss)
        #expect(banners.contentSize.height > banners.bounds.height, "The banner doesn't scroll")
        #expect(screen.frame(of: banners).height <= size.height / 2 + 0.5)
        #expect(screen.frame(of: screen.content).height >= size.height / 2 - 0.5)
        try await screen.expectReachable(screen.dismiss, in: banners)
    }

    @Test("At the standard text size the warning about removed projects shows whole", arguments: languages)
    func standardText(language: String) async throws {
        // What an iPhone SE leaves between its bars.
        let screen = try Screen(size: CGSize(width: 375, height: 500), textSize: .large) { screen in
            VStack(spacing: 0) {
                PinnedStatusBanners { Notice(.removed, language, dismiss: screen.dismiss).padding() }
                Color.clear
            }
        }
        defer { screen.close() }

        let banners = try await screen.settledScrollView(around: screen.dismiss)
        #expect(banners.contentSize.height <= banners.bounds.height + 0.5)
        #expect(screen.frame(of: banners).contains(screen.frame(of: screen.dismiss)))
    }

    @Test("An empty state too tall for the rest scrolls and leaves the banner its height", arguments: languages)
    func emptyState(language: String) async throws {
        let size = CGSize(width: 375, height: 667)
        let screen = try Screen(size: size, textSize: .accessibilityExtraExtraExtraLarge) { screen in
            VStack(spacing: 0) {
                PinnedStatusBanners { Notice(.both, language, dismiss: screen.dismiss).padding() }
                ContentUnavailableView {
                    Label("Nothing planned for the next days", systemImage: "calendar")
                } description: {
                    Text(verbatim: "Tasks with a date after today, or planned for a week, show up here.")
                } actions: {
                    Button("Add Task") {}.background(Marker(place: screen.content))
                }
                .scrollsWhenTooTall()
            }
        }
        defer { screen.close() }

        let banners = try await screen.settledScrollView(around: screen.dismiss)
        #expect(abs(screen.frame(of: banners).height - size.height / 2) <= 1)
        try await screen.expectReachable(screen.dismiss, in: banners)
        let empty = try await screen.settledScrollView(around: screen.content)
        #expect(empty !== banners)
        try await screen.expectReachable(screen.content, in: empty)
    }

    @Test(
        "In the timeline's bar the banner takes its share of the page, and no less",
        arguments: [CGSize(width: 375, height: 667), CGSize(width: 546, height: 1040)], languages)
    func timelineBar(size: CGSize, language: String) async throws {
        // The largest size at which the timeline pins its header.
        let screen = try Screen(size: size, textSize: .extraExtraExtraLarge) { screen in
            ScrollView { Color.clear.frame(height: 2000) }
                .pinnedHeader {
                    VStack(alignment: .leading, spacing: 8) {
                        PinnedStatusBanners { Notice(.both, language, dismiss: screen.dismiss).padding() }
                        Color.clear.frame(height: 130)
                    }
                }
        }
        defer { screen.close() }

        let banners = try await screen.settledScrollView(around: screen.dismiss)
        let share = (size.height - 130 - 8) * 0.75
        #expect(abs(screen.frame(of: banners).height - min(banners.contentSize.height, share)) <= 1)
        try await screen.expectReachable(screen.dismiss, in: banners)
    }

    /// Sign in again is the only way to open that database, and Retry can't help.
    @Test(
        "Above a database that can't be opened, Sign in again and Retry each scroll in their half",
        arguments: [CGSize(width: 320, height: 568), CGSize(width: 390, height: 844)], languages)
    func databaseUnavailable(size: CGSize, language: String) async throws {
        let gate = SignInGateModel.fake(scenario: .accessLogin, account: .placeholder)
        gate.databaseUnavailable = DatabaseUnavailable(.openFailed)
        gate.markEncryptionUnconfirmed()
        let onboarding = OnboardingModel(storage: InMemoryOnboardingStorage(hasCompleted: true), hasStoredAccount: true)
        let screen = try Screen(size: size, textSize: .accessibilityExtraExtraExtraLarge) { _ in
            Color.clear
                .modifier(SignInGate(model: gate, accessLogin: nil, browserLogin: nil, onboarding: onboarding))
                .environment(\.locale, Locale(identifier: language))
        }
        defer { screen.close() }

        for half in try await screen.settledScrollViews(2) {
            #expect(half.contentSize.height > half.bounds.height, "The text isn't at its largest size")
            #expect(abs(screen.frame(of: half).height - size.height / 2) <= 1)
            #expect(CGRect(origin: .zero, size: size).insetBy(dx: -0.5, dy: -0.5).contains(screen.frame(of: half)))
        }
    }
}

/// The app's banner, with a marker over its end, where Dismiss is.
private struct Notice: View {
    enum Case { case removed, both }

    let notice: RestoreAccessNotice
    let language: String
    let dismiss: Place

    init(_ notice: Case, _ language: String, dismiss: Place) {
        self.notice = RestoreAccessNotice(
            id: UUID(), hasUnconfirmedOwnership: notice == .both, hasRemovedProjects: true)
        self.language = language
        self.dismiss = dismiss
    }

    var body: some View {
        RestoreAccessNoticeBanner(notice: notice) {}
            // The banner's padding and the height of a button.
            .overlay(alignment: .bottom) { Marker(place: dismiss).frame(height: 16 + 44) }
            .environment(\.locale, Locale(identifier: language))
    }
}

/// Where a SwiftUI view is on the screen: the view behind it that is in a window.
@MainActor
private final class Place {
    fileprivate(set) weak var view: UIView?
}

private struct Marker: UIViewRepresentable {
    let place: Place

    func makeUIView(context: Context) -> MarkerView { MarkerView() }
    func updateUIView(_ uiView: MarkerView, context: Context) { uiView.place = place }
}

private final class MarkerView: UIView {
    var place: Place? { didSet { register() } }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        register()
    }

    private func register() {
        if window != nil { place?.view = self }
    }
}

@MainActor
private final class Screen {
    /// Behind the Dismiss button, and behind the content or its button.
    let dismiss = Place()
    let content = Place()
    private let window: UIWindow

    init<Root: View>(
        size: CGSize, textSize: UIContentSizeCategory, @ViewBuilder root: (Screen) -> Root
    ) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = textSize
        let host = UIHostingController(rootView: AnyView(root(self)))
        // The simulator's own status bar and home indicator don't change the result.
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    func frame(of view: UIView) -> CGRect { view.convert(view.bounds, to: window) }
    func frame(of place: Place) -> CGRect { place.view.map { frame(of: $0) } ?? .null }

    /// The scroll view `place` is in, once three layout passes agree.
    func settledScrollView(around place: Place) async throws -> UIScrollView {
        var previous: [CGRect] = []
        var matching = 0
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            window.layoutIfNeeded()
            if let scrollView = Self.scrollView(around: place.view) {
                let current = [
                    frame(of: scrollView), frame(of: place), CGRect(origin: .zero, size: scrollView.contentSize),
                ]
                matching = !frame(of: place).isEmpty && current == previous ? matching + 1 : 0
                if matching >= 2 { return scrollView }
                previous = current
            }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        throw NotSettled()
    }

    /// The scroll views that are in no other one, from top to bottom, once three layout passes agree.
    func settledScrollViews(_ count: Int) async throws -> [UIScrollView] {
        var previous: [CGRect] = []
        var matching = 0
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            window.layoutIfNeeded()
            let found = Self.scrollViews(in: window).sorted { frame(of: $0).minY < frame(of: $1).minY }
            let current = found.flatMap { [frame(of: $0), CGRect(origin: .zero, size: $0.contentSize)] }
            matching = found.count == count && current == previous ? matching + 1 : 0
            if matching >= 2 { return found }
            previous = current
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        throw NotSettled()
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        if let scrollView = view as? UIScrollView { return [scrollView] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }

    private static func scrollView(around view: UIView?) -> UIScrollView? {
        var next = view?.superview
        while let view = next {
            if let scrollView = view as? UIScrollView { return scrollView }
            next = view.superview
        }
        return nil
    }

    /// Scrolls to the end, where the button is: it has to show whole, inside the window.
    func expectReachable(_ button: Place, in scrollView: UIScrollView) async throws {
        scrollView.contentOffset.y = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        _ = try await settledScrollView(around: button)
        let visible = frame(of: scrollView).intersection(window.bounds).insetBy(dx: -0.5, dy: -0.5)
        #expect(visible.contains(frame(of: button)), "The button is at \(frame(of: button)), visible is \(visible)")
    }

    private struct NotSettled: Error {}
}
#endif
