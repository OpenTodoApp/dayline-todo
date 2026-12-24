#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The Mac Settings window (⌘,, WP-42; docs/ux-concept.md §5): the pages of
/// ``SettingsPage`` as toolbar tabs, each a grouped form. It shows the current account's
/// repository and is rebuilt when a sign-in or sign-out changes it.
struct MacSettingsView: View {
    let accounts: AppAccounts
    /// Opens servers from this window. It stays when the account, and with it the content, changes.
    @State private var servers = ServerNavigation()

    var body: some View {
        MacSettingsContent(repository: accounts.repository, gate: accounts.gate, onboarding: accounts.onboarding)
            .id(accounts.repositoryID)
            .environment(\.serverAccounts, accounts)
            .environment(\.repository, accounts.repository)
            .environment(\.routeOwner, RouteOwner(accounts))
            .environment(\.liveUpdates, accounts.liveUpdates)
            .environment(\.isEncryptedSession, accounts.session?.isEncryptedSession == true)
            .environment(\.serverNavigation, servers)
            .alert(servers.failureMessage, isPresented: Bindable(servers).failed) {}
            .appAccent()
    }
}

private struct MacSettingsContent: View {
    let gate: SignInGateModel
    let onboarding: OnboardingModel

    @State private var status: StatusModel
    @State private var model: SettingsModel
    /// The account's team, for its own profile picture on the Account page (issue #397).
    @State private var team: TeamModel
    @Environment(\.serverAccounts) private var serverAccounts
    @Environment(\.serverNavigation) private var serverNavigation
    @State private var signOutOwner: RouteOwner?
    @State private var signOutRequest: SignInGateModel.SignOutRequest?
    @AppStorage(SettingsLaunchOptions.macTabKey) private var selection: SettingsPage = .account
    @Environment(\.openWindow) private var openWindow

    init(repository: any Repository, gate: SignInGateModel, onboarding: OnboardingModel) {
        self.gate = gate
        self.onboarding = onboarding
        _status = State(initialValue: StatusModel(repository: repository))
        _model = State(initialValue: SettingsModel(repository: repository, platform: .mac))
        _team = State(initialValue: TeamModel(repository: repository))
    }

    private var context: SettingsContext {
        // Built in steps: the one-expression form (`cond ? nil : { … }`) crashed the
        // Xcode 27 type checker ("failed to produce diagnostic for expression").
        var onSignOut: (@MainActor () -> Void)?
        if gate.account != nil {
            onSignOut = { requestSignOut() }
        }
        return SettingsContext(
            account: gate.account, accountStatus: gate.signInAgainReason, status: status, model: model,
            signInDiagnostics: gate.signInDiagnostics, onSignOut: onSignOut, onSignIn: signIn(to:),
            onboarding: onboardingActions)
    }

    /// The sign-in shows over the main windows, which can all be closed or behind this one.
    private func signIn(to server: StoredAccount.ID) {
        guard let serverAccounts else { return }
        showMainWindow()
        serverNavigation?.switchServer(to: server, accounts: serverAccounts)
    }

    /// Show Welcome, and Connect a Server on the demo data (issue #193): both show in the
    /// main window, which comes to the front.
    private var onboardingActions: SettingsOnboardingActions {
        let (onboarding, gate) = (onboarding, gate)
        return SettingsOnboardingActions(
            isDemo: onboarding.usesDemoData && gate.account == nil,
            showWelcome: {
                onboarding.showAgain(isSignedIn: gate.account != nil)
                showMainWindow()
            },
            connectServer: {
                onboarding.connectServer()
                showMainWindow()
            })
    }

    /// Brings a main window to the front, or opens one when none is open.
    private func showMainWindow() {
        NSApplication.shared.activate()
        if !MacMainWindows.shared.bringFront(of: NSApplication.shared.orderedWindows) {
            openWindow(id: MacWindow.id)
        }
    }

    var body: some View {
        TabView(selection: $selection) {
            ForEach(SettingsPage.macTabs) { page in
                Tab(value: page) {
                    content(of: page)
                        .accessibilityIdentifier("settings-\(page.rawValue)")
                } label: {
                    Label {
                        page.title
                    } icon: {
                        Image(systemName: page.macSymbol)
                    }
                }
            }
        }
        // Wide enough for all nine tabs in English and German: at 620 points the toolbar
        // put Appearance, Privacy and About into its overflow menu (issue #105).
        .frame(width: 880)
        .frame(minHeight: 440)
        .task { await status.run() }
        .task { await team.run() }
        .task { await model.appLinks.run() }
        // Settings shows the account: ask for its picture's version now (issue #397).
        .task { await team.refreshOwnAvatar() }
        .ownAvatar(from: team)
        .confirmationDialog(
            Text("Sign out of OpenTodo?", tableName: "SignIn"),
            isPresented: Binding(
                get: { signOutRequest != nil && signOutRequest?.extensionSaves?.retirementFailed != true },
                // Closing after the button must not cancel a question confirming put in place.
                set: { [presented = signOutRequest] isPresented in
                    if !isPresented, signOutRequest == presented { signOutRequest = nil }
                }),
            titleVisibility: .visible,
            presenting: signOutRequest
        ) { request in
            // WP-21's sign-out: the gate forgets the account and the session wipes its
            // credentials and local copy. Asked here, over the Settings window, because
            // the main window may be closed; the main window's own question never shows.
            // When more would be lost by then than it said (an edit in another window, a save
            // from Share or a widget, audit 1), the gate signs nothing out and the question
            // shows again with the new count.
            Button(role: .destructive) {
                let owner = signOutOwner
                guard owner == serverAccounts.map({ RouteOwner($0) }) else {
                    signOutRequest = nil
                    return
                }
                Task {
                    let again = await gate.recountAndSignOut(confirming: request)
                    // Signed out or switched: the question of the account that is gone stays closed.
                    guard owner == serverAccounts.map({ RouteOwner($0) }) else { return }
                    signOutRequest = again
                }
            } label: {
                if request.warnsAboutUnsentChanges {
                    Text("Sign Out and Discard Changes", tableName: "SignIn")
                } else {
                    Text("Sign Out", tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("signOut.confirm")
            Button(role: .cancel) {
                signOutRequest = nil
            } label: {
                Text("Cancel", tableName: "SignIn")
            }
        } message: { request in
            SignOutMessage(request: request)
        }
        .onChange(of: serverAccounts?.session?.account?.id) { _, _ in
            signOutRequest = nil
            signOutOwner = nil
        }
        .signOutStorageAlert(
            isPresented: Binding(
                get: { signOutRequest?.extensionSaves?.retirementFailed == true },
                set: { if !$0 { signOutRequest = nil } }
            ))
    }

    @ViewBuilder private func content(of page: SettingsPage) -> some View {
        if page == .account, serverAccounts?.session?.account != nil {
            MacAccountSettings(context: context)
        } else {
            Form {
                SettingsPageContent(page: page, context: context)
            }
            .formStyle(.grouped)
        }
    }

    /// Counts the changes that would be lost (fresh from the store), then asks.
    private func requestSignOut() {
        let owner = serverAccounts.map { RouteOwner($0) }
        Task {
            // The live account's count waits for a database that is still opening; Settings can
            // be open before it is. Without a live account, the model's.
            // `nil`: the live account's store could not be read (audit B-7).
            // While the account's database cannot be used, the gate says what is known
            // about its unsent changes instead of this count of no repository (issue #28),
            // and it adds what the share sheet and the widgets saved (audit 1).
            let (gate, model, status) = (gate, model, status)
            let question = await gate.signOutQuestion(counting: {
                if let live = gate.unsentChangeCount { return await live() }
                return await model.unsentChangeCount(status: status.status)
            })
            guard owner == serverAccounts.map({ RouteOwner($0) }) else { return }
            signOutOwner = owner
            signOutRequest = question
        }
    }
}
#endif
