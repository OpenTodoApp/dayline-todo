import OpenTodoFeatures
import SwiftUI

/// Runs a full sync and waits for it: pull to refresh on iPhone, View › Refresh (⌘R) on
/// the Mac. Set at the app root while there is something to sync (a live account is
/// open); `nil` on fixture data and while signed out.
///
/// A value that names the app's sync triggers rather than a closure, so SwiftUI can compare
/// it and the lists and the menu that read it are not invalidated with every update of the
/// app's root (a closure in an `@Entry` can't be compared; ``PassRequestsOn``).
struct SyncRefreshAction: Equatable, Sendable {
    /// The app's sync triggers, which live as long as the app; the account behind them
    /// changes. `nil` only for ``fixture``.
    private let sync: SyncScheduler?

    init(sync: SyncScheduler) {
        self.sync = sync
    }

    static func == (lhs: SyncRefreshAction, rhs: SyncRefreshAction) -> Bool {
        lhs.sync === rhs.sync
    }

    @MainActor
    func callAsFunction() async {
        #if DEBUG
        if sync == nil, let duration = Self.fixtureDuration {
            try? await Task.sleep(for: duration)
            return
        }
        #endif
        await sync?.refresh()
    }

    #if DEBUG
    /// Pull to refresh on fixture data, which has nothing to sync: it only takes the seconds
    /// of the launch argument `--fixture-refresh-seconds=<n>`, so a UI test can look at a list
    /// while it refreshes (issue #132). `nil` without the argument.
    static let fixture: SyncRefreshAction? = fixtureDuration == nil ? nil : SyncRefreshAction(sync: nil)

    private static let fixtureDuration: Duration? = {
        let name = "--fixture-refresh-seconds="
        let argument = ProcessInfo.processInfo.arguments.first { $0.hasPrefix(name) }
        return argument.flatMap { Int($0.dropFirst(name.count)) }.map { .seconds($0) }
    }()

    private init(sync: SyncScheduler?) {
        self.sync = sync
    }
    #endif
}

extension EnvironmentValues {
    /// The app's refresh, if there is something to sync (``SyncRefreshAction``).
    @Entry var syncRefresh: SyncRefreshAction? = nil
}

extension View {
    /// Pull to refresh with the app's ``SyncRefreshAction``; nothing without one. The
    /// list keeps its rows while the sync runs and shows what it brought when the
    /// repository reports it; if it fails, the status banner says so with the last sync.
    func syncRefreshable() -> some View {
        modifier(SyncRefreshable())
    }
}

/// Implements `View.syncRefreshable()`.
private struct SyncRefreshable: ViewModifier {
    @Environment(\.syncRefresh) private var refresh

    @ViewBuilder
    func body(content: Content) -> some View {
        if let refresh {
            content.refreshable { await refresh() }
        } else {
            content
        }
    }
}

#if os(macOS)
/// View › Refresh (⌘R): a full sync of the live account (docs/help/mac-commands.md).
/// Disabled on fixture data and while signed out.
struct MacRefreshCommand: Commands {
    let refresh: SyncRefreshAction?

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button {
                guard let refresh else { return }
                Task { await refresh() }
            } label: {
                Text("Refresh", tableName: "Sync")
            }
            .keyboardShortcut("r")
            .disabled(refresh == nil)
        }
    }
}
#endif
