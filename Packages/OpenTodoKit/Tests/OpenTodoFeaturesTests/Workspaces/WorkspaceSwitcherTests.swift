import Foundation
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

/// Two workspaces' data: a project, an Inbox task, a task due today and a label in each;
/// a sub-project and a subtask follow their parents.
private func makeData(workspaces: [Workspace] = [personal, work]) -> FixtureRepository {
    let now = Fixtures.referenceDate
    let today = Due.allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
    return FixtureRepository(
        projects: [
            Project(id: "garden", name: "Garden", position: 1),
            Project(id: "website", name: "Website", position: 2, workspaceID: "ws-work"),
            Project(id: "launch", name: "Launch", position: 3, parentID: "website"),
        ],
        tasks: [
            TaskItem(id: "inbox-personal", title: "Call the plumber", createdAt: now, position: 1),
            TaskItem(id: "inbox-work", title: "Draft the agenda", workspaceID: "ws-work", createdAt: now, position: 2),
            TaskItem(id: "inbox-work-sub", title: "Room", parentID: "inbox-work", createdAt: now, position: 3),
            TaskItem(id: "garden-today", title: "Water the beds", due: today, projectID: "garden", createdAt: now),
            TaskItem(id: "launch-today", title: "Ship it", due: today, projectID: "launch", createdAt: now),
            TaskItem(
                id: "launch-done", title: "Plan it", completedAt: now, projectID: "launch", createdAt: now),
        ],
        labels: [
            TaskLabel(id: "errand", name: "errand", position: 1),
            TaskLabel(id: "client", name: "client", position: 2, workspaceID: "ws-work"),
        ],
        calendar: Fixtures.referenceCalendar,
        now: { now },
        workspaces: workspaces
    )
}

@MainActor
private func makeWindow(
    _ base: FixtureRepository, store: any WorkspaceChoiceStore = InMemoryWorkspaceChoiceStore(), account: String = "a"
) -> (TaskLists, WorkspaceScopedRepository, Task<Void, Never>) {
    let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: account, store: store))
    let lists = TaskLists(
        repository: scoped, toastDuration: .seconds(60), now: { Fixtures.referenceDate },
        calendar: Fixtures.referenceCalendar)
    let run = Task { await lists.run() }
    return (lists, scoped, run)
}

@Suite("Workspace switcher (issue #196)")
@MainActor
struct WorkspaceSwitcherTests {
    @Test("A delayed subscription cannot restart a closed account’s workspace observations", .timeLimit(.minutes(1)))
    func lateSubscription() async {
        let hub = WorkspaceScopeHub(
            base: makeData(), selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        var original = await hub.subscribe().makeAsyncIterator()
        let first = await original.next()
        #expect(first != nil)
        await hub.stop()
        var late = await hub.subscribe().makeAsyncIterator()
        let next = await late.next()
        #expect(next == nil)
        #expect(await hub.latest == nil)
    }

    @Test("Two workspaces: the lists, labels and counts show the chosen one, the default first")
    func filtersByWorkspace() async {
        let (lists, _, run) = makeWindow(makeData())
        defer { run.cancel() }

        #expect(await eventually { lists.workspaces.isVisible && lists.inbox.hasLoaded && lists.today.hasLoaded })
        #expect(lists.workspaces.workspaces.map(\.id) == ["ws-personal", "ws-work"])
        #expect(lists.workspaces.current == "ws-personal")
        #expect(await eventually { lists.inbox.tasks.map(\.id) == ["inbox-personal"] })
        #expect(await eventually { lists.today.tasks.map(\.id) == ["garden-today"] })
        #expect(await eventually { lists.projects.projects.map(\.id) == ["garden"] })
        #expect(await eventually { lists.labels.labels.map(\.id) == ["errand"] })
        #expect(await eventually { lists.counts.counts.inbox == 1 && lists.counts.counts.today == 1 })
        #expect(await eventually {
            lists.workspaces.counts(for: "ws-work") == WorkspaceCounts(inbox: 2, today: 1)
                && lists.workspaces.counts(for: "ws-personal") == WorkspaceCounts(inbox: 1, today: 1)
        })

        #expect(await eventually { lists.workspaces.pickerSnapshot?.counts == lists.workspaces.counts })
        #expect(lists.workspaces.choose("ws-work"))
        #expect(await eventually { lists.inbox.tasks.map(\.id) == ["inbox-work", "inbox-work-sub"] })
        #expect(await eventually { lists.today.tasks.map(\.id) == ["launch-today"] })
        #expect(await eventually { lists.projects.projects.map(\.id) == ["website", "launch"] })
        #expect(await eventually { lists.labels.labels.map(\.id) == ["client"] })
        #expect(await eventually { lists.counts.counts.inbox == 2 && lists.counts.counts.today == 1 })
        #expect(lists.counts.counts.count(for: "launch") == 1)
        #expect(lists.counts.counts.count(for: "garden") == 0)
        #expect(!lists.workspaces.choose("ws-work"), "choosing the current one changes nothing")
        #expect(!lists.workspaces.choose("ws-unknown"))
    }

    @Test("A real switch closes the open detail and project of the previous workspace")
    func switchInvalidatesNavigation() async {
        let (lists, _, run) = makeWindow(makeData())
        defer { run.cancel() }
        #expect(lists.workspaces.scopeID == nil, "Not known yet")
        #expect(await eventually { lists.workspaces.isVisible })

        var open = NavigationState().entering(lists.workspaces.scopeID)
        open.setPath([.task("garden-today")], for: .today)
        open.setPath([.project("garden")], for: .projects)
        #expect(open.entering(lists.workspaces.scopeID) == open)

        #expect(lists.workspaces.choose("ws-work"))
        let switched = open.entering(lists.workspaces.scopeID)
        #expect(switched.workspace == "ws-work", "Known at once, before the lists follow")
        #expect(switched.selection == .today)
        #expect(switched.paths.isEmpty)
        #expect(await eventually { lists.today.tasks.map(\.id) == ["launch-today"] })
        #expect(lists.workspaces.scopeID == "ws-work")
    }

    @Test("An account's only workspace is its scope, so a second one is no switch")
    func singleWorkspaceScope() async {
        let (lists, _, run) = makeWindow(makeData(workspaces: [personal]))
        defer { run.cancel() }
        #expect(await eventually { lists.workspaces.scopeID == "ws-personal" })
        #expect(lists.workspaces.current == nil)
    }

    @Test("Search and the Completed list are the chosen workspace's")
    func searchAndCompleted() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let found = try #require(await first(scoped.search("the")) { !$0.isEmpty })
        #expect(found.map(\.id) == ["inbox-work"])
        let page = try #require(await first(scoped.completed(.all, limit: 10)) { _ in true })
        #expect(page.tasks.map(\.id) == ["launch-done"])
        #expect(page.totalCount == 1)

        let home = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "b", store: InMemoryWorkspaceChoiceStore()))
        let empty = try #require(await first(home.completed(.all, limit: 10)) { _ in true })
        #expect(empty.tasks.isEmpty && empty.totalCount == 0)
    }

    @Test("One workspace: everything is shown and the switcher is hidden")
    func oneWorkspace() async {
        let (lists, _, run) = makeWindow(makeData(workspaces: [personal]))
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.tasks.count == 3 })
        #expect(await eventually { lists.projects.projects.count == 3 && lists.labels.labels.count == 2 })
        #expect(await staysTrue { !lists.workspaces.isVisible })
        let expected = [personal.id: WorkspaceCounts(inbox: 3, today: 2)]
        #expect(await eventually { lists.workspaces.pickerSnapshot?.counts == expected })
        #expect(!lists.workspaces.choose("ws-personal"))
    }

    @Test("A menu can tell that its workspaces are no longer the open account's")
    func switchesItsOwnRepository() {
        let base = makeData()
        let (lists, repository, run) = makeWindow(base)
        let (_, other, otherRun) = makeWindow(base, account: "b")
        defer {
            run.cancel()
            otherRun.cancel()
        }
        #expect(lists.workspaces.switches(repository))
        #expect(!lists.workspaces.switches(other))
        #expect(!WorkspaceSwitcherModel(repository: base).switches(base), "Nothing to switch")
    }

    @Test("The choice is remembered on this device, per account")
    func rememberedPerAccount() async {
        let store = InMemoryWorkspaceChoiceStore()
        let (lists, _, run) = makeWindow(makeData(), store: store, account: "first")
        #expect(await eventually { lists.workspaces.isVisible })
        lists.workspaces.choose("ws-work")
        run.cancel()
        #expect(store.chosenWorkspace(for: "first") == "ws-work")
        #expect(store.chosenWorkspace(for: "second") == nil)

        let (again, _, rerun) = makeWindow(makeData(), store: store, account: "first")
        defer { rerun.cancel() }
        #expect(await eventually { again.workspaces.current == "ws-work" })
        #expect(await eventually { again.inbox.tasks.map(\.id) == ["inbox-work", "inbox-work-sub"] })

        let (other, _, otherRun) = makeWindow(makeData(), store: store, account: "second")
        defer { otherRun.cancel() }
        #expect(await eventually { other.workspaces.current == "ws-personal" })
    }

    @Test("A chosen workspace that is gone shows the default; it comes back when the workspace does")
    func goneWorkspace() async {
        let base = makeData()
        let store = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let (lists, _, run) = makeWindow(base, store: store)
        defer { run.cancel() }
        #expect(await eventually { lists.inbox.tasks.map(\.id) == ["inbox-work", "inbox-work-sub"] })

        let family = Workspace(id: "ws-family", name: "Family")
        await base.setWorkspaces([personal, family])
        #expect(await eventually { lists.workspaces.current == "ws-personal" })
        // Work's project names a workspace the account is no longer in: the default's now.
        #expect(await eventually { lists.inbox.tasks.map(\.id) == ["inbox-personal", "inbox-work", "inbox-work-sub"] })
        #expect(store.chosenWorkspace(for: "a") == "ws-work", "the stored choice is kept")

        await base.setWorkspaces([personal, work, family])
        #expect(await eventually { lists.workspaces.current == "ws-work" })
    }

    @Test("A new Inbox task goes into the chosen workspace; with a project, a parent or in the default nothing is added")
    func newTasks() async throws {
        let base = makeData()
        let store = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: store))
        #expect(await first(scoped.scopes()) { $0.current == "ws-work" } != nil)
        let now = Fixtures.referenceDate

        try await scoped.perform(.create(id: .generate(), task: TaskItem(id: "new-inbox", title: "New", createdAt: now)))
        try await scoped.perform(
            .create(id: .generate(), task: TaskItem(id: "new-project", title: "New", projectID: "garden", createdAt: now)))
        try await scoped.perform(
            .create(id: .generate(), task: TaskItem(id: "new-sub", title: "New", parentID: "inbox-work", createdAt: now)))
        let tasks = await base.allTasks()
        #expect(tasks.first { $0.id == "new-inbox" }?.workspaceID == "ws-work")
        #expect(tasks.first { $0.id == "new-project" }?.workspaceID == nil)
        #expect(tasks.first { $0.id == "new-sub" }?.workspaceID == nil)

        scoped.selection.choose("ws-personal")
        #expect(await first(scoped.scopes()) { $0.current == "ws-personal" } != nil)
        try await scoped.perform(.create(id: .generate(), task: TaskItem(id: "new-home", title: "New", createdAt: now)))
        #expect(await base.allTasks().first { $0.id == "new-home" }?.workspaceID == nil)
    }

    @Test("With no window and no subscriber, the first write already goes into the chosen workspace (P1-6)")
    func firstWriteWithoutSubscriber() async throws {
        let now = Fixtures.referenceDate
        // Every write gets a repository nothing has read from yet, as an App Intent does
        // when the system launches the app in the background for it.
        func launch(_ base: FixtureRepository, chosen: WorkspaceID? = "ws-work") -> WorkspaceScopedRepository {
            let store = InMemoryWorkspaceChoiceStore(chosen.map { ["a": $0] } ?? [:])
            return WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: store))
        }
        let base = makeData()
        try await launch(base).create(TaskDraft(title: "From Siri"), taskID: "siri", at: now)
        #expect(await base.taskSnapshot("siri")?.workspaceID == "ws-work")

        try await launch(base).perform(
            StructureCommand(.createLabel("siri-label", name: "siri", color: nil, workspaceID: nil)))
        #expect(await base.labelsSnapshot().first { $0.id == "siri-label" }?.workspaceID == "ws-work")

        let shipIt = try #require(await base.taskSnapshot("launch-today"))
        try await launch(base).perform(try #require(Command.move(shipIt, toProject: nil)))
        #expect(await base.taskSnapshot("launch-today")?.workspaceID == "ws-work")

        // The default workspace, one that is gone and a single one write nothing.
        try await launch(base, chosen: nil).create(TaskDraft(title: "Home"), taskID: "home", at: now)
        #expect(await base.taskSnapshot("home")?.workspaceID == nil)
        try await launch(base, chosen: "ws-gone").create(TaskDraft(title: "Gone"), taskID: "gone", at: now)
        #expect(await base.taskSnapshot("gone")?.workspaceID == nil)
        let single = makeData(workspaces: [personal])
        try await launch(single).create(TaskDraft(title: "Single"), taskID: "single", at: now)
        let added = try #require(await single.taskSnapshot("single"))
        #expect(added.workspaceID == nil)
    }

    @Test("A write right after a switch goes into the new workspace, before the lists follow")
    func writeRightAfterSwitch() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        #expect(await first(scoped.scopes()) { $0.current == "ws-personal" } != nil)
        for round in 0..<20 {
            let target: WorkspaceID = round.isMultiple(of: 2) ? "ws-work" : "ws-personal"
            scoped.selection.choose(target)
            #expect(try await scoped.currentScope().current == target)
            let id = TaskID("round-\(round)")
            try await scoped.create(TaskDraft(title: "New"), taskID: id, at: Fixtures.referenceDate)
            #expect(await base.taskSnapshot(id)?.workspaceID == (target == "ws-work" ? "ws-work" : nil))
        }
    }

    @Test("A write cancelled before its workspace is known never lands in the default workspace")
    func cancelledBeforeKnown() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let write = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await scoped.create(TaskDraft(title: "Never"), taskID: "never", at: Fixtures.referenceDate)
        }
        // The workspaces can still arrive before the cancellation is seen: then it is stored
        // where it belongs. It is never stored without knowing.
        switch await write.result {
        case .success:
            #expect(await base.taskSnapshot("never")?.workspaceID == "ws-work")
        case let .failure(error):
            #expect(error is CancellationError)
            #expect(await base.taskSnapshot("never") == nil)
        }
    }

    @Test("A task leaving its project for the Inbox stays in its workspace; undo gives the old value back")
    func moveToInbox() async throws {
        let base = makeData()
        let store = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: store))
        #expect(await first(scoped.scopes()) { $0.current == "ws-work" } != nil)
        func task(_ id: TaskID) async -> TaskItem? { await base.allTasks().first { $0.id == id } }

        // "Ship it" is in Launch, a sub-project of Work's Website; its own value is empty.
        let shipIt = try #require(await task("launch-today"))
        let move = try #require(Command.move(shipIt, toProject: nil))
        let moveID = try await scoped.perform(move)
        #expect(await task("launch-today")?.projectID == nil)
        #expect(await task("launch-today")?.workspaceID == "ws-work")
        // Due today, so it is in Work's Today (not its Inbox), and still not Personal's.
        #expect(await first(scoped.today()) { $0.all.contains { $0.id == "launch-today" } } != nil)

        try await scoped.undo(moveID)
        #expect(await task("launch-today")?.projectID == "launch")
        #expect(await task("launch-today")?.workspaceID == nil)

        // A task of the default workspace writes nothing: null is the default already.
        let water = try #require(await task("garden-today"))
        let plain = try #require(Command.move(water, toProject: nil))
        #expect(try await scoped.placed(plain) == plain)
        // Neither does a move into a project, or any move with one workspace.
        let intoProject = try #require(Command.move(shipIt, toProject: "garden"))
        #expect(try await scoped.placed(intoProject) == intoProject)
        let single = WorkspaceScopedRepository(
            base: makeData(workspaces: [personal]),
            selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        #expect(try await single.placed(move) == move)
    }

    @Test("The choice is kept in UserDefaults under one key per account")
    func userDefaultsStore() throws {
        let suite = "workspace-choice-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsWorkspaceChoiceStore(defaults: defaults)
        #expect(store.chosenWorkspace(for: "acc") == nil)
        store.setChosenWorkspace("ws-work", for: "acc")
        #expect(store.chosenWorkspace(for: "acc") == "ws-work")
        #expect(defaults.string(forKey: UserDefaultsWorkspaceChoiceStore.key(for: "acc")) == "ws-work")
        #expect(store.chosenWorkspace(for: "other") == nil)
        store.setChosenWorkspace(nil, for: "acc")
        #expect(store.chosenWorkspace(for: "acc") == nil)
    }

    @Test("The window's repository is unwrapped for what needs the account's own")
    func unscoped() {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        #expect(scoped.unscoped as? FixtureRepository === base)
        #expect(base.unscoped as? FixtureRepository === base)
    }

    @Test("The maps switch and address search reach the account's repository unfiltered")
    func placeSearchIsForwarded() async throws {
        let base = makeData()
        let post = PlaceSearchResult(
            name: "Post office", address: "1 Example Street",
            coordinate: Coordinate(latitude: 0.0101, longitude: 0.0202))
        await base.setPlaceSearchCatalog([post])
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        #expect(try await scoped.searchPlaces("Example", language: "en") == [post])
        #expect(await base.searchedPlaceQueries == ["Example"])
        await base.setShowsMaps(false)
        #expect(await first(scoped.showsMaps(), where: { !$0 }) == false)
    }

    @Test("The team reaches the window unfiltered; Assigned to me shows the chosen workspace (issue #159)")
    func teamIsForwarded() async throws {
        let base = makeData()
        let team = Team(
            me: "u-me",
            memberships: [
                ProjectMembership(
                    projectID: "website", role: .editor, members: [ProjectMember(id: "u-alex", name: "Alex")])
            ])
        await base.setTeam(team)
        for id: TaskID in ["inbox-personal", "inbox-work", "launch-today"] {
            let task = try #require(await base.taskSnapshot(id))
            try await base.perform(try #require(Command.assign(task, to: "u-me")))
        }
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        #expect(await first(scoped.team(), where: { $0 == team }) == team)
        let assigned = await first(scoped.assignedToMe(), where: { $0.count == 2 })
        #expect(Set(assigned?.map(\.id) ?? []) == ["inbox-work", "launch-today"])
    }

    @Test("Show tasks assigned to others is the account's: the scoped repository writes and reads it (issue #159)")
    func othersTasksSwitchIsForwarded() async throws {
        let base = makeData()
        let choices = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: choices))
        #expect(await first(scoped.showsOthersTasks(), where: { _ in true }) == false)
        try await scoped.setShowsOthersTasks(true)
        #expect(await base.currentShowsOthersTasks(), "Written to the account's repository")
        #expect(await first(scoped.showsOthersTasks(), where: { $0 }) == true)
        try await base.setShowsOthersTasks(false)
        #expect(await first(scoped.showsOthersTasks(), where: { !$0 }) == false, "A change from another device")
    }

    @Test("The apps whose links may open are the account's: the scoped repository writes and reads them (issue #120)")
    func appLinksAreForwarded() async throws {
        let base = makeData()
        let choices = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: choices))
        let zotero = try #require(AppLinkEntry("zotero"))
        #expect(await first(scoped.appLinks(), where: { _ in true }) == AppLinkSettings.none)
        try await scoped.changeAppLinks(.allow(zotero))
        #expect(try await base.currentAppLinks().entries == [zotero], "Written to the account's repository")
        #expect(try await scoped.currentAppLinks().entries == [zotero])
        await base.setAppLinks(.none)
        #expect(await first(scoped.appLinks(), where: { $0.entries.isEmpty }) != nil, "A change from another device")
    }

    @Test("Refused and purged changes reach the account's repository, whatever workspace is chosen (#299)")
    func refusedAndPurgedAreForwarded() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        // A refused change of a task in the other workspace.
        await base.setFailure(.rejecting(reason: "forbidden"))
        let garden = try #require(await base.allTasks().first { $0.id == "garden-today" })
        var renamed = garden
        renamed.title = "Water the roses"
        try await scoped.perform(try #require(Command.update(garden, to: renamed)))
        let change = try #require(try await scoped.rejectedChange(of: "garden-today"))
        #expect(change.attempted.title == "Water the roses")
        #expect(change.fields == ["title"])
        try await scoped.discardRejectedChanges(of: "garden-today")
        #expect(try await base.rejectedChange(of: "garden-today") == nil)
        #expect(await base.allTasks().first { $0.id == "garden-today" }?.syncState == .synced)

        // A task purged with an unsent change, from any workspace.
        await base.setFailure(nil)
        await base.setOffline(true)
        let inbox = try #require(await base.allTasks().first { $0.id == "inbox-personal" })
        var edited = inbox
        edited.priority = 1
        try await scoped.perform(try #require(Command.update(inbox, to: edited)))
        await base.simulatePurge(of: "inbox-personal")
        #expect(await first(scoped.purgedUnsentChanges(), where: { $0 == 1 }) == 1)
        await scoped.dismissPurgedUnsentChanges()
        #expect(await first(base.purgedUnsentChanges(), where: { _ in true }) == 0)
    }

    @Test("The warning after a server restore is the account's, whatever workspace is chosen (#81)")
    func restoreAccessNoticeIsForwarded() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let notice = RestoreAccessNotice(id: UUID())
        await base.simulateRestoreAccessLoss(notice)
        #expect(await first(scoped.restoreAccessNotice(), where: { $0 == notice }) != nil)
        await scoped.dismissRestoreAccessNotice(notice.id)
        let left: RestoreAccessNotice? = await first(base.restoreAccessNotice(), where: { _ in true }) ?? notice
        #expect(left == nil)
    }

    @Test("The notice about a stopped move is the account's, whatever workspace is chosen (#81)")
    func stoppedMoveNoticeIsForwarded() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let notice = StoppedMoveNotice(id: UUID())
        await base.simulateStoppedMove(notice)
        #expect(await first(scoped.stoppedMoveNotice(), where: { $0 == notice }) != nil)
        await scoped.dismissStoppedMoveNotice(notice.id)
        let left: StoppedMoveNotice? = await first(base.stoppedMoveNotice(), where: { _ in true }) ?? notice
        #expect(left == nil)
    }

    @Test("Complete subtasks with parent is the account's: the scoped repository writes and reads it unchanged")
    func completeSubtasksIsForwarded() async throws {
        let base = makeData()
        let choices = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: choices))
        try await scoped.setKeepsOpenSubtasks(true)
        #expect(await base.currentKeepsOpenSubtasks(), "Written to the account's repository")
        #expect(await first(scoped.keepsOpenSubtasks(), where: { $0 }) == true)
        try await scoped.setKeepsOpenSubtasks(false)
        #expect(await base.currentKeepsOpenSubtasks() == false)
        #expect(await first(scoped.keepsOpenSubtasks(), where: { !$0 }) == false)
    }

    @Test("Structure changes reach the account's repository; a new top-level project or label goes into the chosen workspace")
    func structureIsForwarded() async throws {
        let base = makeData()
        let choices = InMemoryWorkspaceChoiceStore(["a": "ws-work"])
        let scoped = WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: choices))
        #expect(await first(scoped.scopes()) { $0.current == "ws-work" } != nil)

        try await scoped.perform(
            StructureCommand(.createProject("new-top", name: "Top", color: "#ef4444", parentID: nil, workspaceID: nil)))
        try await scoped.perform(
            StructureCommand(.createProject("new-sub", name: "Sub", color: "#ef4444", parentID: "website", workspaceID: nil)))
        try await scoped.perform(StructureCommand(.createLabel("new-label", name: "focus", color: nil, workspaceID: nil)))
        let projects = await base.projectsSnapshot()
        #expect(projects.first { $0.id == "new-top" }?.workspaceID == "ws-work")
        #expect(projects.first { $0.id == "new-sub" }?.workspaceID == nil, "A sub-project follows its parent")
        #expect(await base.labelsSnapshot().first { $0.id == "new-label" }?.workspaceID == "ws-work")

        let rename = try await scoped.perform(StructureCommand(.editProject("garden", name: "Yard", color: nil)))
        #expect(await base.projectsSnapshot().first { $0.id == "garden" }?.name == "Yard")
        try await scoped.undo(rename)
        #expect(await base.projectsSnapshot().first { $0.id == "garden" }?.name == "Garden")

        await base.setProjectRights(["website": ProjectRights(role: "viewer", isShared: true)])
        #expect(await first(scoped.team()) { $0.isReadOnly("website") } != nil)

        scoped.selection.choose("ws-personal")
        #expect(await first(scoped.scopes()) { $0.current == "ws-personal" } != nil)
        try await scoped.perform(StructureCommand(.createLabel("home-label", name: "home", color: nil, workspaceID: nil)))
        #expect(await base.labelsSnapshot().first { $0.id == "home-label" }?.workspaceID == nil)
    }

    @Test("Add to note and the pending appends reach the account's repository")
    func noteAppendsAreForwarded() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        try await scoped.appendToNote("inbox-personal", text: "Bring the key", appendID: "a1")
        #expect(await first(scoped.noteAppends(of: "inbox-personal")) { !$0.isEmpty }?.map(\.text) == ["Bring the key"])
    }

    @Test("A task's comments reach the window unfiltered, also for a task of another workspace")
    func commentsAreForwarded() async throws {
        let base = makeData()
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "ws-work"])))
        let task = try #require(await base.task("inbox-personal"))
        let command = try #require(
            Command.addComment(to: task, text: "Bring the receipt", authorID: "account-a", at: Fixtures.referenceDate))
        try await scoped.perform(command)
        let comments = await first(scoped.comments(of: "inbox-personal"), where: { !$0.isEmpty })
        #expect(comments?.map(\.body) == ["Bring the receipt"])
        #expect(comments?.first?.authorID == "account-a")
    }
}

/// The first element of `stream` that satisfies `condition`, waiting at most 5 seconds;
/// `nil` when none came.
private func first<Element: Sendable>(
    _ stream: AsyncStream<Element>, where condition: @escaping @Sendable (Element) -> Bool
) async -> Element? {
    await withTaskGroup(of: Element?.self) { group in
        group.addTask {
            for await element in stream where condition(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

#if DEBUG
@Suite("Labs server and workspace picker")
@MainActor
struct LabWorkspacePickerTests {
    @Test("Two single-workspace servers show a picker with independent counts and choices")
    func singleWorkspaceServers() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        for server in servers {
            let base = try #require(server.repository.base as? FixtureRepository)
            await base.setWorkspaces([personal])
        }
        try #require(await eventually { servers.allSatisfy { $0.workspaces == [personal] } })
        #expect(WorkspaceSwitcherModel.showsPicker(for: servers))
        #expect(!WorkspaceSwitcherModel.showsPicker(for: [servers[0]]))
        let model = WorkspaceSwitcherModel(repository: servers[1].repository)
        let run = Task { await model.run() }
        defer { run.cancel() }
        #expect(
            await eventually {
                model.pickerCounts(for: personal.id) == WorkspaceCounts(inbox: 1, today: 2)
            })
        #expect(!model.isVisible)
        try coordinator.selectFromPicker(Routed(personal.id, owner: servers[1].id))
        #expect(coordinator.pickerServer === servers[1])
        #expect(servers[1].repository.selection.chosen == personal.id)
        #expect(servers[0].repository.selection.chosen == nil)
        await coordinator.close()
    }

    @Test("Choosing a pin resolves both its owner and inherited workspace and rejects stale choices")
    func pinSelection() async throws {
        let coordinator = try AccountCoordinator.samples()
        let servers = coordinator.servers
        try #require(servers.count == 2)
        try #require(await eventually { servers.allSatisfy { $0.projects.count == 3 && $0.workspaces.count == 2 } })
        let alpha = servers[0]
        let beta = servers[1]
        try coordinator.selectFromPicker(Routed("team", owner: alpha.id))
        try coordinator.selectSidebarProject(ProjectRef("planning", owner: beta.id))
        #expect(coordinator.pickerServer === beta)
        #expect(beta.workspace == "team")
        let pin = ProjectRef("checklist", owner: alpha.id)
        try coordinator.selectSidebarProject(pin)
        #expect(coordinator.pickerServer === alpha)
        #expect(alpha.workspace == "default")
        #expect(beta.workspace == "team")
        #expect(throws: AccountCoordinator.Failure.missing) {
            try coordinator.selectFromPicker(Routed("gone", owner: beta.id))
        }
        #expect(throws: AccountCoordinator.Failure.missing) {
            try coordinator.selectFromPicker(Routed(nil, owner: beta.id))
        }
        #expect(coordinator.pickerServer === alpha)
        try await coordinator.remove(alpha.id)
        #expect(coordinator.pickerServer === beta)
        #expect(throws: AccountCoordinator.Failure.missing) { try coordinator.selectSidebarProject(pin) }
        #expect(beta.workspace == "team")
        try await coordinator.remove(beta.id)
        #expect(coordinator.pickerServer == nil)
        #expect(!WorkspaceSwitcherModel.showsPicker(for: coordinator.browsableServers))
        await coordinator.close()
    }
}
#endif
