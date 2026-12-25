import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Default for New Tasks (issue #60): the Inbox that Combined Lists, Siri, Shortcuts and the
/// share sheet add to. Always here with several servers. With one, only while there is a default
/// that may be another of its workspaces, or that was lost with the account that signed out, so
/// nothing changes for anybody who never set one.
///
/// A default that can't be used now shows as unavailable. No other Inbox ever takes its place
/// unless the user chooses it here.
struct CaptureDefaultSection: View {
    @Environment(\.serverAccounts) private var accounts
    /// The Inboxes to choose from; `nil` until they were read, and while they can't be.
    @State private var inboxes: [IntentInbox]?
    /// Keeps the section on screen after Ask Every Time was chosen in it.
    @State private var wasNeeded = false

    /// Whether the section has anything to show, for a place that draws a frame around it.
    @MainActor
    static func isNeeded(_ accounts: AppAccounts?) -> Bool {
        guard let accounts, let session = accounts.session, session.account != nil else { return false }
        return session.enrolledAccounts.count > 1 || accounts.serverViews.lostCaptureDefault
            || accounts.serverViews.views.captureDefault != nil
    }

    /// What the Inboxes on offer depend on.
    private struct Source: Hashable {
        let repository: ObjectIdentifier?
        let servers: [StoredAccount.ID]
        let needingSignIn: [StoredAccount.ID]

        @MainActor
        init(_ session: AccountSession) {
            repository = session.repository.map { ObjectIdentifier($0 as AnyObject) }
            servers = session.enrolledAccounts.map(\.id)
            needingSignIn = session.enrolledAccounts.filter { $0.status != .active }.map(\.id)
        }
    }

    var body: some View {
        if let accounts, let session = accounts.session, let account = session.account,
            Self.isNeeded(accounts) || wasNeeded
        {
            let servers = session.enrolledAccounts
            Section {
                picker(of: accounts.serverViews, servers: servers)
                    .task(id: Source(session)) {
                        wasNeeded = true
                        inboxes = nil
                        guard let workspaces = session.repository?.workspaces() else { return }
                        for await _ in workspaces {
                            inboxes = await Self.offered(by: account.id, in: session)
                        }
                    }
            } footer: {
                if servers.count > 1 {
                    Text("Applies to Combined Lists, Siri, Shortcuts and the share sheet.", tableName: "Servers")
                }
            }
        }
    }

    private func picker(of store: ServerViewStore, servers: [StoredAccount]) -> some View {
        let chosen = choice(in: store)
        return Picker(selection: Binding(get: { choice(in: store) }, set: { choose($0, in: store) })) {
            Text("Ask Every Time", tableName: "Servers").tag(IntentCaptureDefault.ask)
            ForEach(inboxes ?? [], id: \.id) { inbox in
                title(of: inbox, servers: servers).tag(IntentCaptureDefault.inbox(inbox.id))
            }
            if chosen == .lost {
                Text("Unavailable", tableName: "Servers").tag(IntentCaptureDefault.lost)
            } else if inboxes == nil, chosen != .ask {
                Text(verbatim: "…").tag(chosen)
            }
        } label: {
            Text("Default for New Tasks", tableName: "Servers")
        }
        .accessibilityIdentifier("settings-capture-default")
    }

    /// The workspace, with several servers after its server.
    private func title(of inbox: IntentInbox, servers: [StoredAccount]) -> Text {
        let server = servers.count > 1 ? servers.first { inbox.id.owner == .account($0.id) } : nil
        let name = server.map { ServerFavorites.shared.displayName(for: $0) }
        guard let workspace = inbox.workspace else {
            return name.map { Text(verbatim: $0) } ?? Text("Inbox", tableName: "Servers")
        }
        return name.map { Text(verbatim: WorkspaceText.title(of: workspace, on: $0)) }
            ?? WorkspaceText.name(of: workspace)
    }

    /// A default that is not among the Inboxes shows as unavailable, never as Ask Every Time.
    private func choice(in store: ServerViewStore) -> IntentCaptureDefault {
        Self.choice(in: store, among: inboxes?.map(\.id))
    }

    /// - Parameter inboxes: `nil` while they are not known: the stored default stands then.
    static func choice(in store: ServerViewStore, among inboxes: [WorkspaceRef]?) -> IntentCaptureDefault {
        if store.lostCaptureDefault { return .lost }
        guard let source = store.views.captureDefault else { return .ask }
        return inboxes?.contains(source) ?? true ? .inbox(source) : .lost
    }

    private func choose(_ choice: IntentCaptureDefault, in store: ServerViewStore) {
        switch choice {
        case .ask: store.setCaptureDefault(nil)
        case let .inbox(source): store.setCaptureDefault(source)
        case .lost, .unreadable: break
        }
    }

    /// The same Inboxes Add Task offers, `nil` when they can't be read now. An encrypted account
    /// has none to choose.
    private static func offered(by account: AccountID, in session: AccountSession) async -> [IntentInbox]? {
        guard let repository = session.repository else { return nil }
        let target = IntentTarget(repository: repository, owner: .account(account))
        let options = try? await session.intentDestinations(for: target, preference: .lost)
        return options?.destinations.compactMap { destination in
            if case let .inbox(inbox) = destination { inbox } else { nil }
        }
    }
}
