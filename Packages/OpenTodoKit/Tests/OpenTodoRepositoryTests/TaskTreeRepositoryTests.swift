import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

private let home = Fixtures.SampleProject.home.id(.english)
private let parent = Fixtures.SampleTask.longTitle.id(.english)
private let boxes = Fixtures.SampleTask.labelBoxes.id(.english)

/// The single-task read, the `complete_subtasks` setting (issue #136) and the open subtasks
/// of a completed parent, which only that parent shows whatever the setting (issue #136), in
/// both repositories.
@Suite("Repository: single task, complete_subtasks and open subtasks of a completed parent")
struct TaskTreeRepositoryTests {
    let now = Fixtures.referenceDate

    private func fixture(keepsOpenSubtasks: Bool = false) -> FixtureRepository {
        let data = Fixtures.sample(.english)
        return FixtureRepository(
            projects: data.projects, tasks: data.tasks, labels: data.labels, calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate }, keepsOpenSubtasks: keepsOpenSubtasks)
    }

    // MARK: FixtureRepository

    @Test("FixtureRepository: task(_:) follows the task, completed included, until it is deleted")
    func fixtureTask() async throws {
        let repository = fixture()
        let stream: AsyncStream<TaskItem?> = repository.task(boxes)
        #expect(await firstValue(from: stream) { $0?.title == "Label the boxes" } != nil)
        let stored = try #require(await repository.task(boxes))
        try await repository.perform(.complete(stored, at: now))
        #expect(await firstValue(from: stream) { $0?.isCompleted == true } != nil)
        let completed = try #require(await repository.task(boxes))
        try await repository.perform(.delete(completed))
        #expect(await firstValue(from: stream) { $0 == nil } != nil)
        let unknown: AsyncStream<TaskItem?> = repository.task("unknown")
        #expect(await firstValue(from: unknown) { $0 == nil } != nil)
    }

    @Test("FixtureRepository: the setting is read from the initializer and follows changes")
    func fixtureSetting() async {
        #expect(await fixture().currentKeepsOpenSubtasks() == false)
        let repository = fixture(keepsOpenSubtasks: true)
        let stream = repository.keepsOpenSubtasks()
        #expect(await firstValue(from: stream) == true)
        await repository.setKeepsOpenSubtasks(false)
        #expect(await firstValue(from: stream) { $0 == false } != nil)
    }

    @Test(
        "FixtureRepository: an open subtask of a completed parent is under that parent only, whatever the setting",
        arguments: [false, true])
    func fixtureOpenSubtaskOfCompletedParent(keeps: Bool) async throws {
        let repository = fixture(keepsOpenSubtasks: keeps)
        let countsBefore = await repository.openTaskCountsSnapshot()
        let longTitle = try #require(await repository.task(parent))
        // Only the parent: as an older client or the REST API would.
        try await repository.perform(.complete(longTitle, at: now))

        #expect(await repository.projectSnapshot(home).map(\.id).contains(boxes) == false)
        #expect(await repository.groupedProjectSnapshot(home).flatMap(\.tasks).map(\.id).contains(boxes) == false)
        #expect(await repository.searchSnapshot("Label the boxes").isEmpty)
        #expect(await repository.openTaskCountsSnapshot().projects[home] == (countsBefore.projects[home] ?? 0) - 2)
        #expect(await repository.subtasksSnapshot(of: parent).map(\.id) == [boxes])
        #expect(await repository.taskSnapshot(boxes) != nil, "It still opens")

        let completed = try #require(await repository.task(parent))
        try await repository.perform(try #require(Command.uncomplete(completed)))
        #expect(await repository.projectSnapshot(home).map(\.id).contains(boxes))
        #expect(await repository.searchSnapshot("Label the boxes").map(\.id) == [boxes])
        #expect(await repository.openTaskCountsSnapshot() == countsBefore)
    }

    @Test("FixtureRepository: a subtask parked in Someday without a project opens with task(_:)")
    func fixtureParkedSubtask() async throws {
        let repository = FixtureRepository(
            projects: [], tasks: parkedSubtaskTree(now: now), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        try await expectParkedSubtaskOpens(in: repository)
    }

    // MARK: LiveRepository

    @Test("LiveRepository: task(_:) reads the store, completed and parked tasks included",
          arguments: StoreKind.allCases)
    func liveTask(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (id, _) = try await h.create("Parked")
        let stream = h.repository.task(id)
        #expect(await firstValue(from: stream) { $0?.title == "Parked" } != nil)
        let stored = try #require(try await h.task(id))
        try await h.repository.perform(try #require(Command.setStart(stored, to: .someday)))
        #expect(await firstValue(from: stream) { $0?.start == .someday } != nil)
        let parked = try #require(try await h.task(id))
        try await h.repository.perform(.delete(parked))
        #expect(await firstValue(from: stream) { $0 == nil } != nil)
    }

    @Test("LiveRepository: complete_subtasks \"keep\" is read from the synced user_prefs",
          arguments: StoreKind.allCases)
    func liveSetting(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.keepsOpenSubtasks()
        #expect(await firstValue(from: stream) == false, "No value synced: complete them")

        h.server.write("user_prefs", "me", "complete_subtasks", .string("keep"), ts: 5)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { $0 } != nil)
        #expect(await h.repository.currentKeepsOpenSubtasks())

        h.server.write("user_prefs", "me", "complete_subtasks", .string("Keep"), ts: 6)
        await h.repository.refresh()
        #expect(await firstValue(from: stream) { !$0 } != nil, "Only \"keep\" keeps")
        h.server.write("user_prefs", "me", "complete_subtasks", .number(1), ts: 7)
        await h.repository.refresh()
        #expect(await h.repository.currentKeepsOpenSubtasks() == false, "Not a string: complete them")
    }

    @Test("LiveRepository: a subtask parked in Someday without a project opens with task(_:)",
          arguments: StoreKind.allCases)
    func liveParkedSubtask(kind: StoreKind) async throws {
        let h = try await Harness(kind, tasks: parkedSubtaskTree(now: now))
        try await expectParkedSubtaskOpens(in: h.repository)
    }

    @Test("LiveRepository: an open subtask of a completed parent leaves the list and stays in the parent's subtasks",
          arguments: StoreKind.allCases, [false, true])
    func liveOpenSubtaskOfCompletedParent(kind: StoreKind, keeps: Bool) async throws {
        let data = Fixtures.sample(.english)
        let h = try await Harness(kind, tasks: data.tasks, projects: data.projects, labels: data.labels)
        if keeps { try await h.repository.setKeepsOpenSubtasks(true) }
        let project = h.repository.project(home)
        #expect(await firstValue(from: project) { $0.map(\.id).contains(boxes) } != nil)

        let longTitle = try #require(try await h.task(parent))
        try await h.repository.perform(.complete(longTitle, at: now))
        #expect(
            await firstValue(from: project) { !$0.contains { $0.id == parent || $0.id == boxes } } != nil,
            "Both left the list, whatever the setting")
        #expect(await firstValue(from: h.repository.subtasks(of: parent))?.map(\.id) == [boxes])
        #expect(await firstValue(from: h.repository.task(boxes)) { $0?.id == boxes } != nil)
    }
}

/// A parent without a project ("np", in the Inbox) and its subtask "sp", parked in Someday:
/// the case of issue #136 that opened as "missing" while the task detail looked for its
/// task in the lists.
private func parkedSubtaskTree(now: Date) -> [TaskItem] {
    let parent = TaskItem(id: "np", title: "No project", createdAt: now, position: 1)
    var parked = TaskItem(id: "sp", title: "Parked subtask", parentID: "np", createdAt: now, position: 1)
    parked.start = .someday
    return [parent, parked]
}

/// The parked subtask is in no list, but `task(_:)` and its parent's subtasks have it.
private func expectParkedSubtaskOpens(in repository: any Repository) async throws {
    let inbox = try #require(await firstValue(from: repository.inbox()))
    #expect(inbox.map(\.id) == ["np"], "Someday takes the subtask out of the Inbox")
    let today = try #require(await firstValue(from: repository.today()))
    #expect(!(today.overdue + today.today + today.evening).contains { $0.id == "sp" })
    let upcoming = try #require(await firstValue(from: repository.upcoming()))
    #expect(!upcoming.flatMap(\.tasks).contains { $0.id == "sp" })

    let task = try #require(await firstValue(from: repository.task("sp")) { $0 != nil } ?? nil)
    #expect(task.title == "Parked subtask")
    #expect(task.start == .someday)
    #expect(task.projectID == nil)
    #expect(await firstValue(from: repository.subtasks(of: "np"))?.map(\.id) == ["sp"])
}
