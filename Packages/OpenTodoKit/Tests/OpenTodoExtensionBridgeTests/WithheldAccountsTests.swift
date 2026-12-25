import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoExtensionBridge

// Issues #81 and #128: an account whose server said that it is encrypted now, while the app still has
// it open as an ordinary one. Its lists and names stay out of the folder until its next sign-in,
// whatever the Today state names meanwhile. The session decides about it: `ReportedEncryptionTests`.

@Suite("Shared container: withheld until the next sign-in (issues #81, #128)")
struct WithheldAccountsTests {
    private let list = todayState(items: [item("t1")])
    private let other = todayState(account: "account-2", items: [item("t2")])
    private let home = ShareChoice(target: ShareTarget(accountID: "account-1"), accountName: "Home")
    private let office = ShareChoice(target: ShareTarget(accountID: "account-2"), accountName: "Office")

    /// Nothing of account-1 can be read, chosen, written or saved for as plain text.
    private func expectWithheld(_ container: SharedContainer, _ moment: Comment) {
        #expect(container.readState()?.account?.id != "account-1", moment)
        if case let .lists(lists) = container.widgetListsRead() { #expect(lists.account.id != "account-1", moment) }
        let offered = WidgetListChoice.groups(in: container).flatMap(\.choices).map(\.id.account)
        #expect(!offered.contains("account-1"), moment)
        #expect(throws: SharedContainerError.contentWithheld, moment) { try container.writeState(list) }
        #expect(throws: SharedContainerError.contentWithheld, moment) { try container.writeWidgetLists(widgetLists()) }
        let share = ExtensionCommand(
            id: "share-1", accountID: "account-1",
            action: .create(taskID: "task-1", title: "Invented title", notes: nil), issuedAt: referenceNow,
            source: .share)
        #expect(throws: SharedContainerError.contentWithheld, moment) {
            try container.enqueue(share, refusesWithheld: true)
        }
        #expect(throws: SharedContainerError.shareTargetUnavailable, moment) {
            try container.enqueueShare(share, to: home.target)
        }
        #expect(container.queuedCommands().isEmpty, moment)
    }

    @Test("Another account's list, nobody and a list without a name in between do not let it back in")
    func lasts() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(list)
        try container.writeWidgetLists(widgetLists())
        try container.publishShareChoices(ShareChoices(choices: [home, office]))

        #expect(try container.withhold("account-1", untilSignIn: true))
        #expect(container.readState() == .withholding(SharedWithheldAccount(id: "account-1")))
        expectWithheld(container, "At once")
        #expect(try !container.withhold("account-1", untilSignIn: true), "No second reload")

        for state in [other, .signedOut, .withheld, counting(3), other] {
            try container.writeState(state)
            #expect(container.readState() == state)
            expectWithheld(container, "\(state)")
        }
        // The other account has everything.
        try container.writeWidgetLists(widgetLists(account: "account-2"))
        #expect(container.shownWidgetLists()?.account.id == "account-2")
        try container.publishShareChoices(ShareChoices(choices: [home, office]))
        #expect(container.shareChoices() == .found(ShareChoices(choices: [office], mustChoose: true)))
        // The same folder after a restart.
        expectWithheld(SharedContainer(url: container.url), "Read again")
    }

    @Test("Before the first list of the account was written, that one is refused too")
    func nothingWrittenYet() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        #expect(try !folder.container.withhold("account-1", untilSignIn: true))
        #expect(folder.container.stateRead() == .missing)
        expectWithheld(folder.container, "Its first list was on the way")
        #expect(folder.container.stateRead() == .missing)
    }

    @Test("A list that could not be replaced is not shown, nor are its Inbox and projects")
    func interrupted() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(list)
        try container.writeWidgetLists(widgetLists())
        try container.publishShareChoices(ShareChoices(choices: [home, office]))
        // The app ended right after the first of the writes.
        try container.withQueueLock { try container.recordWithheld("account-1") }

        #expect(container.stateRead() == .state(.withheld))
        #expect(container.widgetListsRead() == .missing)
        #expect(container.shareDestination() == .appOnly)
        #expect(container.shareChoices() == .found(ShareChoices(choices: [office], mustChoose: true)))
        expectWithheld(container, "Not replaced yet")
        // The app does it again at the next launch.
        #expect(try container.withhold("account-1", untilSignIn: true))
        #expect(!FileManager.default.fileExists(atPath: container.widgetListsFile.path))
        #expect(container.storedState() == .withholding(SharedWithheldAccount(id: "account-1")))
    }

    /// Writes files past every check of 1.1, as 1.0 does it for `today.json`.
    private func leaveContent(of account: String, in container: SharedContainer) throws {
        let state = todayState(account: account, items: [item("t1")])
        try container.write(ExtensionCoder.encode(state), to: container.stateFile)
        try container.write(ExtensionCoder.encode(widgetLists(account: account)), to: container.widgetListsFile)
        try container.write(
            ExtensionCoder.encode(ShareChoices(choices: [home, office])), to: container.shareChoicesFile)
    }

    /// The files that hold something for a reader, without the lock.
    private func files(in container: SharedContainer) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: container.url.path)
        return try Dictionary(
            uniqueKeysWithValues: names.filter { $0.hasSuffix(".json") }.map {
                ($0, try Data(contentsOf: container.url.appendingPathComponent($0)))
            })
    }

    @Test("What 1.0 wrote for an account on record goes once, and the record stays as it is")
    func writtenByRelease10() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.withhold("account-1", untilSignIn: true)
        let record = try Data(contentsOf: container.withheldFile)
        try leaveContent(of: "account-1", in: container)
        try #require(container.storedState()?.account?.id == "account-1")
        expectWithheld(container, "No reader shows it")

        #expect(try container.withholdRecorded("account-1"), "The widgets reload")
        #expect(container.storedState() == .withholding(SharedWithheldAccount(id: "account-1")))
        #expect(!FileManager.default.fileExists(atPath: container.widgetListsFile.path))
        #expect(container.shareChoices() == .found(ShareChoices(choices: [office], mustChoose: true)))
        let after = try files(in: container)
        for (name, data) in after {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains("Task ") && !text.contains(home.accountName), "\(name)")
        }
        #expect(after["withheld-accounts.json"] == record)
        expectWithheld(container, "Taken out")

        #expect(try !container.withholdRecorded("account-1"), "No second reload")
        #expect(try files(in: container) == after, "Nothing is written again")
        // It is let back in like any other account on record.
        #expect(try container.readmit("account-1"))
        try container.writeState(list)
        #expect(container.readState() == list)
    }

    @Test("The record counts for its own account only: another one's lists stay, also under a new ID")
    func recordOfAnother() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        #expect(try !container.withholdRecorded("account-2"), "No record")
        #expect(!FileManager.default.fileExists(atPath: container.url.path))

        try container.withhold("account-1", untilSignIn: true)
        try container.writeState(other)
        try container.writeWidgetLists(widgetLists(account: "account-2"))
        try container.publishShareChoices(ShareChoices(choices: [office]))
        let share = ExtensionCommand(
            id: "share-1", accountID: "account-1",
            action: .create(taskID: "task-1", title: "Invented title", notes: nil), issuedAt: referenceNow,
            source: .share)
        try container.enqueue(share)
        let before = try files(in: container)
        // Neither the account that is not on record, nor the one that is while another one is shown.
        for account in ["account-2", "account-1"] {
            #expect(try !container.withholdRecorded(account))
            #expect(try files(in: container) == before, "\(account)")
        }
        #expect(container.readState() == other)
        #expect(container.shownWidgetLists()?.account.id == "account-2")
        #expect(container.queuedCommands() == [share], "What waits stays")
    }

    @Test("Today's number and the address for sealed shares of an account on record stay")
    func recordKeepsCount() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.withhold("account-1", untilSignIn: true)
        try container.writeState(counting(3))
        #if canImport(CryptoKit)
        try container.publishShareInbox(ShareInboxKey().address(for: "account-1"))
        try #require(container.shareInbox()?.accountID == "account-1")
        #endif
        let before = try files(in: container)
        #expect(try !container.withholdRecorded("account-1"))
        #expect(try files(in: container) == before)
        #expect(container.readState() == counting(3))
    }

    @Test("A record that can't be read or is damaged says nothing about an account, and is not replaced")
    func unreadableRecord() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(list)
        try container.writeWidgetLists(widgetLists())
        let before = try files(in: container)
        try FileManager.default.createDirectory(at: container.withheldFile, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try container.withholdRecorded("account-1") }
        #expect(container.stateRead() == .state(.withheld), "Kept out while it can't be told")
        try FileManager.default.removeItem(at: container.withheldFile)
        #expect(try files(in: container) == before)
        #expect(container.readState() == list, "And there again after that")

        try Data("{".utf8).write(to: container.withheldFile)
        #expect(try !container.withholdRecorded("account-1"))
        #expect(container.readState() == list)
        #expect(container.shownWidgetLists() == widgetLists())
        #expect(try Data(contentsOf: container.withheldFile) == Data("{".utf8))
    }

    @Test("A sign-in without encryption lets this account back in, and no other one")
    func readmitted() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        #expect(try !container.readmit("account-1"), "Never withheld")
        #expect(!FileManager.default.fileExists(atPath: container.url.path))

        try container.writeState(list)
        try container.withhold("account-1", untilSignIn: true)
        try container.withhold("account-2", untilSignIn: true)
        #expect(try container.readmit("account-1"))
        #expect(container.readState() == .withheld, "Until its list is written again")
        #expect(try !container.readmit("account-1"))
        #expect(throws: SharedContainerError.contentWithheld) { try container.writeState(other) }
        try container.writeState(list)
        try container.writeWidgetLists(widgetLists())
        #expect(container.shownWidgetLists() == widgetLists())

        // One that is not in the state changes nothing there.
        #expect(try container.readmit("account-2"))
        #expect(container.readState() == list)
        #expect(!FileManager.default.fileExists(atPath: container.withheldFile.path))
        try container.writeState(other)
        #expect(container.readState() == other)
    }

    @Test("After a sign-in with encryption Today's number is written, and still no list")
    func count() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(list)
        try container.withhold("account-1", untilSignIn: true)
        try container.withholdKeepingCount(of: "account-1")
        #expect(try container.writeState(counting(3)))
        #expect(container.readState() == counting(3))
        #expect(try !container.withholdKeepingCount(of: "account-1"))
        expectWithheld(container, "Only the number")
        #expect(container.readState() == counting(3))
    }

    @Test("Signing the account out takes it off the record, and it stays signed out", arguments: [true, false])
    func signedOut(isRetired: Bool) throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.withhold("account-1", untilSignIn: true)
        try container.withhold("account-2", untilSignIn: true)
        if isRetired {
            try container.retire("account-1") { _ in true }
        } else {
            try container.reset(retiring: "account-1")
        }
        #expect(!container.isWithheldUntilSignIn("account-1"))
        #expect(container.isWithheldUntilSignIn("account-2"))
        #expect(throws: SharedContainerError.accountSignedOut) { try container.writeState(list) }
    }

    @Test("A record that can't be read keeps every list out and is not replaced; a damaged one is written again")
    func unreadable() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(list)
        try FileManager.default.createDirectory(at: container.withheldFile, withIntermediateDirectories: false)
        #expect(container.stateRead() == .state(.withheld))
        #expect(throws: (any Error).self) { try container.withhold("account-1", untilSignIn: true) }
        #expect(container.storedState()?.account == nil, "Its list goes all the same")
        #expect(throws: (any Error).self) { try container.readmit("account-1") }
        #expect(throws: SharedContainerError.contentWithheld) { try container.writeState(other) }

        try FileManager.default.removeItem(at: container.withheldFile)
        try Data("{".utf8).write(to: container.withheldFile)
        try container.writeState(other)
        #expect(container.readState() == other)
        try container.withhold("account-1", untilSignIn: true)
        expectWithheld(container, "On record again")
    }
}
