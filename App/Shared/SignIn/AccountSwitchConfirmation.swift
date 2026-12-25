import OpenTodoFeatures
import SwiftUI

extension View {
    /// Asks before another account replaces the signed-in one (issue #154, owner decision
    /// D7: one account per device) while `gate` has a pending account-switch request: the
    /// token flow of "Sign in again" returned another OpenTodo user, or one that could not
    /// be confirmed as the signed-in user (security review S18). Like the sign-out
    /// question, it says how many unsent changes are lost, and the button says so too.
    /// Cancel keeps the signed-in account and changes nothing.
    func accountSwitchConfirmation(_ gate: SignInGateModel) -> some View {
        modifier(AccountSwitchConfirmation(gate: gate))
    }
}

/// Implements `View.accountSwitchConfirmation(_:)`. Shown over the sign-in flow that
/// finished (the renewal sheet), so no second sheet has to open while one closes.
struct AccountSwitchConfirmation: ViewModifier {
    let gate: SignInGateModel

    @ViewBuilder
    func body(content: Content) -> some View {
        // Confirming can put a new question in place (something was edited or saved meanwhile,
        // audit 1); the dialog closing after the button must not cancel that one.
        let presented = gate.accountSwitchRequest
        content.confirmationDialog(
            Text("Switch to another account?", tableName: "SignIn"),
            isPresented: Binding(
                get: {
                    gate.accountSwitchRequest != nil
                        && gate.accountSwitchRequest?.extensionSaves?.retirementFailed != true
                },
                set: { if !$0 { gate.cancelAccountSwitch(presented) } }
            ),
            titleVisibility: .visible,
            presenting: presented
        ) { request in
            Button(role: .destructive) {
                gate.recountAndConfirmAccountSwitch(request)
            } label: {
                if request.warnsAboutUnsentChanges {
                    Text("Switch and Discard Changes", tableName: "SignIn")
                } else {
                    Text("Switch Account", tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("accountSwitch.confirm")
            Button(role: .cancel) {
                gate.cancelAccountSwitch()
            } label: {
                Text("Cancel", tableName: "SignIn")
            }
            .accessibilityIdentifier("accountSwitch.cancel")
        } message: { request in
            AccountSwitchMessage(request: request)
        }
        .signOutStorageAlert(
            isPresented: Binding(
                get: { gate.accountSwitchRequest?.extensionSaves?.retirementFailed == true },
                set: { if !$0 { gate.cancelAccountSwitch(presented) } }
            ))
    }
}

/// The explanation under the account-switch question. Like ``SignOutMessage``, it never
/// promises that everything is on the server.
struct AccountSwitchMessage: View {
    let request: SignInGateModel.AccountSwitchRequest

    var body: some View {
        if request.identityIsUnconfirmed {
            unconfirmed
        } else if request.unsentChangesAreUnknown {
            Text(
                "This token belongs to another OpenTodo account. This device’s copy of your tasks couldn’t be read. Switching deletes that copy and any unsent changes. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else if request.warnsAboutUnsentChanges {
            Text(
                "This token belongs to another OpenTodo account. Switching signs this device out of the current account. \(request.unsentChangeCount) changes haven't been sent to your server yet. If you switch now, they're lost. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else {
            Text(
                "This token belongs to another OpenTodo account. Switching signs this device out of the current account and deletes its local copy. Any unsaved note drafts and projects that exist only on this device will be lost. What's already on your server stays there.",
                tableName: "SignIn")
        }
    }

    /// Nothing says the token is another user's, only that it could not be confirmed as the
    /// signed-in one (no user ID on one side; security review S18): the local copy and its
    /// unsent changes are not handed to it.
    @ViewBuilder private var unconfirmed: some View {
        if request.unsentChangesAreUnknown {
            Text(
                "This token couldn't be confirmed as the account signed in on this device. This device’s copy of your tasks couldn’t be read. Switching deletes that copy and any unsent changes. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else if request.warnsAboutUnsentChanges {
            Text(
                "This token couldn't be confirmed as the account signed in on this device. Switching signs this device out of the current account. \(request.unsentChangeCount) changes haven't been sent to your server yet. If you switch now, they're lost. Any unsaved note drafts and projects that exist only on this device will be lost.",
                tableName: "SignIn")
        } else {
            Text(
                "This token couldn't be confirmed as the account signed in on this device. Switching signs this device out of the current account and deletes its local copy. Any unsaved note drafts and projects that exist only on this device will be lost. What's already on your server stays there.",
                tableName: "SignIn")
        }
    }
}

#if DEBUG
#Preview("Switch account, 2 unsent changes") {
    Text(verbatim: "Sign in again")
        .confirmationDialog(
            Text("Switch to another account?", tableName: "SignIn"), isPresented: .constant(true),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
            } label: {
                Text("Switch and Discard Changes", tableName: "SignIn")
            }
        } message: {
            AccountSwitchMessage(request: .init(newAccount: .placeholder, unsentChangeCount: 2))
        }
}

#Preview("Switch account, nothing unsent") {
    Text(verbatim: "Sign in again")
        .confirmationDialog(
            Text("Switch to another account?", tableName: "SignIn"), isPresented: .constant(true),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
            } label: {
                Text("Switch Account", tableName: "SignIn")
            }
        } message: {
            AccountSwitchMessage(request: .init(newAccount: .placeholder, unsentChangeCount: 0))
        }
}
#endif
