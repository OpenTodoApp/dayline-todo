#if os(iOS)
import OpenTodoDesignSystem
import SwiftUI

/// Turning on push for one account: what it shares, then the server's own web sign-in.
/// Shown in a sheet, which it closes itself after Cancel or a sign-in.
///
/// Nothing is requested before **Agree and Sign In**. `onSession` gets the value of the
/// server's session cookie once, after the sheet was told to close; it is not called after
/// Cancel. This view stores nothing. The caller still has to check with the server that the
/// session belongs to the expected user before it registers this device.
struct RelaySignIn: View {
    private let policy: RelaySignInPolicy?
    private let relay: RelaySignInPolicy?
    private let onSession: @MainActor (String) -> Void

    /// `nil` until the user agreed.
    @State private var model: RelaySignInModel?
    @Environment(\.dismiss) private var dismiss

    /// - Parameters:
    ///   - server: The configured server's HTTPS origin, such as `https://todo.example.com`.
    ///   - relay: The HTTPS origin of the push relay, named in the notice.
    init(server: String, relay: String, onSession: @escaping @MainActor (String) -> Void) {
        policy = RelaySignInPolicy(origin: server)
        self.relay = RelaySignInPolicy(origin: relay)
        self.onSession = onSession
    }

    var body: some View {
        NavigationStack {
            if let model {
                RelaySignInPage(model: model) { dismiss() }
            } else if let policy, let relay {
                RelaySignInNotice(server: policy.displayName, relay: relay.displayName) {
                    model = RelaySignInModel(policy: policy) { session in
                        dismiss()
                        onSession(session)
                    }
                } onCancel: {
                    dismiss()
                }
            } else {
                ContentUnavailableView {
                    Label {
                        Text("Push Reminders", tableName: "RelaySignIn")
                    } icon: {
                        Image(systemName: "bell.slash")
                    }
                } description: {
                    Text("Push needs an HTTPS address for your server and the relay.", tableName: "RelaySignIn")
                }
                .toolbar { RelaySignInCancel { dismiss() } }
            }
        }
        // Contained, so the sheet's identifier never replaces its buttons' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("relay-sign-in")
    }
}

/// What push shares and stores, shown before anything is sent.
private struct RelaySignInNotice: View {
    let server: String
    let relay: String
    let onAgree: () -> Void
    let onCancel: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "bell.badge.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Push Reminders", tableName: "RelaySignIn")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(
                    "When a reminder is due, your server can alert this device through a relay and Apple, even if Dayline hasn't synced recently. Push is off until you turn it on. Reminders on this device work without it.",
                    tableName: "RelaySignIn")
                point("person.crop.circle") {
                    Text(
                        "Push works for one account: the one you sign in to now at \(server).",
                        tableName: "RelaySignIn")
                }
                point("text.bubble") {
                    Text(
                        "Alerts use a general text without task titles. The relay receives no task content.",
                        tableName: "RelaySignIn")
                }
                point("eye") {
                    Text(
                        "The relay at \(relay) and Apple can see which device is alerted and when.",
                        tableName: "RelaySignIn")
                }
                point("key") {
                    Text(
                        "Push needs a separate web sign-in on your server's own page. Dayline doesn't read your password. It keeps the web session on this device to register it for push and to update the alert schedule.",
                        tableName: "RelaySignIn")
                }
                point("bell.slash") {
                    Text("You can turn push off at any time in Settings › Notifications.", tableName: "RelaySignIn")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                Button(action: onAgree) {
                    Text("Agree and Sign In", tableName: "RelaySignIn")
                        .onAccentLabel()
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("relay-sign-in-agree")
                Button(action: onCancel) {
                    Text("Not Now", tableName: "RelaySignIn")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("relay-sign-in-not-now")
            }
            .controlSize(.large)
            .padding()
        }
    }

    private func point(_ systemImage: String, text: () -> Text) -> some View {
        Label {
            text()
        } icon: {
            Image(systemName: systemImage)
        }
    }
}

/// The server's sign-in page under the name of the server it belongs to.
private struct RelaySignInPage: View {
    let model: RelaySignInModel
    let onCancel: () -> Void

    var body: some View {
        RelaySignInWebView(model: model)
            .overlay {
                if model.isLoading {
                    ProgressView()
                        .controlSize(.large)
                        .accessibilityLabel(Text("Loading the sign-in page…", tableName: "RelaySignIn"))
                }
            }
            .safeAreaInset(edge: .top) {
                if let problem = model.problem {
                    notice(problem)
                }
            }
            .navigationTitle(Text(verbatim: model.policy.displayName))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { RelaySignInCancel(action: onCancel) }
    }

    private func notice(_ problem: RelaySignInProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                text(for: problem)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .fixedSize(horizontal: false, vertical: true)
            if problem == .loadFailed {
                Button {
                    model.retry()
                } label: {
                    Text("Try Again", tableName: "RelaySignIn")
                        .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("relay-sign-in-retry")
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSurface(in: .rect(cornerRadius: Radius.large))
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("relay-sign-in-problem")
    }

    private func text(for problem: RelaySignInProblem) -> Text {
        switch problem {
        case .loadFailed:
            Text("The sign-in page couldn't be loaded. Check your connection and try again.", tableName: "RelaySignIn")
        case .leavesServer:
            Text(
                "This sign-in stays on \(model.policy.displayName). Use your password. Signing in with another provider isn't possible here.",
                tableName: "RelaySignIn")
        case .unusableSession:
            Text(
                "Your server's web session can't be used for push. Ask whoever runs the server to check its HTTPS setup.",
                tableName: "RelaySignIn")
        }
    }
}

private struct RelaySignInCancel: ToolbarContent {
    let action: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: action) {
                barButtonLabel(Text("Cancel", tableName: "RelaySignIn"), systemImage: "xmark")
            }
            .accessibilityIdentifier("relay-sign-in-cancel")
        }
    }
}

#Preview {
    RelaySignIn(server: "https://todo.example.com", relay: "https://push.example.com") { _ in }
}
#endif
