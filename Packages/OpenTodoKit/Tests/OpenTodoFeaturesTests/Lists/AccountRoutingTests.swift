import Foundation
import Testing
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar

private let ownerA = RouteOwner.account(AccountID(rawValue: "account-a"))
private let ownerB = RouteOwner.account(AccountID(rawValue: "account-b"))

/// One server's data. Two of them hold the same IDs: project "p" with task "t", project
/// "q", and "i" in the Inbox. Only the names differ (`name`).
private func server(_ name: String) -> FixtureRepository {
    FixtureRepository(
        projects: [
            Project(id: "p", name: "\(name) Home", position: 1), Project(id: "q", name: "\(name) Work", position: 2),
        ],
        tasks: [
            TaskItem(id: "t", title: "\(name) task", projectID: "p", createdAt: now, position: 1_000),
            TaskItem(id: "i", title: "\(name) inbox", createdAt: now, position: 1_000),
        ],
        calendar: calendar, now: { now })
}

/// Routing by owner (issue #54): what is stored, dragged or requested names the account it
/// belongs to, and is never acted on in another account's data, where the same IDs can
/// name other objects.
@Suite("Account routing")
@MainActor
struct AccountRoutingTests {
    private func lists(_ repository: FixtureRepository, _ owner: RouteOwner) async -> (TaskLists, Task<Void, Never>) {
        let lists = TaskLists(
            repository: repository, owner: owner, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(await eventually { lists.projects.hasLoaded })
        return (lists, run)
    }

    // MARK: Owners

    @Test("An owner is stored as one string and read back; an account named like the demo stays an account")
    func ownerStorage() throws {
        let demoNamed = RouteOwner.account(AccountID(rawValue: "demo"))
        for owner in [ownerA, ownerB, .demo, .fixtures, demoNamed, .account(AccountID(rawValue: "local:demo"))] {
            #expect(RouteOwner(storageValue: owner.storageValue) == owner)
            let data = try JSONEncoder().encode([owner])
            #expect(try JSONDecoder().decode([RouteOwner].self, from: data) == [owner])
        }
        #expect(demoNamed != .demo)
        #expect(demoNamed.storageValue != RouteOwner.demo.storageValue)
        for unknown in ["", "demo", "account:", "local:", "local:other", "Account:x"] {
            #expect(RouteOwner(storageValue: unknown) == nil)
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode([RouteOwner].self, from: Data(#"["x"]"#.utf8)) }
    }

    // MARK: The Mac's stored sidebar selection

    @Test("Every sidebar item is restored for the owner that stored it")
    func sidebarRoundTrip() {
        let items: [SidebarItem] = [.inbox, .today, .upcoming, .projects, .project("p"), .completed, .trash, .assigned]
        for item in items {
            for owner in [ownerA, .demo, .fixtures] {
                #expect(
                    SidebarItem.restoring(item.stored(for: owner), for: owner)
                        == SidebarRestoration(item: item, outcome: .restored))
            }
        }
    }

    @Test("Two windows with the same project ID on two servers: each opens only its own")
    func twoWindows() {
        let windowA = SidebarItem.project("p").stored(for: ownerA)
        let windowB = SidebarItem.project("p").stored(for: ownerB)
        #expect(windowA != windowB)
        #expect(SidebarItem.restoring(windowA, for: ownerA).item == .project("p"))
        #expect(SidebarItem.restoring(windowB, for: ownerB).item == .project("p"))
        // The other account is open instead: its "p" is another project.
        #expect(
            SidebarItem.restoring(windowA, for: ownerB)
                == SidebarRestoration(item: .today, outcome: .rejectedOtherOwner)
        )
        #expect(
            SidebarItem.restoring(windowB, for: ownerA)
                == SidebarRestoration(item: .today, outcome: .rejectedOtherOwner)
        )
    }

    @Test("A removed account's project never opens in the demo or the next account")
    func removedAccount() {
        let stored = SidebarItem.project("p").stored(for: ownerA)
        for owner in [RouteOwner.demo, .fixtures, ownerB] {
            #expect(SidebarItem.restoring(stored, for: owner).outcome == .rejectedOtherOwner)
        }
        // And the demo's project not in an account.
        #expect(SidebarItem.restoring(SidebarItem.project("p").stored(for: .demo), for: ownerA).item == .today)
    }

    @Test("Lists every owner has are restored whoever stored them")
    func sharedLists() {
        for item in [SidebarItem.inbox, .today, .upcoming, .projects, .completed, .trash, .assigned] {
            #expect(!item.namesObject)
            #expect(
                SidebarItem.restoring(item.stored(for: ownerA), for: ownerB)
                    == SidebarRestoration(item: item, outcome: .restored))
        }
        #expect(SidebarItem.project("p").namesObject)
    }

    @Test("A value stored before owners: a list is kept, a project is not opened")
    func legacySidebar() {
        #expect(
            SidebarItem.restoring("upcoming", for: ownerA) == SidebarRestoration(item: .upcoming, outcome: .restored))
        #expect(SidebarItem.restoring("today", for: .fixtures).item == .today)
        #expect(
            SidebarItem.restoring("project:p", for: ownerA)
                == SidebarRestoration(item: .today, outcome: .rejectedLegacy))
        #expect(SidebarItem.restoring("project:p", for: .fixtures).outcome == .rejectedLegacy)
    }

    @Test("Damaged or unknown stored values open Today")
    func unreadableSidebar() {
        let unreadable = SidebarRestoration(item: .today, outcome: .unreadable)
        let stored = [
            "", "search", "{", #"{"version":1,"owner":"account:account-a"}"#,
            #"{"version":2,"owner":"account:account-a","item":"project:p"}"#,
            #"{"version":1,"owner":"nobody","item":"project:p"}"#,
            #"{"version":1,"owner":"account:account-a","item":"project:"}"#,
        ]
        for value in stored {
            #expect(SidebarItem.restoring(value, for: ownerA) == unreadable)
        }
    }

    // MARK: The iPhone's stored navigation

    private var navigation: NavigationState {
        var state = NavigationState(selection: .projects, searchQuery: "milk")
        state.setPath([.project("p"), .task("t")], for: .projects)
        state.setPath([.task("i")], for: .inbox)
        state.setPath([.completed, .task("t")], for: .search)
        state.setScrollAnchor("t", for: .project("p"))
        return state
    }

    @Test("Navigation comes back whole for its owner")
    func navigationRoundTrip() {
        let state = navigation
        #expect(NavigationState.decoded(from: state.encoded(for: ownerA), for: ownerA) == state)
        #expect(NavigationState.decoded(from: state.encoded(for: .demo), for: .demo) == state)
    }

    @Test("A restricted scene neither stores a search nor restores one from before encryption")
    func restrictedSearch() throws {
        var live = navigation
        live.searchQuery = "private-search-sentinel"
        var routes = live
        routes.searchQuery = ""
        let old = try #require(live.encoded(for: ownerA, exposure: .allowed))
        let current = try #require(live.encoded(for: ownerA, exposure: .restricted))
        let marker = Data(live.searchQuery.utf8)
        #expect(old.range(of: marker) != nil)
        #expect(current.range(of: marker) == nil)
        #expect(NavigationState.decoded(from: old, for: ownerA, exposure: .restricted) == routes)
        #expect(NavigationState.decoded(from: current, for: ownerA) == routes)
        #expect(NavigationState.decoded(from: current, for: ownerB) == routes.withoutObjectRoutes)
        #expect(live.searchQuery == "private-search-sentinel")
    }

    @Test("Another owner's navigation keeps the tab but clears search text, projects, tasks and labels")
    func navigationOfAnotherOwner() {
        let restored = NavigationState.decoded(from: navigation.encoded(for: ownerA), for: ownerB)
        #expect(restored.selection == .projects)
        #expect(restored.searchQuery.isEmpty)
        #expect(restored.path(for: .projects).isEmpty)
        #expect(restored.path(for: .inbox).isEmpty)
        #expect(restored.path(for: .search) == [.completed])
        #expect(restored.scrollAnchors.isEmpty)
        #expect(restored == navigation.withoutObjectRoutes)
    }

    @Test("Navigation stored before owners is not opened on any object; damaged data gives the default")
    func legacyNavigation() {
        let legacy = navigation.encoded()
        #expect(NavigationState.decoded(from: legacy) == navigation)
        #expect(NavigationState.decoded(from: legacy, for: ownerA) == navigation.withoutObjectRoutes)
        #expect(NavigationState.decoded(from: nil, for: ownerA) == NavigationState())
        #expect(NavigationState.decoded(from: Data(), for: ownerA) == NavigationState())
        #expect(NavigationState.decoded(from: Data("{".utf8), for: ownerA) == NavigationState())
        // An owned state is nothing the unowned reader takes for its own.
        #expect(NavigationState.decoded(from: navigation.encoded(for: ownerA)) == NavigationState())
    }

    // MARK: Open requests

    @Test("A request for a task is taken only by a window of its owner")
    func openRequests() {
        var requests = PendingOpenRequests()
        requests.request(.task("t"), owner: ownerA)
        #expect(requests.take(for: ownerA) == .task("t"))
        #expect(requests.take(for: ownerA) == nil)

        // The account changed before a window took it: dropped, not opened on B's "t".
        requests.request(.task("t"), owner: ownerA)
        #expect(requests.take(for: ownerB) == nil)
        #expect(requests.take(for: ownerA) == nil, "A dropped request does not wait for later")

        // Nothing says whose task it is.
        requests.request(.task("t"))
        #expect(requests.take(for: ownerA) == nil)

        // Today and the Inbox: every owner has them.
        requests.request(.today)
        #expect(requests.take(for: ownerB) == .today)
        requests.request(.inbox, owner: ownerA)
        #expect(requests.take(for: ownerB) == .inbox)

        // The owner of an earlier request does not stick to the next one.
        requests.request(.task("t"), owner: ownerA)
        requests.request(.task("t"))
        #expect(requests.take(for: ownerA) == nil)
    }

    // MARK: Drops and edits

    @Test("A drop is refused as a whole unless every task is the window's owner's")
    func dropRouting() {
        let a = TaskRef("t", owner: ownerA)
        let b = TaskRef("t", owner: ownerB)
        #expect(a != b)
        #expect(DropRouting.task(of: [a], droppedInto: ownerA) == .success("t"))
        #expect(DropRouting.task(of: [a, TaskRef("i", owner: ownerA)], droppedInto: ownerA) == .success("t"))
        #expect(DropRouting.task(of: [], droppedInto: ownerA) == .failure(.empty))
        #expect(DropRouting.task(of: [a], droppedInto: ownerB) == .failure(.otherOwner))
        #expect(DropRouting.task(of: [a], droppedInto: .demo) == .failure(.otherOwner))
        // The first task is the window's own, a later one is not: nothing is moved.
        #expect(DropRouting.task(of: [a, b], droppedInto: ownerA) == .failure(.mixedOwners))
        #expect(DropRouting.task(of: [b, a], droppedInto: ownerA) == .failure(.mixedOwners))
        // The Mac's selection: every task once, or nothing at all.
        let i = TaskRef("i", owner: ownerA)
        #expect(DropRouting.tasks(of: [a, i, a], droppedInto: ownerA) == .success(["t", "i"]))
        #expect(DropRouting.tasks(of: [], droppedInto: ownerA) == .failure(.empty))
        #expect(DropRouting.tasks(of: [a, i], droppedInto: ownerB) == .failure(.otherOwner))
        #expect(DropRouting.tasks(of: [a, i, b], droppedInto: ownerA) == .failure(.mixedOwners))
    }

    @Test("A task dragged from another server's window is not looked up: the same ID there stays untouched")
    func crossServerDrop() async throws {
        let (serverA, serverB) = (server("A"), server("B"))
        let (listsA, runA) = await lists(serverA, ownerA)
        let (listsB, runB) = await lists(serverB, ownerB)
        defer {
            runA.cancel()
            runB.cancel()
        }
        let dragged = listsA.ref("t")
        #expect(listsA.owns(dragged))
        #expect(!listsB.owns(dragged))

        // B has a movable task "t" of its own: the ID alone would find it.
        #expect(await listsB.storedTask("t") != nil)
        #expect(await listsB.droppedTask([dragged]) == nil)
        #expect(await listsB.droppedTask([listsB.ref("i"), dragged]) == nil, "A mixed drag moves nothing")
        #expect(await listsB.droppedTasks([listsB.ref("i"), dragged]).isEmpty)
        #expect(await listsB.droppedTasks([dragged]).isEmpty)
        #expect(listsB.undo.toast == nil)
        #expect(await serverB.task("t")?.projectID == "p")

        // In its own window the drop moves A's task, and only A's.
        let task = try #require(await listsA.droppedTask([dragged]))
        #expect(task.title == "A task")
        #expect(await listsA.drop(task, onProject: "q"))
        #expect(await serverA.task("t")?.projectID == "q")
        #expect(await serverB.task("t")?.projectID == "p")
    }

    @Test("Only a drop of another account's tasks says that nothing moved, in the window it was dropped into")
    func refusedDropNotice() async throws {
        let (serverA, serverB) = (server("A"), server("B"))
        let (listsA, runA) = await lists(serverA, ownerA)
        let (listsB, runB) = await lists(serverB, ownerB)
        defer {
            runA.cancel()
            runB.cancel()
        }
        let dragged = listsA.ref("t")

        // Asking whose task it is, without a drop, tells the user nothing.
        #expect(!listsB.owns(dragged))
        #expect(DropRouting.task(of: [dragged], droppedInto: ownerB) == .failure(.otherOwner))
        #expect(!listsB.refusedDrop.isShown)

        // Nor does a drop in its own window, of a task gone since the drag began, or of nothing.
        #expect(await listsA.droppedTask([dragged]) != nil)
        #expect(await listsA.droppedTask([listsA.ref("gone")]) == nil)
        #expect(await listsA.droppedTask([]) == nil)
        #expect(await listsA.droppedTasks([]).isEmpty)
        #expect(!listsA.refusedDrop.isShown)

        #expect(await listsB.droppedTask([dragged]) == nil)
        #expect(listsB.refusedDrop.isShown)
        #expect(!listsA.refusedDrop.isShown, "The window it was dragged from says nothing")

        // Dismissed, the next refused drop says it again, also when only some tasks are another's.
        listsB.refusedDrop.isShown = false
        #expect(await listsB.droppedTasks([listsB.ref("i"), dragged]).isEmpty)
        #expect(listsB.refusedDrop.isShown)

        for lists in [listsA, listsB] {
            #expect(lists.undo.toast == nil)
            #expect(lists.undo.failure == nil)
        }
        for server in [serverA, serverB] {
            #expect(await server.task("t")?.projectID == "p")
            #expect(await server.pendingCommands().isEmpty)
        }
    }

    @Test("A failed title edit stays with its window while the other account edits the same task ID")
    func retryAfterSwitchingWindows() async throws {
        let (serverA, serverB) = (server("A"), server("B"))
        let (listsA, runA) = await lists(serverA, ownerA)
        let (listsB, runB) = await lists(serverB, ownerB)
        let detailA = listsA.detailModel("t")
        let detailB = listsB.detailModel("t")
        let watchA = Task { await detailA.run() }
        let watchB = Task { await detailB.run() }
        defer {
            watchA.cancel()
            watchB.cancel()
            runA.cancel()
            runB.cancel()
        }
        try #require(await eventually { detailA.titleDraft == "A task" && detailB.titleDraft == "B task" })
        await serverA.setFailure(.storageFailingOnce)
        detailA.titleDraft = "A revised"
        await detailA.commitTitle()
        try #require(listsA.undo.failure?.canRetry == true)

        await listsB.undo.retry()
        detailB.titleDraft = "B revised"
        await detailB.commitTitle()
        #expect(await serverA.task("t")?.title == "A task")
        #expect(detailA.titleDraft == "A revised")
        #expect(await serverB.task("t")?.title == "B revised")

        await listsA.undo.retry()
        #expect(listsA.undo.failure == nil)
        #expect(await serverA.task("t")?.title == "A revised")
        #expect(await serverB.task("t")?.title == "B revised")
        await listsB.undo.undo()
        #expect(await serverB.task("t")?.title == "B task")
        #expect(await serverA.task("t")?.title == "A revised")
    }

    @Test("Complete, move and undo in one window write only to its own server")
    func editsStayWithTheOwner() async throws {
        let (serverA, serverB) = (server("A"), server("B"))
        let (listsA, runA) = await lists(serverA, ownerA)
        let (listsB, runB) = await lists(serverB, ownerB)
        defer {
            runA.cancel()
            runB.cancel()
        }
        let untouched = [await serverB.taskSnapshot("t"), await serverB.taskSnapshot("i")]

        let task = try #require(await listsA.storedTask("t"))
        #expect(await listsA.undo.complete(task, at: now))
        #expect(await serverA.taskSnapshot("t")?.isCompleted == true)
        #expect(listsB.undo.toast == nil, "The other window has nothing to undo")
        // Undo in B's window while A's change is the latest: nothing of A's is undone.
        await listsB.undo.undo()
        #expect(await serverA.taskSnapshot("t")?.isCompleted == true)

        await listsA.undo.undo()
        #expect(await serverA.taskSnapshot("t")?.isCompleted == false)

        let inbox = try #require(await listsA.storedTask("i"))
        #expect(await listsA.drop(inbox, onProject: "p"))
        #expect(await serverA.taskSnapshot("i")?.projectID == "p")
        await listsA.undo.undo()
        #expect(await serverA.taskSnapshot("i")?.projectID == nil)

        #expect([await serverB.taskSnapshot("t"), await serverB.taskSnapshot("i")] == untouched)
    }
}
