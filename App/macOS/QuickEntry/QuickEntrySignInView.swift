#if os(macOS)
import OpenTodoDesignSystem
import SwiftUI

/// What Quick Entry shows while there is no account to save to (signed out, or no
/// window has opened yet): a short message and Open Dayline, where the user can sign
/// in. Return opens the app, Esc closes the panel.
///
/// Also what it shows while the account session keeps the account's content in the app's
/// windows (issue #81, ``Reason/unavailable``): an encrypted account that is locked, paused or
/// still being verified. Then nothing of the account is on the panel.
struct QuickEntrySignInView: View {
    /// Why the panel shows no form.
    enum Reason {
        /// No account to save to.
        case signedOut
        /// The account's content stays in the windows for now (issue #81).
        case unavailable
    }

    /// How large the message may get on the panel's screen.
    let room: QuickEntryRoom
    var reason: Reason = .signedOut
    let openApp: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label {
                headline
                    .font(.title3.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: reason == .signedOut ? "person.crop.circle.badge.exclamationmark" : "lock")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }

            explanation
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    onClose()
                } label: {
                    Text("Close", tableName: "QuickEntry")
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("quick-entry-close")

                Button {
                    openApp()
                } label: {
                    Text("Open Dayline", tableName: "QuickEntry")
                        .onAccentLabel()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("quick-entry-open-app")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(reason == .signedOut ? "quick-entry-sign-in" : "quick-entry-unavailable")
        // The form's surface: inside the screen's visible frame too (U4).
        .quickEntrySurface(room)
    }

    private var headline: Text {
        switch reason {
        case .signedOut: Text("Sign in to OpenTodo first", tableName: "QuickEntry")
        case .unavailable: Text("Open Dayline to add tasks", tableName: "QuickEntry")
        }
    }

    private var explanation: Text {
        switch reason {
        case .signedOut: Text("Quick Entry adds tasks to your OpenTodo account.", tableName: "QuickEntry")
        case .unavailable:
            Text("Your tasks stay in Dayline's windows until your account is ready.", tableName: "QuickEntry")
        }
    }
}
#endif
