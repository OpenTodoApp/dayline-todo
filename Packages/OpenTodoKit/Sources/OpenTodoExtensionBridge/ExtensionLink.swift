import Foundation
import OpenTodoModel

/// Where tapping a widget takes the user, as the URL the widget hands to the app
/// (`widgetURL`, `Link`). WidgetKit opens the containing app with it, whatever its scheme,
/// so the scheme is not registered with the system: no other app or web page can open
/// these URLs. The app maps them to its own open requests. The Watch complication uses
/// ``quickAdd`` the same way: the Watch app opens its dictation screen.
public enum ExtensionLink: Hashable, Sendable {
    /// Today, at the top.
    case today
    /// One task's detail, in the account whose Today list the widget showed
    /// (``SharedAccount/id``). A task ID is only unique within its account (issue #54), so
    /// the app opens it only in a window of that account.
    case task(TaskID, account: String)
    /// A task link without an account, written by a widget of a build before issue #60.
    /// Nothing says whose task it is, so the link carries no ID and the app never looks one
    /// up: it opens Today instead.
    case unownedTask
    /// The Inbox or a project a widget is set to (issue #128), in its account. Like a task, the app
    /// opens it only in a window of that account.
    case list(WidgetListID)
    /// Quick Add, ready to type.
    case quickAdd

    public static let scheme = "opentodo-extension"

    /// The query item that names a task's account.
    private static let accountItem = "account"

    /// `opentodo-extension://today`, `…://task/<id>?account=<account id>`, `…://list/<list>`
    /// (``WidgetListID/rawValue``), `…://quick-add`.
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .today:
            components.host = "today"
        case let .task(id, account):
            components.host = "task"
            components.path = "/" + id.rawValue
            components.queryItems = [URLQueryItem(name: Self.accountItem, value: account)]
        case .unownedTask:
            components.host = "task"
        case let .list(id):
            components.host = "list"
            components.path = "/" + id.rawValue
        case .quickAdd:
            components.host = "quick-add"
        }
        // The components are plain ASCII (task IDs are well formed, a list's are encoded), so this never fails.
        return components.url ?? URL(fileURLWithPath: "/")
    }

    /// The link a URL stands for; `nil` for any other URL, and for a task ID that is not
    /// well formed. A task without exactly one non-empty account is ``unownedTask``.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch host {
        case "today" where parts.isEmpty:
            self = .today
        case "quick-add" where parts.isEmpty:
            self = .quickAdd
        case "task" where parts.count == 1:
            let id = TaskID(parts[0])
            guard id.isWellFormed else { return nil }
            let accounts = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .filter { $0.name == Self.accountItem }
            guard accounts.count == 1, let account = accounts[0].value, SharedAccount.isUsableID(account) else {
                self = .unownedTask
                return
            }
            self = .task(id, account: account)
        case "task" where parts.isEmpty:
            self = .unownedTask
        case "list" where parts.count == 1:
            guard let id = WidgetListID(rawValue: parts[0]) else { return nil }
            self = .list(id)
        default:
            return nil
        }
    }
}
