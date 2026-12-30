#if os(iOS)
import OpenTodoFeatures
import SwiftUI

struct RelaySettingsSection: View {
    let settings: ReminderSettingsModel
    private let relay = PhoneRelay.shared
    @State private var signingIn = false

    var body: some View {
        if relay.context != nil || relay.state == .pending || relay.state == .revoking {
            Section {
                if relay.state == .pending {
                    Button {
                        relay.disable()
                    } label: {
                        Text("Retry", tableName: "RelaySettings")
                    }
                } else if relay.hasRegistration || relay.state == .connecting || relay.state == .revoking {
                    Button(role: .destructive) {
                        relay.disable()
                    } label: {
                        Text("Turn Off Push Reminders", tableName: "RelaySettings")
                    }
                    .disabled(relay.state == .revoking)
                } else {
                    Button {
                        signingIn = true
                    } label: {
                        Text("Set Up Push Reminders", tableName: "RelaySettings")
                    }
                    .disabled(!settings.schedulesReminders)
                }
            } header: {
                Text("Push reminders", tableName: "RelaySettings")
            } footer: {
                description
            }
            .sheet(isPresented: $signingIn) {
                if let account = relay.context {
                    RelaySignIn(server: account.server, relay: RelayContext.trustedRelay) { cookie in
                        relay.enable(account, cookie: cookie)
                    }
                    .id(account.accountID)
                }
            }
            .onChange(of: relay.context) { signingIn = false }
        }
    }

    @ViewBuilder private var description: some View {
        if relay.state == .pending {
            Text("Push is off here. Your server still needs to confirm.", tableName: "RelaySettings")
        } else if relay.state == .revoking {
            Text("Your server may still send alerts until it confirms.", tableName: "RelaySettings")
        } else if !settings.preferences.isEnabled {
            Text("Turn on local reminders first.", tableName: "RelaySettings")
        } else if settings.authorization == .denied || relay.state == .permission {
            Text("Notification permission is required.", tableName: "RelaySettings")
        } else {
            switch relay.state {
            case .active: Text("Push reminders are on for this account.", tableName: "RelaySettings")
            case .connecting: Text("Connecting…", tableName: "RelaySettings")
            case .signIn: Text("Sign in again to keep receiving push reminders.", tableName: "RelaySettings")
            case .wrongAccount: Text("Sign in to the same account as in Dayline.", tableName: "RelaySettings")
            case .unavailable: Text("Your server needs to enable the Dayline relay.", tableName: "RelaySettings")
            case .failed: Text("Push setup failed. Check your connection and try again.", tableName: "RelaySettings")
            default:
                Text(
                    "Get reminders from your server when Dayline is closed. Local reminders stay on.",
                    tableName: "RelaySettings")
            }
        }
    }
}
#endif
