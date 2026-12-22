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
}
