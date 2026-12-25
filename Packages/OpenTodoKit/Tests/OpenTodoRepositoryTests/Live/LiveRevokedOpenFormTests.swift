import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81, without a restore: another owner takes the account out of a shared project while a
/// Quick Add or Ramble form with a task for it is open. Once this device knows, the text goes
/// nowhere until the user chooses again. A project the server names before this device has it takes
/// nothing either, until it is here and the user named it again: ``LiveServerOnlyProjectTests``.
/// Synthetic data only.
@Suite("Open Quick Add and Ramble forms after the access to a project ended", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct LiveRevokedOpenFormTests {
    private nonisolated static let title = "Call the notary"
    private static let notes = "Synthetic private notes"

    // MARK: - The account

    /// Another owner's project `team` with the section `walls`, and the account's personal project
    /// `garden`.
    private func makeAccount(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update { $0.memberships = [Self.membership()] }
        for (index, project) in ["team", "garden"].enumerated() {
            Self.writeProject(project, index + 1, h)
        }
        h.server.write("section", "walls", "name", .string("Walls"), ts: 2)
        h.server.write("section", "walls", "project_id", .string("team"), ts: 2)
        h.server.write("section", "walls", "position", .number(1), ts: 2)
        await h.repository.refresh()
        #expect(try await h.store.read { try $0.section("walls") }?.projectID == "team")
        // Known at once, so a second repository doesn't store it in the background: a held store
        // stops the save instead.
        try await h.store.write { try $0.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key) }
        return h
    }

    private static func writeProject(_ id: String, _ position: Int, at time: Int64 = 2, _ h: Harness) {
        h.server.write("project", id, "name", .string(id), ts: time)
        h.server.write("project", id, "position", .number(Double(position)), ts: time)
    }

    private static func membership(_ project: String = "team") -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string("admin"), "ownerId": .string("u-other"),
            "members": .array([
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                .object(["userId": .string("u-other"), "name": .string("Alex"), "role": .string("owner")]),
            ]),
        ])
    }

    /// How the project leaves the account.
    enum Loss: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The owner takes the account out of it.
        case revoked
        /// The owner deletes it for good.
        case purged
        var testDescription: String { rawValue }
    }

    /// The access to `team` ends on the server, which refuses its changes from then on, and this
    /// device hears of it.
    private static func end(
        _ h: Harness, _ loss: Loss = .revoked, hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.update {
            $0.memberships = []
            $0.refuse = { op in op.value == .string("team") ? "forbidden" : nil }
        }
        if loss == .purged { h.server.purge("project", "team") }
        try await settle(h, repository)
        #expect(try await h.store.read { try $0.project("team") } == nil)
    }

    private static func shareAgain(_ h: Harness) async throws {
        h.server.update {
            $0.memberships = [membership()]
            $0.refuse = { _ in nil }
        }
        // The server sends a new member everything.
        writeProject("team", 1, at: 3, h)
        try await settle(h)
        #expect(try await h.store.read { try $0.project("team") } != nil)
    }

    private static func settle(_ h: Harness, _ repository: LiveRepository? = nil) async throws {
        let repository = repository ?? h.repository
        await repository.refresh()
        await repository.flush()
        await repository.refresh()
        #expect(try await h.outbox().isEmpty)
        h.clock.advance(by: 5)
    }

    /// The tasks on the device, what waits to be sent and how much was sent.
    private struct Written: Equatable {
        var tasks: [TaskItem]
        var outbox: [PendingOp]
        var sent: Int

        init(_ h: Harness) async throws {
            var found = try await h.store.inboxSnapshot()
            for project: ProjectID in ["team", "garden"] { found += try await h.store.projectSnapshot(project) }
            tasks = found.sorted { $0.title < $1.title }
            outbox = try await h.outbox()
            sent = h.server.sentOps.count
        }
    }

    // MARK: - Quick Add

    /// How the draft got the project.
    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case opened, section, picked, words
        /// Words only the server reads as the project.
        case serverWords
        var testDescription: String { rawValue }

        var typed: String {
            switch self {
            case .opened, .section, .picked: LiveRevokedOpenFormTests.title
            case .words: LiveRevokedOpenFormTests.title + " #team"
            case .serverWords: LiveRevokedOpenFormTests.title + " #crew"
            }
        }
    }

    /// The account's repository as the windows see it.
    private static func scoped(_ repository: any Repository) -> any Repository {
        WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore()))
    }

    /// The app's parser, with the server's answers passing ``hold`` before they are heard.
    struct HeldAnswers: QuickAddStagedParsing {
        let base: LocalFirstQuickAddParser
        let hold: Hold
        var asksServer: Bool { base.asksServer }

        func parse(_ line: String) async throws -> QuickAddParseResult? { try await base.parse(line) }
        func preview(_ line: String) async -> QuickAddParseResult? { await base.preview(line) }
        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            let answer = try await base.refined(line, preview: preview)
            try await hold.pass()
            return answer
        }
    }

    /// - Parameters:
    ///   - knowsProjects: whether the window's project list is there already.
    ///   - answers: holds the server's answers about the line.
    private func quickAdd(
        _ h: Harness, repository: (any Repository)? = nil, isScoped: Bool = false,
        store: any QuickAddDraftStore = InMemoryQuickAddDraftStore(), knowsProjects: Bool = true,
        answers: Hold = Hold()
    ) async throws -> QuickAddModel {
        var repository = repository ?? h.repository
        if isScoped { repository = Self.scoped(repository) }
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store,
            parsing: HeldAnswers(
                base: LocalFirstQuickAddParser(
                    local: LocalQuickAddParser(repository: repository, calendar: calendar, now: { now }),
                    server: ServerQuickAddParser(repository: repository, calendar: calendar, now: { now }),
                    timeout: .seconds(60), mode: { .automatic }),
                hold: answers),
            // A line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: .zero, calendar: calendar, now: { now })
        if knowsProjects { try await listProjects(model, h) }
        return model
    }

    /// The window's list catches up with the store.
    private func listProjects(_ model: QuickAddModel, _ h: Harness) async throws {
        model.projects.apply(try await h.repository.currentProjects())
    }

    /// The server reads the last word of `line` as the project `id`.
    private static func serverReads(_ line: String, as id: String, _ h: Harness) {
        let start = line.utf16.count - (line.split(separator: " ").last?.utf16.count ?? 0)
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(title)","fields":{"project_id":"\(id)"},"unmatched":[],"origin":null,
                 "chips":[{"kind":"project","text":"\(id)","start":\(start),"end":\(line.utf16.count)}]}
                """
        }
    }

    /// Types the text for `team`.
    private func fill(_ model: QuickAddModel, _ choice: Choice, _ h: Harness) async {
        switch choice {
        case .opened:
            model.present(in: .project("team"))
            model.title = choice.typed
        case .section:
            model.presentInline(
                in: "team", section: ProjectSection(id: "walls", name: "Walls", projectID: "team", position: 1))
            model.title = choice.typed
        case .picked:
            model.present(in: .inbox)
            model.title = choice.typed
            model.projectID = "team"
        case .words, .serverWords:
            if choice == .serverWords { Self.serverReads(choice.typed, as: "team", h) }
            model.present(in: .inbox)
            model.title = choice.typed
            await model.parseNow()
            #expect(model.isRecognised(.project))
        }
        #expect(model.projectID == "team")
        #expect(model.projectName == "team")
        model.attachNotes(QuickAddNotes(Self.notes))
    }

    private func expectKept(
        _ model: QuickAddModel, _ choice: Choice, naming project: ProjectID = "team",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(model.failure?.needsAnotherTarget == true, sourceLocation: sourceLocation)
        #expect(model.title.hasPrefix(choice.typed), sourceLocation: sourceLocation)
        #expect(model.attachedNotes == QuickAddNotes(Self.notes), sourceLocation: sourceLocation)
        #expect(model.projectID == project, "It is not sent elsewhere either", sourceLocation: sourceLocation)
        #expect(model.isPresented, sourceLocation: sourceLocation)
        #expect(model.lastSaved == nil, "No success is reported", sourceLocation: sourceLocation)
    }

    @Test(
        "An open Quick Add writes and sends nothing for the project, however often Add is pressed",
        arguments: Choice.allCases, Loss.allCases)
    func openQuickAdd(_ choice: Choice, _ loss: Loss) async throws {
        for (kind, isScoped) in [(StoreKind.inMemory, false), (.sqlite, false), (.sqlite, true)] {
            let h = try await makeAccount(kind)
            let drafts = InMemoryQuickAddDraftStore()
            let model = try await quickAdd(h, isScoped: isScoped, store: drafts)
            var announced = 0
            model.onSave = { _ in announced += 1 }
            await fill(model, choice, h)
            try await Self.end(h, loss)
            let before = try await Written(h)

            // First with the window's list as it was, then with the project gone from it.
            for _ in 1...2 {
                #expect(await model.save() == false)
                expectKept(model, choice)
                try await listProjects(model, h)
                #expect(model.projectName == nil)
                #expect(!model.isRecognised(.project), "The form says that the project is unavailable, not Inbox")
            }

            #expect(announced == 0)
            #expect(drafts.draft?.title == choice.typed)
            #expect(try await Written(h) == before)
            await h.repository.flush()
            #expect(h.server.sentOps.count == before.sent)
        }
    }

    @Test("The form names no Inbox before Add is pressed either", arguments: [Choice.words, .serverWords])
    func shownBeforeSaving(_ choice: Choice) async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        await fill(model, choice, h)
        try await Self.end(h)
        try await listProjects(model, h)

        #expect(model.projectID == "team" && model.projectName == nil)
        #expect(!model.isRecognised(.project))
    }

    @Test("Access that ends right before the write keeps the draft out too", arguments: Choice.allCases, Loss.allCases)
    func quickAddBeforeWrite(_ choice: Choice, _ loss: Loss) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let held = HeldStore(h.store)
            let model = try await quickAdd(h, repository: h.repository(store: held))
            await fill(model, choice, h)
            await held.hold.arm()
            let saving = Task { await model.save() }
            try await held.hold.reached()
            try await Self.end(h, loss)
            let before = try await Written(h)
            await held.hold.release()

            #expect(await saving.value == false)
            expectKept(model, choice)
            #expect(await model.save() == false)
            expectKept(model, choice)
            #expect(try await Written(h) == before)
        }
    }

    @Test(
        "Typing on after the access ended does not turn the draft into an Inbox task",
        arguments: StoreKind.allCases, [true, false])
    func typedOn(_ kind: StoreKind, isRelaunched: Bool) async throws {
        let h = try await makeAccount(kind)
        let drafts = InMemoryQuickAddDraftStore()
        var model = try await quickAdd(h, store: drafts)
        await fill(model, .words, h)
        try await Self.end(h)
        if isRelaunched {
            // The window's list is not there yet.
            model = try await quickAdd(
                h, repository: h.repository(), store: InMemoryQuickAddDraftStore(draft: drafts.draft),
                knowsProjects: false)
            #expect(model.presentRestoredDraft())
            model.attachNotes(QuickAddNotes(Self.notes))
        }
        let before = try await Written(h)

        // Otherwise it still has the project.
        model.title += " today"
        await model.parseNow()

        #expect(model.projectID == "team")
        #expect(await model.save() == false)
        expectKept(model, .words)
        #expect(try await Written(h) == before)
    }

    @Test(
        "A name nobody read before the access ended is text, like that of any unknown project",
        arguments: StoreKind.allCases, [true, false])
    func neverRead(_ kind: StoreKind, isReadBeforeAdd: Bool) async throws {
        let h = try await makeAccount(kind)
        let model = try await quickAdd(h)
        model.present(in: .inbox)
        model.title = Self.title + " #team"
        try await Self.end(h)

        if isReadBeforeAdd {
            await model.parseNow()
            #expect(model.projectHint?.reason == .noProject, "The form says so")
        }
        #expect(model.projectID == nil)
        #expect(await model.save())

        let id = try #require(model.lastSaved?.task.id)
        let task = try #require(try await h.task(id))
        #expect(task.title == Self.title + " #team")
        #expect(task.projectID == nil)
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        #expect(!h.server.sentOps.contains { $0.value == .string("team") })
    }

    // MARK: Chosen again

    @Test(
        "After the refusal the text goes where the user sends it, once", arguments: Choice.allCases,
        [ProjectID?.none, "garden"])
    func chosenAgain(_ choice: Choice, _ next: ProjectID?) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let model = try await quickAdd(h, isScoped: kind == .sqlite)
            await fill(model, choice, h)
            try await Self.end(h)
            #expect(await model.save() == false)

            // Picked once more in a list that still has it.
            model.projectID = "team"
            #expect(await model.save() == false)
            expectKept(model, choice)
            model.projectID = next

            #expect(model.failure == nil)
            #expect(await model.save())
            let id = try #require(model.lastSaved?.task.id)
            let task = try #require(try await h.task(id))
            #expect(task.title == choice.typed)
            #expect(task.notes == Self.notes)
            #expect(task.projectID == next)
            await h.repository.flush()
            #expect(try await h.outbox().isEmpty)
            #expect(h.server.taskIDs == [task.id.rawValue])
        }
    }

    @Test("Shared again, the project takes the same draft", arguments: Choice.allCases, StoreKind.allCases)
    func sharedAgain(_ choice: Choice, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let model = try await quickAdd(h)
        await fill(model, choice, h)
        try await Self.end(h)
        #expect(await model.save() == false)
        try await Self.shareAgain(h)
        if choice == .section { model.projectID = "team" }

        #expect(await model.save())
        #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "team")
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: Projects this device doesn't have yet

    /// Until the decision of December 2026 it took the task at once.
    @Test(
        "A project only the server knows yet takes the task once it is here and named again, also offline",
        arguments: StoreKind.allCases, [true, false])
    func aheadOfSync(_ kind: StoreKind, isOffline: Bool) async throws {
        let h = try await makeAccount(kind)
        let model = try await quickAdd(h, isScoped: kind == .sqlite)
        let line = Self.title + " #Attic"
        Self.serverReads(line, as: "attic", h)
        model.present(in: .inbox)
        model.title = line
        await model.parseNow()
        #expect(model.projectID == QuickAddModel.untoldProject && !model.isRecognised(.project))
        if isOffline { h.server.update { $0.network = .offline } }
        let before = try await Written(h)

        #expect(await model.save() == false)
        #expect(model.failure == .projectUnavailable && model.title == line && model.isPresented)
        #expect(try await Written(h) == before)
        h.server.update { $0.network = .up }
        Self.writeProject("attic", 3, h)
        try await Self.settle(h)
        try await listProjects(model, h)
        #expect(await model.save() == false, "The sync alone doesn't name it")
        #expect(try await Written(h) == before)
        if isOffline { h.server.update { $0.network = .offline } }
        model.title = Self.title
        model.title = line

        #expect(await model.save())
        let id = try #require(model.lastSaved?.task.id)
        #expect(try await h.task(id)?.projectID == "attic")
        h.server.update { $0.network = .up }
        await h.repository.flush()
        #expect(h.server.entity("task", id.rawValue)?["project_id"] == .string("attic"))
    }

    @Test("Shared again and named by the server before this device has it, the project waits for the sync too")
    func aheadAgain() async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        await fill(model, .words, h)
        try await Self.end(h)
        #expect(await model.save() == false)
        try await listProjects(model, h)
        h.server.update { $0.refuse = { _ in nil } }
        let line = Self.title + " today #team"
        Self.serverReads(line, as: "team", h)

        // The name is typed again, not only what is around it.
        model.title = Self.title
        model.title = line
        await model.parseNow()

        #expect(await model.save() == false)
        #expect(model.failure == .projectUnavailable && model.title == line && model.lastSaved == nil)
        #expect(model.projectID == QuickAddModel.untoldProject)
        try await Self.shareAgain(h)
        try await listProjects(model, h)
        #expect(await model.save() == false, "Nor does the sync alone")
        model.title = Self.title
        model.title = line
        #expect(await model.save())
        #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "team")
    }

    @Test("A project that came with a sync and was taken away again is gone, not one still to come")
    func cameAndWent() async throws {
        let h = try await makeAccount(.sqlite)
        h.server.update { $0.memberships = [] }
        h.server.purge("project", "team")
        try await Self.settle(h)
        let model = try await quickAdd(h, isScoped: true)
        Self.serverReads(Choice.serverWords.typed, as: "team", h)
        model.present(in: .inbox)
        model.title = Choice.serverWords.typed
        await model.parseNow()
        model.attachNotes(QuickAddNotes(Self.notes))
        #expect(model.projectID == QuickAddModel.untoldProject)

        h.server.update { $0.purged = [] }
        try await Self.shareAgain(h)
        try await listProjects(model, h)
        try await Self.end(h)
        let before = try await Written(h)

        #expect(await model.save() == false)
        expectKept(model, .serverWords, naming: QuickAddModel.untoldProject)
        #expect(try await Written(h) == before)
    }

    @Test("The server's answer from before the access ended is not a project still to come")
    func lateAnswer() async throws {
        let h = try await makeAccount(.sqlite)
        let answers = Hold()
        let model = try await quickAdd(h, answers: answers)
        Self.serverReads(Choice.serverWords.typed, as: "team", h)
        model.present(in: .inbox)
        model.title = Choice.serverWords.typed
        model.attachNotes(QuickAddNotes(Self.notes))
        await answers.arm()
        let reading = Task { await model.parseNow() }
        try await answers.reached()
        try await Self.end(h)
        try await listProjects(model, h)
        await answers.release()
        await reading.value
        let before = try await Written(h)

        #expect(await model.save() == false)
        expectKept(model, .serverWords)
        #expect(try await Written(h) == before)
    }

    // MARK: An encrypted session

    #if canImport(CryptoKit)
    /// Agrees to everything, after `event`.
    private actor Asked: SharedDisclosureConfirming {
        private(set) var count = 0
        private var event: (@Sendable () async throws -> Void)?

        func duringNext(_ event: @escaping @Sendable () async throws -> Void) { self.event = event }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            count += 1
            if let event {
                self.event = nil
                do { try await event() } catch { Issue.record(error) }
            }
            return true
        }
    }

    @Test(
        "An encrypted session asks nobody about the project, and queues nothing that is never sent",
        arguments: [Choice.opened, .words], [false, true])
    func encryptedSession(_ choice: Choice, isAsking: Bool) async throws {
        let h = try await makeAccount(.sqlite)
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
        let model = try await quickAdd(h, repository: repository)
        await fill(model, choice, h)
        let end: @Sendable () async throws -> Void = { try await Self.end(h, hearing: repository) }
        if isAsking { await asked.duringNext(end) } else { try await end() }

        #expect(await model.save() == false)

        expectKept(model, choice)
        #expect(await asked.count == (isAsking ? 1 : 0))
        #expect(try await Written(h).tasks.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.taskIDs.isEmpty)
    }
    #endif

    // MARK: Nothing changes for others

    @Test("A member, and another account with the same project, save as ever, also offline", arguments: Choice.allCases)
    func unaffected(_ choice: Choice) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let other = try await makeAccount(kind)
            let model = try await quickAdd(other, isScoped: kind == .sqlite)
            await fill(model, choice, other)
            try await Self.end(h)
            other.server.update { $0.network = .offline }
            await other.repository.refresh()

            #expect(await model.save())

            let id = try #require(model.lastSaved?.task.id)
            #expect(try await other.task(id)?.projectID == "team")
            #expect(try await h.task(id) == nil)
        }
    }

    // MARK: - Ramble

    /// Two tasks: one for `team`, picked by hand, and one for the Inbox.
    private func ramble(_ repository: any Repository) async throws -> (RambleModel, TaskID) {
        let undo = UndoCoordinator(repository: repository, now: { Fixtures.referenceDate })
        let model = RambleModel(
            speech: .unavailable, proposer: .linesOnly, repository: repository, undo: undo,
            now: { Fixtures.referenceDate }, calendars: .fixed(Fixtures.referenceCalendar),
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
        model.typeInstead()
        model.transcript = Self.title + "\nBuy milk"
        await model.propose()?.value
        let id = try #require(model.proposals.first?.id)
        model.setProject("team", of: id)
        #expect(model.canSave)
        return (model, id)
    }

    @Test(
        "An open Ramble writes nothing for the project until the user chooses again", arguments: StoreKind.allCases,
        Loss.allCases)
    func openRamble(_ kind: StoreKind, _ loss: Loss) async throws {
        let h = try await makeAccount(kind)
        let (model, id) = try await ramble(kind == .sqlite ? Self.scoped(h.repository) : h.repository)
        try await Self.end(h, loss)
        let before = try await Written(h)

        #expect(await model.save() == false)

        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(model.proposals.map(\.title) == [Self.title, "Buy milk"])
        #expect(model.proposals.first?.projectID == "team")
        #expect(try await Written(h) == before)

        model.setProject("garden", of: id)
        #expect(await model.save())
        #expect(try await h.task(id)?.projectID == "garden")
    }

    @Test(
        "Access that ends right before the write keeps Ramble's task out too",
        arguments: StoreKind.allCases, Loss.allCases)
    func rambleBeforeWrite(_ kind: StoreKind, _ loss: Loss) async throws {
        let h = try await makeAccount(kind)
        let held = HeldStore(h.store)
        let repository = h.repository(store: held)
        let (model, id) = try await ramble(kind == .sqlite ? Self.scoped(repository) : repository)
        await held.hold.arm()
        let saving = Task { await model.save() }
        try await held.hold.reached()
        try await Self.end(h, loss)
        await held.hold.release()

        #expect(await saving.value == false)

        #expect(try await h.task(id) == nil)
        #expect(model.proposals.map(\.id) == [id], "The Inbox task was stored")
        #expect(model.problem == .notStored(saved: 1, failed: 1))
        #expect(await model.save() == false)
        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(try await h.task(id) == nil)
        model.setProject(nil, of: id)
        #expect(await model.save())
        #expect(try await h.task(id)?.projectID == nil)
    }
}
