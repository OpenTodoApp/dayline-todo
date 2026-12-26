import OpenTodoCredentials
import OpenTodoModel

/// ``IntegrationPrivacy`` for a ``RouteOwner`` (issue #81): what App Intents, Spotlight and
/// shortcuts may show or change for the data an intent target holds.
///
/// An account's data follows the policy for that account. The demo and the fixtures hold
/// invented sample data that never was encrypted and is never synced: they are shown and
/// changed as in 1.0, whatever the policy says about the signed-in account.
extension IntegrationPrivacy {
    public func disclosure(for owner: RouteOwner) -> Disclosure {
        switch owner {
        case let .account(id): disclosure(for: id.rawValue)
        case .demo, .fixtures: .full
        }
    }

    public func allowsWrites(for owner: RouteOwner) -> Bool {
        switch owner {
        case let .account(id): allowsWrites(for: id.rawValue)
        case .demo, .fixtures: true
        }
    }

    /// Whether `owner`'s account was only reported as encrypted (``Encryption/reported``). It takes
    /// writes, but none that would have to show or say which of its tasks is meant.
    public func isReported(_ owner: RouteOwner) -> Bool {
        guard encryption == .reported, case let .account(id) = owner else { return false }
        return covers(id.rawValue)
    }

    /// Lists of tasks or projects (entity pickers, Spotlight): only with full disclosure.
    public func showsLists(for owner: RouteOwner) -> Bool { disclosure(for: owner) == .full }

    /// A task's title or a project's name in a spoken or shown reply: only with full
    /// disclosure.
    public func showsTitles(for owner: RouteOwner) -> Bool { disclosure(for: owner) == .full }
}
