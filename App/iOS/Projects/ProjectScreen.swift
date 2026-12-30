#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// One project (docs/ux-concept.md §3.2 "Project"): a plain list with the full name on
/// top, the sub-projects at every depth (the Projects tab shows two levels), then the
/// open tasks under section headings: "No section" first, then each section in server
/// order with its count, empty ones included. The "…" menu sorts the tasks inside each
/// heading on this iPhone (Manual, Date, Priority) and has **Show Completed** (#89): the
/// project's own completed tasks, newest first, under a Completed heading below the open
/// ones, each with its circle to reopen it, a page at a time (Show More, #168). The
/// switch is kept per project on this device (`CompletedPreferences`), not synced.
///
/// Managing (issue #320): the "…" menu also edits the project, opens its Sections, adds a
/// section or a sub-project and deletes the project; a section heading's context menu
/// renames, moves and deletes that section; a sub-project row's context menu has the
/// project actions. Only what the user's role allows is offered.
///
/// A shared project shows the people symbol after its name; one the user may only view
/// says "You can view this project", and its rows have no completion and no row actions
/// (issue #159).
///
/// Not here yet: "n done" in the subtitle.
struct ProjectScreen: View {
    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.rowFocus) private var rowFocus
    let lists: TaskLists
    @Binding var scrollAnchor: String?
    @State private var model: ProjectSectionsModel
    @State private var completed: CompletedModel
    @AppStorage private var showsCompleted: Bool
    @State private var editor: StructureEditorRoute?
    @State private var deletion: StructureDeletion?
    @State private var failure: StructureFailure?
    /// Sections… of this project, as it was chosen: the sheet and a name typed into it stay while a server
    /// restore takes the project from the page and gives it back (issue #81).
    @State private var sectionsProject: Project?
    @State private var newSectionName = ""
    @State private var addsSection = false
    @State private var renaming: ProjectSection?
    @State private var renameText = ""
    /// The project when New Section or Rename opened its field: after a server restore another owner's
    /// can have the ID, and the name isn't for that one (issue #81).
    @State private var namingIn: ShownProject?
    /// A Rename of an encrypted section name: explained, never a field (issue #32).
    @State private var encryptedRename: StructureNameKind?

    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 16
    @Environment(\.dismiss) private var dismiss
    /// `true` when the screen was pushed; `false` as the root of the wide layout's column.
    @Environment(\.isPresented) private var isPresented

    init(lists: TaskLists, projectID: ProjectID, scrollAnchor: Binding<String?>) {
        self.lists = lists
        _scrollAnchor = scrollAnchor
        _model = State(initialValue: lists.projectSectionsModel(projectID))
        _completed = State(initialValue: lists.completedModel(.project(projectID)))
        let key = CompletedPreferences.showsCompletedKey(for: projectID, owner: lists.owner)
        _showsCompleted = AppStorage(wrappedValue: false, key)
    }

    /// The rows, "No open tasks" or "Project not available". Which one it is can change with every sync, and
    /// what is attached here then starts over.
    private var page: some View {
        Group {
            if model.isMissing {
                // Deleted from this window (issue #393): say so and where it can be
                // restored, instead of guessing that another device deleted it.
                let deletedHere = lists.structure.projectsDeletedHere.contains(model.projectID)
                ContentUnavailableView {
                    Label {
                        if deletedHere {
                            Text("Project deleted", tableName: "Structure")
                        } else {
                            Text("Project not available", tableName: "Projects")
                        }
                    } icon: {
                        Image(systemName: deletedHere ? "trash" : "folder.badge.questionmark")
                    }
                } description: {
                    if deletedHere {
                        Text("You can restore it from the Trash.", tableName: "Structure")
                    } else {
                        Text("It may have been deleted on another device.", tableName: "Projects")
                    }
                }
            } else {
                TaskListScaffold(
                    phase: phase,
                    status: lists.status,
                    rowIDs: model.subprojects.map(\.id.rawValue) + openOutline.rowIDs
                        + shownCompleted.map(\.id.rawValue),
                    taskIDs: openOutline.taskIDs + shownCompleted.map(\.id),
                    scrollAnchor: $scrollAnchor
                ) {
                    ContentUnavailableView {
                        Label {
                            Text("No open tasks", tableName: "Projects")
                        } icon: {
                            Image(systemName: "checklist")
                        }
                    } description: {
                        Text("Open tasks in this project show up here.", tableName: "Projects")
                    }
                } rows: {
                    rows
                }
            }
        }
        .navigationTitle(
            model.project.map { Text(verbatim: StructureNamePresentation.text(.project, $0.name)) } ?? Text("Project", tableName: "Projects"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !model.isMissing {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu
                }
            }
        }
        .phoneTaskSelection(lists: lists, rows: model.isMissing ? [] : openOutline.tasks + shownCompleted)
        .onAppear { lists.undo.feedback.project = model }
        .task { await model.run() }
        .onDisappear { quickAdd?.leaveInlineEditor(in: model.projectID) }
        .task(id: showsCompleted) {
            // Observed only while shown.
            if showsCompleted { await completed.run() }
        }
    }

    var body: some View {
        // The stack stays the same view whatever `page` shows. Attached to `page`, an open question or alert
        // was replaced during a server restore by one that looked the same and whose buttons did nothing:
        // the user wasn't told that what they had begun before was not saved (issue #81).
        ZStack {
            page
        }
        .sheet(item: $editor) { route in
            StructureEditorSheet(route: route, structure: lists.structure)
        }
        .sheet(item: $sectionsProject) { project in
            SectionsEditorSheet(project: project, lists: lists)
        }
        .alert(Text("New Section", tableName: "Structure"), isPresented: $addsSection) {
            TextField(text: $newSectionName) {
                Text("Name", tableName: "Structure")
            }
            Button(role: .cancel) {
                newSectionName = ""
            } label: {
                Text("Cancel", tableName: "Structure")
            }
            Button {
                let name = newSectionName
                let shown = namingIn
                newSectionName = ""
                Task {
                    failure = await lists.structure.createSection(in: model.projectID, name: name, enteredFor: shown)
                }
            } label: {
                Text("Add", tableName: "Structure")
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
            Button(role: .cancel) {
                renaming = nil
            } label: {
                Text("Cancel", tableName: "Structure")
            }
            Button {
                let name = renameText
                let shown = namingIn
                renaming = nil
                Task { failure = await lists.structure.renameSection(section, to: name, enteredFor: shown) }
            } label: {
                Text("Rename", tableName: "Structure")
            }
        }
        .encryptedNameRenameAlert($encryptedRename)
        .structureDeletion($deletion, structure: lists.structure) { deleted in
            // The project was deleted from its own screen (issue #393): back to the list
            // it was opened from, where the Undo is on offer.
            if case let .project(project, _) = deleted, project.id == model.projectID, isPresented { dismiss() }
        }
        .structureFailureAlert($failure)
        // The iPad's menu bar commands are dimmed under the editors (audit E-1).
        .coversWindow(
            while: editor != nil || sectionsProject != nil || addsSection || renaming != nil || deletion != nil
                || failure != nil || encryptedRename != nil)
    }

    // MARK: - Drag and drop (issue #336)

    private func heading(_ item: ProjectSectionItem) -> TaskListHeading {
        .section(model.projectID, item.section?.id)
    }

    /// A drop between the rows of `item`. In manual order it lands where it was dropped;
    /// sorted by date or priority, the order shown is not the one stored, so a task from
    /// another heading goes last and one of this heading stays where it is.
    private func drop(_ task: TaskItem, at index: Int, in item: ProjectSectionItem) async {
        if model.sort == .manual {
            _ = await lists.drop(task, at: index, in: item.tasks, heading: heading(item))
        } else if !item.tasks.contains(where: { $0.id == task.id }) {
            _ = await lists.drop(task, onHeading: heading(item), list: item.tasks)
        }
    }

    /// A drop on the heading of `item`, or on its "No open tasks" row: last in it.
    private func dropOnHeading(_ task: TaskItem, _ item: ProjectSectionItem) async {
        _ = await lists.drop(task, onHeading: heading(item), list: item.tasks)
    }

    /// Move to…: the other headings of the project.
    private func moveTargets(for task: TaskItem) -> [TaskMoveTarget] {
        TaskMoveChoices.headings(for: task, in: model.sections).map { item in
            TaskMoveTarget(
                id: item.id,
                title: item.section.map { Text(verbatim: StructureNamePresentation.text(.section, $0.name)) }
                    ?? Text("No Section", tableName: "Projects"),
                move: { task in await dropOnHeading(task, item) })
        }
    }

    /// The open tasks' rows under their headings, worked out once per state. The rows on
    /// screen, Select mode, the keys and the scroll position all take them from here.
    private var openOutline: DayOutline<SectionID?> {
        model.outline(in: lists.tree)
    }

    /// The completed tasks the screen shows: none while Show Completed is off.
    private var shownCompleted: [TaskItem] {
        showsCompleted ? completed.tasks : []
    }

    /// The open list's phase, except that completed tasks shown under an empty project
    /// are content, not "No open tasks".
    private var phase: ListPhase {
        if model.phase == .empty, !shownCompleted.isEmpty { return .content }
        return model.phase
    }

    @ViewBuilder
    private var rows: some View {
        Section {
            ForEach(model.subprojects) { item in
                ProjectListRow(
                    item: item,
                    parentName: lists.projects.name(for: item.project.parentID),
                    indent: CGFloat(min(item.depth, 4)) * indent)
                    .contextMenu {
                        let shown = lists.structure.shown(item.project.id)
                        StructureProjectMenu(
                            project: item.project, shown: shown, rights: lists.structure.rights(of: item.project.id),
                            editor: $editor, deletion: $deletion
                        ) { step in
                            Task { failure = await lists.structure.moveProject(item.project, step, as: shown) }
                        }
                    }
            }
        } header: {
            VStack(alignment: .leading, spacing: 12) {
                // The full name, wrapped: the inline title can't show long names. A shared
                // project has the people symbol after it (issue #159, owner decision Q5).
                if let project = model.project {
                    // `Color.primary`, the label colour: the hierarchical `.primary` is
                    // relative to the header's own secondary style and drew the name grey
                    // (issue #291).
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(projectName: project.name)
                            .font(.title2.bold())
                            .foregroundStyle(Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        if lists.team.isShared(model.projectID) {
                            SharedProjectSymbol()
                        }
                    }
                }
                // A project the user may only view (owner decision Q6): its tasks can't be
                // completed, edited or moved here; the user's own reminders stay possible.
                if lists.team.isReadOnly(model.projectID) {
                    ViewerNote(isArchived: lists.team.isArchived(model.projectID))
                }
                if !model.subprojects.isEmpty {
                    ListHeading(Text("Sub-projects", tableName: "Projects"), symbol: "rectangle.stack")
                }
            }
            .textCase(nil)
        }

        ForEach(model.sections) { item in
            Section {
                if model.isExpanded(item) {
                    let outline = openOutline.rows(of: item.section?.id)
                    // For all rows at once: a row does not plan its moves to know which it has.
                    let order = model.sort == .manual ? model.headingOrders(of: item).all : nil
                    ForEach(outline) { entry in
                        let task = entry.task
                        TaskOutlineRow(entry: entry, tree: lists.tree) {
                            // The title names the project: its tasks show no project
                            // (`TaskRowContext.project`).
                            let project = task.projectID.flatMap { lists.projects.project($0) }
                            TaskListRow(
                                task: task,
                                projectName: project?.name,
                                projectColor: project?.color,
                                labelNames: lists.labels.names(for: task),
                                context: .project(model.projectID),
                                onToggleCompletion: { await model.toggleCompletion(of: task) },
                                onRetrySync: { await lists.status.retryFailedChanges() }
                            )
                            // Drag, Move Up and Move Down in manual order, and Move to… another
                            // heading (issue #336).
                            .taskOrdering(task, lists: lists, heading: order, targets: moveTargets(for: task))
                        }
                    }
                    .taskInsertDestination(lists: lists) { task, index in
                        await drop(task, at: outline.insertionIndex(index, in: item.tasks), in: item)
                    }
                    // The list's own reorder within the heading, in manual order (issue #390).
                    .taskMove(outline.map(\.task), isEnabled: model.sort == .manual) { task, index in
                        await drop(task, at: outline.insertionIndex(index, in: item.tasks), in: item)
                    }
                    SectionCapture(model: model, item: item, lists: lists)
                        .taskDropDestination(lists: lists, isEnabled: lists.acceptsDrop(in: model.projectID)) { task in
                            await dropOnHeading(task, item)
                        }
                }
            } header: {
                if item.showsHeading {
                    ProjectSectionHeader(model: model, item: item)
                    // Rename, Move Up, Move Down and Delete on a long press (issue #389).
                    .sectionHeadingMenu(
                        isEnabled: item.section != nil && rights.canEditSections,
                        of: lists.projects.shown(model.projectID),
                        toggle: { model.toggle(item, quickAdd: quickAdd) }
                    ) {
                        if let section = item.section {
                            sectionMenu(section)
                        }
                    }
                    // A task dropped on the heading goes last in it (issue #336).
                    .taskDropDestination(lists: lists, isEnabled: lists.acceptsDrop(in: model.projectID)) { task in
                        await dropOnHeading(task, item)
                    }
                }
            }
        }

        if showsCompleted, completed.hasLoaded {
            completedSection
        }
    }

    /// The project's completed tasks below the open ones (Show Completed).
    private var completedSection: some View {
        Section {
            if completed.tasks.isEmpty {
                CompletedText.noneInProject
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .accessibilityIdentifier("project-completed-empty")
            } else {
                ForEach(completed.tasks) { task in
                    CompletedTaskRow(
                        lists: lists, task: task, context: .project(model.projectID),
                        onReopen: { _ = await completed.reopen(task, focus: rowFocus) })
                }
                // A page at a time (issue #168).
                if completed.hasMore {
                    CompletedShowMoreButton(model: completed)
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    CompletedText.title.foregroundStyle(DesignColor.headingText)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    // All of the project's completed tasks, those not shown yet included.
                    Text(completed.totalCount, format: .number)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondaryText)
                }
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1)
            }
            .padding(.top, 8)
            .textCase(nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(CompletedText.headingLabel(count: completed.totalCount))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("project-completed-heading")
        }
    }

    /// What the user's role in this project allows (issue #320).
    private var rights: ProjectRights {
        lists.structure.rights(of: model.projectID)
    }

    /// A section heading's actions: Rename, Move Up, Move Down, Delete. Rename of an encrypted
    /// name says why it isn't possible here instead of opening a field (issue #32).
    @ViewBuilder
    private func sectionMenu(_ section: ProjectSection) -> some View {
        // As the menu shows it: what it offers is about this one (issue #81).
        let shown = lists.structure.shown(section.projectID)
        Button {
            if lists.structure.canRename(section) {
                renameText = section.name
                namingIn = lists.structure.shown(section.projectID)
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
        }
        Button {
            Task { failure = await lists.structure.moveSection(section, .up, as: shown) }
        } label: {
            Label {
                Text("Move Up", tableName: "Structure")
            } icon: {
                Image(systemName: "arrow.up")
            }
        }
        Button {
            Task { failure = await lists.structure.moveSection(section, .down, as: shown) }
        } label: {
            Label {
                Text("Move Down", tableName: "Structure")
            } icon: {
                Image(systemName: "arrow.down")
            }
        }
        Divider()
        Button(role: .destructive) {
            deletion = .section(section, shown)
        } label: {
            Label {
                Text("Delete…", tableName: "Structure")
            } icon: {
                Image(systemName: "trash")
            }
        }
    }

    /// The "…" menu's managing items, as far as the user's role allows (issue #320).
    @ViewBuilder
    private var manageItems: some View {
        if let project = model.project {
            let shown = lists.structure.shown(project.id)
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
                .accessibilityIdentifier("project-edit")
            }
            if rights.canEditSections {
                Button {
                    // A name that was typed for an earlier project is never offered for this one.
                    newSectionName = ""
                    namingIn = lists.structure.shown(model.projectID)
                    addsSection = true
                } label: {
                    Label {
                        Text("New Section", tableName: "Structure")
                    } icon: {
                        Image(systemName: "plus.rectangle.on.rectangle")
                    }
                }
                .accessibilityIdentifier("project-new-section")
                Button {
                    sectionsProject = project
                } label: {
                    Label {
                        Text("Sections…", tableName: "Structure")
                    } icon: {
                        Image(systemName: "list.bullet.indent")
                    }
                }
                .accessibilityIdentifier("project-sections")
            }
            if rights.canEditProject {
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
            } else if lists.structure.canRestore(project.id) {
                StructureArchivedProjectMenu(
                    project: project, shown: shown, structure: lists.structure, failure: $failure)
            }
            if rights.canDeleteProject {
                Button(role: .destructive) {
                    deletion = .project(project, shown)
                } label: {
                    Label {
                        Text("Delete…", tableName: "Structure")
                    } icon: {
                        Image(systemName: "trash")
                    }
                }
                .accessibilityIdentifier("project-delete")
            }
        }
    }

    /// The toolbar's "…" menu: Select (issue #366), Show Completed, then the sort order
    /// inside each heading, then the project's managing items.
    private var moreMenu: some View {
        Menu {
            PhoneSelectTasksButton()
            Toggle(isOn: $showsCompleted) {
                Label {
                    CompletedText.showCompleted
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            }
            .accessibilityIdentifier("project-show-completed")
            Picker(selection: $model.sort) {
                ForEach(ProjectTaskSort.allCases, id: \.self) { sort in
                    title(of: sort).tag(sort)
                }
            } label: {
                Label {
                    Text("Sort by", tableName: "Projects")
                } icon: {
                    Image(systemName: "arrow.up.arrow.down")
                }
            }
            .pickerStyle(.menu)
            Divider()
            manageItems
        } label: {
            Label {
                Text("More", tableName: "Projects")
            } icon: {
                Image(systemName: "ellipsis")
            }
        }
        .accessibilityIdentifier("project-more-menu")
        // An open menu never becomes the next owner's (``TaskDetailBreadcrumbMenu``, issue #81).
        .id(lists.projects.shown(model.projectID))
    }

    private func title(of sort: ProjectTaskSort) -> Text {
        switch sort {
        case .manual: Text("Manual", tableName: "Projects")
        case .date: Text("Date", tableName: "Projects")
        case .priority: Text("Priority", tableName: "Projects")
        }
    }
}

extension View {
    /// A section heading's menu on a long press, and its items as VoiceOver actions (issue
    /// #389).
    ///
    /// A `contextMenu` on a list's section header never opens on iPhone: the list offers
    /// context menus for its rows only. So the menu is a `Menu` laid over the heading,
    /// with the same tap action as the button underneath. The menu opens on a long
    /// press, like a context menu. The overlay is hidden from VoiceOver, where the
    /// heading stays one header element that offers the same items as its actions.
    ///
    /// `project` is the section's as the window shows it. With another one it is another menu, so an open
    /// one never becomes the next owner's after a server restore (``TaskDetailBreadcrumbMenu``, issue #81).
    func sectionHeadingMenu<Items: View>(
        isEnabled: Bool, of project: ShownProject?, toggle: @escaping () -> Void,
        @ViewBuilder items: @escaping () -> Items
    ) -> some View {
        modifier(SectionHeadingMenu(isEnabled: isEnabled, project: project, toggle: toggle, items: items))
    }
}

private struct SectionHeadingMenu<Items: View>: ViewModifier {
    let isEnabled: Bool
    let project: ShownProject?
    let toggle: () -> Void
    @ViewBuilder let items: () -> Items

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityActions(items)
                .overlay {
                    Menu {
                        items()
                    } label: {
                        Color.clear
                            .contentShape(Rectangle())
                    } primaryAction: {
                        toggle()
                    }
                    .accessibilityHidden(true)
                    .id(project)
                }
        } else {
            content
        }
    }
}

#Preview("Project with sections") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        ProjectScreen(lists: lists, projectID: "fixture-en-project-work", scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}

#Preview("Project, German, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        ProjectScreen(lists: lists, projectID: "fixture-de-project-home", scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .dynamicTypeSize(PreviewVariant.largestTextSize)
}
#endif
