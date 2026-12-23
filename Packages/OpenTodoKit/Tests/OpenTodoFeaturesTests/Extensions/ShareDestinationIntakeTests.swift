import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let accountID = "account-1"
private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")

/// A shared folder and a ledger file in a fresh temporary folder.
private struct Folders {
    let root: URL
    let container: SharedContainer
    let ledger: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShareDestinationIntakeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func intake(
        _ repository: any Repository, whileClosed: (@MainActor @Sendable () -> Bool)? = nil
    ) -> ExtensionCommandIntake {
        ExtensionCommandIntake(
            container: container, accountID: accountID, repository: repository, ledgerFile: ledger,
            whileClosed: whileClosed, now: { now })
    }

    /// Queues a share; `nil` for one saved without a choice of destinations.
    @discardableResult
    func share(
        _ title: String, in destination: ExtensionCommand.Destination?, account owner: String = accountID,
        after seconds: TimeInterval = 0
    ) throws -> ExtensionCommand {
        let command = ExtensionCommand(
            accountID: owner, action: .create(taskID: .generate(), title: title, notes: nil),
            issuedAt: now.addingTimeInterval(seconds), source: .share, destination: destination)
        try container.enqueue(command)
        return command
    }
}

private func account(with workspaces: [Workspace], tasks: [TaskItem] = []) -> FixtureRepository {
    FixtureRepository(tasks: tasks, calendar: Fixtures.referenceCalendar, now: { now }, workspaces: workspaces)
}

/// The destination a share is saved with: an Inbox, by its workspace.
private func inbox(_ workspace: WorkspaceID?) -> ExtensionCommand.Destination {
    ExtensionCommand.Destination(workspaceID: workspace)
}

/// Issue #60: what the share sheet bound to an account's workspace is taken in there, or not at all.
@Suite("Taking in shares saved to a picked Inbox")
struct ShareDestinationIntakeTests {
    @Test("A share goes to its workspace; the default one is written as before, without an ID")
    func placement() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = account(with: [personal, work])
        let picked = try folders.share("Picked", in: inbox(work.id))
        let standard = try folders.share("Default", in: inbox(personal.id), after: 1)
        let old = try folders.share("Old", in: nil, after: 2)

        let report = await folders.intake(repository).takeIn()
        #expect(report.stored == [picked.id, standard.id, old.id])
        #expect(try await repository.currentTask(picked.taskID)?.workspaceID == work.id)
        for command in [standard, old] {
            let task = try #require(try await repository.currentTask(command.taskID))
            #expect(task.workspaceID == nil)
        }
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A workspace that is gone: the share waits for another one, and holds nothing back")
    func goneWorkspace() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = account(with: [personal, work])
        let lost = try folders.share("Lost", in: inbox("ws-gone"))
        let next = try folders.share("Next", in: inbox(work.id), after: 1)

        let intake = folders.intake(repository)
        let report = await intake.takeIn()
        #expect(report.needsDestination == [lost.id])
        #expect(report.stored == [next.id])
        #expect(!report.stoppedEarly)
        #expect(folders.container.queuedCommands() == [lost])
        #expect(try await repository.currentTask(lost.taskID) == nil, "Not in the default workspace either")
        #expect(await intake.shareForReview == lost)
        #expect(await intake.workspacesForReview == [personal, work])

        // Only one of the account's workspaces is an answer.
        let draft = SharedTaskDraft(title: "Lost", notes: nil)
        #expect(try await !intake.reviseShare(lost, with: draft))
        #expect(try await !intake.reviseShare(lost, with: draft, destination: inbox(nil)))
        #expect(try await !intake.reviseShare(lost, with: draft, destination: inbox("ws-gone")))
        #expect(try await intake.reviseShare(lost, with: draft, destination: inbox(work.id)))
        #expect(await intake.takeIn().stored == [lost.id])
        #expect(try await repository.currentTask(lost.taskID)?.workspaceID == work.id)
        #expect(await intake.shareForReview == nil)
        #expect(await intake.workspacesForReview == nil)
    }

    @Test("Without any workspace now, the account's only Inbox is offered and not taken")
    func noWorkspacesLeft() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = account(with: [])
        let lost = try folders.share("Lost", in: inbox(work.id))
        let intake = folders.intake(repository)
        #expect(await intake.takeIn().needsDestination == [lost.id])
        #expect(await intake.workspacesForReview == [])
        #expect(
            try await intake.reviseShare(
                lost, with: SharedTaskDraft(title: "Lost", notes: nil), destination: inbox(nil)))
        #expect(await intake.takeIn().stored == [lost.id])
    }

    @Test("For an account that is not open only shares saved to its Inboxes are taken in, once")
    func closedAccount() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let task = TaskItem(id: "task-1", title: "Open", createdAt: now)
        let repository = account(with: [personal, work], tasks: [task])
        let completion = ExtensionCommand(
            accountID: accountID, action: .complete(task.id), issuedAt: now, source: .widget)
        try folders.container.enqueue(completion)
        let old = try folders.share("Old", in: nil, after: 1)
        let bound = try folders.share("Bound", in: inbox(work.id), after: 2)
        let other = try folders.share("Other", in: inbox(nil), account: "account-2", after: 3)

        let report = await folders.intake(repository, whileClosed: { true }).takeIn()
        #expect(report.stored == [bound.id])
        #expect(try await repository.currentTask(bound.taskID)?.workspaceID == work.id)
        #expect(try await repository.currentTask(task.id)?.isCompleted == false)
        #expect(Set(folders.container.queuedCommands().map(\.id)) == [completion.id, old.id, other.id])

        // Open again, and the same share delivered a second time.
        try folders.container.enqueue(bound)
        let opened = await folders.intake(repository).takeIn()
        #expect(opened.alreadyTakenIn == [bound.id])
        #expect(Set(opened.stored) == [completion.id, old.id])
        #expect(folders.container.queuedCommands() == [other])
    }

    @Test("Nothing is stored for a closed account once it may not be written to")
    func mayNotWrite() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = account(with: [personal, work])
        let bound = try folders.share("Bound", in: inbox(work.id))
        let report = await folders.intake(repository, whileClosed: { false }).takeIn()
        #expect(report.stoppedEarly)
        #expect(!report.hasChanges)
        #expect(try await repository.currentTask(bound.taskID) == nil)
        #expect(folders.container.queuedCommands() == [bound])
    }

    @Test("Review: another Inbox is picked by the user, never for them")
    @MainActor
    func review() throws {
        let lost = ExtensionCommand(
            accountID: accountID, action: .create(taskID: "t", title: "Lost", notes: nil), issuedAt: now,
            source: .share, destination: inbox("ws-gone"))
        let review = ShareReview()
        review.show(lost, workspaces: [personal, work])
        let editor = try #require(review.editor)
        #expect(editor.places.map(\.workspace) == [personal, work])
        #expect(editor.needsPlace)
        editor.title = "Edited"
        editor.place = inbox(work.id)
        #expect(!editor.needsPlace)
        // The picked one goes as well: the edit stays, the choice does not.
        review.show(lost, workspaces: [personal])
        #expect(review.editor === editor)
        #expect(editor.title == "Edited")
        #expect(editor.needsPlace)
        review.show(lost, workspaces: [])
        #expect(editor.places.map(\.id) == [inbox(nil)])
        #expect(editor.needsPlace)
        review.show(lost)
        #expect(!editor.needsPlace)
    }
}
