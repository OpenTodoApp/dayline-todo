import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// The Repeat editor (issue #312), the same in the iPhone task detail, the Mac inspector and
// Quick Add: a menu with the web app's presets (built from the due date, today without one),
// Custom… for any rule, and Stop Repeating; Custom… opens ``RepeatCustomEditor``. The rule is
// written as upstream v1.15.0 writes it (``Command/setRepeat(_:to:today:id:)``,
// ``QuickAddModel/setRepeat(_:)``); the texts are in App/Shared/Repeat/Repeat.xcstrings.

extension RepeatWords {
    /// The words in the app's language, from the `Repeat` table. The rule words are
    /// looked up by key (``RepeatWords/key``), so their catalog entries are marked as
    /// manually managed; `RepeatChoicesTests` (Linux) checks them in English and German.
    func localizedText(locale: Locale) -> String {
        text(locale: locale) { key in
            Bundle(for: BundleToken.self).localizedString(forKey: key, value: nil, table: RepeatStrings.table)
        }
    }
}

extension RepeatChoices {
    /// What the row or chip says: the rule in words, the stored rule when this client
    /// cannot read it (as the web app shows it), or "Never".
    func valueText(locale: Locale) -> Text {
        if let words { return Text(verbatim: words.localizedText(locale: locale)) }
        if let stored { return Text(verbatim: stored) }
        return Text("Never", tableName: "Repeat")
    }
}

/// The items of a Repeat menu: the presets (the current one checked), Custom… (checked
/// for a rule no preset is) and, while the task repeats, Stop Repeating.
struct RepeatMenuItems: View {
    let choices: RepeatChoices
    /// `false` where no rule can be chosen (``EncryptedSession``): the menu says so instead
    /// of the presets and Custom…, and keeps Stop Repeating.
    var allowsRules = true
    /// A preset's rule, or `nil` for Stop Repeating.
    let onChoose: (RepeatRule?) -> Void
    let onCustom: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        if allowsRules {
            rules
        } else {
            EncryptedSession.unsupportedChange
        }
        if choices.stored != nil {
            Divider()
            Button(role: .destructive) {
                onChoose(nil)
            } label: {
                Text("Stop Repeating", tableName: "Repeat")
            }
            .accessibilityIdentifier("repeat-stop")
        }
    }

    @ViewBuilder
    private var rules: some View {
        ForEach(choices.choices) { choice in
            Button {
                onChoose(choice.rule)
            } label: {
                let words = choice.words.localizedText(locale: locale)
                if choices.current == choice.preset {
                    Label(words, systemImage: "checkmark")
                } else {
                    Text(verbatim: words)
                }
            }
            .accessibilityIdentifier("repeat-preset-\(choice.preset.rawValue)")
        }
        Button {
            onCustom()
        } label: {
            if choices.isCustom {
                Label {
                    Text("Custom…", tableName: "Repeat")
                } icon: {
                    Image(systemName: "checkmark")
                }
            } else {
                Text("Custom…", tableName: "Repeat")
            }
        }
        .accessibilityIdentifier("repeat-custom")
    }
}

/// Custom…: a rule typed in upstream's grammar (English on every device, as in the web
/// app), read back in words while typing, or "Not a rule I understand". Done saves it.
struct RepeatCustomEditor: View {
    let onDone: (RepeatRule) -> Void
    let onCancel: () -> Void

    @State private var text: String
    @Environment(\.locale) private var locale

    /// - Parameter initial: The current rule, to edit; `nil` starts empty.
    init(initial: String?, onDone: @escaping (RepeatRule) -> Void, onCancel: @escaping () -> Void) {
        _text = State(initialValue: initial ?? "")
        self.onDone = onDone
        self.onCancel = onCancel
    }

    private var rule: RepeatRule? { RepeatRule.parse(text) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $text, prompt: Text("every 2 weeks on monday", tableName: "Repeat")) {
                        Text("Rule", tableName: "Repeat")
                    }
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .onSubmit(done)
                    .accessibilityIdentifier("repeat-custom-rule")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let rule {
                            Text(verbatim: RepeatWords(rule: rule).localizedText(locale: locale))
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("repeat-custom-words")
                        } else if !text.allSatisfy(\.isWhitespace) {
                            Text("Not a rule I understand", tableName: "Repeat")
                                .foregroundStyle(StatusTint(.error))
                                .accessibilityIdentifier("repeat-custom-error")
                        }
                        Text(
                            "Rules are written in English, as in the web app: every day, every 2 weeks on monday, every 15th, every last friday, every 3 days after completion, every week for 10 times.",
                            tableName: "Repeat")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Custom Repeat", tableName: "Repeat"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Text("Cancel", tableName: "Repeat")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Done", tableName: "Repeat"), action: done)
                    .disabled(rule == nil)
                    .accessibilityIdentifier("repeat-custom-done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 260)
        #endif
    }

    private func done() {
        guard let rule else { return }
        onDone(rule)
    }
}
