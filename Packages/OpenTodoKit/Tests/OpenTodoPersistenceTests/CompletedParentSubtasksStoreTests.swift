import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

private let home = Fixtures.SampleProject.home.id(.english)
private let work = Fixtures.SampleProject.work.id(.english)
private let errands = Fixtures.errandsLabel(.english)

/// The account's setting "Complete subtasks with parent" (`user_prefs.complete_subtasks`), as
/// synced. It decides what completing a parent does, never what the lists show.
enum SubtaskSetting: String, CaseIterable, Sendable, CustomStringConvertible {
    /// Never touched, as after an import.
    case unset
    case on
    /// Only the parent is completed.
    case off

    var description: String { rawValue }

    func store(in store: any LocalStore) async throws {
        guard self != .unset else { return }
        let value = json(self == .off ? "\"keep\"" : "\"\"")
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .userPreferences, field: "complete_subtasks", value: value, ts: 1, device: "web"))
        }
    }
}

/// The sample plus trees around completed parents (issues #136 and #408):
/// - `kp` (Home, completed) with the open subtasks `k-today` (due today, Errands, assigned),
///   `k-later` (due in five days), `k-planned` (a time sector), `k-label` (Errands), and
///   `k-grand` below `k-today`; and `k-done`, completed.
/// - `k-work` below `kp` too, but in Work, and `k-back` below that, in Home again.
/// - `ip` (no project, completed) with the open tasks `k-inbox`, `k-inbox-child` below it and
///   `k-inbox-deep` (due today, so not in the Inbox) below that: the import of issue #136.
/// - `ap` (an archived project, completed) with `k-archived`, and `k-unfiled` without a project.
/// - True orphans: `d-child` of the deleted `dp`, `m-child` of a parent that is not there, and
///   `g-child` of `gp`, which is completed in a deleted project (``seedKept(_:_:)``).
/// - `op` (Home, open) with `o-child`.
/// - `loop`, open, its own parent; `ring-a` and `ring-b`, each the other's.
///
/// `kept` names the open subtasks with a completed task above them that is not deleted.
private func keptData(now: Date, calendar: Calendar) -> (data: FixtureDataset, kept: Set<TaskID>) {
    var data = Fixtures.sample(.english)
    data.projects.append(Project(id: "old", name: "Kept archive", position: 90, isArchived: true))
    data.projects.append(Project(id: "gone", name: "Kept trash", position: 91))
    let today = CalendarDay(now, in: calendar)
    func task(
        _ id: TaskID, _ title: String, project: ProjectID? = home, parent: TaskID? = nil, due: CalendarDay? = nil,
        completed: Bool = false, deleted: Bool = false, labels: [LabelID] = [], sector: TimeSector? = nil,
        assignee: UserID? = nil
    ) -> TaskItem {
        var task = TaskItem(
            id: id, title: title, due: due.map(Due.allDay), labelIDs: labels, projectID: project, parentID: parent,
            createdAt: now, position: 1)
        task.sector = sector
        task.assigneeID = assignee
        if completed { task.completedAt = now.addingTimeInterval(-3_600) }
        if deleted { task.deletedAt = now.addingTimeInterval(-60) }
        return task
    }
    data.tasks += [
        task("kp", "Kept parent", completed: true, labels: [errands]),
        task("k-today", "Kept today", parent: "kp", due: today, labels: [errands], assignee: me),
        task("k-later", "Kept later", parent: "kp", due: today.adding(days: 5)),
        task("k-planned", "Kept planned", parent: "kp", sector: .week(containing: today)),
        task("k-label", "Kept errand", parent: "kp", labels: [errands]),
        task("k-grand", "Kept grandchild", parent: "k-today"),
        task("k-done", "Kept done", parent: "kp", completed: true),
        task("k-work", "Kept in Work", project: work, parent: "kp", due: today, labels: [errands]),
        task("k-back", "Kept back home", parent: "k-work"),
        task("ip", "Inbox parent", project: nil, completed: true),
        task("k-inbox", "Kept inbox", project: nil, parent: "ip"),
        task("k-inbox-child", "Kept inbox child", project: nil, parent: "k-inbox"),
        task("k-inbox-deep", "Kept inbox deep", project: nil, parent: "k-inbox-child", due: today),
        task("ap", "Archived parent", project: "old", completed: true),
        task("k-archived", "Kept archived", project: "old", parent: "ap"),
        task("k-unfiled", "Kept unfiled", project: nil, parent: "ap"),
        task("gp", "Gone parent", project: "gone", completed: true),
        task("g-child", "Kept by the trash", project: nil, parent: "gp"),
        task("dp", "Deleted parent", completed: true, deleted: true),
        task("d-child", "Kept by nobody", parent: "dp", due: today),
        task("m-child", "Kept by none", project: nil, parent: "missing"),
        task("op", "Open parent"),
        task("o-child", "Kept open child", parent: "op", due: today, assignee: me),
        task("loop", "Kept loop", parent: "loop", due: today),
        task("ring-a", "Kept ring", project: nil, parent: "ring-b"),
        task("ring-b", "Kept ring", project: nil, parent: "ring-a"),
    ]
    let kept: Set<TaskID> = [
        "k-today", "k-later", "k-planned", "k-label", "k-grand", "k-inbox", "k-inbox-child", "k-inbox-deep",
        "k-archived", "k-work", "k-back", "k-unfiled",
    ]
    data.reminders += data.tasks.filter { $0.title.hasPrefix("Kept") || $0.title.hasSuffix("parent") }.map {
        Reminder(
            id: ReminderID("r-\($0.id.rawValue)"), taskID: $0.id, kind: .absolute,
            fireAt: now.addingTimeInterval(3_600))
    }
    return (data, kept)
}

private let me: UserID = "me"

/// ``keptData(now:calendar:)`` with its deleted project in the trash.
private func seedKept(_ store: any LocalStore, _ data: FixtureDataset) async throws {
    try await seed(store, data)
    try await store.write { try $0.setProjectDeletedAt("gone", Fixtures.referenceDate) }
}

/// Every read that lists or counts open tasks, as the screens, the badge, the widgets, Spotlight
/// and the notifications use them.
private struct OpenTasks: Equatable {
    var lists: [String: [TaskID]] = [:]
    var counts: OpenTaskCounts
    var labelCounts: [LabelID: Int]

    init(_ store: any LocalStore, now: Date, calendar: Calendar) async throws {
        lists["today"] = try await store.todaySnapshot(now: now, calendar: calendar).all.map(\.id)
        lists["upcoming"] = try await store.upcomingSnapshot(now: now, calendar: calendar).flatMap(\.tasks).map(\.id)
        lists["inbox"] = try await store.inboxSnapshot().map(\.id)
        lists["planned"] = try await store.plannedSnapshot().map(\.id)
        lists["assigned"] = try await store.assignedSnapshot(to: me).map(\.id)
        for (name, id) in ["home": home, "work": work, "old": "old"] {
            lists[name] = try await store.projectSnapshot(id).map(\.id)
            lists["\(name), grouped"] = try await store.groupedProjectSnapshot(id).flatMap(\.tasks).map(\.id)
        }
        lists["label"] = try await store.labelTasksSnapshot(errands).map(\.id)
        lists["search"] = try await store.searchSnapshot("Kept").map(\.id)
        lists["reminders"] = try await store.reminderSnapshot().tasks.map(\.id)
        lists["Spotlight"] = await value(from: store.observeSpotlightTasks(calendar: calendar, now: { now }))?.map(\.id)
        counts = try await store.openTaskCountsSnapshot(now: now, calendar: calendar)
        labelCounts = await value(from: store.observeLabelCounts()) ?? [:]
    }

    func ids(_ list: String) -> Set<TaskID> { Set(lists[list] ?? []) }
}

/// The open subtasks of a completed parent in every ``LocalStore`` (``KeptSubtasks``, issue #136):
/// as in OpenTodo only their parent's subtasks have them, whatever the account's setting.
/// ``LocalStore/visibleTaskSnapshot(_:)`` finds every task that is not deleted.
@Suite("LocalStore: open subtasks of a completed parent and the single-task read")
struct CompletedParentSubtasksStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    private func open(_ store: any LocalStore) async throws -> OpenTasks {
        try await OpenTasks(store, now: now, calendar: calendar)
    }

    /// Changes one field of a task, as an edit here or a pulled op does.
    private func change(
        _ id: TaskID, in store: any LocalStore, _ edit: @escaping @Sendable (inout TaskItem) -> Void
    ) async throws {
        try await store.write { tx in
            var task = try #require(try tx.task(id))
            edit(&task)
            try tx.upsertTask(task)
        }
    }

    @Test(
        "No list, count, search or reminder has them, at any depth and with any setting",
        arguments: StoreKind.allCases, SubtaskSetting.allCases)
    func lists(kind: StoreKind, setting: SubtaskSetting) async throws {
        let (data, kept) = keptData(now: now, calendar: calendar)
        let store = try kind.make()
        try await seedKept(store, data)
        try await setting.store(in: store)
        let shown = try await open(store)

        // The same as if the subtasks did not exist: nothing else moves.
        let reference = try kind.make()
        var other = data
        other.tasks.removeAll { kept.contains($0.id) }
        try await seedKept(reference, other)
        let expected = try await open(reference)
        for list in shown.lists.keys.sorted() { #expect(shown.lists[list] == expected.lists[list], "\(list)") }
        #expect(shown.counts == expected.counts)
        #expect(shown.counts.progress(for: home) == expected.counts.progress(for: home), "The ring beside a project")
        #expect(shown.labelCounts == expected.labelCounts)
        for (list, ids) in shown.lists { #expect(kept.isDisjoint(with: ids), "\(list)") }

        // Below no completed task that is still there: listed.
        #expect(shown.ids("today").isSuperset(of: ["d-child", "o-child", "loop"]))
        #expect(shown.ids("inbox").isSuperset(of: ["m-child", "g-child", "ring-a", "ring-b"]))
        #expect(shown.ids("home").isSuperset(of: ["op", "o-child", "d-child", "loop"]))
        #expect(shown.ids("reminders").isSuperset(of: ["g-child", "d-child", "m-child", "o-child", "ring-a"]))
        // Completed tasks are in no list of open ones, and search still finds them.
        #expect(shown.ids("home").isDisjoint(with: ["kp", "k-done", "dp"]))
        #expect(shown.ids("reminders").isDisjoint(with: ["kp", "k-done", "dp", "ip"]))
        #expect(shown.ids("search").isSuperset(of: ["kp", "k-done", "g-child", "m-child"]))
    }

    @Test("Without their parent each of them is in the lists it belongs to", arguments: StoreKind.allCases)
    func control(kind: StoreKind) async throws {
        let (sample, kept) = keptData(now: now, calendar: calendar)
        var data = sample
        for index in data.tasks.indices where kept.contains(data.tasks[index].id) { data.tasks[index].parentID = nil }
        let store = try kind.make()
        try await seedKept(store, data)
        let shown = try await open(store)
        let places: [String: Set<TaskID>] = [
            "today": ["k-today", "k-inbox-deep", "k-work"], "upcoming": ["k-later"], "planned": ["k-planned"],
            "assigned": ["k-today"], "inbox": ["k-inbox", "k-inbox-child", "k-unfiled"],
            "home": ["k-today", "k-later", "k-planned", "k-label", "k-grand", "k-back"], "work": ["k-work"],
            "old": ["k-archived"], "label": ["k-today", "k-label", "k-work"], "search": kept, "reminders": kept,
            "Spotlight": kept.subtracting(["k-archived"]),
        ]
        for (list, ids) in places { #expect(shown.ids(list).intersection(kept) == ids, "\(list)") }
    }

    @Test(
        "Their parent shows them, and nothing about them changes, with any setting",
        arguments: StoreKind.allCases, SubtaskSetting.allCases)
    func shownUnderTheirParent(kind: StoreKind, setting: SubtaskSetting) async throws {
        let store = try kind.make()
        let (data, kept) = keptData(now: now, calendar: calendar)
        try await seedKept(store, data)
        let before = try await StoreDump(store, taskIDs: data.tasks.map(\.id))
        try await setting.store(in: store)
        _ = try await open(store)

        #expect(
            Set(try await store.subtasksSnapshot(of: "kp").map(\.id))
                == ["k-today", "k-later", "k-planned", "k-label", "k-done"],
            "What completing, moving or deleting it takes along: nothing of Work")
        #expect(try await store.subtasksSnapshot(of: "k-today").map(\.id) == ["k-grand"])
        #expect(try await store.subtasksSnapshot(of: "ip").map(\.id) == ["k-inbox"])
        #expect(try await store.subtasksSnapshot(of: "k-inbox").map(\.id) == ["k-inbox-child"])
        for id in kept { #expect(try await store.visibleTaskSnapshot(id)?.isCompleted == false, "\(id) opens") }
        let completed = try await store.completedSnapshot(.all, limit: 500).tasks.map(\.id)
        #expect(completed.contains("kp") && completed.contains("ip"), "The way to them")
        #expect(kept.isDisjoint(with: completed))

        var after = try await StoreDump(store, taskIDs: data.tasks.map(\.id))
        #expect(after.ops.isEmpty)
        after.registers = before.registers
        #expect(after == before)
    }

    // MARK: Completing and reopening

    /// Every kind of open list, observed from the start.
    private struct Followed {
        let inbox: Received<[TaskItem]>
        let today: Received<TodayBuckets>
        let counts: Received<OpenTaskCounts>
        let labels: Received<[LabelID: Int]>
        let spotlight: Received<[TaskSummary]>
        let search: Received<[TaskItem]>
        let reminders: Received<Void>

        init(_ store: any LocalStore, now: Date, calendar: Calendar) async throws {
            inbox = try await Received(awaitingFirst: store.observeInboxRows())
            today = try await Received(awaitingFirst: store.observeTodayRows(calendar: calendar, now: { now }))
            counts = try await Received(awaitingFirst: store.observeOpenTaskCounts(calendar: calendar, now: { now }))
            labels = try await Received(awaitingFirst: store.observeLabelCounts())
            spotlight = try await Received(
                awaitingFirst: store.observeSpotlightTasks(calendar: calendar, now: { now }))
            search = try await Received(awaitingFirst: store.observeSearchRows("Kept inbox"))
            // Reminder changes are events, so the first one follows the write.
            reminders = Received(store.reminderChanges())
        }

        /// The streams that do not show exactly `kept` of the open tasks below `ip`, now or soon.
        /// Search has the `completed` ones as well.
        func wrong(
            showing kept: Set<TaskID>, completed: Set<TaskID>, inInbox: Int, labelled: Int
        ) async -> [String] {
            let tree: Set<TaskID> = ["k-inbox", "k-inbox-child", "k-inbox-deep"]
            let undated = kept.subtracting(["k-inbox-deep"])
            var wrong: [String] = []
            if !(await inbox.latest { Set($0.map(\.id)).intersection(tree) == undated }) { wrong.append("inbox") }
            if !(await search.latest { Set($0.map(\.id)) == kept.union(completed) }) { wrong.append("search") }
            if !(await spotlight.latest { Set($0.map(\.id)).intersection(tree) == kept }) { wrong.append("Spotlight") }
            if !(await counts.latest { $0.inbox == inInbox }) { wrong.append("counts") }
            let isDue = kept.contains("k-inbox-deep")
            if !(await today.latest { $0.all.contains { $0.id == "k-inbox-deep" } == isDue }) { wrong.append("today") }
            if !(await labels.latest { $0[errands] == labelled + (isDue ? 1 : 0) }) { wrong.append("labels") }
            return wrong
        }
    }

    @Test(
        "Open lists, counts and reminders follow each completion and reopening, whoever is above",
        .timeLimit(.minutes(1)), arguments: StoreKind.allCases, [SubtaskSetting.unset, .off])
    func completeAndReopen(kind: StoreKind, setting: SubtaskSetting) async throws {
        let store = try kind.make()
        var data = keptData(now: now, calendar: calendar).data
        // A label on the deepest.
        let deep = try #require(data.tasks.firstIndex { $0.id == "k-inbox-deep" })
        data.tasks[deep].labelIDs = [errands]
        try await seedKept(store, data)
        try await setting.store(in: store)
        let now = now
        let followed = try await Followed(store, now: now, calendar: calendar)
        let others = try await store.inboxSnapshot().count
        let labelled = try await store.labelTasksSnapshot(errands).count
        func expect(_ kept: Set<TaskID>, open parents: Int, _ step: Comment) async throws {
            let child = try #require(try await store.task("k-inbox-child"))
            let wrong = await followed.wrong(
                showing: kept, completed: child.isCompleted ? [child.id] : [],
                inInbox: others + kept.subtracting(["k-inbox-deep"]).count + parents, labelled: labelled)
            #expect(wrong == [], step)
            let reminded = Set(try await store.reminderSnapshot().tasks.map(\.id))
            #expect(reminded.intersection(["k-inbox", "k-inbox-child", "k-inbox-deep"]) == kept, step)
        }
        try await expect([], open: 0, "Imported")

        let revision = store.reminderRevision
        try await change("ip", in: store) { $0.completedAt = nil }
        try await expect(["k-inbox", "k-inbox-child", "k-inbox-deep"], open: 1, "Reopened")
        #expect(store.reminderRevision == revision + 1)
        #expect(await followed.reminders.received { _ in true }, "The notifications are planned again")

        // One in between: those above stay, the one below goes with it.
        try await change("k-inbox-child", in: store) { $0.completedAt = now }
        try await expect(["k-inbox"], open: 1, "One in between completed")
        try await change("ip", in: store) { $0.completedAt = now }
        try await expect([], open: 0, "Two of them completed")
        try await change("ip", in: store) { $0.completedAt = nil }
        try await expect(["k-inbox"], open: 1, "The deepest still has a completed task above it")
        try await change("k-inbox-child", in: store) { $0.completedAt = nil }
        try await expect(["k-inbox", "k-inbox-child", "k-inbox-deep"], open: 1, "None is completed")
        try await change("ip", in: store) { $0.completedAt = now }
        try await expect([], open: 0, "Completed again")
    }

    @Test(
        "A parent in the trash or purged is none; one in another project is, unless that is in the trash",
        arguments: StoreKind.allCases)
    func parentGone(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seedKept(store, keptData(now: now, calendar: calendar).data)
        let deep: Set<TaskID> = ["k-inbox", "k-inbox-child", "k-inbox-deep"]
        let (now, calendar) = (now, calendar)
        func listed() async throws -> Set<TaskID> {
            let today = try await store.todaySnapshot(now: now, calendar: calendar).all
            return Set((try await store.inboxSnapshot() + today).map(\.id)).intersection(deep)
        }
        #expect(try await listed().isEmpty)

        try await change("ip", in: store) { $0.deletedAt = now }
        #expect(try await listed() == deep, "In the trash")
        try await change("ip", in: store) { $0.deletedAt = nil }
        #expect(try await listed().isEmpty, "Restored")
        try await change("ip", in: store) { $0.projectID = home }
        #expect(try await listed().isEmpty, "Moved without them")
        #expect(try await store.subtasksSnapshot(of: "ip").isEmpty, "None is moved, completed or deleted with it")
        try await store.write { try $0.setProjectDeletedAt(home, now) }
        #expect(try await listed() == deep, "With its project in the trash")
        try await store.write { try $0.setProjectDeletedAt(home, nil) }
        #expect(try await listed().isEmpty, "With its project restored")
        try await store.applyServerChanges(ServerChanges(purged: [.task("ip")], cursor: 1))
        #expect(try await listed() == deep, "Purged")

        // Deleting one of them takes only that one, and what is below it is an orphan.
        try await change("k-inbox", in: store) { $0.deletedAt = now }
        #expect(try await listed() == ["k-inbox-child", "k-inbox-deep"])
    }

    // MARK: The rule

    @Test("Every store agrees with the rule on any tree", arguments: StoreKind.allCases)
    func randomTrees(kind: StoreKind) async throws {
        var random = TreeRandom(state: 136)
        let now = now
        var tasks: [TaskID: TaskItem] = [:]
        for index in 0..<600 {
            // Trees of up to twelve tasks over three projects, one of them deleted; one parent in
            // twelve is missing.
            let tree = index / 12
            func oneIn(_ count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
            let parent = oneIn(6) ? nil : TaskID("t\(tree * 12 + Int.random(in: 0..<13, using: &random))")
            let task = TaskItem(
                id: TaskID("t\(index)"), title: "Synthetic", completedAt: oneIn(4) ? now : nil,
                deletedAt: oneIn(8) ? now : nil, projectID: oneIn(12) ? "gone" : oneIn(4) ? "other" : "P",
                parentID: parent, createdAt: now, position: Double(index))
            tasks[task.id] = task
        }
        let store = try kind.make()
        let stored = tasks
        try await store.write { tx in
            for id: ProjectID in ["P", "other", "gone"] { try tx.upsertProject(Project(id: id, name: "Synthetic")) }
            for task in stored.values { try tx.upsertTask(task) }
            try tx.setProjectDeletedAt("gone", now)
        }
        // The rule, written the long way: a completed task among those above, as far as they are there.
        func above(_ task: TaskItem) -> [TaskItem] {
            var chain: [TaskItem] = []
            var next = task.parentID
            while let id = next, let parent = stored[id], !parent.isDeleted, parent.projectID != "gone",
                id != task.id, !chain.contains(where: { $0.id == id })
            {
                chain.append(parent)
                next = parent.parentID
            }
            return chain
        }
        let open = tasks.values.filter { !$0.isCompleted && !$0.isDeleted && $0.projectID != "gone" }
        let kept = Set(open.filter { above($0).contains(where: \.isCompleted) }.map(\.id))
        #expect(kept.count > 50 && open.count - kept.count > 50, "\(kept.count) of \(open.count)")
        let across = open.filter { task in
            kept.contains(task.id) && task.parentID.flatMap { stored[$0] }?.projectID != task.projectID
        }
        #expect(across.count > 10, "\(across.count) below a task of another project")
        func listed() async throws -> Set<TaskID> {
            Set(try await store.projectSnapshot("P").map(\.id) + store.projectSnapshot("other").map(\.id))
        }
        #expect(try await listed() == Set(open.map(\.id)).subtracting(kept))
        try await SubtaskSetting.off.store(in: store)
        #expect(try await listed() == Set(open.map(\.id)).subtracting(kept))
    }

    @Test("A long chain of subtasks and a long cycle end", arguments: StoreKind.allCases)
    func longChains(kind: StoreKind) async throws {
        let store = try kind.make()
        let now = now
        try await store.write { tx in
            for index in 0..<300 {
                try tx.upsertTask(
                    TaskItem(
                        id: TaskID("chain-\(index)"), title: "Synthetic", completedAt: index == 0 ? now : nil,
                        parentID: index == 0 ? nil : TaskID("chain-\(index - 1)"), createdAt: now))
                try tx.upsertTask(
                    TaskItem(
                        id: TaskID("cycle-\(index)"), title: "Synthetic",
                        parentID: TaskID("cycle-\((index + 299) % 300)"), createdAt: now))
            }
        }
        #expect(try await store.openTaskCountsSnapshot(now: now, calendar: calendar).inbox == 300, "The cycle")
        #expect(try await store.inboxSnapshot().allSatisfy { $0.id.rawValue.hasPrefix("cycle-") })
    }

    // MARK: The single task

    @Test("The single-task read finds open and completed tasks, never deleted ones",
          arguments: StoreKind.allCases)
    func visibleTask(kind: StoreKind) async throws {
        let store = try kind.make()
        var data = keptData(now: now, calendar: calendar).data
        var parked = TaskItem(id: "parked", title: "Parked", parentID: "ip", createdAt: now, position: 2)
        parked.start = .someday
        data.tasks.append(parked)
        try await seed(store, data)

        #expect(try await store.visibleTaskSnapshot("k-grand")?.title == "Kept grandchild")
        #expect(try await store.visibleTaskSnapshot("kp")?.isCompleted == true)
        #expect(try await store.visibleTaskSnapshot("parked")?.start == .someday, "Someday without a project")
        #expect(try await store.visibleTaskSnapshot("dp") == nil, "Deleted")
        #expect(try await store.visibleTaskSnapshot("unknown") == nil)

        // The sync state is derived, as in the lists.
        var edited = try #require(try await store.task("parked"))
        edited.title = "Parked, edited"
        try await store.applyLocalChange(
            LocalChange(
                commandID: "edit", tasks: [edited],
                ops: [LocalOp(entity: .task("parked"), field: "title", value: json("\"Parked, edited\""))], now: now))
        #expect(try await store.visibleTaskSnapshot("parked")?.syncState == .notSynced)

        try await store.write { try $0.setProjectDeletedAt(home, now) }
        #expect(try await store.visibleTaskSnapshot("kp") == nil, "In a deleted project")
    }

    @Test("The single-task observation follows edits and a deletion", arguments: StoreKind.allCases)
    func observeVisibleTask(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seedKept(store, keptData(now: now, calendar: calendar).data)
        let stream = store.observeVisibleTask("k-label")
        #expect(await value(from: stream) { $0?.title == "Kept errand" } != nil)

        try await store.write { tx in
            var task = try #require(try tx.task("k-label"))
            task.title = "Renamed"
            try tx.upsertTask(task)
        }
        #expect(await value(from: stream) { $0?.title == "Renamed" } != nil)

        let now = now
        try await store.write { tx in
            var task = try #require(try tx.task("k-label"))
            task.deletedAt = now
            try tx.upsertTask(task)
        }
        #expect(await value(from: stream) { $0 == nil } != nil)
    }
}

/// Migration v8 (issue #136): the `parent_id` index.
@Suite("SQLiteLocalStore: migration v8")
struct ParentIndexMigrationTests {
    @Test("A version 7 database gets the parent_id index; rows are kept")
    func migrationV8() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v7-device" }).migrate(queue, upTo: "v7")
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO tasks (id, title, priority, created_at, position) VALUES ('parent', 'Parent', 4, 0, 1);
                    INSERT INTO tasks (id, title, priority, parent_id, created_at, position)
                        VALUES ('child', 'Child', 4, 'parent', 0, 2);
                    """)
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.subtasksSnapshot(of: "parent").map(\.id) == ["child"])
        #expect(try await store.syncCheckpoint().deviceID == "opentodo-apple:v7-device")

        let reopened = try DatabaseQueue(path: url.path)
        let plan = try await reopened.read { db in
            try Row.fetchAll(
                db, sql: "EXPLAIN QUERY PLAN SELECT id FROM tasks WHERE parent_id = ?", arguments: ["parent"]
            ).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("tasks_by_parent") }, "The subtask read uses the index: \(plan)")
    }
}

/// SplitMix64: the same trees in every run.
private struct TreeRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
