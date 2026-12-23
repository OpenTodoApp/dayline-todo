#if os(iOS)
import OpenTodoWatchBridge
import SwiftUI

/// Settings › Apple Watch on iPhone (issue #149, docs/ux-concept.md §5): the connection to
/// the Watch app, when the account's Today was last sent, and Send Today Now. Listed only
/// while a Watch is paired (``PhoneWatchStatus/showsSettingsPage``); the Mac has no such
/// page. The rules are ``PhoneWatchStatus``'s, tested on Linux.
///
/// For an encrypted account (issue #81) the texts differ: nothing of it is sent ahead or waits,
/// the Watch asks for its tasks (``PhoneWatchLink/followEncryption(of:)``).
struct AppleWatchSettings: View {
    @State private var isSending = false
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    private var link: PhoneWatchLink { .shared }

    var body: some View {
        let status = link.status
        Section {
            LabeledContent {
                connection(status.connection)
            } label: {
                Text("Connection", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-watch-connection")
        } footer: {
            if status.connection == .appNotInstalled {
                Text("Install OpenTodo on your Apple Watch in the Watch app on this iPhone.", tableName: "Settings")
            } else if isEncryptedSession {
                Text(
                    "While this encrypted account is unlocked and this iPhone is in reach, your Watch can show its tasks. The Watch doesn't save them, and changes don't wait there.",
                    tableName: "Settings")
            } else {
                Text(
                    "Your Watch shows Today from this iPhone and sends its changes here. When it's out of range, both wait until it's back.",
                    tableName: "Settings")
            }
        }

        Section {
            if status.isSignedIn, status.isWatchAppInstalled, !isEncryptedSession {
                LabeledContent {
                    SettingsLastSynced(date: status.todaySentAt)
                } label: {
                    Text("Last sent", tableName: "Settings")
                }
            }
            Button {
                Task { await sendToday() }
            } label: {
                if isSending {
                    HStack {
                        Text("Send Today Now", tableName: "Settings")
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                    }
                } else {
                    Text("Send Today Now", tableName: "Settings")
                }
            }
            .disabled(isEncryptedSession || !status.canSendToday || isSending)
            .accessibilityIdentifier("settings-watch-send-today")
        } header: {
            Text("Today on Apple Watch", tableName: "Settings")
        } footer: {
            if status.isSignedIn, isEncryptedSession {
                Text(
                    "Your Watch asks for this encrypted account's tasks while Dayline is open there. Send Today Now doesn't send any.",
                    tableName: "Settings")
            } else if status.isSignedIn {
                Text(
                    "Today goes to your Watch whenever it changes. Send it now if your Watch shows an older list.",
                    tableName: "Settings")
            } else {
                Text(
                    "You're signed out. Your Watch says so and keeps no changes until you sign in.",
                    tableName: "Settings")
            }
        }
        .task { link.refreshStatus() }

        WatchProjectsSettings()
    }

    @ViewBuilder
    private func connection(_ connection: PhoneWatchStatus.Connection) -> some View {
        switch connection {
        case .connecting: Text("Connecting…", tableName: "Settings")
        case .notPaired: Text("No Apple Watch paired", tableName: "Settings")
        case .appNotInstalled: Text("OpenTodo isn't installed", tableName: "Settings")
        case .reachable: Text("Connected", tableName: "Settings")
        case .notReachable: Text("Not reachable", tableName: "Settings")
        }
    }

    private func sendToday() async {
        guard !isEncryptedSession else { return }
        isSending = true
        defer { isSending = false }
        // "Sent" only for what WatchConnectivity took (audit G-9); otherwise it goes out later.
        let isSent = await link.sendTodayNow()
        guard !isEncryptedSession else { return }
        let message =
            isSent
            ? String(localized: "Today sent to Apple Watch", table: "Settings")
            : String(localized: "Waiting to send", table: "Settings")
        AccessibilityNotification.Announcement(message).post()
    }
}
#endif
