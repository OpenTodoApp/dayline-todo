import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension View {
    /// Shows the first-run onboarding (issue #193, docs/design.md "Onboarding") instead
    /// of this view while it is shown: once per install, and again from Settings › About ›
    /// Show Welcome. Wraps the sign-in gate: Connect a Server hands over to its sign-in
    /// flow, which can be cancelled back to the onboarding.
    func onboardingGate(_ model: OnboardingModel) -> some View {
        modifier(OnboardingGate(model: model))
    }
}

extension OnboardingLaunchOptions {
    /// This launch's options: `--onboarding` and `-OpenTodoResetOnboarding YES`, which act
    /// only in the test modes of a Debug build (UI tests).
    static var current: OnboardingLaunchOptions {
        OnboardingLaunchOptions(
            arguments: ProcessInfo.processInfo.arguments,
            resetsStoredState: UserDefaults.standard.bool(forKey: "OpenTodoResetOnboarding"))
    }
}

/// Implements `View.onboardingGate(_:)`.
private struct OnboardingGate: ViewModifier {
    @Bindable var model: OnboardingModel

    func body(content: Content) -> some View {
        Group {
            if model.isShown {
                OnboardingFlowView(
                    path: $model.path,
                    actions: { model.actions(on: $0) },
                    canClose: model.canClose,
                    privacyPolicy: PrivacyPolicy.url,
                    perform: { model.perform($0) },
                    onClose: { model.close() }
                )
                // The accent chosen in Settings › Appearance, as in the content.
                .appAccent()
                #if os(macOS)
                .frame(minWidth: 420, idealWidth: 560, minHeight: 480)
                #endif
                .transition(.opacity)
            } else {
                content
            }
        }
        .environment(model)
        // A cross-fade, which Reduce Motion keeps (no movement).
        .animation(.default, value: model.isShown)
    }
}

/// What Settings offers for the onboarding (issue #193): Show Welcome on the About page,
/// and, on the demo data, "Connect a Server…" where the account would be.
struct SettingsOnboardingActions {
    /// The demo data is shown and no account is signed in.
    var isDemo: Bool
    /// Settings › About › Show Welcome.
    var showWelcome: @MainActor () -> Void
    /// Connect a Server… on the demo data: the sign-in flow, with Cancel back to the demo.
    var connectServer: @MainActor () -> Void
}

/// What the iPhone's Settings sheet does once it has closed.
enum SettingsFollowUp: Equatable {
    case signOut
    /// Open this server, if it isn't, and sign in to it again.
    case signIn(StoredAccount.ID)
    case showWelcome
    case connectServer
}

/// Settings › About › Show Welcome, on iPhone and Mac.
struct ShowWelcomeSection: View {
    let actions: SettingsOnboardingActions

    var body: some View {
        Section {
            Button {
                actions.showWelcome()
            } label: {
                Text("Show Welcome", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-show-welcome")
        } footer: {
            Text("The screens Dayline showed when you first opened it.", tableName: "Settings")
        }
    }
}

/// The demo data in place of the account (issue #193): what it is and "Connect a Server…".
struct DemoAccountSection: View {
    let actions: SettingsOnboardingActions

    var body: some View {
        Section {
            LabeledContent {
                Text("Sample tasks on this device", tableName: "Settings")
            } label: {
                Text("Demo data", tableName: "Settings")
            }
            Button {
                actions.connectServer()
            } label: {
                Text("Connect a Server…", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-connect-server")
        } footer: {
            Text(
                "Changes to the demo data aren't kept when Dayline quits. Signing in to your server replaces it.",
                tableName: "Settings")
        }
    }
}
