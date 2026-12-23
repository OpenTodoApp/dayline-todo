import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #81: confirming a sign-out retires the account for the extensions, which can't be
/// undone, before the sign-out is on record. What a launch does with an account that was left in
/// between: it finishes a sign-out it can prove, and otherwise deletes nothing and says so.
/// Accounts, servers and files are invented.
@MainActor
@Suite("Interrupted sign-out (issue #81)")
struct InterruptedSignOutTests {
    typealias Servers = AccountSessionServersTests

    private let setup = AccountLifecycleSetup()

    private var retirementRecord: URL { setup.container.url.appendingPathComponent("retired-accounts.json") }
    private var stored: AccountList { setup.registry.stored }

    /// A and B on this device, each with a task that was not sent; A is open.
    private func two() async throws -> (session: AccountSession, a: AccountID, b: AccountID) {
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        try await setup.createTask("Alpha", in: session)
        let b = try await setup.addB(to: session)
        try await setup.createTask("Beta", in: session)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        return (session, a, b)
    }

    /// The user confirms the sign-out, and the app ends before anything else happens.
    private func confirmAndStop(_ session: AccountSession) {
        session.gate.onSignedOut = nil
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
    }

    /// Everything of `account` is still on this device.
    private func expectKept(
        _ account: AccountID, token: String = "ot_token-a", unsent: Int = 1, in session: AccountSession,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(session.account?.id == account, sourceLocation: sourceLocation)
        #expect(stored.accounts.contains { $0.id == account }, sourceLocation: sourceLocation)
        #expect(try setup.token(of: account) == token, sourceLocation: sourceLocation)
        #expect(setup.folderExists(account), sourceLocation: sourceLocation)
        #expect(try await setup.live(session).unsentChangeCount() == unsent, sourceLocation: sourceLocation)
    }

    /// `a` is gone from this device, and only B is left.
    private func expectFinished(
        _ a: AccountID, keeping b: AccountID, in session: AccountSession,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(session.account == nil, sourceLocation: sourceLocation)
        #expect(session.repository == nil, sourceLocation: sourceLocation)
        #expect(session.gate.account == nil, sourceLocation: sourceLocation)
        #expect(session.enrolledAccounts.map(\.id) == [b], sourceLocation: sourceLocation)
        #expect(
            await eventually { stored.accounts.map(\.id) == [b] && stored.pendingSignOuts.isEmpty },
            sourceLocation: sourceLocation)
        #expect(stored.confirmedSignOuts.isEmpty, sourceLocation: sourceLocation)
        #expect(session.storageNotice == nil, sourceLocation: sourceLocation)
        #expect(try setup.fixture.credentials.accountsWithCredentials() == [b], sourceLocation: sourceLocation)
        #expect(!setup.folderExists(a), sourceLocation: sourceLocation)
        #expect(setup.container.isRetired(a.rawValue), "Signed out for good", sourceLocation: sourceLocation)
    }

    // MARK: - Finished with proof

    @Test("Stopped after the account was retired: the next launch finishes the sign-out and never opens the account")
    func finishedAtLaunch() async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await two()
        try setup.saveFromWidget("counted", for: a)
        confirmAndStop(session)
        #expect(setup.container.isRetired(a.rawValue))
        #expect(stored.accounts.map(\.id) == [a, b], "Still on the list")
        #expect(stored.confirmedSignOuts == [a])

        let next = setup.launch()
        try await expectFinished(a, keeping: b, in: next)
        // The other server's account has everything it had.
        try await next.switchServer(to: b)
        await next.waitUntilOpened()
        try await expectKept(b, token: "ot_token-b", in: next)
        #expect(try await setup.live(next).currentTask(AccountLifecycleSetup.task)?.title == "Beta")
        #expect(next.storageNotice == nil)
    }

    @Test("Stopped while another account replaces the open one: the next launch finishes that sign-out too")
    func replacement() async throws {
        defer { setup.cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(Servers.resultA(token: "ot_other", userID: "user-2"))
        try #require(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.onSignedIn = nil
        session.gate.confirmAccountSwitch()
        #expect(setup.container.isRetired(a.rawValue))
        #expect(stored.confirmedSignOuts == [a])

        let next = setup.launch()
        #expect(next.account == nil)
        #expect(await eventually { stored == AccountList() })
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(!setup.folderExists(a))
    }

    enum Ending: String, CaseIterable, Sendable {
        case retry
        case relaunch
    }

    @Test(
        "A sign-out the account list can't take is not reported as finished, and ends with Retry or a launch",
        arguments: Ending.allCases)
    func unwritableSignOut(ending: Ending) async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await two()
        let signOut = try #require(session.gate.onSignedOut)
        let registry = setup.registry
        // The disk is full from just after the retirement on.
        session.gate.onSignedOut = { account in
            registry.failSave(true)
            signOut(account)
        }
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
        #expect(session.account == nil)
        try #require(await eventually { !session.isInTransition })
        #expect(!setup.folderExists(a), "The deletion goes on")
        #expect(session.storageNotice == .signOutUnfinished)
        #expect(stored.accounts.map(\.id) == [a, b], "What a launch would find")
        #expect(stored.confirmedSignOuts == [a])

        registry.failSave(false)
        switch ending {
        case .retry:
            await session.gate.retryStorage()
            #expect(session.gate.signOutRequest == nil, "Nobody is signed in to ask about")
            try await expectFinished(a, keeping: b, in: session)
        case .relaunch:
            try await expectFinished(a, keeping: b, in: setup.launch())
        }
    }

    // MARK: - Refused instead of half done

    @Test("A confirmation that can't be written retires nothing: the account stays signed in, extensions included")
    func unwritableConfirmation() async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await two()
        let save = try setup.saveFromWidget("waiting", for: a)
        setup.registry.failSave(true)
        session.gate.requestSignOut(unsentChangeCount: 1)
        session.gate.confirmSignOut()
        #expect(session.gate.signOutRequest?.extensionSaves?.retirementFailed == true)
        #expect(session.gate.account != nil)
        try await expectKept(a, in: session)
        #expect(!setup.container.isRetired(a.rawValue))
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == [save.id])
        #expect(stored.confirmedSignOuts.isEmpty)
        #expect(session.storageNotice == nil)

        setup.registry.failSave(false)
        session.gate.cancelSignOut()
        try await setup.signOut(session, unsent: 1)
        try await expectFinished(a, keeping: b, in: session)
    }

    private final class Log: Sendable {
        private let events = Mutex<[String]>([])
        var all: [String] { events.withLock { $0 } }
        func add(_ event: String) { events.withLock { $0.append(event) } }
    }

    @Test("The confirmation is on record before the account is retired, and taken back when that fails")
    func order() throws {
        defer { setup.cleanUp() }
        let container = setup.container
        let log = Log()
        func confirm(_ account: String) -> ExtensionSaves.Confirmation {
            var saves = ExtensionSaves(container: container, accountID: account, ledgerFile: nil)
            saves.confirmationRecord = ExtensionSaves.ConfirmationRecord(
                write: {
                    log.add(container.isRetired(account) ? "retired already" : "written")
                    return true
                },
                withdraw: { log.add("withdrawn") })
            return saves.confirm(nil)
        }
        #expect(confirm("A") == .goOn)
        #expect(log.all == ["written"])
        #expect(container.isRetired("A"))

        // The record can't be written in place of a folder.
        try FileManager.default.removeItem(at: retirementRecord)
        try FileManager.default.createDirectory(at: retirementRecord, withIntermediateDirectories: false)
        guard case let .askAgain(saves) = confirm("B") else {
            Issue.record("Went on without a retirement")
            return
        }
        #expect(saves.retirementFailed)
        #expect(log.all.last == "withdrawn")
    }

    // MARK: - Asked again without proof

    @Test("Confirmed but not retired: the account keeps what was saved since, and Retry asks with a fresh count")
    func confirmedOnly() async throws {
        defer { setup.cleanUp() }
        let (_, a, b) = try await two()
        try #require(setup.manager().confirmSignOut(a))
        #expect(stored.confirmedSignOuts == [a])
        let save = try setup.saveFromWidget("since", for: a)

        let next = setup.launch()
        try await expectKept(a, in: next)
        #expect(stored.confirmedSignOuts.isEmpty)
        #expect(!setup.container.isRetired(a.rawValue))
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == [save.id])
        #expect(next.storageNotice == .signOutInterrupted)
        #expect(next.gate.storageNotice == .signOutInterrupted)

        await next.gate.retryStorage()
        #expect(next.gate.signOutRequest?.unsentChangeCount == 2)
        try await expectKept(a, in: next)
        next.gate.confirmSignOut()
        try #require(await eventually { !next.isInTransition })
        try await expectFinished(a, keeping: b, in: next)
    }

    @Test("Retired without a confirmation: nothing is deleted, written or unretired, and the app says so")
    func retiredOnly() async throws {
        defer { setup.cleanUp() }
        let (_, a, b) = try await two()
        try setup.container.retire(a.rawValue) { _ in true }
        let before = stored
        let saves = setup.registry.saveCount

        let next = setup.launch()
        try await expectKept(a, in: next)
        #expect(stored == before)
        #expect(setup.registry.saveCount == saves)
        #expect(setup.container.isRetired(a.rawValue), "Never taken back")
        #expect(throws: SharedContainerError.accountSignedOut) { try setup.saveFromWidget("late", for: a) }
        #expect(next.storageNotice == .signOutInterrupted)

        // Retry asks; without an answer nothing changes.
        await next.gate.retryStorage()
        #expect(next.gate.signOutRequest?.unsentChangeCount == 1)
        next.gate.cancelSignOut()
        try await expectKept(a, in: next)
        #expect(next.storageNotice == .signOutInterrupted)

        // It is about this account only.
        try await next.switchServer(to: b)
        await next.waitUntilOpened()
        #expect(next.storageNotice == nil)
        try await next.switchServer(to: a)
        await next.waitUntilOpened()
        #expect(next.storageNotice == .signOutInterrupted)
        try await setup.signOut(next, unsent: 1)
        try await expectFinished(a, keeping: b, in: next)
    }

    @Test("An account that was retired before the question can't prove that its sign-out went on: asked again")
    func retiredBeforeTheQuestion() async throws {
        defer { setup.cleanUp() }
        let (session, a, _) = try await two()
        try setup.container.retire(a.rawValue) { _ in true }
        confirmAndStop(session)
        #expect(session.gate.account == nil, "Confirmed")
        #expect(stored.confirmedSignOuts.isEmpty)

        let next = setup.launch()
        try await expectKept(a, in: next)
        #expect(next.storageNotice == .signOutInterrupted)
    }

    @Test("A new sign-in outdates a sign-out that was confirmed before it")
    func newSignIn() throws {
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let a = manager.store(Servers.resultA()).account.id
        try #require(manager.confirmSignOut(a))
        #expect(manager.store(Servers.resultA(token: "ot_new-a")).account.id == a)
        #expect(stored.confirmedSignOuts.isEmpty)
        #expect(stored.accounts.map(\.id) == [a])
    }

    // MARK: - A retirement record that says nothing

    @Test("While the retirement can't be read the account is neither opened nor deleted; then the sign-out is finished")
    func unreadableRetirement() async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await two()
        confirmAndStop(session)
        let aside = setup.container.url.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: retirementRecord, to: aside)
        try FileManager.default.createDirectory(at: retirementRecord, withIntermediateDirectories: false)
        let before = stored

        let next = setup.launch()
        await next.recoverSignIn()
        #expect(next.account == nil)
        #expect(next.repository == nil)
        #expect(next.isWaitingForAccountStore)
        #expect(next.storageNotice == .storeUnavailable, "Retry reads it again")
        #expect(stored == before)
        #expect(try setup.fixture.credentials.accountsWithCredentials() == [a, b])
        #expect(setup.folderExists(a))

        try FileManager.default.removeItem(at: retirementRecord)
        try FileManager.default.moveItem(at: aside, to: retirementRecord)
        await next.recoverSignIn()
        #expect(!next.isWaitingForAccountStore)
        try await expectFinished(a, keeping: b, in: next)
    }

    @Test("A damaged retirement record proves nothing, and no later launch deletes what was typed since")
    func damagedRetirement() async throws {
        defer { setup.cleanUp() }
        let (session, a, _) = try await two()
        confirmAndStop(session)
        try Data("{".utf8).write(to: retirementRecord)
        setup.registry.failSave(true)

        // Not opened while the old confirmation could still be found by a later launch.
        let next = setup.launch()
        #expect(next.account == nil)
        #expect(next.isWaitingForAccountStore)
        #expect(stored.confirmedSignOuts == [a])

        setup.registry.failSave(false)
        await next.recoverSignIn()
        try await expectKept(a, in: next)
        #expect(stored.confirmedSignOuts.isEmpty)
        #expect(next.storageNotice == .signOutInterrupted)
        try await setup.live(next).create(
            TaskDraft(title: "Typed since"), taskID: "typed-since", commandID: "since", at: testNow)

        // The record says "retired" again.
        try setup.container.retire(a.rawValue) { _ in true }
        let later = setup.launch()
        try await expectKept(a, unsent: 2, in: later)
        #expect(later.storageNotice == .signOutInterrupted)
    }
}
