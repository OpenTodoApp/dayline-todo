import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A project's sections (issue #320): add one at the end, rename, delete (its open tasks
/// move to "No section") and drag to reorder, each with Undo. The iPhone opens it from the
/// project's "…" menu, the Mac from the sidebar's context menu.
///
/// An end-to-end encrypted name (issue #32) is a lock and "Encrypted section"; its Rename
/// says why it can't be renamed here instead of opening a field. It is still moved and
/// deleted as before.
///
/// A name typed here is for the project as it was when the user began. When a server restore has given
/// the project's ID to another owner's since, it isn't written there (issue #81).
struct SectionsEditorSheet: View {
    let project: Project
    let structure: StructureModel

    @State private var model: ProjectSectionListModel
    @State private var newSection = NewSectionInput()
    @State private var renaming: ProjectSection?
    @State private var renameText = ""
    /// The project when Rename opened its field.
    @State private var renamingIn: ShownProject?
    @State private var encryptedRename: StructureNameKind?
    @State private var deletion: StructureDeletion?
    @State private var failure: StructureFailure?
    @FocusState private var isNewNameFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(project: Project, lists: TaskLists) {
        self.project = project
        structure = lists.structure
        _model = State(initialValue: lists.sectionListModel(project.id))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.sections) { section in
                        row(section)
                            #if os(iOS)
                        .listRowInsets(.vertical, dynamicTypeSize.isAccessibilitySize ? nil : 4)
                            #endif
                    }
                    .onMove(perform: move)
                } footer: {
                    if model.hasLoaded, model.sections.isEmpty {
                        Text("This project has no sections yet.", tableName: "Structure")
                    }
                }

                Section {
                    HStack {
                        TextField(
                            text: newName,
                            prompt: Text("New Section", tableName: "Structure").foregroundColor(.readablePrompt)
                        ) {
                            Text("New Section", tableName: "Structure")
                        }
                        .focused($isNewNameFocused)
                        .onSubmit(add)
                        .accessibilityIdentifier("sections-new-name")
                        Button(action: add) {
                            Label {
                                Text("Add Section", tableName: "Structure")
                            } icon: {
                                Image(systemName: "plus.circle.fill")
                            }
                            .labelStyle(.iconOnly)
                            .frame(
                                minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize
                            )
                            .contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        // A symbol only: the pointer's tooltip names it (audit F-20).
                        .help(Text("Add Section", tableName: "Structure"))
                        .disabled(newSection.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("sections-add")
                    }
                    #if os(iOS)
                    .listRowInsets(.vertical, dynamicTypeSize.isAccessibilitySize ? nil : 4)
                    #endif
                }
            }
            #if os(iOS)
                // Drag handles without a separate Edit step.
                .environment(\.editMode, .constant(.active))
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .navigationTitle(Text("Sections", tableName: "Structure"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Done", tableName: "Structure")) {
                        dismiss()
                    }
                }
            }
            .alert(
                Text("Rename Section", tableName: "Structure"),
                isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                presenting: renaming
            ) { section in
                TextField(text: $renameText) {
                    Text("Name", tableName: "Structure")
                }
                Button {
                    rename(section)
                } label: {
                    Text("Save", tableName: "Structure")
                }
                Button(role: .cancel) {
                    renaming = nil
                } label: {
                    Text("Cancel", tableName: "Structure")
                }
            }
            .encryptedNameRenameAlert($encryptedRename)
            .structureDeletion($deletion, structure: structure)
            .structureFailureAlert($failure)
        }
        #if os(macOS)
            .frame(minWidth: 380, minHeight: 360)
        #endif
        // Issue #81: the sections of a shared project of an encrypted account ask here.
        .asksBeforeSharingTasks(accounts?.session?.disclosurePrompt)
        .task { await model.run() }
    }

    /// At the accessibility text sizes the buttons go below the name, so the name has the
    /// row's whole width and a short name isn't hyphenated ("Meet-ings" beside the buttons).
    private func row(_ section: ProjectSection) -> some View {
        // As the row shows it: its actions are about this one (issue #81).
        let shown = structure.shown(section.projectID)
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(sectionName: section.name)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            rowButtons(section, shown)
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            Button {
                Task { failure = await structure.moveSection(section, .up, as: shown) }
            } label: {
                Text("Move Up", tableName: "Structure")
            }
            Button {
                Task { failure = await structure.moveSection(section, .down, as: shown) }
            } label: {
                Text("Move Down", tableName: "Structure")
            }
        }
        .accessibilityIdentifier("sections-row-\(section.id.rawValue)")
    }

    /// Rename and Delete.
    private func rowButtons(_ section: ProjectSection, _ shown: ShownProject) -> some View {
        HStack(spacing: 0) {
            Button {
                if structure.canRename(section) {
                    renameText = section.name
                    renamingIn = structure.shown(section.projectID)
                    renaming = section
                } else {
                    encryptedRename = .section
                }
            } label: {
                Label {
                    Text("Rename", tableName: "Structure")
                } icon: {
                    Image(systemName: "pencil")
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            // Symbols only: the pointer's tooltips name them (audit F-20).
            .help(Text("Rename", tableName: "Structure"))
            .accessibilityIdentifier("sections-rename-\(section.id.rawValue)")
            Button(role: .destructive) {
                deletion = .section(section, shown)
            } label: {
                Label {
                    Text("Delete", tableName: "Structure")
                } icon: {
                    Image(systemName: "trash")
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help(Text("Delete", tableName: "Structure"))
            .accessibilityIdentifier("sections-delete-\(section.id.rawValue)")
        }
    }

    private var newName: Binding<String> {
        Binding(get: { newSection.name }, set: { newSection.enter($0, for: structure.shown(project.id)) })
    }

    private func add() {
        let input = newSection
        let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        newSection = NewSectionInput()
        Task {
            let refusal = await structure.createSection(in: project.id, name: name, enteredFor: input.project)
            // Not shared after all: the name stays to be changed or added later.
            if refusal == .declined, newSection.name.isEmpty { newSection = input }
            failure = refusal
            isNewNameFocused = true
        }
    }

    private func rename(_ section: ProjectSection) {
        let name = renameText
        let shown = renamingIn
        renaming = nil
        Task { failure = await structure.renameSection(section, to: name, enteredFor: shown) }
    }

    private func move(from source: IndexSet, to destination: Int) {
        guard let from = source.first, destination != from, destination != from + 1 else { return }
        let section = model.sections[from]
        let shown = structure.shown(section.projectID)
        Task { failure = await structure.moveSection(section, .dropped(from: from, to: destination), as: shown) }
    }
}
