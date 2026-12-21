import OpenTodoModel
import OpenTodoWatchBridge

/// Whose lists a screen shows: the same project ID can exist in another account.
struct WatchListScope: Hashable {
    let account: WatchPhoneAccount
    let workspace: WorkspaceID?

    init(account: WatchPhoneAccount, lists: WatchListsContent) {
        self.account = account
        workspace = lists.workspace?.id
    }
}

/// What the Watch app opens over Today (docs/watch-lists.md): a task, or the lists, then one of
/// them, then a task of it.
enum WatchRoute: Hashable {
    /// The choice of lists.
    case lists(WatchListScope)
    case list(WatchListID, WatchListScope)
    case task(WatchTaskRoute)

    /// `path` up to the first screen whose account, workspace or list is gone. A task that is
    /// gone stays: its screen says so.
    static func valid(
        _ path: [WatchRoute], account: WatchPhoneAccount, lists: WatchListsContent?
    ) -> [WatchRoute] {
        let scope = lists.map { WatchListScope(account: account, lists: $0) }
        return Array(
            path.prefix { route in
                switch route {
                case let .lists(opened): opened == scope
                case let .list(id, opened): opened == scope && lists?.list(id) != nil
                case let .task(task): task.account == account
                }
            })
    }
}
