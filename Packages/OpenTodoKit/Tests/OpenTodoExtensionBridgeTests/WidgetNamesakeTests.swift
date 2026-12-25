import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

/// Issue #81: after a server restore another owner's task can have the ID of one the app keeps
/// aside. A change made on its row says so, and a waiting one from before is not taken for it.
@Suite("Another task with the same ID in the Today widget")
struct WidgetNamesakeTests {
    private let calendar = utcCalendar
    private var today: CalendarDay { CalendarDay(referenceNow, in: calendar) }

    private var state: SharedTodayState {
        var marked = item("a", due: today)
        marked.namesake = "n1"
        return todayState(items: [marked, item("b", due: today)])
    }

    private func change(_ action: ExtensionCommand.Action, namesake: String?) -> ExtensionCommand {
        ExtensionCommand(
            accountID: "account-1", action: action, issuedAt: referenceNow, source: .widget, namesake: namesake)
    }

    private func rows(_ queued: [ExtensionCommand]) -> [WidgetTodayContent.Row] {
        WidgetTodayContent.make(state: state, queued: queued, now: referenceNow, calendar: calendar).rows
    }

    @Test("The row's button queues a completion and a reopening with its mark")
    func commands() throws {
        #expect(rows([]).map(\.namesake) == ["n1", nil])
        for (row, id) in zip(rows([]), ["a", "b"] as [TaskID]) {
            let command = try WidgetCompletion.command(
                taskID: row.id.rawValue, namesake: row.namesake, drawnFor: "account-1", state: state, at: referenceNow
            ).get()
            #expect(command.shown == ShownTask(id, namesake: row.namesake))
            let queued = [command, change(.complete(id), namesake: "older")]
            let reopening = try WidgetCompletion.reopen(
                taskID: row.id.rawValue, namesake: row.namesake, drawnFor: "account-1", state: state, queued: queued,
                at: referenceNow
            ).get()
            #expect(reopening.command.shown == command.shown)
            #expect(reopening.withdrawn == [command.id], "Not the completion of the other task")
        }
    }

    @Test("A waiting completion checks only the row it was made on")
    func checked() {
        #expect(rows([change(.complete("a"), namesake: nil)]).map(\.isCompleted) == [false, false])
        #expect(rows([change(.complete("a"), namesake: "n1")]).map(\.isCompleted) == [true, false])
        #expect(
            rows([change(.complete("a"), namesake: "n1"), change(.reopen("a"), namesake: nil)]).map(\.isCompleted)
                == [true, false])
        #expect(
            rows([change(.complete("a"), namesake: "n1"), change(.reopen("a"), namesake: "n1")]).map(\.isCompleted)
                == [false, false])
    }

    @Test("The mark is optional in the file: an earlier build's change has none")
    func files() throws {
        let marked = change(.complete("a"), namesake: "n1")
        #expect(try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(marked)) == marked)
        let data = try ExtensionCoder.encode(change(.reopen("a"), namesake: nil))
        #expect(!String(decoding: data, as: UTF8.self).contains("namesake"))
        #expect(try ExtensionCoder.decode(ExtensionCommand.self, from: data).shown == ShownTask("a"))
        #expect(try ExtensionCoder.decode(SharedTodayState.self, from: ExtensionCoder.encode(state)) == state)
    }
}
