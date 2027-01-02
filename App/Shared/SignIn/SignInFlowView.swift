import Accessibility
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension SignInModel {
    /// The banner and VoiceOver must describe the same step, including a refused server check.
    var signInErrorContext: ErrorContext { precedesTokenEntry ? .signInBeforeToken : .signIn }

    func errorAnnouncement(_ error: AppError, locale: Locale) -> String {
        ErrorPresentation(error, context: signInErrorContext, locale: locale).title
    }
}

/// The first-launch sign-in flow (docs/design.md, flow 1) on iPhone and Mac:
/// server address → probe → Cloudflare Access step if needed → OpenTodo API token → done.
///
/// All logic lives in ``SignInModel``; this view only lays out the current step. Errors
/// use the design system's ``ErrorBanner`` with its wording and actions, and are
/// announced to VoiceOver. Secrets are typed into secure fields only and never shown
/// again after they are accepted.
struct SignInFlowView: View {
    @Bindable var model: SignInModel
    /// Shows a Cancel button (the flow that renews the token of a signed-in account).
    var onCancel: (() -> Void)?
    /// The demo data and the privacy policy under the first step, when the flow shows
    /// because no account is signed in (audit I-6).
    var alternatives: SignInAlternatives?

    @FocusState private var focus: SignInModel.Field?
    @Environment(\.locale) private var locale
    /// `false` only in the screen snapshot tests (``EnvironmentValues/signInFocusesFields``).
    @Environment(\.signInFocusesFields) private var focusesFields

    var body: some View {
        NavigationStack {
            Form {
                StorageNoticeSection()
                switch model.step {
                case .server: SignInServerStep(model: model, focus: $focus)
                case .accessChoice: SignInAccessChoiceStep(model: model)
                case .accessLogin: SignInAccessLoginStep(model: model)
                case .serviceToken: SignInServiceTokenStep(model: model, focus: $focus)
                case .apiToken: SignInAPITokenStep(model: model, focus: $focus)
                case .done: SignInDoneStep(model: model)
                }
                if let alternatives, model.step == .server {
                    SignInAlternativesSections(alternatives: alternatives)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar {
                if let onCancel, model.step != .done {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(action: onCancel) {
                            barButtonLabel(Text("Cancel", tableName: "SignIn"), systemImage: "xmark")
                        }
                        .accessibilityIdentifier("signIn.cancel")
                    }
                }
                if model.canGoBack {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            model.goBack()
                        } label: {
                            Label {
                                Text("Back", tableName: "SignIn")
                            } icon: {
                                Image(systemName: "chevron.backward")
                            }
                        }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("signIn.back")
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 520, minHeight: 480)
        #endif
        .task(id: model.step) {
            if focusesFields { focus = model.fieldToFocus }
        }
        .onChange(of: model.fieldToFocus) { _, field in
            if focusesFields { focus = field }
        }
        .onChange(of: model.error) { _, error in
            guard let error else { return }
            AccessibilityNotification.Announcement(model.errorAnnouncement(error, locale: locale)).post()
        }
        .onChange(of: model.inputProblem) { _, problem in
            guard let problem else { return }
            AccessibilityNotification.Announcement(SignInInputProblemText.string(for: problem)).post()
        }
    }

    private var title: Text {
        switch model.step {
        case .server: Text("Sign In", tableName: "SignIn")
        case .accessChoice, .accessLogin, .serviceToken: Text("Cloudflare Access", tableName: "SignIn")
        case .apiToken: Text("API Token", tableName: "SignIn")
        case .done: Text("Signed In", tableName: "SignIn")
        }
    }
}

/// What the sign-in flow offers besides signing in when it shows because no account is
/// signed in, as after a sign-out (audit I-6): the demo data, through the first run's page
/// for it, and the privacy policy. Not in a flow opened from the onboarding or the demo,
/// whose Cancel goes back there, nor in the one that renews a sign-in.
struct SignInAlternatives {
    var privacyPolicy: URL?
    /// Shows the demo data's page (``OnboardingModel/showDemoFromSignIn()``).
    var tryDemo: @MainActor () -> Void
}

/// Try the Demo Data and the privacy policy, in the first run's words
/// (``SignInAlternativesPresentation``).
private struct SignInAlternativesSections: View {
    let alternatives: SignInAlternatives

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = SignInAlternativesPresentation(locale: locale)
        Section {
            Button {
                alternatives.tryDemo()
            } label: {
                Text(verbatim: presentation.tryDemoTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .accessibilityIdentifier("signIn.tryDemo")
        } footer: {
            Text(verbatim: presentation.tryDemoFootnote)
        }
        if let privacyPolicy = alternatives.privacyPolicy {
            Section {
                Link(destination: privacyPolicy) {
                    Text(verbatim: presentation.privacyPolicyTitle)
                }
                .accessibilityIdentifier("signIn.privacyPolicy")
            }
        }
    }
}

// MARK: - Steps

/// Step 1: the server address.
struct SignInServerStep: View {
    @Bindable var model: SignInModel
    var focus: FocusState<SignInModel.Field?>.Binding

    var body: some View {
        Section {
            TextField(
                text: $model.serverText,
                prompt: Text(verbatim: "opentodo.example.com").foregroundColor(.readablePrompt)
            ) {
                Text("Server address", tableName: "SignIn")
            }
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .textContentType(.URL)
            #endif
            .submitLabel(.continue)
            .focused(focus, equals: .server)
            .onSubmit { Task { await model.submitServer() } }
            .disabled(model.isWorking)
            .accessibilityIdentifier("signIn.server")
            SignInInputProblemRow(problem: model.inputProblem)
        } header: {
            // Whole words: at the largest text size German "OpenTodo-Server" breaks after
            // its hyphen, not inside "OpenTodo" (issue #268).
            let header = String(localized: "Your OpenTodo server", table: "SignIn")
            Text(verbatim: header)
                .keepsWordsWhole(header)
        } footer: {
            if (try? ServerAddress(parsing: model.serverText))?.usesHTTP == true {
                UnencryptedSignInWarning()
            } else {
                Text("The address you open OpenTodo at in your browser. HTTPS is the default.", tableName: "SignIn")
            }
        }
        SignInErrorSection(model: model)
        SignInPrimaryButton(model: model, busyWith: .probing, identifier: "signIn.continue") {
            await model.submitServer()
        } label: {
            Text("Continue", tableName: "SignIn")
        }
    }
}

private struct UnencryptedSignInWarning: View {
    var body: some View {
        Label {
            // Whole words, verbatim as in the Sign Out footer: German "Verbindung" and
            // "Netzwerk" move to the next line at the largest text size (issue #268).
            let warning = String(
                localized: "This connection is not encrypted. Use it only in a network you trust.",
                table: "SignIn")
            Text(verbatim: warning)
                .keepsWordsWhole(warning)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Access allows both ways in: one sentence on each (docs/design.md, flow 1).
struct SignInAccessChoiceStep: View {
    let model: SignInModel

    var body: some View {
        Section {
            SignInExplanation(systemImage: "lock.shield") {
                Text("This server is protected by Cloudflare Access", tableName: "SignIn")
                    .font(.headline)
            } detail: {
                Text("Choose how this device gets past it.", tableName: "SignIn")
            }
        }
        Section {
            Button {
                model.choose(.login)
            } label: {
                SignInChoiceLabel(systemImage: "person.badge.key") {
                    Text("Sign In with Cloudflare", tableName: "SignIn")
                } detail: {
                    Text(
                        "Sign in with your own account, in your browser or inside the app; you sign in again when the session ends.",
                        tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("signIn.choice.login")
            Button {
                model.choose(.serviceToken)
            } label: {
                SignInChoiceLabel(systemImage: "key.horizontal") {
                    Text("Use Service Token", tableName: "SignIn")
                } detail: {
                    Text(
                        "Paste a Client ID and Client Secret from Cloudflare Zero Trust; best for background sync, and your server's owner must allow it.",
                        tableName: "SignIn")
                }
            }
            .accessibilityIdentifier("signIn.choice.serviceToken")
        }
    }
}

/// Mode B: explanation and the Access login. Where the system browser is offered (issue
/// #115), "Continue in Browser" is the primary action and the login inside the app stays
/// for the email code, and for GitHub too (owner, Q7).
///
/// **Any identity provider in the browser (TF-1).** The browser shows the Access
/// application's own login page with every login method it has: Google, GitHub, a generic
/// OIDC provider such as PocketID, Authentik or Keycloak, SAML, the one-time PIN. The app
/// never sees which one is chosen; the token comes from Cloudflare's relay either way
/// (docs/cloudflare.md, "Any identity provider"). The app's `WKWebView` can't use passkeys
/// for another domain: "Your app can't use passkeys to authenticate for services that you
/// haven't configured as the app's associated domains" (Apple, Supporting passkeys). So the
/// primary button names no provider, and its footer names passkeys and the user's own
/// provider next to Google and GitHub.
///
/// The live app opens the browser through ``BrowserAccessLogin`` and the web view through
/// ``AccessLoginSheet``; fake auth answers at once.
struct SignInAccessLoginStep: View {
    let model: SignInModel

    var body: some View {
        Section {
            SignInExplanation(systemImage: "lock.shield") {
                Text("This server is protected by Cloudflare Access", tableName: "SignIn")
                    .font(.headline)
            } detail: {
                if model.offersBrowserLogin {
                    Text(
                        "Sign in with the account your server's owner gave access to. Dayline never reads your browser's data.",
                        tableName: "SignIn")
                } else {
                    Text(
                        "Sign in with the account your server's owner gave access to. The login page opens inside the app. Dayline never reads your browser's data, and forgets this login when you sign out.",
                        tableName: "SignIn")
                }
            }
        }
        SignInErrorSection(model: model)
        if model.offersBrowserLogin {
            SignInPrimaryButton(
                model: model, busyWith: .accessLogin, busyRoute: .systemBrowser, identifier: "signIn.browserLogin"
            ) {
                await model.signInWithCloudflare(route: .systemBrowser)
            } label: {
                SignInBrowserLoginLabel()
            } footer: {
                Text(
                    "Works with every sign-in method of your server, such as Google, GitHub, passkeys or your own identity provider. You may already be signed in there.",
                    tableName: "SignIn")
            }
            if model.isWorking, model.accessLoginRoute == .systemBrowser, BrowserLoginControls.isShown {
                Section {
                    BrowserLoginControls()
                }
            }
            if model.isWorking, model.accessLoginRoute == .systemBrowser {
                // After 20 s of waiting: reload the browser page, or use the one-time code
                // in the app, which is the button right below (issue #419).
                BrowserLoginReloadHintSection(mentionsEmailCode: true)
            }
            SignInSecondaryButton(
                model: model, busyWith: .accessLogin, busyRoute: .webView, identifier: "signIn.cloudflareLogin"
            ) {
                await model.signInWithCloudflare(route: .webView)
            } label: {
                Text("Sign In with Email Code", tableName: "SignIn")
            } footer: {
                Text(
                    "Opens the login page inside the app, for a one-time PIN by email or GitHub. Google and passkeys work only in the browser.",
                    tableName: "SignIn")
            }
        } else {
            SignInPrimaryButton(model: model, busyWith: .accessLogin, identifier: "signIn.cloudflareLogin") {
                await model.signInWithCloudflare()
            } label: {
                Text("Sign In with Cloudflare", tableName: "SignIn")
            }
        }
        if model.offersServiceTokenAlternative {
            Section {
                Button {
                    model.choose(.serviceToken)
                } label: {
                    Text("Use a Service Token Instead", tableName: "SignIn")
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("signIn.switchToServiceToken")
            }
        }
    }
}

/// "Continue in Browser" with the Safari symbol. At accessibility text sizes the symbol is
/// left out: beside it, "Continue" got less width than it needs and was clipped.
private struct SignInBrowserLoginLabel: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Text("Continue in Browser", tableName: "SignIn")
        } else {
            Label {
                Text("Continue in Browser", tableName: "SignIn")
            } icon: {
                Image(systemName: "safari")
            }
        }
    }
}

/// While the Access login waits in the system browser on the Mac, where the browser is
/// another app: Cancel, and Open Again for a browser window that was closed or lost. Shows
/// nothing when no browser login runs, and nothing on iPhone, where the browser is a sheet
/// over the app with its own Cancel.
struct BrowserLoginControls: View {
    #if os(macOS)
    static let isShown = true
    #else
    static let isShown = false
    #endif

    @Environment(BrowserAccessLogin.self) private var browserLogin: BrowserAccessLogin?

    var body: some View {
        if Self.isShown, let browserLogin, browserLogin.phase != .idle {
            VStack(alignment: .leading, spacing: 8) {
                Text("Finish signing in in your browser. Dayline continues on its own.", tableName: "SignIn")
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button {
                        browserLogin.openAgain()
                    } label: {
                        Text("Open Browser Again", tableName: "SignIn")
                    }
                    .disabled(!browserLogin.canOpenAgain)
                    .accessibilityIdentifier("browserLogin.openAgain")
                    Button(role: .cancel) {
                        browserLogin.cancel()
                    } label: {
                        Text("Cancel", tableName: "SignIn")
                    }
                    .accessibilityIdentifier("browserLogin.cancel")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("browserLogin")
        }
    }
}

/// The hint of a browser sign-in that has waited 20 seconds for its result (issue #419,
/// `BrowserAccessLogin.showsReloadHint`). On a server with upstream OpenTodo #2813 the
/// browser page hangs on the Access approval until it is reloaded, before and after
/// approving; the hint says how to reload it on this platform and, in the first sign-in,
/// names the one-time code in the app as the other way. It only tells the user what to do
/// in the browser: the login, its redirects and its credentials stay as they are. To be
/// removed when upstream fixes #2813.
struct BrowserLoginReloadHint: View {
    /// Whether "Sign In with Email Code" is on the screen to point at (the first sign-in's
    /// login step; not the "Sign in again" banner).
    var mentionsEmailCode = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // The symbol above the words, which get the row's whole width. In a
                // form's `Label` the title flows around the symbol at these sizes, and
                // each paragraph started indented by the symbol's width (issue #428).
                VStack(alignment: .leading, spacing: 4) {
                    symbol
                        .accessibilityHidden(true)
                    paragraphs
                }
            } else {
                Label {
                    paragraphs
                } icon: {
                    symbol
                }
            }
        }
        .font(.callout)
        .foregroundStyle(.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("browserLogin.reloadHint")
    }

    private var symbol: some View {
        Image(systemName: "arrow.clockwise")
    }

    private var paragraphs: some View {
        VStack(alignment: .leading, spacing: 4) {
            #if os(macOS)
            Text(
                "Is the browser page stuck? Reload it with ⇧⌘R, and once more after you approve the sign-in.",
                tableName: "SignIn")
            #else
            Text(
                "Is the browser page stuck? Pull down to reload it or tap the reload button, and once more after you approve the sign-in.",
                tableName: "SignIn")
            #endif
            if mentionsEmailCode {
                Text(
                    "You can also cancel and choose “Sign In with Email Code” to sign in inside the app.",
                    tableName: "SignIn")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// ``BrowserLoginReloadHint`` as a section of the sign-in form; nothing until the browser
/// login has waited long enough, and nothing without a browser login (previews).
struct BrowserLoginReloadHintSection: View {
    var mentionsEmailCode = false

    @Environment(BrowserAccessLogin.self) private var browserLogin: BrowserAccessLogin?

    var body: some View {
        if let browserLogin, browserLogin.showsReloadHint {
            Section {
                BrowserLoginReloadHint(mentionsEmailCode: mentionsEmailCode)
            }
        }
    }
}

/// Mode C: Client ID and Client Secret, created by the user in Cloudflare Zero Trust.
struct SignInServiceTokenStep: View {
    @Bindable var model: SignInModel
    var focus: FocusState<SignInModel.Field?>.Binding

    var body: some View {
        Section {
            TextField(
                text: $model.serviceTokenClientID,
                prompt: Text("Client ID", tableName: "SignIn").foregroundColor(.readablePrompt)
            ) {
                Text("Client ID", tableName: "SignIn")
            }
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .submitLabel(.next)
            .focused(focus, equals: .serviceTokenClientID)
            .onSubmit { focus.wrappedValue = .serviceTokenClientSecret }
            .disabled(model.isWorking)
            .accessibilityIdentifier("signIn.clientID")
            SecureField(
                text: $model.serviceTokenClientSecret,
                prompt: Text("Client Secret", tableName: "SignIn").foregroundColor(.readablePrompt)
            ) {
                Text("Client Secret", tableName: "SignIn")
            }
            .submitLabel(.continue)
            .focused(focus, equals: .serviceTokenClientSecret)
            .onSubmit { Task { await model.submitServiceToken() } }
            .disabled(model.isWorking)
            .accessibilityIdentifier("signIn.clientSecret")
            SignInInputProblemRow(problem: model.inputProblem)
        } header: {
            Text("Cloudflare Access service token", tableName: "SignIn")
        } footer: {
            Text(
                "Create a service token in Cloudflare Zero Trust. Your server's owner must allow it in the Access policy. The secret isn't shown again after you continue.",
                tableName: "SignIn")
        }
        SignInErrorSection(model: model)
        SignInPrimaryButton(model: model, busyWith: .checkingServiceToken, identifier: "signIn.continue") {
            await model.submitServiceToken()
        } label: {
            Text("Continue", tableName: "SignIn")
        }
        if model.offersLoginAlternative {
            Section {
                Button {
                    model.choose(.login)
                } label: {
                    Text("Sign In with Cloudflare Instead", tableName: "SignIn")
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("signIn.switchToLogin")
            }
        }
    }
}

/// The OpenTodo API token, with where to create it and why it needs Full access.
struct SignInAPITokenStep: View {
    @Bindable var model: SignInModel
    var focus: FocusState<SignInModel.Field?>.Binding

    var body: some View {
        Section {
            SecureField(
                text: $model.apiToken,
                prompt: Text("Paste your token", tableName: "SignIn").foregroundColor(.readablePrompt)
            ) {
                Text("API token", tableName: "SignIn")
            }
            .submitLabel(.done)
            .focused(focus, equals: .apiToken)
            .onSubmit { Task { await model.submitAPIToken() } }
            .disabled(model.isWorking)
            .accessibilityIdentifier("signIn.apiToken")
            SignInInputProblemRow(problem: tokenProblem)
        } header: {
            Text("OpenTodo API token", tableName: "SignIn")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "In the OpenTodo web app, open Settings › Integrations › API tokens and create a new token with Full access. Copy it and paste it here.",
                    tableName: "SignIn")
                Text(
                    "Syncing your tasks needs Full access: a read-only token can't save your changes.",
                    tableName: "SignIn")
            }
        }
        if let server = model.server, server.usesHTTP {
            SignInUnencryptedConsentSection(model: model, server: server)
        }
        SignInErrorSection(model: model)
        SignInPrimaryButton(model: model, busyWith: .checkingToken, identifier: "signIn.signIn") {
            await model.submitAPIToken()
        } label: {
            Text("Sign In", tableName: "SignIn")
        }
    }

    /// The token field's problem; a missing consent shows at its switch instead.
    private var tokenProblem: SignInModel.InputProblem? {
        model.inputProblem == .unencryptedConnectionNotAllowed ? nil : model.inputProblem
    }
}

/// HTTP only (audit R5): the switch that allows the unencrypted connection to this server,
/// with the warning under it. ``SignInModel`` sends the token nowhere until it is on, and
/// asks again for another server.
private struct SignInUnencryptedConsentSection: View {
    @Bindable var model: SignInModel
    let server: ServerAddress

    var body: some View {
        Section {
            Toggle(isOn: $model.allowsUnencryptedConnection) {
                Text("Allow Unencrypted Connection to \(server.displayName)", tableName: "SignIn")
            }
            .disabled(model.isWorking)
            .accessibilityIdentifier("signIn.allowUnencrypted")
            if model.inputProblem == .unencryptedConnectionNotAllowed {
                SignInInputProblemRow(problem: model.inputProblem)
            }
        } footer: {
            UnencryptedSignInWarning()
        }
    }
}

/// Signed in.
struct SignInDoneStep: View {
    let model: SignInModel

    var body: some View {
        Section {
            SignInExplanation(systemImage: "checkmark.circle") {
                Text("You're signed in", tableName: "SignIn")
                    .font(.headline)
            } detail: {
                VStack(alignment: .leading, spacing: 4) {
                    if let account = model.result?.account {
                        Text("Server: \(account.server.displayName)", tableName: "SignIn")
                        connection(account.connectionMode)
                        if let name = account.accountName {
                            Text("Account: \(name)", tableName: "SignIn")
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("signIn.done")
        if model.showsEncryptionNotice {
            Section {
                SignInExplanation(systemImage: "lock.fill") {
                    Text("End-to-end encryption is on", tableName: "SignIn")
                        .font(.headline)
                } detail: {
                    Text(
                        "Unlock your encryption on this device with your passphrase or recovery key; it never leaves the device. Personal tasks stay end-to-end encrypted. Tasks in shared projects aren’t end-to-end encrypted.",
                        tableName: "SignIn")
                    // Siri, Shortcuts, Quick Entry and the Watch ask the unlocked session at each use.
                    // Widgets, Share and Spotlight get no content for the whole session, and
                    // notifications follow the unlock without any (`AppIntegrationPrivacy`).
                    Text(
                        "Siri, Shortcuts, Quick Entry on the Mac and Apple Watch work with this account while it’s unlocked, but not with every task. Widgets, Share and Spotlight get no text from its tasks. Its notifications never name a task, and location reminders stay off. Address search is unavailable. Drafts are kept in memory only and are lost when Dayline quits.",
                        tableName: "SignIn")
                }
                .accessibilityIdentifier("signIn.encryptionNotice")
            }
        }
        SignInPrimaryButton(model: model, busyWith: nil, identifier: "signIn.start") {
            model.finish()
        } label: {
            Text("Start Using Dayline", tableName: "SignIn")
        }
    }

    @ViewBuilder
    private func connection(_ mode: ConnectionMode) -> some View {
        switch mode {
        case .tunnelOnly: Text("Connected directly", tableName: "SignIn")
        case .accessLogin: Text("Connected through your Cloudflare Access login", tableName: "SignIn")
        case .accessServiceToken: Text("Connected through a Cloudflare Access service token", tableName: "SignIn")
        }
    }
}

// MARK: - Building blocks

/// The step's main action: full width, Return on the Mac, progress while it runs, and an
/// optional footer that explains it.
struct SignInPrimaryButton<Label: View, Footer: View>: View {
    let model: SignInModel
    /// The activity this button starts; shows progress while it runs.
    let busyWith: SignInModel.Activity?
    /// For the Access login: progress only while the login runs where this button starts it.
    let busyRoute: AccessLoginRoute?
    let identifier: String
    let action: @MainActor () async -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let footer: () -> Footer

    init(
        model: SignInModel,
        busyWith: SignInModel.Activity?,
        busyRoute: AccessLoginRoute? = nil,
        identifier: String,
        action: @escaping @MainActor () async -> Void,
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.model = model
        self.busyWith = busyWith
        self.busyRoute = busyRoute
        self.identifier = identifier
        self.action = action
        self.label = label
        self.footer = footer
    }

    private var isBusy: Bool {
        busyWith != nil && model.activity == busyWith && (busyRoute == nil || model.accessLoginRoute == busyRoute)
    }

    var body: some View {
        Section {
            Button {
                Task { await action() }
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                        SignInActivityText(activity: model.activity, route: model.accessLoginRoute)
                    } else {
                        label()
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(.rect)
                .onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isWorking)
            .accessibilityIdentifier(identifier)
        } footer: {
            footer()
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}

extension SignInPrimaryButton where Footer == EmptyView {
    /// Without a footer: the same `Section<EmptyView, _, EmptyView>` as a section built
    /// without one, so the steps that don't explain their button look as before.
    init(
        model: SignInModel,
        busyWith: SignInModel.Activity?,
        busyRoute: AccessLoginRoute? = nil,
        identifier: String,
        action: @escaping @MainActor () async -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.init(
            model: model, busyWith: busyWith, busyRoute: busyRoute, identifier: identifier, action: action,
            label: label, footer: { EmptyView() })
    }
}

/// A step's other way forward: full width, bordered, with a footer that explains it, and
/// progress while it runs.
struct SignInSecondaryButton<Label: View, Footer: View>: View {
    let model: SignInModel
    let busyWith: SignInModel.Activity
    let busyRoute: AccessLoginRoute
    let identifier: String
    let action: @MainActor () async -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let footer: () -> Footer

    private var isBusy: Bool { model.activity == busyWith && model.accessLoginRoute == busyRoute }

    var body: some View {
        Section {
            Button {
                Task { await action() }
            } label: {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                        SignInActivityText(activity: model.activity, route: model.accessLoginRoute)
                    } else {
                        label()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(model.isWorking)
            .accessibilityIdentifier(identifier)
        } footer: {
            footer()
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
    }
}

/// What the flow is waiting for.
struct SignInActivityText: View {
    let activity: SignInModel.Activity?
    /// Where the Access login runs, for its wording.
    var route: AccessLoginRoute?

    var body: some View {
        switch activity {
        case .probing: Text("Checking your server…", tableName: "SignIn")
        case .accessLogin where route == .systemBrowser:
            Text("Waiting for the sign-in in your browser…", tableName: "SignIn")
        case .accessLogin: Text("Waiting for Cloudflare sign-in…", tableName: "SignIn")
        case .checkingServiceToken: Text("Checking the service token…", tableName: "SignIn")
        case .checkingToken: Text("Checking your token…", tableName: "SignIn")
        case nil: EmptyView()
        }
    }
}

/// The current error with the design system's message and actions, worded for the
/// sign-in: offline asks for the internet, as nothing waits to sync yet (design review
/// E-5).
struct SignInErrorSection: View {
    let model: SignInModel

    var body: some View {
        if let error = model.error {
            Section {
                ErrorBanner(error, context: model.signInErrorContext) { action in
                    Task { await model.recover(SignInModel.Recovery(action)) }
                }
                .accessibilityIdentifier("signIn.error")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }
}

/// Input the app rejected, with an icon and text (never colour alone).
struct SignInInputProblemRow: View {
    let problem: SignInModel.InputProblem?

    var body: some View {
        if let problem {
            Label {
                Text(verbatim: SignInInputProblemText.string(for: problem))
            } icon: {
                Image(systemName: "exclamationmark.circle")
            }
            .font(.callout)
            .foregroundStyle(StatusTint(.error))
            .accessibilityIdentifier("signIn.inputProblem")
        }
    }
}

/// The texts for ``SignInModel/InputProblem``.
enum SignInInputProblemText {
    static func string(for problem: SignInModel.InputProblem) -> String {
        switch problem {
        case .server(.empty):
            String(localized: "Enter your server's address.", table: "SignIn")
        case .server(.notHTTPS):
            // The same build accepts http to the local network (issue #344), so the text
            // says what the refusal is about: a public address (issue #423).
            String(
                localized: "Public server addresses need https://. Use http:// only for a server in your local network.",
                table: "SignIn")
        case .server(.invalid):
            String(localized: "This isn't a server address. Example: opentodo.example.com", table: "SignIn")
        case .incompleteServiceToken:
            String(localized: "Enter both the Client ID and the Client Secret.", table: "SignIn")
        case .emptyToken:
            String(localized: "Paste your OpenTodo API token.", table: "SignIn")
        case .tokenCannotSync:
            String(
                localized: "This token can't sync your tasks. Create a token with Full access in OpenTodo and paste it here.",
                table: "SignIn")
        case .unencryptedConnectionNotAllowed:
            String(localized: "Allow the unencrypted connection to sign in.", table: "SignIn")
        }
    }
}

/// An icon with a headline and an explanation that wraps at every text size.
struct SignInExplanation<Title: View, Detail: View>: View {
    let systemImage: String
    @ViewBuilder let title: () -> Title
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 6) {
                title()
                detail()
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(.accentText)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A choice button's label: name and one sentence.
struct SignInChoiceLabel<Title: View, Detail: View>: View {
    let systemImage: String
    @ViewBuilder let title: () -> Title
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                title()
                    .font(.headline)
                detail()
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

extension SignInModel.Recovery {
    /// The model's counterpart of a design system error action.
    init(_ action: ErrorAction) {
        switch action {
        case .retry: self = .retry
        case .signIn: self = .signIn
        case .useServiceToken: self = .useServiceToken
        case .signInWithAnotherAccount: self = .signInWithAnotherAccount
        case .pasteTokenAgain: self = .pasteTokenAgain
        }
    }
}

extension ErrorAction {
    /// The design system's action for a model recovery, for its button title.
    init(_ recovery: SignInModel.Recovery) {
        switch recovery {
        case .retry: self = .retry
        case .signIn: self = .signIn
        case .useServiceToken: self = .useServiceToken
        case .signInWithAnotherAccount: self = .signInWithAnotherAccount
        case .pasteTokenAgain: self = .pasteTokenAgain
        }
    }
}
