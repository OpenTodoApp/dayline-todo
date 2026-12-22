import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Start page")
struct StartPageTests {
    @Test("Local choices are independent for accounts with overlapping project IDs, demo and fixtures")
    func owners() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = RouteOwner.account(AccountID(rawValue: "a"))
        let b = RouteOwner.account(AccountID(rawValue: "b"))
        defaults.set(SidebarItem.project("p").rawValue, forKey: StartPage.key(for: a))
        #expect(StartPage.choice(for: a, defaults: defaults) == .project("p"))
        for owner in [b, .demo, .fixtures] {
            #expect(StartPage.choice(for: owner, defaults: defaults) == .today)
        }
        defaults.set("project:", forKey: StartPage.key(for: a))
        #expect(StartPage.choice(for: a, defaults: defaults) == .today)
    }

    @Test("Projects must be active in the current workspace, including nested projects")
    func projects() {
        let child = Project(id: "p", name: "Subproject", parentID: "parent")
        let page = SidebarItem.project(child.id)
        #expect(StartPage.available(page, in: [ProjectRow(project: child, depth: 1)]) == page)
        #expect(StartPage.available(page, in: []) == .today)
        var archived = child
        archived.isArchived = true
        #expect(StartPage.available(page, in: [ProjectRow(project: archived, depth: 0)]) == .today)
        let state = StartPage.navigation(to: page, workspace: "work")
        #expect(state.entering("work").path(for: .projects) == [.project(child.id)])
        #expect(state.entering("home").selection == .inbox)
        #expect(state.opening(.inbox).selection == .inbox)
        #expect(state.opening(.task("t")).openTask == "t")
    }

    @Test("Both iOS layouts use the same lists")
    func destinations() {
        #expect(StartPage.navigation(to: .projects).selection == .projects)
        let cases: [(SidebarItem, WideSidebarItem)] = [
            (.today, .today), (.upcoming, .upcoming), (.inbox, .inbox),
            (.assigned, .assigned), (.filters, .filters), (.reporting, .reporting),
            (.completed, .completed), (.trash, .trash),
        ]
        for (page, row) in cases {
            #expect(StartPage.navigation(to: page).wideSidebarItem == row)
        }
    }
}
