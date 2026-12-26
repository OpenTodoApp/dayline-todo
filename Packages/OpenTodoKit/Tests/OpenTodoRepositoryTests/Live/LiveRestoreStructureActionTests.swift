import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the menu of a project or of one of its sections is open, or the confirmation that it opened,
/// and a server restore puts another owner's project under the same ID, with the same values and sections.
/// What the user picks or confirms there isn't done to that one, and an encrypted account isn't asked about
/// it. Chosen again, it is done as ever. Synthetic data only.
@Suite("A menu or confirmation opened before a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreStructureActionTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Start = LiveRestoreShownTargetTests.Start
    typealias Window = LiveRestoreStructureInputTests.Window

    // MARK: - What the user picks

    enum Action: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Of `reno`, which is archived already for the last one.
        case move, archive, unarchive
        /// Of its section `walls`: there is one below it, and `paint` is in it.
        case moveSection, deleteSection
        var testDescription: String { rawValue }
    }

    /// A menu, or the confirmation it opened: what it was about when the user opened it.
    @MainActor
    private struct Offered {
        let action: Action
        let lists: TaskLists
        let project: Project
        let section: ProjectSection
        let shown: ShownProject

        /// It opens for what the window lists now.
        init(_ action: Action, in window: Window, _ h: Harness) async throws {
            self.action = action
            lists = window.lists
            project = try #require(window.lists.projects.project("reno"))
            section = try #require(try await h.store.sectionsSnapshot("reno").first { $0.id == "walls" })
            shown = window.lists.structure.shown("reno")
        }

        func perform() async -> StructureFailure? {
            let structure = lists.structure
            switch action {
            case .move: return await structure.moveProject(project, .down, as: shown)
            case .archive: return await structure.archiveProject(project, as: shown)
            case .unarchive: return await structure.restoreProject(project, as: shown)
            case .moveSection: return await structure.moveSection(section, .down, as: shown)
            case .deleteSection: return await structure.deleteSection(section, as: shown)
            }
        }

        func isOnServer(_ h: Harness) -> Bool {
            switch action {
            case .move: return (number(h, "project", "reno", "position") ?? 0) > 2
            case .archive: return h.server.entity("project", "reno")?["archived"] == .bool(true)
            case .unarchive: return h.server.entity("project", "reno")?["archived"] == .bool(false)
            case .moveSection: return (number(h, "section", "walls", "position") ?? 0) > 2
            case .deleteSection:
                return number(h, "section", "walls", "deleted_at") != nil
                    && h.server.entity("task", "paint")?["section_id"] == .null
            }
        }
    }

    private static func number(_ h: Harness, _ kind: String, _ id: String, _ field: String) -> Double? {
        guard case .number(let value)? = h.server.entity(kind, id)?[field] else { return nil }
        return value
    }

    // MARK: - The account

    /// What the server has of `reno` besides ``LiveRestoreOpenDetailTests/writeReno(_:title:notes:)``.
    enum Reno: Sendable {
        case plain, archived
        /// A sub-project of the account's own `garden`.
        case underGarden
        /// `garden` can only go below it when it gets another position: `shed`, below, has the same.
        case crowded

        init(for action: Action) { self = action == .unarchive ? .archived : .plain }
    }

    /// ``LiveRestoreOpenDetailTests/makeAccount(_:owner:)`` with the sections `walls` and `roof` in `reno`.
    /// - Parameter owner: whose `reno` is.
    private static func makeAccount(_ kind: StoreKind, owner: String, _ reno: Reno = .plain) async throws -> Harness {
        let h = try await Account.makeAccount(kind, owner: owner)
        if reno == .crowded {
            h.server.write("project", "shed", "name", .string("Shed"), ts: 2)
            h.server.write("project", "shed", "position", .number(5), ts: 2)
        }
        writeRest(of: reno, h)
        try await Account.settle(h)
        try await requireReno(h)
        return h
    }

    private static func writeRest(of reno: Reno, _ h: Harness) {
        for (id, name, position) in [("walls", "Walls", 1.0), ("roof", "Roof", 2.0)] {
            h.server.write("section", id, "name", .string(name), ts: 2)
            h.server.write("section", id, "project_id", .string("reno"), ts: 2)
            h.server.write("section", id, "position", .number(position), ts: 2)
        }
        h.server.write("paint", "section_id", .string("walls"), ts: 3)
        switch reno {
        case .plain: break
        case .archived: h.server.write("project", "reno", "archived", .bool(true), ts: 3)
        case .underGarden: h.server.write("project", "reno", "parent_id", .string("garden"), ts: 3)
        case .crowded: h.server.write("project", "reno", "position", .number(5), ts: 3)
        }
    }

    private static func requireReno(_ h: Harness) async throws {
        try #require(try await h.store.projectsSnapshot().contains { $0.id == "reno" && $0.name == "Reno" })
        try #require(try await h.store.sectionsSnapshot("reno").map(\.id) == ["walls", "roof"])
        try #require(try await h.task("paint")?.sectionID == "walls")
    }

    /// The server is restored, and `owner` has the ID of the project after that, with the same values.
    /// - Parameter repository: the one that syncs, for an encrypted session.
    private static func takeOver(
        _ h: Harness, _ start: Start, _ reno: Reno = .plain, by owner: String = "u-other",
        hearing repository: LiveRepository? = nil
    ) async throws {
        switch start {
        case .memberFirstAnswer, .ownFirstAnswer: h.server.restoreEmptyBackup(generation: "generation-2")
        case .memberAfterGap, .ownAfterGap: try await Account.loseProject(h, hearing: repository)
        }
        try await list(h, reno, by: owner, hearing: repository)
    }

    /// The server lists the project as `owner`'s, with the values it had.
    private static func list(
        _ h: Harness, _ reno: Reno, by owner: String, hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.update { $0.memberships = [Account.membership(owner: owner)] }
        Account.writeReno(h)
        writeRest(of: reno, h)
        try await Account.settle(h, repository)
        try await requireReno(h)
    }

    /// Everything a change here could write, and how much was sent.
    private struct Stored: Equatable {
        var projects: [Project]
        var sections: [ProjectSection]
        var task: TaskItem?
        var outbox: [PendingOp]
        var sent: Int

        init(_ h: Harness) async throws {
            projects = try await h.store.projectsSnapshot()
            sections = try await h.store.sectionsSnapshot("reno") + h.store.sectionsSnapshot("garden")
            task = try await h.task("paint")
            outbox = try await h.outbox()
            sent = h.server.sentOps.count
        }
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

    /// It is stored, can be undone, and reaches the server.
    private func expectStored(
        _ offered: Offered, _ h: Harness, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(await offered.perform() == nil, note, sourceLocation: sourceLocation)
        #expect(offered.lists.undo.latestUndo != nil, note, sourceLocation: sourceLocation)
        try await Account.settle(h)
        #expect(offered.isOnServer(h), note, sourceLocation: sourceLocation)
    }

    // MARK: - Opened before, picked after

    @Test(
        "What a menu or confirmation offered before the restore isn't done to the next owner's project",
        arguments: Action.allCases, Start.allCases)
    func openedBefore(_ action: Action, _ start: Start) async throws {
        for (kind, isHeard) in [(StoreKind.inMemory, true), (.sqlite, true), (.sqlite, false)] {
            let note: Comment = "\(kind), heard: \(isHeard)"
            let h = try await Self.makeAccount(kind, owner: start.owner, Reno(for: action))
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let offered = try await Offered(action, in: window, h)
            if !isHeard { await window.cover() }
            try await Self.takeOver(h, start, Reno(for: action))
            if isHeard { try await window.showsStored() }
            let before = try await Stored(h)

            try await expectRefused(await offered.perform(), h, since: before, window, note)

            if !isHeard { try await window.uncover() }
            try await expectStored(try await Offered(action, in: window, h), h, note)
        }
    }

    @Test(
        "The next owner's project that gets the ID between the tap and the write stays as it is",
        arguments: Action.allCases, Start.allCases)
    func beforeWrite(_ action: Action, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Self.makeAccount(kind, owner: start.owner, Reno(for: action))
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let offered = try await Offered(action, in: window, h)

            await held.hold.arm()
            let performing = Task { await offered.perform() }
            try await held.hold.reached()
            try await Self.takeOver(h, start, Reno(for: action))
            let before = try await Stored(h)
            await held.hold.release()

            try await expectRefused(await performing.value, h, since: before, window, note)
            try await window.showsStored()
            try await expectStored(try await Offered(action, in: window, h), h, note)
        }
    }

    /// Nobody but the owner deletes a shared project, so this one was never in danger. The user reads the
    /// same reason as for the others.
    @Test(
        "Delete confirmed for the account's own project leaves its next owner's alone",
        arguments: [Start.ownFirstAnswer, .ownAfterGap])
    func deleteProject(_ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let structure = window.lists.structure
        let project = try #require(window.lists.projects.project("reno"))
        let shown = structure.shown("reno")
        try await Self.takeOver(h, start)
        try await window.showsStored()
        let before = try await Stored(h)

        try await expectRefused(await structure.deleteProject(project, as: shown), h, since: before, window)
        #expect(structure.projectsDeletedHere.isEmpty)
        #expect(await structure.deleteProject(project) == .notAllowed)
        #expect(try await Stored(h) == before)
    }

    // MARK: - A project written along with another

    /// What the user does to the account's own `garden` that writes `reno` as well.
    enum Along: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case archiveParent, deleteParent, moveNeighbour
        var testDescription: String { rawValue }
        var reno: Reno { self == .moveNeighbour ? .crowded : .underGarden }

        @MainActor
        func perform(
            in structure: StructureModel, _ garden: Project, as shown: ShownProject
        ) async -> StructureFailure? {
            switch self {
            case .archiveParent: return await structure.archiveProject(garden, as: shown)
            case .deleteParent: return await structure.deleteProject(garden, as: shown)
            case .moveNeighbour: return await structure.moveProject(garden, .down, as: shown)
            }
        }

        /// The change of `reno` is there.
        @MainActor
        func isOnServer(_ h: Harness) -> Bool {
            let reno = h.server.entity("project", "reno")
            return switch self {
            case .archiveParent: reno?["archived"] == .bool(true)
            case .deleteParent: reno?["parent_id"] == .null
            case .moveNeighbour: reno?["position"] != .number(5)
            }
        }
    }

    /// The next owner's project names the account's as its parent here. Whether a server lists one like that
    /// isn't known.
    @Test(
        "A change of the account's own project doesn't write the next owner's along",
        arguments: Along.allCases, Start.allCases)
    func writtenAlong(_ along: Along, _ start: Start) async throws {
        for isHeard in [true, false] {
            let note: Comment = "heard: \(isHeard)"
            let h = try await Self.makeAccount(.sqlite, owner: start.owner, along.reno)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let structure = window.lists.structure
            let garden = try #require(window.lists.projects.project("garden"))
            let shown = structure.shown("garden")
            if !isHeard { await window.cover() }
            try await Self.takeOver(h, start, along.reno)
            if isHeard { try await window.showsStored() }
            let before = try await Stored(h)

            let refused = await along.perform(in: structure, garden, as: shown)
            try await expectRefused(refused, h, since: before, window, note)

            if !isHeard { try await window.uncover() }
            #expect(await along.perform(in: structure, garden, as: structure.shown("garden")) == nil, note)
            try await Account.settle(h)
            #expect(along.isOnServer(h), note)
        }
    }

    // MARK: - A section elsewhere

    /// The server contract fixes a section's project, and its clients never write it again. So this stands
    /// for a server that has another section with the ID, while `reno` stays its owner's.
    @Test(
        "A section that is in another project now isn't changed as the one that was shown",
        arguments: StoreKind.allCases, ["u-first", "u-me"])
    func sectionElsewhere(_ kind: StoreKind, owner: String) async throws {
        let h = try await Self.makeAccount(kind, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let structure = window.lists.structure
        let section = try #require(try await h.store.sectionsSnapshot("reno").first { $0.id == "walls" })
        let shown = structure.shown("reno")
        h.server.write("section", "walls", "project_id", .string("garden"), ts: 9)
        h.server.write("paint", "section_id", .null, ts: 9)
        h.server.write("section", "beds", "name", .string("Beds"), ts: 9)
        h.server.write("section", "beds", "project_id", .string("garden"), ts: 9)
        h.server.write("section", "beds", "position", .number(2), ts: 9)
        try await Account.settle(h)
        try await window.showsStored()
        let elsewhere = try #require(try await h.store.sectionsSnapshot("garden").first { $0.id == "walls" })
        let before = try await Stored(h)

        let renamed = await structure.renameSection(section, to: "Cellar", enteredFor: shown)
        try await expectRefused(renamed, h, since: before, window, "rename")
        let moved = await structure.moveSection(section, .down, as: shown)
        try await expectRefused(moved, h, since: before, window, "move")
        let deleted = await structure.deleteSection(section, as: shown)
        try await expectRefused(deleted, h, since: before, window, "delete")

        let now = structure.shown("garden")
        #expect(await structure.renameSection(elsewhere, to: "Cellar", enteredFor: now) == nil)
        #expect(await structure.moveSection(elsewhere, .down, as: now) == nil)
        #expect(await structure.deleteSection(elsewhere, as: now) == nil)
    }

    // MARK: - An encrypted account

    #if canImport(CryptoKit)
    @Test(
        "An encrypted account isn't asked about the next owner's project for what was opened before the restore",
        arguments: Action.allCases, Start.allCases)
    func encrypted(_ action: Action, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner, Reno(for: action))
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let offered = try await Offered(action, in: window, h)
        try await Self.takeOver(h, start, Reno(for: action), hearing: repository)
        try await window.showsStored()
        let before = try await Stored(h)

        #expect(await offered.perform() == .changed)
        #expect(await asked.count == 0)
        #expect(try await Stored(h) == before)

        // The next owner's project is asked about by itself.
        let next = try await Offered(action, in: window, h)
        #expect(await next.perform() == nil)
        #expect(await asked.count == 1)
        #expect(try await !h.outbox().isEmpty)
    }

    @Test(
        "An answer given for the project isn't used for its next owner's",
        arguments: Action.allCases, Start.allCases)
    func duringQuestion(_ action: Action, _ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner, Reno(for: action))
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let offered = try await Offered(action, in: window, h)
        let reno = Reno(for: action)
        await asked.duringNext { try await Self.takeOver(h, start, reno, hearing: repository) }

        #expect(await offered.perform() == .changed)

        #expect(await asked.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(!offered.isOnServer(h))
        try await Self.requireReno(h)
    }
    #endif

    // MARK: - What still works

    @Test(
        "What was opened before the restore is done when the project has the same owner after it",
        arguments: Action.allCases, Start.allCases)
    func sameOwner(_ action: Action, _ start: Start) async throws {
        for isHeard in [true, false] {
            let note: Comment = "heard: \(isHeard)"
            let h = try await Self.makeAccount(.sqlite, owner: start.owner, Reno(for: action))
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let offered = try await Offered(action, in: window, h)
            if !isHeard { await window.cover() }
            try await Self.takeOver(h, start, Reno(for: action), by: start.owner)
            if isHeard { try await window.showsStored() }
            try await expectStored(offered, h, note)
        }
    }

    @Test("What was opened for the account's own project is done when it is back", arguments: Action.allCases)
    func ownIsBack(_ action: Action) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: "u-me", Reno(for: action))
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let offered = try await Offered(action, in: window, h)
        try await Self.takeOver(h, .ownAfterGap, Reno(for: action))
        try await window.showsStored()
        #expect(await offered.perform() == .changed)

        h.server.restoreEmptyBackup(generation: "generation-3")
        try await Self.list(h, Reno(for: action), by: "u-me")
        try await window.showsStored()
        try await expectStored(offered, h)
    }

    @Test("What was opened for another project before the restore is done", arguments: Start.allCases)
    func elsewhere(_ start: Start) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let structure = window.lists.structure
        let garden = try #require(window.lists.projects.project("garden"))
        let shown = structure.shown("garden")
        try await Self.takeOver(h, start)
        try await window.showsStored()

        #expect(await structure.moveProject(garden, .up, as: shown) == nil)
        #expect(await structure.archiveProject(garden, as: shown) == nil)
        try await Account.settle(h)
        #expect((Self.number(h, "project", "garden", "position") ?? 9) < 1)
        #expect(h.server.entity("project", "garden")?["archived"] == .bool(true))
        #expect(h.server.entity("project", "reno")?["position"] == .number(1))
    }

    @Test(
        "Without a restore a sync between opening and picking changes nothing",
        arguments: Action.allCases, ["u-first", "u-me"])
    func withoutRestore(_ action: Action, owner: String) async throws {
        let h = try await Self.makeAccount(.sqlite, owner: owner, Reno(for: action))
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let offered = try await Offered(action, in: window, h)
        h.server.write("milk", "title", .string("Oat milk"), ts: 3)
        try await Account.settle(h)
        try await window.showsStored()
        try await expectStored(offered, h)
    }
}
