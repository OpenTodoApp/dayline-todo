import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The signed-in servers in Settings › Account & Server on iPhone and iPad, and "Add Server…".
/// With several servers each has a row that opens its ``ServerDetails``. The Mac shows both
/// side by side (`MacAccountSettings`).
struct ServerSettings: View {
    let context: SettingsContext

    @Environment(\.serverAccounts) private var accounts
    @State private var addsServer = false

    var body: some View {
        if let accounts, let session = accounts.session, session.account != nil {
            Section {
                if session.enrolledAccounts.count > 1 {
                    ForEach(session.enrolledAccounts) { server in
                        NavigationLink {
                            Form {
                                ServerDetails(server: server, context: context)
                            }
                            .navigationTitle(Text(verbatim: ServerFavorites.shared.displayName(for: server)))
                            #if os(iOS)
                            .navigationBarTitleDisplayMode(.inline)
                            #endif
                            .accessibilityIdentifier("settings-server")
                        } label: {
                            ServerRow(server: server)
                        }
                        .accessibilityIdentifier("settings-server-\(server.id.rawValue)")
                    }
                }
                if session.canAddServer || addsServer {
                    Button {
                        addsServer = true
                    } label: {
                        Label {
                            ServerText.addServer
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .accessibilityIdentifier("settings-add-server")
                    .addServerSheet(isPresented: $addsServer)
                }
            } header: {
                Text("Servers", tableName: "Servers")
            } footer: {
                ServerText.scope
            }
            .disabled(session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn)
        }
    }
}

/// A server's name and state in a list of servers.
struct ServerRow: View {
    let server: StoredAccount

    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        let status = ServerStatus.of(server, in: accounts)
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: ServerFavorites.shared.displayName(for: server))
                HStack(spacing: 4) {
                    if let symbol = status.symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(status.style)
                            .accessibilityHidden(true)
                    }
                    status.text
                }
                .font(.caption)
                .foregroundStyle(.secondaryText)
            }
        } icon: {
            Image(systemName: "server.rack")
                .foregroundStyle(.accentText)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One signed-in server in Settings: its name on this device, how the app reaches it, who is
/// signed in and how that stands, and what can be done with it. What only the server itself
/// can say, such as the last sync, is there only while it is open.
struct ServerDetails: View {
    let server: StoredAccount
    let context: SettingsContext

    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation

    var body: some View {
        if let session = accounts?.session {
            // As it is now: the row that led here can be older.
            let server = session.enrolledAccounts.first { $0.id == server.id } ?? server
            let isOpen = session.account?.id == server.id
            let status = ServerStatus.of(server, in: accounts)
            Section {
                if session.enrolledAccounts.count > 1 { ServerNameField(server: server).id(server.id) }
                ServerConnectionRows(account: server.account)
                if let name = server.account.accountName {
                    LabeledContent {
                        HStack(spacing: 8) {
                            // Only the open server's picture is here.
                            if isOpen { OwnAvatar(name: name, diameter: 24, maximumDiameter: 40) }
                            Text(verbatim: name)
                        }
                    } label: {
                        Text("Signed in as", tableName: "Settings")
                    }
                }
                LabeledContent {
                    HStack(spacing: 4) {
                        if let symbol = status.symbol {
                            Image(systemName: symbol).accessibilityHidden(true)
                        }
                        status.needsSignIn ? AccountStatusText.text(server.status) : status.text
                    }
                    .foregroundStyle(status.style)
                } label: {
                    Text("Status", tableName: "Settings")
                }
                .accessibilityIdentifier("settings-server-status")
                if isOpen {
                    LabeledContent {
                        SettingsLastSynced(date: context.status.status?.lastSyncedAt)
                    } label: {
                        Text("Last synced", tableName: "Settings")
                    }
                }
            }
            if status.needsSignIn || !isOpen {
                Section {
                    if status.needsSignIn {
                        Button {
                            signIn(to: server)
                        } label: {
                            ServerText.signInAgain
                        }
                        .accessibilityIdentifier("settings-server-sign-in")
                    } else {
                        Button {
                            if let accounts { navigation?.switchServer(to: server.id, accounts: accounts) }
                        } label: {
                            Text("Open This Server", tableName: "Servers")
                        }
                        .accessibilityIdentifier("settings-server-open")
                    }
                } footer: {
                    if !isOpen { ServerText.scope }
                }
                .disabled(session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn)
            }
            if isOpen {
                SignOutSection(context: context)
            } else {
                Section {
                    SignOutButton {}
                        .disabled(true)
                } footer: {
                    Text(
                        "To sign out of this server, open it first. Dayline then checks for changes that haven’t been sent.",
                        tableName: "Servers")
                }
            }
        }
    }

    /// Opens the server first when another one is open. The sign-in shows over a main window.
    private func signIn(to server: StoredAccount) {
        if let onSignIn = context.onSignIn {
            onSignIn(server.id)
        } else if let accounts {
            navigation?.switchServer(to: server.id, accounts: accounts)
        }
    }
}

/// The server's name on this device. An empty field brings back the name the account has.
private struct ServerNameField: View {
    let server: StoredAccount

    @Environment(\.serverAccounts) private var accounts
    @State private var name: String
    @FocusState private var isFocused: Bool

    init(server: StoredAccount) {
        self.server = server
        _name = State(initialValue: ServerFavorites.shared.localName(for: server) ?? "")
    }

    var body: some View {
        LabeledContent {
            TextField(text: $name, prompt: Text(verbatim: standardName)) { ServerText.nameOnThisDevice }
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onSubmit(save)
                .accessibilityIdentifier("settings-server-name")
        } label: {
            ServerText.nameOnThisDevice
        }
        .onChange(of: isFocused) { _, isFocused in
            if !isFocused { save() }
        }
        .onDisappear(perform: save)
        // Renamed somewhere else, such as in the sidebar's header.
        .onChange(of: ServerFavorites.shared.localName(for: server)) { _, stored in
            if !isFocused { name = stored ?? "" }
        }
    }

    private var standardName: String {
        server.account.accountName ?? server.account.server.displayName
    }

    private func save() {
        // The field also goes when its server signs out, and a server that is gone keeps no name.
        guard accounts?.session?.enrolledAccounts.contains(where: { $0.id == server.id }) == true else { return }
        let favorites = ServerFavorites.shared
        guard name.trimmingCharacters(in: .whitespacesAndNewlines) != favorites.localName(for: server) ?? "" else {
            return
        }
        favorites.rename(server, to: name)
    }
}

/// The address of a server, how the app reaches it and its version.
struct ServerConnectionRows: View {
    let account: SignedInAccount

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing) {
                Text(verbatim: account.server.displayName)
                if account.server.usesHTTP {
                    Text("Unencrypted connection", tableName: "Settings")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        } label: {
            Text("Server", tableName: "Settings")
        }
        LabeledContent {
            account.connectionMode.text
        } label: {
            Text("Connection", tableName: "Settings")
        }
        LabeledContent {
            if let version = account.serverVersion {
                Text(verbatim: version)
            } else {
                Text("Unknown", tableName: "Settings")
            }
        } label: {
            Text("Server version", tableName: "Settings")
        }
    }
}

enum AccountStatusText {
    /// Which credential needs a new sign-in, if any.
    static func text(_ status: AccountStatus) -> Text {
        switch status {
        case .active: Text("Signed in", tableName: "Settings")
        case .accessExpired: Text("Cloudflare sign-in needed", tableName: "Settings")
        case .tokenRejected: Text("New API token needed", tableName: "Settings")
        }
    }
}

/// Sign Out of the open server, at the bottom of its page (design review S-2). Its question
/// names the changes that would be lost, which only an open account can count.
struct SignOutSection: View {
    let context: SettingsContext

    var body: some View {
        if let onSignOut = context.onSignOut {
            Section {
                SignOutButton(action: onSignOut)
            } footer: {
                // Whole words: German "Aufgaben" moves to the next line instead of
                // breaking at the largest text size (issue #268). Verbatim, as a
                // localized Text may carry its own language over the unhyphenated
                // typesetting language.
                let footer =
                    context.model.platform == .iPhone
                    ? String(
                        localized:
                            "Your tasks stay on your server. This iPhone forgets your sign-in and its copy; if changes haven't been sent yet, you're asked first.",
                        table: "Settings")
                    : String(
                        localized:
                            "Your tasks stay on your server. This device forgets your sign-in and its copy; if changes haven't been sent yet, you're asked first.",
                        table: "Settings")
                Text(verbatim: footer)
                    .keepsWordsWhole(footer)
            }
        }
    }
}

private struct SignOutButton: View {
    let action: @MainActor () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            Text("Sign Out…", tableName: "Settings")
        }
        .accessibilityIdentifier("settings-sign-out")
    }
}
