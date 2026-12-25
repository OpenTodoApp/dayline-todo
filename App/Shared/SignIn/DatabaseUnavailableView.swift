import Accessibility
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI

/// The full-screen state while the signed-in account's database cannot be used (issue
/// #28): it could not be opened, could not be brought to this version, or was written by a
/// newer version of the app. Shown instead of the account's content, so a database that did
/// not open never looks like an empty account.
///
/// The words are the design system's (``ErrorPresentation``): what is wrong, that the user
/// is still signed in and nothing was deleted, and the unsent changes when the database
/// itself reported them. The only action is Retry, which opens the same database again;
/// nothing here deletes or resets it.
struct DatabaseUnavailableView: View {
    let unavailable: DatabaseUnavailable
    /// `true` while a try runs: Retry waits for it.
    let isRetrying: Bool
    let onRetry: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = ErrorPresentation(unavailable, locale: locale)
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.symbolName)
        } description: {
            VStack(spacing: 8) {
                if let message = presentation.message {
                    Text(verbatim: message)
                }
                ForEach(presentation.details, id: \.self) { detail in
                    Text(verbatim: detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
            }
        } actions: {
            Button(action: onRetry) {
                Text(ErrorAction.retry.title(locale: locale)).onAccentLabel()
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRetrying)
            .accessibilityIdentifier("databaseUnavailable.retry")
        }
        // Below "Sign in again", and at the largest text sizes.
        .scrollsWhenTooTall()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("databaseUnavailable")
        .onAppear {
            AccessibilityNotification.Announcement(presentation.title).post()
        }
    }
}

/// The state of a window while the signed-in account's database is being opened, at launch
/// and after a sign-in. Usually a few frames, so it stays empty first; a migration of a
/// large database can take longer and then says what the app is doing.
struct DatabaseOpeningView: View {
    @State private var showsProgress = false

    var body: some View {
        ZStack {
            if showsProgress {
                ProgressView {
                    Text("Opening your tasks…", tableName: "SignIn")
                }
                .multilineTextAlignment(.center)
                .padding()
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("databaseOpening")
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            withAnimation { showsProgress = true }
        }
    }
}

extension View {
    /// Takes what the system opened the app with (a tapped widget, a task picked in
    /// Spotlight) while the account's content, which takes it otherwise (`RootView`), is not
    /// on screen. The request waits for the content.
    func takesLaunchRequests() -> some View {
        opensSpotlightResults()
            .onOpenURL { url in _ = AppExtensionLink.open(url) }
            #if os(macOS)
            .handlesExternalEvents(preferring: [ExtensionLink.scheme], allowing: ["*"])
            #endif
    }
}

#if DEBUG
#Preview("Opening the database") {
    DatabaseOpeningView()
}

#Preview("Database can't be opened") {
    DatabaseUnavailableView(unavailable: DatabaseUnavailable(.openFailed), isRetrying: false, onRetry: {})
}

#Preview("Migration failed, 3 unsent changes") {
    DatabaseUnavailableView(
        unavailable: DatabaseUnavailable(.migrationFailed, unsentChangeCount: 3), isRetrying: false, onRetry: {})
}

#Preview("Newer version, German") {
    DatabaseUnavailableView(unavailable: DatabaseUnavailable(.newerSchema), isRetrying: false, onRetry: {})
        .environment(\.locale, Locale(identifier: "de_DE"))
}
#endif
