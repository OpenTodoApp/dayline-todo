import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

@MainActor
@Suite("Server favorite routing")
struct ServerNavigationTests {
    private let owner = RouteOwner.account(AccountID(rawValue: "a"))
    private let other = RouteOwner.account(AccountID(rawValue: "b"))
    private let personal = Workspace(id: "personal", name: "Home", isDefault: true)
    private let team = Workspace(id: "team", name: "Work")
    private let child = Project(id: "child", name: "Child", parentID: "parent")
    private let parent = Project(id: "parent", name: "Parent", workspaceID: "team")

    @Test(
        "Temporary switch blockers have their own recovery messages",
        arguments: [
            (ServerChangeError.busy, ServerSwitchProblem.busy),
            (.unsavedEdits, .drafts), (.extensionSavesWaiting, .extensionSaves),
            (.unknownServer, .unavailable), (.unavailable, .unavailable),
        ])
    func switchBlockers(error: ServerChangeError, problem: ServerSwitchProblem) {
        #expect(ServerSwitchProblem(error) == problem)
    }

    @Test("An inactive workspace opens its Inbox only under the exact account and a current membership")
    func workspaceRoute() {
        let request = ServerNavigation.Request(workspace: team.id, owner: owner)
        #expect(request.destination == .inbox)
        for workspaces in [[personal, team], [team]] {
            let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: personal.id)
            #expect(ServerNavigation.canOpen(request, owner: owner, scope: scope))
            #expect(!ServerNavigation.canOpen(request, owner: other, scope: scope))
        }
        for workspaces in [[personal], [], [Workspace(id: team.id, name: "enc:v1:hidden")]] {
            let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: team.id)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
    }

    @Test("The parent determines the target, independent of the current selection")
    func route() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: team.id)
        let scope = WorkspaceScope(workspaces: [personal, team], projects: [parent, child], chosen: personal.id)
        #expect(ServerNavigation.canOpen(request, owner: owner, scope: scope))
        #expect(!ServerNavigation.canOpen(request, owner: other, scope: scope))
        #expect(!ServerNavigation.canOpen(request, owner: .demo, scope: scope))
    }

    @Test("A missing or moved project and a removed workspace never fall back")
    func stale() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: team.id)
        var archived = child
        archived.isArchived = true
        for items in [[child], [parent], [parent, archived], [Project(id: "child", name: "Moved")]] {
            let scope = WorkspaceScope(workspaces: [personal, team], projects: items, chosen: nil)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
        let removed = WorkspaceScope(workspaces: [personal], projects: [parent, child], chosen: nil)
        #expect(!ServerNavigation.canOpen(request, owner: owner, scope: removed))
    }

    @Test("An unknown parent, a cycle or an unknown workspace cannot redirect to the default")
    func malformed() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: personal.id)
        let cycle = Project(id: "parent", name: "Cycle", parentID: "child")
        let foreign = Project(id: "parent", name: "Unknown", workspaceID: "other")
        for items in [[child], [cycle, child], [foreign, child]] {
            let scope = WorkspaceScope(workspaces: [personal, team], projects: items, chosen: nil)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
    }

    @Test("An inactive result must still belong to its own account and workspace, including through parents")
    func taskRoute() {
        let request = ServerNavigation.Request(source: WorkspaceRef(team.id, owner: owner), action: .task("t"))
        let scope = WorkspaceScope(workspaces: [personal, team], projects: [parent, child], chosen: team.id)
        let task = TaskItem(id: "t", title: "Work", parentID: "root", createdAt: Date())
        var root = TaskItem(id: "root", title: "Parent", projectID: child.id, createdAt: Date())
        let chain = [task.id: task, root.id: root]
        #expect(ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: chain))
        #expect(!ServerNavigation.canOpenTask(request, owner: other, scope: scope, tasks: chain))
        #expect(!ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: [task.id: task]))
        root.projectID = nil
        func valid() -> Bool {
            ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: [task.id: task, root.id: root])
        }
        #expect(!valid())
        root.workspaceID = team.id
        #expect(valid())
        root.parentID = task.id
        #expect(!valid())
        root.parentID = nil
        root.deletedAt = Date()
        #expect(!valid())
        root.deletedAt = nil
        root.title = "enc:v1:hidden"
        #expect(!valid())
    }

    @Test("An account without a workspace cannot silently acquire a new destination")
    func capture() {
        let request = ServerNavigation.Request(source: WorkspaceRef(nil, owner: owner), action: .capture)
        let empty = WorkspaceScope(workspaces: [], projects: [], chosen: nil)
        let added = WorkspaceScope(workspaces: [personal], projects: [], chosen: nil)
        #expect(ServerNavigation.canOpen(request, owner: owner, scope: empty))
        #expect(!ServerNavigation.canOpen(request, owner: other, scope: empty))
        #expect(!ServerNavigation.canOpen(request, owner: owner, scope: added))
    }
}
