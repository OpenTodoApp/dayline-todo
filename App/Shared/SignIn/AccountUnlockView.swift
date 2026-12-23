import Accessibility
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Unlocks an encrypted account that is already signed in, with its passphrase or its
/// recovery key, on iPhone, iPad and Mac.
///
/// All logic lives in ``AccountUnlockModel``; this view only lays it out. Both secrets are
/// masked in privacy-sensitive fields. Failures are announced to VoiceOver and refocus
/// the field. Leaving the screen invalidates the attempt and forgets the typed text.
///
/// The host owns the model, one per presentation, and calls
/// ``AccountUnlockModel/switchAccount(to:)`` when the account to unlock changes.
struct AccountUnlockView: View {
    @Bindable var model: AccountUnlockModel
    /// The account's server or name, as the sign-in shows it. Never a secret.
    let accountName: String
    /// The Cancel button; the view has already dismissed the model.
    var onCancel: () -> Void
    /// The account is unlocked.
    var onUnlocked: () -> Void

    @FocusState private var focus: AccountUnlockModel.Method?
    @Environment(\.locale) private var locale
    /// `false` only in the screen snapshot tests (``EnvironmentValues/signInFocusesFields``).
    @Environment(\.signInFocusesFields) private var focusesFields

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent {
                        Text(verbatim: accountName)
                    } label: {
                        Text("Account", tableName: "AccountUnlock")
                    }
                    Picker(selection: method) {
                        Text("Passphrase", tableName: "AccountUnlock").tag(AccountUnlockModel.Method.passphrase)
                        Text("Recovery Key", tableName: "AccountUnlock").tag(AccountUnlockModel.Method.recoveryKey)
                    } label: {
                        Text("Unlock With", tableName: "AccountUnlock")
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("accountUnlock.method")
                } footer: {
                    Text(
                        "Encryption protects personal content. Shared projects stay unencrypted. Enter the passphrase or the recovery key you set up in the web app. Dayline doesn’t save either one.",
                        tableName: "AccountUnlock")
                }

                Section {
                    secretField
                        .privacySensitive()
                        .autocorrectionDisabled()
                        #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                        #endif
                        .disabled(model.isWorking)
                        .onSubmit(submit)
                } footer: {
                    if let failure = model.failure {
                        AccountUnlockFailureLabel(failure: failure, method: model.method)
                    }
                }

                Section {
                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if model.isWorking {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Unlocking…", tableName: "AccountUnlock")
                            } else {
                                Text("Unlock", tableName: "AccountUnlock")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("accountUnlock.unlock")
                    if model.isWorking {
                        Button(role: .cancel) {
                            model.cancel()
                        } label: {
                            Text("Stop Unlocking", tableName: "AccountUnlock")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .accessibilityIdentifier("accountUnlock.stop")
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Unlock Account", tableName: "AccountUnlock"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        model.dismiss()
                        onCancel()
                    } label: {
                        barButtonLabel(Text("Cancel", tableName: "AccountUnlock"), systemImage: "xmark")
                    }
                    .accessibilityIdentifier("accountUnlock.cancel")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 360)
        #endif
        .interactiveDismissDisabled(model.isWorking)
        .task {
            if focusesFields { focus = model.fieldToFocus }
        }
        .onChange(of: model.focusRequests) { _, _ in
            if focusesFields { focus = model.fieldToFocus }
        }
        .onChange(of: model.failure) { _, failure in
            guard let failure else { return }
            let text = AccountUnlockFailureText(failure: failure, method: model.method, locale: locale)
            AccessibilityNotification.Announcement(text.announcement).post()
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .unlocked { onUnlocked() }
        }
        .onDisappear {
            model.dismiss()
        }
    }

    @ViewBuilder private var secretField: some View {
        switch model.method {
        case .passphrase:
            SecureField(text: $model.passphrase) {
                Text("Passphrase", tableName: "AccountUnlock")
            }
            .focused($focus, equals: .passphrase)
            .accessibilityIdentifier("accountUnlock.passphrase")
        case .recoveryKey:
            SecureField(text: $model.recoveryKey) {
                Text("Recovery Key", tableName: "AccountUnlock")
            }
            .font(.body.monospaced())
            .focused($focus, equals: .recoveryKey)
            .accessibilityIdentifier("accountUnlock.recoveryKey")
        }
    }

    private var method: Binding<AccountUnlockModel.Method> {
        Binding(get: { model.method }, set: { model.choose($0) })
    }

    private func submit() {
        guard model.canSubmit else { return }
        Task { await model.submit() }
    }
}

/// The failure under the secret field, with a symbol that does not rely on colour alone.
private struct AccountUnlockFailureLabel: View {
    let failure: AccountUnlockModel.Failure
    let method: AccountUnlockModel.Method

    @Environment(\.locale) private var locale

    var body: some View {
        let text = AccountUnlockFailureText(failure: failure, method: method, locale: locale)
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: text.title)
                    .foregroundStyle(.primary)
                if let message = text.message {
                    Text(verbatim: message)
                }
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("accountUnlock.failure")
    }
}

/// The words for a failure: the design system's for connection problems, the flow's own
/// for the rest.
private struct AccountUnlockFailureText {
    var title: String
    var message: String?

    var announcement: String { [title, message].compactMap(\.self).joined(separator: " ") }

    init(failure: AccountUnlockModel.Failure, method: AccountUnlockModel.Method, locale: Locale) {
        switch failure {
        case .missingSecret:
            title =
                method == .passphrase
                ? String(localized: "Enter your passphrase.", table: "AccountUnlock", locale: locale)
                : String(localized: "Enter your recovery key.", table: "AccountUnlock", locale: locale)
        case .invalidSecret:
            title =
                method == .passphrase
                ? String(
                    localized: "That passphrase didn’t unlock this account.", table: "AccountUnlock", locale: locale)
                : String(
                    localized: "That recovery key didn’t unlock this account.", table: "AccountUnlock", locale: locale)
            message = String(localized: "Check it and try again.", table: "AccountUnlock", locale: locale)
        case .wrongAccount:
            title = String(
                localized: "The server answered for another account.", table: "AccountUnlock", locale: locale)
            message = String(
                localized: "Sign in to this account again, then unlock it.", table: "AccountUnlock", locale: locale)
        case .accountUnavailable:
            title = String(localized: "This account isn’t available.", table: "AccountUnlock", locale: locale)
            message = String(
                localized: "It may have been signed out. Close this screen and try again.", table: "AccountUnlock",
                locale: locale)
        case .encryptionChanged:
            title = String(
                localized: "Encryption changed on the server while unlocking.", table: "AccountUnlock", locale: locale)
            message = String(localized: "Try again.", table: "AccountUnlock", locale: locale)
        case .interrupted:
            title = String(localized: "Unlocking was interrupted.", table: "AccountUnlock", locale: locale)
            message = String(localized: "Try again.", table: "AccountUnlock", locale: locale)
        case let .connection(error):
            let presentation = ErrorPresentation(error, locale: locale)
            title = presentation.title
            message = presentation.message
        case .unexpected:
            title = String(localized: "Dayline couldn’t unlock this account.", table: "AccountUnlock", locale: locale)
            message = String(localized: "Try again.", table: "AccountUnlock", locale: locale)
        }
    }
}

/// Presents ``AccountUnlockView`` while the open account's encrypted session is locked
/// (issue #81). The model unlocks through the
/// account's own session (``AccountSession/makeEncryptedUnlock()``), the transport its sync
/// uses. Cancel leaves the account locked. The user can retry or sign out without
/// revealing any cached rows. A sign-out, another
/// account or a blocked session closes it and forgets the typed text.
struct EncryptedSessionUnlockHost: ViewModifier {
    let session: AccountSession?

    @State private var model: AccountUnlockModel?
    /// The account whose screen the user cancelled, until its status changes.
    @State private var declined: StoredAccount.ID?
    /// This window's claim (``EncryptedUnlockPresentation``).
    @State private var claim = UUID()

    func body(content: Content) -> some View {
        Group {
            if let session, session.gate.account != nil,
                !session.contentExposure.showsAccountContent(at: session.encryptedSessionStatus)
            {
                lockedContent(session)
            } else if let session, let prompt = session.disclosurePrompt {
                content
                    .modifier(DisclosureHost(prompt: prompt))
                    .id(ObjectIdentifier(prompt))
                    .encryptedSyncPausedBanner(session.encryptedSessionStatus, session: session)
            } else {
                content
            }
        }
        .sheet(isPresented: Binding(get: { model != nil }, set: { if !$0 { close(declining: true) } })) {
            if let model {
                AccountUnlockView(
                    model: model, accountName: session?.account?.account.server.signInText ?? "",
                    onCancel: { close(declining: true) }, onUnlocked: { close(declining: false) })
            }
        }
        .onChange(of: session?.encryptedSessionStatus, initial: true) { _, status in
            update(status)
        }
        .onChange(of: session?.account?.id) { _, _ in
            close(declining: false)
            declined = nil
            update(session?.encryptedSessionStatus)
        }
        .onDisappear { close(declining: false) }
    }

    private func lockedContent(_ session: AccountSession) -> some View {
        VStack {
            ServerSwitcher(includesCurrent: false)
            SignInAgainBanners()
            ContentUnavailableView {
                Label {
                    Text("Account Locked", tableName: "AccountUnlock")
                } icon: {
                    Image(systemName: "lock")
                }
            } description: {
                switch session.encryptedSessionStatus {
                case .locked:
                    Text("Unlock this account to see your tasks.", tableName: "AccountUnlock")
                case .transferPaused(.invalidResponse):
                    Text("Dayline could not verify the encrypted content.", tableName: "AccountUnlock")
                case .blocked:
                    Text(
                        "The account or its encryption has changed. Check your account on the server.",
                        tableName: "AccountUnlock")
                default:
                    Text("Connect to your server to verify this account.", tableName: "AccountUnlock")
                }
            } actions: {
                if session.encryptedSessionStatus == .locked {
                    Button {
                        declined = nil
                        update(session.encryptedSessionStatus)
                    } label: {
                        Text("Unlock", tableName: "AccountUnlock")
                    }
                    .accessibilityIdentifier("accountUnlock.retry")
                } else if session.encryptedSessionStatus == .verifying
                    || session.encryptedSessionStatus == .transferPaused(.invalidResponse)
                {
                    Button {
                        Task { await session.sync.refresh() }
                    } label: {
                        Text("Try Again", tableName: "AccountUnlock")
                    }
                }
                Button {
                    let gate = session.gate
                    Task { await gate.requestSignOut(counting: { await gate.unsentChangeCount?() }) }
                } label: {
                    Text("Sign Out", tableName: "AccountUnlock")
                }
            }
        }
        .accessibilityIdentifier("accountUnlock.cover")
    }

    private func update(_ status: EncryptedSessionStatus?) {
        guard status?.offersUnlock == true else {
            // Unlocked, blocked, closed or ordinary: nothing to type here any more.
            declined = nil
            close(declining: false)
            return
        }
        guard model == nil, let session, let account = session.account, declined != account.id,
            EncryptedUnlockPresentation.isAvailable(to: claim), let made = session.makeEncryptedUnlock()
        else { return }
        EncryptedUnlockPresentation.take(claim)
        model = made
    }

    private func close(declining: Bool) {
        if declining, let model { declined = model.account }
        model?.dismiss()
        model = nil
        EncryptedUnlockPresentation.release(claim)
    }
}

/// What the paused banner needs of the account's session. The blocked edit is read again
/// after every wait, so an answer for an edit that is no longer blocked is dropped.
@MainActor
protocol PausedSyncSession: AnyObject {
    var blockedEditID: UUID? { get }
    func reviewBlockedEdit(_ id: UUID) async -> BlockedEditReview?
    func discardBlockedEdit(_ review: BlockedEditReview) async -> Bool
    /// Sync starts nothing by itself while the changes offered as `id` are reviewed.
    func holdAutomaticSync(reviewing id: UUID) async -> SyncHold?
    var blockedGroupID: UUID? { get }
    func reviewBlockedGroup(_ id: UUID) async -> BlockedGroupReview?
    func discardBlockedGroup(_ review: BlockedGroupReview) async -> Bool
    func retryPausedSync() async
}

extension AccountSession: PausedSyncSession {
    func retryPausedSync() async { await sync.refresh() }
}

extension View {
    /// "Encrypted sync paused" below the account's content while `status` says so.
    func encryptedSyncPausedBanner(_ status: EncryptedSessionStatus?, session: any PausedSyncSession) -> some View {
        modifier(PausedSyncInset(status: status, session: session))
    }
}

/// A safe area inset offers its child the already measured height on a later pass.
/// Taking a fraction of that proposal again would leave just 16% of the screen.
/// Only the surrounding account window determines the limit.
private struct PausedSyncInset: ViewModifier {
    let status: EncryptedSessionStatus?
    let session: any PausedSyncSession
    @State private var availableHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                if case let .transferPaused(reason) = status {
                    EncryptedSyncPausedBanner(
                        reason: reason, session: session,
                        maximumHeight: availableHeight * EncryptedSyncPausedBanner.maximumHeightShare)
                }
            }
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                availableHeight = $0
            }
    }
}

/// Why encrypted sync paused, with Review for a blocked edit and Try Again.
///
/// As tall as its content, up to a share of the screen; beyond that it scrolls, so large
/// text leaves room for the tasks. There is one copy of the content: with one that fits and
/// one that scrolls (`ViewThatFits`), a failed review that made the banner taller switched
/// to the other copy, which knew nothing of the failure.
struct EncryptedSyncPausedBanner: View {
    /// The most the banner takes of the height it is offered.
    static let maximumHeightShare: CGFloat = 0.4

    let reason: EncryptedSessionStatus.Pause
    let session: any PausedSyncSession

    let maximumHeight: CGFloat
    /// How often Try Again was tapped: a message that asks for it has done its work then.
    @State private var retries = 0

    var body: some View {
        BannerLayout(maximumHeight: maximumHeight) {
            ScrollView {
                content
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // More of the banner is below: the indicator says so when it appears.
            .scrollIndicatorsFlash(onAppear: true)
        }
        // Behind the scroll view, not in it: it also fills the space below the last line.
        .background(.regularMaterial)
        // A container: without it, the identifier replaces those of the buttons.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("accountUnlock.paused")
    }

    private var content: some View {
        VStack {
            Text("Encrypted sync paused", tableName: "AccountUnlock").bold()
            switch reason {
            case .unconfirmedScope:
                if session.blockedEditID != nil {
                    Text("Sharing permission changed. This edit is still on this device.", tableName: "AccountUnlock")
                } else {
                    Text("Check project access before sharing these changes.", tableName: "AccountUnlock")
                }
                BlockedEditButton(session: session, retries: retries)
            case .unsupportedWrite:
                Text("Encrypted sync does not support this change yet.", tableName: "AccountUnlock")
            case .invalidContent, .invalidResponse:
                Text("Dayline could not verify the encrypted content.", tableName: "AccountUnlock")
            case .valueTooLarge:
                Text("A change is too large to sync after encryption.", tableName: "AccountUnlock")
                Text("If you edited a task, shorten its title or notes and try again.", tableName: "AccountUnlock")
                BlockedEditButton(session: session, retries: retries)
            }
            BlockedGroupButton(session: session, retries: retries)
            Button {
                retries += 1
                Task { await session.retryPausedSync() }
            } label: {
                Text("Try Again", tableName: "AccountUnlock")
                    .pausedBannerHitArea()
            }
            .accessibilityIdentifier("accountUnlock.retrySync")
        }
    }
}

/// Keep the scroll view at its natural content height until it reaches the window's limit.
private struct BannerLayout: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let wanted = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: wanted.width, height: min(wanted.height, maximumHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

extension View {
    /// Two text buttons sit one above the other in the banner: each is 44 points tall on
    /// iPhone and iPad. The Mac keeps its push buttons.
    @ViewBuilder func pausedBannerHitArea() -> some View {
        #if os(iOS)
        frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        #else
        self
        #endif
    }
}

enum BlockedEditFailure {
    case load, discard

    init(_ failure: BlockedReviewFailure) {
        switch failure {
        case .load: self = .load
        case .discard: self = .discard
        }
    }

    func message(locale: Locale) -> String {
        // The formatting locale alone doesn't select the language of the announcement.
        func message(_ key: String, table: String) -> String {
            Bundle.main.localizedString(forKey: key, value: nil, table: table, localizations: [locale.language])
        }
        return switch self {
        case .load:
            message("The edit could not be loaded. Try syncing again.", table: "AccountUnlock")
        case .discard:
            message("The edit could not be discarded. Try syncing again.", table: "AccountUnlock")
        }
    }
}

/// Only a deliberate review reveals the affected task. A different retry, account
/// or lock dismisses the dialog. Cancelling leaves the local text intact. While it is open,
/// sync starts nothing by itself (``BlockedReviewPresentation``).
private struct BlockedEditButton: View {
    let session: any PausedSyncSession
    /// How often the user tapped Try Again.
    let retries: Int
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @State private var presentation = BlockedReviewPresentation<BlockedEditReview>()

    private var source: BlockedReviewPresentation<BlockedEditReview>.Source {
        let session = session
        return .init(
            offered: { session.blockedEditID },
            hold: { await session.holdAutomaticSync(reviewing: $0) },
            load: { await session.reviewBlockedEdit($0) },
            discard: { await session.discardBlockedEdit($0) })
    }

    private func announce(_ failure: BlockedReviewFailure?) {
        guard let failure else { return }
        AccessibilityNotification.Announcement(BlockedEditFailure(failure).message(locale: locale)).post()
    }

    var body: some View {
        VStack {
            // Above the button: the message then starts where the button was tapped, also
            // where large text makes the banner scroll.
            if let failure = presentation.failure {
                Text(verbatim: BlockedEditFailure(failure).message(locale: locale))
                    .accessibilityIdentifier("accountUnlock.editFailure")
            }
            if let id = session.blockedEditID {
                Button {
                    Task { announce(await presentation.open(id, from: source)) }
                } label: {
                    Text("Review Unsynced Edit", tableName: "AccountUnlock")
                        .pausedBannerHitArea()
                }
                .disabled(presentation.isBusy)
                .accessibilityIdentifier("accountUnlock.reviewEdit")
            }
        }
        .onChange(of: session.blockedEditID) { _, id in presentation.offerChanged(to: id) }
        .onChange(of: retries) { presentation.clearFailure() }
        .onChange(of: phase) { _, phase in
            if phase == .background { presentation.close() }
        }
        .onDisappear { presentation.close() }
        .sheet(
            item: Binding(
                get: { presentation.review },
                set: { if $0 == nil { presentation.close() } })
        ) { edit in
            VStack(alignment: .leading, spacing: 16) {
                Group {
                    if edit.isTitle {
                        Text("Discard this title change?", tableName: "AccountUnlock")
                    } else {
                        Text("Discard this change to the notes?", tableName: "AccountUnlock")
                    }
                }
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if edit.isRevokedShared { sharedWarning }
                        Text(
                            "Dayline will restore the last synced value. This cannot be undone.",
                            tableName: "AccountUnlock")
                        if !edit.isTitle {
                            Text(verbatim: edit.title).bold()
                        }
                        Text("Unsynced text", tableName: "AccountUnlock")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        BlockedReviewCopy(identifier: "blockedEdit", text: { edit.text }) {
                            Text("Copy Text", tableName: "Settings")
                        }
                        BlockedReviewText(text: edit.text)
                    }
                    .privacySensitive()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions(edit) }
                    VStack { actions(edit) }
                }
            }
            .padding()
            .multilineTextAlignment(.leading)
            #if os(macOS)
            .frame(width: 420, height: 380)
            #endif
        }
    }

    private var sharedWarning: some View {
        Text(
            "Discarding this edit only changes the local copy. It won’t remove any version already shared.",
            tableName: "AccountUnlock")
    }

    @ViewBuilder private func actions(_ edit: BlockedEditReview) -> some View {
        Button(role: .cancel) {
            presentation.close()
        } label: {
            Text("Cancel", tableName: "AccountUnlock")
        }
        .keyboardShortcut(.cancelAction)
        Button(role: .destructive) {
            Task { announce(await presentation.discard(edit, from: source)) }
        } label: {
            Text("Discard Edit", tableName: "AccountUnlock")
        }
        .accessibilityIdentifier("accountUnlock.discardEdit")
    }
}

extension View {
    /// Asks over this view whether a task may go to the members of a shared project. For a sheet
    /// that saves tasks while it is open: its window can't ask under it, and the save would wait
    /// for an answer nobody can give.
    @ViewBuilder
    func asksBeforeSharingTasks(_ prompt: SharedDisclosurePrompt?) -> some View {
        if let prompt { modifier(DisclosureHost(prompt: prompt)) } else { self }
    }
}

extension EnvironmentValues {
    @Entry fileprivate var disclosurePresenter: UUID?
}

/// Register only visible, unlocked windows. A dismissed sheet never grants permission.
private struct DisclosureHost: ViewModifier {
    let prompt: SharedDisclosurePrompt
    @State private var window = UUID()
    @Environment(\.disclosurePresenter) private var parent
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let shown = prompt.presentation(in: window)
        content
            .environment(\.disclosurePresenter, window)
            .onChange(of: phase, initial: true) { _, phase in
                if phase == .active { prompt.attach(window, covering: parent) }
                if phase == .background { prompt.detach(window) }
            }
            .onDisappear { prompt.detach(window) }
            .sheet(
                item: Binding(
                    get: { shown },
                    set: { value in
                        if value == nil, let shown { prompt.answer(shown, confirmed: false) }
                    })
            ) { request in
                NavigationStack {
                    Form {
                        Section {
                            if request.projectChange == nil {
                                LabeledContent {
                                    Text(verbatim: request.title).privacySensitive()
                                } label: {
                                    if request.section != nil {
                                        Text("Section", tableName: "TaskDetail")
                                    } else {
                                        Text("Task", tableName: "AccountUnlock")
                                    }
                                }
                            }
                            if let source = request.leavesProject {
                                LabeledContent {
                                    Text(verbatim: source).privacySensitive()
                                } label: {
                                    Text("Previous shared project", tableName: "AccountUnlock")
                                }
                                .accessibilityIdentifier("accountDisclosure.previousProject")
                            }
                            LabeledContent {
                                Text(verbatim: request.project).privacySensitive()
                            } label: {
                                Text("Shared project", tableName: "AccountUnlock")
                            }
                            if request.isTextEdit || request.isCreation {
                                DisclosureDetails(request: request)
                                if let notes = request.editedNotes, !notes.isEmpty {
                                    Text(verbatim: notes).privacySensitive()
                                } else if request.clearsNotes {
                                    LabeledContent {
                                        Text("None", tableName: "TaskDetail")
                                    } label: {
                                        Text("Notes")
                                    }
                                }
                                if let completed = request.completion {
                                    if completed {
                                        Text("Complete Task", tableName: "Intents")
                                    } else {
                                        Text("Reopen", tableName: "Intents")
                                    }
                                }
                                if let occurrence = request.occurrence {
                                    DisclosureOccurrenceAction(action: occurrence.action)
                                }
                                if let priority = request.priority {
                                    TaskDetailPriorityText.name(priority).privacySensitive()
                                }
                                if request.changesDate {
                                    LabeledContent {
                                        if let due = request.due {
                                            let parts = [
                                                due.date.description, due.time?.description, due.timeZoneIdentifier,
                                            ]
                                            Text(verbatim: parts.compactMap { $0 }.joined(separator: " "))
                                                .privacySensitive()
                                        } else {
                                            Text("No Date", tableName: "TaskDetail")
                                        }
                                    } label: {
                                        Text("Date", tableName: "TaskDetail")
                                    }
                                }
                                if let repetition = request.repetition {
                                    DisclosureRepetition(repetition: repetition)
                                }
                            }
                            if request.section == nil,
                                request.count > 1 || (!request.isTextEdit && !request.isCreation)
                            {
                                LabeledContent {
                                    Text(request.count, format: .number)
                                } label: {
                                    Text("Tasks including subtasks", tableName: "AccountUnlock")
                                }
                            }
                        }
                        Section {
                            switch request.comment?.action {
                            case .add?, .restore?:
                                Text(
                                    "Project members and the server can read this comment without end-to-end encryption.",
                                    tableName: "AccountUnlock")
                            case .delete?:
                                Text("The comment is deleted for every project member.", tableName: "AccountUnlock")
                            case nil where request.section != nil:
                                if let section = request.section { DisclosureSectionEffect(section: section) }
                            case nil where request.projectChange != nil:
                                if let change = request.projectChange { DisclosureProjectEffect(change: change) }
                            case nil where request.isDeletion:
                                Text("The task is deleted for every project member.", tableName: "AccountUnlock")
                            case nil where request.placement != nil:
                                Text(
                                    "The task gets a new place in the project for every project member.",
                                    tableName: "AccountUnlock")
                            case nil:
                                Text(
                                    "Project members and the server can read these tasks and their notes without end-to-end encryption.",
                                    tableName: "AccountUnlock")
                            }
                            if request.leavesProject != nil {
                                Text(
                                    "Once the server has accepted the tasks in the new project, Dayline deletes them from the previous project for all its members. Comments, reminders and locations are not moved.",
                                    tableName: "AccountUnlock")
                            }
                            if request.changesSeries {
                                Text(
                                    "This changes the whole repeating task, not just one date.",
                                    tableName: "AccountUnlock"
                                )
                                .accessibilityIdentifier("accountDisclosure.series")
                            }
                            if let occurrence = request.occurrence {
                                DisclosureOccurrenceEffect(occurrence: occurrence)
                            }
                            if request.trashesPrivateCopy && request.count > 1 {
                                Text(
                                    "Restoring the shared task and its subtasks moves all their private copies to Trash.",
                                    tableName: "AccountUnlock")
                            } else if request.trashesPrivateCopy {
                                Text(
                                    "Restoring the shared task moves your private copy to Trash.",
                                    tableName: "AccountUnlock")
                            }
                            Button(role: .destructive) {
                                prompt.answer(request, confirmed: true)
                            } label: {
                                if let comment = request.comment {
                                    switch comment.action {
                                    case .add: Text("Add Comment", tableName: "TaskDetail")
                                    case .delete: Text("Delete Comment", tableName: "TaskDetail")
                                    case .restore: Text("Restore", tableName: "Trash")
                                    }
                                } else if let section = request.section {
                                    switch section.action {
                                    case .create: Text("Create and Share", tableName: "AccountUnlock")
                                    case .rename, .reorder: Text("Share Changes", tableName: "AccountUnlock")
                                    case .delete: Text("Delete", tableName: "TaskTrees")
                                    case .restore: Text("Restore", tableName: "Trash")
                                    }
                                } else if let change = request.projectChange {
                                    switch change.action {
                                    case .edit, .reorder: Text("Share Changes", tableName: "AccountUnlock")
                                    case .archive, .restore: DisclosureProjectAction(action: change.action)
                                    }
                                } else if request.isDeletion {
                                    Text("Delete", tableName: "TaskTrees")
                                } else if request.isRestoration {
                                    Text("Restore", tableName: "Trash")
                                } else if request.isCreation {
                                    Text("Create and Share", tableName: "AccountUnlock")
                                } else if request.isTextEdit {
                                    Text("Share Changes", tableName: "AccountUnlock")
                                } else {
                                    Text("Move and Share", tableName: "AccountUnlock")
                                }
                            }
                            .accessibilityIdentifier("accountDisclosure.confirm")
                        }
                    }
                    .formStyle(.grouped)
                    .navigationTitle(title(of: request))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(role: .cancel) {
                                prompt.answer(request, confirmed: false)
                            } label: {
                                Text("Cancel", tableName: "AccountUnlock")
                            }
                        }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 360)
                #endif
                .onDisappear { prompt.answer(request, confirmed: false) }
            }
    }

    private func title(of request: SharedDisclosurePrompt.Presentation) -> Text {
        if request.section?.action == .delete {
            return Text("Delete shared section?", tableName: "AccountUnlock")
        }
        if request.isDeletion { return Text("Delete shared task?", tableName: "AccountUnlock") }
        if request.isTextEdit { return Text("Share changes?", tableName: "AccountUnlock") }
        return Text("Share tasks?", tableName: "AccountUnlock")
    }
}

/// The repeat rule a shared change sends, or the one its series keeps, in the words of the
/// Repeat chip.
private struct DisclosureRepetition: View {
    let repetition: SharedDisclosurePrompt.Repetition

    @Environment(\.locale) private var locale

    var body: some View {
        LabeledContent {
            switch repetition {
            case .rule(let rule):
                Text(verbatim: RepeatWords.text(ofStored: rule, locale: locale)).privacySensitive()
            case .never:
                Text("Never", tableName: "Repeat")
            }
        } label: {
            Text("Repeat", tableName: "Repeat")
        }
        .accessibilityIdentifier("accountDisclosure.repeat")
    }
}

/// What happens to one date of a shared repeating task, in the words of the button that asked for it.
private struct DisclosureOccurrenceAction: View {
    let action: SharedDisclosurePrompt.Occurrence.Action

    var body: some View {
        Group {
            switch action {
            case .complete: Text("Complete Task", tableName: "Intents")
            case .skip: Text("Skip Occurrence")
            case .undo: Text("Undo")
            }
        }
        .accessibilityIdentifier("accountDisclosure.occurrence")
    }
}

/// What the server or the undo does with the rest of the series, for every member.
private struct DisclosureOccurrenceEffect: View {
    let occurrence: SharedDisclosurePrompt.Occurrence

    var body: some View {
        switch occurrence.action {
        case .complete:
            Text(
                "This completes only the date shown. The server then moves the task to its next date for all project members, or ends it if this was the last one.",
                tableName: "AccountUnlock")
        case .skip:
            Text(
                "This skips only the date shown. The server then moves the task to its next date for all project members.",
                tableName: "AccountUnlock")
        case .undo:
            Text(
                "This takes back the last change for all project members. The task returns to the date shown.",
                tableName: "AccountUnlock")
        }
        if occurrence.passesOn {
            Text("The server can also assign the task to another member.", tableName: "AccountUnlock")
        }
    }
}

/// The parent a shared task had when that changes, and the section it goes to or a new order in the
/// section it stays in. Which tasks it ends up between is not shown: that depends on the order of
/// the list it was moved in.
private struct DisclosurePlacement: View {
    let placement: SharedDisclosurePrompt.Placement

    var body: some View {
        if placement.changesParent {
            LabeledContent {
                if let parent = placement.previousParent {
                    Text(verbatim: parent).privacySensitive()
                } else {
                    Text("None", tableName: "TaskDetail")
                }
            } label: {
                Text("Previous parent task", tableName: "AccountUnlock")
            }
            .accessibilityIdentifier("accountDisclosure.previousParent")
        }
        if placement.isReorder {
            Text("Reorder", tableName: "Ordering")
                .accessibilityIdentifier("accountDisclosure.reorder")
        }
        LabeledContent {
            if let section = placement.section {
                Text(verbatim: section).privacySensitive()
            } else {
                Text("No Section", tableName: "TaskDetail")
            }
        } label: {
            Text("Section", tableName: "TaskDetail")
        }
        .accessibilityIdentifier("accountDisclosure.section")
    }
}

/// What happens to a section of a shared project: its name before, all sections in their new order,
/// or the tasks that leave it or go back into it.
private struct DisclosureSectionChange: View {
    let section: SharedDisclosurePrompt.SectionChange

    var body: some View {
        Group {
            switch section.action {
            case .create: Text("Add Section", tableName: "Structure")
            case .rename: Text("Rename Section", tableName: "Structure")
            case .reorder: Text("Reorder", tableName: "Ordering")
            case .delete: Text("Delete Section", tableName: "Structure")
            case .restore: Text("Restore", tableName: "Trash")
            }
        }
        .accessibilityIdentifier("accountDisclosure.sectionAction")
        if let name = section.previousName {
            LabeledContent {
                if name.isEmpty {
                    Text("None", tableName: "TaskDetail")
                } else {
                    Text(verbatim: name).privacySensitive()
                }
            } label: {
                Text("Previous name", tableName: "AccountUnlock")
            }
            .accessibilityIdentifier("accountDisclosure.previousName")
        }
        if !section.order.isEmpty {
            LabeledContent {
                Text(verbatim: section.order.joined(separator: "\n")).privacySensitive()
            } label: {
                Text("Sections", tableName: "Structure")
            }
            .accessibilityIdentifier("accountDisclosure.sectionOrder")
        }
        if !section.tasks.isEmpty {
            LabeledContent {
                Text(verbatim: section.tasks.joined(separator: "\n")).privacySensitive()
            } label: {
                Text("Tasks", tableName: "Intents")
            }
            .accessibilityIdentifier("accountDisclosure.sectionTasks")
        }
    }
}

/// What a change of a section means for the members of its project.
private struct DisclosureSectionEffect: View {
    let section: SharedDisclosurePrompt.SectionChange

    var body: some View {
        switch section.action {
        case .create, .rename, .restore:
            Text(
                "Project members and the server can read this section’s name without end-to-end encryption.",
                tableName: "AccountUnlock")
            if section.action == .restore, !section.tasks.isEmpty {
                Text("These tasks go back into the section for every project member.", tableName: "AccountUnlock")
            }
        case .reorder:
            Text("The sections get a new order for every project member.", tableName: "AccountUnlock")
        case .delete:
            Text("The section is deleted for every project member.", tableName: "AccountUnlock")
            if !section.tasks.isEmpty {
                Text("Its open tasks stay in the project, under No section.", tableName: "Structure")
            }
        }
    }
}

/// What a shared change sends besides the task's title, notes, date, rule and priority: the parent of
/// a new, deleted, restored or placed subtask, the task's new place, the planning fields, labels,
/// location, duration and assignee, a comment, or a change of a section or of the project itself.
private struct DisclosureDetails: View {
    let request: SharedDisclosurePrompt.Presentation

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        if let parent = request.parent {
            LabeledContent {
                Text(verbatim: parent).privacySensitive()
            } label: {
                Text("Parent task", tableName: "AccountUnlock")
            }
        } else if request.leavesParent {
            LabeledContent {
                Text("None", tableName: "TaskDetail")
            } label: {
                Text("Parent task", tableName: "AccountUnlock")
            }
        }
        if let placement = request.placement { DisclosurePlacement(placement: placement) }
        if let section = request.section { DisclosureSectionChange(section: section) }
        if let change = request.projectChange { DisclosureProjectChange(change: change) }
        if let comment = request.comment {
            Text(verbatim: comment.body).privacySensitive()
            if !comment.mentions.isEmpty {
                LabeledContent {
                    Text(verbatim: comment.mentions.joined(separator: ", ")).privacySensitive()
                } label: {
                    Text("Mentions", tableName: "AccountUnlock")
                }
            }
        }
        ForEach(request.details, id: \.self) { item in
            LabeledContent {
                Text(
                    verbatim: RefusedChangePresentation.text(
                        of: item.value, now: Date(), calendar: calendar, locale: locale)
                )
                .privacySensitive()
            } label: {
                Text(verbatim: RefusedChangePresentation.title(of: item.field, locale: locale))
            }
        }
        if request.changesEstimate {
            LabeledContent {
                if let minutes = request.estimate {
                    Text(verbatim: DayTimelineText(locale: locale, calendar: calendar).length(minutes: minutes))
                        .privacySensitive()
                } else {
                    Text("None", tableName: "Timeline")
                }
            } label: {
                Text("Duration", tableName: "Timeline")
            }
        }
        if let assignee = request.assignee {
            LabeledContent {
                TeamText.name(of: assignee).privacySensitive()
            } label: {
                TeamText.assignee
            }
        }
    }
}

/// One unlock screen at a time, whichever window shows it first (each Mac window has its
/// own gate).
@MainActor
private enum EncryptedUnlockPresentation {
    private static var holder: UUID?

    static func isAvailable(to id: UUID) -> Bool { holder == nil || holder == id }

    static func take(_ id: UUID) { holder = id }

    static func release(_ id: UUID) {
        if holder == id { holder = nil }
    }
}

#Preview("Passphrase") {
    AccountUnlockView(
        model: AccountUnlockModel(
            account: .init(rawValue: "preview-account"),
            prepare: { _, _ in
                try await Task.sleep(for: .seconds(1))
                return {}
            }),
        accountName: "opentodo.example.com", onCancel: {}, onUnlocked: {})
}

#Preview("Wrong passphrase") {
    let model = AccountUnlockModel(
        account: .init(rawValue: "preview-account"),
        prepare: { _, _ in throw AccountUnlockModel.Failure.invalidSecret })
    model.passphrase = "not-a-real-passphrase"
    return AccountUnlockView(model: model, accountName: "opentodo.example.com", onCancel: {}, onUnlocked: {})
        .task { await model.submit() }
}

#Preview("Recovery key, offline") {
    let model = AccountUnlockModel(
        account: .init(rawValue: "preview-account"),
        prepare: { _, _ in throw AppError.offline })
    model.choose(.recoveryKey)
    model.recoveryKey = "AAAA-BBBB-CCCC"
    return AccountUnlockView(model: model, accountName: "opentodo.example.com", onCancel: {}, onUnlocked: {})
        .task { await model.submit() }
}
