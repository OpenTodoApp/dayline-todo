import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Every project on one page, to find, open and manage them: a filter by name, a switch to
/// the archived ones only, Add Project, and each project with the completed share of its own
/// tasks as a bar and a percentage ("—" without tasks, or before the history has loaded).
/// Sub-projects are indented under their parent at every depth.
///
/// The Mac shows it for the sidebar's Projects row, the iPhone from the Projects tab's
/// toolbar. A row opens its project; its "…" button and its context menu are the
/// role-aware ``StructureProjectMenu``, so a viewer's and an archived project have neither.
///
/// The window (or ``ProjectOverviewDestination`` on iPhone) presents the sheets the bindings
/// ask for.
struct ProjectOverviewScreen: View {
    let lists: TaskLists
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    @Binding var sectionsProject: Project?
    @Binding var failure: StructureFailure?
    #if os(macOS)
    /// Selects the project in the sidebar.
    let onOpen: (ProjectID) -> Void
    /// The row the arrow keys are on; Return opens it.
    @State private var highlighted: ProjectID?
    #endif

    @State private var query = ""
    @State private var archivedOnly = false

    static var title: Text { Text("Project Overview", tableName: "ProjectOverview") }

    private var items: [ProjectListItem] {
        ProjectOutline.overview(
            projects: lists.projects.projects, counts: lists.counts.counts, query: query, archivedOnly: archivedOnly)
    }

    private var isFiltering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: - Platform layouts

    #if os(iOS)
    var body: some View {
        let items = self.items
        TaskListScaffold(
            phase: lists.projects.phase,
            status: lists.status,
            rowIDs: items.map(\.id.rawValue),
            scrollAnchor: .constant(nil),
            kind: .navigation
        ) {
            noProjects
        } rows: {
            Section {
                archivedToggle
            }
            Section {
                rows(items)
            }
        }
        .searchable(text: $query, prompt: Text("Filter Projects", tableName: "Mac"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { addButton }
        }
        .navigationTitle(Self.title)
    }
    #else
    var body: some View {
        switch lists.projects.phase {
        case .loading:
            MacLocalLoadingList(status: lists.status)
        case .waitingForSignIn:
            WaitingForSignInView()
        case let .unavailable(error):
            MacUnavailableView(error: error) { await lists.status.retryFailedChanges() }
        case .empty:
            VStack(spacing: 0) {
                banners
                noProjects
            }
        case .content:
            VStack(spacing: 0) {
                banners
                controls
                Divider()
                list(items)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("project-overview")
        }
    }

    @ViewBuilder
    private var banners: some View {
        if lists.status.localDataNotice != nil {
            MacLocalDataBanner(status: lists.status)
                .padding([.horizontal, .top])
        }
        if let notice = lists.status.restoreAccessNotice {
            MacRestoreAccessNoticeBanner { await lists.status.dismissRestoreAccessNotice(notice) }
                .padding([.horizontal, .top])
        }
        if let notice = lists.status.stoppedMoveNotice {
            MacStoppedMoveNoticeBanner { await lists.status.dismissStoppedMoveNotice(notice) }
                .padding([.horizontal, .top])
        }
        if let notice = lists.status.purgeNotice {
            MacPurgeNoticeBanner(notice: notice) { await lists.status.dismissPurgeNotice() }
                .padding([.horizontal, .top])
        }
        if let banner = lists.status.banner {
            MacStatusBanner(banner: banner) { await lists.status.retryFailedChanges() }
                .padding([.horizontal, .top])
        }
    }

    /// The filter and Add Project above the switch, so the narrowest window fits them.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                TextField(text: $query) {
                    Text("Filter Projects", tableName: "Mac")
                }
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .accessibilityIdentifier("project-overview-filter")
                Spacer(minLength: 0)
                addButton
            }
            archivedToggle
        }
        .padding()
    }

    private func list(_ items: [ProjectListItem]) -> some View {
        List(selection: $highlighted) {
            rows(items)
        }
        .onKeyPress(.return) {
            guard let highlighted, items.contains(where: { $0.id == highlighted }) else { return .ignored }
            onOpen(highlighted)
            return .handled
        }
        .accessibilityIdentifier("project-overview-list")
    }
    #endif

    // MARK: - Controls

    private var addButton: some View {
        Button {
            editor = .newProject(parent: nil)
        } label: {
            Label {
                Text("Add Project", tableName: "Structure")
            } icon: {
                Image(systemName: "plus")
            }
        }
        // A symbol only in the toolbar: the pointer's tooltip names it (audit F-20).
        .help(Text("Add Project", tableName: "Structure"))
        .accessibilityIdentifier("project-overview-add")
    }

    private var archivedToggle: some View {
        Toggle(isOn: $archivedOnly) {
            Text("Archived projects only", tableName: "ProjectOverview")
        }
        .accessibilityIdentifier("project-overview-archived")
    }

    private var noProjects: some View {
        ContentUnavailableView {
            Label {
                Text("No projects", tableName: "Projects")
            } icon: {
                Image(systemName: "rectangle.stack")
                    .accessibilityHidden(true)
            }
        } actions: {
            addButton
                .buttonStyle(.borderedProminent)
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func rows(_ items: [ProjectListItem]) -> some View {
        if items.isEmpty {
            Group {
                if isFiltering {
                    ContentUnavailableView.search(text: query)
                } else if archivedOnly {
                    ContentUnavailableView {
                        Label {
                            Text("No archived projects", tableName: "ProjectOverview")
                        } icon: {
                            Image(systemName: "archivebox")
                                .accessibilityHidden(true)
                        }
                    }
                } else {
                    // Every project is archived.
                    noProjects
                }
            }
            .frame(maxWidth: .infinity)
            .selectionDisabled()
        } else {
            ForEach(items) { item in
                row(item)
            }
        }
    }

    private func row(_ item: ProjectListItem) -> some View {
        let rights = lists.structure.rights(of: item.id)
        let isManaged = archivedOnly
            ? lists.structure.canRestore(item.id)
            : rights.canEditProject || rights.canEditSections || rights.canDeleteProject || lists.structure.canArchive(item.id)
        // Never the stored value of an encrypted name (issue #32).
        let manageTitle = Text(
            "Manage \(StructureNamePresentation.text(.project, item.project.name))", tableName: "ProjectOverview")
        return HStack(spacing: 8) {
            link(item)
            Menu {
                menu(item.project, rights)
            } label: {
                Label {
                    manageTitle
                } icon: {
                    Image(systemName: "ellipsis")
                        .frame(minWidth: Self.menuSize, minHeight: Self.menuSize)
                        .contentShape(.rect)
                }
                .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.borderless)
            .help(manageTitle)
            .fixedSize()
            // A project the user may not manage keeps the column, so the bars line up.
            .opacity(isManaged ? 1 : 0)
            .disabled(!isManaged)
            .accessibilityHidden(!isManaged)
            .accessibilityIdentifier("project-overview-menu-\(item.id.rawValue)")
        }
        .contextMenu { menu(item.project, rights) }
    }

    #if os(iOS)
    private static let menuSize: CGFloat = 44
    #else
    private static let menuSize: CGFloat = 24
    #endif

    @ViewBuilder
    private func menu(_ project: Project, _ rights: ProjectRights) -> some View {
        if archivedOnly {
            StructureArchivedProjectMenu(project: project, structure: lists.structure, failure: $failure)
        } else {
            StructureProjectMenu(
                project: project, rights: rights, editor: $editor, deletion: $deletion,
                onSections: { sectionsProject = project },
                onMove: { step in
                    Task { failure = await lists.structure.moveProject(project, step) }
                }
            )
        }
    }

    /// The row's content as a link to the project.
    private func link(_ item: ProjectListItem) -> some View {
        let isShared = lists.team.isShared(item.id)
        // Never the stored value of an encrypted name (issue #32).
        let shownName = StructureNamePresentation.text(.project, item.project.name)
        let content = ProjectOverviewRow(
            item: item,
            isShared: isShared,
            // The parent isn't above a row of the flat lists, so it is named.
            parentName: isFiltering || archivedOnly
                ? StructureNamePresentation.text(.project, lists.projects.name(for: item.project.parentID)) : nil)
        return Group {
            #if os(iOS)
            NavigationLink(value: ListRoute.project(item.id)) { content }
                .navigationLinkIndicatorVisibility(.hidden)
            #else
            Button {
                onOpen(item.id)
            } label: {
                content.contentShape(.rect)
            }
            .buttonStyle(.plain)
            #endif
        }
        .accessibilityLabel(
            isShared
                ? Text("\(Text(verbatim: shownName)), \(TeamText.sharedProject)", tableName: "Projects")
                : Text(verbatim: shownName))
        .accessibilityInputLabels([Text(verbatim: shownName)])
        .accessibilityValue(ProjectOverviewRow.accessibilityValue(item))
        .accessibilityHint(
            StructureNamePresentation.text(.project, lists.projects.name(for: item.project.parentID))
                .map { Text("Sub-project of \($0)", tableName: "Projects") }
                ?? Text(verbatim: ""))
        .accessibilityIdentifier("project-overview-row-\(item.id.rawValue)")
    }
}

/// A project's dot, name and progress. On the Mac the bar is beside the name; on iPhone, with
/// its narrow rows and large text sizes, below it.
private struct ProjectOverviewRow: View {
    let item: ProjectListItem
    let isShared: Bool
    let parentName: String?

    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var percentWidth: CGFloat = 48

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            ProjectColorDot(item.project.color)
            #if os(iOS)
            VStack(alignment: .leading, spacing: 6) {
                name
                progress
            }
            #else
            name
            Spacer(minLength: 8)
            progress
                .frame(minWidth: 90, idealWidth: 180, maxWidth: 200)
            #endif
        }
        .padding(.leading, CGFloat(min(item.depth, 4)) * indent)
        .padding(.vertical, 4)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(projectName: item.project.name)
                    .foregroundStyle(.primary)
                if isShared {
                    SharedProjectSymbol()
                }
            }
            if let parentName {
                Text("Sub-project of \(parentName)", tableName: "Projects")
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var progress: some View {
        HStack(spacing: 8) {
            if let share = item.shownProgress {
                ProgressView(value: share)
                    .progressViewStyle(.linear)
                Text(share, format: .percent.precision(.fractionLength(0)))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryText)
                    .frame(minWidth: percentWidth, alignment: .trailing)
            } else {
                Spacer(minLength: 0)
                Text(verbatim: "—")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
                    .frame(minWidth: percentWidth, alignment: .trailing)
            }
        }
    }

    /// What VoiceOver reads for the bar, and for the dash.
    static func accessibilityValue(_ item: ProjectListItem) -> Text {
        if let share = item.shownProgress { return ProjectProgressRing.accessibilityValue(share) }
        return item.progress == nil
            ? Text("Progress unknown", tableName: "ProjectOverview")
            : Text("No tasks", tableName: "ProjectOverview")
    }
}

#if os(iOS)
/// The overview as the Projects tab pushes it, with its own sheets and dialogs.
struct ProjectOverviewDestination: View {
    let lists: TaskLists
    @State private var editor: StructureEditorRoute?
    @State private var deletion: StructureDeletion?
    @State private var sectionsProject: Project?
    @State private var failure: StructureFailure?

    var body: some View {
        ProjectOverviewScreen(
            lists: lists, editor: $editor, deletion: $deletion, sectionsProject: $sectionsProject, failure: $failure
        )
        .sheet(item: $editor) { route in
            StructureEditorSheet(route: route, structure: lists.structure)
        }
        .sheet(item: $sectionsProject) { project in
            SectionsEditorSheet(project: project, lists: lists)
        }
        .structureDeletion($deletion, structure: lists.structure)
        .structureFailureAlert($failure)
        // The iPad's menu bar commands are dimmed under the editors (audit E-1).
        .coversWindow(while: editor != nil || sectionsProject != nil || deletion != nil || failure != nil)
    }
}

#Preview("Project overview, German") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        ProjectOverviewDestination(lists: lists)
    }
    .task { await lists.run() }
    .environment(\.locale, Locale(identifier: "de_DE"))
}
#endif
