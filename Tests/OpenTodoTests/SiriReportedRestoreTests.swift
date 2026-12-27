import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #81: an ordinary account is reported as encrypted, and a server restore gives the ID of a
/// task that a shortcut stored to another owner's. Either can come first, or both while an intent reads.
/// The other owner's task is then neither looked up, named nor completed, and the answer doesn't tell
/// the two apart. What each does alone is in SiriEncryptedSessionTests and SiriRestoredTaskTests. The
/// bridge is the test's own, never the app's. Invented data in memory only; "THEIRS" stands for the
/// other owner's text.
@Suite("A reported account after a server restore (issue #81)")
@MainActor
struct SiriReportedRestoreTests {
    /// What happens while an intent reads, each with the number of the read it comes at.
    private struct Events {
        /// The ID becomes the other owner's.
        var handover: Int?
        /// The account is reported as encrypted.
        var report: Int?
    }

    @MainActor
    private final class Reads {
        var count = 0
        var events = Events()
        weak var repository: InterruptedRepository?
    }

    private let bridge = QuickAddIntentBridge()
    private let owner = RouteOwner.account(AccountID(rawValue: "account-a"))
    private let base = FixtureRepository(
        projects: [Project(id: "reno", name: "THEIRS project"), Project(id: "garden", name: "Garden")],
        tasks: [
            TaskItem(id: "paint", title: "THEIRS paint", projectID: "reno", createdAt: Date()),
            TaskItem(id: "tape", title: "THEIRS tape", projectID: "reno", parentID: "paint", createdAt: Date()),
            TaskItem(id: "milk", title: "Milk", createdAt: Date()),
        ])
    private let reads = Reads()
    private let repository: InterruptedRepository

    init() async {
        let (bridge, reads) = (self.bridge, self.reads)
        repository = InterruptedRepository(base, replaced: ["reno"], marks: ["paint": "next-owner"]) {
            reads.count += 1
            if reads.events.handover == reads.count {
                reads.repository?.marks.withLock { $0["paint"] = "next-owner" }
            }
            if reads.events.report == reads.count { bridge.applyPrivacy(.reported("account-a")) }
        }
        reads.repository = repository
        bridge.isDeviceLocked = { false }
        bridge.isScreenLocked = { false }
        bridge.isInFront = { true }
        // Even a session that says it is unlocked opens nothing in a reported account.
        bridge.isSessionUnlocked = { _ in true }
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await base.setOffline(true)
        bridge.follow(repository, owner: owner)
    }

    // MARK: Complete Task

    @Test("Reported before it starts: no task is looked up, picked before or after the restore")
    func reportedFirst() async throws {
        bridge.applyPrivacy(.reported("account-a"))
        for shown in [earlier, theirs, milk] {
            await #expect(throws: TaskIntentError.accountUnavailable) {
                try await CompleteTaskIntent.complete(stored(shown), through: bridge).outcome
            }
            let target = try #require(bridge.intentTarget)
            await #expect(throws: TaskIntentError.accountUnavailable) {
                try await CompleteTaskIntent.choose(saved: stored(shown), in: target, through: bridge) { _ in
                    Issue.record("A title was shown")
                    return nil
                }
            }
        }
        #expect(reads.count == 0)
        await expectNothingWritten()
    }

    @Test("The ID is handed over and the account reported at any two reads: nothing is written or named")
    func bothWhileReading() async throws {
        #expect(try await complete(theirs, during: Events(report: 1)) == .refused)
        let total = reads.count
        #expect(total > 1, "The task, then its project")
        for handover in 1...total {
            for report in 1...total {
                let outcome = try await complete(
                    earlier, during: Events(handover: handover, report: report), ownAtFirst: true)
                // Nothing is read after the handover was noticed, so a later report does not come.
                let isReported = bridge.isReported(owner)
                let expected: CompleteTaskOutcome = isReported ? .refused : .notFound
                #expect(isReported || report > handover, "handover \(handover), report \(report)")
                #expect(outcome == expected, "handover \(handover), report \(report)")
            }
            // Without the report the other owner's task is not found, also right before the write.
            let outcome = try await complete(earlier, during: Events(handover: handover), ownAtFirst: true)
            #expect(outcome == .notFound, "handover \(handover)")
        }
        await expectNothingWritten()
    }

    @Test("A report while the task that was picked since the restore is read refuses it, as any other")
    func reportedWhileReadingTheirs() async throws {
        for report in 1...2 {
            #expect(try await complete(theirs, during: Events(report: report)) == .refused, "read \(report)")
            #expect(reads.count == 2)
        }
        #expect(try await complete(milk, during: Events(report: 1)) == .refused)
        await expectNothingWritten()
    }

    @Test("Once the report is settled, the task picked since the restore is completed, the earlier one is not")
    func settledAgain() async throws {
        #expect(try await complete(theirs, during: Events(report: 1)) == .refused)
        await expectNothingWritten()

        #expect(try await complete(earlier, during: Events()) == .notFound)
        await expectNothingWritten()
        let outcome = try await complete(theirs, during: Events())
        #expect(CompletionReceipt(outcome)?.title == "THEIRS paint", "Picked itself, so it may be named")
        #expect(await base.pendingCommands().map(\.taskID).contains("paint"))
        #expect(await base.task("paint")?.isCompleted == true)

        let ordinary = try await complete(milk, during: Events())
        #expect(CompletionReceipt(ordinary)?.commands.count == 1)
        #expect(await base.task("milk")?.isCompleted == true)

        // Reported after the write: the task stays completed, and its result names nothing.
        let target = try #require(bridge.intentTarget)
        bridge.applyPrivacy(.reported("account-a"))
        #expect(!bridge.showsContent(of: target))
        #expect(bridge.accountName(of: target) == nil)
    }

    // MARK: Pickers

    @Test("What Shortcuts asks for again keeps its identifiers, without a name and without a lookup")
    func savedWhileReported() async {
        let identifiers = [earlier, theirs, milk].map { stored($0) }
        bridge.applyPrivacy(.reported("account-a"))
        let saved = await TaskEntityQuery.saved(identifiers, from: bridge)
        #expect(saved.map(\.id) == identifiers)
        #expect(Set(saved.map(\.title)).count == 1, "The same text for each")
        #expect(saved.allSatisfy { !$0.title.contains("THEIRS") && $0.title != "Milk" && $0.projectName == nil })
        #expect(await find("THEIRS").isEmpty)
        #expect(reads.count == 0)
    }

    @Test("The ID is handed over or the account reported while Shortcuts looks its task up: it gets nothing")
    func lookupWhileReading() async {
        let identifiers = [stored(earlier)]
        begin(Events(), ownAtFirst: true)
        #expect(await TaskEntityQuery.saved(identifiers, from: bridge).map(\.id) == identifiers)
        let total = reads.count
        #expect(total > 1, "The projects, then the task")
        for read in 1...total {
            for events in [
                Events(handover: read), Events(report: read), Events(handover: read, report: read),
            ] {
                begin(events, ownAtFirst: true)
                #expect(await TaskEntityQuery.saved(identifiers, from: bridge).isEmpty, "\(events)")
            }
        }
        begin(Events(report: 1))
        #expect(await find("THEIRS").isEmpty)

        // Neither: what is picked now is the next owner's task, with its mark.
        begin(Events())
        #expect(await find("THEIRS paint").map(\.id) == [stored(theirs)])
    }

    // MARK: Add Task

    @Test("Add Task: the other owner's project gets nothing, whether the report comes before or during the read")
    func addToReplacedProject() async throws {
        for report in [nil, 0, 1] as [Int?] {
            begin(Events(report: report))
            if report == 0 { bridge.applyPrivacy(.reported("account-a")) }
            await #expect(throws: AddTaskIntentError.notSaved) { try await add(to: "reno") }
            await expectNothingWritten()
        }
    }

    @Test("Add Task: another project and the Inbox take their tasks in a reported account, and nothing is named")
    func addElsewhere() async throws {
        for (project, report) in [(nil, 0), ("garden", 0), ("garden", 1)] as [(ProjectID?, Int)] {
            begin(Events(report: report))
            if report == 0 { bridge.applyPrivacy(.reported("account-a")) }
            let before = await base.pendingCommands().count
            let added = try await add(to: project)
            #expect(await base.pendingCommands().count == before + 1)
            #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Task added.")
        }
        // Not reported, the answer names both.
        begin(Events())
        let added = try await add(to: "garden")
        #expect(text(AddTaskIntent.answer(for: added, through: bridge)) == "Added “Buy paint” to Garden.")
    }

    // MARK: - Helpers

    /// As a shortcut has the task stored from before the restore.
    private var earlier: ShownTask { ShownTask("paint") }
    /// As it is picked since: the next owner's.
    private var theirs: ShownTask { ShownTask("paint", namesake: "next-owner") }
    private var milk: ShownTask { ShownTask("milk") }

    private func stored(_ shown: ShownTask) -> String { Routed(shown, owner: owner).intentIdentifier }

    /// Counts the reads from here. The account is not reported yet, and the ID is still the own task's
    /// when `ownAtFirst`.
    private func begin(_ events: Events, ownAtFirst: Bool = false) {
        (reads.count, reads.events) = (0, events)
        bridge.applyPrivacy(.legacy)
        repository.marks.withLock { $0["paint"] = ownAtFirst ? nil : "next-owner" }
    }

    private func complete(
        _ shown: ShownTask, during events: Events, ownAtFirst: Bool = false
    ) async throws -> CompleteTaskOutcome {
        begin(events, ownAtFirst: ownAtFirst)
        return try await CompleteTaskIntent.complete(stored(shown), through: bridge).outcome
    }

    /// What the task picker offers for `text`.
    private func find(_ text: String) async -> [TaskEntity] {
        await TaskEntityQuery.choices(from: bridge) { target in
            await TaskShortcutQuery.openTasks(matching: text, in: target.repository)
        }
    }

    private func add(to project: ProjectID?) async throws -> AddTaskIntent.Added {
        let identifier = project.map { ProjectRef($0, owner: owner).intentIdentifier }
        return try await AddTaskIntent.add("Buy paint", to: identifier, due: nil, through: bridge)
    }

    private func expectNothingWritten(sourceLocation: SourceLocation = #_sourceLocation) async {
        #expect(await base.pendingCommands().isEmpty, sourceLocation: sourceLocation)
    }

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }
}
