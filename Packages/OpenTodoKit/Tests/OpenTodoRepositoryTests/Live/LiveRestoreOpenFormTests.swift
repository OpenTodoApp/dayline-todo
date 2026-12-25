import Foundation
import Observation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a Quick Add or Ramble form that was open before a server restore. Its text was
/// written for a project of the account's own. When that is kept aside and another owner's
/// project has its ID, or nothing has, the text goes nowhere until the user chooses again.
/// Synthetic data only.
@Suite("Open Quick Add and Ramble forms after a server restore", .serialized, .timeLimit(.minutes(2)))
@MainActor
struct LiveRestoreOpenFormTests {
    static let title = "Call the notary"
    static let notes = "Synthetic private notes"

    // MARK: - The account

    /// The shared project `reno` of `owner` with the section `walls`, and the account's personal
    /// project `garden`.
    func makeAccount(_ kind: StoreKind, owner: String = "u-me") async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update {
            $0.memberships = [Self.membership(owner: owner)]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        for (index, project) in ["reno", "garden"].enumerated() {
            h.server.write("project", project, "name", .string(project), ts: 2)
            h.server.write("project", project, "position", .number(Double(index + 1)), ts: 2)
        }
        Self.writeSection(h)
        await h.repository.refresh()
        #expect(try await h.store.read { try $0.section("walls") }?.projectID == "reno")
        // A reopened form can also learn the account from the database.
        try await h.store.write { try $0.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key) }
        return h
    }

    /// The hold must stop the form's write. Two team reads (proposing and saving in Ramble)
    /// can overlap while the first is still resolving the stored ID. A lookup on the server
    /// could then write the ID through the hold before the task reaches it.
    func heldSession(_ h: Harness, _ held: HeldStore) -> LiveRepository {
        LiveRepository(
            store: held, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me")
    }

    static func writeSection(_ h: Harness) {
        h.server.write("section", "walls", "name", .string("Walls"), ts: 2)
        h.server.write("section", "walls", "project_id", .string("reno"), ts: 2)
        h.server.write("section", "walls", "position", .number(1), ts: 2)
    }

    static func membership(owner: String) -> JSONValue {
        .object([
            "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "admin"),
            "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                .object(["userId": .string("u-other"), "name": .string("Alex"), "role": .string("admin")]),
            ]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    /// What has the ID after the restore.
    enum After: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Another owner's project, with the same name and section.
        case theirs
        case nothing
        var testDescription: String { rawValue }
    }

    /// The server comes back from a backup without `reno`, and nothing proves whose it was. Then
    /// it can list another owner's project with the ID.
    static func restoreServer(
        _ h: Harness, _ after: After, name: String = "reno", hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectHistory["reno"] = history(creation: "created-again")
        }
        try await settle(h, repository)
        #expect(try await h.store.read { try $0.project("reno") } == nil)
        guard after == .theirs else { return }
        h.server.update { $0.memberships = [membership(owner: "u-other")] }
        h.server.write("project", "reno", "name", .string(name), ts: 2)
        h.server.write("project", "reno", "position", .number(1), ts: 2)
        writeSection(h)
        try await settle(h, repository)
        #expect(try await h.store.read { try $0.project("reno") } != nil)
    }

    static func settle(_ h: Harness, _ repository: LiveRepository? = nil) async throws {
        let repository = repository ?? h.repository
        await repository.refresh()
        await repository.flush()
        await repository.refresh()
        #expect(try await h.outbox().isEmpty)
        h.clock.advance(by: 5)
    }

    /// The open tasks, what waits to be sent and how much was sent.
    struct Written: Equatable {
        var tasks: [TaskItem]
        var outbox: [PendingOp]
        var sent: Int

        init(_ h: Harness) async throws {
            var found = try await h.store.inboxSnapshot()
            for project: ProjectID in ["reno", "garden"] { found += try await h.store.projectSnapshot(project) }
            tasks = found.sorted { $0.title < $1.title }
            outbox = try await h.outbox()
            sent = h.server.sentOps.count
        }
    }

    // MARK: - Quick Add

    /// How the draft got the project.
    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case opened, section, picked, words
        var testDescription: String { rawValue }
    }

    /// The account's repository as the windows see it.
    static func scoped(_ repository: any Repository) -> any Repository {
        WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore()))
    }

    /// - Parameter isScoped: as the windows see the account.
    func quickAdd(
        _ h: Harness, repository: (any Repository)? = nil, isScoped: Bool = false,
        store: any QuickAddDraftStore = InMemoryQuickAddDraftStore()
    ) async throws -> QuickAddModel {
        var repository = repository ?? h.repository
        if isScoped { repository = Self.scoped(repository) }
        let model = QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store,
            parsing: LocalQuickAddParser(
                repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }),
            // A line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        try await hear(model, h)
        return model
    }

    /// Waits until the form knows the projects and what a restore keeps aside.
    func hear(_ model: QuickAddModel, _ h: Harness) async throws {
        model.projects.apply(try await h.repository.currentProjects())
        let mark = try await h.repository.restoreMark()
        for await known in Observations({ @MainActor in model.restoreMark }) where known == mark { return }
    }

    func choose(_ choice: Choice, in model: QuickAddModel, title: String = title) async {
        switch choice {
        case .opened:
            model.present(in: .project("reno"))
            model.title = title
        case .section:
            model.presentInline(
                in: "reno", section: ProjectSection(id: "walls", name: "Walls", projectID: "reno", position: 1))
            model.title = title
        case .picked:
            model.present(in: .inbox)
            model.title = title
            model.projectID = "reno"
        case .words:
            model.present(in: .inbox)
            model.title = title + " #reno"
            await model.parseNow()
        }
        #expect(model.projectID == "reno")
        #expect(model.projectName == "reno")
    }

    /// Types the private text for the account's own `reno`.
    func fill(_ model: QuickAddModel, _ choice: Choice) async {
        await choose(choice, in: model)
        model.attachNotes(QuickAddNotes(Self.notes))
    }

    func expectKept(_ model: QuickAddModel, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(model.failure?.needsAnotherTarget == true, sourceLocation: sourceLocation)
        #expect(model.savedTitle == Self.title, sourceLocation: sourceLocation)
        #expect(model.projectID == "reno", "It is not sent elsewhere either", sourceLocation: sourceLocation)
        #expect(model.isPresented, sourceLocation: sourceLocation)
    }

    @Test(
        "An open Quick Add writes nothing after the restore, however often Add is pressed",
        arguments: Choice.allCases, After.allCases)
    func openQuickAdd(_ choice: Choice, _ after: After) async throws {
        for (kind, isScoped) in [(StoreKind.inMemory, false), (.sqlite, false), (.sqlite, true)] {
            let h = try await makeAccount(kind)
            let model = try await quickAdd(h, isScoped: isScoped)
            await fill(model, choice)
            try await Self.restoreServer(h, after)
            let before = try await Written(h)

            for _ in 1...2 {
                #expect(await model.save() == false)
                expectKept(model)
                #expect(model.attachedNotes == QuickAddNotes(Self.notes))
                try await hear(model, h)
                #expect(model.projectName == nil, "The other project is not named as the target")
                #expect(!model.isRecognised(.project))
            }

            #expect(try await Written(h) == before)
            await h.repository.flush()
            #expect(h.server.sentOps.count == before.sent)
        }
    }

    @Test(
        "A Quick Add draft from before the restore writes nothing after a relaunch",
        arguments: Choice.allCases, After.allCases)
    func restoredDraft(_ choice: Choice, _ after: After) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            await fill(try await quickAdd(h, store: FileQuickAddDraftStore(url: url)), choice)
            try await Self.restoreServer(h, after)
            let before = try await Written(h)

            let model = try await quickAdd(h, store: FileQuickAddDraftStore(url: url))
            #expect(model.presentRestoredDraft())
            await model.parseNow()
            #expect(await model.save() == false)

            expectKept(model)
            #expect(FileQuickAddDraftStore(url: url).load()?.savedTitle == Self.title)
            #expect(try await Written(h) == before)
        }
    }

    @Test("A stored draft that doesn't say when its project was chosen is from before the restore")
    func draftOfEarlierVersion() async throws {
        let h = try await makeAccount(.sqlite)
        let filled = try await quickAdd(h)
        await fill(filled, .picked)
        var fields = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(filled.draft)) as? [String: Any])
        #expect(fields.removeValue(forKey: "projectMark") != nil)
        fields["initialProjectMark"] = nil
        let draft = try JSONDecoder().decode(
            QuickAddDraft.self, from: JSONSerialization.data(withJSONObject: fields))
        try await Self.restoreServer(h, .theirs)
        let before = try await Written(h)

        let model = try await quickAdd(h, store: InMemoryQuickAddDraftStore(draft: draft))
        #expect(model.presentRestoredDraft())
        #expect(await model.save() == false)

        expectKept(model)
        #expect(try await Written(h) == before)
    }

    @Test("A restore right before the write keeps the draft out too", arguments: Choice.allCases, After.allCases)
    func quickAddBeforeWrite(_ choice: Choice, _ after: After) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let held = HeldStore(h.store)
            let model = try await quickAdd(h, repository: heldSession(h, held))
            await fill(model, choice)
            await held.hold.arm()
            let saving = Task { await model.save() }
            try await held.hold.reached()
            try await Self.restoreServer(h, after)
            let before = try await Written(h)
            await held.hold.release()

            #expect(await saving.value == false)

            expectKept(model)
            #expect(try await Written(h) == before)
        }
    }

    @Test("Typing on in a line that names the project does not send it to the Inbox")
    func typedOn() async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        await fill(model, .words)
        try await Self.restoreServer(h, .theirs, name: "Their project")
        try await hear(model, h)

        model.title += " today"
        await model.parseNow()

        #expect(model.projectID == "reno")
        #expect(model.projectName == nil)
        let before = try await Written(h)
        #expect(await model.save() == false)
        expectKept(model)
        #expect(try await Written(h) == before)
    }

    @Test("Words typed before the restore and read after it name the account's own project")
    func readLater() async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        model.present(in: .inbox)
        model.title = Self.title + " #reno"
        try await Self.restoreServer(h, .theirs)
        let before = try await Written(h)

        #expect(await model.save() == false)

        expectKept(model)
        #expect(try await Written(h) == before)
    }

    // MARK: Chosen again

    /// Where the user sends the text after the refusal.
    enum Next: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case theirs, inbox, garden
        var testDescription: String { rawValue }
        var project: ProjectID? {
            switch self {
            case .theirs: "reno"
            case .inbox: nil
            case .garden: "garden"
            }
        }
    }

    @Test(
        "After the refusal the text goes where the user sends it, the other owner's project included",
        arguments: Choice.allCases, Next.allCases)
    func chosenAgain(_ choice: Choice, _ next: Next) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let model = try await quickAdd(h, isScoped: kind == .sqlite)
            await fill(model, choice)
            try await Self.restoreServer(h, .theirs)
            #expect(await model.save() == false)
            try await hear(model, h)

            model.projectID = next.project

            #expect(model.failure == nil)
            #expect(model.projectName == next.project?.rawValue)
            #expect(await model.save())
            let id = try #require(model.lastSaved?.task.id)
            let task = try #require(try await h.task(id))
            #expect(task.title.hasPrefix(Self.title))
            #expect(task.notes == Self.notes)
            #expect(task.projectID == next.project)
            await h.repository.flush()
            #expect(try await h.outbox().isEmpty)
            #expect(h.server.entity("task", id.rawValue)?["title"] == .string(task.title))
        }
    }

    @Test("A form opened in the other owner's project saves there", arguments: Choice.allCases, StoreKind.allCases)
    func openedAfterwards(_ choice: Choice, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let model = try await quickAdd(h)
        // Left empty before the restore, in the same place.
        model.present(in: .project("reno"))
        model.cancel()
        try await Self.restoreServer(h, .theirs)
        try await hear(model, h)

        for title in ["Buy paint", "Buy brushes"] {
            await choose(choice, in: model, title: title)
            #expect(await model.save())
            #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "reno")
        }
    }

    @Test("The project's name typed again after the refusal means the other project")
    func wordsTypedAgain() async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        await fill(model, .words)
        try await Self.restoreServer(h, .theirs)
        #expect(await model.save() == false)
        try await hear(model, h)

        model.title = Self.title
        await model.parseNow()
        #expect(model.projectID == nil)
        model.title += " #reno"
        await model.parseNow()

        #expect(await model.save())
        #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "reno")
    }

    // MARK: Failed attempts

    @Test("A save that failed before the restore is not repeated in the other project", arguments: Next.allCases)
    func failedBefore(_ next: Next) async throws {
        let h = try await makeAccount(.sqlite)
        let held = HeldStore(h.store)
        let model = try await quickAdd(h, repository: heldSession(h, held))
        await fill(model, .opened)
        await held.hold.arm()
        let saving = Task { await model.save() }
        try await held.hold.reached()
        await held.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
        #expect(await saving.value == false)
        #expect(model.failure?.needsAnotherTarget == false)
        try await Self.restoreServer(h, .theirs)
        let before = try await Written(h)

        #expect(await model.save() == false)
        expectKept(model)
        #expect(try await Written(h) == before)

        try await hear(model, h)
        model.projectID = next.project
        #expect(await model.save())
        #expect(try await Written(h).tasks.map(\.title) == [Self.title])
    }

    @Test(
        "A draft whose task was stored before the restore never reuses its ID in the other project",
        arguments: StoreKind.allCases, [true, false])
    func storedBefore(_ kind: StoreKind, wasSent: Bool) async throws {
        let h = try await makeAccount(kind)
        let first = try await quickAdd(h)
        await fill(first, .opened)
        var draft = first.draft
        if wasSent { draft.sent = draft }
        #expect(await first.save())
        await h.repository.flush()
        try await Self.restoreServer(h, .theirs)
        #expect(try await h.task(draft.taskID) == nil, "It is kept aside with its project")
        #expect(try await !h.repository.withheldKeys(of: draft.taskID).isEmpty)
        let before = try await Written(h)

        let model = try await quickAdd(h, repository: h.repository(), store: InMemoryQuickAddDraftStore(draft: draft))
        await model.waitUntilReady()
        // Sent just so, it is known as saved: its text is with the account's own project.
        #expect(model.isEdited == !wasSent)
        if !wasSent {
            #expect(model.presentRestoredDraft())
            #expect(await model.save() == false)
            expectKept(model)
            #expect(try await Written(h) == before)
            model.projectID = "reno"
            #expect(await model.save())
            #expect(model.lastSaved?.task.id != draft.taskID)
        }
        #expect(try await h.task(draft.taskID) == nil)
        #expect(h.server.entity("task", draft.taskID.rawValue) == nil)
    }

    // MARK: An encrypted session

    #if canImport(CryptoKit)
    /// Agrees to everything, after `event`.
    actor Asked: SharedDisclosureConfirming {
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
        "An encrypted session shows nobody the draft for the other project, and an earlier answer is not for it",
        arguments: After.allCases, [false, true])
    func encryptedSession(_ after: After, isAsking: Bool) async throws {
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
        await fill(model, .opened)
        let restore: @Sendable () async throws -> Void = {
            try await Self.restoreServer(h, after, hearing: repository)
        }
        if isAsking { await asked.duringNext(restore) } else { try await restore() }

        #expect(await model.save() == false)

        expectKept(model)
        #expect(await asked.count == (isAsking ? 1 : 0))
        #expect(try await Written(h).tasks.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.taskIDs.isEmpty)

        guard after == .theirs else { return }
        try await hear(model, h)
        model.projectID = "reno"
        #expect(await model.save())
        #expect(await asked.count == (isAsking ? 2 : 1), "The other project is asked about by itself")
    }
    #endif

    // MARK: Nothing changes without such a restore

    @Test("Confirmed as the account's own, the project takes the draft again", arguments: Choice.allCases)
    func confirmedAgain(_ choice: Choice) async throws {
        let h = try await makeAccount(.sqlite)
        let model = try await quickAdd(h)
        await fill(model, choice)
        try await Self.restoreServer(h, .nothing)
        #expect(await model.save() == false)
        h.server.update { $0.memberships = [Self.membership(owner: "u-me")] }
        try await Self.settle(h)
        try await hear(model, h)

        #expect(model.projectName == "reno")
        #expect(await model.save())
        #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "reno")
    }

    @Test("Offline, for another project and in another account Quick Add saves as ever", arguments: StoreKind.allCases)
    func unaffected(_ kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let other = try await makeAccount(kind)
        let offline = try await quickAdd(other)
        await fill(offline, .opened)
        let garden = try await quickAdd(h)
        garden.present(in: .project("garden"))
        garden.title = Self.title
        try await Self.restoreServer(h, .theirs)
        other.server.update { $0.network = .offline }
        await other.repository.refresh()

        #expect(await garden.save())
        #expect(await offline.save())

        #expect(try await h.task(try #require(garden.lastSaved?.task.id))?.projectID == "garden")
        #expect(try await other.task(try #require(offline.lastSaved?.task.id))?.projectID == "reno")
    }

    // MARK: - Ramble

    func ramble(_ h: Harness, repository: (any Repository)? = nil) -> RambleModel {
        let repository = repository ?? h.repository
        let undo = UndoCoordinator(repository: repository, now: { Fixtures.referenceDate })
        return RambleModel(
            speech: .unavailable, proposer: .linesOnly, repository: repository, undo: undo,
            now: { Fixtures.referenceDate }, calendars: .fixed(Fixtures.referenceCalendar),
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
    }

    /// Two tasks: one for `reno`, picked by hand, and one for the Inbox.
    func fill(_ model: RambleModel) async throws -> TaskID {
        model.typeInstead()
        model.transcript = Self.title + "\nBuy milk"
        await model.propose()?.value
        let id = try #require(model.proposals.first?.id)
        model.setProject("reno", of: id)
        #expect(model.canSave)
        return id
    }

    @Test(
        "An open Ramble writes nothing for the project after the restore, until the user chooses again",
        arguments: StoreKind.allCases, After.allCases)
    func openRamble(_ kind: StoreKind, _ after: After) async throws {
        let h = try await makeAccount(kind)
        let model = ramble(h, repository: kind == .sqlite ? Self.scoped(h.repository) : nil)
        let id = try await fill(model)
        try await Self.restoreServer(h, after)
        let before = try await Written(h)

        #expect(await model.save() == false)

        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(!model.canSave)
        #expect(model.proposals.map(\.title) == [Self.title, "Buy milk"])
        #expect(model.proposals.first?.projectID == "reno")
        #expect(try await Written(h) == before)

        model.setProject(after == .theirs ? "reno" : nil, of: id)
        #expect(model.issues.isEmpty)
        #expect(await model.save())
        #expect(try await h.task(id)?.projectID == (after == .theirs ? "reno" : nil))
        #expect(try await Written(h).tasks.map(\.title) == ["Buy milk", Self.title])
    }

    /// The review doesn't follow the projects, so a menu that is open over the restore keeps its entries. As
    /// `RambleReview`, a choice in it passes on only the project's ID.
    @Test(
        "A project chosen in Ramble's menu that was open over the restore isn't the next owner's",
        arguments: StoreKind.allCases, LiveRestoreShownTargetTests.Start.allCases)
    func rambleMenuOpen(_ kind: StoreKind, _ start: LiveRestoreShownTargetTests.Start) async throws {
        let h = try await LiveRestoreListMoveTests.makeAccount(kind, owner: start.owner)
        let model = ramble(h, repository: Self.scoped(h.repository))
        model.typeInstead()
        model.transcript = Self.title
        await model.propose()?.value
        let id = try #require(model.proposals.first?.id)
        #expect(model.proposals.first?.projectID == nil)
        let menu = model.targets
        let entry = try #require(menu.first { $0.name == "Reno" })
        try await start.takeOver(h)
        #expect(model.targets == menu, "The open menu stays as it was")
        let before = try await LiveRestoreOpenDetailTests.Written(h)

        model.setProject(entry.id, of: id)

        #expect(await model.save() == false)
        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(!model.canSave)
        #expect(model.proposals.map(\.title) == [Self.title])
        #expect(try await LiveRestoreOpenDetailTests.Written(h) == before)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent)
        #expect(!LiveRestoreListMoveTests.titlesOnServer(h).contains(Self.title))

        // The menu opened again has the next owner's, which looks the same. Now that one is meant.
        #expect(model.targets == menu)
        model.setProject(entry.id, of: id)
        #expect(model.issues.isEmpty)
        #expect(await model.save())
        try await LiveRestoreOpenDetailTests.settle(h)
        #expect(try await h.task(id)?.projectID == "reno")
        #expect(LiveRestoreListMoveTests.titlesOnServer(h).filter { $0 == Self.title }.count == 1)
    }

    @Test("A restore right before the write keeps Ramble's task out too", arguments: StoreKind.allCases, After.allCases)
    func rambleBeforeWrite(_ kind: StoreKind, _ after: After) async throws {
        let h = try await makeAccount(kind)
        try await saveRambleAcrossRestore(h) { try await Self.restoreServer(h, after) }
    }

    /// The project task must still be waiting for its first write when the restore starts.
    func saveRambleAcrossRestore(_ h: Harness, restore: () async throws -> Void) async throws {
        let held = HeldStore(h.store)
        let model = ramble(h, repository: heldSession(h, held))
        let id = try await fill(model)
        await held.hold.arm()
        let saving = Task { await model.save() }
        do {
            try await held.hold.reached()
            #expect(model.stage == .saving)
            #expect(try await h.task(id) == nil)
            try await restore()
        } catch {
            await held.hold.release(failing: error)
            _ = await saving.value
            throw error
        }
        await held.hold.release()

        #expect(await saving.value == false)

        #expect(try await h.task(id) == nil)
        #expect(model.proposals.map(\.id) == [id], "The Inbox task was stored")
        #expect(model.problem == .notStored(saved: 1, failed: 1))
        #expect(await model.save() == false)
        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(try await h.task(id) == nil)

        // A restore could have removed a local row. Check both the queue and what actually went out.
        let inbox = try await h.store.inboxSnapshot()
        #expect(inbox.map(\.title) == ["Buy milk"])
        #expect(try await h.outbox().allSatisfy { $0.entity.id != id.rawValue })
        await h.repository.flush()
        #expect(h.server.sentOps.allSatisfy { $0.entityId != id.rawValue })
        #expect(h.server.taskIDs == Set(inbox.map(\.id.rawValue)))
        #expect(h.server.task(id) == nil)
    }
}
