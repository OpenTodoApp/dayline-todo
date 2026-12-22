import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension AccountCoordinator {
    var listSources: [WorkspaceRef] {
        browsableServers.flatMap { server -> [WorkspaceRef] in
            if server.workspaces.isEmpty { return [WorkspaceRef(nil, owner: server.id)] }
            return server.workspaces.map { WorkspaceRef($0.id, owner: server.id) }
        }
    }

    func title(for source: WorkspaceRef, layout: LabSidebarLayout) -> Text {
        guard let server = browsableServers.first(where: { $0.id == source.owner }) else {
            return lab("Unavailable")
        }
        let name = Text(verbatim: layout.displayName(server))
        if let workspace = server.workspaces.first(where: { $0.id == source.value }) {
            return Text("\(name) · \(WorkspaceText.name(of: workspace))")
        }
        return source.value == nil ? name : Text("\(name) · \(lab("Unavailable"))")
    }
}

extension WorkspaceViews {
    var caption: Text {
        switch selection {
        case .current: lab("Selected workspace on each server")
        case .all: lab("All Workspaces")
        case .saved: selectedView.map { Text(verbatim: $0.name) } ?? lab("Unavailable")
        }
    }
}

struct LabWorkspaceMenu: View {
    let coordinator: AccountCoordinator
    let sidebar: LabSidebarModel
    @State private var editing = false
    @State private var original: WorkspaceViews.Saved?

    var body: some View {
        let views = sidebar.layout.taskViews
        Menu {
            Picker(
                selection: Binding(
                    get: { sidebar.layout.taskViews.selection },
                    set: { choice in sidebar.update { $0.taskViews.select(choice) } }
                )
            ) {
                lab("Selected workspace on each server").tag(WorkspaceViews.Selection.current)
                lab("All Workspaces").tag(WorkspaceViews.Selection.all)
                ForEach(views.saved) { view in
                    Text(verbatim: view.name).tag(WorkspaceViews.Selection.saved(view.id))
                }
            } label: {
                lab("Workspaces")
            }
            .pickerStyle(.inline)
            if coordinator.isSample {
                Picker(
                    selection: Binding(
                        get: { sidebar.layout.taskViews.captureDefault },
                        set: { choice in sidebar.update { $0.taskViews.captureDefault = choice } }
                    )
                ) {
                    lab("Ask Each Time").tag(nil as WorkspaceRef?)
                    ForEach(coordinator.listSources, id: \.self) { source in
                        coordinator.title(for: source, layout: sidebar.layout).tag(Optional(source))
                    }
                    if let target = views.captureDefault, !coordinator.listSources.contains(target) {
                        lab("Unavailable").tag(Optional(target))
                    }
                } label: {
                    lab("Default Inbox")
                }
                .pickerStyle(.menu)
            }
            Button {
                original = nil
                editing = true
            } label: {
                lab("New Workspace View…")
            }
            if let selected = views.selectedView {
                Button {
                    original = selected
                    editing = true
                } label: {
                    lab("Edit Workspace View…")
                }
                Button(role: .destructive) {
                    sidebar.update { $0.taskViews.remove(selected.id) }
                } label: {
                    LabSidebarText.deleteView
                }
            }
        } label: {
            HStack {
                Label {
                    views.caption
                } icon: {
                    Image(systemName: "square.stack.3d.up")
                }
                Spacer()
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .menuIndicator(.hidden)
        .accessibilityIdentifier("labs-list-scope")
        .sheet(isPresented: $editing) {
            LabWorkspaceEditor(coordinator: coordinator, sidebar: sidebar, original: original)
        }
    }
}

private struct LabWorkspaceEditor: View {
    let coordinator: AccountCoordinator
    let sidebar: LabSidebarModel
    let original: WorkspaceViews.Saved?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var members: Set<WorkspaceRef>

    init(coordinator: AccountCoordinator, sidebar: LabSidebarModel, original: WorkspaceViews.Saved?) {
        self.coordinator = coordinator
        self.sidebar = sidebar
        self.original = original
        _name = State(initialValue: original?.name ?? "")
        _members = State(initialValue: original?.sources ?? [])
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(text: $name) { LabSidebarText.viewName }
                    .accessibilityIdentifier("labs-view-name")
                ForEach(coordinator.listSources, id: \.self) { source in
                    Toggle(
                        isOn: Binding(
                            get: { members.contains(source) },
                            set: { included in
                                if included { members.insert(source) } else { members.remove(source) }
                            }
                        )
                    ) {
                        coordinator.title(for: source, layout: sidebar.layout)
                    }
                    .accessibilityIdentifier("labs-member-\(source.owner.storageValue)-\(source.value?.rawValue ?? "")")
                }
                if !members.isSubset(of: coordinator.listSources) {
                    lab("Some selected workspaces are unavailable.")
                    Button(role: .destructive) {
                        members.formIntersection(coordinator.listSources)
                    } label: {
                        lab("Remove Unavailable Workspaces")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(lab("Workspaces"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        LabSidebarText.cancel
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        sidebar.update { $0.taskViews.save(id: original?.id, name: name, sources: members) }
                        dismiss()
                    } label: {
                        LabSidebarText.save
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || members.isEmpty)
                    .accessibilityIdentifier("labs-view-save")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 430, minHeight: 340)
        #endif
    }
}
