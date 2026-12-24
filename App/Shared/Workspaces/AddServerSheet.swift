import OpenTodoFeatures
import SwiftUI

extension View {
    /// The sign-in to a further server, for every "Add Server…". Once it has finished, that
    /// server is the open one in all windows. Nothing changes when it is cancelled or fails.
    ///
    /// `isPresented` stays `true` until the sheet, and what it says about a failure, is closed.
    /// Attach it to a view that stays for so long: a `Section` can install a presenter on every
    /// row, and several rows showing the same sign-in close the sheet around them.
    func addServerSheet(isPresented: Binding<Bool>) -> some View {
        modifier(AddServerSheet(isPresented: isPresented))
    }
}

private struct AddServerSheet: ViewModifier {
    @Environment(\.serverAccounts) private var accounts
    @Binding var isPresented: Bool
    @State private var login: Login?
    @State private var failed = false
    /// The sign-in came to its end, so closing the sheet cancels nothing.
    @State private var hasEnded = false

    private struct Login: Identifiable {
        let id = UUID()
        let model: SignInModel
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, isPresented in
                if isPresented { start() }
            }
            .sheet(item: $login, onDismiss: closed) { flow in
                if let accounts, let session = accounts.session {
                    SignInFlowView(
                        model: flow.model,
                        onCancel: {
                            cancelLogin()
                            login = nil
                        }
                    )
                    .environment(session.gate)
                    .environment(accounts.browserLogin)
                    .accessLoginSheet(accounts.accessLogin)
                    .onAppear { accounts.isAddingServer = true }
                    .onDisappear { accounts.isAddingServer = false }
                }
            }
            .alert(
                Text("Couldn’t add this server. Check your drafts and server address.", tableName: "Servers"),
                isPresented: Binding(
                    get: { failed },
                    set: { isShown in
                        failed = isShown
                        if !isShown { isPresented = false }
                    })
            ) {}
    }

    private func start() {
        guard login == nil else { return }
        guard let accounts, let session = accounts.session, session.canAddServer, !session.isInTransition,
            !session.gate.isRenewingSignIn
        else {
            isPresented = false
            return
        }
        let model = session.makeServerSignInModel { result in
            accounts.isAddingServer = false
            hasEnded = true
            if case .failure = result { failed = true }
            login = nil
        }
        hasEnded = false
        login = Login(model: model)
    }

    /// Also after a swipe, which has no button to cancel with.
    private func closed() {
        if !hasEnded { cancelLogin() }
        if !failed { isPresented = false }
    }

    private func cancelLogin() {
        accounts?.accessLogin?.finish(.cancelled)
        accounts?.browserLogin?.cancel()
    }
}
