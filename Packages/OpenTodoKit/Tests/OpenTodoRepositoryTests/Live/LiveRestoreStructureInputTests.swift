import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the user has Edit Project, New Sub-project, New Section or Rename Section open, and a server
/// restore puts another owner's project under the same ID, with the same values. What was entered for
/// the earlier one is not written into that one, and an encrypted account isn't asked about it. What the
/// user enters after that is stored as ever. Synthetic data only.
@Suite("A name entered for a project before a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreStructureInputTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Start = LiveRestoreShownTargetTests.Start

    // MARK: - The window

    /// The projects of a window, and what changes them. Nothing else runs, so the first write on a held
    /// store is the change.
    @MainActor
    private final class Window {
        let lists: TaskLists
        private let repository: LiveRepository
        private var run: Task<Void, Never>?

        init(_ repository: LiveRepository) async throws {
            self.repository = repository
            lists = TaskLists(
                repository: WorkspaceScopedRepository(
                    base: repository,
                    selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore())),
                toastDuration: .seconds(60), now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
            try await uncover()
        }

        /// The window lists what is stored now, and has heard of every restore.
        func showsStored() async throws {
            let mark = try await repository.restoreMark()
            let projects = Set(try await repository.currentProjects().map(\.id))
            let isShown = await Account.eventually {
                self.lists.projects.hasLoaded && self.lists.projects.mark == mark
                    && Set(self.lists.projects.projects.map(\.id)) == projects
            }
            try #require(isShown)
        }

        /// The window hears of nothing any more.
        func cover() async {
            run?.cancel()
            await run?.value
        }

        func uncover() async throws {
            run = Task { [lists] in await lists.projects.run() }
            try await showsStored()
        }

        func close() { run?.cancel() }
    }

    // MARK: - What the user enters

    enum Input: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Edit Project: another name, or only another colour.
        case name, color
        case subproject
        /// New Section and Rename Section.
        case section, sectionName
        var testDescription: String { rawValue }

        /// Those that an encrypted account is asked about. It can't add to a shared project otherwise.
        static let confirmed: [Input] = [.name, .color, .section, .sectionName]
        /// Those that need nothing but the project.
        static let anywhere: [Input] = [.name, .color, .subproject, .section]
    }

    /// An editor as it opened: what was on screen, and what the user enters there.
    @MainActor
    private struct Entered {
        static let text = "Cellar and attic"
        static let color = "#22c55e"

        let input: Input
        let lists: TaskLists
        let project: Project
        let section: ProjectSection?
        let shown: ShownProject

        /// The editor opens for the project that the window lists now.
        init(_ input: Input, in window: Window, _ h: Harness, for id: ProjectID = "reno") async throws {
            self.init(
                input, in: window, for: try #require(window.lists.projects.project(id)),
                section: try await h.store.sectionsSnapshot(id).first)
        }

        /// The editor opens now, for a project that was on screen before.
        init(_ input: Input, in window: Window, for project: Project, section: ProjectSection?) {
            self.input = input
            lists = window.lists
            self.project = project
            self.section = section
            shown = window.lists.structure.shown(project.id)
        }

        /// Save, as often as the user taps it.
        func save() async -> StructureFailure? {
            let structure = lists.structure
            switch input {
            case .name:
                return await structure.editProject(project, name: Self.text, color: project.color, enteredFor: shown)
            case .color:
                return await structure.editProject(project, name: project.name, color: Self.color, enteredFor: shown)
            case .subproject:
                return await structure.createProject(
                    name: Self.text, color: Self.color, parentID: project.id, id: "sub", enteredFor: shown)
            case .section:
                return await structure.createSection(in: project.id, name: Self.text, id: "new", enteredFor: shown)
            case .sectionName:
                guard let section else { return .notFound }
                return await structure.renameSection(section, to: Self.text, enteredFor: shown)
            }
        }

        func isOnServer(_ h: Harness) -> Bool {
            let id = project.id.rawValue
            func value(_ kind: String, _ id: String, _ field: String) -> JSONValue? {
                h.server.entity(kind, id)?[field]
            }
            switch input {
            case .name: return value("project", id, "name") == .string(Self.text)
            case .color: return value("project", id, "color") == .string(Self.color)
            case .subproject:
                return value("project", "sub", "name") == .string(Self.text)
                    && value("project", "sub", "parent_id") == .string(id)
            case .section:
                return value("section", "new", "name") == .string(Self.text)
                    && value("section", "new", "project_id") == .string(id)
            case .sectionName: return value("section", "walls", "name") == .string(Self.text)
            }
        }
    }

    // MARK: - The account

    /// ``LiveRestoreOpenDetailTests/makeAccount(_:owner:)`` with the section `walls` in `reno`.
    /// - Parameter owner: whose `reno` is.
    private static func makeAccount(_ kind: StoreKind, owner: String) async throws -> Harness {
        let h = try await Account.makeAccount(kind, owner: owner)
        writeWalls(h)
        try await Account.settle(h)
        try #require(try await h.store.sectionsSnapshot("reno").map(\.id) == ["walls"])
        return h
    }

    private static func writeWalls(_ h: Harness) {
        h.server.write("section", "walls", "name", .string("Walls"), ts: 2)
        h.server.write("section", "walls", "project_id", .string("reno"), ts: 2)
        h.server.write("section", "walls", "position", .number(1), ts: 2)
    }

    /// The server is restored, and `owner` has the ID of the project after that, with the same values.
    /// - Parameter repository: the one that syncs, for an encrypted session.
    private static func takeOver(
        _ h: Harness, _ start: Start, by owner: String = "u-other", hearing repository: LiveRepository? = nil
    ) async throws {
        switch start {
        case .memberFirstAnswer, .ownFirstAnswer: h.server.restoreEmptyBackup(generation: "generation-2")
        case .memberAfterGap, .ownAfterGap: try await Account.loseProject(h, hearing: repository)
        }
        try await list(h, by: owner, hearing: repository)
    }

    /// The server lists the project as `owner`'s, with the values it had.
    private static func list(
        _ h: Harness, by owner: String = "u-other", hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.update { $0.memberships = [Account.membership(owner: owner)] }
        Account.writeReno(h)
        writeWalls(h)
        try await Account.settle(h, repository)
        try #require(try await h.store.projectsSnapshot().contains { $0.id == "reno" && $0.name == "Reno" })
        try #require(try await h.store.sectionsSnapshot("reno").map(\.name) == ["Walls"])
    }

    /// Everything a change here could write, and how much was sent.
    private struct Stored: Equatable {
        var projects: [Project]
        var sections: [ProjectSection]
        var outbox: [PendingOp]
        var sent: Int

        init(_ h: Harness) async throws {
            projects = try await h.store.projectsSnapshot()
            sections = try await h.store.sectionsSnapshot("reno") + h.store.sectionsSnapshot("garden")
            outbox = try await h.outbox()
            sent = h.server.sentOps.count
        }
    }

    /// Saves `entered` on `held`, and `meanwhile` right before it is written.
    /// - Parameter failure: why the write fails then.
    private func save(
        _ entered: Entered, on held: HeldStore, failing failure: AppError? = nil,
        meanwhile: () async throws -> Void = {}
    ) async throws -> StructureFailure? {
        await held.hold.arm()
        let saving = Task { await entered.save() }
        try await held.hold.reached()
        try await meanwhile()
        await held.hold.release(failing: failure)
        return await saving.value
    }

    /// The user is told, nothing changed since `before`, and the server gets nothing.
    private func expectRefused(
        _ failure: StructureFailure?, _ h: Harness, since before: Stored, _ window: Window, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(failure == .changed, note, sourceLocation: sourceLocation)
        #expect(try await Stored(h) == before, note, sourceLocation: sourceLocation)
        #expect(window.lists.undo.latestUndo == nil, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
    }

    /// Saving it is stored, can be undone, and reaches the server.
    private func expectStored(
        _ entered: Entered, _ h: Harness, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(await entered.save() == nil, note, sourceLocation: sourceLocation)
        #expect(entered.lists.undo.latestUndo != nil, note, sourceLocation: sourceLocation)
        try await Account.settle(h)
        #expect(entered.isOnServer(h), note, sourceLocation: sourceLocation)
    }

    // MARK: - Entered before, saved after

    @Test(
        "What was entered before the restore isn't written into the next owner's project",
        arguments: Input.allCases, Start.allCases)
    func enteredBefore(_ input: Input, _ start: Start) async throws {
        for (kind, isHeard) in [(StoreKind.inMemory, true), (.sqlite, true), (.sqlite, false)] {
            let note: Comment = "\(kind), heard: \(isHeard)"
            let h = try await Self.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let entered = try await Entered(input, in: window, h)
            if !isHeard { await window.cover() }
            try await Self.takeOver(h, start)
            if isHeard { try await window.showsStored() }
            let before = try await Stored(h)

            try await expectRefused(await entered.save(), h, since: before, window, note)
            // Save in the sheet that is still open.
            try await expectRefused(await entered.save(), h, since: before, window, note)

            if !isHeard { try await window.uncover() }
            try await expectStored(try await Entered(input, in: window, h), h, note)
        }
    }

    @Test(
        "The next owner's project that gets the ID right before the write stays as it is",
        arguments: Input.allCases, Start.allCases)
    func beforeWrite(_ input: Input, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Self.makeAccount(kind, owner: start.owner)
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let entered = try await Entered(input, in: window, h)
            var before = try await Stored(h)

            let failure = try await save(entered, on: held) {
                try await Self.takeOver(h, start)
                before = try await Stored(h)
            }

            try await expectRefused(failure, h, since: before, window, note)
            try await window.showsStored()
            try await expectStored(try await Entered(input, in: window, h), h, note)
        }
    }

    /// There is no Retry for these. The sheet stays open, and the user taps Save again.
    @Test(
        "Saving again after a failed write doesn't reach the next owner's project",
        arguments: Input.allCases, Start.allCases)
    func savedAgain(_ input: Input, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        #expect(try await save(entered, on: held, failing: .offline) == .notSaved)

        try await Self.takeOver(h, start)
        try await window.showsStored()
        let before = try await Stored(h)
        try await expectRefused(await entered.save(), h, since: before, window)
    }

    @Test(
        "What is saved while the project is gone fails, and doesn't wait for the next owner",
        arguments: [Input.name, .color, .section, .sectionName], ["u-first", "u-me"])
    func savedInTheGap(_ input: Input, owner: String) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        try await Account.loseProject(h)
        try await window.showsStored()
        let gone = try await Stored(h)
        #expect(await entered.save() == .notFound)
        #expect(try await Stored(h) == gone)

        try await Self.list(h)
        try await window.showsStored()
        let before = try await Stored(h)
        try await expectRefused(await entered.save(), h, since: before, window)
        try await expectStored(try await Entered(input, in: window, h), h)
    }

    @Test("A sub-project saved while its parent is gone isn't the next owner's", arguments: ["u-first", "u-me"])
    func subprojectInTheGap(owner: String) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let entered = try await Entered(.subproject, in: window, h)
        try await Account.loseProject(h)
        try await window.showsStored()
        _ = await entered.save()

        try await Self.list(h)
        #expect(try await h.store.projectsSnapshot().allSatisfy { $0.parentID != "reno" })
        #expect(h.server.entity("project", "sub")?["parent_id"] != .string("reno"))
    }

    /// A menu that was open when the project went still opens the editor.
    @Test(
        "What is entered while the project is gone isn't for the next owner's either",
        arguments: Input.allCases, ["u-first", "u-me"])
    func enteredInTheGap(_ input: Input, owner: String) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let earlier = try await Entered(input, in: window, h)
        try await Account.loseProject(h)
        try await window.showsStored()
        let entered = Entered(input, in: window, for: earlier.project, section: earlier.section)

        try await Self.list(h)
        try await window.showsStored()
        let before = try await Stored(h)
        try await expectRefused(await entered.save(), h, since: before, window)
    }

    @Test(
        "A new section's name is for the project it was begun for, until the field is cleared",
        arguments: Start.allCases)
    func typedInField(_ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let structure = window.lists.structure
        var field = NewSectionInput()
        field.enter("Cellar", for: structure.shown("reno"))
        try await Self.takeOver(h, start)
        try await window.showsStored()
        let before = try await Stored(h)

        field.enter("Cellar and", for: structure.shown("reno"))
        let refused = await structure.createSection(in: "reno", name: field.name, enteredFor: field.project)
        try await expectRefused(refused, h, since: before, window)

        field.enter("", for: structure.shown("reno"))
        field.enter("Attic", for: structure.shown("reno"))
        #expect(await structure.createSection(in: "reno", name: field.name, enteredFor: field.project) == nil)
        #expect(try await h.store.sectionsSnapshot("reno").map(\.name).sorted() == ["Attic", "Walls"])
    }

    // MARK: - A refused change

    /// The notice goes with the project, but its sheet can be open until the window hears of it.
    @Test(
        "A refused name isn't entered again for the next owner's project",
        arguments: [Input.name, .sectionName], Start.allCases)
    func refusedChange(_ input: Input, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        h.server.update { $0.refuse = { $0.field == "name" ? "forbidden" : nil } }
        let refused = try await Entered(input, in: window, h)
        #expect(await refused.save() == nil)
        await h.repository.flush()
        h.server.update { $0.refuse = { _ in nil } }
        let listed = await firstValue(from: h.repository.refusedStructureChanges()) { !$0.isEmpty }
        let change = try #require(listed?.first)
        #expect(change.projectID == "reno")
        #expect(try await h.outbox().isEmpty)
        let structure = window.lists.structure
        let shown = structure.shown("reno")

        await held.hold.arm()
        let saving = Task { await structure.correct(change, name: Entered.text, enteredFor: shown) }
        try await held.hold.reached()
        try await Self.takeOver(h, start)
        let before = try await Stored(h)
        await held.hold.release()

        #expect(await saving.value == .changed)
        #expect(try await Stored(h) == before)
        #expect(await firstValue(from: h.repository.refusedStructureChanges()) == [])
    }

    // MARK: - An encrypted account

    #if canImport(CryptoKit)
    @Test(
        "An encrypted account isn't asked to share with the next owner what was entered before the restore",
        arguments: Input.allCases, Start.allCases)
    func encrypted(_ input: Input, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        try await Self.takeOver(h, start, hearing: repository)
        try await window.showsStored()
        let before = try await Stored(h)

        #expect(await entered.save() == .changed)
        #expect(await asked.count == 0)
        #expect(try await Stored(h) == before)

        // The next owner's project is asked about by itself.
        guard Input.confirmed.contains(input) else { return }
        let next = try await Entered(input, in: window, h)
        #expect(await next.save() == nil)
        #expect(await asked.count == 1)
        #expect(try await !h.outbox().isEmpty)
    }

    @Test(
        "An answer given for the project isn't used for its next owner's",
        arguments: Input.confirmed, Start.allCases)
    func duringQuestion(_ input: Input, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        await asked.duringNext { try await Self.takeOver(h, start, hearing: repository) }

        #expect(await entered.save() == .changed)

        #expect(await asked.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.projectsSnapshot().first { $0.id == "reno" }?.name == "Reno")
        #expect(try await h.store.sectionsSnapshot("reno").map(\.name) == ["Walls"])
    }
    #endif

    // MARK: - What still works

    @Test(
        "What was entered before the restore is stored when the project has the same owner after it",
        arguments: Input.allCases, Start.allCases)
    func sameOwner(_ input: Input, _ start: Start) async throws {
        for isHeard in [true, false] {
            let note: Comment = "heard: \(isHeard)"
            let h = try await Self.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let entered = try await Entered(input, in: window, h)
            if !isHeard { await window.cover() }
            try await Self.takeOver(h, start, by: start.owner)
            if isHeard { try await window.showsStored() }
            try await expectStored(entered, h, note)
        }
    }

    @Test("The account's own project gets what was entered for it when it is back", arguments: Input.allCases)
    func ownIsBack(_ input: Input) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        try await Self.takeOver(h, .ownAfterGap)
        try await window.showsStored()
        #expect(await entered.save() == .changed)

        h.server.restoreEmptyBackup(generation: "generation-3")
        try await Self.list(h, by: "u-me")
        try await window.showsStored()
        try await expectStored(entered, h)
    }

    @Test(
        "What was entered for another project before the restore is stored",
        arguments: Input.anywhere, Start.allCases)
    func elsewhere(_ input: Input, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let entered = try await Entered(input, in: window, h, for: "garden")
        try await Self.takeOver(h, start)
        try await window.showsStored()
        try await expectStored(entered, h)
    }

    @Test(
        "Without a restore a sync between entering and saving changes nothing",
        arguments: Input.allCases, ["u-first", "u-me"])
    func withoutRestore(_ input: Input, owner: String) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let entered = try await Entered(input, in: window, h)
        h.server.write("milk", "title", .string("Oat milk"), ts: 3)
        try await Account.settle(h)
        try await window.showsStored()
        try await expectStored(entered, h)
    }
}
