#if canImport(SwiftUI)
import Foundation
import OpenTodoModel
import SwiftUI

/// What a component needs to show and open links to other apps (issue #120,
/// docs/app-links.md). The app sets it on every screen that shows a person's text; without
/// it such a link is plain text.
public struct AppLinkActions: Sendable {
    /// The account's list and this device's choices: only an allowed link looks like one.
    public let settings: AppLinkSettings
    /// Opens an allowed link. The app decides again there, and asks the person first.
    public let open: @MainActor @Sendable (AppLink) -> Void

    public init(settings: AppLinkSettings, open: @escaping @MainActor @Sendable (AppLink) -> Void) {
        self.settings = settings
        self.open = open
    }

    /// No link to another app opens.
    public static let none = AppLinkActions(settings: .none) { _ in }
}

extension EnvironmentValues {
    /// Links to other apps, for ``FormattedNotes``, ``CommentRow`` and a task's origin.
    @Entry public var appLinks: AppLinkActions = .none
}

extension AppLinkActions {
    /// Where a link in someone's text leads.
    enum Target: Equatable {
        /// A web or mail address, for the system.
        case system(URL)
        case app(AppLink)
        case nothing
    }

    /// The one place that decides what a link in displayed text may do, whichever way it was
    /// activated.
    func target(of url: URL) -> Target {
        if let link = AppLink(inAppURL: url) { return settings.allows(link) ? .app(link) : .nothing }
        return NotesMarkdown.linkURL(url.absoluteString) == nil ? .nothing : .system(url)
    }

    /// The `openURL` of a component that shows text with links.
    @MainActor
    var openURLAction: OpenURLAction {
        OpenURLAction { url in
            switch target(of: url) {
            case .system:
                return .systemAction
            case let .app(link):
                open(link)
                return .handled
            case .nothing:
                return .discarded
            }
        }
    }
}
#endif
