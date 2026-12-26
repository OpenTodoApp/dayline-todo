import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #81: Complete Task with a task that a shortcut stored before a server restore. Another owner's
/// task has the same ID since. What the account's repository decides is in LiveRestoreDelayedActionTests;
/// here the intent and its picker have to ask it. The bridge is the test's own, never the app's. Invented
/// data in memory only.
@Suite("Complete Task after a server restore (issue #81)")
@MainActor
struct SiriRestoredTaskTests {
    private let bridge = QuickAddIntentBridge()
    private let owner = RouteOwner.account(AccountID(rawValue: "account-a"))
    private let base = FixtureRepository(
        projects: [Project(id: "reno", name: "Reno")],
        tasks: [
            TaskItem(id: "paint", title: "Paint", projectID: "reno", createdAt: Date()),
            TaskItem(id: "milk", title: "Milk", createdAt: Date()),
        ])

    init() async {
        bridge.isDeviceLocked = { false }
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await base.setOffline(true)
        bridge.follow(InterruptedRepository(base, marks: ["paint": "next-owner"]), owner: owner)
    }

    /// As a shortcut has the task stored from before the restore.
    private func stored(_ task: TaskID) -> String { TaskRef(task, owner: owner).intentIdentifier }

    /// What the task picker offers for `text`.
    private func find(_ text: String) async -> [TaskEntity] {
        await TaskEntityQuery.choices(from: bridge) { target in
            await TaskShortcutQuery.openTasks(matching: text, in: target.repository)
        }
    }

    @Test("The next owner's task is not found by the stored one, nor completed or named")
    func nextOwner() async throws {
        #expect(await TaskEntityQuery.saved([stored("paint")], from: bridge).isEmpty)

        for _ in 1...2 {
            let outcome = try await CompleteTaskIntent.complete(stored("paint"), through: bridge).outcome
            #expect(outcome == .notFound)
        }

        #expect(await base.pendingCommands().isEmpty)
    }

    @Test("Picked itself, the next owner's task is found and completed")
    func pickedAgain() async throws {
        let picked = try #require(await find("Paint").first)
        #expect(picked.id != stored("paint"))
        #expect(await TaskEntityQuery.saved([stored("paint"), picked.id], from: bridge).map(\.id) == [picked.id])

        let outcome = try await CompleteTaskIntent.complete(picked.id, through: bridge).outcome

        #expect(CompletionReceipt(outcome)?.commands.count == 1)
        #expect(await base.task("paint")?.isCompleted == true)
    }

    @Test("Any other task is stored and completed as before")
    func otherTask() async throws {
        #expect(await find("Milk").map(\.id) == [stored("milk")])

        let outcome = try await CompleteTaskIntent.complete(stored("milk"), through: bridge).outcome

        #expect(CompletionReceipt(outcome)?.commands.count == 1)
        #expect(await base.task("milk")?.isCompleted == true)
        #expect(await base.task("paint")?.isCompleted == false)
    }

    @Test("An encrypted account doesn't ask about the next owner's task instead of the stored one")
    func encryptedAccount() async throws {
        bridge.applyPrivacy(.unknown)
        bridge.isScreenLocked = { false }
        bridge.isSessionUnlocked = { _ in true }
        let target = try #require(bridge.intentTarget)
        let saved = stored("paint")

        await #expect(throws: TaskIntentError.notFound) {
            try await CompleteTaskIntent.choose(saved: saved, in: target, through: bridge) { _ in
                Issue.record("A title was shown")
                return nil
            }
        }

        #expect(await base.pendingCommands().isEmpty)
    }
}
