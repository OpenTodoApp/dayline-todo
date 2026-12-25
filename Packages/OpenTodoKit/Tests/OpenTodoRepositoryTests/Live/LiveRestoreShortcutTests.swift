import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a shortcut or automation with Add Task and a fixed project, set up before a server
/// restore. Shortcuts keeps the project's identifier for as long as the shortcut exists. Another owner
/// can have a project with the same ID since, and a run without anybody there would give them the text.
/// Synthetic data only.
@Suite("Add Task with a fixed project after a server restore", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct LiveRestoreShortcutTests {
    private typealias Forms = LiveRestoreOpenFormTests
    private let forms = LiveRestoreOpenFormTests()

    private static let owner = RouteOwner.account(AccountID(rawValue: "0b5e3c1e-6f0a-4c59-9d0e-0f6d6a2f7c11"))
    /// The project `reno` of that account as a shortcut has it stored, byte for byte, since 1.0.0.
    private static let saved =
        "intent-project.v1.YWNjb3VudDowYjVlM2MxZS02ZjBhLTRjNTktOWQwZS0wZjZkNmEyZjdjMTE=.reno"

    private enum Unavailable: Error { case notListed }

    /// Add Task up to its write, as the intent does it: the identifier is routed to the open account,
    /// and its local copy still has the project.
    private func lookUp(_ identifier: String?, in target: IntentTarget) async throws -> TaskDraft {
        guard let identifier else { return TaskDraft(title: Forms.title) }
        let id = try IntentRouting.project(identifier, for: target.owner).get()
        let projects = try await target.repository.unscoped.currentProjects()
        guard ProjectDestinations.projects(in: projects).contains(where: { $0.id == id }) else {
            throw Unavailable.notListed
        }
        return TaskDraft(title: Forms.title, projectID: id)
    }

    /// One run of the shortcut.
    private func run(_ identifier: String?, in target: IntentTarget) async throws {
        try await target.create(try await lookUp(identifier, in: target))
    }

    private func target(_ repository: any Repository, isScoped: Bool = false) -> IntentTarget {
        IntentTarget(repository: isScoped ? Forms.scoped(repository) : repository, owner: Self.owner)
    }

    /// Who had the project before the restore, and how the next owner's came to this device.
    enum Restore: CaseIterable, Sendable, CustomTestStringConvertible {
        case ownProject
        case atOnce, afterGap, accessEndedBefore

        var testDescription: String { "\(self)" }

        fileprivate var firstOwner: String { self == .ownProject ? "u-me" : "u-first" }

        @MainActor
        fileprivate func apply(to h: Harness, hearing repository: LiveRepository? = nil) async throws {
            switch self {
            case .ownProject: try await Forms.restoreServer(h, .theirs, hearing: repository)
            case .atOnce: try await Forms.takeOver(h, .firstAnswer, hearing: repository)
            case .afterGap: try await Forms.takeOver(h, .afterGap, hearing: repository)
            case .accessEndedBefore: try await Forms.takeOver(h, .accessEndedBefore, hearing: repository)
            }
        }
    }

    /// Nothing is stored, waits or was sent, in the project, the Inbox or elsewhere.
    private func expectNothing(_ h: Harness, since before: Forms.Written) async throws {
        #expect(try await Forms.Written(h) == before)
        #expect(before.tasks.isEmpty && before.outbox.isEmpty)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent)
        #expect(h.server.taskIDs.isEmpty)
    }

    private func expectOne(_ h: Harness, in project: ProjectID?) async throws {
        let written = try await Forms.Written(h)
        #expect(written.tasks.map(\.title) == [Forms.title])
        #expect(written.tasks.first?.projectID == project)
        let id = try #require(written.tasks.first?.id.rawValue)
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        let sent = try #require(h.server.entity("task", id))
        #expect(sent["title"] == .string(Forms.title))
        #expect((sent["project_id"] ?? .null) == project.map { .string($0.rawValue) } ?? .null)
    }

    // MARK: - Another owner

    @Test("The next owner's project gets no task, however often the shortcut runs", arguments: Restore.allCases)
    func nextOwner(_ restore: Restore) async throws {
        for (kind, isScoped) in [(StoreKind.inMemory, false), (.sqlite, false), (.sqlite, true)] {
            let h = try await forms.makeAccount(kind, owner: restore.firstOwner)
            try await restore.apply(to: h)
            let before = try await Forms.Written(h)

            // Also after a relaunch.
            for repository in [h.repository, h.repository()] {
                let target = target(repository, isScoped: isScoped)
                await #expect(throws: CommandError.self) { try await run(Self.saved, in: target) }
            }

            try await expectNothing(h, since: before)
            // Picked again it is the same identifier, and nothing tells the two apart.
            #expect(ProjectRef("reno", owner: Self.owner).intentIdentifier == Self.saved)
        }
    }

    @Test(
        "A restore between looking the project up and the write counts too",
        arguments: Restore.allCases, StoreKind.allCases)
    func beforeWrite(_ restore: Restore, _ kind: StoreKind) async throws {
        let h = try await forms.makeAccount(kind, owner: restore.firstOwner)
        let held = HeldStore(h.store)
        let target = target(h.repository(store: held), isScoped: kind == .sqlite)
        let draft = try await lookUp(Self.saved, in: target)
        await held.hold.arm()
        let running = Task { try await target.create(draft) }
        try await held.hold.reached()
        try await restore.apply(to: h)
        let before = try await Forms.Written(h)
        await held.hold.release()

        await #expect(throws: CommandError.self) { try await running.value }

        try await expectNothing(h, since: before)
    }

    /// The device can't know then, so the task is stored. The sync keeps it from the next owner.
    @Test(
        "A task added before the device heard of the restore is not sent to the next owner",
        arguments: Restore.allCases, StoreKind.allCases)
    func beforeSync(_ restore: Restore, _ kind: StoreKind) async throws {
        let h = try await forms.makeAccount(kind, owner: restore.firstOwner)
        try await run(Self.saved, in: target(h.repository, isScoped: kind == .sqlite))
        #expect(try await Forms.Written(h).tasks.map(\.projectID) == ["reno"])

        try await restore.apply(to: h)

        #expect(try await Forms.Written(h).tasks.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.taskIDs.isEmpty)
    }

    /// How the project goes, with no other one under its ID.
    enum Loss: CaseIterable, Sendable, CustomTestStringConvertible {
        case ownInRestore, othersInRestore
        /// Without a restore.
        case accessEnded

        var testDescription: String { "\(self)" }
    }

    /// Stored, the task would be in no list and wait for whoever has the ID next.
    @Test(
        "A project that goes away before the write gets no task that waits",
        arguments: Loss.allCases, StoreKind.allCases)
    func goneBeforeWrite(_ loss: Loss, _ kind: StoreKind) async throws {
        let h = try await forms.makeAccount(kind, owner: loss == .ownInRestore ? "u-me" : "u-first")
        let target = target(h.repository)
        let draft = try await lookUp(Self.saved, in: target)
        if loss == .accessEnded {
            h.server.update { $0.memberships = [] }
            try await Forms.settle(h)
        } else {
            try await Forms.restoreServer(h, .nothing)
        }
        let before = try await Forms.Written(h)

        await #expect(throws: CommandError.self) { try await target.create(draft) }

        try await expectNothing(h, since: before)
        await #expect(throws: Unavailable.self) { try await run(Self.saved, in: target) }
    }

    #if canImport(CryptoKit)
    /// Answers yes to every question before shared text is sent.
    private actor Asked: SharedDisclosureConfirming {
        private(set) var count = 0

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            count += 1
            return true
        }
    }

    @Test("An encrypted account asks nobody about the next owner's project", arguments: Restore.allCases)
    func encryptedAccount(_ restore: Restore) async throws {
        let h = try await forms.makeAccount(.sqlite, owner: restore.firstOwner)
        try await h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker) }
        let asked = Asked()
        let session = UUID()
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me",
            disclosureGate: SharedDisclosureGate(
                accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me",
                presenter: asked, sessionID: { session }))
        await repository.refresh()
        let target = target(repository)
        let draft = try await lookUp(Self.saved, in: target)
        try await restore.apply(to: h, hearing: repository)

        await #expect(throws: CommandError.self) { try await target.create(draft) }

        #expect(await asked.count == 0)
        #expect(try await Forms.Written(h).tasks.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.taskIDs.isEmpty)
    }
    #endif

    // MARK: - As before

    /// The project stays the same one.
    enum Same: CaseIterable, Sendable, CustomTestStringConvertible {
        case noRestore
        case restoredAtOnce, restoredAfterGap
        /// To another member, without a restore.
        case transferred

        var testDescription: String { "\(self)" }
    }

    @Test("The project the shortcut was made with takes its task", arguments: Same.allCases, StoreKind.allCases)
    func sameProject(_ same: Same, _ kind: StoreKind) async throws {
        let h = try await forms.makeAccount(kind, owner: "u-first")
        switch same {
        case .noRestore: break
        case .restoredAtOnce: try await Forms.takeOver(h, .firstAnswer, owner: "u-first")
        case .restoredAfterGap: try await Forms.takeOver(h, .afterGap, owner: "u-first")
        case .transferred:
            h.server.update { $0.memberships = [Forms.membership(owner: "u-other")] }
            try await Forms.settle(h)
        }

        try await run(Self.saved, in: target(h.repository, isScoped: kind == .sqlite))

        try await expectOne(h, in: "reno")
    }

    @Test(
        "After the restore another project and the Inbox take their tasks",
        arguments: Restore.allCases, [ProjectID("garden"), nil])
    func unaffected(_ restore: Restore, _ project: ProjectID?) async throws {
        for isScoped in [false, true] {
            let h = try await forms.makeAccount(.sqlite, owner: restore.firstOwner)
            try await restore.apply(to: h)
            // Its own project, from before the restore, was sent again.
            let identifier = project.map { ProjectRef($0, owner: Self.owner).intentIdentifier }

            try await run(identifier, in: target(h.repository, isScoped: isScoped))

            try await expectOne(h, in: project)
        }
    }

    @Test("Another account with the same project ID takes its tasks and never this one's")
    func otherAccount() async throws {
        let restored = try await forms.makeAccount(.sqlite, owner: "u-first")
        let other = try await forms.makeAccount(.sqlite, owner: "u-first")
        try await Restore.afterGap.apply(to: restored)
        let owner = RouteOwner.account(AccountID(rawValue: "7d1c9a52-3e8b-4f06-8a37-2c4be9d05e63"))
        let otherTarget = IntentTarget(repository: other.repository, owner: owner)
        let before = try await Forms.Written(other)

        await #expect(throws: IntentRouteRefusal.otherOwner) { try await run(Self.saved, in: otherTarget) }
        try await expectNothing(other, since: before)

        try await run(ProjectRef("reno", owner: owner).intentIdentifier, in: otherTarget)
        try await expectOne(other, in: "reno")
        #expect(try await Forms.Written(restored).tasks.isEmpty)
    }

    /// The way out that Dayline offers: the project chosen in the app, where it is on screen.
    @Test("Chosen in Quick Add, the next owner's project takes the text", arguments: Restore.allCases)
    func chosenInTheApp(_ restore: Restore) async throws {
        let h = try await forms.makeAccount(.sqlite, owner: restore.firstOwner)
        try await restore.apply(to: h)
        await #expect(throws: CommandError.self) { try await run(Self.saved, in: target(h.repository)) }

        let model = try await forms.quickAdd(h)
        await forms.choose(.picked, in: model)
        #expect(await model.save())

        try await expectOne(h, in: "reno")
    }
}
