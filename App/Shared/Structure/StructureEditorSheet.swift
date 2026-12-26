import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the project or label editor (``StructureEditorSheet``) is for (issue #320).
enum StructureEditorRoute: Identifiable, Hashable {
    /// A new project; a sub-project of `parent` when given.
    case newProject(parent: Project?)
    case editProject(Project)
    case newLabel
    case editLabel(TaskLabel)

    var id: String {
        switch self {
        case let .newProject(parent): "new-project-" + (parent?.id.rawValue ?? "")
        case let .editProject(project): "edit-project-" + project.id.rawValue
        case .newLabel: "new-label"
        case let .editLabel(label): "edit-label-" + label.id.rawValue
        }
    }

    /// The project it is about: the edited one, or the one that gets a sub-project.
    var project: Project? {
        switch self {
        case let .newProject(parent): parent
        case let .editProject(project): project
        case .newLabel, .editLabel: nil
        }
    }
}

/// Creates or edits a project or a label (issue #320): its name and its colour, from the
/// OpenTodo web app's palette (upstream web/src/ui/tokens/palette.ts v1.15.0). Colours are
/// plain tinted swatches in the content layer, no glass (docs/design.md, "Visuals").
/// Save stays open with the reason when the change is refused (a label name that is
/// taken, a role that does not allow it).
///
/// An end-to-end encrypted name (issue #32) is not put in the field: the sheet says that it
/// is encrypted and why it can't be changed here (``EncryptedNameNotice``) in the field's
/// place, before anything is edited, and Save changes only the colour. Neither the stored
/// value nor a placeholder can be typed over or saved as the name.
///
/// A shared project of an encrypted account asks here before the change is saved (issue #81).
/// When the user declines, the sheet stays open with what they entered and says nothing.
///
/// What is entered here is for the project as it was when the sheet opened. When a server restore has
/// given its ID to another owner's since, Save writes nothing and says why.
struct StructureEditorSheet: View {
    let route: StructureEditorRoute
    let structure: StructureModel

    @State private var name: String
    @State private var color: String?
    /// The route's project when the sheet opened: later values are not what the user began with.
    @State private var shown: ShownProject?
    @State private var failure: StructureFailure?
    @State private var isSaving = false
    @FocusState private var isNameFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.sheetFocusesField) private var focusesField

    init(route: StructureEditorRoute, structure: StructureModel) {
        self.route = route
        self.structure = structure
        _shown = State(initialValue: route.project.map { structure.shown($0.id) })
        switch route {
        case let .newProject(parent):
            _name = State(initialValue: "")
            // A sub-project starts in its parent's colour; a new top-level project in a
            // random colour of the palette, as the web app picks one.
            _color = State(initialValue: parent?.color ?? StructurePalette.randomProjectColor())
        case let .editProject(project):
            // An encrypted name never becomes editable text (issue #32).
            _name = State(initialValue: EncryptedValue.isEncrypted(project.name) ? "" : project.name)
            _color = State(initialValue: project.color)
        case .newLabel:
            _name = State(initialValue: "")
            _color = State(initialValue: nil)
        case let .editLabel(label):
            _name = State(initialValue: EncryptedValue.isEncrypted(label.name) ? "" : label.name)
            _color = State(initialValue: label.color)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let encryptedKind {
                        EncryptedNameNotice(encryptedKind)
                            .accessibilityIdentifier("structure-name-encrypted")
                        if let edit = interruptedEdit {
                            LabeledContent {
                                Text(verbatim: edit.draft).textSelection(.enabled)
                            } label: {
                                Text(verbatim: edit.title)
                            }
                            Button {
                                SettingsPasteboard.copy(edit.draft)
                            } label: {
                                Text(verbatim: edit.copyTitle)
                            }
                            .accessibilityIdentifier("structure-copy-draft")
                        }
                    } else {
                        TextField(text: $name, prompt: Text("Name", tableName: "Structure").foregroundColor(.readablePrompt)) {
                            Text("Name", tableName: "Structure")
                        }
                        .focused($isNameFocused)
                        .onSubmit(save)
                        .accessibilityIdentifier("structure-name-field")
                    }
                } footer: {
                    if case let .newProject(parent?) = route {
                        Text("Inside “\(StructureNamePresentation.text(.project, parent.name))”", tableName: "Structure")
                    }
                }

                Section {
                    StructureColorGrid(colors: palette, selection: $color)
                } header: {
                    Text("Colour", tableName: "Structure")
                } footer: {
                    if isLabel, color == nil {
                        Text("Without a choice, the label gets the first colour no other label uses.", tableName: "Structure")
                    }
                }

                if let failure {
                    Section {
                        Label {
                            Text(verbatim: StructureText.failure(failure))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(StatusTint(.attention))
                        }
                        .accessibilityIdentifier("structure-failure")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        barButtonLabel(Text("Cancel", tableName: "Structure"), systemImage: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Save", tableName: "Structure"), action: save)
                    .disabled(!canSave)
                    .accessibilityIdentifier("structure-save")
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 380, minHeight: 340)
        #endif
        .asksBeforeSharingTasks(accounts?.session?.disclosurePrompt)
        .onAppear { if focusesField, encryptedKind == nil { isNameFocused = true } }
    }

    /// The kind of name being edited when it is end-to-end encrypted (issue #32), as the
    /// sheet was opened with it or as the window has it now; `nil` for a readable name and
    /// a new item. The name then has no field, only ``EncryptedNameNotice``.
    private var encryptedKind: StructureNameKind? {
        switch route {
        case let .editProject(project): structure.canRename(project) ? nil : .project
        case let .editLabel(label): structure.canRename(label) ? nil : .label
        case .newProject, .newLabel: nil
        }
    }

    private var interruptedEdit: StructureNamePresentation.InterruptedEdit? {
        switch route {
        case let .editProject(project): .init(original: project.name, draft: name, locale: locale)
        case let .editLabel(label): .init(original: label.name, draft: name, locale: locale)
        case .newProject, .newLabel: nil
        }
    }

    private var isLabel: Bool {
        switch route {
        case .newLabel, .editLabel: true
        case .newProject, .editProject: false
        }
    }

    /// The twelve hues for projects and labels alike, as the web app's colour swatches
    /// offer them (upstream web/src/app/menus/projectAppearance.tsx v1.15.0, `HUES`).
    private var palette: [String] { StructurePalette.labelColors }

    /// A readable name must not be empty; an encrypted one is kept as stored, so only the
    /// colour is saved.
    private var canSave: Bool {
        !isSaving && (encryptedKind != nil || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var title: Text {
        switch route {
        case .newProject(nil): Text("New Project", tableName: "Structure")
        case .newProject: Text("New Sub-project", tableName: "Structure")
        case .editProject: Text("Edit Project", tableName: "Structure")
        case .newLabel: Text("New Label", tableName: "Structure")
        case .editLabel: Text("Edit Label", tableName: "Structure")
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        // Decide what Save means at the tap. A sync before the task starts must
        // not turn a rename into a successful colour-only save that loses the draft.
        let savingName = encryptedKind == nil
        Task { [name, color] in
            let failure: StructureFailure?
            switch route {
            case let .newProject(parent):
                failure = await structure.createProject(
                    name: name, color: color, parentID: parent?.id, enteredFor: shown)
            case let .editProject(project):
                // An encrypted name is passed on as stored: only the colour changes.
                failure = await structure.editProject(
                    project, name: savingName ? name : project.name, color: color, enteredFor: shown)
            case .newLabel:
                failure = await structure.createLabel(name: name, color: color)
            case let .editLabel(label):
                failure = await structure.editLabel(label, name: savingName ? name : label.name, color: color)
            }
            isSaving = false
            if failure == .declined {
                self.failure = nil
            } else if let failure {
                self.failure = failure
                ActionAnnouncement.failure(StructureText.failure(failure)).post()
            } else {
                dismiss()
            }
        }
    }
}

/// The palette as tinted swatches; the chosen one carries a check mark. A colour that is
/// not in the palette (set elsewhere) is shown first, so the current choice stays visible.
struct StructureColorGrid: View {
    let colors: [String]
    @Binding var selection: String?

    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 32

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: size + 12), spacing: 8)], spacing: 12) {
            ForEach(shown, id: \.self) { hex in
                let fill = UserColor.parse(hex) ?? SRGBColor(hex: 0x808080)
                Button {
                    selection = hex
                } label: {
                    Circle()
                        .fill(fill.swiftUIColor)
                        .frame(width: size, height: size)
                        .overlay {
                            if isSelected(hex), contrast == .increased {
                                Circle().strokeBorder(Color.primary, lineWidth: 2)
                            }
                        }
                        .overlay {
                            if isSelected(hex) {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(UserColor.selectionMark(on: fill).swiftUIColor)
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: StructureText.colorName(hex)))
                .accessibilityAddTraits(isSelected(hex) ? .isSelected : [])
                .accessibilityIdentifier("structure-color-\(hex)")
            }
        }
        .padding(.vertical, 4)
    }

    /// An encrypted value is never a swatch: it has no colour to show and no name to read.
    private var shown: [String] {
        guard let selection, !EncryptedValue.isEncrypted(selection),
            !colors.contains(where: { $0.caseInsensitiveCompare(selection) == .orderedSame })
        else {
            return colors
        }
        return [selection] + colors
    }

    private func isSelected(_ hex: String) -> Bool {
        selection?.caseInsensitiveCompare(hex) == .orderedSame
    }
}
