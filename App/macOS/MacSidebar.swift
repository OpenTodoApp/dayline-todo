#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The sidebar uses the icon family and density selected in Appearance. Projects
/// keeps its progress rings and open counts in every style. Both come from ``TaskLists/counts``,
/// one query for all projects: a row never observes its project's tasks.
/// It is the system's floating glass sidebar of `NavigationSplitView`: no custom background or
/// material.
///
/// The order never changes: the server and the workspace in a header that stays in place
/// (``MacSidebarHeader``, only where there is something to choose), Inbox, Today and Upcoming, the
/// other standard lists, the favorites with several servers, the projects, and what is done with.
/// Which lists show is chosen in ``SidebarEditor``, or hidden from a list's context menu.
///
/// A project's context menu edits it, adds a sub-project, opens its Sections, moves it
/// among its siblings, archives it and deletes it, as far as the user's role allows (issue #320);
/// File › New Project… adds a top-level one. Filters & Labels opens the workspace’s filters
/// and label management.
///
/// With a shared project (issue #159): Assigned to me under Upcoming (owner decision Q3)
/// and the people symbol after a shared project's name (Q5). Today's count leaves out
/// tasks assigned to others, whether or not the list shows them (Q4).
///
/// A task dragged onto the Inbox or a project moves there (issue #336).
///
/// The rows' symbols are decoration and hidden from assistive technology: the title beside
/// each names the list, and the Accessibility Inspector otherwise reports an image
/// without a description, or reads the symbol's name ("tray") before the title (#413).
struct MacSidebar: View {
    @Environment(\.serverAccounts) private var serverAccounts
    private var enrolled: [StoredAccount] { serverAccounts?.session?.enrolledAccounts ?? [] }
    private var preferences: SidebarPreferences { .shared }
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    @Environment(\.openWindow) private var openWindow
    let lists: TaskLists
    @Binding var selection: SidebarItem?
    /// The shell's structure sheets (issue #320).
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    @Binding var sectionsProject: Project?
    @Binding var failure: StructureFailure?
    /// The shell's Combined Lists sheet, which the View menu opens too.
    @Binding var showsCombinedLists: Bool
    /// The shell's sheets for servers and for this sidebar, which the menu bar opens too.
    var actions = MacSidebarActions()
    @Environment(\.serverNavigation) private var serverNavigation
    /// The Archived section is open (issue #418). It starts closed.
    @State private var showsArchived = false
    /// The list that was just hidden, for Undo.
    @State private var hidden: HiddenList?

    var body: some View {
        List(selection: $selection) {
            Section {
                listRow(.inbox, count: lists.inbox.tasks.count) {
                    Label {
                        Text("Inbox", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .inbox, style: sidebarStyle)
                    }
                }
                // A task dropped here leaves its project (issue #336).
                .tasksDropDestination(lists: lists) { tasks in _ = await lists.drop(tasks, on: nil) }
                listRow(.today, count: lists.today.badgeCount) {
                    Label {
                        Text("Today", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .today, style: sidebarStyle)
                    }
                }
                // No count, as in the concept (docs/ux-concept.md §3.3): Upcoming has
                // no end, so a number would say little.
                listRow(.upcoming, count: 0) {
                    Label {
                        Text("Upcoming", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .upcoming, style: sidebarStyle)
                    }
                }
                if lists.team.offersAssignedToMe {
                    listRow(.assigned, count: lists.assigned.tasks.count) {
                        Label {
                            TeamText.assignedToMe
                        } icon: {
                            // The user's own picture when they have one (issue #397).
                            AssignedToMeIcon(diameter: 18)
                                .accessibilityHidden(true)
                        }
                    }
                }
                listRow(.filters, count: 0) {
                    Label {
                        FiltersText.title
                    } icon: {
                        SidebarGlyph(icon: .filters, style: sidebarStyle)
                    }
                }
                listRow(.reporting, count: 0) {
                    Label {
                        ReportingText.title
                    } icon: {
                        SidebarGlyph(icon: .reporting, style: sidebarStyle)
                    }
                }
            }

            if SidebarPreferences.hasSeveralServers(enrolled), let serverAccounts {
                ServerFavoritesSection(
                    accounts: enrolled, preferences: preferences, workspaces: lists.workspaces,
                    combinedLists: $showsCombinedLists, onHideCombinedLists: { hide(.combinedLists) },
                    onCustomize: actions.customize
                ) { ref, workspace in
                    serverNavigation?.open(.init(project: ref, workspace: workspace), accounts: serverAccounts)
                }
            }

            if preferences.shows(.projects, for: enrolled) {
                Section {
                    // The projects' root stands in for the section's heading, and opens the
                    // overview of every project.
                    listRow(.projects, count: 0) {
                        Label {
                            Text("Projects", tableName: "Mac")
                        } icon: {
                            SidebarGlyph(icon: .projects, style: sidebarStyle)
                        }
                    }
                    projects
                }

                // Archived projects (issue #418): a section of its own below Projects, closed
                // until asked for. A row opens the project read-only; it takes no dropped
                // task, and its menu only restores it.
                if !lists.projects.archivedRows.isEmpty {
                    Section(isExpanded: $showsArchived) {
                        ForEach(lists.projects.archivedRows) { archived in
                            row(.project(archived.id), count: lists.counts.counts.count(for: archived.id)) {
                                Label {
                                    Text(projectName: archived.project.name)
                                        .lineLimit(2)
                                } icon: {
                                    ProjectProgressRing(
                                        color: archived.project.color,
                                        progress: lists.counts.counts.progress(for: archived.id)
                                    )
                                    .iconColumn()
                                }
                            }
                            .accessibilityValue(
                                ProjectProgressRing.accessibilityValue(lists.counts.counts.progress(for: archived.id))
                            )
                            .help(Text(verbatim: StructureNamePresentation.text(.project, archived.project.name)))
                            .contextMenu {
                                StructureArchivedProjectMenu(
                                    project: archived.project, shown: lists.structure.shown(archived.id),
                                    structure: lists.structure, failure: $failure)
                            }
                        }
                    } header: {
                        Text("Archived", tableName: "Mac")
                    }
                }

            }
            Section {
                // No count, like Upcoming: the list has no end.
                listRow(.completed, count: 0) {
                    Label {
                        CompletedText.title
                    } icon: {
                        SidebarGlyph(icon: .completed, style: sidebarStyle)
                    }
                }
                listRow(.trash, count: 0) {
                    Label {
                        Text("Trash", tableName: "Trash")
                    } icon: {
                        SidebarGlyph(icon: .trash, style: sidebarStyle)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: preferences.hiddenRows(for: enrolled)) {
            if !preferences.shows(selection?.standardRow, for: enrolled) { selection = .inbox }
        }
        // Rows that scroll under the window's buttons are covered, not only softened: in a
        // small window "Inbox" stayed readable behind them (TestFlight, 2026-12-16), as the
        // iPad's rows did behind its title (issue #382). Below as well: under the softer effect
        // a trace of the last lists showed around Help, most of all in dark mode (issue #57).
        .scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
        .accessibilityIdentifier("sidebar")
        .safeAreaBar(edge: .top, spacing: 0) {
            MacSidebarHeader(workspaces: lists.workspaces, actions: actions) {
                // The previous workspace's project is not in this one.
                if case .project? = selection { selection = .inbox }
            }
        }
        // A bar, not an inset: the system covers the rows that scroll under it, so Help never
        // sits on top of a project's name.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            // One stack: a bar puts several views on top of each other, and the message about a
            // hidden list was drawn over Help.
            VStack(spacing: 0) {
                hiddenListNotice
                helpButton
            }
        }
        // The split view asks how low the column can be without giving it a width. The bars' texts
        // then wrapped after every letter, and with the hint below the header the window's content
        // was taller than the window: the header and Help were outside of it (issue #56). As for
        // the list's column, the window's minimum covers this one.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private var hiddenListNotice: some View {
        if let hidden, !shows(hidden) {
            MacHiddenListNotice(message: ServerText.isHidden(hidden.name)) {
                setShown(true, hidden)
                self.hidden = nil
            } expire: {
                self.hidden = nil
            }
            .id(hidden)
        }
    }

    private var helpButton: some View {
        Button {
            openWindow(id: MacHelpScene.id)
        } label: {
            Label {
                Text("Help", tableName: "Help")
            } icon: {
                SidebarGlyph(icon: .help, style: sidebarStyle)
            }
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityIdentifier("sidebar-help")
    }

    @ViewBuilder
    private var projects: some View {
        switch lists.projects.phase {
        case .loading, .unavailable, .waitingForSignIn:
            // The list column says why; the sidebar stays calm.
            EmptyView()
        case .empty:
            Text("No projects", tableName: "Mac")
                .foregroundStyle(.secondaryText)
                .selectionDisabled()
        case .content where lists.projects.rows.isEmpty:
            // Every project is archived (issue #418): they are in the section below.
            Text("No projects", tableName: "Mac")
                .foregroundStyle(.secondaryText)
                .selectionDisabled()
        case .content:
            // Sub-projects under a disclosure triangle (OutlineGroup).
            OutlineGroup(lists.projects.tree, children: \.children) { node in
                // As the row shows it: a drop is about this one (issue #81).
                let target = lists.projects.shown(node.id)
                row(.project(node.id), count: lists.counts.counts.count(for: node.id)) {
                    Label {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(projectName: node.project.name)
                                .lineLimit(2)
                            if lists.team.isShared(node.id) {
                                SharedProjectSymbol()
                            }
                        }
                    } icon: {
                        ProjectProgressRing(
                            color: node.project.color, progress: lists.counts.counts.progress(for: node.id)
                        )
                        .iconColumn()
                    }
                }
                .accessibilityValue(ProjectProgressRing.accessibilityValue(lists.counts.counts.progress(for: node.id)))
                .accessibilityHint(parentHint(for: node.project))
                // The whole name as a tooltip where a narrow sidebar cuts it (design review M-3).
                .help(Text(verbatim: StructureNamePresentation.text(.project, node.project.name)))
                // A task dropped here moves to the project, with its subtasks (issue #336).
                .tasksDropDestination(lists: lists, isEnabled: lists.acceptsDrop(in: node.id)) { tasks in
                    _ = await lists.drop(tasks, on: target)
                }
                .contextMenu {
                    let shown = lists.structure.shown(node.id)
                    ProjectPinButton(project: node.project, workspace: lists.workspaces.scopeID)
                    StructureProjectMenu(
                        project: node.project,
                        shown: shown,
                        rights: lists.structure.rights(of: node.id),
                        editor: $editor,
                        deletion: $deletion,
                        onSections: { sectionsProject = node.project }
                    ) { step in
                        Task { failure = await lists.structure.moveProject(node.project, step, as: shown) }
                    }
                }
            }
        }
    }

    private func parentHint(for project: Project) -> Text {
        guard let parent = StructureNamePresentation.text(.project, lists.projects.name(for: project.parentID)) else {
            return Text(verbatim: "")
        }
        return Text("Sub-project of \(parent)", tableName: "Mac")
    }

    @ViewBuilder private func row<Content: View>(
        _ item: SidebarItem,
        count: Int,
        @ViewBuilder label: () -> Content
    ) -> some View {
        if preferences.shows(item.standardRow, for: enrolled) {
            label()
                .padding(.vertical, sidebarStyle.rowPadding)
                .badge(count)
                .tag(item)
                .accessibilityIdentifier("sidebar-\(item.rawValue)")
        }
    }

    /// A standard list. Its context menu hides it, or opens the whole choice. The Inbox can't be
    /// hidden: new tasks arrive there.
    private func listRow<Content: View>(
        _ item: SidebarItem,
        count: Int,
        @ViewBuilder label: () -> Content
    ) -> some View {
        row(item, count: count, label: label)
            .contextMenu {
                if let customize = actions.customize {
                    if let list = item.standardRow {
                        Button(ServerText.hide(list.name), systemImage: "eye.slash") { hide(.row(list)) }
                        Divider()
                    }
                    Button(
                        ServerFavoritesText.customizeSidebarAction, systemImage: "slider.horizontal.3",
                        action: customize)
                }
            }
    }

    // MARK: Hiding a list

    private enum HiddenList: Hashable {
        case row(SidebarStandardRow)
        case combinedLists

        var name: String {
            switch self {
            case let .row(row): row.name
            case .combinedLists: ServerText.combinedLists
            }
        }
    }

    private func shows(_ list: HiddenList) -> Bool {
        switch list {
        case let .row(row): preferences.isShown(row)
        case .combinedLists: preferences.showsCombinedLists
        }
    }

    private func setShown(_ isShown: Bool, _ list: HiddenList) {
        switch list {
        case let .row(row): preferences.setShown(isShown, row: row)
        case .combinedLists: preferences.setShowsCombinedLists(isShown)
        }
    }

    private func hide(_ list: HiddenList) {
        setShown(false, list)
        hidden = list
        AccessibilityNotification.Announcement(ServerText.isHidden(list.name)).post()
    }
}

/// "“Reporting” is hidden." with Undo, above Help for a moment after a list was hidden from its
/// own menu. Undo is beside the message where both fit on one line, otherwise below it: then the
/// message has the sidebar's whole width and as many lines as it needs, in every language. With
/// VoiceOver it stays until the next one: Undo has to be reached first.
struct MacHiddenListNotice: View {
    let message: String
    let undo: () -> Void
    let expire: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                text
                Spacer(minLength: 0)
                undoButton
            }
            VStack(alignment: .leading, spacing: 6) {
                text
                undoButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .task(id: voiceOverEnabled) {
            guard !voiceOverEnabled else { return }
            try? await Task.sleep(for: TransientUIDuration.undoForLaunch)
            if !Task.isCancelled { expire() }
        }
    }

    private var text: some View {
        Text(verbatim: message)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("sidebar-hidden-message")
    }

    private var undoButton: some View {
        Button(action: undo) {
            Text("Undo", tableName: "Mac")
        }
        .controlSize(.small)
        .accessibilityIdentifier("sidebar-hidden-undo")
    }
}
#endif
