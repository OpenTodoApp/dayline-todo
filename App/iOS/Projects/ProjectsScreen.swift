#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The Projects tab (docs/design.md "Information architecture"; docs/ux-concept.md §3.2):
/// Assigned to me while the account shares a project (issue #159), then an inset-grouped
/// list of the projects in server order, each with its progress ring, the people symbol when
/// it is shared, and its open count, then the labels with their tag in the label's colour,
/// then the Completed list (#89; without projects and labels, a button in the empty state,
/// #168). With two or more workspaces the workspace switcher is the first row (issue #196).
///
/// Design review P-1 to P-4: the projects have no "Projects" heading under the large
/// title of the same name. A parent project's row opens its list (›) like every other
/// row, and a disclosure triangle before it shows or hides its sub-projects (two levels;
/// deeper ones on the project's screen), as in Files and Reminders
/// (``ProjectOutline/rows(_:collapsed:)``). Dots and tags share one icon column
/// (``IconColumn``). The note on where projects come from is the list's last line.
///
/// Managing (issue #320): "+" adds a project or a label; a row's context menu and swipe
/// actions edit and delete it (projects also get a sub-project and Move Up/Down), and Edit
/// drags projects and labels into order. What a shared project's role does not allow is
/// not offered (``StructureModel/rights(of:)``). Labels are managed here, in their section
/// of this tab, rather than in Settings: docs/ux-concept.md §3.2 puts them in the Projects
/// tab, and a change is seen where the label is listed. The toolbar's Project Overview
/// lists every project at every depth with its progress (``ProjectOverviewScreen``).
///
struct ProjectsScreen: View {
    let lists: TaskLists
    @Binding var scrollAnchor: String?

    @State private var model: ProjectsOverviewModel
    /// Top-level projects whose sub-projects are folded away. All start open.
    @State private var collapsed: Set<ProjectID> = []
    /// The Archived section is open (issue #418). It starts folded away.
    @State private var showsArchived = false
    @State private var showsCombinedLists = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The project or label editor, while open (issue #320).
    @State private var editor: StructureEditorRoute?
    @State private var deletion: StructureDeletion?
    @State private var failure: StructureFailure?

    /// - Parameter model: A model that already observes, for a snapshot whose first layout
    ///   has every row; the screen makes its own otherwise.
    init(lists: TaskLists, scrollAnchor: Binding<String?>, model: ProjectsOverviewModel? = nil) {
        self.lists = lists
        _scrollAnchor = scrollAnchor
        _model = State(initialValue: model ?? lists.projectsOverviewModel())
    }

    @Environment(\.serverAccounts) private var accounts

    private var enrolled: [StoredAccount] { accounts?.session?.enrolledAccounts ?? [] }

    private func shows(_ row: SidebarStandardRow) -> Bool {
        SidebarPreferences.shared.shows(row, for: enrolled)
    }

    private var projectsPhase: ListPhase {
        guard model.phase == .empty, let session = accounts?.session, session.enrolledAccounts.count > 1,
            !ServerFavorites.shared.rows(for: session.enrolledAccounts).isEmpty
        else { return model.phase }
        return .content
    }

    private var filtersLink: some View {
        NavigationLink(value: ListRoute.filters) {
            Label { FiltersText.title } icon: { Image(systemName: "square.grid.2x2") }
        }
        .accessibilityIdentifier("projects-filters")
    }

    private var reportingLink: some View {
        NavigationLink(value: ListRoute.reporting) {
            Label { ReportingText.title } icon: { Image(systemName: "chart.bar") }
        }
        .accessibilityIdentifier("projects-reporting")
    }

    var body: some View {
        TaskListScaffold(
            phase: projectsPhase,
            status: lists.status,
            rowIDs: model.rowIDs,
            scrollAnchor: $scrollAnchor,
            kind: .navigation
        ) {
            ContentUnavailableView {
                Label {
                    Text("No projects", tableName: "Projects")
                } icon: {
                    Image(systemName: "rectangle.stack")
                }
            } description: {
                Text("Projects and labels you create in OpenTodo show up here.", tableName: "Projects")
            } actions: {
                Button {
                    editor = .newProject(parent: nil)
                } label: {
                    Text("New Project…", tableName: "Structure")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("projects-empty-new-project")
                if shows(.filters) { filtersLink }
                if shows(.reporting) { reportingLink }
                // Completed tasks need no project (issue #168): the list stays reachable.
                if shows(.completed) { CompletedListRow().buttonStyle(.bordered) }
                if shows(.trash) { trashLink.buttonStyle(.bordered) }
                // A workspace without projects and labels can still be left.
                if enrolled.count > 1 {
                    ServerSwitcher(workspaces: lists.workspaces)
                    CombinedListsButton(presentation: $showsCombinedLists)
                    SidebarEditButton(accounts: enrolled)
                } else if lists.workspaces.isVisible {
                    WorkspaceSwitcher(model: lists.workspaces)
                        .buttonStyle(.bordered)
                        .fixedSize()
                }
            }
        } rows: {
            if enrolled.count > 1 {
                ServerSidebar(
                    workspaces: lists.workspaces, combinedLists: $showsCombinedLists, keepsOpenMenu: true)
            }
            if shows(.filters) { filtersLink }
            if shows(.reporting) { reportingLink }
            // The workspace switcher (issue #196), only with two or more workspaces. Every
            // tab shows the chosen workspace; the shell closes what the tabs still have open
            // from the previous one (PhoneShell).
            if lists.workspaces.isVisible, enrolled.count < 2 {
                Section {
                    WorkspaceSwitcher(model: lists.workspaces)
                }
            }
            // Assigned to me (issue #159, owner decision Q3), while the account shares a
            // project: the iPhone's place for a list next to Today and Upcoming.
            if shows(.assigned), lists.team.offersAssignedToMe {
                Section {
                    AssignedListRow(count: lists.assigned.tasks.count)
                }
            }
            if shows(.projects), !model.items.isEmpty {
                // No heading: the large title already says Projects (design review P-1).
                let rows = ProjectOutline.rows(model.items, collapsed: collapsed)
                let hasDisclosures = model.items.contains { !$0.children.isEmpty }
                Section {
                    ForEach(rows) { row in
                        projectRow(row, hasDisclosures: hasDisclosures)
                    }
                    .onMove { source, destination in
                        guard let from = source.first,
                            let move = ProjectOutline.siblingMove(in: rows, from: from, to: destination)
                        else { return }
                        moveProject(
                            in: move.siblings.map(\.project), from: IndexSet(integer: move.from), to: move.to)
                    }
                }
            }
            if !model.labels.isEmpty {
                Section {
                    ForEach(model.labels) { label in
                        LabelListRow(label: label, count: model.labelCount(for: label.id))
                            .contextMenu {
                                StructureLabelMenu(label: label, editor: $editor, deletion: $deletion) { step in
                                    Task { failure = await lists.structure.moveLabel(label, step) }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    deletion = .label(label)
                                } label: {
                                    Label {
                                        Text("Delete", tableName: "Structure")
                                    } icon: {
                                        Image(systemName: "trash")
                                    }
                                }
                                Button {
                                    editor = .editLabel(label)
                                } label: {
                                    Label {
                                        Text("Edit…", tableName: "Structure")
                                    } icon: {
                                        Image(systemName: "pencil")
                                    }
                                }
                                .tint(.blue)
                            }
                    }
                    .onMove { source, destination in
                        let labels = model.labels
                        guard let from = source.first,
                            let step = ManualOrder.Step.dropped(labels.map(\.id.rawValue), from: from, to: destination)
                        else { return }
                        Task { failure = await lists.structure.moveLabel(labels[from], step) }
                    }
                } header: {
                    Text("Labels", tableName: "Projects")
                }
            }
            // Archived projects (issue #418): below the projects and labels, folded away
            // until asked for. One opens like any project, read-only; it can be
            // restored, and is not otherwise managed, ordered or offered as a place for a task.
            if shows(.projects), !model.archivedItems.isEmpty {
                Section {
                    ArchivedProjectsToggle(count: model.archivedItems.count, isExpanded: $showsArchived)
                    if showsArchived {
                        ForEach(model.archivedItems) { item in
                            ProjectListRow(item: item)
                                .contextMenu { restoreAction(item.project) }
                                .swipeActions(edge: .trailing) { restoreAction(item.project).tint(.blue) }
                        }
                    }
                }
            }
            // The review list (issue #89), after Projects and Labels; the note on where
            // they come from ends the list (design review P-4).
            Section {
                if shows(.completed) { CompletedListRow() }
                if shows(.trash) { trashLink }
            } footer: {
                footer
            }
        }
        .navigationTitle(Text("Projects", tableName: "Projects"))
        .toolbar {
            // Every project with its progress, to find and manage them; on the leading side,
            // as Add, Edit and the account fill the trailing one.
            ToolbarItem(placement: .topBarLeading) {
                NavigationLink(value: ListRoute.projectOverview) {
                    Label {
                        ProjectOverviewScreen.title
                    } icon: {
                        Image(systemName: "chart.bar.horizontal.page")
                    }
                }
                .accessibilityIdentifier("projects-open-overview")
            }
            ToolbarItem(placement: .topBarTrailing) {
                addMenu
            }
            if !model.items.isEmpty || !model.labels.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    EditButton()
                        .accessibilityIdentifier("projects-edit")
                }
            }
        }
        .combinedListsSheet(isPresented: $showsCombinedLists)
        .sheet(item: $editor) { route in
            StructureEditorSheet(route: route, structure: lists.structure)
        }
        .structureDeletion($deletion, structure: lists.structure)
        .structureFailureAlert($failure)
        // The iPad's menu bar commands are dimmed under the editors (audit E-1).
        .coversWindow(while: showsCombinedLists || editor != nil || deletion != nil || failure != nil)
        .task { await model.run() }
    }

    /// Restore, for an archived project the user may restore (issue #418).
    private func restoreAction(_ project: Project) -> some View {
        StructureArchivedProjectMenu(project: project, structure: lists.structure, failure: $failure)
    }

    private var trashLink: some View {
        NavigationLink(value: ListRoute.trash) {
            Label {
                Text("Trash", tableName: "Trash")
            } icon: {
                Image(systemName: "trash")
            }
        }
        .accessibilityIdentifier("projects-open-trash")
    }

    /// "+": a new project or a new label (issue #320).
    private var addMenu: some View {
        Menu {
            Button {
                editor = .newProject(parent: nil)
            } label: {
                Label {
                    Text("New Project…", tableName: "Structure")
                } icon: {
                    Image(systemName: "folder.badge.plus")
                }
            }
            .accessibilityIdentifier("projects-new-project")
            Button {
                editor = .newLabel
            } label: {
                Label {
                    Text("New Label…", tableName: "Structure")
                } icon: {
                    Image(systemName: "tag")
                }
            }
            .accessibilityIdentifier("projects-new-label")
        } label: {
            Label {
                Text("Add", tableName: "Structure")
            } icon: {
                Image(systemName: "plus")
            }
        }
        .accessibilityIdentifier("projects-add-menu")
    }

    /// A project's context menu and swipe actions, as far as the user's role allows.
    private func managed(_ row: some View, _ project: Project) -> some View {
        let rights = lists.structure.rights(of: project.id)
        return row
            .contextMenu {
                ProjectPinButton(project: project, workspace: lists.workspaces.scopeID)
                StructureProjectMenu(
                    project: project, rights: rights, editor: $editor, deletion: $deletion
                ) { step in
                    Task { failure = await lists.structure.moveProject(project, step) }
                }
            }
            .swipeActions(edge: .trailing) {
                if rights.canDeleteProject {
                    Button(role: .destructive) {
                        deletion = .project(project)
                    } label: {
                        Label {
                            Text("Delete", tableName: "Structure")
                        } icon: {
                            Image(systemName: "trash")
                        }
                    }
                }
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
                    .tint(.blue)
                }
            }
            .moveDisabled(!rights.canEditProject)
    }

    /// A drag in Edit mode among the shown siblings: placed next to its shown neighbour.
    private func moveProject(in siblings: [Project], from source: IndexSet, to destination: Int) {
        guard let from = source.first,
            let step = ManualOrder.Step.dropped(siblings.map(\.id.rawValue), from: from, to: destination)
        else { return }
        Task { failure = await lists.structure.moveProject(siblings[from], step) }
    }

    /// The width of the disclosure triangle's column (design review P-2).
    private static let disclosureWidth: CGFloat = 24

    /// A row of the projects: a parent with the disclosure triangle before its link, a
    /// sub-project indented under its parent's name, or a project without sub-projects.
    /// While any project has sub-projects, every top-level row keeps the triangle's
    /// column, so the dots line up.
    @ViewBuilder
    private func projectRow(_ row: ProjectOutlineRow, hasDisclosures: Bool) -> some View {
        let item = row.item
        let column = hasDisclosures ? Self.disclosureWidth : 0
        if row.parentID != nil {
            managed(
                ProjectListRow(item: item, parentName: model.parentName(of: item.project), indent: IconColumn.width)
                    .padding(.leading, column),
                item.project)
        } else if !item.children.isEmpty {
            managed(
                HStack(spacing: 0) {
                    disclosure(item)
                    ProjectListRow(item: item)
                },
                item.project)
        } else {
            managed(ProjectListRow(item: item).padding(.leading, column), item.project)
        }
    }

    /// The triangle that shows or hides a parent's sub-projects; the rest of the row opens
    /// the parent's list. Its hit area reaches into the row's leading margin, 44 pt wide.
    private func disclosure(_ item: ProjectListItem) -> some View {
        let isExpanded = !collapsed.contains(item.id)
        let name = StructureNamePresentation.text(.project, item.project.name)
        return Button {
            withAnimation(reduceMotion ? nil : .snappy) {
                if isExpanded {
                    collapsed.insert(item.id)
                } else {
                    collapsed.remove(item.id)
                }
            }
        } label: {
            // The accent, as iOS draws outline disclosures: `.secondary`
            // inside a borderless button is a pale tint below 3:1.
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                // Towards the trailing edge while closed, also right to left (audit H-15).
                .flipsForRightToLeftLayoutDirection(true)
                .frame(width: Self.disclosureWidth)
                .frame(minHeight: 44)
                .padding(.leading, 20)
                .contentShape(.rect)
                .padding(.leading, -20)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(
            isExpanded
                ? Text("Hide Sub-projects of \(name)", tableName: "Projects")
                : Text("Show Sub-projects of \(name)", tableName: "Projects"))
        .accessibilityIdentifier("project-disclosure-\(item.id.rawValue)")
    }

    private var footer: some View {
        ProjectsFooter()
    }
}

/// Under the projects and labels. At accessibility sizes its words stay whole (issue
/// #268): with a workspace's short list the footer is on screen there (issue #196).
private struct ProjectsFooter: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // A verbatim text of the resolved string (a localized one still hyphenates,
            // docs/design.md "Whole words"), in the footer's own size, set here so the
            // words are measured in it (the list's footer style is not in the environment).
            let footer = String(
                localized: "Projects, sections and labels come from your OpenTodo server.", table: "Projects")
            Text(verbatim: footer)
                .keepsWordsWhole(footer)
                .font(.footnote)
        } else {
            Text("Projects, sections and labels come from your OpenTodo server.", tableName: "Projects")
        }
    }
}

/// A project in a list: progress ring, full name, open count, and a link to its screen.
/// VoiceOver reads the name and the count ("Work, 10 open tasks"); the ring is hidden
/// from it, so the colour never stands alone.
struct ProjectListRow: View {
    let item: ProjectListItem
    /// The parent's name, for a sub-project (VoiceOver hint).
    var parentName: String?
    /// Indent for sub-projects (under the parent's name in the Projects list, deeper
    /// levels on a project's screen).
    var indent: CGFloat = 0

    @Environment(\.scrollTracker) private var tracker
    @Environment(\.teamModel) private var team

    /// The project is shared: the people symbol follows its name (issue #159).
    private var isShared: Bool { team?.isShared(item.id) ?? false }

    private var progressValue: Text {
        let progress = ProjectProgressRing.accessibilityValue(item.progress)
        guard item.hiddenSubprojectCount > 0 else { return progress }
        let hidden = Text("\(item.hiddenSubprojectCount) more sub-projects", tableName: "Projects")
        return item.progress == nil ? hidden : Text("\(progress), \(hidden)")
    }

    /// The name as shown and read: an encrypted one is its placeholder (issue #32).
    private var shownName: String { StructureNamePresentation.text(.project, item.project.name) }

    var body: some View {
        NavigationLink(value: ListRoute.project(item.id)) {
            ProjectsListRowContent(name: shownName, count: item.openCount) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(projectName: item.project.name)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if isShared {
                            SharedProjectSymbol()
                        }
                    }
                    if item.hiddenSubprojectCount > 0 {
                        Text("\(item.hiddenSubprojectCount) more sub-projects", tableName: "Projects")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } icon: {
                ProjectProgressRing(color: item.project.color, progress: item.progress)
                    .iconColumn()
            }
            .padding(.leading, indent)
        }
        .accessibilityLabel(
            isShared
                ? Text(
                    "\(ProjectsText.nameAndCount(shownName, count: item.openCount)), \(TeamText.sharedProject)",
                    tableName: "Projects")
                : ProjectsText.nameAndCount(shownName, count: item.openCount))
        // Voice Control: the name as shown, without the count the label adds (issue #413).
        .accessibilityInputLabels([Text(verbatim: shownName)])
        .accessibilityValue(
            progressValue
        )
        .accessibilityHint(
            StructureNamePresentation.text(.project, parentName)
                .map { Text("Sub-project of \($0)", tableName: "Projects") } ?? Text(verbatim: ""))
        .accessibilityIdentifier("project-row-\(item.id.rawValue)")
        .id(item.id.rawValue)
        .onAppear { tracker?.appeared(item.id.rawValue) }
        .onDisappear { tracker?.disappeared(item.id.rawValue) }
    }
}

/// The row that shows or hides the archived projects (issue #418): an archive box,
/// "Archived", how many there are and a chevron that turns when the section is open.
struct ArchivedProjectsToggle: View {
    /// How many projects are archived.
    let count: Int
    @Binding var isExpanded: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .snappy) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    Text("Archived", tableName: "Projects")
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "archivebox")
                        .foregroundStyle(.secondaryText)
                        .iconColumn()
                }
                Spacer(minLength: 8)
                Text(count, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    // Towards the trailing edge while closed, also right to left (audit H-15).
                    .flipsForRightToLeftLayoutDirection(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isExpanded
                ? Text("Hide Archived Projects", tableName: "Projects")
                : Text("Show Archived Projects", tableName: "Projects"))
        .accessibilityValue(Text(count, format: .number))
        // Voice Control: "Archived", as shown (issue #413).
        .accessibilityInputLabels([Text("Archived", tableName: "Projects")])
        .accessibilityIdentifier("projects-archived-toggle")
    }
}

/// A label in the Projects list: its tag in the label's colour, the name and the number
/// of open tasks carrying it. Opens the label's screen.
private struct LabelListRow: View {
    let label: TaskLabel
    /// `nil` until known.
    let count: Int?

    @Environment(\.scrollTracker) private var tracker

    /// The name as shown and read: an encrypted one is its placeholder (issue #32).
    private var shownName: String { StructureNamePresentation.text(.label, label.name) }

    var body: some View {
        NavigationLink(value: ListRoute.label(label.id)) {
            ProjectsListRowContent(name: shownName, count: count) {
                Text(labelName: label.name)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                // The same icon column as a project's ring (design
                // review P-3): a list of names, not of tags.
                Image(systemName: "tag")
                    .font(.footnote)
                    .foregroundStyle(UserColorStyle(label.color))
                    .iconColumn()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(
            count.map { ProjectsText.nameAndCount(shownName, count: $0) } ?? Text(verbatim: shownName))
        .accessibilityInputLabels([Text(verbatim: shownName)])
        .accessibilityIdentifier("label-row-\(label.id.rawValue)")
        .id(label.id.rawValue)
        .onAppear { tracker?.appeared(label.id.rawValue) }
        .onDisappear { tracker?.disappeared(label.id.rawValue) }
    }
}

/// The inside of a project or label row: the icon, the name and the number of open
/// tasks side by side. At accessibility text sizes the name has a line of its own, the
/// row's whole width, and the icon and the count follow below it (issue #268): beside
/// them, a long name broke inside its first word ("Reno-vation", "Zu-hause").
private struct ProjectsListRowContent<Title: View, Icon: View>: View {
    /// The name, to measure its words.
    let name: String
    /// Open tasks; none shown when `nil` or zero.
    let count: Int?
    let title: Title
    let icon: Icon

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(name: String, count: Int?, @ViewBuilder title: () -> Title, @ViewBuilder icon: () -> Icon) {
        self.name = name
        self.count = count
        self.title = title()
        self.icon = icon()
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                title
                    .keepsWordsWhole(name)
                HStack(alignment: .center, spacing: 8) {
                    icon
                    countText
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    title
                } icon: {
                    icon
                }
                Spacer(minLength: 8)
                countText
            }
        }
    }

    @ViewBuilder
    private var countText: some View {
        if let count, count > 0 {
            Text(count, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondaryText)
        }
    }
}

/// The Assigned to me row (issue #159): the user's picture or a person symbol (issue
/// #397), the list's name and the number of open tasks assigned to the user; opens the
/// list.
private struct AssignedListRow: View {
    let count: Int

    private var name: String { String(localized: "Assigned to me", table: "Teams") }

    var body: some View {
        NavigationLink(value: ListRoute.assigned) {
            ProjectsListRowContent(name: name, count: count) {
                TeamText.assignedToMe
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                // The user's own picture when they have one (issue #397).
                AssignedToMeIcon()
                    .iconColumn()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityLabel(ProjectsText.nameAndCount(name, count: count))
        .accessibilityInputLabels([TeamText.assignedToMe])
        .accessibilityIdentifier("projects-assigned-row")
    }
}

/// The Completed row (issue #89): a green check, as in docs/ux-concept.md §4.4, and a
/// link to the Completed list. No count: the list has no end, so a number would say
/// little (as for Upcoming).
private struct CompletedListRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationLink(value: ListRoute.completed) {
            Label {
                // At accessibility sizes "Completed" beside its symbol is kept whole, one
                // or two sizes smaller if need be (issue #268), as the project rows are.
                if dynamicTypeSize.isAccessibilitySize {
                    let title = String(localized: "Completed", table: "Completed")
                    Text(verbatim: title)
                        .foregroundStyle(.primary)
                        .keepsWordsWhole(title)
                } else {
                    CompletedText.title
                        .foregroundStyle(.primary)
                }
            } icon: {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(.green)
                    .iconColumn()
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("projects-completed-row")
    }
}

/// Texts shared by the Projects screens (string table `Projects`).
enum ProjectsText {
    /// "Work, 10 open tasks": what VoiceOver reads for a project, label or heading.
    static func nameAndCount(_ name: String, count: Int) -> Text {
        Text("\(Text(verbatim: name)), \(openTasks(count))", tableName: "Projects")
    }

    /// "10 open tasks", "1 open task", "no open tasks" (lowercase: it follows a name).
    static func openTasks(_ count: Int) -> Text {
        Text("\(count) open tasks", tableName: "Projects")
    }
}

#Preview("Projects") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        ProjectsScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
}

#Preview("Projects, German, dark, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        ProjectsScreen(lists: lists, scrollAnchor: .constant(nil))
    }
    .task { await lists.run() }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .previewVariant(PreviewVariant(colorScheme: .dark, dynamicTypeSize: PreviewVariant.largestTextSize))
}
#endif
