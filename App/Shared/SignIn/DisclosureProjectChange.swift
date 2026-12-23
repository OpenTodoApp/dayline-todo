import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What changes on a shared project itself (issue #81), in the question before it is shared: its
/// name and colour before and after, or its place among the user's projects.
struct DisclosureProjectChange: View {
    let change: SharedDisclosurePrompt.ProjectChange

    var body: some View {
        DisclosureProjectAction(action: change.action)
            .accessibilityIdentifier("accountDisclosure.projectAction")
        if let name = change.name {
            LabeledContent {
                Text(verbatim: name.new).privacySensitive()
            } label: {
                Text("Name", tableName: "Structure")
            }
            .accessibilityIdentifier("accountDisclosure.projectName")
            LabeledContent {
                if name.old.isEmpty {
                    Text("None", tableName: "TaskDetail")
                } else {
                    Text(verbatim: name.old).privacySensitive()
                }
            } label: {
                Text("Previous name", tableName: "AccountUnlock")
            }
            .accessibilityIdentifier("accountDisclosure.previousProjectName")
        }
        if let color = change.color {
            LabeledContent {
                DisclosureProjectColor(color: color.new)
            } label: {
                Text("Colour", tableName: "Structure")
            }
            .accessibilityIdentifier("accountDisclosure.projectColor")
            LabeledContent {
                DisclosureProjectColor(color: color.old)
            } label: {
                Text("Previous colour", tableName: "AccountUnlock")
            }
            .accessibilityIdentifier("accountDisclosure.previousProjectColor")
        }
        if !change.order.isEmpty {
            LabeledContent {
                Text(verbatim: change.order.joined(separator: "\n")).privacySensitive()
            } label: {
                Text("Projects")
            }
            .accessibilityIdentifier("accountDisclosure.projectOrder")
        }
    }
}

/// The change in the words of the menu item that asked for it. Also the confirming button of an
/// archive or restore.
struct DisclosureProjectAction: View {
    let action: SharedDisclosurePrompt.ProjectChange.Action

    var body: some View {
        switch action {
        case .edit: Text("Edit Project", tableName: "Structure")
        case .reorder: Text("Move Project", tableName: "Structure")
        case .archive: Text("Archive Project", tableName: "Structure")
        case .restore: Text("Restore", tableName: "Structure")
        }
    }
}

/// What the change means for the members of the project.
struct DisclosureProjectEffect: View {
    let change: SharedDisclosurePrompt.ProjectChange

    var body: some View {
        switch change.action {
        case .edit:
            if change.name != nil {
                Text(
                    "Project members and the server can read this project’s name without end-to-end encryption.",
                    tableName: "AccountUnlock")
            }
            if change.color != nil {
                Text("The project gets a new colour for every project member.", tableName: "AccountUnlock")
            }
        case .reorder:
            Text(
                "The project gets a new position for every project member. The names of your other projects are not shared.",
                tableName: "AccountUnlock")
        case .archive:
            Text(verbatim: StructureText.archiveMessage(hasSubprojects: false, isShared: true))
        case .restore:
            Text("The project is restored for every project member.", tableName: "AccountUnlock")
        }
    }
}

/// A project's colour with its name, or its stored value when it is not one of the palette.
private struct DisclosureProjectColor: View {
    let color: String?

    var body: some View {
        if let color, !color.isEmpty {
            Label {
                Text(verbatim: StructureText.colorName(color))
            } icon: {
                Image(systemName: "circle.fill")
                    .foregroundStyle(UserColorStyle(color))
                    .accessibilityHidden(true)
            }
            .privacySensitive()
        } else {
            Text("None", tableName: "TaskDetail")
        }
    }
}
