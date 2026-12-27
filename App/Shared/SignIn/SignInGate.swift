import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Launch arguments that open the sign-in flow on fake auth, for UI tests and for
/// trying the flow without a server (WP-15):
///
/// - `--show-sign-in`: start with the sign-in flow (scenario ``SignInScenario/accessLogin``,
///   the test server's setup).
/// - `--sign-in-scenario=<name>`: start with the sign-in flow, scripted by the named
///   ``SignInScenario`` (for example `accessDenied`). A scenario with a
///   ``SignInScenario/signInAgainReason`` (`signInAgainAccessDenied`) starts signed in on
///   fixture data instead, with "Sign in again".
///
/// The live sign-in is chosen by ``AppLaunchMode``. The fake auth and these arguments exist
/// in Debug builds only (audit I-14); a Release build has only ``defaultServer``.
struct SignInLaunchOptions: Equatable {
    #if DEBUG
    var showsSignIn: Bool
    var scenario: SignInScenario

    init(arguments: [String]) {
        let scenario = SignInScenario.from(arguments: arguments)
        self.scenario = scenario ?? .accessLogin
        let startsSignedIn = scenario?.signInAgainReason != nil
        showsSignIn = (scenario != nil && !startsSignedIn) || arguments.contains("--show-sign-in")
    }

    static let current = SignInLaunchOptions(arguments: ProcessInfo.processInfo.arguments)
    #endif

    /// The pre-filled server address: the Info.plist key `OpenTodoDefaultServerURL`,
    /// set from the untracked Local.xcconfig, usually empty.
    static var defaultServer: String {
        (Bundle.main.object(forInfoDictionaryKey: "OpenTodoDefaultServerURL") as? String) ?? ""
    }
}

#if DEBUG
extension SignInGateModel {
    /// The gate for fixture data: signed in to a placeholder account, or the sign-in flow
    /// on fake auth when a launch argument asks for it (``SignInLaunchOptions``), or
    /// "Sign in again" with a scripted re-login (``SignInGateModel/fake(scenario:account:delay:defaultServer:)``).
    /// The live app's gate comes from its ``AccountSession``.
    static func forApp(_ options: SignInLaunchOptions = .current) -> SignInGateModel {
        let gate = SignInGateModel.fake(
            scenario: options.scenario, account: options.showsSignIn ? nil : .placeholder, delay: .milliseconds(300),
            defaultServer: SignInLaunchOptions.defaultServer)
        // Exercise the real gate with an unavailable fixture store, never a live database.
        if ProcessInfo.processInfo.arguments.contains("--fixture-database-retry") {
            gate.databaseUnavailable = DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3)
            gate.onRetryDatabase = { [weak gate] in gate?.databaseUnavailable = nil }
        }
        return gate
    }
}
#endif

extension SignedInAccount {
    /// The account shown on fixture data. Uses the documentation hostname.
    static let placeholder = SignedInAccount(
        server: try! ServerAddress(parsing: "opentodo.example.com"),
        connectionMode: .tunnelOnly)
}

extension View {
    /// Shows the sign-in flow instead of this view while there is no account, asks
    /// before signing out (``SignOutConfirmation``), shows "Sign in again" when a
    /// credential stopped working, asks before another account replaces this one
    /// (``AccountSwitchConfirmation``, issue #154), and hosts the Cloudflare Access login
    /// sheet. The gate
    /// model is available to the content through the environment, so Settings can call
    /// `requestSignOut(unsentChangeCount:)`.
    func signInGate(_ accounts: AppAccounts) -> some View {
        self
            // Keep sign-out confirmation and credential renewal outside the locked content.
            .modifier(EncryptedSessionUnlockHost(session: accounts.session))
            .modifier(
                SignInGate(
                    model: accounts.gate, accessLogin: accounts.accessLogin, browserLogin: accounts.browserLogin,
                    onboarding: accounts.onboarding, isAddingServer: accounts.isAddingServer)
            )
    }
}

/// Implements `View.signInGate(_:)`.
struct SignInGate: ViewModifier {
    let model: SignInGateModel
    let accessLogin: AccessLoginController?
    /// The Access login in the system browser (issue #115): the sign-in screens show its
    /// state, and on the Mac offer Cancel and Open Again while it waits.
    let browserLogin: BrowserAccessLogin?
    /// The onboarding (issue #193): the demo data shows the content without an account,
    /// and a sign-in started from the onboarding or the demo can be cancelled back to it.
    let onboarding: OnboardingModel
    /// "Add Server…" shows the login its sign-in needs over its own sheet.
    var isAddingServer = false

    func body(content: Content) -> some View {
        Group {
            if model.account == nil, let signIn = model.signIn, !onboarding.showsContentWithoutAccount {
                SignInFlowView(model: signIn, onCancel: cancelBackToOnboarding, alternatives: alternatives)
                    .safeAreaInset(edge: .bottom) { ServerSwitcher() }
                    // For the storage notice at the top of the form (``StorageNoticeSection``).
                    .environment(model)
                    .transition(.opacity)
            } else {
                // "Sign in again" is not drawn over the content: the lists show it above their
                // rows (``SignInAgainSection``, ``SignInAgainBanners``). A banner in this view's
                // top safe area sat behind the navigation bar's title (issue #311).
                accountContent(content)
                    .signOutConfirmation(model)
                    .sheet(
                        isPresented: Binding(
                            get: { model.isRenewingSignIn },
                            set: { if !$0 { cancelRenewal() } })
                    ) {
                        if let signIn = model.signIn {
                            // Another user's token: asked over the finished flow (#154).
                            SignInFlowView(model: signIn, onCancel: { cancelRenewal() })
                                .accountSwitchConfirmation(model)
                                // The Access login of this flow is shown from this sheet: a
                                // window shows one sheet at a time, so the login sheet of the
                                // window below would wait for this one to close, and the flow
                                // would wait for the login for ever.
                                .accessLoginSheet(accessLogin)
                                .environment(browserLogin)
                        }
                    }
                    .environment(model)
            }
        }
        .alert(
            Text("This server is already connected. Switch to it to sign in again.", tableName: "Servers"),
            isPresented: Binding(
                get: { model.replacementRefused },
                set: { if !$0 { model.dismissReplacementRefusal() } })
        ) {}
        // Not while the flow that renews the token is open, or the one that adds a server: its
        // own sheet shows the login.
        .accessLoginSheet(model.isRenewingSignIn || isAddingServer ? nil : accessLogin)
        .environment(browserLogin)
        .animation(.default, value: model.account)
        .animation(.default, value: model.databaseUnavailable)
        .animation(.default, value: onboarding.showsContentWithoutAccount)
    }

    /// The account's content, or why its database cannot be used (issue #28): a database
    /// that did not open is never shown as an empty account. Retry opens it again. "Sign in
    /// again" shows above it when the account needs that: the lists that show it otherwise are
    /// not on screen, and an encrypted account that 1.0 wrote opens only after it (issue #81).
    /// While the database is still being opened the account has no content yet either.
    @MainActor @ViewBuilder
    private func accountContent(_ content: Content) -> some View {
        if model.account != nil, let unavailable = model.databaseUnavailable {
            VStack(spacing: 0) {
                if model.signInAgainReason != nil {
                    PinnedStatusBanners { SignInAgainBanners() }
                }
                DatabaseUnavailableView(unavailable: unavailable, isRetrying: model.isRetryingDatabase) {
                    Task { await model.retryDatabase() }
                }
            }
            .transition(.opacity)
            .takesLaunchRequests()
        } else if model.account != nil, model.isOpeningDatabase {
            DatabaseOpeningView()
                .takesLaunchRequests()
        } else {
            content
                #if os(macOS)
                // Goes at once, before the next account's content comes (issue #56). Two split
                // views in a window share its title bar and toolbar: when the first one went after
                // a fade, the second lost the title bar's height, and its toolbar items were in the
                // wrong places. `.asymmetric` with a fade in keeps the old content just as long.
                .transition(.identity)
                #endif
        }
    }

    /// Closes the flow that renews the token and ends an Access login it still waits for,
    /// so no login sheet or browser session is left without a flow to report to.
    @MainActor private func cancelRenewal() {
        accessLogin?.finish(.cancelled)
        browserLogin?.cancel()
        model.cancelSignInAgain()
    }

    /// The demo data and the privacy policy, as the first run offers them, when the flow
    /// shows because no account is signed in, as after a sign-out (audit I-6).
    private var alternatives: SignInAlternatives? {
        guard onboarding.offersDemoInSignIn else { return nil }
        let onboarding = onboarding
        return SignInAlternatives(privacyPolicy: PrivacyPolicy.url, tryDemo: { onboarding.showDemoFromSignIn() })
    }

    /// Cancel for the first sign-in when it was opened from the onboarding or the demo
    /// data: back to it. Built in steps; the one-expression form (`cond ? { … } : nil`)
    /// can crash the Xcode 27 type checker (see `MacSettingsView`).
    private var cancelBackToOnboarding: (() -> Void)? {
        guard onboarding.isConnecting else { return nil }
        let onboarding = onboarding
        return { onboarding.cancelSignIn() }
    }
}

/// "Sign in again", naming which credential stopped working (docs/design.md, flow 1 and
/// "Expired access"): the design system's wording for `accessExpired` (Cloudflare Access)
/// or `expired` (the OpenTodo token), or that the account's encryption has to be confirmed
/// again, which claims nothing about either (`SignInAgainReason`, issue #81). Drafts and
/// unsent changes are kept; sync is paused until the user signs in. A failure of the new
/// sign-in that is not itself a reason to sign in again (offline, tunnel down, …) is shown
/// in its place, with its own actions:
/// after "access denied", "Sign in with another account" runs the Access login again in a
/// fresh session (issue #123). The lists leave errors that need a sign-in to this banner
/// (`StatusBanner.leavingSignInToGate`), so "Sign in again" is shown once.
///
/// It is part of the content, at the top of every list above the other banners (issue
/// #311): the first section of the iPhone's lists (``SignInAgainSection``), above the
/// Mac's list and above a list's empty or waiting state (``SignInAgainBanners``), so it
/// never sits under a title or a toolbar and VoiceOver reads it before the rows. The gate
/// model comes from the environment (``SwiftUI/View/signInGate(_:)``). Without padding of
/// its own; the places that show it give it theirs.
struct SignInAgainBanner: View {
    let model: SignInGateModel

    @Environment(BrowserAccessLogin.self) private var browserLogin: BrowserAccessLogin?
    #if os(iOS)
    /// Which server, while several are signed in.
    @Environment(\.accountBannerName) private var serverName
    #endif

    /// Whether the banner has anything to show: "Sign in again", or a problem with what
    /// the device keeps of the account (``StorageNoticeBanner``).
    static func isVisible(_ model: SignInGateModel?) -> Bool {
        guard let model else { return false }
        return needsSignIn(model) || model.storageNotice != nil
    }

    private static func needsSignIn(_ model: SignInGateModel) -> Bool {
        model.signInAgainError != nil || model.signInAgainReason != nil
    }

    var body: some View {
        VStack(spacing: Spacing.m) {
            if Self.needsSignIn(model) {
                #if os(iOS)
                if let serverName {
                    Text(verbatim: serverName)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("signInAgain.server")
                }
                #endif
                content
                    // An opaque base under the banner's own fill (issue #311): it never shows
                    // what is behind it, on a list's clear row or above the Mac's list. No
                    // glass: the banner is content, not a control (docs/design.md "Visual
                    // language").
                    .background(.background, in: .rect(cornerRadius: Radius.medium))
            }
            if let notice = model.storageNotice {
                StorageNoticeBanner(model: model, notice: notice)
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let error = model.signInAgainError {
            ErrorBanner(error) { action in
                Task { await model.recoverSignInAgain(SignInModel.Recovery(action)) }
            }
            .accessibilityIdentifier("signInAgain.error")
        } else if let reason = model.signInAgainReason {
            if model.isSigningInAgain {
                VStack(alignment: .leading, spacing: 12) {
                    ProgressView {
                        Text("Waiting for Cloudflare sign-in…", tableName: "SignIn")
                    }
                    BrowserLoginControls()
                    // A browser sign-in that has waited 20 s: reload the page (issue #419).
                    if browserLogin?.showsReloadHint == true {
                        BrowserLoginReloadHint()
                    }
                }
                .statusBannerSurface()
            } else {
                ErrorBanner(signInAgain: reason) { _ in
                    Task { await model.signInAgain() }
                }
                .accessibilityIdentifier("signInAgain")
            }
        }
    }
}

/// A problem with what the device keeps of the account (`StorageNotice`: the account list
/// could not be read, a sign-out could not delete everything yet, the sign-in could not be
/// saved), in the design system's error banner, with "Retry" where trying again can change
/// something (`SignInGateModel.retryStorage()`). Signed in, it sits with "Sign in again"
/// at the top of every list (``SignInAgainBanner``); signed out, at the top of the sign-in
/// flow (``StorageNoticeSection``).
struct StorageNoticeBanner: View {
    let model: SignInGateModel
    let notice: StorageNotice

    var body: some View {
        ErrorBanner(notice) { _ in
            Task { await model.retryStorage() }
        }
        .disabled(model.isRetryingStorage)
        .background(.background, in: .rect(cornerRadius: 12))
        .accessibilityIdentifier("storageNotice")
    }
}

/// ``StorageNoticeBanner`` as the first section of the first sign-in's form. Nothing while
/// an account is signed in (the lists show the notice then, also behind the sheet that
/// renews a token), without a notice, or without a gate (previews, snapshot tests).
struct StorageNoticeSection: View {
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    var body: some View {
        if let gate, gate.account == nil, let notice = gate.storageNotice {
            Section {
                StorageNoticeBanner(model: gate, notice: notice)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }
}

/// "Sign in again" (``SignInAgainBanner``) as the first section of an iPhone list, before
/// the status banners. No section when the account needs no new sign-in.
struct SignInAgainSection: View {
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    var body: some View {
        if let gate, SignInAgainBanner.isVisible(gate) {
            Section {
                SignInAgainBanner(model: gate)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }
}

/// "Sign in again" (``SignInAgainBanner``) above content that is not a list's rows: an
/// empty list, a list waiting for the sign-in, and the Mac's list. Nothing, and no
/// padding, when the account needs no new sign-in.
struct SignInAgainBanners: View {
    /// The padding around the banner; the Mac's list column wants less at the bottom.
    var padding = EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)

    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    var body: some View {
        if let gate, SignInAgainBanner.isVisible(gate) {
            SignInAgainBanner(model: gate)
                .padding(padding)
        }
    }
}
