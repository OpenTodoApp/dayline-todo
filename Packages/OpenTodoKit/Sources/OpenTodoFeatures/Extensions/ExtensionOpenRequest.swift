import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel

extension OpenRequest {
    /// What a tapped widget asks a window to show, and for whom (issue #60); `nil` for
    /// Quick Add, which is no place in a window.
    ///
    /// A task is requested for the account the widget drew it for, so only a window of that
    /// account opens it (``PendingOpenRequests/take(for:)``): when another account is open
    /// by now, the app just comes to the front and the ID is never looked up. The same goes for the
    /// list a widget is set to (issue #128). A task link
    /// without an account (a widget entry of an earlier build) asks for Today.
    public static func widget(_ link: ExtensionLink) -> (request: OpenRequest, owner: RouteOwner?)? {
        switch link {
        case .today, .unownedTask: (.today, nil)
        case let .task(id, account): (.task(id), .account(AccountID(rawValue: account)))
        case let .list(id): (.list(id.place), .account(AccountID(rawValue: id.account)))
        case .quickAdd: nil
        }
    }
}
