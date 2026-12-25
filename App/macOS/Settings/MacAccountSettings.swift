#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Settings › Account while a server is signed in: every server with its state on the left, the
/// selected one's ``ServerDetails`` on the right, and below them where new tasks go, which is one
/// choice for all of them.
struct MacAccountSettings: View {
    let context: SettingsContext

    @Environment(\.serverAccounts) private var accounts
    /// `nil` selects the open server, also after a switch.
    @State private var selection: StoredAccount.ID?
    @State private var addsServer = false

    var body: some View {
        if let accounts, let session = accounts.session, let current = session.account {
            let servers = session.enrolledAccounts
            let shown = servers.first { $0.id == selection } ?? current
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        list(of: servers, shown: shown)
                        Divider()
                        buttons(session: session, shown: shown, isOpen: shown.id == current.id)
                    }
                    .frame(width: 240)
                    Divider()
                    Form {
                        // What the user typed belongs to the server it was typed for.
                        ServerDetails(server: shown, context: context).id(shown.id)
                        SharedDraftSection()
                    }
                    .formStyle(.grouped)
                    .accessibilityIdentifier("settings-server")
                }
                if CaptureDefaultSection.isNeeded(accounts) {
                    Divider()
                    Form { CaptureDefaultSection() }
                        .formStyle(.grouped)
                        .scrollDisabled(true)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // A group of its own, or the page's identifier would replace those of its parts.
            .accessibilityElement(children: .contain)
        }
    }

    private func list(of servers: [StoredAccount], shown: StoredAccount) -> some View {
        List(
            selection: Binding {
                shown.id
            } set: { id in
                // A click on the empty part keeps the details that are there.
                if let id { selection = id }
            }
        ) {
            ForEach(servers) { server in
                ServerRow(server: server)
                    .padding(.vertical, 2)
                    .tag(server.id)
                    .accessibilityIdentifier("settings-server-\(server.id.rawValue)")
            }
        }
        .listStyle(.inset)
        .accessibilityLabel(Text("Servers", tableName: "Servers"))
        .accessibilityIdentifier("settings-servers")
    }

    /// Plus and minus, as below the accounts of other Mac apps. Signing out is in the details too,
    /// where it says what it does and why another server has to be opened for it first.
    private func buttons(session: AccountSession, shown: StoredAccount, isOpen: Bool) -> some View {
        HStack(spacing: 0) {
            button("plus", ServerText.addServer) { addsServer = true }
                .disabled(!session.canAddServer || session.gate.isRenewingSignIn)
                .accessibilityIdentifier("settings-add-server")
            button("minus", Text("Sign Out…", tableName: "Settings")) { context.onSignOut?() }
                .disabled(!isOpen || context.onSignOut == nil || session.isChangingServer)
                .accessibilityIdentifier("settings-remove-server")
            Spacer()
        }
        .padding(4)
        .addServerSheet(isPresented: $addsServer)
    }

    private func button(_ symbol: String, _ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }
}
#endif
