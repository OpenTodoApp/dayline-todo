import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// Issue #81: the withheld state says that an account is signed in whose content stays in the
// app. It carries no list of the account, so the widgets draw no task and queue nothing; at
// most it carries Today's number, for the day it is of.

@Suite("Widgets: the withheld state (issue #81)")
struct WidgetWithheldTests {
    @Test("Withheld carries no account, no task and no count; it is not signed out")
    func shape() {
        let state = SharedTodayState.withheld
        #expect(state.isWithheld)
        #expect(state.account == nil)
        #expect(state.withheldAccount == nil)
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
        #expect(body["withheldAccount"] == nil)
        #expect(try ExtensionCoder.decode(SharedTodayState.self, from: withheld).isWithheld)

        for state in [SharedTodayState.signedOut, todayState(items: [item("t1")])] {
            let data = try ExtensionCoder.encode(state)
            let keys = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
            #expect(!keys.contains("withheld"))
            #expect(!keys.contains("withheldAccount"))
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

    @Test("Nothing can be queued from a withheld folder: the share sheet leaves it to the app")
    func nothingQueued() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(todayState(items: [item("t1")]))
        try container.writeState(.withheld)
        #expect(container.readState()?.isWithheld == true)
        #expect(container.shareDestination() == .appOnly)
        let draft = SharedTaskDraft(title: "Invented title", notes: nil)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .appOnly)
        #expect(container.queuedCommands().isEmpty)

        // Also with Today's number, which names the account.
        try container.writeState(counting(3))
        #expect(container.shareDestination() == .appOnly)
        #expect(try container.queueSharedTask(draft, at: referenceNow) == .appOnly)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A share checked before the app withheld the account is refused under the lock, and nothing is written")
    func refusedUnderTheLock() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(.withheld)
        let command = ExtensionCommand(
            id: "share-1", accountID: "account-1",
            action: .create(taskID: "task-1", title: "Invented title", notes: nil), issuedAt: referenceNow,
            source: .share)
        #expect(throws: SharedContainerError.contentWithheld) {
            try container.enqueue(command, refusesWithheld: true)
        }
        #expect(container.queuedCommands().isEmpty)

        // An account whose list is shown queues as before.
        try container.writeState(todayState(items: []))
        try container.enqueue(command, refusesWithheld: true)
        #expect(container.queuedCommands() == [command])
    }

    @Test("An account that turns out to be encrypted leaves the folder at once, and nothing brings its list back")
    func withholdAccount() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        #expect(try !container.withhold("account-1"), "Nothing was ever written")
        #expect(!FileManager.default.fileExists(atPath: container.url.path))

        let list = todayState(items: [item("t1")])
        try container.writeState(list)
        let draft = SharedTaskDraft(title: "Invented title", notes: nil)
        guard case let .queued(waiting) = try container.queueSharedTask(draft, at: referenceNow) else {
            Issue.record("Not queued")
            return
        }
        // Another account's list is not touched, and it is still saved for.
        #expect(try !container.withhold("account-2"))
        #expect(container.readState() == list)
        #expect(container.shareDestination() == .inbox(SharedAccount(id: "account-1")))

        #expect(try container.withhold("account-1"))
        #expect(try !container.withhold("account-1"), "No second reload")
        #expect(container.shareDestination() == .appOnly)
        #expect(throws: SharedContainerError.contentWithheld) { try container.writeState(list) }
        #expect(container.readState() == .withholding(SharedWithheldAccount(id: "account-1")))
        #expect(container.queuedCommands() == [waiting], "What waits stays")

        // Its number and another account's list can still take the place.
        try container.writeState(counting(3))
        try container.writeState(todayState(account: "account-2", items: []))
        #expect(container.shareDestination() == .inbox(SharedAccount(id: "account-2")))
    }

    @Test("A share checked before the account was withheld is refused also when another state followed")
    func refusedAfterAnotherState() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        let command = ExtensionCommand(
            id: "share-1", accountID: "account-1",
            action: .create(taskID: "task-1", title: "Invented title", notes: nil), issuedAt: referenceNow,
            source: .share)
        for next in [SharedTodayState.signedOut, todayState(account: "account-2", items: [])] {
            try container.writeState(todayState(items: []))
            try container.withhold("account-1")
            // The app closes the account, or another one opens.
            try container.writeState(next)
            #expect(throws: SharedContainerError.accountSignedOut) {
                try container.enqueue(command, refusesWithheld: true)
            }
            #expect(container.queuedCommands().isEmpty)
            try container.writeState(.signedOut)
        }
    }
}

private let dayEnd = referenceNow.addingTimeInterval(3_600)

private func counting(_ count: Int, account: String = "account-1", until end: Date = dayEnd) -> SharedTodayState {
    .withholding(SharedWithheldAccount(id: account, today: .init(openCount: count, validUntil: end)))
}

@Suite("Widgets: Today's number while the content is withheld (issue #81)")
struct WidgetWithheldCountTests {
    @Test("On disk: the account's local ID, the number and its day's end, and no other key")
    func wire() throws {
        let state = counting(3)
        let data = try ExtensionCoder.encode(state)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["account"] == nil)
        #expect(body["withheld"] as? Bool == true)
        let account = try #require(body["withheldAccount"] as? [String: Any])
        #expect(Set(account.keys) == ["id", "today"])
        let today = try #require(account["today"] as? [String: Any])
        #expect(Set(today.keys) == ["openCount", "validUntil"])

        let decoded = try ExtensionCoder.decode(SharedTodayState.self, from: data)
        #expect(decoded == state)
        #expect(decoded.isWithheld)
        #expect(decoded.today.items.isEmpty)
        #expect(!state.hasSameContent(as: .withheld))
        #expect(!state.hasSameContent(as: counting(4)))
    }

    @Test("The widget shows the number until its day ends, without rows or an account")
    func content() {
        let timeline = WidgetTodayTimeline.make(
            state: .state(counting(3)), completions: nil, now: referenceNow, calendar: utcCalendar)
        #expect(timeline.entries.map(\.date) == [referenceNow, dayEnd])
        #expect(timeline.entries.map(\.content.status) == [.withheld, .withheld])
        #expect(timeline.entries.map(\.content.shownCount) == [3, nil])
        #expect(timeline.reload == .never)
        for entry in timeline.entries {
            #expect(entry.content.rows.isEmpty)
            #expect(entry.content.account == nil)
            #expect(entry.content.openCount == 0, "Nothing takes the number for a list's")
        }
    }

    @Test(
        "A number whose day is over, or that makes no sense, is not shown",
        arguments: [
            counting(3, until: referenceNow), counting(3, until: referenceNow.addingTimeInterval(-60)), counting(-1),
        ])
    func expired(_ state: SharedTodayState) {
        let content = WidgetTodayContent.make(state: state, queued: [], now: referenceNow, calendar: utcCalendar)
        #expect(content.status == .withheld)
        #expect(content.shownCount == nil)
    }

    @Test("Only a list and a withheld number are counted")
    func shownCount() {
        #expect(WidgetTodayContent(status: .ready, openCount: 4, withheldCount: 9).shownCount == 4)
        #expect(WidgetTodayContent(status: .withheld, openCount: 4, withheldCount: 9).shownCount == 9)
        #expect(WidgetTodayContent(status: .notReady, openCount: 4, withheldCount: 9).shownCount == nil)
        #expect(WidgetTodayContent(status: .signedOut, openCount: 4, withheldCount: 9).shownCount == nil)
    }

    @Test("Once its account signed out, the number is neither read nor written")
    func signedOut() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(counting(3))
        let stored = try Data(contentsOf: container.stateFile)
        try container.retire("account-1") { _ in true }
        // The signed-out state could not be written: the number is still in the file.
        try stored.write(to: container.stateFile)
        #expect(container.readState() == .signedOut)
        #expect(throws: SharedContainerError.accountSignedOut) { try container.writeState(counting(2)) }
    }

    @Test("Until the session is verified its own number stays; a list and another account's number go")
    func withholdKeepingCount() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(counting(3))
        #expect(try !container.withholdKeepingCount(of: "account-1"))
        #expect(container.readState() == counting(3))

        #expect(try container.withholdKeepingCount(of: "account-2"))
        #expect(container.readState() == .withheld)

        try container.writeState(todayState(items: [item("t1")]))
        #expect(try container.withholdKeepingCount(of: "account-1"))
        #expect(container.readState() == .withheld)
    }
}
