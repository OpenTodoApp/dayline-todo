#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: the sections of a shared project, from an encrypted account. A new section, another
/// name, a new order and a deletion each ask for themselves, with exactly what is written. So do
/// the undo of a sent change and every redo. An unsent change is taken back on this device. What
/// changed while the user was asked, or since the change, writes nothing.
extension LiveSharedEditApprovalTests {
    // MARK: - Setup

    /// `session(_:role:kind:)` with sections as the server sent them. renovation: `kitchen`
    /// (1000) with the open tasks `theirs` and `weekly` and the completed `prime`, and `hall`
    /// (2000). garden, which is personal: `beds` and `pots`. loft: `attic`.
    private func sectioned(
        _ confirmer: Confirmer, role: String = "editor", kind: StoreKind = .inMemory
    ) async throws -> (Harness, LiveRepository) {
        let (h, repository) = try await session(confirmer, role: role, kind: kind)
        try await h.store.write { tx in
            for section in [
                ProjectSection(id: "kitchen", name: "Kitchen", projectID: "renovation", position: 1_000),
                ProjectSection(id: "hall", name: "Hall", projectID: "renovation", position: 2_000),
                ProjectSection(id: "beds", name: "Beds", projectID: "garden", position: 1_000),
                ProjectSection(id: "pots", name: "Pots", projectID: "garden", position: 2_000),
                ProjectSection(id: "attic", name: "Attic", projectID: "loft", position: 1_000),
            ] {
                try Self.store(section, in: tx)
            }
            for id in ["theirs", "weekly", "prime"] as [TaskID] {
                try Self.edit(id, .sectionID, in: tx) { $0.sectionID = "kitchen" }
            }
            try Self.edit("prime", .completedAt, in: tx) { $0.completedAt = Fixtures.referenceDate }
        }
        return (h, repository)
    }

    /// Stores a section as another member's client wrote it: its registers and its row.
    private static func store(_ section: ProjectSection, in tx: any LocalStoreTransaction) throws {
        let fields: [(String, Data)] = [
            ("name", JSONCoding.encode(section.name)), ("project_id", JSONCoding.encode(section.projectID.rawValue)),
            ("position", JSONCoding.encode(section.position)),
            ("deleted_at", JSONCoding.encode(section.deletedAt.map(JSONCoding.milliseconds))),
        ]
        for (field, value) in fields {
            let ts = try tx.fieldRegister(.section(section.id), field: field)?.ts ?? 0
            try tx.recordFieldRegister(
                FieldRegister(
                    entity: .section(section.id), field: field, value: value, ts: ts + 1, device: "other-device"))
        }
        try tx.upsertSection(section)
    }

    private static func edit(
        _ id: SectionID, in tx: any LocalStoreTransaction, _ change: (inout ProjectSection) -> Void
    ) throws {
        var section = try #require(try tx.section(id))
        change(&section)
        try store(section, in: tx)
    }

    /// Changes one field of a task as another member's client does.
    private static func edit(
        _ id: TaskID, _ field: TaskField, in tx: any LocalStoreTransaction, _ change: (inout TaskItem) -> Void
    ) throws {
        var task = try #require(try tx.task(id))
        change(&task)
        let ts = try tx.fieldRegister(.task(id), field: field.rawValue)?.ts ?? 0
        try tx.recordFieldRegister(
            FieldRegister(
                entity: .task(id), field: field.rawValue, value: field.value(of: task), ts: ts + 1,
                device: "other-device"))
        try tx.upsertTask(task)
    }

    private static func editMembership(
        in tx: any LocalStoreTransaction, _ change: (inout [ProjectMembership], Int) -> Void
    ) throws {
        var memberships = try TeamDirectory.read(tx)
        let index = try #require(memberships.firstIndex { $0.projectID == "renovation" })
        change(&memberships, index)
        try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
    }

    /// What a section change can touch: the live sections by position, the section of every task
    /// that has one, the outbox and the approvals.
    private struct Layout: Equatable, Sendable {
        var sections: [ProjectSection]
        var tasks: [TaskID: SectionID]
        var ops: [PendingOp]
        var intents: [SharedIntent]
    }

    private func layout(_ h: Harness) async throws -> Layout {
        let recorded = try await intents(h)
        return try await h.store.read { tx in
            var tasks: [TaskID: SectionID] = [:]
            for id in ["own", "theirs", "prime", "gone", "weekly", "elsewhere"] as [TaskID] {
                tasks[id] = try tx.task(id)?.sectionID
            }
            return Layout(
                sections: try tx.allSections().filter { $0.deletedAt == nil }.sorted {
                    ($0.projectID.rawValue, $0.position, $0.id.rawValue)
                        < ($1.projectID.rawValue, $1.position, $1.id.rawValue)
                },
                tasks: tasks, ops: try tx.pendingOps(.all, limit: nil), intents: recorded)
        }
    }

    private func names(_ h: Harness) async throws -> [String] {
        try await layout(h).sections.filter { $0.projectID == "renovation" }.map(\.name)
    }

    /// Confirms every request, and applies `change` to the store while the request `at` is shown.
    private func interrupted(
        _ box: StoreBox, at number: Int = 1,
        by change: @escaping @Sendable (any LocalStoreTransaction) throws -> Void
    ) -> Confirmer {
        let shown = AskedCount()
        return Confirmer { _ in
            guard let store = box.store else { return false }
            if shown.next() == number { try? await store.write { tx in try change(tx) } }
            return true
        }
    }

    typealias SectionChange = SharedDisclosureRequest.SectionChange

    /// A change of the sections of renovation.
    enum SectionStep: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case create, rename, reorder, delete, deleteEmpty

        var testDescription: String { rawValue }

        var intent: StructureIntent {
            switch self {
            case .create: .createSection("new", projectID: "renovation", name: " Cellar ")
            case .rename: .renameSection("kitchen", name: "Scullery")
            case .reorder: .moveSection("hall", .up)
            case .delete: .deleteSection("kitchen")
            case .deleteEmpty: .deleteSection("hall")
            }
        }

        var change: SectionChange {
            switch self {
            case .create: SectionChange(kind: .create, sectionID: "new")
            case .rename: SectionChange(kind: .rename(from: "Kitchen"), sectionID: "kitchen")
            case .reorder:
                SectionChange(
                    kind: .reorder, sectionID: "hall",
                    order: [.init(id: "hall", name: "Hall"), .init(id: "kitchen", name: "Kitchen")])
            case .delete:
                SectionChange(
                    kind: .delete, sectionID: "kitchen",
                    tasks: [.init(id: "theirs", name: "Paint"), .init(id: "weekly", name: "Air")])
            case .deleteEmpty: SectionChange(kind: .delete, sectionID: "hall")
            }
        }

        /// What the undo of the sent change asks.
        var undoChange: SectionChange {
            switch self {
            case .create: SectionChange(kind: .delete, sectionID: "new")
            case .rename: SectionChange(kind: .rename(from: "Scullery"), sectionID: "kitchen")
            case .reorder:
                SectionChange(
                    kind: .reorder, sectionID: "hall",
                    order: [.init(id: "kitchen", name: "Kitchen"), .init(id: "hall", name: "Hall")])
            case .delete:
                SectionChange(
                    kind: .restore, sectionID: "kitchen",
                    tasks: [.init(id: "weekly", name: "Air"), .init(id: "theirs", name: "Paint")])
            case .deleteEmpty: SectionChange(kind: .restore, sectionID: "hall")
            }
        }

        /// The name shown for the section.
        var title: String {
            switch self {
            case .create: "Cellar"
            case .rename: "Scullery"
            case .reorder, .deleteEmpty: "Hall"
            case .delete: "Kitchen"
            }
        }

        /// The fields written, in their order.
        var fields: [String] {
            switch self {
            case .create: ["name", "project_id", "position", "created_at", "deleted_at"]
            case .rename: ["name"]
            case .reorder: ["position"]
            case .delete: ["deleted_at", "section_id", "section_id"]
            case .deleteEmpty: ["deleted_at"]
            }
        }

        /// The sections of renovation after the change.
        var names: [String] {
            switch self {
            case .create: ["Kitchen", "Hall", "Cellar"]
            case .rename: ["Scullery", "Hall"]
            case .reorder: ["Hall", "Kitchen"]
            case .delete: ["Hall"]
            case .deleteEmpty: ["Kitchen"]
            }
        }
    }

    /// Checks that the ops of `request` are queued as they were shown, each with an approval of
    /// its own for renovation, and that the whole outbox can be sent.
    private func expectApproved(_ h: Harness, _ request: SharedDisclosureRequest) async throws {
        let ops = try await h.store.pendingOps(.command(request.commandID), limit: nil)
        #expect(ops.map(\.entity.id) == request.contentRevision.map(\.id))
        #expect(ops.map(\.entity.kind.rawValue) == request.contentRevision.map(\.entity.rawValue))
        #expect(ops.map(\.field) == request.contentRevision.map(\.field))
        #expect(ops.map(\.value) == request.contentRevision.map { LocalStructure.value($0.value) })
        let recorded = try await intents(h).filter { $0.projectID == "renovation" }.map(\.opID)
        #expect(Set(ops.map(\.id.rawValue)).isSubset(of: recorded))
        let outbox = try await h.outbox()
        #expect(recorded.count == outbox.count)
        #expect(try await sent(h).count == outbox.count)
    }

    // MARK: - One change

    @Test(
        "A section change is asked about once with exactly what is written, recorded alone and sent readable",
        arguments: SectionStep.allCases, StoreKind.allCases)
    func approvedSection(step: SectionStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, kind: kind)
        let command = StructureCommand(step.intent)
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.operation == .changeSection(step.change))
        #expect(request.commandID == command.id && request.title == step.title && request.taskID == "")
        #expect(request.sourceProjectID == "renovation" && request.destinationProjectID == "renovation")
        #expect(request.destinationName == "Renovation" && request.ownerID == "u-alex")
        #expect(request.accountID == "home" && request.user == "u-me")
        #expect(request.taskCount == step.change.tasks.count && request.names == .init() && request.contents.isEmpty)
        #expect(request.contentRevision.map(\.field) == step.fields)
        try await expectApproved(h, request)
        #expect(try await names(h) == step.names)
        let values = try await sent(h).map(\.value)
        #expect(!values.contains { if case .string(let text) = $0 { text.hasPrefix("enc:") } else { false } })

        // The same command again is not a second change.
        try await repository.perform(command)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().count == step.fields.count)
    }

    @Test("A deletion takes only the open tasks out of the section")
    func deletedSectionTasks() async throws {
        let (h, repository) = try await sectioned(Confirmer())
        try await repository.perform(StructureCommand(SectionStep.delete.intent))
        let after = try await layout(h)
        #expect(after.tasks == ["prime": "kitchen"], "A completed task keeps its section, as on every account")
        #expect(try await h.outbox().allSatisfy { $0.entity != .task("prime") })
    }

    @Test("A new order that renumbers a neighbour shows and records every position", arguments: StoreKind.allCases)
    func renumberedSections(kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, kind: kind)
        // No number fits between the two, so one of them moves, too.
        try await h.store.write { tx in
            for (id, name) in [("a", "Attic stairs"), ("b", "Bath")] {
                try Self.store(
                    ProjectSection(id: SectionID(id), name: name, projectID: "renovation", position: 3_000), in: tx)
            }
        }
        let id = try await repository.perform(StructureCommand(.moveSection("kitchen", .before("b"))))
        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.contentRevision.count > 1)
        #expect(request.contentRevision.allSatisfy { $0.entity == .section && $0.field == "position" })
        guard case .changeSection(let change) = request.operation else {
            Issue.record("Expected a section change")
            return
        }
        #expect(change.kind == .reorder && change.sectionID == "kitchen")
        #expect(change.order.map(\.name) == ["Hall", "Attic stairs", "Kitchen", "Bath"])
        try await expectApproved(h, request)
        #expect(try await names(h) == ["Hall", "Attic stairs", "Kitchen", "Bath"])

        try await attempt(h, id)
        try await repository.undo(id)
        #expect(try await names(h) == ["Kitchen", "Hall", "Attic stairs", "Bath"])
        try await expectApproved(h, try #require(await confirmer.requests.last))
    }

    @Test("Owners, admins and editors are asked", arguments: ["owner", "admin", "editor"])
    func sectionRoles(role: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, role: role)
        try await repository.perform(StructureCommand(SectionStep.rename.intent))
        #expect(await confirmer.requests.count == 1)
        #expect(try await sent(h, role: role).count == 1)
    }

    @Test("A change that changes nothing asks nothing")
    func unchangedSection() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        try await repository.perform(StructureCommand(.renameSection("kitchen", name: " Kitchen ")))
        await #expect(throws: StructureError.cannotMove) {
            try await repository.perform(StructureCommand(.moveSection("kitchen", .up)))
        }
        await #expect(throws: StructureError.emptyName) {
            try await repository.perform(StructureCommand(.createSection("new", projectID: "renovation", name: "  ")))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: - Undo and redo

    @Test(
        "The undo of a sent section change and its redo each ask again and are sent",
        arguments: SectionStep.allCases, StoreKind.allCases)
    func sentSectionUndo(step: SectionStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, kind: kind)
        let before = try await layout(h)
        let id = try await repository.perform(StructureCommand(step.intent))
        let after = try await layout(h)
        try await attempt(h, id)

        let undo = try await repository.undo(id)
        var requests = await confirmer.requests
        try #require(requests.count == 2)
        #expect(requests[1].operation == .changeSection(step.undoChange) && requests[1].commandID == undo)
        #expect(requests[1].contentRevision.count == (step == .create ? 1 : step.fields.count))
        try await expectApproved(h, requests[1])
        var current = try await layout(h)
        #expect(current.sections == before.sections && current.tasks == before.tasks)
        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }

        // Not even while the undo is unsent does a redo go without a question.
        let redo = try await repository.undo(undo)
        requests = await confirmer.requests
        try #require(requests.count == 3)
        #expect(requests[2].commandID == redo && requests[2].title == step.title)
        try await expectApproved(h, requests[2])
        current = try await layout(h)
        #expect(current.sections == after.sections && current.tasks == after.tasks)
        #expect(await confirmer.requests.count == 3)
    }

    @Test(
        "The undo of an unsent section change drops it here without asking, and its redo asks",
        arguments: SectionStep.allCases, StoreKind.allCases)
    func unsentSectionUndo(step: SectionStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, kind: kind)
        let before = try await layout(h)
        let id = try await repository.perform(StructureCommand(step.intent))
        let after = try await layout(h)

        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await layout(h) == before, "No op, approval or row is left")
        let created = try await h.store.read { tx in try tx.section("new") }
        #expect(created == nil)

        let redo = try await repository.undo(undo)
        let requests = await confirmer.requests
        try #require(requests.count == 2)
        #expect(requests[1].operation == requests[0].operation && requests[1].commandID == redo)
        #expect(requests[1].contentRevision == requests[0].contentRevision)
        try await expectApproved(h, requests[1])
        let current = try await layout(h)
        #expect(current.sections == after.sections && current.tasks == after.tasks)

        try await repository.undo(redo)
        #expect(await confirmer.requests.count == 2)
        #expect(try await layout(h) == before)
    }

    @Test("Undo never writes over a later change of the same section, sent or not", arguments: [true, false])
    func laterRename(isSent: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        let first = try await repository.perform(StructureCommand(.renameSection("kitchen", name: "Scullery")))
        if isSent { try await attempt(h, first) }
        let second = try await repository.perform(StructureCommand(.renameSection("kitchen", name: "Pantry")))
        let before = try await layout(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(first) }
        #expect(await confirmer.requests.count == 2, "Nobody is asked about it")
        #expect(try await layout(h) == before)

        // In the other order both can be taken back.
        try await repository.undo(second)
        #expect(try await names(h) == ["Scullery", "Hall"])
        try await repository.undo(first)
        #expect(try await names(h) == ["Kitchen", "Hall"])
        #expect(await confirmer.requests.count == (isSent ? 3 : 2))
    }

    /// What somebody else did since a sent change that is then undone.
    enum Stale: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renamed, moved, taskMoved, taskDeleted, taskAdded, sectionDeleted, archived, owner, unshared, viewer

        var testDescription: String { rawValue }

        var step: SectionStep {
            switch self {
            case .renamed, .sectionDeleted, .archived, .owner, .unshared, .viewer: .rename
            case .moved: .reorder
            case .taskMoved, .taskDeleted: .delete
            case .taskAdded: .create
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .renamed: try Tests.edit("kitchen", in: tx) { $0.name = "Pantry" }
            case .moved: try Tests.edit("hall", in: tx) { $0.position = 5_000 }
            case .taskMoved: try Tests.edit("theirs", .sectionID, in: tx) { $0.sectionID = "hall" }
            case .taskDeleted: try Tests.edit("theirs", .deletedAt, in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .taskAdded: try Tests.edit("theirs", .sectionID, in: tx) { $0.sectionID = "new" }
            case .sectionDeleted: try Tests.edit("kitchen", in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .archived:
                var project = try #require(try tx.project("renovation"))
                project.isArchived = true
                try tx.upsertProject(project)
            case .owner: try Tests.editMembership(in: tx) { $0[$1].ownerID = "u-sam" }
            case .unshared: try Tests.editMembership(in: tx) { $0.remove(at: $1) }
            case .viewer: try Tests.editMembership(in: tx) { $0[$1].role = .viewer }
            }
        }
    }

    @Test("An undo that no longer fits is refused without asking and stays available", arguments: Stale.allCases)
    func staleSectionUndo(stale: Stale) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        let id = try await repository.perform(StructureCommand(stale.step.intent))
        try await attempt(h, id)
        try await h.store.write { tx in try stale.apply(in: tx) }
        let before = try await layout(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await layout(h) == before)
    }

    @Test("A new section with a task in it is not dropped, even while it is unsent")
    func usedSection() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        let id = try await repository.perform(StructureCommand(SectionStep.create.intent))
        let theirs = try #require(try await h.task("theirs"))
        var place = theirs.placement
        place.sectionID = "new"
        try await repository.perform(.move(id: .generate(), taskID: "theirs", from: theirs.placement, to: place))
        let before = try await layout(h)
        #expect(before.tasks["theirs"] == "new")
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await layout(h) == before)
    }

    @Test("A change that was discarded is not undone")
    func discardedSection() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        let id = try await repository.perform(StructureCommand(SectionStep.rename.intent))
        try await h.store.write { tx in
            try tx.removePendingOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
            try tx.cancelIfEmpty([id])
        }
        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: - No approval

    @Test("Declining writes nothing, and one answer never covers the next change", arguments: SectionStep.allCases)
    func declinedSection(step: SectionStep) async throws {
        let refusing = Confirmer { _ in false }
        let (h, repository) = try await sectioned(refusing)
        let before = try await layout(h)
        let command = StructureCommand(step.intent)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        }
        #expect(await refusing.requests.map(\.commandID) == [command.id, command.id])
        #expect(try await layout(h) == before)

        let shown = AskedCount()
        let once = Confirmer { _ in shown.next() == 1 }
        let (other, second) = try await sectioned(once)
        let id = try await second.perform(StructureCommand(.createSection("extra", projectID: "loft", name: "Eaves")))
        let created = try await layout(other)
        await #expect(throws: SharedDisclosureError.declined) { try await second.perform(command) }
        #expect(await once.requests.count == 2)
        #expect(try await layout(other) == created)

        // Declining an undo keeps it, too.
        try await attempt(other, id)
        let attempted = try await layout(other)
        await #expect(throws: SharedDisclosureError.declined) { try await second.undo(id) }
        await #expect(throws: SharedDisclosureError.declined) { try await second.undo(id) }
        #expect(await once.requests.count == 4)
        #expect(try await layout(other) == attempted)
    }

    @Test("A change cancelled while the user is asked is not written, whatever they answer")
    func cancelledSection() async throws {
        let (asked, continuation) = AsyncStream.makeStream(of: Void.self)
        let confirmer = Confirmer { _ in
            continuation.yield()
            // Answers only once the caller has given up.
            while !Task.isCancelled { await Task.yield() }
            return true
        }
        let (h, repository) = try await sectioned(confirmer)
        let before = try await layout(h)
        let command = StructureCommand(SectionStep.delete.intent)
        let change = Task { try await repository.perform(command) }
        for await _ in asked { break }
        change.cancel()
        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(await confirmer.requests.count == 1)
        #expect(try await layout(h) == before)
    }

    /// What happens to renovation while the user is asked.
    enum Meantime: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renamed, deleted, projectRenamed, projectArchived, projectDeleted, owner, unknownRole, viewer, unshared
        case account, moved, joined, joinedBeforeCreate, taskAdded, taskMoved, taskRenamed, taskDeleted, sectionRenamed

        var testDescription: String { rawValue }

        var step: SectionStep {
            switch self {
            case .moved, .joined: .reorder
            case .joinedBeforeCreate: .create
            case .taskAdded, .taskMoved, .taskRenamed, .taskDeleted, .sectionRenamed: .delete
            default: .rename
            }
        }

        /// The planner's own reason, else ``SharedDisclosureError/changed``.
        var refusal: StructureError? {
            switch self {
            case .deleted: .notFound
            case .viewer: .notAllowed
            default: nil
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            var project = try #require(try tx.project("renovation"))
            switch self {
            case .renamed, .sectionRenamed: try Tests.edit("kitchen", in: tx) { $0.name = "Pantry" }
            case .deleted: try Tests.edit("kitchen", in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .projectRenamed:
                project.name = "Conversion"
                try tx.upsertProject(project)
            case .projectArchived:
                project.isArchived = true
                try tx.upsertProject(project)
            case .projectDeleted: try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate)
            case .owner: try Tests.editMembership(in: tx) { $0[$1].ownerID = "u-sam" }
            case .unknownRole: try Tests.editMembership(in: tx) { $0[$1].role = ProjectRole("guest") }
            case .viewer: try Tests.editMembership(in: tx) { $0[$1].role = .viewer }
            case .unshared: try Tests.editMembership(in: tx) { $0.remove(at: $1) }
            case .account: try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
            case .moved: try Tests.edit("kitchen", in: tx) { $0.position = 1_500 }
            case .joined, .joinedBeforeCreate:
                try Tests.store(
                    ProjectSection(id: "bath", name: "Bath", projectID: "renovation", position: 9_000), in: tx)
            case .taskAdded:
                try Tests.edit("prime", .completedAt, in: tx) { $0.completedAt = nil }
            case .taskMoved: try Tests.edit("theirs", .sectionID, in: tx) { $0.sectionID = "hall" }
            case .taskRenamed: try Tests.edit("theirs", .title, in: tx) { $0.title = "Paint the door" }
            case .taskDeleted: try Tests.edit("theirs", .deletedAt, in: tx) { $0.deletedAt = Fixtures.referenceDate }
            }
        }
    }

    @Test(
        "What changes while the user is asked refuses the whole section change", arguments: Meantime.allCases,
        StoreKind.allCases)
    func interruptedSection(meantime: Meantime, kind: StoreKind) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try meantime.apply(in: tx) }
        let (h, repository) = try await sectioned(confirmer, kind: kind)
        box.store = h.store
        let command = StructureCommand(meantime.step.intent)
        if let refusal = meantime.refusal {
            await #expect(throws: refusal) { try await repository.perform(command) }
        } else {
            await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A rename elsewhere while the undo is asked about refuses the undo")
    func interruptedSectionUndo() async throws {
        let box = StoreBox()
        let confirmer = interrupted(box, at: 2) { tx in try Self.edit("kitchen", in: tx) { $0.name = "Pantry" } }
        let (h, repository) = try await sectioned(confirmer)
        box.store = h.store
        let id = try await repository.perform(StructureCommand(SectionStep.rename.intent))
        try await attempt(h, id)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await h.outbox().map(\.commandID) == [id])
        #expect(try await names(h) == ["Pantry", "Hall"])
    }

    // MARK: - Refused before asking

    @Test("Nobody is asked with a role that may not change sections", arguments: ["viewer", "guest"])
    func sectionWithoutRights(role: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer, role: role)
        let before = try await layout(h)
        for step in SectionStep.allCases {
            await #expect(throws: StructureError.notAllowed) {
                try await repository.perform(StructureCommand(step.intent))
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await layout(h) == before)
    }

    /// Something of renovation that cannot be shown or proven.
    enum Unclear: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case archived, ownerUnknown, roleUnknown, projectSealed, neighbourSealed, taskSealed, foreignTask, twoAudiences

        var testDescription: String { rawValue }

        var steps: [SectionStep] {
            switch self {
            case .neighbourSealed: [.reorder]
            case .taskSealed, .foreignTask: [.delete]
            default: SectionStep.allCases
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            let sealed = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"
            var project = try #require(try tx.project("renovation"))
            switch self {
            case .archived:
                project.isArchived = true
                try tx.upsertProject(project)
            case .ownerUnknown: try Tests.editMembership(in: tx) { $0[$1].ownerID = nil }
            case .roleUnknown: try Tests.editMembership(in: tx) { $0[$1].role = nil }
            case .projectSealed:
                project.name = sealed
                try tx.upsertProject(project)
            case .neighbourSealed: try Tests.edit("kitchen", in: tx) { $0.name = sealed }
            case .taskSealed: try Tests.edit("theirs", .title, in: tx) { $0.title = sealed }
            case .foreignTask: try Tests.edit("theirs", .projectID, in: tx) { $0.projectID = "loft" }
            case .twoAudiences:
                // renovation lies under another shared project, whose members could read it, too.
                try tx.recordFieldRegister(
                    FieldRegister(
                        entity: .project("renovation"), field: "parent_id", value: JSONCoding.encode("loft"), ts: 2,
                        device: "other-device"))
            }
        }
    }

    @Test("What cannot be shown or proven is refused before anyone is asked", arguments: Unclear.allCases)
    func unclearSection(unclear: Unclear) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        try await h.store.write { tx in try unclear.apply(in: tx) }
        let before = try await layout(h)
        for step in unclear.steps {
            await #expect(throws: StructureError.notAllowed) {
                try await repository.perform(StructureCommand(step.intent))
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await layout(h) == before)
    }

    @Test("An encrypted section name is never written over or deleted")
    func sealedSection() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        try await h.store.write { tx in
            try Self.edit("kitchen", in: tx) { $0.name = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA" }
        }
        let before = try await layout(h)
        await #expect(throws: StructureError.protectedName) {
            try await repository.perform(StructureCommand(SectionStep.rename.intent))
        }
        await #expect(throws: StructureError.reservedName) {
            try await repository.perform(StructureCommand(.renameSection("hall", name: "enc:v1:x")))
        }
        await #expect(throws: StructureError.notAllowed) {
            try await repository.perform(StructureCommand(SectionStep.delete.intent))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await layout(h) == before)
    }

    @Test("Only one whole change of sections has an approval")
    func ambiguousSectionWrites() {
        let deleted = FieldWrite(.section, "a", "deleted_at", .milliseconds(5), previous: .null)
        let name = FieldWrite(.section, "a", "name", .string("New"), previous: .string("Old"))
        let position = FieldWrite(.section, "a", "position", .number(2), previous: .number(1))
        func leaves(_ task: String, _ section: String, to target: FieldValue = .null) -> FieldWrite {
            FieldWrite(.task, task, "section_id", target, previous: .string(section))
        }
        let create = [
            FieldWrite(.section, "a", "name", .string("New"), previous: nil),
            FieldWrite(.section, "a", "project_id", .string("p"), previous: nil),
            FieldWrite(.section, "a", "position", .number(1), previous: nil),
            FieldWrite(.section, "a", "created_at", .milliseconds(5), previous: nil),
            FieldWrite(.section, "a", "deleted_at", .null, previous: nil),
        ]
        #expect(SharedSectionApproval.kind(of: create) == .create)
        #expect(SharedSectionApproval.kind(of: [name]) == .rename(from: "Old"))
        #expect(SharedSectionApproval.kind(of: [position]) == .reorder)
        #expect(SharedSectionApproval.kind(of: [deleted, leaves("t", "a")]) == .delete)
        #expect(SharedSectionApproval.kind(of: StructurePlanner.inverse(of: [deleted], now: .now)) == .restore)

        let mixes: [[FieldWrite]] = [
            [], [name, position], [name, deleted], [position, position], [name, name],
            // Another section's task, a task into another section, a task twice, a task alone.
            [deleted, leaves("t", "b")], [deleted, leaves("t", "a", to: .string("b"))],
            [deleted, leaves("t", "a"), leaves("t", "a")], [leaves("t", "a")], [name, leaves("t", "a")],
            [deleted, FieldWrite(.task, "t", "title", .string("X"), previous: .string("Y"))],
            [deleted, FieldWrite(.section, "b", "deleted_at", .milliseconds(5), previous: .null)],
            [FieldWrite(.section, "a", "color", .string("#fff"), previous: .null)],
            [FieldWrite(.section, "a", "project_id", .string("q"), previous: .string("p"))],
            [FieldWrite(.project, "p", "name", .string("New"), previous: .string("Old"))],
            [FieldWrite(.section, "a", "position", .number(.infinity), previous: .number(1))],
            Array(create.dropLast()), create + [FieldWrite(.section, "a", "color", .null, previous: nil)],
            create + [leaves("t", "b", to: .string("a"))],
        ]
        for writes in mixes { #expect(SharedSectionApproval.kind(of: writes) == nil, "\(writes)") }
    }

    // MARK: - Never asked

    @Test("Sections of a personal project are never asked about, and are sent sealed")
    func personalSections() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        let intents: [StructureIntent] = [
            .createSection("new", projectID: "garden", name: "Shed"), .renameSection("beds", name: "Raised beds"),
            .moveSection("pots", .up), .deleteSection("beds"),
        ]
        for intent in intents {
            let id = try await repository.perform(StructureCommand(intent))
            try await attempt(h, id)
            try await repository.undo(id)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await self.intents(h).isEmpty)
        let names = try await sent(h).filter { $0.entity == "section" && $0.field == "name" }
        #expect(names.count == 3)
        #expect(names.allSatisfy { if case .string(let text) = $0.value { text.hasPrefix("enc:v1:") } else { false } })
    }

    @Test("An ordinary account changes shared sections without a question", arguments: SectionStep.allCases)
    func ordinarySections(step: SectionStep) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await sectioned(confirmer)
        try await h.store.write { tx in try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        let before = try await layout(h)
        let id = try await repository.perform(StructureCommand(step.intent))
        #expect(try await names(h) == step.names)
        #expect(try await h.outbox().map(\.field) == step.fields)
        // Its undo is queued behind it, as before.
        try await repository.undo(id)
        let after = try await layout(h)
        #expect(after.sections == before.sections && after.tasks == before.tasks)
        #expect(after.ops.count == step.fields.count + (step == .create ? 1 : step.fields.count))
        #expect(await confirmer.requests.isEmpty)
        #expect(after.intents.isEmpty)
    }
}

/// How often a confirmer was asked.
private final class AskedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
#endif
