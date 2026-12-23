// The Share extension's own model, compiled into these tests through the link ShareModel.swift
// (no test target can import an app extension). On iOS and macOS: Linux has no share sheet.
#if os(iOS) || os(macOS)
import Foundation
import OpenTodoExtensionBridge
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
        try Data().write(to: container.url.appendingPathComponent("queue"))
        let sheet = FakeShareSheet()
        let model = ShareModel(context: sheet, container: container)
        await model.load()

        model.save()
        model.save()
        #expect(model.saveFailed)
        #expect(!model.isSaved)
        #expect(model.canSave)
        #expect(sheet.completions == 0)

        try FileManager.default.removeItem(at: container.url.appendingPathComponent("queue"))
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
#endif
