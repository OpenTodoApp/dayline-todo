import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// "Project › Section ▾" above the task's title (issue #318): where the task is, and the
/// menu that moves it, with the project and section pickers. A choice saves at once and
/// is undoable. "Inbox" without a project; the section only where the project has
/// sections (``TaskDetailSection``).
struct TaskDetailBreadcrumbMenu: View {
    let task: TaskItem
    let breadcrumb: TaskDetailBreadcrumb
    /// The project's sections; `nil` where there is no Section picker.
    let section: TaskDetailSection?
    let projectOptions: [ProjectRow]
    let model: TaskDetailModel

    var body: some View {
        let model = model
        Menu {
            Picker(
                selection: Binding(
                    get: { model.projects.shown(task.projectID) },
                    set: { target in Task { await model.move(to: target) } })
            ) {
                Text("Inbox", tableName: "TaskDetail")
                    .tag(ShownProject?.none)
                ForEach(projectOptions, id: \.shown) { row in
                    Text(verbatim: optionName(row))
                        .tag(ShownProject?.some(row.shown))
                }
            } label: {
                Text("Project", tableName: "TaskDetail")
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("task-detail-project-picker")
            if let section {
                Picker(
                    selection: Binding(
                        get: { section.current?.id }, set: { id in Task { await model.moveToSection(id) } })
                ) {
                    Text("No Section", tableName: "TaskDetail")
                        .tag(SectionID?.none)
                    ForEach(section.options) { option in
                        Text(verbatim: StructureNamePresentation.text(.section, option.name, locale: locale))
                            .tag(SectionID?.some(option.id))
                    }
                } label: {
                    Text("Section", tableName: "TaskDetail")
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("task-detail-section-picker")
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: breadcrumb.hasProject ? "rectangle.stack" : "tray")
                    .foregroundStyle(.indigo)
                Text(verbatim: path)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .foregroundStyle(.secondaryText)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Project", tableName: "TaskDetail"))
        .accessibilityValue(Text(verbatim: spokenPath))
        // Voice Control: the path as shown ("Work › Reports"), then "Project" (issue #413).
        .accessibilityInputLabels([Text(verbatim: path), Text("Project", tableName: "TaskDetail")])
        .accessibilityHint(Text("Moves the task to another project or section", tableName: "TaskDetail"))
        .accessibilityIdentifier("task-detail-project")
        // SwiftUI updates this menu while it is open. After a server restore the project under the finger or
        // the highlight would be the next owner's, and look the same (issue #81). With other projects it is
        // another menu, so an open one never offers them: on the Mac it keeps the projects it was opened
        // with, as the list's context menu does, and on iPhone and iPad it closes.
        .id(projectOptions.map(\.shown))
    }

    @Environment(\.locale) private var locale

    /// The project's name; "Inbox" without one, "Project" for one that hasn't arrived yet.
    /// An encrypted name is its placeholder (issue #32).
    private var projectName: String {
        if let name = breadcrumb.projectName {
            return StructureNamePresentation.text(.project, name, locale: locale)
        }
        return breadcrumb.hasProject
            ? String(localized: "Project", table: "TaskDetail", locale: locale)
            : String(localized: "Inbox", table: "TaskDetail", locale: locale)
    }

    /// A project in the picker, indented by its depth; an encrypted name is its placeholder.
    private func optionName(_ row: ProjectRow) -> String {
        String(repeating: "  ", count: min(row.depth, 4))
            + StructureNamePresentation.text(.project, row.project.name, locale: locale)
    }

    /// The section's name, its placeholder when it is encrypted.
    private var sectionName: String? {
        StructureNamePresentation.text(.section, breadcrumb.sectionName, locale: locale)
    }

    /// "Work › Errands", "Work", "Inbox".
    private var path: String {
        [projectName, sectionName].compactMap { $0 }.joined(separator: " › ")
    }

    /// "Work, Errands": VoiceOver doesn't read "›".
    private var spokenPath: String {
        [projectName, sectionName].compactMap { $0 }.joined(separator: ", ")
    }
}
