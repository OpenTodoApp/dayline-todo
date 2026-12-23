import Accessibility
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Settings › Privacy: the apps whose links may open (issue #120, docs/app-links.md). The
/// list is the account's and syncs; whether a link asks first is this device's choice.
struct AppLinksSettingsSection: View {
    let model: AppLinksModel

    @State private var typed = ""
    @State private var isAdding = false
    @FocusState private var isFieldFocused: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            ForEach(model.settings.entries, id: \.self) { entry in
                AppLinkEntryRow(
                    entry: entry, asksFirst: asksFirst(entry), canRemove: model.settings.isEditable,
                    onRemove: { remove(entry) })
            }
            addRow
            if let problem = model.problem {
                AppLinkProblemText(problem: problem)
            }
            if !model.settings.isEditable {
                // The account's list still shows and applies (``EncryptedSession``).
                Text("Encrypted sync does not support this change yet.", tableName: "AccountUnlock")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .accessibilityIdentifier("settings-app-links-unavailable")
            }
        } header: {
            Text("Links to Other Apps", tableName: "AppLinks")
        } footer: {
            Text(
                "Links in notes, comments and task origins can open the apps you list here, after you confirm. Other links stay text. The list syncs with your account. Whether to ask is set on each device.",
                tableName: "AppLinks")
        }
    }

    private var addRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            TextField(text: $typed, prompt: fieldLabel.foregroundStyle(Color.readablePrompt)) { fieldLabel }
                .labelsHidden()
                .autocorrectionDisabled()
                #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .submitLabel(.done)
                #endif
                .focused($isFieldFocused)
                .onSubmit(add)
                .onChange(of: typed) { model.clearProblem() }
                .accessibilityIdentifier("settings-app-links-field")
            Button(action: add) {
                Text("Add", tableName: "AppLinks")
            }
            .buttonStyle(.borderless)
            .disabled(isAdding || typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("settings-app-links-add")
        }
        .disabled(!model.settings.isEditable)
    }

    private var fieldLabel: Text { Text("App scheme, such as zotero", tableName: "AppLinks") }

    private func asksFirst(_ entry: AppLinkEntry) -> Binding<Bool> {
        Binding {
            !model.settings.opensWithoutAsking(entry)
        } set: { asks in
            Task { await model.setAsksBeforeOpening(asks, for: entry) }
        }
    }

    private func add() {
        let text = typed
        guard !isAdding, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isAdding = true
        Task {
            defer { isAdding = false }
            // A refused entry stays in the field, to be corrected.
            guard await model.add(text) else {
                isFieldFocused = true
                return
            }
            if typed == text { typed = "" }
            let name = AppLinkEntry.normalised(text)
            announce(String(localized: "\(name) added", table: "AppLinks", locale: locale))
        }
    }

    private func remove(_ entry: AppLinkEntry) {
        Task {
            guard await model.remove(entry) else { return }
            announce(String(localized: "\(entry.text) removed", table: "AppLinks", locale: locale))
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

/// One app of the list: its scheme, Remove, and whether its links ask first on this device.
private struct AppLinkEntryRow: View {
    let entry: AppLinkEntry
    @Binding var asksFirst: Bool
    let canRemove: Bool
    let onRemove: () -> Void

    init(entry: AppLinkEntry, asksFirst: Binding<Bool>, canRemove: Bool, onRemove: @escaping () -> Void) {
        self.entry = entry
        _asksFirst = asksFirst
        self.canRemove = canRemove
        self.onRemove = onRemove
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text(verbatim: entry.text)
                    .font(.body.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityIdentifier("settings-app-link-\(entry.text)")
                Button(role: .destructive, action: onRemove) {
                    Label {
                        Text("Remove \(entry.text)", tableName: "AppLinks")
                    } icon: {
                        Image(systemName: "minus.circle")
                    }
                    .labelStyle(.iconOnly)
                    #if os(iOS)
                    .frame(minWidth: 44, minHeight: 44)
                    #endif
                    .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .disabled(!canRemove)
                .accessibilityIdentifier("settings-app-link-remove-\(entry.text)")
            }
            Toggle(isOn: $asksFirst) {
                Text("Ask before opening on this device", tableName: "AppLinks")
            }
            // On its own the switch does not say which app it is for.
            .accessibilityLabel(Text("Ask before opening \(entry.text) links on this device", tableName: "AppLinks"))
            .accessibilityIdentifier("settings-app-link-ask-\(entry.text)")
        }
    }
}

/// Why the last change did not happen, also announced.
private struct AppLinkProblemText: View {
    let problem: AppLinksModel.Problem
    @Environment(\.locale) private var locale

    var body: some View {
        let message = Self.message(problem, locale: locale)
        Label {
            Text(verbatim: message)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(StatusTint(.attention))
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings-app-links-problem")
        .onChange(of: problem, initial: true) {
            AccessibilityNotification.Announcement(message).post()
        }
    }

    private static func message(_ problem: AppLinksModel.Problem, locale: Locale) -> String {
        switch problem {
        case .entry(.refused):
            String(localized: "This kind of link can never open.", table: "AppLinks", locale: locale)
        case .entry(.invalid):
            String(
                localized: "Enter the app’s scheme, such as zotero or obsidian:open.", table: "AppLinks",
                locale: locale)
        case .entry(.duplicate):
            String(localized: "This app is already on the list.", table: "AppLinks", locale: locale)
        case .entry(.full):
            String(
                localized: "The list holds at most \(AppLinkSettings.maximumEntries) apps.", table: "AppLinks",
                locale: locale)
        case .notSaved:
            String(localized: "The change could not be saved. Try again.", table: "AppLinks", locale: locale)
        }
    }
}
