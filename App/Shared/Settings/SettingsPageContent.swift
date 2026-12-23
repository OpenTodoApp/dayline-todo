import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

#if os(iOS)
import AppIntents
#elseif os(macOS)
import AppKit
#endif

/// What every Settings page reads: the account, the sync status and the Settings model.
struct SettingsContext {
    let account: SignedInAccount?
    /// Which credential needs a new sign-in, if any (the sign-in gate's reason).
    let accountStatus: AccountStatus?
    let status: StatusModel
    let model: SettingsModel
    /// What the device keeps of the sign-in, for Copy Diagnostics (issue #387); `nil` on
    /// fixture data.
    var signInDiagnostics: (@MainActor () -> SettingsDiagnostics.SignIn)?
    /// Sign Out at the bottom of the Account page, on iPhone and Mac (design review S-2);
    /// `nil` hides it.
    var onSignOut: (@MainActor () -> Void)?
    /// Show Welcome on the About page, and the demo data on the Account page (issue #193);
    /// `nil` hides both.
    var onboarding: SettingsOnboardingActions?
}

/// The sections of one Settings page (docs/ux-concept.md §5), inside an iPhone `Form`
/// or a Mac grouped `Form`. Every row changes real behaviour or says why it can't yet
/// (``UnavailableSetting``).
struct SettingsPageContent: View {
    let page: SettingsPage
    let context: SettingsContext

    var body: some View {
        switch page {
        case .account: AccountSettings(context: context)
        case .sync: SyncSettings(context: context)
        case .planning: PlanningSettings(model: context.model)
        case .quickAdd: QuickAddSettings(offersServerRecognition: context.model.offersServerRecognition)
        case .shortcuts: ShortcutsSettings()
        case .notifications:
            ReminderSettingsSection(settings: AppReminders.shared.settings)
            // Notifications about shared tasks (issue #159).
            TeamNotificationSettingsSection(settings: AppReminders.shared.team.settings)
        case .appleWatch:
            // iPhone only (App/iOS/WatchLink); the Mac lists no such page.
            #if os(iOS)
            AppleWatchSettings()
            #else
            EmptyView()
            #endif
        case .appearance: AppearanceSettings()
        case .privacy: PrivacySettings(offersServerRecognition: context.model.offersServerRecognition)
        case .about: AboutSettings(account: context.account, onboarding: context.onboarding)
        }
    }
}

// MARK: - Account & Server

private struct AccountSettings: View {
    let context: SettingsContext

    var body: some View {
        if let account = context.account {
            Section {
                LabeledContent {
                    VStack(alignment: .trailing) {
                        Text(verbatim: account.server.displayName)
                        if account.server.usesHTTP {
                            Text("Unencrypted connection", tableName: "Settings")
                                .font(.footnote)
                                .foregroundStyle(.secondaryText)
                        }
                    }
                } label: {
                    Text("Server", tableName: "Settings")
                }
                LabeledContent {
                    account.connectionMode.text
                } label: {
                    Text("Connection", tableName: "Settings")
                }
                LabeledContent {
                    if let version = account.serverVersion {
                        Text(verbatim: version)
                    } else {
                        Text("Unknown", tableName: "Settings")
                    }
                } label: {
                    Text("Server version", tableName: "Settings")
                }
            } header: {
                Text("Server", tableName: "Settings")
            }
            Section {
                if let name = account.accountName {
                    LabeledContent {
                        // The account's picture from the server, else its initial (issue
                        // #397); the name beside it says who it is.
                        HStack(spacing: 8) {
                            OwnAvatar(name: name, diameter: 24, maximumDiameter: 40)
                            Text(verbatim: name)
                        }
                    } label: {
                        Text("Signed in as", tableName: "Settings")
                    }
                }
                LabeledContent {
                    switch context.accountStatus ?? .active {
                    case .active: Text("Signed in", tableName: "Settings")
                    case .accessExpired: Text("Cloudflare sign-in needed", tableName: "Settings")
                    case .tokenRejected: Text("New API token needed", tableName: "Settings")
                    }
                } label: {
                    Text("Status", tableName: "Settings")
                }
            } header: {
                Text("Account", tableName: "Settings")
            }
            ServerSettings()
            SharedDraftSection()
            if let onSignOut = context.onSignOut {
                Section {
                    Button(role: .destructive, action: onSignOut) {
                        Text("Sign Out…", tableName: "Settings")
                    }
                    .accessibilityIdentifier("settings-sign-out")
                } footer: {
                    // Whole words: German "Aufgaben" moves to the next line instead of
                    // breaking at the largest text size (issue #268). Verbatim, as a
                    // localized Text may carry its own language over the unhyphenated
                    // typesetting language.
                    let footer =
                        context.model.platform == .iPhone
                        ? String(
                            localized:
                                "Your tasks stay on your server. This iPhone forgets your sign-in and its copy; if changes haven't been sent yet, you're asked first.",
                            table: "Settings")
                        : String(
                            localized:
                                "Your tasks stay on your server. This device forgets your sign-in and its copy; if changes haven't been sent yet, you're asked first.",
                            table: "Settings")
                    Text(verbatim: footer)
                        .keepsWordsWhole(footer)
                }
            }
        } else if let onboarding = context.onboarding, onboarding.isDemo {
            DemoAccountSection(actions: onboarding)
        } else {
            Section {
                Text("Not signed in", tableName: "Settings")
            }
        }
    }
}

// MARK: - Sync

private struct SyncSettings: View {
    let context: SettingsContext

    @Environment(\.locale) private var locale
    /// The live account's stream (issue #159); `nil` on fixture data.
    @Environment(\.liveUpdates) private var liveUpdates
    @State private var copied = false

    private var status: RepositoryStatus? { context.status.status }

    /// Whether the live-updates stream is connected; `nil` when nothing syncs.
    private var liveUpdatesConnected: Bool? {
        guard context.model.canSyncNow, let liveUpdates else { return nil }
        return liveUpdates.isConnected
    }

    var body: some View {
        Section {
            LabeledContent {
                statusText
            } label: {
                Text("Status", tableName: "Settings")
            }
            LabeledContent {
                SettingsLastSynced(date: status?.lastSyncedAt)
            } label: {
                Text("Last synced", tableName: "Settings")
            }
            // Other devices' changes arrive within seconds while connected; otherwise the
            // app checks every 30 seconds in the foreground (issue #159).
            if let liveUpdatesConnected {
                LabeledContent {
                    liveUpdatesConnected
                        ? Text("Connected", tableName: "Settings") : Text("Not connected", tableName: "Settings")
                } label: {
                    Text("Live updates", tableName: "Settings")
                }
                .accessibilityIdentifier("settings-live-updates")
            }
            LabeledContent {
                Text(status?.pendingChangeCount ?? 0, format: .number)
            } label: {
                Text("Waiting to send", tableName: "Settings")
            }
            if let failed = status?.failedChangeCount, failed > 0 {
                LabeledContent {
                    Text(failed, format: .number)
                } label: {
                    Text("Not synced", tableName: "Settings")
                }
                Button {
                    Task { await context.status.retryFailedChanges() }
                } label: {
                    Text("Retry Failed Changes", tableName: "Settings")
                }
                .accessibilityIdentifier("settings-retry-failed")
            }
            // A sign-in error is the Account section's Status, not a second "Sign in again" (#123).
            if let error = status?.lastError, !error.requiresSignIn {
                LabeledContent {
                    Text(verbatim: ErrorPresentation(error, locale: locale).title)
                } label: {
                    Text("Last problem", tableName: "Settings")
                }
            }
            if context.model.canSyncNow {
                Button {
                    Task { await context.model.syncNow() }
                } label: {
                    if context.model.isSyncing {
                        HStack {
                            Text("Syncing…", tableName: "Settings")
                            Spacer()
                            ProgressView()
                                .controlSize(.small)
                        }
                    } else {
                        Text("Sync Now", tableName: "Settings")
                    }
                }
                .disabled(context.model.isSyncing)
                .accessibilityIdentifier("settings-sync-now")
            }
        } footer: {
            if !context.model.canSyncNow {
                Text("This is sample data; it doesn't sync with a server.", tableName: "Settings")
            }
        }

        Section {
            Button {
                Task { await copyDiagnostics() }
            } label: {
                if copied {
                    Label {
                        Text("Copied", tableName: "Settings")
                    } icon: {
                        Image(systemName: "checkmark")
                    }
                } else {
                    Text("Copy Diagnostics", tableName: "Settings")
                }
            }
            .accessibilityIdentifier("settings-copy-diagnostics")
        } header: {
            Text("Diagnostics", tableName: "Settings")
        } footer: {
            Text(
                "Versions, sync state and recent error codes, for a bug report. Never tokens, cookies, your server's address or task text.",
                tableName: "Settings")
        }
    }

    private var statusText: Text {
        guard let status else { return Text("Loading…", tableName: "Settings") }
        switch StatusBanner(status) {
        case .notSynced: return Text("Not synced", tableName: "Settings")
        case .offline: return Text("Offline", tableName: "Settings")
        case .serverUnreachable: return Text("Server unreachable", tableName: "Settings")
        // "Sign in again" is the gate's banner; Account › Status says which sign-in (#123).
        case let .needsAttention(error) where error.requiresSignIn:
            return Text("Waiting for sign-in", tableName: "Settings")
        case let .needsAttention(error): return Text(verbatim: ErrorPresentation(error, locale: locale).title)
        case nil:
            return status.pendingChangeCount > 0
                ? Text("Waiting to send", tableName: "Settings") : Text("Up to date", tableName: "Settings")
        }
    }

    private func copyDiagnostics() async {
        let text = await context.model.diagnostics(
            app: .current, account: context.account, accountStatus: context.accountStatus, status: status,
            liveUpdatesConnected: liveUpdatesConnected, signIn: context.signInDiagnostics?())
        SettingsPasteboard.copy(text)
        copied = true
        AccessibilityNotification.Announcement(String(localized: "Diagnostics copied", table: "Settings")).post()
        try? await Task.sleep(for: TransientUIDuration.acknowledgementForLaunch)
        copied = false
    }
}

/// "Last synced": the time today, else the date and time; "Not yet" before the first
/// sync.
struct SettingsLastSynced: View {
    let date: Date?

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        if let date {
            let style = Date.FormatStyle(
                date: calendar.isDateInToday(date) ? .omitted : .abbreviated,
                time: .shortened,
                locale: locale,
                calendar: calendar,
                timeZone: calendar.timeZone)
            Text(verbatim: date.formatted(style))
        } else {
            Text("Not yet", tableName: "Settings")
        }
    }
}

// MARK: - Today & Upcoming

/// The When picker's Weekend day (this device), the account's "Complete subtasks with
/// parent" (issue #148), which syncs to every device of the account, and calendar events
/// in Today and Upcoming (issue #322, this device).
private struct PlanningSettings: View {
    let model: SettingsModel

    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default
    @Environment(\.calendar) private var calendar
    @Environment(\.calendarEvents) private var calendarEvents
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    var body: some View {
        Section {
            #if os(macOS)
            Picker(selection: $weekend) {
                ForEach(WhenWeekendDay.ordered(for: calendar), id: \.self) { day in
                    Text(verbatim: day.name(in: calendar)).tag(day)
                }
            } label: {
                Text("Weekend", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-weekend")
            #else
            // An inline picker (design review S-3): the days in primary text, the chosen
            // one with the system's check, as in the system Settings.
            Picker(selection: $weekend) {
                ForEach(WhenWeekendDay.ordered(for: calendar), id: \.self) { day in
                    Text(verbatim: day.name(in: calendar))
                        .accessibilityIdentifier("settings-weekend-\(day.rawValue)")
                        .tag(day)
                }
            } label: {
                Text("Weekend", tableName: "Settings")
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .accessibilityIdentifier("settings-weekend")
            #endif
        } header: {
            #if os(iOS)
            Text("Weekend", tableName: "Settings")
            #endif
        } footer: {
            Text("“Weekend” in the When picker moves a task to this day.", tableName: "Settings")
        }

        // The web app's Settings › General › Tasks: one switch, worded as there, with no
        // helper text (upstream openspec/specs/subtasks/spec.md v1.15.0).
        Section {
            Toggle(isOn: completesSubtasks) {
                Text("Complete subtasks with parent", tableName: "Settings")
            }
            .disabled(isEncryptedSession)
            .accessibilityIdentifier("settings-complete-subtasks")
            .task { await model.followCompleteSubtasks() }
            // The account's choice still shows and applies (``EncryptedSession``).
            if isEncryptedSession {
                EncryptedSession.unsupportedChange
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .accessibilityIdentifier("settings-complete-subtasks-unavailable")
            }
        } header: {
            #if os(iOS)
            Text("Tasks", tableName: "Settings")
            #endif
        }

        // Issue #322: the calendars' events in Today and Upcoming, off until turned on.
        if let calendarEvents {
            CalendarEventsSettingsSection(model: calendarEvents)
        }
    }

    private var completesSubtasks: Binding<Bool> {
        Binding {
            model.completesSubtasksWithParent
        } set: { isOn in
            model.setCompletesSubtasksWithParent(isOn)
        }
    }
}

// MARK: - Quick Add

private struct QuickAddSettings: View {
    let offersServerRecognition: Bool
    @AppStorage(QuickAddRecognitionMode.key) private var mode = QuickAddRecognitionMode.defaultValue
    @AppStorage(QuickAddRecognitionPreference.key)
    private var recognisesWords = QuickAddRecognitionPreference.defaultValue
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Section {
            LabeledContent {
                Text("The list you're in", tableName: "Settings")
            } label: {
                // At the accessibility sizes the title stands above the value and wraps:
                // whole words, so German "Aufgaben" isn't broken (issue #268).
                if dynamicTypeSize.isAccessibilitySize {
                    let title = String(localized: "New tasks go to", table: "Settings")
                    Text(verbatim: title)
                        .keepsWordsWhole(title)
                } else {
                    UnavailableSetting.quickAddDestination.title
                }
            }
        } footer: {
            // Whole words, verbatim as in the Sign Out footer: German "Schnelleingabe"
            // and "Demnächst" move to the next line at the largest text size.
            let reason = String(
                localized:
                    "Quick Add starts in the list you're in: a project adds to it, Today and Upcoming set the day, everything else goes to the Inbox.",
                table: "Settings")
            Text(verbatim: reason)
                .keepsWordsWhole(reason)
        }
        Section {
            Toggle(isOn: $recognisesWords) {
                Text("Recognise dates, priorities and #projects", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-quick-add-recognition")
            if offersServerRecognition && recognisesWords {
                Toggle(
                    isOn: Binding(
                        get: { mode == .automatic },
                        set: { mode = $0 ? .automatic : .onDevice })
                ) {
                    Text("Use server recognition", tableName: "Settings")
                }
                .accessibilityIdentifier("settings-quick-add-server-recognition")
            }
        } footer: {
            if offersServerRecognition && recognisesWords {
                let footer = String(
                    localized: "Server recognition sends text as you type to your server. Otherwise, text stays on this device until you save.",
                    table: "Settings")
                Text(verbatim: footer)
                    .keepsWordsWhole(footer)
            } else {
                Text("On this device until you save", tableName: "Settings")
            }
        }
    }
}

// MARK: - Shortcuts & Siri

private struct ShortcutsSettings: View {
    var body: some View {
        Section {
            Label {
                Text("Add Task", tableName: "QuickAdd")
            } icon: {
                Image(systemName: "plus.circle")
            }
            Label {
                Text("New Task", tableName: "QuickAdd")
            } icon: {
                Image(systemName: "square.and.pencil")
            }
        } header: {
            Text("App Shortcuts", tableName: "Settings")
        } footer: {
            #if os(iOS)
            Text(
                "“Add Task” adds a task without opening the app; “New Task” opens Quick Add. Ask Siri, search in Spotlight or put one on the Action Button.",
                tableName: "Settings")
            #else
            Text(
                "“Add Task” adds a task without opening the app; “New Task” opens Quick Add. Find them in Spotlight and the Shortcuts app.",
                tableName: "Settings")
            #endif
        }

        // WP-50: the task intents and Spotlight.
        Section {
            Label {
                Text("Complete Task", tableName: "Intents")
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            Label {
                Text("Open Today", tableName: "Intents")
            } icon: {
                Image(systemName: "sun.max")
            }
            Label {
                Text("Open Inbox", tableName: "Intents")
            } icon: {
                Image(systemName: "tray")
            }
        } header: {
            Text("Tasks", tableName: "Intents")
        } footer: {
            Text(
                "“Complete Task” is an action in the Shortcuts app: it marks a task as done without opening the app, and its result offers Reopen. Your open tasks also appear in Spotlight: search for a title and tap it to open the task.",
                tableName: "Intents")
        }

        #if os(iOS)
        Section {
            ShortcutsLink()
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
        }
        #elseif os(macOS)
        // Quick Entry's own global shortcut (issue #309), then the Shortcuts app's route,
        // which stays.
        QuickEntryShortcutSection(model: QuickEntryController.shared.shortcut)
        // The shortcut works while Dayline is open: it can open at login (audit F-8).
        OpenAtLoginSection()
        Section {
            Text("1. In the Shortcuts app, make a shortcut with Dayline's “New Task” action.", tableName: "Settings")
            Text("2. Open the shortcut's details and choose Add Keyboard Shortcut.", tableName: "Settings")
            Text("3. Press the keys you want, for example ⌃⌥⌘N.", tableName: "Settings")
            Button {
                if let url = URL(string: "shortcuts://") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text("Open Shortcuts", tableName: "Settings")
            }
        } header: {
            Text("Or with the Shortcuts app", tableName: "Settings")
        } footer: {
            Text("The key then opens Quick Add over any app.", tableName: "Settings")
        }
        #endif
    }
}

// MARK: - Appearance

private struct StartPagePicker: View {
    @Environment(\.repository) private var repository
    @Environment(\.locale) private var locale
    @AppStorage private var stored: String
    @State private var rows: [ProjectRow] = []

    init(owner: RouteOwner) {
        _stored = AppStorage(wrappedValue: SidebarItem.today.rawValue, StartPage.key(for: owner))
    }

    private var selection: Binding<SidebarItem> {
        Binding(
            get: { StartPage.available(SidebarItem(rawValue: stored) ?? .today, in: rows) },
            set: { stored = $0.rawValue })
    }

    var body: some View {
        Section {
            Picker(selection: selection) {
                Text("Today").tag(SidebarItem.today)
                Text("Inbox").tag(SidebarItem.inbox)
                Text("Upcoming").tag(SidebarItem.upcoming)
                Text("Projects").tag(SidebarItem.projects)
                TeamText.assignedToMe.tag(SidebarItem.assigned)
                FiltersText.title.tag(SidebarItem.filters)
                ReportingText.title.tag(SidebarItem.reporting)
                CompletedText.title.tag(SidebarItem.completed)
                TrashScreen.title.tag(SidebarItem.trash)
                if !rows.isEmpty {
                    Section("Projects") {
                        ForEach(rows) { row in
                            let name = StructureNamePresentation.text(.project, row.project.name, locale: locale)
                            Text(verbatim: String(repeating: "  ", count: row.depth) + name)
                                .tag(SidebarItem.project(row.id))
                        }
                    }
                }
            } label: {
                Text("Start page", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-start-page")
        } footer: {
            Text("Applies to new windows on this device. Existing windows reopen where you left off.", tableName: "Settings")
        }
        .task {
            for await projects in repository.projects() {
                rows = ProjectsModel.hierarchy(of: projects.active)
            }
        }
    }
}

private struct AppearanceSettings: View {
    @Environment(\.routeOwner) private var owner
    @AppStorage(AccentPreference.key) private var accent = AccentColorChoice.default

    var body: some View {
        StartPagePicker(owner: owner)
        TextSizeSettings()
        Section {
            #if os(macOS)
            LabeledContent {
                HStack(spacing: 10) {
                    ForEach(AccentColorChoice.allCases) { choice in
                        AccentSwatchButton(choice: choice, isSelected: accent == choice) {
                            accent = choice
                        }
                    }
                }
            } label: {
                Text("Accent colour", tableName: "Settings")
                accent.name
            }
            #else
            ForEach(AccentColorChoice.allCases) { choice in
                SettingsChoiceRow(isSelected: accent == choice) {
                    accent = choice
                } label: {
                    Label {
                        choice.name
                    } icon: {
                        AccentSwatch(choice: choice)
                    }
                }
                .accessibilityIdentifier("settings-accent-\(choice.rawValue)")
            }
            #endif
        } header: {
            #if os(iOS)
            Text("Accent colour", tableName: "Settings")
            #endif
        } footer: {
            Text(
                "Every colour stays readable in light and dark mode and with Increase Contrast. Red, orange and green are kept for priorities, deadlines and sync status.",
                tableName: "Settings")
        }
        SidebarStyleSettings()
        FeedbackSettings()
    }
}

/// A round swatch of an accent in the current mode.
private struct AccentSwatch: View {
    let choice: AccentColorChoice

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 22

    var body: some View {
        Circle()
            .fill(choice.dynamicColor)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

#if os(macOS)
/// One accent in the Mac's row of swatches, as in System Settings › Appearance.
private struct AccentSwatchButton: View {
    let choice: AccentColorChoice
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(choice.dynamicColor)
                .frame(width: 18, height: 18)
                .overlay {
                    if isSelected {
                        Circle()
                            .fill(.onAccent)
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(3)
                .overlay {
                    Circle().strokeBorder(isSelected ? choice.dynamicColor : .clear, lineWidth: 2)
                }
                .environment(\.accentColorChoice, choice)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(choice.name)
        .accessibilityLabel(choice.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings-accent-\(choice.rawValue)")
    }
}
#endif

/// A row of a single-choice list on iPhone: the label, and a checkmark when chosen.
struct SettingsChoiceRow<Content: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: Content

    var body: some View {
        Button(action: action) {
            HStack {
                // `Color.primary`, not `.primary`: inside a button the hierarchical style
                // is the button's tint, and the row would read as a link (design review
                // S-3).
                label
                    .foregroundStyle(Color.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(.accentText)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Privacy

private struct PrivacySettings: View {
    let offersServerRecognition: Bool
    @AppStorage(QuickAddRecognitionMode.key) private var mode = QuickAddRecognitionMode.defaultValue
    @AppStorage(QuickAddRecognitionPreference.key)
    private var recognitionEnabled = QuickAddRecognitionPreference.defaultValue

    var body: some View {
        Section {
            LabeledContent {
                Text("Your server and this device", tableName: "Settings")
            } label: {
                Text("Your tasks", tableName: "Settings")
            }
            LabeledContent {
                Text("On this device", tableName: "Settings")
            } label: {
                Text("Search", tableName: "Settings")
            }
            LabeledContent {
                if offersServerRecognition && recognitionEnabled && mode == .automatic {
                    Text("Your server and this device", tableName: "Settings")
                } else {
                    Text("On this device until you save", tableName: "Settings")
                }
            } label: {
                Text("Typing in Quick Add", tableName: "Settings")
            }
            // Issue #93: the Where editor's address search goes to the server only.
            LabeledContent {
                Text("Your server and its map provider", tableName: "Settings")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Address search", tableName: "Settings")
                    Text(
                        "What you type in Where. Never Apple, never your position. Unavailable for encrypted accounts.",
                        tableName: "Settings"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-privacy-address-search")
            // Issue #93: Open in Maps hands one place to Apple Maps, only on a tap
            // (owner decision of 2026-12-10).
            LabeledContent {
                Text("Apple Maps", tableName: "Settings")
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open in Maps", tableName: "Settings")
                    Text(
                        "Only when you tap “Open in Maps” is that one place handed to Apple Maps. Address search still never uses Apple.",
                        tableName: "Settings"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings-privacy-open-in-maps")
            #if os(iOS)
            // WP-46: the position for location reminders (App/Shared/Notifications).
            LocationPrivacyRow()
            #endif
            // Issue #322: calendar events are read on this device only.
            CalendarEventsPrivacyRow()
            LabeledContent {
                Text("Only when you copy them", tableName: "Settings")
            } label: {
                Text("Diagnostics", tableName: "Settings")
            }
        } header: {
            Text("What leaves this device", tableName: "Settings")
        } footer: {
            Text(
                "Tasks sync with your server, through Cloudflare if configured. Apple handles optional tips. No analytics or tracking.",
                tableName: "Settings")
        }
        if let url = PrivacyPolicy.url {
            Section {
                Link(destination: url) {
                    Text("Privacy Policy", tableName: "Settings").foregroundStyle(.accentText)
                }
                .accessibilityIdentifier("settings-privacy-policy")
            } footer: {
                Text("Opens dayline-todo.app in your browser.", tableName: "Settings")
            }
        }
    }
}

// MARK: - About

/// Report a Problem and Suggest a Feature: each opens an issue form of the public
/// feedback tracker in the browser, with the app version, the kind of device and the
/// system version filled in (``FeedbackLinks``). The app itself sends nothing, and the
/// link holds nothing about the server, the account or the tasks.
private struct FeedbackSection: View {
    let app: SettingsDiagnostics.AppInfo

    /// An iPad says iPad (finding D-6). The app doesn't tell iPhone Duo from other iPhones;
    /// the form's list lets the reporter correct it.
    private var device: FeedbackLinks.Device {
        #if os(macOS)
        .mac
        #else
        .touchDevice(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        #endif
    }

    var body: some View {
        Section {
            if let url = FeedbackLinks.reportProblem(app: app, device: device) {
                Link(destination: url) {
                    Text("Report a Problem", tableName: "Settings").foregroundStyle(.accentText)
                }
                .accessibilityIdentifier("settings-report-problem")
            }
            if let url = FeedbackLinks.suggestFeature(device: device) {
                Link(destination: url) {
                    Text("Suggest a Feature", tableName: "Settings").foregroundStyle(.accentText)
                }
                .accessibilityIdentifier("settings-suggest-feature")
            }
        } header: {
            Text("Feedback", tableName: "Settings")
        } footer: {
            Text(
                "Opens the public feedback tracker on GitHub in your browser. Only the app version, the kind of device and the system version are filled in.",
                tableName: "Settings")
        }
    }
}

/// One third-party package under Licences. Opens its full notice: a pushed page on iPhone,
/// a sheet on the Mac, whose Settings tabs have no navigation stack.
private struct ThirdPartyNoticeRow: View {
    let notice: ThirdPartyNotice

    #if os(macOS)
    @State private var isShown = false
    #endif

    var body: some View {
        #if os(macOS)
        LabeledContent {
            Button {
                isShown = true
            } label: {
                Text("Show Licence…", tableName: "Settings")
            }
            .accessibilityLabel(
                Text(verbatim: "\(String(localized: "Show Licence…", table: "Settings")) \(notice.name)"))
            .accessibilityIdentifier("settings-licence-\(notice.name)")
        } label: {
            Text(verbatim: notice.name)
            Text(verbatim: notice.licence)
        }
        .sheet(isPresented: $isShown) {
            NavigationStack {
                ThirdPartyNoticePage(notice: notice)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                isShown = false
                            } label: {
                                Text("Done", tableName: "Settings")
                            }
                            .accessibilityIdentifier("settings-licence-done")
                        }
                    }
            }
            .frame(width: 560, height: 440)
        }
        #else
        NavigationLink {
            ThirdPartyNoticePage(notice: notice)
        } label: {
            LabeledContent {
                Text(verbatim: notice.licence)
            } label: {
                Text(verbatim: notice.name)
            }
        }
        .accessibilityIdentifier("settings-licence-\(notice.name)")
        #endif
    }
}

/// The licence text of one package, word for word. It exists in English only and is marked
/// as such, for VoiceOver.
private struct ThirdPartyNoticePage: View {
    let notice: ThirdPartyNotice

    private var text: AttributedString {
        var text = AttributedString(notice.text)
        text.languageIdentifier = "en"
        return text
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("settings-licence-text")
                .padding()
        }
        .navigationTitle(Text(verbatim: notice.name))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private struct AboutSettings: View {
    let account: SignedInAccount?
    let onboarding: SettingsOnboardingActions?

    var body: some View {
        let app = SettingsDiagnostics.AppInfo.current
        Section {
            LabeledContent {
                Text(verbatim: "\(app.version) (\(app.build))")
            } label: {
                Text("Version", tableName: "Settings")
            }
            #if DEBUG
            // Five taps reveal Labs, in Debug builds only (docs/labs-access.md).
            .revealsLabsAccess()
            #endif
            .accessibilityIdentifier("settings-app-version")
            LabeledContent {
                if let version = account?.serverVersion {
                    Text(verbatim: "OpenTodo \(version)")
                } else {
                    Text("Unknown", tableName: "Settings")
                }
            } label: {
                Text("Server version", tableName: "Settings")
            }
        }
        #if DEBUG
        // Hidden until the version row is tapped five times.
        LabsAccessSection()
        #endif
        #if os(macOS)
        // On iPhone, Help is a row of the Settings list.
        OpenHelpSection()
        #endif
        // The onboarding again (issue #193).
        if let onboarding {
            ShowWelcomeSection(actions: onboarding)
        }
        FeedbackSection(app: app)
        SupportDaylineSection()
        Section {
            ForEach(ThirdPartyNotice.all) { ThirdPartyNoticeRow(notice: $0) }
        } header: {
            Text("Licences", tableName: "Settings")
        } footer: {
            Text(
                "Dayline is a client for OpenTodo servers and part of the OpenTodo organisation on GitHub. Some of its logic is adapted from OpenTodo.",
                tableName: "Settings")
        }
    }
}
