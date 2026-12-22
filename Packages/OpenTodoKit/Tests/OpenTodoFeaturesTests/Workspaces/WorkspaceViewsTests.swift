import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

struct WorkspaceViewsTests {
    private let a = RouteOwner.account(AccountID(rawValue: "A"))
    private let b = RouteOwner.account(AccountID(rawValue: "B"))

    @Test("An Inbox default is exact, local, and never a fallback for a missing server")
    func captureDefault() throws {
        let alpha = WorkspaceRef("one", owner: a)
        let beta = WorkspaceRef("one", owner: b)
        var views = WorkspaceViews()
        #expect(views.initialInbox(in: [alpha, beta], partial: false) == nil)
        #expect(views.initialInbox(in: [alpha], partial: true) == nil)
        views.captureDefault = beta
        let data = try JSONEncoder().encode(views)
        var restored = try JSONDecoder().decode(WorkspaceViews.self, from: data)
        #expect(restored.initialInbox(in: [alpha, beta], partial: false) == beta)
        #expect(restored.initialInbox(in: [alpha], partial: false) == alpha)
        #expect(restored.initialInbox(in: [alpha], partial: true) == nil)
        #expect(restored.initialInbox(in: [], partial: false) == nil)
        restored.forget(a)
        #expect(restored.captureDefault == beta)
        restored.forget(b)
        #expect(restored.captureDefault == nil)
    }

    @Test("A sole Inbox can seed a new task without replacing a temporarily unavailable default")
    func soleInboxAfterWorkspaceLoss() {
        let personal = WorkspaceRef("personal", owner: a)
        let team = WorkspaceRef("team", owner: a)
        var views = WorkspaceViews()
        views.select(.all)
        views.captureDefault = team
        #expect(views.initialInbox(in: [personal], partial: true) == nil)
        #expect(views.initialInbox(in: [personal], partial: false) == personal)
        #expect(views.captureDefault == team)
        #expect(views.initialInbox(in: [personal, team], partial: false) == team)

        views.save(name: "Both", sources: [personal, team])
        #expect(views.initialInbox(in: [personal], partial: true) == nil)
        views.save(name: "Personal", sources: [personal])
        #expect(views.initialInbox(in: [personal], partial: false) == personal)
    }

    @Test("Colliding IDs stay distinct and unavailable sources never expand a saved list")
    func exactMembership() throws {
        let home = WorkspaceRef("one", owner: a)
        let office = WorkspaceRef("two", owner: a)
        let other = WorkspaceRef("one", owner: b)
        let available = [home, office, other, home]
        var views = WorkspaceViews()
        #expect(views.resolve(available: available, current: [office, other]) == [office, other])
        views.select(.all)
        #expect(views.resolve(available: available, current: []) == [home, office, other])
        views.save(name: " Both ", sources: [office, other])
        let first = try #require(views.selectedView)
        #expect(first.name == "Both")
        #expect(views.resolve(available: [home, other], current: [home]) == [other])
        #expect(views.resolve(available: available, current: [home]) == [office, other])
        views.save(id: first.id, name: "Team", sources: [office])
        #expect(views.saved.count == 1)
        views.forget(a)
        #expect(views.selectedView?.sources.isEmpty == true)
        #expect(views.resolve(available: available, current: [other]).isEmpty)
        views.remove(first.id)
        views.save(id: first.id, name: "Stale", sources: [other])
        #expect(views.selection == .current)
        #expect(views.saved.isEmpty)
    }

    #if DEBUG
    @MainActor
    @Test("Workspace lists survive relaunch and sidebar changes, including a reset")
    func persistence() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LabSidebarStore(defaults: defaults)
        let home = WorkspaceRef(nil, owner: a)
        let office = WorkspaceRef("one", owner: b)
        var layout = LabSidebarLayout()
        store.save(layout)
        #expect(store.load().taskViews.selection == .current)
        layout.taskViews.save(name: "Both", sources: [home, office])
        layout.showServer(a, false)
        layout.setIncluded("one", on: b, false)
        store.save(layout)
        var restored = store.load()
        #expect(restored.taskViews == layout.taskViews)
        restored.resetSidebar()
        #expect(restored.taskViews.selectedView?.sources == [home, office])
        restored.forget(a)
        #expect(restored.taskViews.selectedView?.sources == [office])
        restored.forget(b)
        store.save(restored)
        #expect(store.load().taskViews.selectedView?.sources.isEmpty == true)
    }
    #endif
}
