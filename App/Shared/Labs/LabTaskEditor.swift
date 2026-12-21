import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// The history belongs to this Labs session, even when navigation replaces the list.
@MainActor @Observable
final class LabTaskActions {
    struct Action {
        let command: Routed<CommandID>
        let isRename: Bool
    }

    private var history: [Action] = []
    private(set) var writing = false
    private(set) var draft: LabCaptureDraft?

    init(draft: LabCaptureDraft? = nil) {
        self.draft = draft
    }

    var last: Action? { history.last }

    func forget(_ owner: RouteOwner) {
        history.removeAll { $0.command.owner == owner }
    }

    func keep(_ value: LabCaptureDraft?) {
        draft = value
        let store = LabCaptureDraftStore()
        if let value { store.save(value) } else { store.clear() }
    }

    func complete(_ ref: TaskRef, in workspace: WorkspaceID?, on coordinator: AccountCoordinator) async throws {
        guard !writing else { throw SampleWriteError.busy }
        writing = true
        defer { writing = false }
        let id = try await coordinator.completeSampleTask(ref, in: workspace)
        history.append(Action(command: id, isRename: false))
    }

    func save(_ draft: LabCaptureDraft, input: LabTaskEditor.Input, on coordinator: AccountCoordinator) async throws {
        guard !writing, let target = draft.destination else { throw SampleWriteError.busy }
        writing = true
        defer { writing = false }
        if let task = input.task {
            guard task.owner == target.owner else { throw SampleWriteError.missingDestination }
            let id = try await coordinator.renameSampleTask(
                task, in: target.value, from: input.draft.title, to: draft.title)
            history.append(Action(command: id, isRename: true))
        } else {
            try await coordinator.addSampleTask(title: draft.title, to: target, project: draft.project)
            keep(nil)
        }
    }

    func undo(_ action: Action, on coordinator: AccountCoordinator) async throws {
        guard !writing, last?.command == action.command else { throw SampleWriteError.staleAction }
        writing = true
        defer { writing = false }
        if action.isRename {
            try await coordinator.undoSampleRename(action.command)
        } else {
            try await coordinator.undoSampleCompletion(action.command)
        }
        history.removeAll { $0.command == action.command }
    }
}

struct LabTaskEditor: View {
    struct Input: Identifiable {
        let id = UUID()
        let draft: LabCaptureDraft
        var task: TaskRef?
        var resuming = false
    }

    let coordinator: AccountCoordinator
    let sidebar: LabSidebarModel
    let actions: LabTaskActions
    let sources: [WorkspaceRef]
    let input: Input
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var draft: LabCaptureDraft
    @State private var saving = false
    @State private var failed = false
    @State private var discarding = false

    init(
        coordinator: AccountCoordinator, sidebar: LabSidebarModel, actions: LabTaskActions,
        sources: [WorkspaceRef], input: Input
    ) {
        self.coordinator = coordinator
        self.sidebar = sidebar
        self.actions = actions
        self.sources = sources
        self.input = input
        _draft = State(initialValue: input.draft)
    }

    private var currentProject: Project? {
        guard let ref = draft.project, let server = coordinator.resolve(ref), !server.needsLogin,
            let source = draft.destination, source.owner == server.id
        else { return nil }
        let partition = WorkspacePartition(workspaces: server.workspaces, projects: server.projects)
        guard partition.workspace(ofProject: ref.value) == source.value else { return nil }
        return server.projects.first { $0.id == ref.value && !$0.isArchived }
    }

    private var canSave: Bool {
        let found = currentProject == nil ? nil : draft.project
        guard !saving, !actions.writing, draft.canSave(sources: sources, project: found) else { return false }
        return input.task == nil || draft.title.trimmingCharacters(in: .whitespacesAndNewlines) != input.draft.title
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField(text: $draft.title) { lab("Task Title") }
                    .focused($focused)
                    .accessibilityIdentifier("labs-task-title")
                    .onSubmit { save() }
                destination
                if failed { lab("Could not change this task.").foregroundStyle(.red) }
                if input.task == nil && !draft.title.isEmpty {
                    Button(role: .destructive) {
                        discarding = true
                    } label: {
                        lab("Discard Draft")
                    }
                    .confirmationDialog(lab("Discard Draft"), isPresented: $discarding) {
                        Button(role: .destructive) {
                            actions.keep(nil)
                            dismiss()
                        } label: {
                            lab("Discard Draft")
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(saving)
            .navigationTitle(input.task == nil ? lab("Add Task") : lab("Rename Task"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        input.task == nil && !draft.title.isEmpty ? lab("Keep Draft") : LabSidebarText.cancel
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("labs-editor-close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        LabSidebarText.save
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("labs-task-save")
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: draft) {
            if input.task == nil { actions.keep(draft.title.isEmpty ? nil : draft) }
        }
        .interactiveDismissDisabled(saving || (input.task != nil && draft != input.draft))
        #if os(macOS)
        .frame(minWidth: 430, minHeight: 340)
        #endif
    }

    @ViewBuilder private var destination: some View {
        if draft.project != nil || input.task != nil {
            if let source = draft.destination, sources.contains(source) {
                coordinator.title(for: source, layout: sidebar.layout)
            } else {
                lab("Unavailable")
            }
            if draft.project != nil {
                if let currentProject {
                    Text(verbatim: currentProject.name)
                } else {
                    lab("This project is no longer available.")
                }
            }
        } else {
            Picker(selection: $draft.destination) {
                lab("Choose a destination").tag(nil as WorkspaceRef?)
                ForEach(sources, id: \.self) { source in
                    coordinator.title(for: source, layout: sidebar.layout).tag(Optional(source))
                }
                if let selected = draft.destination, !sources.contains(selected) {
                    lab("Unavailable").tag(Optional(selected))
                }
            } label: {
                lab("Inbox")
            }
            .accessibilityIdentifier("labs-destination")
        }
    }

    private func save() {
        guard canSave else { return }
        saving = true
        Task {
            do {
                try await actions.save(draft, input: input, on: coordinator)
                dismiss()
            } catch {
                failed = true
                saving = false
            }
        }
    }
}
