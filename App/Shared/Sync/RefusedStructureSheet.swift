import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the server refused of a project, a section or a label (issue #26; docs/design.md,
/// "States every screen must handle" › Conflict): the item, why, the name and colour the
/// user entered, and what they can do with them. Opened from the notice above the lists.
///
/// The lists already show the server's version and nothing is sent again by itself. The
/// name can be copied; it can be entered again only while the user's current role allows
/// the change (``StructureModel/canCorrect(_:)``), as a new change. Cancel keeps the
/// notice.
///
/// The words come from ``RefusedStructurePresentation`` (tested on Linux in English and
/// German); the names are shown verbatim, an end-to-end encrypted one as its placeholder.
/// When the item's name is encrypted, no name can be entered over it here: the sheet says
/// why in place of the correction (issue #32).
struct RefusedStructureSheet: View {
    let status: StatusModel
    let change: RefusedStructureChange
    let onClose: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.serverAccounts) private var accounts
    @State private var name: String
    /// The change's project when the sheet opened: after a server restore another owner's can have the
    /// ID, and the name isn't for that one (issue #81).
    @State private var shown: ShownProject?
    @State private var failure: StructureFailure?
    @State private var isWorking = false

    init(status: StatusModel, change: RefusedStructureChange, onClose: @escaping () -> Void) {
        self.status = status
        self.change = change
        self.onClose = onClose
        // An encrypted name never becomes editable text (issue #32).
        _name = State(initialValue: change.name.flatMap { EncryptedValue.isEncrypted($0) ? nil : $0 } ?? "")
        _shown = State(initialValue: change.projectID.flatMap { status.structure?.shown($0) })
    }

    private var isCurrent: Bool { status.refusedStructureChanges.contains(change) }

    var body: some View {
        if isCurrent {
            // Issue #81: a change entered again for a shared project or its section asks here.
            content.asksBeforeSharingTasks(accounts?.session?.disclosurePrompt)
        }
    }

    private var content: some View {
        let canCorrect = status.structure?.canCorrect(change) ?? false
        let presentation = RefusedStructurePresentation(
            change, canCorrect: canCorrect, protectsName: status.structure?.protectsName(change) ?? false,
            locale: locale)
        return NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: presentation.title)
                            .font(.headline)
                        Text(verbatim: presentation.reason)
                        Text(verbatim: presentation.explanation)
                            .foregroundStyle(.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }

                Section {
                    if change.name == nil, change.color == nil {
                        Text(verbatim: presentation.noValueText)
                            .foregroundStyle(.secondaryText)
                    }
                    if let entered = presentation.enteredName {
                        row(presentation.nameTitle, entered)
                            .accessibilityIdentifier("refused-structure-name")
                        if presentation.canCopyName, let name = change.name {
                            Button {
                                if isCurrent { SettingsPasteboard.copy(name) }
                            } label: {
                                Text(verbatim: presentation.copyTitle)
                            }
                            .accessibilityIdentifier("refused-structure-copy")
                        }
                    }
                    if let color = change.color {
                        row(presentation.colorTitle, StructureText.colorName(color))
                    }
                } header: {
                    Text(verbatim: presentation.rowsTitle)
                }

                if canCorrect {
                    Section {
                        if change.name != nil {
                            TextField(presentation.nameTitle, text: $name)
                                .accessibilityIdentifier("refused-structure-field")
                        }
                        if let failure, failure != .declined {
                            Text(verbatim: StructureText.failure(failure))
                                .foregroundStyle(StatusTint(.attention))
                        }
                        Button(action: save) {
                            Text(verbatim: presentation.saveTitle)
                        }
                        .disabled(isWorking)
                        .accessibilityIdentifier("refused-structure-save")
                    } header: {
                        Text(verbatim: presentation.correctTitle)
                    } footer: {
                        Text(verbatim: presentation.correctFooter)
                    }
                } else if let encrypted = presentation.encryptedNameText {
                    Section {
                        Label {
                            Text(verbatim: encrypted)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "lock")
                        }
                        .foregroundStyle(.secondaryText)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("refused-structure-encrypted")
                    }
                } else if let notAllowed = presentation.notAllowedText {
                    Section {
                        Text(verbatim: notAllowed)
                            .foregroundStyle(.secondaryText)
                    }
                }

                Section {
                    Button(role: .destructive, action: discard) {
                        Text(verbatim: presentation.discardTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isWorking)
                    .accessibilityIdentifier("refused-structure-discard")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text(verbatim: presentation.sheetTitle))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onClose) {
                        barButtonLabel(Text(verbatim: presentation.cancelTitle), systemImage: "xmark")
                    }
                    .accessibilityIdentifier("refused-structure-cancel")
                }
            }
        }
        .typesettingLanguage(locale.language)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func row(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.subheadline)
                .foregroundStyle(.secondaryText)
            Text(verbatim: value)
                .keepsWordsWhole(value)
        }
        .accessibilityElement(children: .combine)
    }

    /// Enters the change again with the name in the field. A failure (an empty name, a
    /// role that no longer allows it) is said in the sheet and the refused change stays. It
    /// also stays, without a word, when the user declines to share the name.
    private func save() {
        guard isCurrent, !isWorking else { return }
        isWorking = true
        Task {
            guard isCurrent, let structure = status.structure else { return }
            failure = await structure.correct(change, name: name, enteredFor: shown)
            isWorking = false
            if failure == nil { onClose() }
        }
    }

    private func discard() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            await status.dismissRefusedStructureChange(change)
            isWorking = false
            onClose()
        }
    }
}
