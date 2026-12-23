#if os(macOS)
import AppKit
import Observation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Quick Entry in an encrypted account (issue #81), as the app connects it: the policy stays
/// unknown and only the session says that it is unlocked. Then the panel has its form, on the
/// open account's own repository; at every other moment it shows and keeps nothing. Each test
/// has its own bridge, controller and panel. Invented data in memory only; "MARKER" stands for
/// what must not leave the app.
@MainActor
@Suite("Quick Entry in an encrypted account (issue #81)", .serialized)
struct QuickEntryEncryptedSessionTests {
    /// What the session and the Mac say at the moment. A lock is observed, as the session's
    /// own status is.
    @Observable
    @MainActor
    final class State {
        var unlocked = true
        @ObservationIgnored var screenLocked = false
        /// What the panel showed while the session's first check was awaited.
        @ObservationIgnored var shownWhileWaiting: QuickEntryController.Content?
        @ObservationIgnored var waits = 0
    }

    private let state = State()
    private let bridge = QuickAddIntentBridge()
    private let drafts = QuickAddDraftSlot()
    private let sealed = FixtureRepository(
        projects: [Project(id: "own", name: "MARKER own"), Project(id: "team", name: "MARKER team")])
    private let ordinary = FixtureRepository(projects: [Project(id: "home", name: "Home")])
    /// The accounts' own draft stores: an encrypted account's is in memory only (`AccountDrafts`).
    private let sealedDraft = InMemoryQuickAddDraftStore()
    private let ordinaryDraft = InMemoryQuickAddDraftStore()
    private let owner = RouteOwner.account(AccountID(rawValue: "account-a"))
    private let controller: QuickEntryController

    init() async {
        let drafts = drafts
        controller = QuickEntryController(
            bridge: bridge, draftStore: { drafts.store },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
        let (state, sealed, owner) = (self.state, self.sealed, self.owner)
        bridge.isDeviceLocked = { false }
        bridge.isScreenLocked = { state.screenLocked }
        // As `AccountSession.isUnlocked(for:)`: the open account's own repository only.
        bridge.isSessionUnlocked = { target in
            state.unlocked && target.owner == owner && target.repository as AnyObject === sealed
        }
        await sealed.setTeam(Team(me: "me", memberships: [ProjectMembership(projectID: "team", role: .owner)]))
    }

    // MARK: Unlocked

    @Test("Unlocked: the form opens and its task goes into this account, once")
    func add() async throws {
        defer { controller.close() }
        openSealed()
        let model = try await presentForm()
        #expect(await eventually { Set(model.projectOptions.map(\.project.id)) == ["own", "team"] })
        model.title = "MARKER milk"
        model.projectID = "own"
        #expect(await model.save())
        let tasks = await sealed.allTasks()
        #expect(tasks.map(\.title) == ["MARKER milk"])
        #expect(tasks.map(\.projectID) == ["own"])
        #expect(await ordinary.allTasks().isEmpty)
        #expect(sealedDraft.draft == nil)
        #expect(controller.undoHandoff.pendingCount == 1, "A window can undo it")
    }

    @Test("An open form changes nothing for Services, Copy, Print, pickers or Handoff")
    func nothingLeaves() async throws {
        defer { controller.close() }
        openSealed()
        try await presentForm().title = "MARKER draft"
        let target = try #require(bridge.intentTarget)
        #expect(bridge.privacy == .unknown, "The policy itself stays closed")
        #expect(!bridge.showsContent(of: target))
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)

        #expect(!MacContentExport.allows(bridge.privacy))
        let services = MacServices()
        services.allowsExport = { [bridge] in MacContentExport.allows(bridge.privacy) }
        let commands = MacWindowCommands(undo: MacUndoMenu(firstResponder: { nil }, send: { _ in }))
        commands.provideServicesText { "MARKER title" }
        services.window(commands, appearsActive: true)
        #expect(services.requestor(sendType: .string, returnType: nil) == nil)

        let panel = try #require(controller.panel)
        #expect(panel.userActivity == nil && panel.contentViewController?.userActivity == nil)
        #expect(!panel.isRestorable, "macOS keeps no state of the panel")
        #expect(!panel.title.contains("MARKER"))
    }

    @Test("Only a shared project of an encrypted account is announced as one Dayline asks about")
    func sharedProject() async throws {
        defer { controller.close() }
        openSealed()
        let model = try await presentForm()
        #expect(await eventually { model.team?.isShared("team") == true && model.projects.hasLoaded })
        #expect(!QuickEntrySession.sharesTask(of: model), "The Inbox")
        model.projectID = "own"
        #expect(!QuickEntrySession.sharesTask(of: model))
        model.projectID = "team"
        #expect(QuickEntrySession.sharesTask(of: model))
    }

    // MARK: Withheld

    @Test("A locked session or screen: no form, no project, no draft, and sent text is dropped")
    func withheld() async throws {
        defer { controller.close() }
        let locks: [@MainActor (State) -> Void] = [{ $0.unlocked = false }, { $0.screenLocked = true }]
        for lock in locks {
            (state.unlocked, state.screenLocked) = (true, false)
            openSealed()
            lock(state)
            await expectWithheld()
        }
    }

    @Test("A policy that says locked, or names another account, wins over an unlocked session")
    func policyWins() async throws {
        defer { controller.close() }
        openSealed()
        for policy in [IntegrationPrivacy.locked("account-a"), .locked("account-b"), .unencrypted("account-b")] {
            bridge.applyPrivacy(policy)
            await expectWithheld()
        }
        // Without a session nothing says that it is unlocked.
        bridge.applyPrivacy(.unknown)
        bridge.isSessionUnlocked = nil
        await expectWithheld()
    }

    @Test("Another repository of the same account is not the unlocked session's")
    func replacedRepository() async throws {
        defer { controller.close() }
        openSealed()
        let old = try await presentForm()
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: owner)
        #expect(controller.session == nil && !old.isPresented)
        await expectWithheld()
    }

    // MARK: Changes while the panel is open

    @Test("A lock takes the form away at once; the draft waits in memory for the unlock")
    func lockWhileOpen() async throws {
        defer { controller.close() }
        openSealed()
        let model = try await presentForm()
        model.title = "MARKER half a thought"
        model.attachNotes(QuickAddNotes("MARKER note"))
        state.unlocked = false
        #expect(await eventually { controller.shownContent == .unavailable })
        #expect(controller.panel?.isVisible == true, "It says why the form is gone")
        #expect(controller.session == nil && controller.undoScope == nil)
        #expect(model.title.isEmpty && model.attachedNotes == nil)
        #expect(await !model.save(), "A key pressed on the old form saves nothing")
        #expect(await sealed.allTasks().isEmpty)
        #expect(sealedDraft.draft?.title == "MARKER half a thought")

        state.unlocked = true
        let back = try await presentForm()
        #expect(back !== model)
        #expect(back.title == "MARKER half a thought" && back.attachedNotes == nil)
        #expect(await back.save())
        #expect(await sealed.allTasks().map(\.title) == ["MARKER half a thought"])
    }

    @Test("A lock while the panel is closed ends its session and takes its undo steps back")
    func lockWhileClosed() async throws {
        defer { controller.close() }
        openSealed()
        let model = try await presentForm()
        model.title = "MARKER milk"
        #expect(await model.save())
        #expect(controller.undoHandoff.pendingCount == 1)
        controller.close()
        state.unlocked = false
        #expect(await eventually { controller.session == nil })
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(controller.panel?.isVisible == false, "Nothing opens by itself")

        // The lock is followed again after an unlock.
        state.unlocked = true
        _ = try await presentForm()
        state.unlocked = false
        #expect(await eventually { controller.shownContent == .unavailable })
    }

    @Test("A switch ends the form; its draft and tasks stay with their own account")
    func accountSwitch() async throws {
        defer { controller.close() }
        openSealed()
        let old = try await presentForm()
        old.title = "MARKER draft"

        openOrdinary()
        #expect(controller.session == nil && controller.panel?.isVisible == false)
        #expect(old.title.isEmpty)
        let model = try await presentForm()
        #expect(model.title.isEmpty)
        #expect(await eventually { model.projectOptions.map(\.project.name) == ["Home"] })
        #expect(ordinaryDraft.draft == nil)
        model.title = "Water the herbs"
        // The encrypted session is over; its status says nothing about this account.
        state.unlocked = false
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.shownContent == .form && controller.session?.model === model)
        #expect(await model.save())
        #expect(await ordinary.allTasks().map(\.title) == ["Water the herbs"])
        #expect(await sealed.allTasks().isEmpty)
    }

    @Test("Text from Services never moves between an encrypted and another account", arguments: [true, false])
    func sentTextDuringSwitch(startsEncrypted: Bool) async throws {
        defer { controller.close() }
        if startsEncrypted { openSealed() } else { openOrdinary() }
        // The other account opens while the panel waits.
        bridge.waitForAccount = { if startsEncrypted { openOrdinary() } else { openSealed() } }
        await controller.present(from: .service, title: "MARKER sent", notes: QuickAddNotes("MARKER note"))
        bridge.waitForAccount = nil
        #expect(controller.shownContent == .form)
        let model = try #require(controller.session?.model)
        #expect(model.title.isEmpty && model.attachedNotes == nil)
        #expect(ordinaryDraft.draft == nil && sealedDraft.draft == nil)
    }

    // MARK: Right after the app started

    @Test("Started by a Service: the panel waits for the session's first check and keeps the text")
    func coldStart() async throws {
        defer { controller.close() }
        state.unlocked = false
        openSealed()
        bridge.waitForSession = { [state, controller] in
            state.waits += 1
            state.shownWhileWaiting = controller.shownContent
            state.unlocked = true
        }
        await controller.present(from: .service, title: "Call Anna", notes: QuickAddNotes("about the offer"))
        #expect(state.waits == 1 && state.shownWhileWaiting == .unavailable)
        #expect(controller.shownContent == .form)
        let model = try #require(controller.session?.model)
        #expect(model.title == "Call Anna" && model.attachedNotes?.text == "about the offer")

        // Unlocked, there is nothing to wait for.
        await controller.present(from: .menu)
        #expect(state.waits == 1)
    }

    @Test("Closed while it waits, the panel does not come back by itself")
    func closedDuringColdStart() async throws {
        state.unlocked = false
        openSealed()
        bridge.waitForSession = { [state, controller] in
            controller.close()
            state.unlocked = true
        }
        await controller.present(from: .globalShortcut)
        #expect(controller.panel?.isVisible == false)
        #expect(controller.session == nil)
    }

    // MARK: - Helpers

    /// What `AppAccounts` does when the encrypted account opens: the policy first.
    private func openSealed() {
        bridge.applyPrivacy(.unknown)
        bridge.follow(sealed, owner: owner)
        drafts.use(sealedDraft)
    }

    /// The same for an account without encryption.
    private func openOrdinary() {
        bridge.applyPrivacy(.legacy)
        bridge.follow(ordinary, owner: .account(AccountID(rawValue: "account-b")))
        drafts.use(ordinaryDraft)
    }

    private func presentForm() async throws -> QuickAddModel {
        await controller.present(from: .menu)
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }

    private func expectWithheld(sourceLocation: SourceLocation = #_sourceLocation) async {
        await controller.present(from: .service, title: "MARKER sent", notes: QuickAddNotes("MARKER note"))
        #expect(controller.panel?.isVisible == true, sourceLocation: sourceLocation)
        #expect(controller.shownContent == .unavailable, sourceLocation: sourceLocation)
        #expect(controller.session == nil, sourceLocation: sourceLocation)
        #expect(sealedDraft.draft == nil && ordinaryDraft.draft == nil, sourceLocation: sourceLocation)
        #expect(await sealed.allTasks().isEmpty, sourceLocation: sourceLocation)
        controller.close()
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}
#endif
