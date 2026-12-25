import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

// Audit R7: the widget's completions are queued apart from the shares. The app's intake reads
// both folders as one queue and moves what a build before R7 queued with the shares; the app
// icon's Today count reads only the widget's completions, off the main actor.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let account = "account-1"

/// A shared folder and a ledger file in a fresh temporary folder.
private struct Folders {
    let root: URL
    let container: SharedContainer
    let ledger: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WidgetCompletionIntakeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
    }

    var queue: URL { container.url.appendingPathComponent("queue", isDirectory: true) }
    var changes: URL { container.url.appendingPathComponent("widget-changes", isDirectory: true) }

    /// Writes `command` where a build before R7 queued it: `queue/`.
    func queueAsEarlierBuild(_ command: ExtensionCommand) throws {
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        try ExtensionCoder.encode(command).write(to: queue.appendingPathComponent("\(command.id.rawValue).json"))
    }

    func files(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func complete(_ id: TaskID, at date: Date) -> ExtensionCommand {
    ExtensionCommand(accountID: account, action: .complete(id), issuedAt: date, source: .widget)
}

private func share(_ title: String, at date: Date) -> ExtensionCommand {
    ExtensionCommand(
        accountID: account,
        action: .create(taskID: .generate(), title: title, notes: String(repeating: "Shared text. ", count: 2_000)),
        issuedAt: date, source: .share)
}

@Suite("Widget completions and the app (audit R7)")
struct WidgetCompletionIntakeTests {
    @Test("The intake takes in an earlier build's completions and new ones in order, and leaves no file behind")
    func takesInBothLayouts() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let data = Fixtures.sample(.english)
        let repository = FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: calendar, now: { now })
        let earlier = complete(T.callPlumber.en, at: now.addingTimeInterval(-60))
        let shared = share("Read later", at: now.addingTimeInterval(-30))
        let current = complete(T.longTitle.en, at: now.addingTimeInterval(-10))
        try folders.queueAsEarlierBuild(earlier)
        try folders.queueAsEarlierBuild(shared)
        try folders.container.enqueue(current)
        #expect(folders.files(in: folders.changes) == ["\(current.id.rawValue).json"])

        let intake = ExtensionCommandIntake(
            container: folders.container, accountID: account, repository: repository, ledgerFile: folders.ledger,
            now: { now })
        let report = await intake.takeIn()
        #expect(report.stored == [earlier.id, shared.id, current.id], "Oldest first, across both folders")
        #expect(await repository.task(T.callPlumber.en)?.completedAt == earlier.issuedAt)
        #expect(await repository.task(T.longTitle.en)?.completedAt == current.issuedAt)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(folders.files(in: folders.queue).isEmpty && folders.files(in: folders.changes).isEmpty)
        #expect(
            FileManager.default.fileExists(
                atPath: folders.container.url.appendingPathComponent("queue-layout.json").path),
            "The move is recorded: the widget no longer looks among the shares")

        // Taken in once: the file of an earlier build that comes back is recognised.
        try folders.queueAsEarlierBuild(earlier)
        let again = await intake.takeIn()
        #expect(again.stored.isEmpty)
        #expect(again.alreadyTakenIn == [earlier.id])
    }

    @Test("The app icon's Today count reads the widget's completions, never a share; unreadable is no count")
    func todayCount() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let container = folders.container
        let today = CalendarDay(now, in: calendar)
        let tasks = ["a", "b", "c"].map {
            TaskItem(id: TaskID($0), title: "Task \($0)", due: .allDay(today), createdAt: now)
        }
        try container.writeState(
            SharedTodayPublisher.state(
                account: SharedAccount(id: account), ahead: TodayAhead(tasks: tasks, through: nil), now: now,
                calendar: calendar, dayStartMinutes: nil))
        try container.enqueue(complete("a", at: now))
        try container.enqueue(share("Read later", at: now))

        let count = await HomeScreenQuickAction.todayCount(in: container, now: now, calendar: calendar)
        #expect(count == 2)
        #expect(
            count
                == HomeScreenQuickAction.todayCount(
                    state: container.readState(), queued: container.queuedCommands(), now: now, calendar: calendar),
            "What the count was before R7")

        // The widget's completions can't be read now: the task it checked off still counts.
        let blocked = folders.changes.appendingPathComponent("blocked.json")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        #expect(await HomeScreenQuickAction.todayCount(in: container, now: now, calendar: calendar) == 3)
        try FileManager.default.removeItem(at: blocked)

        // Locked after a restart: no number rather than a wrong one.
        let state = container.url.appendingPathComponent("today.json")
        try FileManager.default.removeItem(at: state)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        #expect(await HomeScreenQuickAction.todayCount(in: container, now: now, calendar: calendar) == nil)
    }
}
