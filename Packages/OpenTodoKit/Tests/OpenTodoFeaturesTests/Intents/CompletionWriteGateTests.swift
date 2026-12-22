import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

// Issue #60: Complete Task reads the task, its project and its subtasks before it writes. The
// account can change or lock meanwhile, so the caller is asked once more right before the
// first write (`mayWrite`).

private let now = Fixtures.referenceDate

@Suite("Complete Task asks again before it writes")
@MainActor
struct CompletionWriteGateTests {
    private let repository = FixtureRepository(
        projects: [Project(id: "p1", name: "Home")],
        tasks: [
            TaskItem(id: "t1", title: "Clean up", projectID: "p1", createdAt: now),
            TaskItem(id: "s1", title: "Kitchen", projectID: "p1", parentID: "t1", createdAt: now),
            TaskItem(id: "s2", title: "Hall", projectID: "p1", parentID: "t1", createdAt: now),
        ],
        calendar: Fixtures.referenceCalendar, now: { now })

    init() async {
        // Offline, a write stays in `pendingCommands()`.
        await repository.setOffline(true)
    }

    @Test("Refused: neither the task nor a subtask is written")
    func refused() async {
        let outcome = await CompleteTaskAction.complete("t1", in: repository, at: now, mayWrite: { false })
        #expect(outcome == .refused)
        #expect(CompletionReceipt(outcome) == nil, "Nothing to reopen")
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Allowed: asked once for the task and its subtasks")
    func allowed() async throws {
        var asked = 0
        let outcome = await CompleteTaskAction.complete("t1", in: repository, at: now) {
            asked += 1
            return true
        }
        #expect(asked == 1)
        #expect(CompletionReceipt(outcome)?.commands.count == 3)
        #expect(await repository.pendingCommands().count == 3)
    }

    @Test("Nothing to write: not asked, and the outcome is still the reason")
    func nothingToWrite() async {
        let outcome = await CompleteTaskAction.complete("missing", in: repository, at: now) {
            Issue.record("Asked without a write")
            return false
        }
        #expect(outcome == .notFound)
    }
}
