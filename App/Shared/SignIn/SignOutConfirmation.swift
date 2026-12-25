import OpenTodoFeatures
import SwiftUI

extension View {
    /// A failed lock or retirement write leaves the account open. A new attempt starts
    /// with a fresh count and a new confirmation.
    func signOutStorageAlert(isPresented: Binding<Bool>) -> some View {
        alert(Text("You’re still signed in", tableName: "SignIn"), isPresented: isPresented) {
        } message: {
            Text(
                "Dayline couldn’t stop new saves from Share and widgets. Try signing out again later.",
                tableName: "SignIn")
        }
    }

    /// Asks before signing out while `gate` has a pending sign-out request. When
    /// changes have not been sent yet, the question says how many are lost and the
    /// button says so too. The sign-out button uses destructive styling. When more would be
    /// lost by then than the question said (an edit in another window, a save from Share or a
    /// widget), confirming shows it again with the new count instead of signing out (audit 1).
    func signOutConfirmation(_ gate: SignInGateModel) -> some View {
        modifier(SignOutConfirmation(gate: gate))
    }
}

/// Implements `View.signOutConfirmation(_:)`.
struct SignOutConfirmation: ViewModifier {
    let gate: SignInGateModel

    @ViewBuilder
    func body(content: Content) -> some View {
        // The dialog closes after a button's action: closing must not cancel the question
        // that confirming put in its place.
        let presented = gate.signOutRequest
        content.confirmationDialog(
            Text("Sign out of OpenTodo?", tableName: "SignIn"),
            isPresented: Binding(
                get: { gate.signOutRequest != nil && gate.signOutRequest?.extensionSaves?.retirementFailed != true },
                set: { if !$0 { gate.cancelSignOut(presented) } }
            ),
            titleVisibility: .visible,
            presenting: presented
        ) { request in
            Button(role: .destructive) {
                Task { await gate.recountAndConfirmSignOut(request) }
            } label: {
                if request.warnsAboutUnsentChanges {
                    Text("Sign Out and Discard Changes", tableName: "SignIn")
                } else {
                    Text("Sign Out", tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("signOut.confirm")
            Button(role: .cancel) {
                gate.cancelSignOut()
            } label: {
                Text("Cancel", tableName: "SignIn")
            }
        } message: { request in
            SignOutMessage(request: request)
        }
        .signOutStorageAlert(
            isPresented: Binding(
                get: { gate.signOutRequest?.extensionSaves?.retirementFailed == true },
                set: { if !$0 { gate.cancelSignOut(presented) } }
            ))
    }
}

/// The explanation under the sign-out question. A project that a restored server no longer
/// confirms as the user's is kept on this device only and never sent (issue #81), so no text
/// promises that everything is on the server, not even with 0 unsent changes.
struct SignOutMessage: View {
    let request: SignInGateModel.SignOutRequest

    var body: some View {
        if request.unsentChangesAreUnknown {
            // The account's database could not be read (issue #28): no number, no promise.
            Text(
                "This device's copy of your tasks couldn't be read, so it may hold changes that haven't been sent to your server yet. If you sign out now, they're lost. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else if request.warnsAboutUnsentChanges {
            Text(
                "\(request.unsentChangeCount) changes haven't been sent to your server yet. If you sign out now, they're lost. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else {
            Text(
                "Signing out deletes this device's copy. Any unsaved note drafts and projects that exist only on this device will be lost. What's already on your server stays there.",
                tableName: "SignIn")
        }
    }
}

#if DEBUG
#Preview("Sign out, 3 unsent changes") {
    @Previewable @State var gate = SignInGateModel(account: .placeholder) {
        SignInModel(service: FakeSignInService())
    }
    Button {
        gate.requestSignOut(unsentChangeCount: 3)
    } label: {
        Text(verbatim: "Sign out")
    }
    .signOutConfirmation(gate)
    .onAppear { gate.requestSignOut(unsentChangeCount: 3) }
}

#Preview("Sign out, nothing unsent") {
    @Previewable @State var gate = SignInGateModel(account: .placeholder) {
        SignInModel(service: FakeSignInService())
    }
    Button {
        gate.requestSignOut(unsentChangeCount: 0)
    } label: {
        Text(verbatim: "Sign out")
    }
    .signOutConfirmation(gate)
    .onAppear { gate.requestSignOut(unsentChangeCount: 0) }
}
#endif
