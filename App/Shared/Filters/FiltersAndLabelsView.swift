import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Filters & Labels: the built-in filters and the workspace's labels with their open counts,
/// and the tasks of the one that is open. Labels are added, edited, moved and deleted with
/// the app's own label editor (``StructureEditorSheet``, ``StructureLabelMenu``).
///
/// The tasks replace the overview in place, with a Back button: the Mac's list column has no
/// navigation stack, and the iPhone's path holds only `ListRoute`s. `onOpen` opens a task; the
/// shell decides how (a pushed detail, the inspector).
///
/// The iPhone shell shows it inside a `NavigationStack`, which draws its title, search field
/// and buttons. On the Mac it draws its own bar, because the window's toolbar has its own
/// search field, and expects "Sign in again" above it from the list column, like
/// ``TrashScreen``.
struct FiltersAndLabelsView: View {
    let lists: TaskLists
    /// The Mac window's list a filter's tasks are (audit F-1); `nil` on the iPhone and iPad.
    let window: FiltersWindowList?
    let onOpen: (TaskID) -> Void

    init(lists: TaskLists, window: FiltersWindowList? = nil, onOpen: @escaping (TaskID) -> Void) {
        self.lists = lists
        self.window = window
        self.onOpen = onOpen
    }

    var body: some View {
        // Another account's lists start afresh: an ID open here means nothing there.
        FiltersAndLabelsContent(lists: lists, window: window, onOpen: onOpen)
            .id(ObjectIdentifier(lists))
    }
}

private struct FiltersAndLabelsContent: View {
    let lists: TaskLists
    let window: FiltersWindowList?
    let onOpen: (TaskID) -> Void

    @State private var model: FiltersAndLabelsModel
    @State private var destination: FiltersDestination?
    /// The overview's row the Mac's arrow keys are on. Back from a filter or label, it is that one.
    @State private var highlighted: FiltersDestination?
    @State private var overviewQuery = ""
    @State private var taskQuery = ""
    /// Where the overview was scrolled to, for coming back to it (iPhone).
    @State private var overviewAnchor: String?
    @State private var editor: StructureEditorRoute?
    @State private var deletion: StructureDeletion?
    @State private var failure: StructureFailure?
    @Environment(\.locale) private var locale

    init(lists: TaskLists, window: FiltersWindowList?, onOpen: @escaping (TaskID) -> Void) {
        self.lists = lists
        self.window = window
        self.onOpen = onOpen
        _model = State(initialValue: lists.filtersAndLabelsModel())
    }

    private var query: Binding<String> { destination == nil ? $overviewQuery : $taskQuery }

    private var prompt: Text {
        destination == nil
            ? Text("Search filters and labels", tableName: "Filters")
            : Text("Search these tasks", tableName: "Filters")
    }

    /// The open label, `nil` for a filter, the overview and a label that is gone.
    private var openLabel: TaskLabel? {
        guard case let .label(id) = destination else { return nil }
        return model.labels.first { $0.id == id }
    }

    private var title: Text {
        switch destination {
        case nil: FiltersText.title
        case let .filter(filter): Text(verbatim: FiltersText.name(of: filter, locale: locale))
        case .label:
            openLabel.map { Text(verbatim: StructureNamePresentation.text(.label, $0.name)) } ?? FiltersText.title
        }
    }

    var body: some View {
        platformChrome
            .sheet(item: $editor) { route in
                StructureEditorSheet(route: route, structure: lists.structure)
            }
            .structureDeletion($deletion, structure: lists.structure) { deleted in
                if case let .label(label) = deleted, destination == .label(label.id) { close() }
            }
            .structureFailureAlert($failure)
            // A label belongs to one workspace; a filter's search was about the other one.
            .onChange(of: lists.workspaces.current) { old, _ in
                guard old != nil else { return }
                close()
                highlighted = nil
                overviewQuery = ""
            }
            .task { await model.run() }
            .onDisappear { window?.closed() }
    }

    @ViewBuilder
    private var page: some View {
        switch destination {
        case nil:
            FiltersOverview(
                model: model, query: overviewQuery, anchor: $overviewAnchor, editor: $editor, deletion: $deletion,
                highlighted: $highlighted, window: window, open: open, move: move)
        case let .filter(filter):
            FilterTaskList(
                model: model, tasks: model.tasks(in: filter), phase: model.phase(of: filter), query: taskQuery,
                scope: FiltersText.scope(of: filter), hidesOthersTasks: model.hidesOthersTasks(in: filter),
                window: window, onOpen: onOpen)
        case let .label(id):
            LabelTaskList(model: model, labelID: id, query: taskQuery, window: window, onOpen: onOpen)
                .id(id)
        }
    }

    private func open(_ next: FiltersDestination) {
        window?.keepsKeyboardInNextList()
        highlighted = next
        taskQuery = ""
        destination = next
    }

    private func close() {
        if destination != nil { window?.keepsKeyboardInNextList() }
        destination = nil
        taskQuery = ""
    }

    private func move(_ label: TaskLabel, _ step: ManualOrder.Step) {
        Task { failure = await lists.structure.moveLabel(label, step) }
    }

    // MARK: - Title, search field and buttons

    #if os(iOS)
    private var platformChrome: some View {
        page
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(destination != nil)
            .searchable(text: query, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
            .toolbar {
                if destination != nil {
                    ToolbarItem(placement: .topBarLeading) { backButton }
                }
                ToolbarItem(placement: .topBarTrailing) { trailingButton }
            }
            .accessibilityAction(.escape) {
                if destination != nil { close() }
            }
    }
    #else
    private var platformChrome: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if destination != nil {
                        backButton
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .keyboardShortcut("[", modifiers: .command)
                            // A tooltip names a button that shows only its symbol (audit F-20).
                            .help(Text("Back to Filters & Labels", tableName: "Filters"))
                    }
                    title
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(FiltersIdentifiers.title)
                    Spacer(minLength: 8)
                    trailingButton
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
                HStack(spacing: 6) {
                    TextField(text: query, prompt: prompt) { prompt }
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier(FiltersIdentifiers.search)
                    if !query.wrappedValue.isEmpty {
                        Button {
                            query.wrappedValue = ""
                        } label: {
                            Label {
                                Text("Clear Search", tableName: "Filters")
                            } icon: {
                                Image(systemName: "xmark.circle.fill")
                            }
                            .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .help(Text("Clear Search", tableName: "Filters"))
                        .accessibilityIdentifier(FiltersIdentifiers.clearSearch)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    #endif

    private var backButton: some View {
        Button(action: close) {
            Label {
                Text("Back to Filters & Labels", tableName: "Filters")
            } icon: {
                Image(systemName: "chevron.backward")
            }
        }
        .accessibilityIdentifier(FiltersIdentifiers.back)
    }

    /// New Label… on the overview, the open label's actions on its page.
    @ViewBuilder
    private var trailingButton: some View {
        if destination == nil {
            Button {
                editor = .newLabel
            } label: {
                Label {
                    Text("New Label…", tableName: "Structure")
                } icon: {
                    Image(systemName: "plus")
                }
            }
            #if os(macOS)
            .help(Text("New Label…", tableName: "Structure"))
            #endif
            .accessibilityIdentifier(FiltersIdentifiers.newLabel)
        } else if let label = openLabel {
            LabelActionsMenu(label: label, editor: $editor, deletion: $deletion, move: move)
                .accessibilityIdentifier(FiltersIdentifiers.openLabelActions)
        }
    }
}

// MARK: - Overview

/// The filters, then the labels, each with its open count.
private struct FiltersOverview: View {
    let model: FiltersAndLabelsModel
    let query: String
    @Binding var anchor: String?
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    @Binding var highlighted: FiltersDestination?
    let window: FiltersWindowList?
    let open: (FiltersDestination) -> Void
    let move: (TaskLabel, ManualOrder.Step) -> Void

    @Environment(\.locale) private var locale

    private var isSearching: Bool { !FiltersSearch.isBlank(query) }

    private var filters: [TaskFilter] {
        model.filters.filter { FiltersSearch.matches(FiltersText.name(of: $0, locale: locale), query: query) }
    }

    private var labels: [TaskLabel] { FiltersSearch.labels(model.labels, matching: query) }

    var body: some View {
        let filters = self.filters
        let labels = self.labels
        FiltersScaffold(
            lists: model.lists, phase: model.phase, rowIDs: labels.map(\.id.rawValue), anchor: $anchor,
            isNavigation: true, window: window,
            highlight: FiltersHighlight(
                row: $highlighted, shown: filters.map { .filter($0) } + labels.map { .label($0.id) }, open: open)
        ) {
            if isSearching, filters.isEmpty, labels.isEmpty {
                NothingMatches(query: query)
                    .selectionDisabled()
            }
            if !filters.isEmpty {
                filterSection(filters)
            }
            if !labels.isEmpty || !isSearching {
                labelSection(labels)
            }
        }
    }

    private func filterSection(_ filters: [TaskFilter]) -> some View {
        Section {
            ForEach(filters) { filter in
                filterRow(filter)
            }
        } header: {
            Text("Filters", tableName: "Filters")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                FiltersText.boundary(model.lists)
                Text("Counts and search use the copy on this device, even offline.", tableName: "Filters")
            }
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(FiltersIdentifiers.scope)
        }
    }

    private func labelSection(_ labels: [TaskLabel]) -> some View {
        Section {
            if labels.isEmpty {
                Text("No labels yet", tableName: "Filters")
                    .foregroundStyle(.secondaryText)
                    .selectionDisabled()
                    .accessibilityIdentifier(FiltersIdentifiers.noLabels)
            }
            ForEach(labels) { label in
                labelRow(label)
            }
            .onMove(perform: dragAction)
        } header: {
            Text("Labels", tableName: "Filters")
        }
    }

    /// Dragging labels into order; not among search results, whose neighbours are not the
    /// list's.
    private var dragAction: ((IndexSet, Int) -> Void)? {
        isSearching ? nil : { drag(from: $0, to: $1) }
    }

    private func filterRow(_ filter: TaskFilter) -> some View {
        OverviewRow(
            name: FiltersText.name(of: filter, locale: locale), symbol: FiltersText.symbol(of: filter),
            color: nil, count: model.count(of: filter)
        ) {
            open(.filter(filter))
        }
        .accessibilityIdentifier(FiltersIdentifiers.filter(filter))
        .tag(FiltersDestination.filter(filter))
    }

    private func labelRow(_ label: TaskLabel) -> some View {
        HStack(spacing: 8) {
            OverviewRow(
                name: StructureNamePresentation.text(.label, label.name), symbol: "tag",
                color: UserColorStyle(label.color), count: model.count(of: label.id)
            ) {
                open(.label(label.id))
            }
            .accessibilityIdentifier(FiltersIdentifiers.label(label.id))
            LabelActionsMenu(label: label, editor: $editor, deletion: $deletion, move: move)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier(FiltersIdentifiers.labelActions(label.id))
        }
        .contextMenu {
            StructureLabelMenu(label: label, editor: $editor, deletion: $deletion) { move(label, $0) }
        }
        .modifier(ScrollTracked(id: label.id.rawValue))
        .tag(FiltersDestination.label(label.id))
    }

    private func drag(from source: IndexSet, to destination: Int) {
        let labels = model.labels
        guard let from = source.first,
            let step = ManualOrder.Step.dropped(labels.map(\.id.rawValue), from: from, to: destination)
        else { return }
        move(labels[from], step)
    }
}

/// A filter or label to open: VoiceOver reads its name, then the count as its value.
private struct OverviewRow: View {
    let name: String
    let symbol: String
    /// The label's own colour; `nil` for a filter, which takes the accent.
    let color: UserColorStyle?
    /// `nil` until known.
    let count: Int?
    let open: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Button(action: open) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // The name has the whole width, so its words stay whole.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: name)
                            .keepsWordsWhole(name)
                        HStack(spacing: 8) {
                            icon
                            countText
                        }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label {
                            Text(verbatim: name)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            icon
                        }
                        Spacer(minLength: 8)
                        countText
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(count.map(FiltersText.openTasks) ?? Text(verbatim: ""))
    }

    private var icon: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }

    /// On the fill of the Mac's highlighted row, the symbol is drawn like the name.
    private var tint: AnyShapeStyle {
        if prominence == .increased { return AnyShapeStyle(.primary) }
        return color.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.accentText)
    }

    @ViewBuilder
    private var countText: some View {
        if let count {
            Text(count, format: .number)
                .monospacedDigit()
                .foregroundStyle(.secondaryText)
        }
    }
}

/// Edit…, Move Up, Move Down and Delete… of one label, as a button.
private struct LabelActionsMenu: View {
    let label: TaskLabel
    @Binding var editor: StructureEditorRoute?
    @Binding var deletion: StructureDeletion?
    let move: (TaskLabel, ManualOrder.Step) -> Void
    #if os(macOS)
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.accentColorChoice) private var accent
    #endif

    var body: some View {
        Menu {
            StructureLabelMenu(label: label, editor: $editor, deletion: $deletion) { move(label, $0) }
        } label: {
            Label {
                Text("Actions for \(StructureNamePresentation.text(.label, label.name))", tableName: "Filters")
            } icon: {
                Image(systemName: "ellipsis.circle")
            }
            #if os(iOS)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
            #endif
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        #if os(macOS)
        // The accent would vanish on the fill of the highlighted row.
        .tint(prominence == .increased ? Color.white : accent.dynamicColor)
        .help(Text("Actions for \(StructureNamePresentation.text(.label, label.name))", tableName: "Filters"))
        #endif
    }
}

// MARK: - Tasks

/// The open tasks of one label, or why there are none.
private struct LabelTaskList: View {
    let model: FiltersAndLabelsModel
    let query: String
    let window: FiltersWindowList?
    let onOpen: (TaskID) -> Void
    @State private var tasks: LabelTasksModel

    init(
        model: FiltersAndLabelsModel, labelID: LabelID, query: String, window: FiltersWindowList?,
        onOpen: @escaping (TaskID) -> Void
    ) {
        self.model = model
        self.query = query
        self.window = window
        self.onOpen = onOpen
        _tasks = State(initialValue: model.lists.labelTasksModel(labelID))
    }

    var body: some View {
        Group {
            if tasks.isMissing {
                ContentUnavailableView {
                    Label {
                        Text("Label not available", tableName: "Filters")
                    } icon: {
                        Image(systemName: "tag.slash")
                    }
                } description: {
                    Text("It may have been deleted on another device.", tableName: "Filters")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(FiltersIdentifiers.labelMissing)
            } else {
                FilterTaskList(
                    model: model, tasks: tasks.tasks, phase: tasks.phase, query: query,
                    scope: FiltersText.labelScope, hidesOthersTasks: false, openLabel: tasks.labelID, window: window,
                    onOpen: onOpen)
            }
        }
        .task { await tasks.run() }
    }
}

/// The task rows of a filter or label under a line that says which tasks these are.
private struct FilterTaskList: View {
    let model: FiltersAndLabelsModel
    let tasks: [TaskItem]
    let phase: ListPhase
    let query: String
    let scope: Text
    let hidesOthersTasks: Bool
    /// The label the page is about, which its rows leave out.
    var openLabel: LabelID?
    /// The Mac window's list the rows are (audit F-1).
    let window: FiltersWindowList?
    let onOpen: (TaskID) -> Void

    @State private var selection: Set<TaskID> = []
    @State private var anchor: String?

    private var lists: TaskLists { model.lists }

    /// The rows' selection: the window's on the Mac, the page's own in a preview.
    private var rowSelection: Set<TaskID> {
        #if os(macOS)
        window?.selection.wrappedValue ?? selection
        #else
        selection
        #endif
    }

    var body: some View {
        let shown = FiltersSearch.tasks(tasks, matching: query)
        // Without tasks the scope still shows, above "No open tasks".
        FiltersScaffold(
            lists: lists, phase: phase == .empty ? .content : phase, rowIDs: shown.map(\.id.rawValue),
            anchor: $anchor, selection: $selection,
            commands: FilterRowCommands(open: onOpen, complete: complete(shown)), window: window
        ) {
            Section {
                if tasks.isEmpty {
                    ContentUnavailableView {
                        Label {
                            Text("No open tasks", tableName: "Filters")
                        } icon: {
                            Image(systemName: "checkmark.circle")
                        }
                    }
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(FiltersIdentifiers.empty)
                } else if shown.isEmpty {
                    NothingMatches(query: query)
                        .selectionDisabled()
                }
                ForEach(shown) { task in
                    FilterTaskRow(
                        lists: lists, task: task, labelNames: labelNames(of: task),
                        isSelected: rowSelection.contains(task.id),
                        onToggleCompletion: { await model.toggleCompletion(of: task) },
                        onOpen: { onOpen(task.id) }
                    )
                    .tag(task.id)
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    scope
                    if hidesOthersTasks { FiltersText.othersHidden }
                    FiltersText.boundary(lists)
                }
                .font(.footnote)
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textCase(nil)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(FiltersIdentifiers.scope)
            }
        }
        // The Task menu acts on the rows shown, as in every list of the window.
        .onChange(of: shown, initial: true) { _, rows in window?.show(rows) }
        .onDisappear { window?.show([]) }
    }

    private func labelNames(of task: TaskItem) -> [String] {
        guard let openLabel else { return lists.labels.names(for: task) }
        var others = task
        others.labelIDs.removeAll { $0 == openLabel }
        return lists.labels.names(for: others)
    }

    /// Completes one of the shown rows, for the Mac's Space key and context menu; `nil` for
    /// one the user may only view.
    private func complete(_ shown: [TaskItem]) -> (TaskID) -> (() -> Void)? {
        { id in
            guard let task = shown.first(where: { $0.id == id }), !lists.team.isReadOnly(task) else { return nil }
            return { Task { await model.toggleCompletion(of: task) } }
        }
    }
}

/// "Nothing matches “…”", as a row.
private struct NothingMatches: View {
    let query: String

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Nothing matches “\(query)”", tableName: "Filters")
            } icon: {
                Image(systemName: "magnifyingglass")
            }
        } description: {
            Text("Check the spelling or try another word.", tableName: "Filters")
        }
        .listRowSeparator(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(FiltersIdentifiers.noResults)
    }
}

// MARK: - Previews

#Preview("Filters & Labels") {
    FiltersPreview(scenario: .sample)
}

#Preview("Shared projects, German") {
    FiltersPreview(scenario: .team)
        .environment(\.locale, Locale(identifier: "de_DE"))
}

#Preview("Offline, largest text") {
    FiltersPreview(scenario: .offline)
        .dynamicTypeSize(PreviewVariant.largestTextSize)
}

private struct FiltersPreview: View {
    @State private var lists: TaskLists

    init(scenario: FixtureScenario) {
        _lists = State(initialValue: TaskLists(repository: scenario.makeRepository()))
    }

    var body: some View {
        NavigationStack {
            FiltersAndLabelsView(lists: lists, onOpen: { _ in })
        }
        .environment(\.teamModel, lists.team)
        .task { await lists.run() }
    }
}
