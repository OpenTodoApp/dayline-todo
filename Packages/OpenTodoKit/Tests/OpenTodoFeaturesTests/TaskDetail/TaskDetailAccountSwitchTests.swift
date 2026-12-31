import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// A task's detail that is still open when another account takes over its window (issue #49).
/// Both servers have a task with the same ID. The old detail ends the way the screens end it:
/// `leave()`, then its `run()` is cancelled. Invented data only.
@Suite("A task's editor while another account opens")
@MainActor
struct TaskDetailAccountSwitchTests {
    init() async { await rushIsOver() }

    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let id: TaskID = "same-id"

    /// One detail on screen.
    @MainActor
    private struct Editor {
        let detail: TaskDetailModel
        let run: Task<Void, Never>

        /// The window goes on without this detail.
        func close() {
            detail.leave()
            run.cancel()
        }
    }

    private func server(_ name: String) -> FixtureRepository {
        FixtureRepository(
            tasks: [TaskItem(id: Self.id, title: name, notes: "\(name) notes", createdAt: Self.now)],
            calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    private func open(
        _ repository: FixtureRepository, drafts: TaskEditDraftStore = TaskEditDraftStore()
    ) async throws -> Editor {
        let lists = TaskLists(
            repository: repository, editDrafts: drafts, toastDuration: .seconds(60), now: { Self.now },
            calendar: Fixtures.referenceCalendar)
        let detail = lists.detailModel(Self.id)
        let editor = Editor(detail: detail, run: Task { await detail.run() })
        try #require(await eventually { detail.phase == .loaded })
        return editor
    }

    /// As ``eventually(timeout:_:)``, for what only the repository knows.
    private func eventuallyStored(_ condition: @MainActor () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    @Test("Text typed just before the switch is saved in its own account, never under the same ID in the next one")
    func typedTextStaysInItsAccount() async throws {
        let (home, work) = (server("Home"), server("Work"))
        // The fixture lists what waits for sending only while it is offline.
        await work.setOffline(true)
        let old = try await open(home)
        old.detail.titleDraft = "Home, typed"
        old.detail.notesDraft = "Home notes, typed"

        old.close()
        let next = try await open(work)
        defer { next.run.cancel() }
        try #require(
            await eventuallyStored {
                let task = await home.task(Self.id)
                return task?.title == "Home, typed" && task?.notes == "Home notes, typed"
            })

        #expect(next.detail.titleDraft == "Work")
        #expect(next.detail.notesDraft == "Work notes")
        #expect(next.detail.noteConflict == nil)
        await next.detail.finishEdits(addsSubtask: true)
        #expect(await work.task(Self.id)?.title == "Work")
        #expect(await work.task(Self.id)?.notes == "Work notes")
        #expect(await work.pendingCommands().isEmpty)
    }

    @Test("Typing taken back just before the switch leaves each account its own version")
    func takenBackAtTheSwitch() async throws {
        let (home, work) = (server("Home"), server("Work"))
        // The fixture lists what waits for sending only while it is offline.
        await work.setOffline(true)
        let old = try await open(home)
        old.detail.titleDraft = "Home, typed"
        old.detail.notesDraft = "Home notes, typed"
        var revised = try #require(await home.task(Self.id))
        revised.title = "Home, revised"
        revised.notes = "Home notes, revised"
        await home.receiveRevision(revised)
        try #require(await eventually { old.detail.noteConflict != nil })
        old.detail.titleDraft = "Home"
        old.detail.notesDraft = "Home notes"

        old.close()
        let next = try await open(work)
        defer { next.run.cancel() }
        try #require(await eventually { !old.detail.isSavingEdits })
        #expect(await home.task(Self.id)?.title == "Home, revised")
        #expect(await home.task(Self.id)?.notes == "Home notes, revised")

        #expect(next.detail.titleDraft == "Work")
        #expect(next.detail.notesDraft == "Work notes")
        await next.detail.finishEdits(addsSubtask: true)
        #expect(await work.task(Self.id)?.title == "Work")
        #expect(await work.task(Self.id)?.notes == "Work notes")
        #expect(await work.pendingCommands().isEmpty)
    }

    @Test("A detail whose window went follows no later change")
    func closedDetailStopsFollowing() async throws {
        let home = server("Home")
        let old = try await open(home)
        old.close()
        await old.run.value

        var revised = try #require(await home.task(Self.id))
        revised.title = "Changed elsewhere"
        revised.notes = "Changed elsewhere too"
        // Another window still shows the task, so the revision has a detail to reach.
        let other = try await open(home)
        defer { other.run.cancel() }
        await home.receiveRevision(revised)
        try #require(await eventually { other.detail.titleDraft == "Changed elsewhere" })
        #expect(
            await staysTrue { old.detail.titleDraft == "Home" && old.detail.notesDraft == "Home notes" })
    }

    /// The switch closes the drafts before the departing field loses focus.
    @Test("Switching accounts keeps an unfinished subtask until the user adds it once")
    func subtaskTypedAtTheSwitch() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("account-switch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("drafts.json")
        let home = server("Home")
        let drafts = TaskEditDraftStore(file: file)
        let old = try await open(home, drafts: drafts)
        old.detail.subtaskDraft = "Buy a hose"

        try #require(await drafts.saveAll(addsSubtasks: false))
        drafts.close()
        old.close()
        await old.run.value
        try #require(await eventually { !old.detail.isSavingEdits })
        #expect(await home.allTasks().allSatisfy { $0.title != "Buy a hose" })

        let back = try await open(home, drafts: TaskEditDraftStore(file: file))
        defer { back.run.cancel() }
        try #require(await eventually { back.detail.subtaskDraft == "Buy a hose" })
        try #require(await back.detail.commitSubtask())
        #expect(await home.allTasks().count { $0.title == "Buy a hose" } == 1)

        let reopened = try await open(home, drafts: TaskEditDraftStore(file: file))
        defer { reopened.run.cancel() }
        #expect(await staysTrue { reopened.detail.subtaskDraft.isEmpty })
    }
}
