import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A project, section or label waiting for the delete confirmation (issue #320), or a
/// project waiting for the archive confirmation (issue #418). Both are asked in the same
/// place, so every list with a project menu offers both.
///
/// The question can be open while a server restore gives the project's ID to another owner's. The answer
/// is about the project as it was shown when the user chose the action (issue #81).
enum StructureDeletion: Identifiable, Hashable {
    case project(Project, ShownProject)
    /// With the section's project.
    case section(ProjectSection, ShownProject)
    case label(TaskLabel)
    /// Archives the project with its sub-projects. Deletes nothing.
    case archive(Project, ShownProject)

    var id: String {
        switch self {
        case let .project(project, _): "project-" + project.id.rawValue
        case let .section(section, _): "section-" + section.id.rawValue
        case let .label(label): "label-" + label.id.rawValue
        case let .archive(project, _): "archive-" + project.id.rawValue
        }
    }

    /// The project is archived, not deleted.
    var isArchive: Bool {
        if case .archive = self { true } else { false }
    }
}

extension View {
    /// Asks before deleting what `pending` holds and deletes it with Undo, as the web app
    /// asks (upstream web/src/app/menus/projectMenu.tsx, Sections.tsx and LabelsView.tsx
    /// v1.15.0). A refusal is shown in an alert. `onDeleted` runs after a deletion that was
    /// made, with what was deleted; never after archiving.
    ///
    /// A pending ``StructureDeletion/archive(_:_:)`` asks whether to archive instead, also with
    /// Undo (issue #418).
    func structureDeletion(
        _ pending: Binding<StructureDeletion?>, structure: StructureModel,
        onDeleted: @escaping (StructureDeletion) -> Void = { _ in }
    ) -> some View {
        modifier(StructureDeletionModifier(pending: pending, structure: structure, onDeleted: onDeleted))
    }

    /// Shows why a structure change was not made, while `failure` holds one. A change the user
    /// declined themselves (``StructureFailure/declined``) needs no alert and is cleared.
    func structureFailureAlert(_ failure: Binding<StructureFailure?>) -> some View {
        alert(
            Text("Couldn't Make the Change", tableName: "Structure"),
            isPresented: Binding(
                get: { failure.wrappedValue != nil && failure.wrappedValue != .declined },
                set: { if !$0 { failure.wrappedValue = nil } }),
            presenting: failure.wrappedValue
        ) { _ in
            Button(role: .cancel) {
                failure.wrappedValue = nil
            } label: {
                Text("OK", tableName: "Structure")
            }
        } message: { failure in
            Text(verbatim: StructureText.failure(failure))
        }
        .onChange(of: failure.wrappedValue) { _, new in
            if new == .declined { failure.wrappedValue = nil }
        }
    }
}

/// Implements `View.structureDeletion(_:structure:onDeleted:)`.
private struct StructureDeletionModifier: ViewModifier {
    @Binding var pending: StructureDeletion?
    let structure: StructureModel
    let onDeleted: (StructureDeletion) -> Void
    @State private var failure: StructureFailure?

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                title,
                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                titleVisibility: .visible,
                presenting: pending
            ) { deletion in
                Button(role: deletion.isArchive ? nil : .destructive) {
                    delete(deletion)
                } label: {
                    switch deletion {
                    case .project: Text("Delete Project", tableName: "Structure")
                    case .section: Text("Delete Section", tableName: "Structure")
                    case .label: Text("Delete Label", tableName: "Structure")
                    case .archive: Text("Archive Project", tableName: "Structure")
                    }
                }
                .accessibilityIdentifier(
                    deletion.isArchive ? "structure-archive-confirm" : "structure-delete-confirm")
                Button(role: .cancel) {
                    pending = nil
                } label: {
                    Text("Cancel", tableName: "Structure")
                }
            } message: { deletion in
                switch deletion {
                case let .project(project, _) where structure.rights(of: project.id).isShared:
                    // Issue #334: as the web app asks its owner (upstream
                    // web/src/app/menus/projectMenu.tsx v1.15.0).
                    Text(
                        "It is deleted for every member. Copies of its open tasks go to your Inbox, and its sub-projects move up a level.",
                        tableName: "Structure")
                case .project:
                    // The app's own Trash restores it (issue #393).
                    Text(
                        "It moves to the Trash with its tasks, and its sub-projects move up a level. You can restore it from the Trash.",
                        tableName: "Structure")
                case .section:
                    Text("Its open tasks stay in the project, under No section.", tableName: "Structure")
                case .label:
                    Text("It is taken off every task that carries it.", tableName: "Structure")
                case let .archive(project, _):
                    Text(
                        verbatim: StructureText.archiveMessage(
                            hasSubprojects: structure.archivesSubprojects(with: project.id),
                            isShared: structure.rights(of: project.id).isShared))
                }
            }
            .structureFailureAlert($failure)
    }

    private var title: Text {
        switch pending {
        // An encrypted name is its placeholder, never the stored value (issue #32).
        case let .project(project, _)?:
            Text("Delete “\(StructureNamePresentation.text(.project, project.name))”?", tableName: "Structure")
        case let .section(section, _)?:
            Text("Delete section “\(StructureNamePresentation.text(.section, section.name))”?", tableName: "Structure")
        case let .label(label)?:
            Text("Delete label “\(StructureNamePresentation.text(.label, label.name))”?", tableName: "Structure")
        case let .archive(project, _)?:
            Text("Archive “\(StructureNamePresentation.text(.project, project.name))”?", tableName: "Structure")
        case nil: Text(verbatim: "")
        }
    }

    private func delete(_ deletion: StructureDeletion) {
        pending = nil
        Task {
            let refusal: StructureFailure?
            switch deletion {
            case let .project(project, shown): refusal = await structure.deleteProject(project, as: shown)
            case let .section(section, shown): refusal = await structure.deleteSection(section, as: shown)
            case let .label(label): refusal = await structure.deleteLabel(label)
            case let .archive(project, shown): refusal = await structure.archiveProject(project, as: shown)
            }
            failure = refusal
            if refusal == nil, !deletion.isArchive { onDeleted(deletion) }
        }
    }
}
