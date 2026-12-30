#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The regular-width layout (an iPad, the iPhone Duo open, the largest iPhones in landscape;
/// issue #314): the system's split view with its glass sidebar, the list beside it and the
/// open task in an inspector, as on the Mac.
///
/// The split view is balanced: the sidebar takes its own space, so nothing of the list is ever
/// under it, in portrait either (issue #382). Where the window has no room for the sidebar, the
/// list and a task, the sidebar goes away while the task is open (``WideSidebarVisibility``).
///
/// With several servers or workspaces the account stands above the sidebar's lists, by name
/// (``AccountSidebarHeader``), and moves to the list's bar while the sidebar is hidden. The
/// order and the choice of the rows are the user's (``SidebarPreferences``): the Inbox is
/// always first; Completed, Trash and Help stay in the footer.
///
/// It shares ``NavigationState`` with the tab bar's layout (``PhoneTabs``), which keeps the
/// list, the open task and the search text across resizing and folding.
struct WideSidebarLayout: View {
    @Environment(\.serverAccounts) private var serverAccounts
    @Environment(\.serverNavigation) private var serverNavigation
    @Environment(\.shellSheets) private var sheets
    private var enrolled: [StoredAccount] { serverAccounts?.session?.enrolledAccounts ?? [] }
    private var preferences: SidebarPreferences { .shared }
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    let lists: TaskLists
    @Binding var navigation: NavigationState
    let account: SignedInAccount?
    /// The Add task and Undo bar, or `nil` where there is nothing to add to (Trash).
    let accessory: PhoneAccessory?
    /// Keeps the open detail across layouts; `nil` outside the shell.
    let continuity: TaskDetailContinuity?
    let onOpenTask: @MainActor (TaskID) -> Void
    let onShowSettings: () -> Void
    /// The window's remembered sidebar choice (the shell's scene storage).
    @Binding private var prefersSidebar: Bool
    /// A new choice until ``prefersSidebar`` has it, one update later (``columnVisibility(width:)``).
    @State private var reportedSidebar: Bool?
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The inspector's width grows with the text, as far as the window allows
    /// (``WideSidebarVisibility/inspectorWidth``; audit E-6).
    @ScaledMetric(relativeTo: .body) private var scaledInspectorWidth = WideSidebarVisibility.usualInspectorWidth
    /// The shell's list actions, which close the inspector too.
    @Environment(\.wideTaskList) private var wide
    @State private var model: ProjectsOverviewModel
    @State private var showsHelp = false
    @State private var projectsOpen = true
    @State private var labelsOpen = false
    @State private var archiveOpen = false
    /// The heading the arrow keys stopped on, which keeps the shown list (audit E-9).
    @State private var keyboardHeading: SidebarGroup?

    /// - Parameter overview: A model that already observes, for a snapshot whose first
    ///   layout has every row; the layout makes its own otherwise.
    init(
        lists: TaskLists,
        navigation: Binding<NavigationState>,
        account: SignedInAccount?,
        accessory: PhoneAccessory?,
        overview: ProjectsOverviewModel? = nil,
        continuity: TaskDetailContinuity? = nil,
        prefersSidebar: Binding<Bool> = .constant(true),
        onOpenTask: @escaping @MainActor (TaskID) -> Void,
        onShowSettings: @escaping () -> Void
    ) {
        self.lists = lists
        _navigation = navigation
        self.account = account
        self.accessory = accessory
        self.continuity = continuity
        _prefersSidebar = prefersSidebar
        if case .label? = navigation.wrappedValue.wideSidebarItem { _labelsOpen = State(initialValue: true) }
        _model = State(initialValue: overview ?? lists.projectsOverviewModel())
        self.onOpenTask = onOpenTask
        self.onShowSettings = onShowSettings
    }

    var body: some View {
        // Decide both columns from the same proposal, before installing the split view.
        // Feeding the measured split view back into @State reconfigured its navigation
        // stack during the first frame, even when the visible columns did not change.
        GeometryReader { proxy in
            if proxy.size.width > 0 {
                splitView(width: proxy.size.width, isShort: proxy.size.height > 0 && proxy.size.height < 680)
            }
        }
        .onChange(of: reportedSidebar) { _, reported in
            guard let reported else { return }
            prefersSidebar = reported
            reportedSidebar = nil
        }
        .onChange(of: model.archivedItems, initial: true) {
            if case let .project(id) = shownItem, model.archivedItems.contains(where: { $0.id == id }) {
                archiveOpen = true
            }
        }
        .sheet(isPresented: $showsHelp) {
            SidebarHelpSheet()
        }
        .coversWindow(while: showsHelp)
        .task { await model.run() }
        // The bar offers Add Task on every list of the column (``CaptureEmptyState``).
        .environment(\.showsCaptureAccessory, accessory != nil)
    }

    private func layout(width: CGFloat) -> WideSidebarVisibility {
        var layout = WideSidebarVisibility(prefersSidebar: reportedSidebar ?? prefersSidebar)
        layout.inspectorChanged(isShown: navigation.openTask != nil)
        layout.layoutChanged(
            width: Double(width), sidebarWidth: Double(sidebarWidth), inspectorWidth: scaledInspectorWidth)
        return layout
    }

    private func splitView(width: CGFloat, isShort: Bool) -> some View {
        let visibility = layout(width: width)
        return NavigationSplitView(columnVisibility: columnVisibility(width: width)) {
            sidebar(isShort: isShort)
                .navigationSplitViewColumnWidth(min: 240, ideal: sidebarWidth, max: max(360, sidebarWidth))
        } detail: {
            let item = shownItem
            // The system inspector can cover the list even when both columns fit.
            // Keep the list interactive so a tap selects the next task directly.
            HStack(spacing: 0) {
                column(item, sidebarShown: visibility.isShown).id(item)
                if let task = navigation.openTask {
                    Divider()
                    inspector(task)
                        .frame(width: visibility.inspectorWidth)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    // MARK: - The sidebar

    private var sidebarWidth: CGFloat { typeSize.isAccessibilitySize ? 384 : 288 }

    /// The split view reports the system's button here, and also a sidebar that it hides itself
    /// while the window turns to compact width. Nothing tells the two apart yet: the window and
    /// its size class are still the old ones. But that turn takes this layout away in the same
    /// update. So a report stays in the layout's own state first, and only a layout that is
    /// still there passes it on to the window's storage (issue #56).
    private func columnVisibility(width: CGFloat) -> Binding<NavigationSplitViewVisibility> {
        Binding {
            layout(width: width).isShown ? .all : .detailOnly
        } set: { new in
            // Beside an open task there may be no room: the user asked for the lists.
            var visibility = layout(width: width)
            let before = visibility.prefersSidebar
            let closeInspector = visibility.userChanged(to: new != .detailOnly)
            if visibility.prefersSidebar != before { reportedSidebar = visibility.prefersSidebar }
            if closeInspector { navigation.inspectWideTask(nil) }
        }
    }

    /// The shown list's row, or the heading the arrow keys stopped on.
    private var selection: Binding<SidebarRow?> {
        Binding {
            keyboardHeading.map(SidebarRow.heading) ?? .item(shownItem)
        } set: { row in
            switch row {
            case let .item(item)?:
                keyboardHeading = nil
                navigation = navigation.selectingWideSidebarItem(item)
            case let .heading(group)?:
                keyboardHeading = group
            case nil:
                break
            }
        }
    }

    /// The arrow keys walk through the rows and the headings; on a heading, or on Projects,
    /// the right arrow opens the group and the left arrow closes it. The space bar and
    /// Return open or close a heading's group.
    private func openOrClose(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty, !FirstResponder.isEditingText else { return .ignored }
        let group: Binding<Bool>
        switch keyboardHeading {
        case .labels?:
            guard !model.labels.isEmpty else { return .ignored }
            group = $labelsOpen
        case .archived?:
            guard !model.archivedItems.isEmpty else { return .ignored }
            group = $archiveOpen
        case nil:
            guard shownItem == .projects, !model.items.isEmpty,
                press.key == .rightArrow || press.key == .leftArrow
            else { return .ignored }
            group = $projectsOpen
        }
        switch press.key {
        case .rightArrow: group.wrappedValue = true
        case .leftArrow: group.wrappedValue = false
        default: group.wrappedValue.toggle()
        }
        return .handled
    }

    /// What the header and the list's title name.
    private var place: AccountPlace {
        AccountPlace(account: account, accounts: serverAccounts, workspaces: lists.workspaces)
    }

    private var header: some View {
        SteadyMenuRow {
            AccountSidebarHeader(
                account: account, hasSyncProblem: lists.status.banner != nil, place: place,
                workspaces: lists.workspaces, onShowSettings: onShowSettings
            )
            .equatable()
        }
    }

    private func sidebar(isShort: Bool) -> some View {
        // Pinned above the lists, except where whole names at an accessibility text size would
        // take a short window's height from them.
        let scrollsHeader = isShort && typeSize.isAccessibilitySize
        return List(selection: selection) {
            if place.offersMenu, scrollsHeader { header.selectionDisabled() }
            destinations(isShort: isShort)
            favorites
            groups
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .space, .return], phases: .down, action: openOrClose)
        .onChange(of: shownItem) { keyboardHeading = nil }
        .onChange(of: preferences.hiddenRows(for: enrolled)) {
            if keyboardHeading == .archived, !preferences.shows(.projects, for: enrolled) { keyboardHeading = nil }
            if !preferences.shows(shownItem.standardRow, for: enrolled) {
                navigation = navigation.selectingWideSidebarItem(.inbox)
            }
        }
        .listStyle(.sidebar)
        .environment(\.defaultMinListRowHeight, 44)
        .safeAreaBar(edge: .top) {
            if place.offersMenu, !scrollsHeader {
                header
                    .padding(.horizontal, Spacing.s)
                    .padding(.bottom, Spacing.xs)
            }
        }
        .safeAreaBar(edge: .bottom) {
            Group {
                if isShort || typeSize.isAccessibilitySize {
                    footerIcons.padding(.horizontal, Spacing.m)
                } else {
                    footer.padding(.horizontal, Spacing.l)
                }
            }
            .padding(.vertical, isShort ? 0 : 6)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The rows the user shows, in the user's order, without what the footer has.
    private var orderedRows: [SidebarStandardRow] {
        preferences.orderedRows(for: enrolled, compact: false).filter { row in
            row != .completed && row != .trash && preferences.shows(row, for: enrolled, compact: false)
        }
    }

    /// The Inbox, the rows above the projects, and Search.
    private func destinations(isShort: Bool) -> some View {
        Section {
            row(.inbox, "inbox", Text("Inbox"), .inbox, lists.counts.badge(for: .inbox))
                .contextMenu { CustomizeSidebarButton() }
                .taskDropDestination(lists: lists) { task in _ = await lists.drop(task, on: nil) }
            ForEach(orderedRows.prefix { $0 != .projects }, id: \.self) { row in standardRow(row) }
            if let sheets, preferences.hasCombinedListsRow(in: serverAccounts?.session) {
                combinedLists(sheets)
            }
            if !isShort && !typeSize.isAccessibilitySize {
                link(.search, "search", Text("Search")) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondaryText)
                }
            }
        }
    }

    @ViewBuilder private func standardRow(_ standard: SidebarStandardRow) -> some View {
        Group {
            switch standard {
            case .today:
                row(.today, "today", Text("Today"), .today, lists.counts.badge(for: .today))
            case .upcoming:
                row(.upcoming, "upcoming", Text("Upcoming"), .upcoming)
            case .assigned:
                if lists.team.offersAssignedToMe {
                    link(.assigned, "assigned", TeamText.assignedToMe, lists.assigned.tasks.count) {
                        AssignedToMeIcon().keepsColorOnSelection()
                    }
                }
            case .filters:
                row(.filters, "filters", FiltersText.title, .filters)
            case .reporting:
                row(.reporting, "reporting", ReportingText.title, .reporting)
            case .projects, .completed, .trash:
                EmptyView()
            }
        }
        .contextMenu { CustomizeSidebarButton() }
    }

    /// A row of its own for the user who chose it; the account menu always has it.
    private func combinedLists(_ sheets: ShellSheets) -> some View {
        Button {
            sheets.showsCombinedLists = true
        } label: {
            line(Text("Combined Lists", tableName: "Servers"), 0) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(sidebarStyle.tint(for: .projects))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .pointerHighlight()
        // While the server changes. It stays in its place.
        .disabled(serverAccounts?.session?.canShowCombinedLists != true)
        .selectionDisabled()
        .contextMenu { CustomizeSidebarButton() }
        .accessibilityIdentifier("wide-sidebar-combined")
    }

    /// The favorite projects of every server, below the lists.
    @ViewBuilder private var favorites: some View {
        if let serverAccounts, enrolled.count > 1 {
            ServerFavoritesSection(
                accounts: enrolled, workspaces: lists.workspaces, onCustomize: { sheets?.editsSidebar = true },
                open: { ref, workspace in
                    serverNavigation?.open(.init(project: ref, workspace: workspace), accounts: serverAccounts)
                })
        }
    }

    @ViewBuilder private var groups: some View {
        if orderedRows.contains(.projects) {
            Section {
                HStack(spacing: 0) {
                    line(Text("Projects"), 0) { SidebarGlyph(icon: .projects, style: sidebarStyle) }
                        .marked("projects", isSelected: shownItem == .projects)
                    if !model.items.isEmpty {
                        Button {
                            projectsOpen.toggle()
                        } label: {
                            Image(systemName: projectsOpen ? "chevron.down" : "chevron.forward")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondaryText)
                        .pointerHighlight()
                        .accessibilityLabel(Text("Projects", tableName: "Projects"))
                        .accessibilityValue(Text(projectsOpen ? "Expanded" : "Collapsed", tableName: "QuickAdd"))
                        .accessibilityIdentifier("wide-group-projects")
                    }
                }
                .contextMenu { CustomizeSidebarButton() }
                .tag(SidebarRow.item(.projects))
                if projectsOpen {
                    ForEach(projectRows) { row in
                        // As the row shows it: a drop is about this one (issue #81).
                        let target = lists.projects.shown(row.id)
                        projectLink(row.item)
                            .padding(.leading, row.parentName == nil ? 0 : 14)
                            .accessibilityHint(
                                row.parentName.map { Text("Sub-project of \($0)", tableName: "Projects") }
                                    ?? Text(verbatim: "")
                            )
                            .tag(SidebarRow.item(.project(row.id)))
                            .taskDropDestination(lists: lists, isEnabled: lists.acceptsDrop(in: row.id)) { task in
                                _ = await lists.drop(task, on: target)
                            }
                    }
                }
            }
        }
        let below = orderedRows.drop { $0 != .projects }.dropFirst()
        if !below.isEmpty {
            Section {
                ForEach(below, id: \.self) { row in standardRow(row) }
            }
        }
        Section {
            heading(.labels, Text("Labels", tableName: "Projects"), model.labels.count, $labelsOpen)
            if labelsOpen {
                ForEach(model.labels) { label in
                    link(
                        .label(label.id), "label-\(label.id.rawValue)", Text(labelName: label.name),
                        model.labelCount(for: label.id) ?? 0
                    ) {
                        SidebarLabelIcon(color: label.color).keepsColorOnSelection()
                    }
                }
            }
            // They go with the projects, as on the Mac.
            if orderedRows.contains(.projects) {
                heading(.archived, Text("Archived", tableName: "Projects"), model.archivedItems.count, $archiveOpen)
                if archiveOpen {
                    ForEach(model.archivedItems) { item in projectLink(item) }
                }
            }
        }
    }

    /// A project, sub-project or archived project: its progress ring in its colour, its name and
    /// its open tasks, whatever the icon style and the width.
    private func projectLink(_ item: ProjectListItem) -> some View {
        link(.project(item.id), "project-\(item.id.rawValue)", Text(projectName: item.project.name), item.openCount) {
            ProjectProgressRing(color: item.project.color, progress: item.progress)
                .keepsColorOnSelection()
        }
        .accessibilityValue(ProjectProgressRing.accessibilityValue(item.progress))
        .contextMenu { ProjectPinButton(project: item.project, workspace: lists.workspaces.scopeID) }
    }

    /// Arrow keys stop only on headings that can expand, keeping the shown list.
    private func heading(_ group: SidebarGroup, _ title: Text, _ count: Int, _ open: Binding<Bool>) -> some View {
        let label = HStack(spacing: 8) {
            title.font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(count, format: .number).font(.subheadline).monospacedDigit()
            if count > 0 {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.forward")
                    .accessibilityHidden(true)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondaryTextOnFill)
        .frame(minHeight: 44)
        .contentShape(Rectangle())

        return Group {
            if count == 0 {
                // A section with no rows has no disclosure action or keyboard stop.
                label.accessibilityElement(children: .combine)
                    .selectionDisabled()
            } else {
                Button {
                    open.wrappedValue.toggle()
                } label: {
                    label
                }
                .buttonStyle(.plain)
                .pointerHighlight()
                .tag(SidebarRow.heading(group))
                .accessibilityValue(Text(open.wrappedValue ? "Expanded" : "Collapsed", tableName: "QuickAdd"))
            }
        }
        .accessibilityAddTraits(keyboardHeading == group ? [.isHeader, .isSelected] : .isHeader)
        .accessibilityIdentifier("wide-group-\(group.rawValue)")
    }

    /// Completed, Trash and Help stay in reach under the rows. They are outside the list's
    /// selection, so they are buttons that look like its rows: the selection starts 16 pt from
    /// the sidebar's edge and the icon another 16 pt in, as in the list.
    private var footer: some View {
        VStack(spacing: 2) {
            if preferences.shows(.completed, for: enrolled) {
                footerRow(.completed, "wide-sidebar-completed", CompletedText.title, .completed)
            }
            if preferences.shows(.trash, for: enrolled) {
                footerRow(.trash, "wide-sidebar-trash", Text("Trash", tableName: "Trash"), .trash)
            }
            footerRow(nil, "sidebar-help", Text("Help", tableName: "Help"), .help)
        }
    }

    private func footerRow(_ item: WideSidebarItem?, _ id: String, _ title: Text, _ icon: SidebarIcon) -> some View {
        footerButton(item, id) {
            line(title, 0) { SidebarGlyph(icon: icon, style: sidebarStyle) }
                .padding(.horizontal, Spacing.l)
                .frame(minHeight: 44)
        }
    }

    private var footerIcons: some View {
        HStack {
            footerIcon(.search, "wide-sidebar-search", Text("Search")) { Image(systemName: "magnifyingglass") }
            if preferences.shows(.completed, for: enrolled) {
                footerIcon(.completed, "wide-sidebar-completed", CompletedText.title) {
                    SidebarGlyph(icon: .completed, style: sidebarStyle)
                }
            }
            if preferences.shows(.trash, for: enrolled) {
                footerIcon(.trash, "wide-sidebar-trash", Text("Trash", tableName: "Trash")) {
                    SidebarGlyph(icon: .trash, style: sidebarStyle)
                }
            }
            footerIcon(nil, "sidebar-help", Text("Help", tableName: "Help")) {
                SidebarGlyph(icon: .help, style: sidebarStyle)
            }
        }
    }

    private func footerIcon<Icon: View>(
        _ item: WideSidebarItem?, _ id: String, _ title: Text, @ViewBuilder icon: () -> Icon
    ) -> some View {
        footerButton(item, id) { icon().frame(maxWidth: .infinity, minHeight: 44) }
            .accessibilityLabel(title)
    }

    /// - Parameter item: The list to show, or `nil` for Help.
    private func footerButton<Content: View>(
        _ item: WideSidebarItem?, _ id: String, @ViewBuilder label: () -> Content
    ) -> some View {
        let isSelected = item != nil && item == shownItem
        return Button {
            if let item { navigation = navigation.selectingWideSidebarItem(item) } else { showsHelp = true }
        } label: {
            label()
                .fontWeight(isSelected ? .semibold : .regular)
                .background(isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.clear), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .pointerHighlight(cornerRadius: 22)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func row(_ item: WideSidebarItem, _ id: String, _ title: Text, _ icon: SidebarIcon, _ count: Int = 0)
        -> some View
    {
        link(item, id, title, count) { SidebarGlyph(icon: icon, style: sidebarStyle) }
    }

    /// A row of the list: the system selects it, marks it and moves through the rows with the
    /// arrow keys.
    private func link<Icon: View>(
        _ item: WideSidebarItem, _ id: String, _ title: Text, _ count: Int = 0, @ViewBuilder icon: () -> Icon
    ) -> some View {
        line(title, count, icon: icon)
            .marked(id, isSelected: item == shownItem)
            .tag(SidebarRow.item(item))
    }

    private func line<Icon: View>(_ title: Text, _ count: Int, @ViewBuilder icon: () -> Icon) -> some View {
        let badge = Text(count, format: .number).font(.subheadline).monospacedDigit().foregroundStyle(.secondaryText)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        icon()
                        Spacer()
                        if count > 0 { badge }
                    }
                    title.fixedSize(horizontal: false, vertical: true)
                        // VoiceOver: the name before the count, as at the other sizes.
                        .accessibilitySortPriority(1)
                }
                .padding(.vertical, 6)
            } else {
                HStack(spacing: 10) {
                    icon().frame(width: 26)
                    title.lineLimit(1)
                    Spacer(minLength: 0)
                    if count > 0 { badge.fixedSize() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// A project of the sidebar; `parentName` for a sub-project.
    private struct ProjectRow: Identifiable, Sendable {
        let item: ProjectListItem
        let parentName: String?
        var id: ProjectID { item.id }
    }

    private var projectRows: [ProjectRow] {
        model.items.flatMap { item in
            // Never the stored value of an encrypted name (issue #32).
            let parentName = StructureNamePresentation.text(.project, item.project.name) as String
            return [ProjectRow(item: item, parentName: nil)]
                + item.children.map { ProjectRow(item: $0, parentName: parentName) }
        }
    }

    // MARK: - The list column

    /// The chosen list with what it has pushed. An inline title leaves the column for tasks.
    private func column(_ item: WideSidebarItem, sidebarShown: Bool) -> some View {
        let bar = WideCaptureBar(accessory: accessory)
        let place = place
        // The sidebar's header has the account and its name; without it the list's bar does.
        let headerShown = sidebarShown && place.offersMenu
        let listPlace = headerShown ? nil : place
        return NavigationStack(path: path(item)) {
            root(item, place: listPlace)
                .navigationBarTitleDisplayMode(sidebarShown ? .inline : .automatic)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NotificationBell(lists: lists, onOpen: onOpenTask)
                    }
                    if !headerShown {
                        AccountToolbarItem(
                            account: account, hasSyncProblem: lists.status.banner != nil, place: place,
                            workspaces: lists.workspaces, textSize: typeSize, action: onShowSettings)
                    }
                }
                .parentCompletionOffer(lists.parentOffer)
                .wideCaptureBar(bar)
                .phoneListRoutes(
                    lists: lists, onOpenTask: onOpenTask, anchor: anchor, captureBar: bar, continuity: continuity,
                    place: listPlace)
        }
        .environment(\.taskListLeadingMargin, sidebarShown ? 20 : nil)
        .taskRowActionsHost(lists: lists)
        // Rows that scroll under the title or the Add Task bar are covered, not only
        // softened: they stayed readable behind "Today" and its date (issue #382) and
        // through the bar (owner, 2026-12-13).
        .scrollEdgeEffectStyle(.hard, for: [.top, .bottom])
    }

    /// The chosen list. It names `place` below its title; `nil` while the sidebar does.
    @ViewBuilder
    private func root(_ item: WideSidebarItem, place: AccountPlace?) -> some View {
        switch item {
        case .inbox:
            InboxScreen(lists: lists, scrollAnchor: anchor(.inbox)).environment(\.accountPlace, place)
        case .today:
            TodayScreen(lists: lists, scrollAnchor: anchor(.today)).environment(\.accountPlace, place)
        case .upcoming:
            UpcomingScreen(lists: lists, scrollAnchor: anchor(.upcoming)).environment(\.accountPlace, place)
        case .reporting:
            ReportingView(lists: lists, onOpen: onOpenTask).id(lists.owner).namesPlaceAbove(place)
        case .filters:
            FiltersAndLabelsView(lists: lists, onOpen: onOpenTask).namesPlaceAbove(place)
        case .assigned:
            AssignedScreen(lists: lists, scrollAnchor: anchor(.assigned)).namesPlace(place)
        case .search:
            SearchScreen(lists: lists, query: searchQuery).environment(\.accountPlace, place)
        case let .project(id):
            ProjectScreen(lists: lists, projectID: id, scrollAnchor: anchor(.project(id))).namesPlace(place)
        case let .label(id):
            LabelScreen(lists: lists, labelID: id, scrollAnchor: anchor(.label(id))).namesPlace(place)
        case .completed:
            CompletedScreen(lists: lists, scrollAnchor: anchor(.completed)).namesPlace(place)
        case .trash:
            TrashScreen(lists: lists).namesPlaceAbove(place)
        case .projects:
            // The sidebar beside it has the favorites and Combined Lists.
            ProjectsScreen(lists: lists, scrollAnchor: anchor(.projects), isBesideSidebar: true)
                .environment(\.accountPlace, place)
        }
    }

    /// The sidebar row that shows the current list; Projects while its own list is open.
    private var shownItem: WideSidebarItem { navigation.wideSidebarItem ?? .projects }

    /// What `item`'s stack has pushed, without the open task. A stack that is going away
    /// must not write its path into the list that replaced it.
    private func path(_ item: WideSidebarItem) -> Binding<[ListRoute]> {
        Binding {
            shownItem == item ? navigation.wideColumnPath : []
        } set: { path in
            if shownItem == item { navigation.setWideColumnPath(path) }
        }
    }

    private func anchor(_ list: ListKey) -> Binding<String?> {
        Binding {
            navigation.scrollAnchor(for: list)
        } set: { anchor in
            navigation.setScrollAnchor(anchor, for: list)
        }
    }

    private var searchQuery: Binding<String> {
        Binding {
            lists.search.query
        } set: { query in
            lists.search.query = query
            navigation.searchQuery = query
        }
    }

    // MARK: - The inspector

    private func inspector(_ task: TaskID) -> some View {
        NavigationStack {
            TaskDetailScreen(
                lists: lists, taskID: task, initialTask: lists.knownTask(task), continuity: continuity
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        navigation.inspectWideTask(nil)
                    } label: {
                        Label {
                            Text("Close Task", tableName: "Pad")
                        } icon: {
                            Image(systemName: "xmark")
                        }
                    }
                    .accessibilityIdentifier("wide-inspector-close")
                }
            }
        }
        .id(task)
        .environment(\.closeTaskDetail, wide.map { CloseTaskDetailAction($0) })
    }
}

/// A group of the sidebar with a heading of its own.
private enum SidebarGroup: String {
    case labels, archived
}

/// A row the sidebar's selection can stand on: a list's row, or a group's heading.
private enum SidebarRow: Hashable {
    case item(WideSidebarItem)
    case heading(SidebarGroup)
}

extension View {
    /// What every sidebar row has in common: its identifier, the pointer's highlight and
    /// being read as selected.
    fileprivate func marked(_ id: String, isSelected: Bool) -> some View {
        fontWeight(isSelected ? .semibold : .regular)
            .pointerHighlight()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("wide-sidebar-\(id)")
    }
}

/// A label's icon in the sidebar: the tag symbol in the label's colour. The symbol is
/// coloured as an image (`alwaysOriginal`), which the sidebar shows as it is instead of
/// in its tint; it stays a symbol, so the sidebar sizes and places it like every other
/// row's. A label without a colour of its own has the secondary label colour.
private struct SidebarLabelIcon: View {
    let color: String?

    var body: some View {
        if let symbol = UIImage(systemName: "tag.fill") {
            Image(uiImage: symbol.withTintColor(tint, renderingMode: .alwaysOriginal))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "tag.fill")
        }
    }

    private var tint: UIColor {
        guard let parsed = UserColor.parse(color) else { return .secondaryLabel }
        return UIColor(red: parsed.red, green: parsed.green, blue: parsed.blue, alpha: 1)
    }
}

/// The Add Task and Undo bar of the regular-width layout's list column (issue #382).
///
/// It sits in the bottom bar slot (`safeAreaBar`) of each list of the column, the root
/// and the pushed ones, like "Complete the parent too?": the list's content ends above it,
/// so the last row scrolls clear of the bar, and rows that scroll under it get the scroll
/// edge effect instead of showing through the glass. The bar is one Liquid Glass capsule.
/// In Select mode the selection toolbar takes its place in the same glass container, and
/// the capsule morphs into the toolbar's buttons (``SelectionBarSlot``, WP-18).
struct WideCaptureBar {
    /// The bar's content, or `nil` where the bar is off (a task detail, Trash).
    let accessory: PhoneAccessory?
}

extension View {
    /// The wide layout's Add Task and Undo bar below this list; nothing with `nil` (the
    /// tab bar's layout, whose accessory sits on the tab bar).
    @ViewBuilder
    func wideCaptureBar(_ bar: WideCaptureBar?) -> some View {
        if let bar {
            modifier(WideCaptureBarHost(bar: bar))
        } else {
            self
        }
    }
}

private struct WideCaptureBarHost: ViewModifier {
    let bar: WideCaptureBar
    /// Select mode's bar, which takes the Add Task capsule's place so the two don't stack
    /// (audit E-15/H-6): the list hands it over instead of drawing it itself.
    @State private var selectionBar = SelectionBarSlot()
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let motion = SelectionBarMotion(reduceMotion: reduceMotion)
        content
            .environment(\.selectionBarSlot, selectionBar)
            .safeAreaBar(edge: .bottom) {
                // One container: the capsule's glass turns into the selection bar's buttons
                // and back (WP-18); with Reduce Motion the two fade.
                GlassEffectContainer(spacing: 8) {
                    if let selection = selectionBar.active {
                        selection.toolbar(glass: SelectionGlass(namespace: glass, transition: motion.glassTransition))
                    } else if let accessory = bar.accessory {
                        accessory
                            .frame(maxWidth: 520, minHeight: 48)
                            // Opaque with Reduce Transparency, outlined with Increase Contrast (#413).
                            .controlSurface(in: .capsule, isInteractive: true)
                            .glassEffectID(motion.captureGlassID, in: glass)
                            .glassEffectTransition(motion.glassTransition)
                            .padding(.horizontal, Spacing.l)
                            .padding(.vertical, Spacing.s)
                    }
                }
                .animation(motion.animation, value: selectionBar.active == nil)
            }
    }
}

extension View {
    /// A project's ring, a label's tag or the user's avatar in its own colours, also on the selected row, which the
    /// accent fills while the sidebar has the focus: a disc in the list's background behind it.
    fileprivate func keepsColorOnSelection() -> some View {
        modifier(ColorOnSelection())
    }
}

private struct ColorOnSelection: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.background {
            if prominence == .increased {
                Circle().fill(Color(uiColor: .systemBackground)).padding(-3)
            }
        }
    }
}
#endif
