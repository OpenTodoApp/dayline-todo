import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Confirming a sign-out or an account switch counts the unsent changes and the task edits
/// again: another window can add some while the question shows, and nobody was asked about
/// those.
@MainActor
@Suite("Sign-out question: counted again when confirmed")
struct SignOutRecountTests {
    typealias Question = SignInGateModel.SignOutRequest

    /// What the outbox and the task edits hold; `nil`: could not be read.
    struct Count: Hashable, Sendable {
        var unsent: Int?
        var edits: Int? = 0
    }

    struct Change: Hashable, Sendable {
        var asked: Count
        var now: Count
        /// The question shown again; `nil` when the confirmed one covered it.
        var again: Question?
    }

    @MainActor
    final class Source {
        var count: Count

        init(_ count: Count) { self.count = count }
    }

    /// A count that waits, so that something can happen while it runs.
    @MainActor
    final class HeldCount {
        private var waiting: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { waiting != nil }

        func count() async -> Int? {
            await withCheckedContinuation { waiting = $0 }
            return 0
        }

        func resume() {
            waiting?.resume()
            waiting = nil
        }
    }

    // MARK: - What asks again

    @Test(
        "More than the question said, or a count that can't be read, asks again; the same or fewer signs out",
        arguments: [
            Change(asked: Count(unsent: 0), now: Count(unsent: 1), again: Question(unsentChangeCount: 1)),
            Change(asked: Count(unsent: 1), now: Count(unsent: 2), again: Question(unsentChangeCount: 2)),
            Change(asked: Count(unsent: 1), now: Count(unsent: 1, edits: 2), again: Question(unsentChangeCount: 3)),
            Change(
                asked: Count(unsent: 1), now: Count(unsent: nil),
                again: Question(unsentChangeCount: 0, unsentChangesAreUnknown: true)),
            Change(
                asked: Count(unsent: 1), now: Count(unsent: 1, edits: nil),
                again: Question(unsentChangeCount: 1, unsentChangesAreUnknown: true)),
            Change(asked: Count(unsent: 2, edits: 1), now: Count(unsent: 2, edits: 1), again: nil),
            Change(asked: Count(unsent: 3, edits: 1), now: Count(unsent: 0), again: nil),
            // An edit that was saved into the outbox meanwhile.
            Change(asked: Count(unsent: 1, edits: 1), now: Count(unsent: 2), again: nil),
            Change(asked: Count(unsent: nil), now: Count(unsent: 5, edits: 1), again: nil),
        ])
    func counts(change: Change) async throws {
        let source = Source(change.asked)
        let gate = SignInGateModelTests.gate(account: SignInGateModelTests.account)
        gate.unsentChangeCount = { source.count.unsent }
        gate.unsavedEditCount = { source.count.edits }
        await gate.requestSignOut(counting: { source.count.unsent })
        let asked = try #require(gate.signOutRequest)

        source.count = change.now
        await gate.recountAndConfirmSignOut(asked)
        #expect(gate.signOutRequest == change.again)
        guard let again = change.again else {
            #expect(gate.account == nil)
            return
        }
        #expect(gate.account == SignInGateModelTests.account)
        // The dialog that closed after the button does not take the new question with it.
        gate.cancelSignOut(asked)
        #expect(gate.signOutRequest == again)
        await gate.recountAndConfirmSignOut(again)
        #expect(gate.account == nil, "Nothing more than the second question said")
        #expect(gate.signOutRequest == nil)
    }

    @Test("A question that said the changes are unknown signs out without waiting for a count")
    func unknownDoesNotWait() async throws {
        let gate = SignInGateModelTests.gate(account: SignInGateModelTests.account)
        gate.unsentChangeCount = {
            Issue.record("A database that does not open must not hold up signing out")
            return 0
        }
        gate.requestSignOut(unsentChangeCount: nil)
        let asked = try #require(gate.signOutRequest)
        await gate.recountAndConfirmSignOut(asked)
        #expect(gate.account == nil)
    }

    @Test("A task added and text typed in another window ask again; text that is gone does not")
    func anotherWindow() async throws {
        let shared = try await SignOutQuestionTests.Shared.make()
        defer { shared.cleanUp() }
        let repository = shared.repository
        try await repository.create(TaskDraft(title: "Water the plants"))
        await shared.ask()
        let asked = try #require(shared.gate.signOutRequest)
        #expect(asked.unsentChangeCount == 1)

        try await repository.create(TaskDraft(title: "Added in another window"))
        await shared.gate.recountAndConfirmSignOut(asked)
        let withTask = try #require(shared.gate.signOutRequest)
        #expect(withTask.unsentChangeCount == 2)
        #expect(shared.setup.session.account?.id == shared.setup.old.id)
        #expect(!shared.container.isRetired(shared.account), "Asked before the account is retired")

        let task = try #require(await repository.allTasks().first)
        let store = try #require(shared.setup.session.taskEditDrafts)
        let lists = TaskLists(repository: repository, editDrafts: store)
        let detail = lists.detailModel(task.id)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        detail.subtaskDraft = "Buy a hose"
        await shared.gate.recountAndConfirmSignOut(withTask)
        let withText = try #require(shared.gate.signOutRequest)
        #expect(withText.unsentChangeCount == 3)
        #expect(shared.gate.account != nil)

        detail.subtaskDraft = ""
        await shared.gate.recountAndConfirmSignOut(withText)
        #expect(shared.gate.account == nil, "Less than the question said")
        #expect(shared.container.isRetired(shared.account))
    }

    @Test("The Mac's Settings window gets the new question back")
    func settingsWindow() async throws {
        let shared = try await SignOutQuestionTests.Shared.make()
        defer { shared.cleanUp() }
        let repository = shared.repository
        let asked = await shared.gate.signOutQuestion(counting: { await UnsentChanges.count(in: repository) })
        try await repository.create(TaskDraft(title: "Added in the main window"))

        let again = try #require(await shared.gate.recountAndSignOut(confirming: asked))
        #expect(again.unsentChangeCount == 1)
        #expect(shared.gate.signOutRequest == nil, "Asked by the window, not the gate")
        #expect(shared.gate.account != nil)
        #expect(await shared.gate.recountAndSignOut(confirming: again) == nil)
        #expect(shared.gate.account == nil)
    }

    // MARK: - What the extensions saved

    @Test("A counted save that was taken in meanwhile is the same loss and signs out")
    func countedSaveTakenIn() async throws {
        let shared = try await SignOutQuestionTests.Shared.make()
        defer { shared.cleanUp() }
        let share = try shared.queued("Read later")
        await shared.ask()
        let asked = try #require(shared.gate.signOutRequest)
        #expect(asked.unsentChangeCount == 1)
        #expect(await shared.intake().takeIn().stored == [share.id])

        await shared.gate.recountAndConfirmSignOut(asked)
        #expect(shared.gate.account == nil)
        #expect(shared.container.isRetired(shared.account))
    }

    @Test("New saves ask again though the outbox shrank, each counted once with the outbox as it is now")
    func newSaves() async throws {
        let shared = try await SignOutQuestionTests.Shared.make()
        defer { shared.cleanUp() }
        let source = Source(Count(unsent: 2))
        shared.gate.unsentChangeCount = { source.count.unsent }
        await shared.gate.requestSignOut(counting: { source.count.unsent })
        let asked = try #require(shared.gate.signOutRequest)
        #expect(asked.unsentChangeCount == 2)

        // Both changes were sent. One share is in the outbox now, another one still waits.
        let takenIn = try shared.queued("Taken in")
        #expect(await shared.intake().takeIn().stored == [takenIn.id])
        let waiting = try shared.queued("Waiting")
        source.count.unsent = 1
        await shared.gate.recountAndConfirmSignOut(asked)
        let again = try #require(shared.gate.signOutRequest)
        #expect(again.unsentChangeCount == 2)
        #expect(again.extensionSaves?.waiting == [waiting.id])
        #expect(again.extensionSaves?.takenInSince == [], "Counted in the outbox")
        #expect(!shared.container.isRetired(shared.account))

        await shared.gate.recountAndConfirmSignOut(again)
        #expect(shared.gate.account == nil)
        #expect(shared.container.isRetired(shared.account))
    }

    @Test("A shared folder that can't be locked still stops the sign-out")
    func retirementFailure() async throws {
        let shared = try await SignOutQuestionTests.Shared.make()
        defer { shared.cleanUp() }
        let share = try shared.queued("Keep this")
        await shared.ask()
        let asked = try #require(shared.gate.signOutRequest)
        let lock = shared.container.url.appendingPathComponent("queue.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)

        await shared.gate.recountAndConfirmSignOut(asked)
        #expect(shared.gate.signOutRequest?.extensionSaves?.retirementFailed == true)
        #expect(shared.gate.account != nil)
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [share.id])
    }

    // MARK: - Another account

    @Test(
        "Switched while it counts again: the account open then stays with its own question, also the same one again",
        arguments: [false, true])
    func switchedDuringCount(comesBack: Bool) async throws {
        let held = HeldCount()
        let gate = SignInGateModelTests.gate(account: SignInGateModelTests.account)
        var signedOut = 0
        gate.onSignedOut = { _ in signedOut += 1 }
        gate.unsentChangeCount = { await held.count() }
        gate.requestSignOut(unsentChangeCount: 1)
        let asked = try #require(gate.signOutRequest)
        let confirming = Task { await gate.recountAndConfirmSignOut(asked) }
        try #require(await eventually { held.isWaiting })

        let other = SignedInAccount(server: AccountSessionServersTests.serverB, connectionMode: .tunnelOnly)
        gate.cancelSignOut()
        gate.show(other)
        if comesBack { gate.show(SignInGateModelTests.account) }
        gate.requestSignOut(unsentChangeCount: 4)
        held.resume()
        await confirming.value
        #expect(gate.account == (comesBack ? SignInGateModelTests.account : other))
        #expect(gate.signOutRequest == Question(unsentChangeCount: 4))
        #expect(signedOut == 0)
    }

    @Test("An account switch asks again for what was added; the dialog that closes does not cancel it")
    func accountSwitch() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 1)
        defer { setup.cleanUp() }
        let gate = setup.session.gate
        try await AccountSwitchTests.renew(setup, as: "user-2")
        try #require(await eventually { gate.accountSwitchRequest != nil })
        let asked = try #require(gate.accountSwitchRequest)
        #expect(asked.unsentChangeCount == 1)
        let repository = try #require(setup.opened.repositories.first)
        try await repository.create(TaskDraft(title: "Added in another window"))

        gate.recountAndConfirmAccountSwitch(asked)
        #expect(gate.accountSwitchRequest == nil, "Gone while it counts")
        gate.cancelAccountSwitch(asked)
        gate.cancelAccountSwitch(nil)
        try #require(await eventually { gate.accountSwitchRequest != nil })
        let again = try #require(gate.accountSwitchRequest)
        #expect(again.unsentChangeCount == 2)
        #expect(again.newAccount == asked.newAccount)
        #expect(setup.session.account?.id == setup.old.id, "Nothing switched")

        gate.recountAndConfirmAccountSwitch(again)
        #expect(await eventually { gate.account?.userID == "user-2" })
        #expect(await eventually { setup.opened.repositories.count == 2 })
        #expect(setup.session.account?.id != setup.old.id)
        #expect(gate.accountSwitchRequest == nil)
    }

    @Test("Closing the sign-in while an account switch counts again switches nothing")
    func signInClosedDuringSwitch() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 0)
        defer { setup.cleanUp() }
        let gate = setup.session.gate
        try await AccountSwitchTests.renew(setup, as: "user-2")
        try #require(await eventually { gate.accountSwitchRequest != nil })
        let asked = try #require(gate.accountSwitchRequest)
        let held = HeldCount()
        gate.unsentChangeCount = { await held.count() }

        gate.recountAndConfirmAccountSwitch(asked)
        try #require(await eventually { held.isWaiting })
        gate.cancelSignInAgain()
        held.resume()
        #expect(await staysTrue { setup.opened.repositories.count == 1 })
        #expect(setup.session.account?.id == setup.old.id)
        #expect(gate.account?.userID == "user-1")
        #expect(gate.accountSwitchRequest == nil)
        #expect(gate.signInAgainReason == .tokenRejected)
    }
}
