import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

enum LabDestination: Hashable {
    case today, inbox, upcoming, assigned, search
    case project(ProjectRef)

    var project: ProjectRef? {
        if case let .project(ref) = self { return ref }
        return nil
    }

    func list(query: String) -> CombinedTaskList? {
        switch self {
        case .today: .today
        case .inbox: .inbox
        case .upcoming: .upcoming
        case .assigned: .assigned
        case .search: .search(query)
        case .project: nil
        }
    }
}

struct LabTasks: View {
    let coordinator: AccountCoordinator
    let sidebar: LabSidebarModel
    let route: LabDestination
    let select: (WorkspaceRef) -> Void
    @State private var query = ""
    @State private var adding = false
    @State private var writing = false
    @State private var failed = false
    @State private var undo: Routed<CommandID>?

    private var sources: [WorkspaceRef] {
        if let ref = route.project {
            guard let server = coordinator.resolve(ref), !server.needsLogin else { return [] }
            let partition = WorkspacePartition(workspaces: server.workspaces, projects: server.projects)
            return [WorkspaceRef(partition.workspace(ofProject: ref.value), owner: ref.owner)]
        }
        let current = coordinator.browsableServers.map { WorkspaceRef($0.workspace, owner: $0.id) }
        return sidebar.layout.taskViews.resolve(available: coordinator.listSources, current: Set(current))
    }

    var body: some View {
        let visible = sources
        List {
            if route.project != nil || sidebar.layout.taskViews.selection == .current,
                WorkspaceSwitcherModel.showsPicker(for: coordinator.browsableServers)
            {
                LabServerPicker(coordinator: coordinator, sidebar: sidebar, select: select)
            }
            if route.project == nil {
                LabWorkspaceMenu(coordinator: coordinator, sidebar: sidebar)
                if route == .search {
                    TextField(text: $query) { lab("Search") }
                        .accessibilityIdentifier("labs-query")
                }
                if let saved = sidebar.layout.taskViews.selectedView,
                    !saved.sources.isSubset(of: visible)
                {
                    lab("Some selected workspaces are unavailable.").foregroundStyle(.secondary)
                }
                ForEach(coordinator.servers.filter { $0.needsLogin && includes($0.id) }) { server in
                    LabeledContent {
                        lab("Sign in again")
                    } label: {
                        Text(verbatim: sidebar.layout.displayName(server))
                    }
                }
            }
            if visible.isEmpty {
                if route.project != nil {
                    lab("This project is no longer available.")
                } else {
                    lab("No available workspaces")
                }
            }
            if let undo {
                Button {
                    undoCompletion(undo)
                } label: {
                    lab("Undo Completion")
                }
                .disabled(writing)
                .accessibilityIdentifier("labs-undo")
            }
            ForEach(visible, id: \.self) { source in
                if let server = coordinator.browsableServers.first(where: { $0.id == source.owner }) {
                    LabTaskSection(
                        server: server, name: sidebar.layout.displayName(server), source: source,
                        project: route.project, list: route.list(query: query),
                        writable: coordinator.isSample && !writing, complete: complete)
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            if coordinator.isSample {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        adding = true
                    } label: {
                        Label {
                            lab("Add Task")
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(visible.isEmpty || writing)
                    .accessibilityIdentifier("labs-add-task")
                }
            }
        }
        .sheet(isPresented: $adding) {
            LabCapture(coordinator: coordinator, sidebar: sidebar, sources: visible, project: route.project)
        }
        .alert(lab("Could not change this task."), isPresented: $failed) {
            Button(role: .cancel) {
            } label: {
                lab("OK")
            }
        }
    }

    private func includes(_ owner: RouteOwner) -> Bool {
        sidebar.layout.taskViews.selectedView?.sources.contains { $0.owner == owner } ?? true
    }

    private func complete(_ ref: TaskRef, workspace: WorkspaceID?) {
        guard !writing else { return }
        writing = true
        Task {
            defer { writing = false }
            do { undo = try await coordinator.completeSampleTask(ref, in: workspace) } catch { failed = true }
        }
    }

    private func undoCompletion(_ command: Routed<CommandID>) {
        guard !writing else { return }
        writing = true
        Task {
            defer { writing = false }
            do {
                try await coordinator.undoSampleCompletion(command)
                undo = nil
            } catch { failed = true }
        }
    }

    private var title: Text {
        switch route {
        case .today: lab("Today")
        case .inbox: lab("Inbox")
        case .upcoming: lab("Upcoming")
        case .assigned: lab("Assigned to Me")
        case .search: lab("Search")
        case let .project(ref):
            if let server = coordinator.resolve(ref), !server.needsLogin {
                Text(verbatim: server.projects.first { $0.id == ref.value }?.name ?? "")
            } else {
                lab("This project is no longer available.")
            }
        }
    }
}

private struct LabTaskSection: View {
    let server: AccountCoordinator.Server
    let name: String
    let source: WorkspaceRef
    let project: ProjectRef?
    let list: CombinedTaskList?
    let writable: Bool
    let complete: (TaskRef, WorkspaceID?) -> Void
    @State private var rows: [TaskItem]?

    var body: some View {
        Section {
            if let rows {
                if rows.isEmpty { lab("No tasks").foregroundStyle(.secondary) }
                ForEach(rows) { item in
                    let ref = TaskRef(item.id, owner: source.owner)
                    HStack {
                        if writable && !item.isCompleted && !item.isRecurring {
                            Button {
                                complete(ref, source.value)
                            } label: {
                                Image(systemName: "circle").frame(minWidth: 32, minHeight: 32)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(lab("Complete Task"))
                            .accessibilityValue(Text(verbatim: "\(name) · \(item.title)"))
                            .accessibilityIdentifier("labs-complete-\(ref.owner.storageValue)-\(item.id.rawValue)")
                        }
                        Text(taskTitle: item.title, locale: .current)
                    }
                    .id(ref)
                }
            } else {
                ProgressView()
            }
        } header: {
            let workspace = server.workspaces.first { $0.id == source.value }
            VStack(alignment: .leading) {
                Text(verbatim: [name, workspace?.name].compactMap { $0 }.joined(separator: " · "))
                HStack {
                    if let rows { Text(rows.count, format: .number) }
                    if server.status.isOffline {
                        lab("Offline")
                    } else if server.status.lastError != nil {
                        lab("Sync problem")
                    } else if let last = server.status.lastSyncedAt {
                        Text(last, style: .relative)
                    }
                }
            }
        }
        .task(id: list) {
            rows = nil
            let stream: AsyncStream<[TaskItem]>
            if let project, project.owner == server.id {
                stream = server.repository.project(project.value)
            } else if let list {
                if case .search = list {
                    do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                }
                stream = CombinedTaskList.rows(list, repository: server.repository.base, workspace: source.value)
            } else {
                return
            }
            for await tasks in stream {
                guard !Task.isCancelled else { return }
                rows = tasks
            }
        }
    }
}
