import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension View {
    /// Lets the links to other apps in this screen's notes, comments and origin open (issue
    /// #120, docs/app-links.md): allowed ones only, and after a confirmation with the full
    /// address unless the person turned that off on this device. Without it they are text.
    ///
    /// Apply it to the screen that shows them, not to the window: on iPhone a detail can be in
    /// a sheet, and the window under that sheet cannot present the confirmation.
    func opensAppLinks(_ model: AppLinksModel) -> some View {
        modifier(OpensAppLinks(model: model))
    }
}

/// The system can complete an OpenURLAction on a background queue. Use a sendable
/// callback for both results and return to the main actor only to present the fallback.
func onURLRefused(_ fallback: @escaping @MainActor () -> Void) -> @Sendable (Bool) -> Void {
    { accepted in
        guard !accepted else { return }
        Task { @MainActor in fallback() }
    }
}

private struct OpensAppLinks: ViewModifier {
    let model: AppLinksModel

    @State private var question: AppLinksModel.Question?
    /// Open was chosen. The link opens once the sheet is gone, so that a failure can be shown.
    @State private var answer: Answer?
    @State private var failure: Failure?
    @Environment(\.openURL) private var openURL

    private struct Answer {
        let question: AppLinksModel.Question
        let stopsAsking: Bool
    }

    private enum Failure {
        /// No app took the address.
        case notOpened
        /// The app was taken off the list in the meantime.
        case notAllowed
    }

    func body(content: Content) -> some View {
        content
            .environment(\.appLinks, AppLinkActions(settings: model.settings) { link in activate(link) })
            .sheet(item: $question, onDismiss: openAnswered) { question in
                AppLinkConfirmation(question: question) { stopsAsking in
                    answer = Answer(question: question, stopsAsking: stopsAsking)
                    self.question = nil
                } onCancel: {
                    self.question = nil
                }
            }
            // An app taken off the list on another device takes its question with it.
            .onChange(of: model.settings) { _, settings in
                if let question, !settings.allows(question.link) { self.question = nil }
            }
            .alert(
                Text("The Link Couldn’t Be Opened", tableName: "AppLinks"),
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                presenting: failure
            ) { _ in
                Button(role: .cancel) {
                    failure = nil
                } label: {
                    Text("OK", tableName: "AppLinks")
                }
            } message: { failure in
                switch failure {
                case .notOpened:
                    Text("No app on this device opened it. The app may not be installed.", tableName: "AppLinks")
                case .notAllowed:
                    Text(
                        "This app is not on your list. You can add it in Settings under Privacy.",
                        tableName: "AppLinks")
                }
            }
            #if os(iOS)
        // The menu bar's commands are dimmed under it (audit E-1).
        .coversWindow(while: question != nil || failure != nil)
            #endif
    }

    private func activate(_ link: AppLink) {
        Task {
            switch await model.activate(link) {
            case let .open(link): open(link)
            case let .ask(question): self.question = question
            case .refused: failure = .notAllowed
            }
        }
    }

    private func openAnswered() {
        guard let answer else { return }
        self.answer = nil
        Task {
            switch await model.confirm(answer.question, stopsAsking: answer.stopsAsking) {
            case let .open(link): open(link)
            case .ask, .refused: failure = .notAllowed
            }
        }
    }

    private func open(_ link: AppLink) {
        openURL(link.url, completion: onURLRefused { failure = .notOpened })
    }
}

/// Asks before a link hands an address to another app: the whole address, never shortened,
/// because someone else may have written the link and its text says nothing about where it
/// leads.
struct AppLinkConfirmation: View {
    let question: AppLinksModel.Question
    /// Open, with whether to stop asking for links like this on this device.
    let onOpen: (Bool) -> Void
    let onCancel: () -> Void

    @State private var stopsAsking = false
    @Environment(\.locale) private var locale

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text("Open in Another App?", tableName: "AppLinks")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        Text(
                            "Check the address before you open it. Someone else may have written this link.",
                            tableName: "AppLinks"
                        )
                        .foregroundStyle(.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Text(verbatim: question.link.address)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // An address reads from left to right in every language, and a hyphen at
                        // a line's end would look like a part of it.
                        .environment(\.layoutDirection, .leftToRight)
                        .typesettingLanguage(WholeWords.unhyphenated)
                        .accessibilityIdentifier("app-link-address")
                } header: {
                    Text("Full address", tableName: "AppLinks")
                }
                Section {
                    Toggle(isOn: $stopsAsking) {
                        Text("Don’t ask again for \(question.entry.text) links on this device", tableName: "AppLinks")
                    }
                    .accessibilityIdentifier("app-link-stop-asking")
                } footer: {
                    Text("You can change this in Settings under Privacy.", tableName: "AppLinks")
                }
            }
            .formStyle(.grouped)
            .typesettingLanguage(locale.language)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Text("Cancel", tableName: "AppLinks")
                    }
                    .accessibilityIdentifier("app-link-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onOpen(stopsAsking)
                    } label: {
                        Text("Open", tableName: "AppLinks")
                    }
                    .accessibilityIdentifier("app-link-open")
                }
            }
        }
        .accessibilityIdentifier("app-link-confirmation")
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}
