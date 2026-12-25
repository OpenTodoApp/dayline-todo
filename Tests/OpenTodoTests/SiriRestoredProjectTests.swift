import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #81: Add Task with a project that a shortcut stored before a server restore. Another owner's
/// project has the same ID since, and is listed like the earlier one. What the account's repository
/// decides is in LiveRestoreShortcutTests; here the intent has to ask it, and to say that nothing was
/// added. The bridge is the test's own, never the app's. Invented data in memory only.
@Suite("Add Task after a server restore (issue #81)")
@MainActor
struct SiriRestoredProjectTests {
    private let bridge = QuickAddIntentBridge()
    private let owner = RouteOwner.account(AccountID(rawValue: "account-a"))
    private let base = FixtureRepository(
        projects: [Project(id: "reno", name: "Reno"), Project(id: "garden", name: "Garden")], tasks: [])

    init() async {
        bridge.isDeviceLocked = { false }
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await base.setOffline(true)
        bridge.follow(InterruptedRepository(base, replaced: ["reno"]), owner: owner)
    }

    private func add(to project: ProjectID?) async throws -> AddTaskIntent.Added {
        let identifier = project.map { ProjectRef($0, owner: owner).intentIdentifier }
        return try await AddTaskIntent.add("Buy paint", to: identifier, due: nil, through: bridge)
    }

    @Test("The next owner's project gets nothing, nor does the Inbox, and Add Task reports an error")
    func nextOwner() async throws {
        // Shortcuts still resolves the project, so the intent runs with it.
        let identifier = ProjectRef("reno", owner: owner).intentIdentifier
        #expect(await ProjectEntityQuery.saved([identifier], from: bridge).map(\.id) == [identifier])

        for _ in 1...2 {
            await #expect(throws: AddTaskIntentError.notSaved) { try await add(to: "reno") }
        }

        #expect(await base.pendingCommands().isEmpty)
    }

    @Test("Another project and the Inbox take their tasks", arguments: [ProjectID("garden"), nil])
    func unaffected(_ project: ProjectID?) async throws {
        let added = try await add(to: project)

        #expect(added.draft.projectID == project)
        let commands = await base.pendingCommands()
        #expect(commands.count == 1)
        guard case let .create(_, task)? = commands.first else {
            Issue.record("Not a new task")
            return
        }
        #expect(task.title == "Buy paint" && task.projectID == project)
    }
}
