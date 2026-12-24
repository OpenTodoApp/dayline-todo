import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A change of server replaces the form with the destination account's own
/// Quick Add or Quick Entry. Never copy text, parser state or IDs across accounts.
struct CaptureDestinationMenu: View {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.repository) private var repository
    let model: QuickAddModel
    @State private var scope: WorkspaceScope?
    @State private var failed = false

    var body: some View {
        if let accounts, let session = accounts.session, session.canShowCombinedLists,
            let active = session.account, let scoped = repository as? WorkspaceScopedRepository
        {
            Menu {
                ForEach(session.enrolledAccounts) { server in
                    if server.account.encryptionEnabled == false, server.status == .active {
                        let current = active.id == server.id
                        let rows =
                            current
                            ? scope?.workspaces ?? [] : accounts.workspaceDirectory.rows(for: server).map(\.workspace)
                        let name = ServerFavorites.shared.displayName(for: server)
                        if rows.isEmpty {
                            Button(name) { choose(server, workspace: nil, in: accounts) }
                                .disabled(current)
                        } else {
                            Section {
                                ForEach(rows) { workspace in
                                    Button {
                                        choose(server, workspace: workspace.id, in: accounts)
                                    } label: {
                                        WorkspaceText.name(of: workspace)
                                    }
                                    .disabled(current && workspace.id == selected?.id)
                                }
                            } header: {
                                Text(verbatim: name)
                            }
                        }
                    }
                }
            } label: {
                Label {
                    let name = ServerFavorites.shared.displayName(for: active)
                    if let selected = model.draftWorkspace ?? selected {
                        Text("\(name) · \(WorkspaceText.name(of: selected))")
                    } else {
                        Text(verbatim: name)
                    }
                } icon: {
                    Image(systemName: "server.rack")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("capture-destination")
            .accessibilityHint(Text("Switch Server or Workspace", tableName: "Servers"))
            .disabled(!canChange || scope == nil)
            .task(id: ObjectIdentifier(scoped)) {
                for await value in scoped.scopes() {
                    guard !Task.isCancelled else { return }
                    scope = value
                }
            }
            .alert(
                Text("Couldn’t switch servers. Check your drafts and try again.", tableName: "Servers"),
                isPresented: $failed
            ) {}
        } else if model.showsDraftWorkspace, let workspace = model.draftWorkspace {
            WorkspaceText.name(of: workspace).font(.subheadline)
        }
    }

    private var selected: Workspace? {
        guard let scope else { return nil }
        return scope.workspaces.first { $0.id == scope.current } ?? scope.workspaces.first
    }

    private var canChange: Bool {
        !model.isSaving && !model.isEdited && model.attachedNotes == nil && model.draftProblem == nil
    }

    private func choose(_ server: StoredAccount, workspace: WorkspaceID?, in accounts: AppAccounts) {
        guard canChange, let session = accounts.session, session.canShowCombinedLists,
            session.enrolledAccounts.contains(server), server.status == .active,
            server.account.encryptionEnabled == false, accounts.repository as AnyObject === repository as AnyObject
        else { return }
        let current = session.account?.id == server.id
        if current {
            guard let scoped = repository as? WorkspaceScopedRepository, let workspace,
                scope?.workspaces.contains(where: { $0.id == workspace }) == true
            else { return }
            model.adopt(.inbox)
            scoped.selection.choose(workspace)
            model.refreshLabels()
            return
        }
        let source = WorkspaceRef(workspace, owner: .account(server.id))
        if let navigation {
            navigation.open(
                .init(source: source, action: workspace == nil ? .resumeCapture : .capture), accounts: accounts)
        } else {
            #if os(macOS)
            QuickEntryController.shared.switchDestination(server, workspace: workspace, model: model)
            #endif
        }
    }
}

/// Returning to a draft keeps its project and section. Moving to the visible
/// Inbox is a separate, explicit choice, even for an existing Inbox draft.
struct DraftWorkspaceActions: View {
    @Environment(\.repository) private var repository
    let model: QuickAddModel

    var body: some View {
        if let scope = repository as? WorkspaceScopedRepository {
            VStack(alignment: .leading, spacing: 8) {
                if model.workspaceFailure == .otherWorkspace, let workspace = model.draftWorkspace {
                    Button {
                        guard model.draftWorkspace?.id == workspace.id, model.workspaceFailure == .otherWorkspace
                        else { return }
                        scope.selection.choose(workspace.id)
                    } label: {
                        Label {
                            WorkspaceText.name(of: workspace)
                        } icon: {
                            Image(systemName: "arrow.uturn.backward")
                        }
                    }
                    .accessibilityHint(Text("Switch Server or Workspace", tableName: "Servers"))
                }
                Button {
                    if model.workspaceFailure != nil { model.shownProject = nil }
                } label: {
                    Label {
                        Text("Inbox", tableName: "QuickAdd")
                    } icon: {
                        Image(systemName: "tray")
                    }
                }
            }
            .disabled(model.isSaving)
        }
    }
}
