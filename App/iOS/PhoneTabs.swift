#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The iPhone shell at compact width (every iPhone, and the iPhone Duo folded): the five
/// tabs, each with its own navigation stack, and the Add Task and Undo accessory above the
/// tab bar. At regular width the shell shows ``WideSidebarLayout`` instead; both read and
/// write the same ``NavigationState``, so a project chosen in the sidebar is the Projects
/// tab with that project open after folding.
struct PhoneTabs: View {
    @AppStorage(SidebarStyle.key) private var sidebarStyle = SidebarStyle.clear
    // The system can cap Dynamic Type inside the tab bar before our accessory reads it.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.serverAccounts) private var serverAccounts
    let lists: TaskLists
    @Binding var navigation: NavigationState
    let account: SignedInAccount?
    let accessory: PhoneAccessory
    let showsAccessory: Bool
    /// Keeps the open detail across layouts; `nil` outside the shell.
    let continuity: TaskDetailContinuity?
    let onOpenTask: @MainActor (TaskID) -> Void
    let onShowSettings: () -> Void

    init(
        lists: TaskLists, navigation: Binding<NavigationState>, account: SignedInAccount?,
        accessory: PhoneAccessory, showsAccessory: Bool = true,
        continuity: TaskDetailContinuity? = nil,
        onOpenTask: @escaping @MainActor (TaskID) -> Void,
        onShowSettings: @escaping () -> Void
    ) {
        self.lists = lists
        _navigation = navigation
        self.account = account
        self.accessory = accessory
        self.showsAccessory = showsAccessory
        self.continuity = continuity
        self.onOpenTask = onOpenTask
        self.onShowSettings = onShowSettings
    }

    var body: some View {
        TabView(selection: $navigation.selection) {
            Tab(value: Destination.inbox) {
                stack(.inbox) {
                    InboxScreen(lists: lists, scrollAnchor: anchor(.inbox))
                }
            } label: {
                Label {
                    Text("Inbox")
                } icon: {
                    SidebarGlyph(icon: .inbox, style: sidebarStyle)
                }
            }
            .badge(lists.counts.badge(for: .inbox))
            // A task dropped here leaves its project (issue #336).
            .dropDestination(for: TaskDragItem.self) { items in
                lists.performDrop(items) { task in _ = await lists.drop(task, onProject: nil) }
            }

            Tab(value: Destination.today) {
                stack(.today) {
                    TodayScreen(lists: lists, scrollAnchor: anchor(.today))
                }
            } label: {
                Label {
                    Text("Today")
                } icon: {
                    SidebarGlyph(icon: .today, style: sidebarStyle)
                }
            }
            .badge(lists.counts.badge(for: .today))

            Tab(value: Destination.upcoming) {
                stack(.upcoming) {
                    UpcomingScreen(lists: lists, scrollAnchor: anchor(.upcoming))
                }
            } label: {
                Label {
                    Text("Upcoming")
                } icon: {
                    SidebarGlyph(icon: .upcoming, style: sidebarStyle)
                }
            }

            Tab(value: Destination.projects) {
                stack(.projects) {
                    ProjectsScreen(lists: lists, scrollAnchor: anchor(.projects))
                }
            } label: {
                Label {
                    Text("Projects")
                } icon: {
                    SidebarGlyph(icon: .projects, style: sidebarStyle)
                }
            }

            Tab(value: Destination.search, role: .search) {
                stack(.search) {
                    SearchScreen(lists: lists, query: searchQuery)
                }
            } label: {
                Label {
                    Text("Search")
                } icon: {
                    Image(systemName: "magnifyingglass")
                }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .phoneBottomAccessory(isEnabled: showsAccessory, accessory.inTabBar(at: dynamicTypeSize))
        // The accessory offers Add Task on every list of the tabs (``CaptureEmptyState``).
        .environment(\.showsCaptureAccessory, showsAccessory)
    }

    /// What the account control and every list's title name.
    private var place: AccountPlace {
        AccountPlace(account: account, accounts: serverAccounts, workspaces: lists.workspaces)
    }

    /// A tab's navigation stack with its routes. Root screens carry the account
    /// control, in the same place in every tab, and every list names the open server and
    /// workspace below its title where there is a choice; a pushed task detail carries Undo
    /// in its toolbar and what it undoes as its subtitle, because the accessory is off there.
    private func stack<Root: View>(_ destination: Destination, @ViewBuilder root: () -> Root) -> some View {
        let place = place
        return NavigationStack(path: path(destination)) {
            root()
                .environment(\.accountPlace, place)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        NotificationBell(lists: lists, onOpen: onOpenTask)
                    }
                    AccountToolbarItem(
                        account: account, hasSyncProblem: lists.status.banner != nil, place: place,
                        workspaces: lists.workspaces, textSize: dynamicTypeSize, action: onShowSettings)
                }
                // "Complete the parent too?" on every list, never on a task detail (#148).
                .parentCompletionOffer(lists.parentOffer)
                .phoneListRoutes(
                    lists: lists, onOpenTask: onOpenTask, anchor: anchor, continuity: continuity, place: place)
        }
        // Row actions and the When sheet for every list of the tab (WP-35).
        .taskRowActionsHost(lists: lists)
        // At the accessibility text sizes the accessory's status wraps above it (plan U2).
        .phoneAccessoryStatus(accessory, isEnabled: showsAccessory)
    }

    private func path(_ destination: Destination) -> Binding<[ListRoute]> {
        Binding {
            navigation.path(for: destination)
        } set: { path in
            navigation.setPath(path, for: destination)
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
}

extension View {
    /// The screens a list pushes in the iPhone shell, in a tab's stack and in the wide
    /// layout's list column: a project, a task's detail (with Undo in its bar), a label,
    /// Completed, the project overview and Assigned to me (issue #159). The wide layout
    /// never pushes a task: its detail is in the inspector.
    /// - Parameter captureBar: The wide layout's Add Task and Undo bar, which every pushed
    ///   list carries below its rows (``WideCaptureBar``); `nil` in a tab's stack.
    /// - Parameter place: What every pushed list names below its title; `nil` while the
    ///   sidebar's header does. A task's detail has its own subtitle.
    func phoneListRoutes(
        lists: TaskLists, onOpenTask: @escaping (TaskID) -> Void, anchor: @escaping (ListKey) -> Binding<String?>, captureBar: WideCaptureBar? = nil,
        continuity: TaskDetailContinuity? = nil, place: AccountPlace? = nil
    ) -> some View {
        navigationDestination(for: ListRoute.self) { route in
            switch route {
            case let .project(id):
                ProjectScreen(lists: lists, projectID: id, scrollAnchor: anchor(.project(id)))
                    .namesPlace(place)
                    .parentCompletionOffer(lists.parentOffer)
                    .wideCaptureBar(captureBar)
            case let .task(id):
                TaskDetailScreen(
                    lists: lists, taskID: id, initialTask: lists.knownTask(id), continuity: continuity)
                    .modifier(DetailUndo(undo: lists.undo))
            case let .label(id):
                LabelScreen(lists: lists, labelID: id, scrollAnchor: anchor(.label(id)))
                    .namesPlace(place)
                    .parentCompletionOffer(lists.parentOffer)
                    .wideCaptureBar(captureBar)
            case .completed:
                CompletedScreen(lists: lists, scrollAnchor: anchor(.completed))
                    .namesPlace(place)
                    .wideCaptureBar(captureBar)
            case .trash:
                TrashScreen(lists: lists)
                    .namesPlaceAbove(place)
            case .filters:
                FiltersAndLabelsView(lists: lists, onOpen: onOpenTask)
                    .namesPlaceAbove(place)
                    .wideCaptureBar(captureBar)
            case .reporting:
                ReportingView(lists: lists, onOpen: onOpenTask).id(lists.owner)
                    .namesPlaceAbove(place)
                    .wideCaptureBar(captureBar)
            case .projectOverview:
                ProjectOverviewDestination(lists: lists)
                    .namesPlaceAbove(place)
                    .wideCaptureBar(captureBar)
            case .assigned:
                AssignedScreen(lists: lists, scrollAnchor: anchor(.assigned))
                    .namesPlace(place)
                    .parentCompletionOffer(lists.parentOffer)
                    .wideCaptureBar(captureBar)
            }
        }
    }
}

extension TaskLists {
    /// The task as a list currently shows it, so its detail has content at once.
    func knownTask(_ id: TaskID) -> TaskItem? {
        (today.tasks + inbox.tasks + upcoming.tasks + search.results).first { $0.id == id }
    }
}
#endif
