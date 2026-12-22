#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The sidebar uses the icon family and density selected in Appearance. Projects
/// keeps its progress rings and open counts in every style.
/// The workspace switcher sits above them all (issue #196). It is the system's floating glass sidebar of
/// `NavigationSplitView`: no custom background or material.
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
    let counts: ProjectCountsModel
    @Binding var selection: SidebarItem?
    /// The shell's structure sheets (issue #320).
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    @Binding var sectionsProject: Project?
    @Binding var failure: StructureFailure?
    /// The shell's Combined Lists sheet, which the View menu opens too.
    @Binding var showsCombinedLists: Bool
    /// The Archived section is open (issue #418). It starts closed.
    @State private var showsArchived = false

    var body: some View {
        List(selection: $selection) {
            ServerSidebar(workspaces: lists.workspaces, combinedLists: $showsCombinedLists) {
                if case .project? = selection { selection = .inbox }
            }

            Section {
                row(.inbox, count: lists.inbox.tasks.count) {
                    Label {
                        Text("Inbox", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .inbox, style: sidebarStyle)
                    }
                }
                // A task dropped here leaves its project (issue #336).
                .tasksDropDestination(lists: lists) { tasks in _ = await lists.drop(tasks, onProject: nil) }
                row(.today, count: lists.today.badgeCount) {
                    Label {
                        Text("Today", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .today, style: sidebarStyle)
                    }
                }
                // No count, as in the concept (docs/ux-concept.md §3.3): Upcoming has
                // no end, so a number would say little.
                row(.upcoming, count: 0) {
                    Label {
                        Text("Upcoming", tableName: "Mac")
                    } icon: {
                        SidebarGlyph(icon: .upcoming, style: sidebarStyle)
                    }
                }
                row(.filters, count: 0) {
                    Label { FiltersText.title } icon: {
                        SidebarGlyph(icon: .filters, style: sidebarStyle)
                    }
                }
                row(.reporting, count: 0) {
                    Label { ReportingText.title } icon: {
                        SidebarGlyph(icon: .reporting, style: sidebarStyle)
                    }
                }
                if lists.team.offersAssignedToMe {
                    row(.assigned, count: lists.assigned.tasks.count) {
                        Label {
                            TeamText.assignedToMe
                        } icon: {
                            // The user's own picture when they have one (issue #397).
                            AssignedToMeIcon(diameter: 18)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }

            if preferences.shows(.projects, for: enrolled) {
                Section {
                    // The projects' root stands in for the section's heading, and opens the
                    // overview of every project.
                    row(.projects, count: 0) {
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
                            row(.project(archived.id), count: counts.count(for: archived.id) ?? 0) {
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
                                    project: archived.project, structure: lists.structure, failure: $failure)
                            }
                        }
                    } header: {
                        Text("Archived", tableName: "Mac")
                    }
                }

            }
            Section {
                // No count, like Upcoming: the list has no end.
                row(.completed, count: 0) {
                    Label {
                        CompletedText.title
                    } icon: {
                        SidebarGlyph(icon: .completed, style: sidebarStyle)
                    }
                }
                row(.trash, count: 0) {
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
        // iPad's rows did behind its title (issue #382).
        .scrollEdgeEffectStyle(.hard, for: .top)
        .accessibilityIdentifier("sidebar")
        // A bar, not an inset: the system fades the rows that scroll under it, so Help never
        // sits on top of a project's name.
        .safeAreaBar(edge: .bottom, spacing: 0) {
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
                row(.project(node.id), count: counts.count(for: node.id) ?? 0) {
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
                    _ = await lists.drop(tasks, onProject: node.id)
                }
                .contextMenu {
                    ProjectPinButton(project: node.project, workspace: lists.workspaces.scopeID)
                    StructureProjectMenu(
                        project: node.project,
                        rights: lists.structure.rights(of: node.id),
                        editor: $editor,
                        deletion: $deletion,
                        onSections: { sectionsProject = node.project }
                    ) { step in
                        Task { failure = await lists.structure.moveProject(node.project, step) }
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
}
#endif
