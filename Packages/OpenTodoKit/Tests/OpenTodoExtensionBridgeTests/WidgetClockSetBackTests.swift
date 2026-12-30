import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// The widget's queue goes by the time of each tap. When the clock was set back between two taps on a
// row, or both have the same time, the app performed them in the wrong order: a task that was checked
// and unchecked got completed, and one that was checked again got reopened. What the app makes of it is
// in ExtensionClockSetBackTests.

private let account = "account-1"

private func change(
    _ action: ExtensionCommand.Action, account: String = account, at seconds: TimeInterval, id: CommandID,
    namesake: String? = nil
) -> ExtensionCommand {
    ExtensionCommand(
        id: id, accountID: account, action: action, issuedAt: referenceNow.addingTimeInterval(seconds),
        source: .widget, namesake: namesake)
}

/// `command` after `earlier`, whatever their times say.
private func after(_ earlier: ExtensionCommand, _ command: ExtensionCommand) -> ExtensionCommand {
    var command = command
    command.follows = ExtensionCommand.Reference(earlier)
    return command
}

@Suite("Widget taps while the clock is set back")
struct WidgetClockSetBackTests {
    private let state = todayState(items: [item("a"), item("b")])

    private func isChecked(_ container: SharedContainer) -> Bool? {
        WidgetTodayContent.make(
            state: state, queued: container.queuedCompletions().commands ?? [], now: referenceNow, calendar: utcCalendar
        ).rows.first?.isCompleted
    }

    private func reopening(
        in container: SharedContainer, at seconds: TimeInterval, id: CommandID,
        completion: ExtensionCommand.Reference? = nil
    ) throws -> WidgetCompletion.Reopening {
        try WidgetCompletion.reopen(
            taskID: "a", completion: completion, drawnFor: account, state: state,
            queued: container.queuedCompletions().commands ?? [], at: referenceNow.addingTimeInterval(seconds), id: id
        ).get()
    }

    // The IDs decide between equal times, so each case runs with both orders of them.
    @Test(
        "Unchecked after the clock was set back, or at the same time: the completion is withdrawn",
        arguments: [-3_600, -2, 0, 2] as [TimeInterval], [("1", "2"), ("2", "1")] as [(CommandID, CommandID)])
    func reopenWithdraws(seconds: TimeInterval, ids: (CommandID, CommandID)) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(state)
        #expect(try container.enqueueCompletion(change(.complete("a"), at: 0, id: ids.0)))
        #expect(isChecked(container) == true)
        try container.enqueueReopening(reopening(in: container, at: seconds, id: ids.1))
        #expect(container.queuedCommands().map(\.id) == [ids.1])
        #expect(isChecked(container) == false)
    }

    @Test(
        "A completion that could not be withdrawn still comes before its reopen, for the widget and the app",
        arguments: [-3_600, -2, 0, 2] as [TimeInterval], [("1", "2"), ("2", "1")] as [(CommandID, CommandID)])
    func reopenAfterItsCompletion(seconds: TimeInterval, ids: (CommandID, CommandID)) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(state)
        try container.enqueueCompletion(change(.complete("a"), at: 0, id: ids.0))
        try container.enqueue(reopening(in: container, at: seconds, id: ids.1).command)
        #expect(container.queuedCommands().map(\.id) == [ids.0, ids.1])
        #expect(container.waitingCommands(for: account)?.map(\.id) == [ids.0, ids.1])
        #expect(isChecked(container) == false)
    }

    @Test(
        "Checked again after the clock was set back, or at the same time: the last tap counts",
        arguments: [-3_600, -2, 0, 2] as [TimeInterval], [("1", "2"), ("2", "1")] as [(CommandID, CommandID)])
    func checkedAgain(seconds: TimeInterval, ids: (CommandID, CommandID)) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(state)
        try container.enqueueReopening(reopening(in: container, at: 0, id: ids.0))
        let again = change(.complete("a"), at: seconds, id: ids.1)
        #expect(try container.enqueueCompletion(again))
        #expect(container.queuedCommands().map(\.id) == [ids.0, ids.1])
        #expect(container.queuedCommands().last?.issuedAt == again.issuedAt, "The task is completed at the tap")
        #expect(isChecked(container) == true)
        // A second widget that was not drawn again yet.
        #expect(try !container.enqueueCompletion(change(.complete("a"), at: seconds - 1, id: "3")))
        // And unchecked once more, with the clock set back again.
        try container.enqueueReopening(reopening(in: container, at: seconds - 5, id: "4"))
        #expect(Set(container.queuedCommands().map(\.id)) == [ids.0, "4"])
        #expect(isChecked(container) == false)
        #expect(try container.enqueueCompletion(change(.complete("a"), at: seconds - 9, id: "5")))
        #expect(container.queuedCommands().last?.id == "5")
        #expect(isChecked(container) == true)
    }

    @Test("The row carries the completion that checks it; its reopen names it only when the time does not tell")
    func rowsReference() throws {
        let done = change(.complete("a"), at: 0, id: "c1")
        let rows = WidgetTodayContent.make(state: state, queued: [done], now: referenceNow, calendar: utcCalendar).rows
        #expect(rows.map(\.completion) == [ExtensionCommand.Reference(done), nil])
        // Taken in by the app since the row was drawn: nothing is queued any more.
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        func follows(_ seconds: TimeInterval, _ completion: ExtensionCommand.Reference?) throws -> CommandID? {
            try reopening(in: temporary.container, at: seconds, id: "r1", completion: completion).command.follows?.id
        }
        #expect(try follows(-2, rows[0].completion) == "c1")
        #expect(try follows(0, rows[0].completion) == "c1")
        #expect(try follows(2, rows[0].completion) == nil)
        #expect(try follows(-2, nil) == nil, "A row drawn by an earlier build")
    }

    @Test("Only the later command of the row moves: every other one keeps its place, and so does another account's")
    func othersStay() {
        let done = change(.complete("a"), at: 0, id: "c1")
        let undone = after(done, change(.reopen("a"), at: -10, id: "r1"))
        let others = [
            change(.create(taskID: "new", title: "Share", notes: nil), at: -12, id: "o1"),
            change(.complete("b"), at: -8, id: "o2"), change(.reopen("a"), account: "B", at: -6, id: "o3"),
            change(.complete("a"), at: -4, id: "o4", namesake: "n1"),
            change(.complete("b"), account: "B", at: 0, id: "c0"),
            change(.reopen("b"), at: 0, id: "c2"), change(.reopen("b"), account: "B", at: 5, id: "o5"),
        ]
        let ordered = ExtensionCommand.inOrder((others + [undone, done]).shuffled())
        #expect(ordered.map(\.id) == ["o1", "o2", "o3", "o4", "c0", "c1", "r1", "c2", "o5"])
        #expect(ordered.map(\.id).filter { $0 != "c1" && $0 != "r1" } == others.map(\.id))

        // A reference to another row's or account's command, to itself or in a circle changes nothing.
        for foreign in [others[2], others[3], others[5], others[6]] {
            let command = after(foreign, change(.complete("a"), at: -20, id: "x"))
            #expect(ExtensionCommand.inOrder(others + [command]).first?.id == "x")
        }
        let itself = after(undone, undone)
        #expect(ExtensionCommand.inOrder([done, itself]).map(\.id) == ["r1", "c1"])
        let circle = [after(undone, done), undone]
        #expect(Set(ExtensionCommand.inOrder(circle).map(\.id)) == ["r1", "c1"])
        #expect(ExtensionCommand.inOrder(circle) == ExtensionCommand.inOrder(circle.reversed()))
    }

    @Test("Without a reference the order is by time and ID, and the file is what an earlier build writes")
    func files() throws {
        // The fields of the build before the reference.
        struct EarlierCommand: Codable, Equatable {
            var version: Int
            var id: CommandID
            var accountID: String
            var action: ExtensionCommand.Action
            var issuedAt: Date
            var source: ExtensionCommand.Source
            var namesake: String?
        }
        let done = change(.complete("a"), at: 0, id: "c1", namesake: "n1")
        #expect(!String(decoding: try ExtensionCoder.encode(done), as: UTF8.self).contains("follows"))
        let earlier = try ExtensionCoder.decode(EarlierCommand.self, from: ExtensionCoder.encode(done))
        #expect(try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(earlier)) == done)

        let undone = after(done, change(.reopen("a"), at: -2, id: "r1", namesake: "n1"))
        #expect(try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(undone)) == undone)
        let read = try ExtensionCoder.decode(EarlierCommand.self, from: ExtensionCoder.encode(undone))
        #expect(read.id == "r1" && read.issuedAt == undone.issuedAt && read.version == ExtensionSchema.version)

        let commands = (0..<40).map { change(.complete("a"), at: TimeInterval($0 % 7), id: CommandID("\($0)")) }
        #expect(
            ExtensionCommand.inOrder(commands.shuffled())
                == commands.sorted { ($0.issuedAt, $0.id) < ($1.issuedAt, $1.id) })
    }

    @Test("Another account's reopen neither withdraws nor moves this account's completion")
    func otherAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = change(.complete("a"), at: 0, id: "c1")
        try container.enqueue(done)
        try container.enqueueReopening(
            WidgetCompletion.Reopening(command: change(.reopen("a"), account: "B", at: -2, id: "r1"), withdrawn: ["c1"])
        )
        #expect(container.queuedCommands().map(\.id) == ["r1", "c1"])
        #expect(try container.enqueueCompletion(change(.complete("a"), account: "B", at: -4, id: "c2")))
        #expect(container.queuedCommands().map(\.id) == ["r1", "c2", "c1"])
        #expect(container.queuedCommands().last == done)
    }
}
