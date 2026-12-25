// The Share extension's own model, compiled into these tests through the link ShareModel.swift
// (no test target can import an app extension). On iOS and macOS: Linux has no share sheet.
#if os(iOS) || os(macOS)
import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import Testing

/// Stands in for Extensions/Shared/AppGroup.swift, which needs the extension's Info.plist.
enum AppGroup {
    static var container: SharedContainer? { nil }
    static func notifyApp() {}
}

/// A share sheet that hands over one text and counts how it was closed.
private final class FakeShareSheet: NSExtensionContext {
    private(set) var completions = 0
    private(set) var cancellations = 0

    override var inputItems: [Any] {
        let item = NSExtensionItem()
        item.attributedContentText = NSAttributedString(string: "Read later")
        return [item]
    }

    override func completeRequest(returningItems items: [Any]?, completionHandler: ((Bool) -> Void)? = nil) {
        completions += 1
    }

    override func cancelRequest(withError error: any Error) {
        cancellations += 1
    }
}

@Suite("Share sheet: Save")
@MainActor
struct ShareModelTests {
    @Test("Repeated taps on Save queue one task and close the sheet once")
    func repeatedSave() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        #expect(model.canSave)

        model.save()
        let queued = container.queuedCommands()
        #expect(queued.count == 1)
        #expect(model.isSaved)
        #expect(!model.canSave)

        // The sheet is still closing: more taps, also after an edit or once the app took the task in.
        model.title = "Edited"
        model.save()
        #expect(container.queuedCommands() == queued)
        for command in queued { container.removeCommand(command.id) }
        model.save()
        model.cancel()
        #expect(container.queuedCommands().isEmpty)
        #expect(sheet.completions == 1)
        #expect(sheet.cancellations == 0)
    }

    @Test("A failed save keeps the sheet open, and Save works again and queues one task")
    func retryAfterFailure() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        // A file where the queue's folder belongs: nothing can be written into it.
        try Data().write(to: container.url.appendingPathComponent("shares"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        model.save()
        model.save()
        #expect(model.saveFailed)
        #expect(!model.isSaved)
        #expect(model.canSave)
        #expect(sheet.completions == 0)

        try FileManager.default.removeItem(at: container.url.appendingPathComponent("shares"))
        model.title = "Read tomorrow"
        model.save()
        model.save()
        #expect(!model.saveFailed)
        #expect(sheet.completions == 1)
        let queued = container.queuedCommands()
        #expect(queued.count == 1)
        guard case let .create(_, title, _) = queued.first?.action else {
            Issue.record("Expected a new task")
            return
        }
        #expect(title == "Read tomorrow")
    }

    /// Audit G-13: Save used to replace the form with "Open Dayline first", and what was typed
    /// was gone. The task still goes to no other account's Inbox.
    @Test(
        "The account changed while the sheet was open: nothing is queued, and the typed draft stays to copy",
        arguments: ["account-b", nil] as [String?])
    func accountChangedKeepsTheDraft(signedInNow: String?) async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-a", items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        model.title = "Call the plumber "
        model.notes = "About the kitchen sink\n"

        try container.writeState(todayState(account: signedInNow, items: []))
        model.save()

        #expect(container.queuedCommands().isEmpty)
        #expect(model.phase == .accountChanged)
        #expect(model.title == "Call the plumber ")
        #expect(model.notes == "About the kitchen sink\n")
        #expect(model.draftText == "Call the plumber\n\nAbout the kitchen sink")
        #expect(!model.canSave)
        #expect(sheet.completions == 0)
        #expect(sheet.cancellations == 0)

        // The sheet saves nothing more, even once the first account is back: sharing again
        // asks anew where the task goes.
        try container.writeState(todayState(account: "account-a", items: []))
        model.save()
        #expect(container.queuedCommands().isEmpty)
        model.cancel()
        #expect(sheet.cancellations == 1)
    }

    /// Issue #81: the account's content stays in the app, so nothing shared goes into the
    /// shared folder. Copying it leaves only the request to open Quick Add.
    @Test("An encrypted account: the draft is there to copy, never queued, and the app opens with Quick Add")
    func appOnly() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(.withheld)
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        #expect(model.phase == .appOnly)
        #expect(model.draftText == "Read later")
        #expect(!model.canSave)
        #expect(!model.canShorten)

        model.save()
        #expect(container.queuedCommands().isEmpty)
        #expect(sheet.completions == 0)
        #expect(container.takeOpenRequest(now: Date()) == nil, "Nothing is asked of the app before Copy Text")

        model.draftCopied()
        for file in try #require(FileManager.default.subpaths(atPath: container.url.path)) {
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            #expect(!String(decoding: data, as: UTF8.self).contains("Read later"), "\(file)")
        }
        #expect(container.takeOpenRequest(now: Date())?.place == .quickAdd)
        model.cancel()
        #expect(sheet.cancellations == 1)
    }

    @Test("The app withheld the account while the sheet was open: nothing is queued, and the typed draft stays")
    func withheldWhileOpen() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        model.title = "Call the plumber"

        try container.writeState(.withheld)
        model.save()
        #expect(model.phase == .appOnly)
        #expect(model.title == "Call the plumber")
        #expect(!model.isSaved)
        #expect(container.queuedCommands().isEmpty)
        #expect(sheet.completions == 0)
    }

    /// Issue #81: with the app's public key in the folder, Save works for an encrypted account too.
    @Test("An encrypted account with a key: Save seals one task, closes the sheet and leaves no readable text")
    func sealedSave() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let key = ShareInboxKey()
        try container.writeState(.withheld)
        try container.publishShareInbox(key.address(for: "account-1"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        #expect(model.phase == .editing)
        #expect(model.isSealed)
        #expect(model.copiesOnThisDeviceOnly)
        #expect(!model.offersCopyAfterFailure)

        model.save()
        model.save()
        #expect(model.isSaved)
        #expect(sheet.completions == 1)
        #expect(container.queuedCommands().isEmpty)
        let shares = container.sealedShares(for: "account-1")
        #expect(shares.count == 1)
        guard case let .create(_, title, _) = shares.first.flatMap({ key.open($0, for: "account-1") })?.action else {
            Issue.record("Expected a new task")
            return
        }
        #expect(title == "Read later")
        try expectNoText("Read later", in: container)
        #expect(container.takeOpenRequest(now: Date()) == nil)
    }

    @Test("A sealed save that fails can be tried again or copied, and the retry adds one task")
    func sealedRetry() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(.withheld)
        try container.publishShareInbox(ShareInboxKey().address(for: "account-1"))
        // A file where the folder belongs: nothing can be written into it.
        try Data().write(to: container.url.appendingPathComponent("sealed"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        model.save()
        #expect(model.saveFailed)
        #expect(model.offersCopyAfterFailure)
        #expect(model.canSave)
        #expect(sheet.completions == 0)
        try expectNoText("Read later", in: container)
        model.draftCopied()
        #expect(container.takeOpenRequest(now: Date())?.place == .quickAdd)

        try FileManager.default.removeItem(at: container.url.appendingPathComponent("sealed"))
        model.save()
        #expect(!model.offersCopyAfterFailure)
        #expect(sheet.completions == 1)
        #expect(container.sealedShares(for: "account-1").count == 1)
    }

    enum Change: CaseIterable { case withdrawn, unencrypted, otherAccount, signedOut }

    @Test("A sheet that said the task is encrypted never saves it as plain text", arguments: Change.allCases)
    func sealedDestinationChanged(change: Change) async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(.withheld)
        try container.publishShareInbox(ShareInboxKey().address(for: "account-1"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()
        switch change {
        case .withdrawn: try container.withdrawShareInbox()
        case .unencrypted: try container.writeState(todayState(account: "account-1", items: []))
        case .otherAccount: try container.writeState(todayState(account: "account-2", items: []))
        case .signedOut: try container.writeState(.signedOut)
        }
        model.save()
        let isSameAccount = change == .withdrawn || change == .unencrypted
        #expect(model.phase == (isSameAccount ? .appOnly : .accountChanged))
        #expect(model.draftText == "Read later")
        #expect(model.copiesOnThisDeviceOnly)
        #expect(sheet.completions == 0)
        #expect(container.queuedCommands().isEmpty)
        try expectNoText("Read later", in: container)
    }

    @Test("The account turned out to be encrypted while the sheet was open: sealed, and held to its limit")
    func sealedMeanwhile() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "account-1", items: []))
        let model = ShareModel(context: FakeShareSheet(), container: container)
        await model.load()
        #expect(!model.isSealed)
        // Fits an ordinary account, but no encrypted one.
        model.notes = String(repeating: "a", count: 60_000)
        #expect(model.canSave)
        try container.writeState(.withheld)
        try container.publishShareInbox(ShareInboxKey().address(for: "account-1"))
        model.save()
        #expect(!model.isSaved)
        #expect(model.fieldsTooLong == [.notes])
        #expect(model.canShorten)
        model.shortenToFit()
        model.save()
        #expect(model.isSaved)
        #expect(container.queuedCommands().isEmpty)
        #expect(container.sealedShares(for: "account-1").count == 1)
    }

    /// No file under the folder holds `text`.
    private func expectNoText(_ text: String, in container: SharedContainer) throws {
        for file in try #require(FileManager.default.subpaths(atPath: container.url.path)) {
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            #expect(!String(decoding: data, as: UTF8.self).contains(text), "\(file)")
        }
    }

    @Test("Copying an ordinary account's draft asks nothing of the app")
    func copyWhileEditing() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let model = ShareModel(context: FakeShareSheet(), container: container)
        await model.load()
        model.draftCopied()
        #expect(container.takeOpenRequest(now: Date()) == nil)
    }

    @Test("The text to copy is the title alone when there are no notes")
    func draftTextWithoutNotes() async throws {
        let model = ShareModel(context: nil, container: nil)
        model.title = " Read later"
        model.notes = " \n"
        #expect(model.draftText == "Read later")
    }

    @Test("Cancel before saving closes the sheet and queues nothing")
    func cancel() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: []))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        model.cancel()
        #expect(sheet.cancellations == 1)
        #expect(sheet.completions == 0)
        #expect(container.queuedCommands().isEmpty)
    }
}

/// Issue #60: the destinations of several accounts in the sheet.
@Suite("Share sheet: destinations")
@MainActor
struct ShareModelDestinationTests {
    private func open(
        _ choices: ShareChoices
    ) async throws -> (temporary: TemporaryContainer, sheet: FakeShareSheet, model: ShareModel) {
        let temporary = TemporaryContainer()
        try temporary.container.writeState(todayState(account: "home", items: []))
        try temporary.container.publishShareChoices(choices)
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: temporary.container)
        await model.load()
        return (temporary, sheet, model)
    }

    @Test("The default of another account is preselected and gets the task")
    func preferred() async throws {
        let (temporary, sheet, model) = try await open(
            ShareChoices(choices: [homeWork, office], preferred: office.target))
        defer { temporary.cleanUp() }
        #expect(model.selection == .inbox(office))
        #expect(model.canSave)
        model.save()
        #expect(sheet.completions == 1)
        #expect(temporary.container.queuedCommands().map(\.accountID) == ["office"])
    }

    @Test("Without a default Save waits for a choice")
    func mustChoose() async throws {
        let (temporary, sheet, model) = try await open(ShareChoices(choices: [homeWork, office]))
        defer { temporary.cleanUp() }
        #expect(model.phase == .editing)
        #expect(model.needsDestination)
        #expect(!model.canSave)
        model.save()
        #expect(temporary.container.queuedCommands().isEmpty)
        // Only what is offered can be picked.
        model.choose(.inbox(homePersonal))
        model.choose(nil)
        #expect(model.needsDestination)
        model.choose(.inbox(homeWork))
        model.save()
        #expect(sheet.completions == 1)
        #expect(temporary.container.queuedCommands().first?.destination?.workspaceID == "ws-work")
    }

    @Test("A destination that is gone at Save keeps the draft and asks again, without picking the new default")
    func lost() async throws {
        let (temporary, sheet, model) = try await open(
            ShareChoices(choices: [homeWork, office], preferred: homeWork.target))
        defer { temporary.cleanUp() }
        model.title = "Call the plumber"
        try temporary.container.publishShareChoices(ShareChoices(choices: [office], preferred: office.target))
        model.save()
        #expect(model.phase == .editing)
        #expect(model.destinationLost)
        #expect(model.selection == nil)
        #expect(!model.canSave)
        #expect(model.title == "Call the plumber")
        #expect(temporary.container.queuedCommands().isEmpty)
        #expect(sheet.completions == 0)

        model.choose(.inbox(office))
        #expect(!model.destinationLost)
        model.save()
        #expect(sheet.completions == 1)
        #expect(temporary.container.queuedCommands().map(\.accountID) == ["office"])
    }

    @Test("Nothing left to pick: the draft stays to copy, and the open account does not get it")
    func nothingLeft() async throws {
        let (temporary, sheet, model) = try await open(
            ShareChoices(choices: [homeWork, office], preferred: office.target))
        defer { temporary.cleanUp() }
        try temporary.container.retire("office") { _ in true }
        try temporary.container.writeState(todayState(account: "home", items: []))
        try temporary.container.publishShareChoices(nil)
        model.save()
        #expect(model.phase == .accountChanged)
        #expect(model.draftText == "Read later")
        #expect(temporary.container.queuedCommands().isEmpty)
        #expect(sheet.completions == 0)
    }

    @Test("The open encrypted account is an option of its own: its limit, its seal, a local copy")
    func sealed() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(.withheld)
        try container.publishShareInbox(ShareInboxKey().address(for: "secret"))
        try container.publishShareChoices(ShareChoices(choices: [office], preferred: office.target))
        let model = ShareModel(context: FakeShareSheet(), container: container)
        await model.load()
        #expect(model.selection == .inbox(office))
        #expect(!model.isSealed)
        #expect(!model.copiesOnThisDeviceOnly)
        // Fits an ordinary account, but no encrypted one.
        model.notes = String(repeating: "a", count: 60_000)
        #expect(model.canSave)
        model.choose(.sealed(SharedAccount(id: "secret")))
        #expect(model.isSealed)
        #expect(model.copiesOnThisDeviceOnly)
        #expect(model.fieldsTooLong == [.notes])
        model.shortenToFit()
        model.save()
        #expect(model.isSaved)
        #expect(container.queuedCommands().isEmpty)
        #expect(container.sealedShares(for: "secret").count == 1)
    }
}
#endif
