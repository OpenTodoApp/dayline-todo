import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// Issue #81: the withheld state says that an account is signed in whose content stays in the
// app. It carries nothing of the account, so the widgets draw nothing and queue nothing.

@Suite("Widgets: the withheld state (issue #81)")
struct WidgetWithheldTests {
    @Test("Withheld carries no account, no task and no count; it is not signed out")
    func shape() {
        let state = SharedTodayState.withheld
        #expect(state.isWithheld)
        #expect(state.account == nil)
        #expect(state.today.items.isEmpty)
        #expect(state.notCompletableTaskIDs.isEmpty)
        #expect(!SharedTodayState.signedOut.isWithheld)
        #expect(!state.hasSameContent(as: .signedOut))
        #expect(state.hasSameContent(as: .withheld))

        // A state that names an account is never withheld.
        var named = todayState(items: [item("t1")])
        named.withheld = true
        #expect(!named.isWithheld)
    }

    @Test("On disk: the key only when withheld; an account's list and signed out are unchanged")
    func wire() throws {
        let withheld = try ExtensionCoder.encode(SharedTodayState.withheld)
        let body = try #require(try JSONSerialization.jsonObject(with: withheld) as? [String: Any])
        #expect(body["withheld"] as? Bool == true)
        #expect(body["account"] == nil)
        #expect(try ExtensionCoder.decode(SharedTodayState.self, from: withheld).isWithheld)

        for state in [SharedTodayState.signedOut, todayState(items: [item("t1")])] {
            let data = try ExtensionCoder.encode(state)
            let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
            #expect(!keys.contains("withheld"))
            #expect(try ExtensionCoder.decode(SharedTodayState.self, from: data) == state)
        }
    }

    @Test("The widget asks to open the app, draws nothing and waits for the app's reload")
    func content() throws {
        let content = WidgetTodayContent.make(state: .withheld, queued: [], now: referenceNow, calendar: utcCalendar)
        #expect(content.status == .withheld)
        #expect(content.rows.isEmpty)
        #expect(content.openCount == 0)
        #expect(content.account == nil)
        #expect(WidgetTodayContent.timelineDates(state: .withheld, now: referenceNow, calendar: utcCalendar).isEmpty)
        let timeline = WidgetTodayTimeline.make(
            state: .state(.withheld), completions: nil, now: referenceNow, calendar: utcCalendar)
        #expect(timeline.entries.map(\.content.status) == [.withheld])
        #expect(timeline.reload == .never)
    }

    @Test("Nothing can be queued from a withheld folder: the share sheet asks to open the app first")
    func nothingQueued() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(todayState(items: [item("t1")]))
        try container.writeState(.withheld)
        #expect(container.readState()?.isWithheld == true)
        #expect(container.shareDestination() == .openAppFirst)
        let draft = SharedTaskDraft(title: "Invented title", notes: nil)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .openAppFirst)
        #expect(container.queuedCommands().isEmpty)
    }
}
