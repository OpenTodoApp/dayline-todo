import OpenTodoFeatures
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Quick Add's title placeholder ("New task") and the text view behind it (issue #310):
/// the placeholder is drawn by SwiftUI at ``QuickAddView/placeholderInsets`` from the top
/// of the title editor, the typed text by the platform's text view. They are on one line
/// only when the text view starts at the top of the editor's line and its first character
/// sits at those insets. On the Mac the text view was centred in the line's minimum
/// height, below the placeholder.
///
/// Quick Add is drawn in a real window (iPhone and Mac), in its popover layout, which puts
/// the title editor 20 points from the top and leading edges.
@MainActor
@Suite("Quick Add title layout", .serialized)
struct QuickAddTitleLayoutTests {
    /// The popover's padding around the title editor (``QuickAddView``'s `.popover` layout).
    private static let editorOrigin = CGPoint(x: 20, y: 20)

    @Test("The first character is drawn where the placeholder is", arguments: TextSize.allCases)
    func firstCharacterMatchesPlaceholder(_ size: TextSize) async throws {
        let start = try await firstCharacterOrigin(size: size, title: "")
        let insets = QuickAddView.placeholderInsets
        #expect(abs(start.y - (Self.editorOrigin.y + insets.top)) < 0.5, "Top of the first line: \(start.y)")
        #expect(abs(start.x - (Self.editorOrigin.x + insets.leading)) < 0.5, "Start of the first line: \(start.x)")
    }

    @Test("Typed text starts where the empty title's placeholder does", arguments: TextSize.allCases)
    func typedTextStaysOnThePlaceholderLine(_ size: TextSize) async throws {
        let empty = try await firstCharacterOrigin(size: size, title: "")
        let typed = try await firstCharacterOrigin(size: size, title: "Water the herbs")
        #expect(abs(empty.y - typed.y) < 0.5)
        #expect(abs(empty.x - typed.x) < 0.5)
    }

    // MARK: Drawing

    enum TextSize: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case standard
        /// The largest accessibility size (AX5). The Mac has no Dynamic Type; there it
        /// draws the standard size again.
        case ax5

        var testDescription: String { rawValue }

        var dynamicTypeSize: DynamicTypeSize { self == .ax5 ? .accessibility5 : .large }
    }

    /// Where the title's text view draws its first character, in the window's coordinates
    /// (points from the top leading corner): the text view's position plus its text
    /// container's inset and line fragment padding.
    private func firstCharacterOrigin(size: TextSize, title: String) async throws -> CGPoint {
        let repository = FixtureRepository()
        let lists = TaskLists(repository: repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore())
        model.present(in: .inbox)
        model.title = title
        let content = QuickAddView(model: model, style: .popover)
            .environment(\.quickAddFocusesTitle, false)
            .dynamicTypeSize(size.dynamicTypeSize)
            .frame(width: 400, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        return try await TitleWindow.firstCharacterOrigin(of: content, size: size, title: title)
    }
}

/// A window that draws Quick Add and finds the title's platform text view.
@MainActor
private enum TitleWindow {
    static let size = CGSize(width: 400, height: 700)

    /// Wait for three matching layout passes after the actual text has appeared.
    /// No expected insets enter the readiness condition, so a misplaced title fails.
    static func stableOrigin(_ read: () -> CGPoint?) async throws -> CGPoint {
        let deadline = ContinuousClock.now + .seconds(3)
        var previous: CGPoint?
        var matching = 0
        repeat {
            let current = read()
            matching = current != nil && previous == current ? matching + 1 : 0
            if let current, matching == 2 { return current }
            previous = current
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        throw LayoutError.unstableTitle
    }

    private enum LayoutError: Error { case unstableTitle }

    #if os(iOS)
    static func firstCharacterOrigin(
        of content: some View, size textSize: QuickAddTitleLayoutTests.TextSize, title: String
    ) async throws -> CGPoint {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        if textSize == .ax5 {
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        }
        let host = UIHostingController(rootView: content)
        // No status bar or home indicator space: the content starts at the window's corner.
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        return try await stableOrigin {
            window.layoutIfNeeded()
            guard let textView = descendant(of: UITextView.self, in: host.view),
                !textView.bounds.isEmpty, textView.text == title
            else { return nil }
            let frame = textView.convert(textView.bounds, to: host.view)
            // `bounds` starts at the content offset: the content's own origin is that far up.
            let top = frame.minY - textView.contentOffset.y + textView.textContainerInset.top
            let leading =
                frame.minX - textView.contentOffset.x + textView.textContainerInset.left
                + textView.textContainer.lineFragmentPadding
            return CGPoint(x: leading, y: top)
        }
    }

    private static func descendant<T: UIView>(of type: T.Type, in view: UIView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = descendant(of: type, in: subview) { return match }
        }
        return nil
    }
    #elseif os(macOS)
    static func firstCharacterOrigin(
        of content: some View, size textSize: QuickAddTitleLayoutTests.TextSize, title: String
    ) async throws -> CGPoint {
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        return try await stableOrigin {
            host.layoutSubtreeIfNeeded()
            guard let textView = descendant(of: NSTextView.self, in: host),
                !textView.bounds.isEmpty, textView.string == title
            else { return nil }
            let frame = textView.convert(textView.bounds, to: host)
            // Points from the host's top edge, whether or not it is flipped.
            let top = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
            let origin = textView.textContainerOrigin
            let padding = textView.textContainer?.lineFragmentPadding ?? 0
            return CGPoint(x: frame.minX + origin.x + padding, y: top + origin.y)
        }
    }

    private static func descendant<T: NSView>(of type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let match = descendant(of: type, in: subview) { return match }
        }
        return nil
    }
    #endif
}
