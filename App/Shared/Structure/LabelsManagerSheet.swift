import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The labels of the current workspace, to add, edit, delete and drag into order (issue
/// #320). The Mac opens it from File › Labels…, as its sidebar has no labels; the iPhone
/// manages labels in the Projects tab's Labels section (docs/ux-concept.md §3.2).
struct LabelsManagerSheet: View {
    let lists: TaskLists

    @State private var editor: StructureEditorRoute?
    @State private var deletion: StructureDeletion?
    @State private var failure: StructureFailure?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(lists.labels.labels) { label in
                    row(label)
                }
                .onMove(perform: move)
            }
            .overlay {
                if lists.labels.hasLoaded, lists.labels.labels.isEmpty {
                    ContentUnavailableView {
                        Label {
                            Text("No Labels", tableName: "Structure")
                        } icon: {
                            Image(systemName: "tag")
                        }
                    }
                }
            }
            #if os(macOS)
                // A Mac sheet shows only its confirmation and cancellation items, so a
                // primary action in the toolbar was never drawn (issue #402): New Label…
                // has its own bar under the list.
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    HStack {
                        newLabelButton
                            .buttonStyle(.borderless)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            #endif
            .navigationTitle(Text("Labels", tableName: "Structure"))
            .toolbar {
                #if !os(macOS)
                    ToolbarItem(placement: .primaryAction) {
                        newLabelButton
                    }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Done", tableName: "Structure")) {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editor) { route in
                StructureEditorSheet(route: route, structure: lists.structure)
            }
            .structureDeletion($deletion, structure: lists.structure)
            .structureFailureAlert($failure)
        }
        #if os(macOS)
            .frame(minWidth: 380, minHeight: 400)
        #endif
    }

    /// New Label…: the sheet's primary action, which opens the editor.
    private var newLabelButton: some View {
        Button {
            editor = .newLabel
        } label: {
            Label {
                Text("New Label…", tableName: "Structure")
            } icon: {
                Image(systemName: "plus")
            }
        }
        .accessibilityIdentifier("labels-new")
    }

    private func row(_ label: TaskLabel) -> some View {
        HStack(spacing: 12) {
            Label {
                Text(labelName: label.name)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "tag.fill")
                    .foregroundStyle(UserColorStyle(label.color))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                editor = .editLabel(label)
            } label: {
                Label {
                    Text("Edit…", tableName: "Structure")
                } icon: {
                    Image(systemName: "pencil")
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            // Symbols only: the pointer's tooltips name them (audit F-20).
            .help(Text("Edit…", tableName: "Structure"))
            Button(role: .destructive) {
                deletion = .label(label)
            } label: {
                Label {
                    Text("Delete", tableName: "Structure")
                } icon: {
                    Image(systemName: "trash")
                }
                .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(Text("Delete", tableName: "Structure"))
        }
        .contextMenu {
            StructureLabelMenu(label: label, editor: $editor, deletion: $deletion) { step in
                Task { failure = await lists.structure.moveLabel(label, step) }
            }
        }
        .accessibilityIdentifier("labels-row-\(label.id.rawValue)")
    }

    private func move(from source: IndexSet, to destination: Int) {
        let labels = lists.labels.labels
        guard let from = source.first,
            let step = ManualOrder.Step.dropped(labels.map(\.id.rawValue), from: from, to: destination)
        else { return }
        Task { failure = await lists.structure.moveLabel(labels[from], step) }
    }
}

/// A label's actions (context menu): Edit…, Move Up, Move Down, Delete….
struct StructureLabelMenu: View {
    let label: TaskLabel
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    let onMove: (ManualOrder.Step) -> Void

    var body: some View {
        Button {
            editor = .editLabel(label)
        } label: {
            Label {
                Text("Edit…", tableName: "Structure")
            } icon: {
                Image(systemName: "pencil")
            }
        }
        Button {
            onMove(.up)
        } label: {
            Label {
                Text("Move Up", tableName: "Structure")
            } icon: {
                Image(systemName: "arrow.up")
            }
        }
        Button {
            onMove(.down)
        } label: {
            Label {
                Text("Move Down", tableName: "Structure")
            } icon: {
                Image(systemName: "arrow.down")
            }
        }
        Divider()
        Button(role: .destructive) {
            deletion = .label(label)
        } label: {
            Label {
                Text("Delete…", tableName: "Structure")
            } icon: {
                Image(systemName: "trash")
            }
        }
    }
}

/// A project's actions (context menu), as far as the user's role allows (upstream
/// web/src/lib/sharing.ts v1.15.0): Edit…, New Sub-project…, Sections…, Move Up, Move
/// Down, Archive… (issue #418), Delete…. Nothing for a viewer, and nothing in an archived
/// project, which has ``StructureArchivedProjectMenu``.
struct StructureProjectMenu: View {
    let project: Project
    /// The project as the menu shows it, for the confirmations (``StructureModel/shown(_:)``).
    let shown: ShownProject
    let rights: ProjectRights
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    /// Opens the project's Sections editor; `nil` hides the item.
    var onSections: (() -> Void)?
    let onMove: (ManualOrder.Step) -> Void

    var body: some View {
        if rights.canEditProject {
            Button {
                editor = .editProject(project)
            } label: {
                Label {
                    Text("Edit…", tableName: "Structure")
                } icon: {
                    Image(systemName: "pencil")
                }
            }
            Button {
                editor = .newProject(parent: project)
            } label: {
                Label {
                    Text("New Sub-project…", tableName: "Structure")
                } icon: {
                    Image(systemName: "folder.badge.plus")
                }
            }
        }
        if rights.canEditSections, let onSections {
            Button(action: onSections) {
                Label {
                    Text("Sections…", tableName: "Structure")
                } icon: {
                    Image(systemName: "list.bullet.indent")
                }
            }
        }
        if rights.canEditProject {
            Button {
                onMove(.up)
            } label: {
                Label {
                    Text("Move Up", tableName: "Structure")
                } icon: {
                    Image(systemName: "arrow.up")
                }
            }
            Button {
                onMove(.down)
            } label: {
                Label {
                    Text("Move Down", tableName: "Structure")
                } icon: {
                    Image(systemName: "arrow.down")
                }
            }
        }
        if rights.canArchiveProject {
            Divider()
            Button {
                deletion = .archive(project, shown)
            } label: {
                Label {
                    Text("Archive…", tableName: "Structure")
                } icon: {
                    Image(systemName: "archivebox")
                }
            }
            .accessibilityIdentifier("structure-archive-project")
        }
        if rights.canDeleteProject {
            Divider()
            Button(role: .destructive) {
                deletion = .project(project, shown)
            } label: {
                Label {
                    Text("Delete…", tableName: "Structure")
                } icon: {
                    Image(systemName: "trash")
                }
            }
        }
    }
}

/// The one action of an archived project (context menu or swipe, issue #418): Restore, for
/// the people who may archive it (``StructureModel/canRestore(_:)``). Empty for anyone else.
struct StructureArchivedProjectMenu: View {
    let project: Project
    /// The project as the menu shows it (``StructureModel/shown(_:)``).
    let shown: ShownProject
    let structure: StructureModel
    @Binding var failure: StructureFailure?

    var body: some View {
        if structure.canRestore(project.id) {
            Button {
                Task { failure = await structure.restoreProject(project, as: shown) }
            } label: {
                Label {
                    Text("Restore", tableName: "Structure")
                } icon: {
                    Image(systemName: "arrow.uturn.backward")
                }
            }
            .accessibilityIdentifier("structure-restore-project")
        }
    }
}
