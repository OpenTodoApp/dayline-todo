#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Search (docs/design.md, "Search"; docs/ux-concept.md §3.2): titles and notes of
/// every task, on this iPhone, so it works offline. Results come in groups, tasks then
/// projects, and the last row always offers "Add '…' as Task", which opens Quick Add
/// with the query as the title. With a blank query it offers projects to go to and
/// says that nothing typed here leaves the device.
///
/// The field sits at the top of this landing page and is always visible (HIG, Search
/// fields: a standard search tab "navigates people to a search landing page with a
/// search field at the top"): a navigation bar drawer that is always shown, not one
/// that appears only after pulling the list down (issue #129).
struct SearchScreen: View {
    let lists: TaskLists
    /// The search text, kept by the shell so it survives tab switches and relaunches.
    @Binding var query: String

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.quickAddNamespace) private var quickAddNamespace

    /// ⌘F asks for the field; `nil` outside the shell.
    @Environment(\.searchFieldRequest) private var fieldRequest
    @FocusState private var isSearchFocused: Bool
    @State private var pendingCapture: Task<Void, Never>?

    private var model: SearchModel { lists.search }

    /// The add row, as the control Quick Add grows from.
    private static let addTaskSourceID = "search-add-task"

    var body: some View {
        Group {
            if let results = model.groupedResults {
                resultsList(results)
            } else {
                goTo
            }
        }
        .navigationTitle(Text("Search", tableName: "Search"))
        .listSubtitle()
        // On the search tab's root, so the field belongs to this page and not to a
        // pushed project. `.always`: never hidden by scrolling.
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Tasks and projects", tableName: "Search"))
        .searchFocused($isSearchFocused)
        .onChange(of: fieldRequest?.isWaiting, initial: true) {
            guard let fieldRequest, fieldRequest.isWaiting else { return }
            Task {
                // The field has to be on screen first.
                await Task.yield()
                if fieldRequest.take() { isSearchFocused = true }
            }
        }
        // The store is searched once typing pauses; the Search key doesn't wait (#251).
        .onSubmit(of: .search) { model.submit() }
        // Select (issue #366), for the results.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ListMoreMenu()
            }
        }
        .phoneTaskSelection(lists: lists, rows: model.groupedResults?.tasks ?? [])
    }

    // MARK: - Blank query

    /// "Go to" with the first projects, and the on-device line under them. Without
    /// projects, just what Search does.
    @ViewBuilder
    private var goTo: some View {
        let projects = model.goToProjects
        if projects.isEmpty {
            VStack(spacing: 0) {
                AccountPlaceLine()
                    .padding(.horizontal, Spacing.l)
                SignInAgainBanners()
                ContentUnavailableView {
                    Label {
                        Text("Search your tasks", tableName: "Search")
                    } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                } description: {
                    onDeviceLine
                }
            }
        } else {
            List {
                AccountPlaceSection()
                SignInAgainSection()
                Section {
                    ForEach(projects) { project in
                        SearchProjectRow(project: project, parentName: nil)
                    }
                } header: {
                    Text("Go to", tableName: "Search")
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("search-go-to")
                } footer: {
                    onDeviceLine
                        .accessibilityIdentifier("search-on-device")
                }
            }
            .listKind(.navigation)
        }
    }

    private var onDeviceLine: Text {
        Text(
            "Search looks through titles and notes on this iPhone, even offline. Nothing you type is sent.",
            tableName: "Search")
    }

    // MARK: - Results

    private func resultsList(_ results: SearchResults) -> some View {
        SelectableTaskList(tasks: results.tasks.map(\.id)) {
            // A change made on a result that couldn't be stored shows here, where it was
            // made, and so does the sync status (issue #126), as above every task list,
            // after "Sign in again" (issue #311).
            AccountPlaceSection()
            SignInAgainSection()
            ListStatusSection(status: lists.status)
            if showsOfflineHint {
                Section {
                    Label {
                        Text("You're offline. Results come from the copy on this iPhone.", tableName: "Search")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "wifi.slash")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                }
            }
            ForEach(results.groups) { group in
                switch group {
                case .tasks:
                    Section {
                        ForEach(results.tasks) { task in
                            TaskListRow(
                                task: task,
                                projectName: model.projectName(for: task),
                                projectColor: task.projectID.flatMap { lists.projects.project($0) }?.color,
                                labelNames: lists.labels.names(for: task),
                                onToggleCompletion: { await model.toggleCompletion(of: task) },
                                onRetrySync: { await lists.status.retryFailedChanges() }
                            )
                        }
                    } header: {
                        ListHeading(Text("Tasks", tableName: "Search"))
                            .accessibilityIdentifier("search-group-tasks")
                    }
                case .projects:
                    Section {
                        ForEach(results.projects) { result in
                            SearchProjectRow(
                                project: result.project, parentName: result.parentName,
                                isArchived: result.isArchived)
                        }
                    } header: {
                        ListHeading(Text("Projects", tableName: "Search"))
                            .accessibilityIdentifier("search-group-projects")
                    }
                case .addTask:
                    Section {
                        if results.isNothingFound {
                            ContentUnavailableView.search(text: results.query)
                                .listRowSeparator(.hidden)
                        }
                        addTaskRow(results.addTaskTitle)
                    }
                }
            }
        }
        .plainTaskList()
        // Back from a result, VoiceOver continues on it (issue #411); the query stays in
        // the field (the shell keeps it).
        .restoresRowFocus(rowIDs: results.tasks.map(\.id.rawValue))
    }

    /// "Results come from the copy on this iPhone" while offline, unless the status
    /// section above already says that the iPhone is offline or the server unreachable.
    private var showsOfflineHint: Bool {
        guard model.isOffline else { return false }
        switch lists.status.banner {
        case .offline, .serverUnreachable: return false
        case .notSynced, .needsAttention, nil: return true
        }
    }

    /// "Add '…' as Task": Quick Add in the Inbox with the query as the title.
    private func addTaskRow(_ title: String) -> some View {
        Button {
            guard let quickAdd else { return }
            pendingCapture?.cancel()
            pendingCapture = Task {
                await quickAdd.presentFromSearch(title: title, from: Self.addTaskSourceID)
            }
        } label: {
            Label {
                Text("Add “\(title)” as Task", tableName: "Search")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "plus.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
            }
        }
        .disabled(quickAdd == nil)
        .onChange(of: query) { pendingCapture?.cancel() }
        .onDisappear { pendingCapture?.cancel() }
        .modifier(QuickAddTransitionSource(id: Self.addTaskSourceID, namespace: quickAddNamespace))
        .accessibilityIdentifier("search-add-task")
    }
}

/// A project in Search: opens the project. A sub-project names its parent, because
/// out of the project tree its name alone may be ambiguous.
/// An archived project is found too and says "Archived" (issue #418).
private struct SearchProjectRow: View {
    let project: Project
    let parentName: String?
    var isArchived = false

    var body: some View {
        NavigationLink(value: ListRoute.project(project.id)) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(projectName: project.name)
                        .fixedSize(horizontal: false, vertical: true)
                    if let parentName = StructureNamePresentation.text(.project, parentName) {
                        Text("Sub-project of \(parentName)", tableName: "Search")
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isArchived {
                        Text("Archived", tableName: "Search")
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                            .accessibilityIdentifier("search-project-archived")
                    }
                }
            } icon: {
                Image(systemName: isArchived ? "archivebox" : parentName == nil ? "folder" : "folder.badge.minus")
                    .accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("search-project-\(project.id.rawValue)")
    }
}

#Preview("Go to") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository())
    NavigationStack {
        SearchScreen(lists: lists, query: .constant(""))
    }
    .task { await lists.run() }
}

#Preview("Results, German, largest text") {
    let lists = TaskLists(repository: FixtureScenario.sample.makeRepository(language: .german))
    NavigationStack {
        SearchScreen(lists: lists, query: .constant("garten"))
    }
    .task {
        lists.search.query = "garten"
        await lists.run()
    }
    .environment(\.locale, Locale(identifier: "de_DE"))
    .dynamicTypeSize(PreviewVariant.largestTextSize)
}

#Preview("Nothing found, offline") {
    let lists = TaskLists(repository: FixtureScenario.offline.makeRepository())
    NavigationStack {
        SearchScreen(lists: lists, query: .constant("zzz"))
    }
    .task {
        lists.search.query = "zzz"
        await lists.run()
    }
}
#endif
