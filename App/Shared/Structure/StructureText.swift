import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Texts of managing projects, sections and labels (issue #320) and of Add to Note
/// (issue #321), string table `Structure` (App/Shared/Structure/Structure.xcstrings). The
/// keys are listed in ``StructureStrings/localizationKeys``, which a Linux test checks
/// against the catalog.
enum StructureText {
    /// What Undo and VoiceOver say after a change: "Project added: Garden". The same keys
    /// as ``UndoActionText``. An encrypted name is said as its placeholder ("Project deleted:
    /// Encrypted project", issue #32).
    static func undo(_ change: StructureUndo) -> String {
        let name = StructureNamePresentation.text(StructureNameKind(change.kind), change.name)
        return switch (change.kind, change.change) {
        case (.project, .added): String(localized: "Project added: \(name)", table: "Structure")
        case (.project, .changed): String(localized: "Project changed: \(name)", table: "Structure")
        case (.project, .deleted): String(localized: "Project deleted: \(name)", table: "Structure")
        case (.project, .moved): String(localized: "Project moved: \(name)", table: "Structure")
        case (.section, .added): String(localized: "Section added: \(name)", table: "Structure")
        case (.section, .changed): String(localized: "Section changed: \(name)", table: "Structure")
        case (.section, .deleted): String(localized: "Section deleted: \(name)", table: "Structure")
        case (.section, .moved): String(localized: "Section moved: \(name)", table: "Structure")
        case (.label, .added): String(localized: "Label added: \(name)", table: "Structure")
        case (.label, .changed): String(localized: "Label changed: \(name)", table: "Structure")
        case (.label, .deleted): String(localized: "Label deleted: \(name)", table: "Structure")
        case (.label, .moved): String(localized: "Label moved: \(name)", table: "Structure")
        }
    }

    /// A name as Undo and VoiceOver say it: an encrypted one is its placeholder ("Encrypted
    /// project", issue #32). For ``UndoAction/showingNames(_:)``.
    static func shownName(_ kind: StructureUndo.Kind, _ name: String) -> String {
        StructureNamePresentation.text(StructureNameKind(kind), name)
    }

    /// The Mac's Edit › Undo name: "Undo Add Project".
    static func actionName(_ change: StructureUndo) -> String {
        switch (change.kind, change.change) {
        case (.project, .added): String(localized: "Add Project", table: "Structure")
        case (.project, .changed): String(localized: "Edit Project", table: "Structure")
        case (.project, .deleted): String(localized: "Delete Project", table: "Structure")
        case (.project, .moved): String(localized: "Move Project", table: "Structure")
        case (.section, .added): String(localized: "Add Section", table: "Structure")
        case (.section, .changed): String(localized: "Rename Section", table: "Structure")
        case (.section, .deleted): String(localized: "Delete Section", table: "Structure")
        case (.section, .moved): String(localized: "Move Section", table: "Structure")
        case (.label, .added): String(localized: "Add Label", table: "Structure")
        case (.label, .changed): String(localized: "Edit Label", table: "Structure")
        case (.label, .deleted): String(localized: "Delete Label", table: "Structure")
        case (.label, .moved): String(localized: "Move Label", table: "Structure")
        }
    }

    /// What archiving a project does (issue #418), for its confirmation.
    static func archiveMessage(hasSubprojects: Bool, isShared: Bool) -> String {
        var sentences = [
            String(
                localized: "It moves to Archived. Its tasks stay as they are and can't be changed until you restore it.",
                table: "Structure")
        ]
        if hasSubprojects {
            sentences.append(
                String(
                    localized: "Its sub-projects are archived too. You restore each project on its own.",
                    table: "Structure"))
        }
        if isShared {
            sentences.append(String(localized: "It is archived for every member.", table: "Structure"))
        }
        return sentences.joined(separator: " ")
    }

    /// Why a change was not made. ``StructureFailure/encrypted`` is about a name (issue #32),
    /// unless `isAboutNote`: Add to Note's note (issue #321).
    static func failure(_ failure: StructureFailure, isAboutNote: Bool = false) -> String {
        switch failure {
        case .emptyName: String(localized: "Enter a name.", table: "Structure")
        case let .labelExists(name):
            String(
                localized: "A label named “\(StructureNamePresentation.text(.label, name))” already exists.",
                table: "Structure")
        case .notAllowed:
            String(localized: "Your role in this shared project doesn't allow this change.", table: "Structure")
        // In the app's own table, as for a task (``UnsupportedWrite``).
        case .unsupported: String(localized: "This app can't make this change yet.")
        case .cannotMoveTask: String(localized: "The task can't move there.", table: "Structure")
        case .cannotMove: String(localized: "It can't move any further.", table: "Structure")
        case .notFound: String(localized: "It's no longer there. It may have been deleted on another device.", table: "Structure")
        case .tooLong: String(localized: "The text is too long to add.", table: "Structure")
        case .encrypted where isAboutNote:
            String(localized: "This note is end-to-end encrypted. Add to it in the OpenTodo web app.", table: "Structure")
        case .encrypted: StructureNamePresentation.explanation()
        case .reservedName:
            String(localized: "This name starts like encrypted text. Choose a different beginning.", table: "Structure")
        case .notSaved: String(localized: "The change couldn't be saved on this device.", table: "Structure")
        case .changed: String(localized: "It changed in the meantime. Nothing was saved.", table: "Structure")
        // The user's own answer: no alert or sheet shows it.
        case .declined: ""
        }
    }

    /// The name of a palette colour, for VoiceOver; the hex value for any other.
    static func colorName(_ hex: String) -> String {
        switch hex.lowercased() {
        case "#ef4444": String(localized: "Red", table: "Structure")
        case "#f97316": String(localized: "Orange", table: "Structure")
        case "#eab308": String(localized: "Yellow", table: "Structure")
        case "#84cc16": String(localized: "Lime", table: "Structure")
        case "#22c55e": String(localized: "Green", table: "Structure")
        case "#14b8a6": String(localized: "Teal", table: "Structure")
        case "#06b6d4": String(localized: "Cyan", table: "Structure")
        case "#3b82f6": String(localized: "Blue", table: "Structure")
        case "#6366f1": String(localized: "Indigo", table: "Structure")
        case "#8b5cf6": String(localized: "Violet", table: "Structure")
        case "#ec4899": String(localized: "Pink", table: "Structure")
        case "#64748b": String(localized: "Slate", table: "Structure")
        default: hex
        }
    }
}

extension StructureNameKind {
    /// The kind of item a structure change is about.
    init(_ kind: StructureUndo.Kind) {
        switch kind {
        case .project: self = .project
        case .section: self = .section
        case .label: self = .label
        }
    }
}
