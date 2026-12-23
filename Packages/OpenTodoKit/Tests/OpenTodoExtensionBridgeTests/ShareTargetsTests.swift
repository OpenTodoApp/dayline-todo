import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoExtensionBridge

// Issue #60: with several accounts the share sheet offers their Inboxes, starts with the user's
// "Default for New Tasks", and binds what it queues to the picked account and workspace. Accounts,
// names and texts are invented.

let homeWork = ShareChoice(
    target: ShareTarget(accountID: "home", workspaceID: "ws-work"), accountName: "Home", workspaceName: "Work")
let homePersonal = ShareChoice(
    target: ShareTarget(accountID: "home", workspaceID: "ws-personal"), accountName: "Home", workspaceName: "Personal",
    isUntouchedPersonal: true)
/// A server without workspaces.
let office = ShareChoice(target: ShareTarget(accountID: "office"), accountName: "Office")

@Suite("Share sheet destinations with several accounts")
struct ShareTargetsTests {
    private let draft = SharedTaskDraft(title: "Read later", notes: nil)

    /// `account` is open and its lists are in the folder.
    private func folder(open account: String? = "home", _ choices: ShareChoices?) throws -> TemporaryContainer {
        let temporary = TemporaryContainer()
        try temporary.container.writeState(todayState(account: account, items: []))
        try temporary.container.publishShareChoices(choices)
        return temporary
    }

    private func offer(_ container: SharedContainer) -> ShareOffer? {
        guard case let .choose(offer) = container.shareOpening() else { return nil }
        return offer
    }

    // MARK: - Files of earlier builds

    @Test("A command without a destination is written as before, and an old file reads as one")
    func oldCommands() throws {
        let command = ExtensionCommand(
            id: "share-1", accountID: "home", action: .create(taskID: "task-1", title: "Read later", notes: "Page"),
            issuedAt: Date(timeIntervalSinceReferenceDate: 0), source: .share)
        let written = String(decoding: try ExtensionCoder.encode(command), as: UTF8.self)
        let old =
            #"{"accountID":"home","action":{"create":{"notes":"Page","taskID":"task-1","title":"Read later"}},"#
            + #""id":"share-1","issuedAt":0,"source":"share","version":1}"#
        #expect(written == old)
        #expect(try ExtensionCoder.decode(ExtensionCommand.self, from: Data(old.utf8)) == command)
        var bound = command
        bound.destination = ExtensionCommand.Destination()
        let again = try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(bound))
        #expect(again == bound)
        #expect(again != command, "No workspace is not the same as no destination")
    }

    @Test("Without published destinations the sheet opens as with a single account")
    func singleAccount() throws {
        let temporary = try folder(nil)
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.shareOpening() == .single(.inbox(SharedAccount(id: "home"))))
        try container.writeState(.withheld)
        #expect(container.shareOpening() == .single(.appOnly))
        try container.writeState(.signedOut)
        #expect(container.shareOpening() == .single(.signedOut))
    }

    // MARK: - What is offered

    @Test("The default is preselected, whichever account is open")
    func preferred() throws {
        for open in ["home", "office"] {
            let temporary = try folder(
                open: open, ShareChoices(choices: [homePersonal, homeWork, office], preferred: office.target))
            defer { temporary.cleanUp() }
            #expect(
                temporary.container.shareOpening()
                    == .choose(
                        ShareOffer(
                            options: [.inbox(homePersonal), .inbox(homeWork), .inbox(office)],
                            preselected: .inbox(office))))
        }
    }

    @Test("Several destinations without a usable default: none is preselected")
    func noDefault() throws {
        for preferred in [nil, ShareTarget(accountID: "home", workspaceID: "ws-gone"), ShareTarget(accountID: "gone")] {
            let temporary = try folder(ShareChoices(choices: [homeWork, office], preferred: preferred))
            defer { temporary.cleanUp() }
            let offer = try #require(offer(temporary.container))
            #expect(offer.options.count == 2)
            #expect(offer.preselected == nil)
        }
    }

    @Test("A single destination is preselected only when nothing is missing")
    func onlyDestination() throws {
        let complete = try folder(ShareChoices(choices: [homeWork]))
        defer { complete.cleanUp() }
        #expect(offer(complete.container)?.preselected == .inbox(homeWork))
        // The user's default is not there: the remaining one does not take its place.
        for choices in [
            ShareChoices(choices: [homeWork], mustChoose: true),
            ShareChoices(choices: [homeWork], preferred: office.target),
        ] {
            let partial = try folder(choices)
            defer { partial.cleanUp() }
            #expect(offer(partial.container) == ShareOffer(options: [.inbox(homeWork)], preselected: nil))
        }
        // The open account's content stays in the app, and nothing can be sealed for it.
        try complete.container.writeState(.withheld)
        #expect(offer(complete.container) == ShareOffer(options: [.inbox(homeWork)], preselected: nil))
    }

    @Test("While nobody is open the others' Inboxes are offered, and only the user's default is preselected")
    func nobodyOpen() throws {
        let temporary = try folder(open: nil, ShareChoices(choices: [office]))
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(offer(container) == ShareOffer(options: [.inbox(office)], preselected: nil))
        try container.publishShareChoices(ShareChoices(choices: [homeWork, office], preferred: office.target))
        #expect(offer(container)?.preselected == .inbox(office))
        guard case let .queued(command) = try container.queueSharedTask(draft, to: .inbox(office), at: referenceNow)
        else {
            Issue.record("Not queued")
            return
        }
        #expect(command.accountID == "office")

        // Nothing usable is published: nobody is signed in, as far as the sheet can tell.
        try container.publishShareChoices(ShareChoices(choices: [], mustChoose: true))
        #expect(container.shareOpening() == .single(.signedOut))
        try Data("{".utf8).write(to: container.shareChoicesFile)
        #expect(container.shareOpening() == .single(.signedOut))
        try container.publishShareChoices(nil)
        #expect(container.shareOpening() == .single(.signedOut))
    }

    @Test(
        "A file that cannot be used is never taken for a single account",
        arguments: [
            "{", #"{"version":2,"choices":[],"mustChoose":false}"#,
            #"{"version":1,"mustChoose":false,"choices":[{"accountName":"A","isUntouchedPersonal":false,"target":{"accountID":" "}}]}"#,
        ])
    func unusable(text: String) throws {
        let temporary = try folder(nil)
        defer { temporary.cleanUp() }
        try Data(text.utf8).write(to: temporary.container.shareChoicesFile)
        #expect(temporary.container.shareOpening() == .single(.openAppFirst))
        #expect(
            try temporary.container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow)
                == .destinationUnavailable)
        // An empty list says nothing about the open account either.
        try temporary.container.publishShareChoices(ShareChoices(choices: [], mustChoose: true))
        #expect(temporary.container.shareOpening() == .single(.openAppFirst))
    }

    @Test("Publishing the same destinations writes nothing, and none removes the file")
    func publishing() throws {
        let choices = ShareChoices(choices: [homeWork, office], preferred: office.target)
        let temporary = try folder(choices)
        defer { temporary.cleanUp() }
        #expect(try !temporary.container.publishShareChoices(choices))
        #expect(try temporary.container.publishShareChoices(nil))
        #expect(try !temporary.container.publishShareChoices(nil))
        #expect(!FileManager.default.fileExists(atPath: temporary.container.shareChoicesFile.path))
    }

    // MARK: - Saving

    @Test("A share is bound to the picked account and workspace, also of an account that is not open")
    func bound() throws {
        let temporary = try folder(
            open: "office", ShareChoices(choices: [homePersonal, homeWork, office], preferred: office.target))
        defer { temporary.cleanUp() }
        for choice in [homeWork, office] {
            let result = try temporary.container.queueSharedTask(draft, to: .inbox(choice), at: referenceNow)
            guard case let .queued(command) = result else {
                Issue.record("Not queued: \(result)")
                return
            }
            #expect(command.accountID == choice.target.accountID)
            #expect(command.destination == ExtensionCommand.Destination(workspaceID: choice.target.workspaceID))
            #expect(temporary.container.queuedCommands().contains(command))
            #expect(temporary.container.queuedCommandIDs(for: choice.target.accountID) == [command.id])
        }
    }

    @Test("A destination that is gone at Save queues nothing, and no other one takes its place")
    func gone() throws {
        let temporary = try folder(ShareChoices(choices: [homeWork, office], preferred: homeWork.target))
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.publishShareChoices(ShareChoices(choices: [homePersonal, office]))
        #expect(
            try container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow) == .destinationUnavailable)
        try container.publishShareChoices(nil)
        #expect(try container.queueSharedTask(draft, to: .inbox(office), at: referenceNow) == .destinationUnavailable)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Signing out takes the account's names away, refuses its shares and keeps the others'")
    func signOut() throws {
        let temporary = try folder(ShareChoices(choices: [homeWork, office], preferred: homeWork.target))
        defer { temporary.cleanUp() }
        let container = temporary.container
        _ = try container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow)
        _ = try container.queueSharedTask(draft, to: .inbox(office), at: referenceNow)
        var counted: Set<CommandID>?
        try container.retire("home") { waiting in
            counted = waiting
            return true
        }
        #expect(counted?.count == 1, "The sign-out question counts the bound share")
        #expect(container.queuedCommands().map(\.accountID) == ["office"])
        let file = String(decoding: try Data(contentsOf: container.shareChoicesFile), as: UTF8.self)
        #expect(!file.contains("Home"))
        #expect(
            try container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow) == .destinationUnavailable)
        // A publisher that is still running does not bring it back.
        try container.publishShareChoices(ShareChoices(choices: [homeWork, office], preferred: homeWork.target))
        #expect(container.shareChoices() == .found(ShareChoices(choices: [office], mustChoose: true)))
    }

    @Test("Withholding an account takes its destinations away at once; the default is not replaced")
    func withheld() throws {
        let temporary = try folder(ShareChoices(choices: [homeWork, office], preferred: homeWork.target))
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.withdrawShareChoices(of: "home")
        #expect(offer(container) == ShareOffer(options: [.inbox(office)], preselected: nil))
        #expect(
            try container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow) == .destinationUnavailable)

        // So does a state that names the account it withholds.
        try container.publishShareChoices(ShareChoices(choices: [homeWork, office]))
        try container.writeState(.withholding(SharedWithheldAccount(id: "home")))
        #expect(offer(container)?.options == [.inbox(office)])
        #expect(try Data(contentsOf: container.shareChoicesFile).range(of: Data("Home".utf8)) == nil)
    }

    @Test("A damaged list is replaced by an empty one when an account goes, not by the open account")
    func damagedAtSignOut() throws {
        let temporary = try folder(nil)
        defer { temporary.cleanUp() }
        let container = temporary.container
        try Data("{".utf8).write(to: container.shareChoicesFile)
        try container.retire("office") { _ in true }
        try container.writeState(todayState(account: "home", items: []))
        #expect(container.shareOpening() == .single(.openAppFirst))
    }

    @Test("A bound share can get another Inbox of its account; an older one keeps the default")
    func revise() throws {
        let temporary = try folder(ShareChoices(choices: [homeWork]))
        defer { temporary.cleanUp() }
        let container = temporary.container
        let next = ExtensionCommand.Destination(workspaceID: "ws-personal")
        guard case let .queued(command) = try container.queueSharedTask(draft, to: .inbox(homeWork), at: referenceNow)
        else {
            Issue.record("Not queued")
            return
        }
        #expect(try !container.reviseShare(command, for: "home", with: draft), "Nothing to repair")
        #expect(try !container.reviseShare(command, for: "office", with: draft, destination: next))
        #expect(try container.reviseShare(command, for: "home", with: draft, destination: next))
        var expected = command
        expected.destination = next
        #expect(container.queuedCommands() == [expected])

        container.removeCommand(command.id)
        var old = command
        old.destination = nil
        try container.enqueue(old)
        #expect(try !container.reviseShare(old, for: "home", with: draft, destination: next))
    }

    // MARK: - The open encrypted account (issue #81)

    #if canImport(CryptoKit)
    @Test("The open encrypted account is offered without a name, and only sealed")
    func sealed() throws {
        let temporary = try folder(ShareChoices(choices: [office]))
        defer { temporary.cleanUp() }
        let container = temporary.container
        let key = ShareInboxKey()
        try container.writeState(.withheld)
        try container.publishShareInbox(key.address(for: "secret"))
        let option = ShareOption.sealed(SharedAccount(id: "secret"))
        #expect(offer(container) == ShareOffer(options: [.inbox(office), option], preselected: nil))

        guard case .queued = try container.queueSharedTask(draft, to: option, at: referenceNow) else {
            Issue.record("Not queued")
            return
        }
        #expect(container.queuedCommands().isEmpty)
        #expect(container.sealedShares(for: "secret").count == 1)
        // The other account takes plain text, whatever the open one withholds.
        guard case .queued = try container.queueSharedTask(draft, to: .inbox(office), at: referenceNow) else {
            Issue.record("Not queued")
            return
        }
        #expect(container.queuedCommands().map(\.accountID) == ["office"])

        // Taking plain text destinations away leaves the sealed ones and what waits as they are.
        let (queued, sealed) = (container.queuedCommands(), container.sealedShares(for: "secret"))
        for account in ["secret", "office"] { try container.withdrawShareChoices(of: account) }
        #expect(offer(container) == ShareOffer(options: [option], preselected: nil))
        #expect(container.queuedCommands() == queued)
        #expect(container.sealedShares(for: "secret") == sealed)

        // Another account opened meanwhile: nothing goes to it.
        try container.writeState(todayState(account: "office", items: []))
        #expect(try container.queueSharedTask(draft, to: option, at: referenceNow) == .destinationUnavailable)
        #expect(container.queuedCommands().count == 1)
    }
    #endif
}
