import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

// Taps on a widget row while the device's clock is set back between them, up to the task in the app.
// The queue's side is in WidgetClockSetBackTests.

private let now = Fixtures.referenceDate
private let account = "account-1"
private let offsets: [TimeInterval] = [-3_600, -2, 0, 2]
/// The IDs decide between equal times, so each case runs with both orders of them.
private let pairs: [(CommandID, CommandID)] = [("1", "2"), ("2", "1")]

/// An account with one task, the folder it shares with the widget, and its intake.
private struct Device {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("ExtensionClockSetBackTests-\(UUID().uuidString)", isDirectory: true)
    let repository: FixtureRepository
    let container: SharedContainer
    let state = SharedTodayState(
        account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: now, items: []))

    init() throws {
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        repository = FixtureRepository(
            projects: [], tasks: [TaskItem(id: "a", title: "Invented", createdAt: now.addingTimeInterval(-86_400))],
            calendar: Fixtures.referenceCalendar, now: { now })
        try container.writeState(state)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    func check(at seconds: TimeInterval, id: CommandID) throws {
        let command = WidgetCompletion.command(
            taskID: "a", drawnFor: account, state: state, at: now.addingTimeInterval(seconds), id: id)
        #expect(try container.enqueueCompletion(command.get()))
    }

    /// - Parameter completion: of the row on screen.
    func uncheck(
        at seconds: TimeInterval, id: CommandID, completion: ExtensionCommand.Reference? = nil
    ) throws -> WidgetCompletion.Reopening {
        try WidgetCompletion.reopen(
            taskID: "a", completion: completion, drawnFor: account, state: state,
            queued: container.queuedCompletions().commands ?? [], at: now.addingTimeInterval(seconds), id: id
        ).get()
    }

    /// A new launch each time, with the ledger on disk.
    @discardableResult
    func takeIn() async -> ExtensionIntakeReport {
        await ExtensionCommandIntake(
            container: container, accountID: account, repository: repository,
            ledgerFile: root.appendingPathComponent("Account/ledger.json"), now: { now }
        ).takeIn()
    }

    func completedAt() async throws -> Date? { try #require(await repository.currentTask("a")).completedAt }
}

@Suite("Taking in widget taps made while the clock was set back")
struct ExtensionClockSetBackTests {
    @Test("Checked and unchecked before the app ran: the task stays open", arguments: offsets, pairs)
    func uncheckedInTheQueue(seconds: TimeInterval, ids: (CommandID, CommandID)) async throws {
        let device = try Device()
        defer { device.cleanUp() }
        try device.check(at: 0, id: ids.0)
        try device.container.enqueueReopening(device.uncheck(at: seconds, id: ids.1))
        await device.takeIn()
        #expect(try await device.completedAt() == nil)
        #expect(device.container.queuedCommands().isEmpty)
    }

    @Test("The completion could not be withdrawn: performed first, then reopened", arguments: offsets, pairs)
    func notWithdrawn(seconds: TimeInterval, ids: (CommandID, CommandID)) async throws {
        let device = try Device()
        defer { device.cleanUp() }
        try device.check(at: 0, id: ids.0)
        try device.container.enqueue(device.uncheck(at: seconds, id: ids.1).command)
        let report = await device.takeIn()
        #expect(report.stored == [ids.0, ids.1])
        #expect(try await device.completedAt() == nil)
    }

    @Test("The app takes the completion in between the tap and the write of its reopen", arguments: offsets, pairs)
    func takenInDuringTheTap(seconds: TimeInterval, ids: (CommandID, CommandID)) async throws {
        let device = try Device()
        defer { device.cleanUp() }
        try device.check(at: 0, id: ids.0)
        let reopening = try device.uncheck(at: seconds, id: ids.1)
        await device.takeIn()
        #expect(try await device.completedAt() == now)
        try device.container.enqueueReopening(reopening)
        #expect(await device.takeIn().stored == [ids.1])
        #expect(try await device.completedAt() == nil)
        // Delivered again: nothing more.
        try await device.repository.perform(.complete(#require(await device.repository.currentTask("a")), at: now))
        try device.container.enqueue(reopening.command)
        #expect(await device.takeIn().alreadyTakenIn == [ids.1])
        #expect(try await device.completedAt() == now)
    }

    @Test("The app took the completion in before the tap on the row still on screen", arguments: offsets, pairs)
    func takenInBeforeTheTap(seconds: TimeInterval, ids: (CommandID, CommandID)) async throws {
        let device = try Device()
        defer { device.cleanUp() }
        try device.check(at: 0, id: ids.0)
        let row = ExtensionCommand.Reference(try #require(device.container.queuedCommands().first))
        await device.takeIn()
        try device.container.enqueueReopening(device.uncheck(at: seconds, id: ids.1, completion: row))
        #expect(await device.takeIn().stored == [ids.1])
        #expect(try await device.completedAt() == nil)
    }

    @Test(
        "Completed again in the app after the tap: that completion is not the one taken back",
        arguments: [-2, -1, 1] as [TimeInterval])
    func completedInTheApp(seconds: TimeInterval) async throws {
        let device = try Device()
        defer { device.cleanUp() }
        try device.check(at: 0, id: "c1")
        let row = ExtensionCommand.Reference(try #require(device.container.queuedCommands().first))
        await device.takeIn()
        try device.container.enqueueReopening(device.uncheck(at: -3, id: "r1", completion: row))
        let done = try #require(await device.repository.currentTask("a"))
        try await device.repository.perform(#require(Command.uncomplete(done)))
        let open = try #require(await device.repository.currentTask("a"))
        try await device.repository.perform(.complete(open, at: now.addingTimeInterval(seconds)))
        #expect(await device.takeIn().stored.isEmpty)
        #expect(try await device.completedAt() == now.addingTimeInterval(seconds))
    }

    @Test("Checked, unchecked and checked again: completed at the last tap", arguments: offsets, pairs)
    func checkedAgain(seconds: TimeInterval, ids: (CommandID, CommandID)) async throws {
        for takenInFirst in [false, true] {
            let device = try Device()
            defer { device.cleanUp() }
            try device.check(at: -5, id: "0")
            if takenInFirst { await device.takeIn() }
            try device.container.enqueueReopening(device.uncheck(at: 0, id: ids.0))
            try device.check(at: seconds, id: ids.1)
            await device.takeIn()
            #expect(try await device.completedAt() == now.addingTimeInterval(seconds))
            #expect(device.container.queuedCommands().isEmpty)
        }
    }

    @Test("The database keeps whole milliseconds: the completion is recognised by them")
    func milliseconds() {
        let reference = ExtensionCommand.Reference(id: "c1", issuedAt: Date(timeIntervalSince1970: 1_800_000_000.123_7))
        #expect(reference.completed(at: Date(timeIntervalSince1970: 1_800_000_000.124)))
        #expect(!reference.completed(at: Date(timeIntervalSince1970: 1_800_000_000.123)))
        #expect(!reference.completed(at: Date(timeIntervalSince1970: 1_800_000_000.126)))
    }
}
