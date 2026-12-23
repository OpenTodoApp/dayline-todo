#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: a shared project itself, from an encrypted account. Another name or colour, another
/// position, archiving and restoring each ask for themselves, with exactly what is written to this
/// one project. So do the undo of a sent change and every redo. An unsent change is taken back on
/// this device. What changed while the user was asked, or since the change, and whatever would
/// also write another project, writes nothing.
extension LiveSharedEditApprovalTests {
    // MARK: - Setup

    private static let red = "#ef4444"
    private static let blue = "#3b82f6"
    private static let sealedName = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"

    /// `session(_:role:kind:)` with every field of renovation as the server sent it: red, last of
    /// the three projects at the top level (garden 1, loft 2, renovation 3), archived or not.
    private func housed(
        _ confirmer: Confirmer, role: String = "admin", isArchived: Bool = false, kind: StoreKind = .inMemory
    ) async throws -> (Harness, LiveRepository) {
        let (h, repository) = try await session(confirmer, role: role, kind: kind)
        try await h.store.write { tx in
            try Self.edit("renovation", in: tx) {
                $0.color = Self.red
                $0.isArchived = isArchived
            }
        }
        return (h, repository)
    }

    /// Stores a project as another member's client wrote it: its registers and its row.
    private static func store(_ project: Project, in tx: any LocalStoreTransaction) throws {
        let fields: [(String, Data)] = [
            ("name", JSONCoding.encode(project.name)), ("color", JSONCoding.encode(project.color)),
            ("position", JSONCoding.encode(project.position)), ("archived", JSONCoding.encode(project.isArchived)),
            ("parent_id", JSONCoding.encode(project.parentID?.rawValue)),
        ]
        for (field, value) in fields {
            let ts = try tx.fieldRegister(.project(project.id), field: field)?.ts ?? 0
            try tx.recordFieldRegister(
                FieldRegister(
                    entity: .project(project.id), field: field, value: value, ts: ts + 1, device: "other-device"))
        }
        try tx.upsertProject(project)
    }

    private static func edit(
        _ id: ProjectID, in tx: any LocalStoreTransaction, _ change: (inout Project) -> Void
    ) throws {
        var project = try #require(try tx.project(id))
        change(&project)
        try store(project, in: tx)
    }

    private static func editMembership(
        in tx: any LocalStoreTransaction, _ change: (inout [ProjectMembership], Int) -> Void
    ) throws {
        var memberships = try TeamDirectory.read(tx)
        let index = try #require(memberships.firstIndex { $0.projectID == "renovation" })
        change(&memberships, index)
        try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
    }

    /// What a change of a project can touch: the live projects, the outbox and the approvals.
    private struct Houses: Equatable, Sendable {
        var projects: [Project]
        var ops: [PendingOp]
        var intents: [SharedIntent]

        var renovation: Project? { projects.first { $0.id == "renovation" } }
    }

    private func houses(_ h: Harness) async throws -> Houses {
        let recorded = try await intents(h)
        return try await h.store.read { tx in
            Houses(
                projects: try tx.liveProjects().sorted { $0.id.rawValue < $1.id.rawValue },
                ops: try tx.pendingOps(.all, limit: nil), intents: recorded)
        }
    }

    /// Confirms every request, and applies `change` to the store while the request `at` is shown.
    private func interrupting(
        _ box: StoreBox, at number: Int = 1,
        by change: @escaping @Sendable (any LocalStoreTransaction) throws -> Void
    ) -> Confirmer {
        let shown = AskedTimes()
        return Confirmer { _ in
            guard let store = box.store else { return false }
            if shown.next() == number { try? await store.write { tx in try change(tx) } }
            return true
        }
    }

    typealias ProjectChange = SharedDisclosureRequest.ProjectChange

    /// A change of renovation.
    enum ProjectStep: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case rename, recolor, renameAndRecolor, reorder, archive, restore

        var testDescription: String { rawValue }

        /// The project is archived before the change.
        var startsArchived: Bool { self == .restore }

        var intent: StructureIntent {
            switch self {
            case .rename: .editProject("renovation", name: " Conversion ", color: nil)
            case .recolor: .editProject("renovation", name: nil, color: LiveSharedEditApprovalTests.blue)
            case .renameAndRecolor:
                .editProject("renovation", name: "Conversion", color: LiveSharedEditApprovalTests.blue)
            case .reorder: .moveProject("renovation", .up)
            case .archive: .archiveProject("renovation")
            case .restore: .unarchiveProject("renovation")
            }
        }

        private static let name = FieldChange<String>(old: "Renovation", new: "Conversion")
        private static let color = FieldChange<String?>(
            old: LiveSharedEditApprovalTests.red, new: LiveSharedEditApprovalTests.blue)
        private static let garden = ProjectChange.Item(id: "garden", name: "Garden")
        private static let loft = ProjectChange.Item(id: "loft", name: "Loft")
        private static let renovation = ProjectChange.Item(id: "renovation", name: "Renovation")

        /// What the change asks as an admin.
        var change: ProjectChange {
            switch self {
            case .rename: Self.asked(.edit(name: Self.name, color: nil))
            case .recolor: Self.asked(.edit(name: nil, color: Self.color))
            case .renameAndRecolor: Self.asked(.edit(name: Self.name, color: Self.color))
            case .reorder: Self.asked(.reorder, order: [Self.garden, Self.renovation, Self.loft])
            case .archive: Self.asked(.archive)
            case .restore: Self.asked(.restore)
            }
        }

        /// What the undo of the sent change asks.
        var undoChange: ProjectChange {
            switch self {
            case .rename: Self.asked(.edit(name: Self.name.inverse, color: nil))
            case .recolor: Self.asked(.edit(name: nil, color: Self.color.inverse))
            case .renameAndRecolor: Self.asked(.edit(name: Self.name.inverse, color: Self.color.inverse))
            case .reorder: Self.asked(.reorder, order: [Self.garden, Self.loft, Self.renovation])
            case .archive: Self.asked(.restore)
            case .restore: Self.asked(.archive)
            }
        }

        private static func asked(_ kind: ProjectChange.Kind, order: [ProjectChange.Item] = []) -> ProjectChange {
            ProjectChange(kind: kind, role: .admin, members: ["u-alex", "u-me"], order: order)
        }

        /// The project's name after the change.
        var title: String {
            switch self {
            case .rename, .renameAndRecolor: "Conversion"
            case .recolor, .reorder, .archive, .restore: "Renovation"
            }
        }

        /// The fields written, in their order.
        var fields: [String] {
            switch self {
            case .rename: ["name"]
            case .recolor: ["color"]
            case .renameAndRecolor: ["name", "color"]
            case .reorder: ["position"]
            case .archive, .restore: ["archived"]
            }
        }

        func apply(to project: inout Project) {
            switch self {
            case .rename: project.name = "Conversion"
            case .recolor: project.color = LiveSharedEditApprovalTests.blue
            case .renameAndRecolor:
                project.name = "Conversion"
                project.color = LiveSharedEditApprovalTests.blue
            case .reorder: project.position = 1.5
            case .archive: project.isArchived = true
            case .restore: project.isArchived = false
            }
        }
    }

    /// Checks that the ops of `request` are queued as they were shown, on renovation alone and each
    /// with an approval of its own, and that the whole outbox can be sent.
    private func expectQueued(_ h: Harness, _ request: SharedDisclosureRequest, role: String = "admin") async throws {
        let ops = try await h.store.pendingOps(.command(request.commandID), limit: nil)
        #expect(!ops.isEmpty && ops.allSatisfy { $0.entity == .project("renovation") })
        #expect(request.contentRevision.allSatisfy { $0.entity == .project && $0.id == "renovation" })
        #expect(ops.map(\.field) == request.contentRevision.map(\.field))
        #expect(ops.map(\.value) == request.contentRevision.map { LocalStructure.value($0.value) })
        let recorded = try await intents(h)
        #expect(recorded.allSatisfy { $0.projectID == "renovation" && $0.origin == .shared && $0.ownerID == "u-alex" })
        #expect(Set(ops.map(\.id.rawValue)).isSubset(of: recorded.map(\.opID)))
        let outbox = try await h.outbox()
        #expect(recorded.count == outbox.count)
        #expect(try await sent(h, role: role).count == outbox.count)
    }

    // MARK: - One change

    @Test(
        "A change of a shared project is asked about once with exactly what is written, recorded alone and sent readable",
        arguments: ProjectStep.allCases, StoreKind.allCases)
    func approvedProject(step: ProjectStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, isArchived: step.startsArchived, kind: kind)
        var expected = try await houses(h).projects
        let command = StructureCommand(step.intent)
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.operation == .changeProject(step.change))
        #expect(request.commandID == command.id && request.title == step.title && request.taskID == "")
        #expect(request.sourceProjectID == "renovation" && request.destinationProjectID == "renovation")
        #expect(request.destinationName == "Renovation" && request.ownerID == "u-alex")
        #expect(request.accountID == "home" && request.user == "u-me")
        #expect(request.taskCount == 0 && request.names == .init() && request.contents.isEmpty)
        #expect(request.contentRevision.map(\.field) == step.fields)
        #expect(request.contentRevision.allSatisfy { $0.previous != nil })
        try await expectQueued(h, request)
        // Only this project changed, and only as shown.
        for index in expected.indices where expected[index].id == "renovation" { step.apply(to: &expected[index]) }
        #expect(try await houses(h).projects == expected)
        let values = try await sent(h, role: "admin").map(\.value)
        #expect(!values.contains { if case .string(let text) = $0 { text.hasPrefix("enc:") } else { false } })

        // The same command again is not a second change.
        try await repository.perform(command)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().count == step.fields.count)
    }

    @Test("Owners are asked as well, with their role")
    func projectOwner() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, role: "owner")
        try await repository.perform(StructureCommand(ProjectStep.rename.intent))
        let request = try #require(await confirmer.requests.first)
        guard case .changeProject(let change) = request.operation else {
            Issue.record("Expected a project change")
            return
        }
        #expect(change.role == .owner)
        try await expectQueued(h, request, role: "owner")
    }

    @Test("A change that changes nothing asks nothing")
    func unchangedProject() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        try await repository.perform(
            StructureCommand(.editProject("renovation", name: " Renovation ", color: Self.red)))
        try await repository.perform(StructureCommand(.unarchiveProject("renovation")))
        await #expect(throws: StructureError.cannotMove) {
            try await repository.perform(StructureCommand(.moveProject("renovation", .down)))
        }
        await #expect(throws: StructureError.emptyName) {
            try await repository.perform(StructureCommand(.editProject("renovation", name: "  ", color: nil)))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: - Undo and redo

    @Test(
        "The undo of a sent project change and its redo each ask again and are sent",
        arguments: ProjectStep.allCases, StoreKind.allCases)
    func sentProjectUndo(step: ProjectStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, isArchived: step.startsArchived, kind: kind)
        let before = try await houses(h).projects
        let id = try await repository.perform(StructureCommand(step.intent))
        let after = try await houses(h).projects
        try await attempt(h, id)

        let undo = try await repository.undo(id)
        var requests = await confirmer.requests
        try #require(requests.count == 2)
        #expect(requests[1].operation == .changeProject(step.undoChange) && requests[1].commandID == undo)
        #expect(requests[1].contentRevision.map(\.field) == step.fields.reversed())
        try await expectQueued(h, requests[1])
        #expect(try await houses(h).projects == before)
        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }

        // Not even while the undo is unsent does a redo go without a question.
        let redo = try await repository.undo(undo)
        requests = await confirmer.requests
        try #require(requests.count == 3)
        #expect(requests[2].operation == .changeProject(step.change) && requests[2].commandID == redo)
        #expect(requests[2].title == step.title)
        try await expectQueued(h, requests[2])
        #expect(try await houses(h).projects == after)
    }

    @Test(
        "The undo of an unsent project change drops it here without asking, and its redo asks",
        arguments: ProjectStep.allCases, StoreKind.allCases)
    func unsentProjectUndo(step: ProjectStep, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, isArchived: step.startsArchived, kind: kind)
        let before = try await houses(h)
        let id = try await repository.perform(StructureCommand(step.intent))
        let after = try await houses(h).projects

        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await houses(h) == before, "No op, approval or row is left")

        let redo = try await repository.undo(undo)
        let requests = await confirmer.requests
        try #require(requests.count == 2)
        #expect(requests[1].operation == requests[0].operation && requests[1].commandID == redo)
        #expect(requests[1].contentRevision == requests[0].contentRevision)
        try await expectQueued(h, requests[1])
        #expect(try await houses(h).projects == after)

        try await repository.undo(redo)
        #expect(await confirmer.requests.count == 2)
        #expect(try await houses(h) == before)
    }

    @Test("The first colour can be dropped while it is unsent, but not taken away once it was sent")
    func firstColor() async throws {
        let confirmer = Confirmer()
        // As `session` leaves it: the server never sent a colour or an archived state.
        let (h, repository) = try await session(confirmer, role: "admin")
        let before = try await houses(h)
        try #require(before.renovation?.color == nil)
        for intent in [ProjectStep.recolor.intent, ProjectStep.archive.intent] {
            let id = try await repository.perform(StructureCommand(intent))
            try await repository.undo(id)
            #expect(try await houses(h) == before)
        }
        #expect(await confirmer.requests.count == 2)

        let id = try await repository.perform(StructureCommand(ProjectStep.recolor.intent))
        let request = try #require(await confirmer.requests.last)
        guard case .changeProject(let change) = request.operation else {
            Issue.record("Expected a project change")
            return
        }
        #expect(change.kind == .edit(name: nil, color: FieldChange(old: nil, new: Self.blue)))
        try await attempt(h, id)
        let sent = try await houses(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.inverseUnsupported) { try await repository.undo(id) }
        }
        #expect(await confirmer.requests.count == 3)
        #expect(try await houses(h) == sent)
    }

    @Test("Undo never writes over a later change of the same project, sent or not", arguments: [true, false])
    func laterProjectRename(isSent: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        let first = try await repository.perform(StructureCommand(ProjectStep.rename.intent))
        if isSent { try await attempt(h, first) }
        let second = try await repository.perform(
            StructureCommand(.editProject("renovation", name: "Extension", color: nil)))
        let before = try await houses(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(first) }
        #expect(await confirmer.requests.count == 2, "Nobody is asked about it")
        #expect(try await houses(h) == before)

        // In the other order both can be taken back.
        try await repository.undo(second)
        #expect(try await houses(h).renovation?.name == "Conversion")
        try await repository.undo(first)
        #expect(try await houses(h).renovation?.name == "Renovation")
        #expect(await confirmer.requests.count == (isSent ? 3 : 2))
    }

    /// What somebody else did since a sent change that is then undone.
    enum StaleProject: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renamed, recolored, moved, restored, archived, deleted, owner, unshared, editor, nested

        var testDescription: String { rawValue }

        var step: ProjectStep {
            switch self {
            case .renamed, .recolored: .renameAndRecolor
            case .moved: .reorder
            case .restored: .archive
            case .archived, .deleted, .owner, .unshared, .editor, .nested: .rename
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .renamed: try Tests.edit("renovation", in: tx) { $0.name = "Extension" }
            case .recolored: try Tests.edit("renovation", in: tx) { $0.color = "#22c55e" }
            case .moved: try Tests.edit("renovation", in: tx) { $0.position = 9 }
            case .restored: try Tests.edit("renovation", in: tx) { $0.isArchived = false }
            case .archived: try Tests.edit("renovation", in: tx) { $0.isArchived = true }
            case .deleted: try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate)
            case .owner: try Tests.editMembership(in: tx) { $0[$1].ownerID = "u-sam" }
            case .unshared: try Tests.editMembership(in: tx) { $0.remove(at: $1) }
            case .editor: try Tests.editMembership(in: tx) { $0[$1].role = .editor }
            case .nested: try Tests.edit("renovation", in: tx) { $0.parentID = "loft" }
            }
        }
    }

    @Test(
        "An undo of a project change that no longer fits is refused without asking and stays available",
        arguments: StaleProject.allCases)
    func staleProjectUndo(stale: StaleProject) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        let id = try await repository.perform(StructureCommand(stale.step.intent))
        try await attempt(h, id)
        try await h.store.write { tx in try stale.apply(in: tx) }
        let before = try await houses(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await houses(h) == before)
    }

    @Test("A project change that was discarded is not undone")
    func discardedProject() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        let id = try await repository.perform(StructureCommand(ProjectStep.rename.intent))
        try await h.store.write { tx in
            try tx.removePendingOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
            try tx.cancelIfEmpty([id])
        }
        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: - No approval

    @Test(
        "Declining a project change writes nothing, and one answer never covers the next",
        arguments: ProjectStep.allCases)
    func declinedProject(step: ProjectStep) async throws {
        let refusing = Confirmer { _ in false }
        let (h, repository) = try await housed(refusing, isArchived: step.startsArchived)
        let before = try await houses(h)
        let command = StructureCommand(step.intent)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        }
        #expect(await refusing.requests.map(\.commandID) == [command.id, command.id])
        #expect(try await houses(h) == before)

        // An answer about another project is no answer about this one, nor about its undo.
        let shown = AskedTimes()
        let once = Confirmer { _ in shown.next() == 1 }
        let (other, second) = try await housed(once, isArchived: step.startsArchived)
        let id = try await second.perform(StructureCommand(.editProject("loft", name: "Attic", color: nil)))
        try await attempt(other, id)
        let renamed = try await houses(other)
        await #expect(throws: SharedDisclosureError.declined) { try await second.perform(command) }
        await #expect(throws: SharedDisclosureError.declined) { try await second.undo(id) }
        await #expect(throws: SharedDisclosureError.declined) { try await second.undo(id) }
        #expect(await once.requests.count == 4)
        #expect(try await houses(other) == renamed)
    }

    @Test("A project change cancelled while the user is asked is not written, whatever they answer")
    func cancelledProject() async throws {
        let (asked, continuation) = AsyncStream.makeStream(of: Void.self)
        let confirmer = Confirmer { _ in
            continuation.yield()
            // Answers only once the caller has given up.
            while !Task.isCancelled { await Task.yield() }
            return true
        }
        let (h, repository) = try await housed(confirmer)
        let before = try await houses(h)
        let command = StructureCommand(ProjectStep.archive.intent)
        let change = Task { try await repository.perform(command) }
        for await _ in asked { break }
        change.cancel()
        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(await confirmer.requests.count == 1)
        #expect(try await houses(h) == before)
    }

    /// What happens while the user is asked about renovation.
    enum ProjectMeantime: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renamed, recolored, archived, deleted, nested, owner, role, editor, joined, unshared, account
        case siblingRenamed, siblingMoved, siblingAdded, subprojectAdded

        var testDescription: String { rawValue }

        var step: ProjectStep {
            switch self {
            case .recolored: .recolor
            case .siblingRenamed, .siblingMoved, .siblingAdded: .reorder
            case .subprojectAdded: .archive
            default: .rename
            }
        }

        /// The planner's own reason, else ``SharedDisclosureError/changed``.
        var refusal: StructureError? {
            switch self {
            case .deleted: .notFound
            case .editor: .notAllowed
            default: nil
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .renamed: try Tests.edit("renovation", in: tx) { $0.name = "Extension" }
            case .recolored: try Tests.edit("renovation", in: tx) { $0.color = "#22c55e" }
            case .archived: try Tests.edit("renovation", in: tx) { $0.isArchived = true }
            case .deleted: try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate)
            case .nested: try Tests.edit("renovation", in: tx) { $0.parentID = "loft" }
            case .owner: try Tests.editMembership(in: tx) { $0[$1].ownerID = "u-sam" }
            case .role: try Tests.editMembership(in: tx) { $0[$1].role = .owner }
            case .editor: try Tests.editMembership(in: tx) { $0[$1].role = .editor }
            case .joined:
                try Tests.editMembership(in: tx) {
                    $0[$1].members.append(ProjectMember(id: "u-sam", name: "Sam", role: .viewer))
                }
            case .unshared: try Tests.editMembership(in: tx) { $0.remove(at: $1) }
            case .account: try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
            case .siblingRenamed: try Tests.edit("garden", in: tx) { $0.name = "Allotment" }
            case .siblingMoved: try Tests.edit("loft", in: tx) { $0.position = 1.25 }
            case .siblingAdded: try Tests.store(Project(id: "shed", name: "Shed", position: 9), in: tx)
            case .subprojectAdded:
                try Tests.store(Project(id: "shed", name: "Shed", position: 9, parentID: "renovation"), in: tx)
            }
        }
    }

    @Test(
        "What changes while the user is asked refuses the whole project change", arguments: ProjectMeantime.allCases,
        StoreKind.allCases)
    func interruptedProject(meantime: ProjectMeantime, kind: StoreKind) async throws {
        let box = StoreBox()
        let confirmer = interrupting(box) { tx in try meantime.apply(in: tx) }
        let (h, repository) = try await housed(confirmer, kind: kind)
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
    func interruptedProjectUndo() async throws {
        let box = StoreBox()
        let confirmer = interrupting(box, at: 2) { tx in
            try Self.edit("renovation", in: tx) { $0.name = "Extension" }
        }
        let (h, repository) = try await housed(confirmer)
        box.store = h.store
        let id = try await repository.perform(StructureCommand(ProjectStep.rename.intent))
        try await attempt(h, id)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await h.outbox().map(\.commandID) == [id])
        #expect(try await houses(h).renovation?.name == "Extension")
    }

    // MARK: - Refused before asking

    @Test("Nobody is asked with a role that may not change the project", arguments: ["editor", "viewer", "guest"])
    func projectWithoutRights(role: String) async throws {
        for step in ProjectStep.allCases {
            let confirmer = Confirmer()
            let (h, repository) = try await housed(confirmer, role: role, isArchived: step.startsArchived)
            let before = try await houses(h)
            await #expect(throws: StructureError.notAllowed) {
                try await repository.perform(StructureCommand(step.intent))
            }
            #expect(await confirmer.requests.isEmpty)
            #expect(try await houses(h) == before)
        }
    }

    /// Something of renovation that cannot be shown or proven.
    enum UnclearProject: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case archived, ownerUnknown, roleUnknown, sealed, siblingSealed, underShared, underPersonal

        var testDescription: String { rawValue }

        var steps: [ProjectStep] {
            switch self {
            // It has to be restored first. It is in no list either, so it has no place to change.
            case .archived: [.rename, .recolor, .renameAndRecolor]
            // The planner refuses to write over an encrypted name (`sealedProject`).
            case .sealed: [.recolor, .reorder, .archive, .restore]
            case .siblingSealed: [.reorder]
            default: ProjectStep.allCases
            }
        }

        /// A project under another one spans both, which this app can't change yet whatever the
        /// role. The others keep the reason they had.
        var refusal: StructureError {
            switch self {
            case .underShared, .underPersonal: .unsupported
            default: .notAllowed
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .archived: try Tests.edit("renovation", in: tx) { $0.isArchived = true }
            case .ownerUnknown: try Tests.editMembership(in: tx) { $0[$1].ownerID = nil }
            case .roleUnknown: try Tests.editMembership(in: tx) { $0[$1].role = nil }
            case .sealed: try Tests.edit("renovation", in: tx) { $0.name = Tests.sealedName }
            case .siblingSealed: try Tests.edit("garden", in: tx) { $0.name = Tests.sealedName }
            // Only the register: the row would also change the list a move takes place in.
            case .underShared: try Self.nest(under: "loft", in: tx)
            case .underPersonal: try Self.nest(under: "garden", in: tx)
            }
        }

        private static func nest(under parent: String, in tx: any LocalStoreTransaction) throws {
            try tx.recordFieldRegister(
                FieldRegister(
                    entity: .project("renovation"), field: "parent_id", value: JSONCoding.encode(parent), ts: 5,
                    device: "other-device"))
        }
    }

    @Test(
        "What cannot be shown or proven of a project is refused before anyone is asked",
        arguments: UnclearProject.allCases)
    func unclearProject(unclear: UnclearProject) async throws {
        for step in unclear.steps {
            let confirmer = Confirmer()
            let (h, repository) = try await housed(confirmer, isArchived: step.startsArchived)
            try await h.store.write { tx in try unclear.apply(in: tx) }
            let before = try await houses(h)
            await #expect(throws: unclear.refusal) {
                try await repository.perform(StructureCommand(step.intent))
            }
            #expect(await confirmer.requests.isEmpty)
            #expect(try await houses(h) == before)
        }
    }

    @Test("An encrypted project name is never written over, and none is entered")
    func sealedProject() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        await #expect(throws: StructureError.reservedName) {
            try await repository.perform(StructureCommand(.editProject("renovation", name: "enc:v1:x", color: nil)))
        }
        try await h.store.write { tx in try Self.edit("renovation", in: tx) { $0.name = Self.sealedName } }
        let before = try await houses(h)
        await #expect(throws: StructureError.protectedName) {
            try await repository.perform(StructureCommand(ProjectStep.rename.intent))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await houses(h) == before)
    }

    // MARK: - Other projects

    /// Puts an active sub-project under renovation: loft, which is shared, or a personal one.
    private func addSubproject(_ h: Harness, isShared: Bool) async throws {
        try await h.store.write { tx in
            if isShared {
                try Self.edit("loft", in: tx) { $0.parentID = "renovation" }
            } else {
                try Self.store(Project(id: "shed", name: "Shed", position: 9, parentID: "renovation"), in: tx)
            }
        }
    }

    @Test(
        "Archiving a project with an active sub-project is refused as a whole, and not for the role",
        arguments: [true, false], ["owner", "admin"])
    func archivedSubprojects(isShared: Bool, role: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, role: role)
        try await addSubproject(h, isShared: isShared)
        let before = try await houses(h)
        await #expect(throws: StructureError.unsupported) {
            try await repository.perform(StructureCommand(ProjectStep.archive.intent))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await houses(h) == before)

        // An ordinary account still archives both.
        try await h.store.write { tx in try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        try await repository.perform(StructureCommand(ProjectStep.archive.intent))
        #expect(try await h.outbox().map(\.field) == ["archived", "archived"])
        #expect(await confirmer.requests.isEmpty)
    }

    @Test(
        "A role that may not change the project stays the reason, also with a sub-project",
        arguments: ["editor", "viewer", "guest"], [true, false])
    func subprojectsWithoutRights(role: String, isEncrypted: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, role: role)
        try await addSubproject(h, isShared: true)
        if !isEncrypted {
            try await h.store.write { tx in try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        }
        let before = try await houses(h)
        let changes: [StructureIntent] = [
            ProjectStep.archive.intent, ProjectStep.rename.intent, .moveProject("loft", .up),
            .createProject("new", name: "Roof", color: Self.red, parentID: "renovation", workspaceID: nil),
        ]
        for intent in changes {
            await #expect(throws: StructureError.notAllowed) {
                try await repository.perform(StructureCommand(intent))
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await houses(h) == before)
    }

    @Test("A shared sub-project the role may not change stays the reason not to delete its parent")
    func deletedParent() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, role: "viewer")
        try await h.store.write { tx in try Self.edit("loft", in: tx) { $0.parentID = "garden" } }
        let before = try await houses(h)
        await #expect(throws: StructureError.notAllowed) {
            try await repository.perform(StructureCommand(.deleteProject("garden")))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await houses(h) == before)
    }

    @Test("Restoring a project leaves its archived sub-project alone")
    func restoredParent() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, isArchived: true)
        try await h.store.write { tx in
            try Self.edit("loft", in: tx) {
                $0.parentID = "renovation"
                $0.isArchived = true
            }
        }
        try await repository.perform(StructureCommand(ProjectStep.restore.intent))
        try await expectQueued(h, try #require(await confirmer.requests.first))
        #expect(try await h.outbox().count == 1)
        let projects = try await houses(h).projects
        #expect(projects.first { $0.id == "loft" }?.isArchived == true)
        #expect(projects.first { $0.id == "renovation" }?.isArchived == false)
    }

    /// A move that has to renumber another project, because no number fits between the two.
    enum Renumbering: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The shared project moves, and a personal one with it.
        case sharedMove
        /// The personal project moves, and a shared one with it.
        case personalMove

        var testDescription: String { rawValue }

        var positions: [(ProjectID, Double)] {
            switch self {
            case .sharedMove: [("garden", 1_000), ("loft", 1_000), ("renovation", 2_000)]
            case .personalMove: [("garden", 500), ("loft", 2_000), ("renovation", 2_000)]
            }
        }

        var intent: StructureIntent {
            switch self {
            case .sharedMove: .moveProject("renovation", .before("loft"))
            case .personalMove: .moveProject("garden", .after("loft"))
            }
        }
    }

    @Test("A move that would renumber another project is refused as a whole", arguments: Renumbering.allCases)
    func renumberedProjects(move: Renumbering) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        try await h.store.write { tx in
            for (id, position) in move.positions { try Self.edit(id, in: tx) { $0.position = position } }
        }
        let before = try await houses(h)
        await #expect(throws: StructureError.unsupported) {
            try await repository.perform(StructureCommand(move.intent))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await houses(h) == before)

        // On an ordinary account the same move writes both projects.
        try await h.store.write { tx in try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        try await repository.perform(StructureCommand(move.intent))
        #expect(try await h.outbox().count == 2)
    }

    @Test("Only one whole change of the one project has an approval")
    func ambiguousProjectWrites() {
        func write(_ field: String, _ value: FieldValue, from previous: FieldValue?, id: String = "p") -> FieldWrite {
            FieldWrite(.project, id, field, value, previous: previous)
        }
        func kind(_ writes: [FieldWrite]) -> ProjectChange.Kind? {
            SharedProjectApproval.kind(of: writes, project: "p")
        }
        let name = write("name", .string("New"), from: .string("Old"))
        let color = write("color", .string("#fff"), from: .string("#000"))
        let position = write("position", .number(2), from: .number(1))
        let archived = write("archived", .bool(true), from: .bool(false))
        let names = FieldChange<String>(old: "Old", new: "New")
        let colors = FieldChange<String?>(old: "#000", new: "#fff")
        #expect(kind([name]) == .edit(name: names, color: nil))
        #expect(kind([color]) == .edit(name: nil, color: colors))
        #expect(kind([name, color]) == .edit(name: names, color: colors))
        #expect(kind([color, name]) == .edit(name: names, color: colors))
        let firstColor = FieldChange<String?>(old: nil, new: "#fff")
        #expect(kind([write("color", .string("#fff"), from: .null)]) == .edit(name: nil, color: firstColor))
        #expect(kind([position]) == .reorder)
        #expect(kind([archived]) == .archive)
        #expect(kind(StructurePlanner.inverse(of: [archived], now: .now)) == .restore)

        let refused: [[FieldWrite]] = [
            [], [name, position], [name, archived], [position, archived], [name, name], [color, position],
            // Another project, alone or beside this one, and another entity.
            [write("name", .string("New"), from: .string("Old"), id: "q")],
            [archived, write("archived", .bool(true), from: .bool(false), id: "q")],
            [position, write("position", .number(3), from: .number(2), id: "q")],
            [FieldWrite(.section, "p", "name", .string("New"), previous: .string("Old"))],
            // What this approval is not for.
            [write("parent_id", .string("q"), from: .null)], [write("workspace_id", .string("w"), from: .null)],
            [write("deleted_at", .milliseconds(5), from: .null)],
            [write("description", .string("x"), from: .string(""))],
            [name, write("parent_id", .null, from: .string("q"))],
            // A new project, a value of the wrong kind, one that takes the colour away or cannot be shown.
            [write("name", .string("New"), from: nil)], [write("name", .null, from: .string("Old"))],
            [write("color", .null, from: .string("#000"))], [write("color", .string(""), from: .string("#000"))],
            [write("color", .string("enc:v1:x"), from: .string("#000"))],
            [write("position", .number(.infinity), from: .number(1))],
            [write("archived", .number(1), from: .bool(false))],
            // Nothing changes.
            [write("name", .string("Old"), from: .string("Old"))], [write("archived", .bool(true), from: .bool(true))],
        ]
        for writes in refused { #expect(kind(writes) == nil, "\(writes)") }
    }

    // MARK: - Never asked

    @Test("A personal project is never asked about, and its name is sent sealed")
    func personalProject() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer)
        let changes: [StructureIntent] = [
            .editProject("garden", name: "Allotment", color: Self.blue), .moveProject("garden", .down),
            .archiveProject("garden"),
        ]
        for intent in changes {
            let id = try await repository.perform(StructureCommand(intent))
            try await attempt(h, id)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await intents(h).isEmpty)
        let ops = try await sent(h, role: "admin")
        #expect(ops.allSatisfy { $0.entity == "project" && $0.entityId == "garden" })
        let name = try #require(ops.first { $0.field == "name" })
        guard case .string(let text) = name.value else {
            Issue.record("Expected a sealed name")
            return
        }
        #expect(text.hasPrefix("enc:v1:"))
    }

    @Test("An ordinary account changes a shared project without a question", arguments: ProjectStep.allCases)
    func ordinaryProject(step: ProjectStep) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await housed(confirmer, isArchived: step.startsArchived)
        try await h.store.write { tx in try tx.setSyncMetadata(nil, for: AccountBoundDatabase.encryptionMarker) }
        let before = try await houses(h)
        let id = try await repository.perform(StructureCommand(step.intent))
        #expect(try await h.outbox().map(\.field) == step.fields)
        // Its undo is queued behind it, as before.
        try await repository.undo(id)
        let after = try await houses(h)
        #expect(after.projects == before.projects)
        #expect(after.ops.count == 2 * step.fields.count)
        #expect(await confirmer.requests.isEmpty)
        #expect(after.intents.isEmpty)
    }
}

/// How often a confirmer was asked.
private final class AskedTimes: @unchecked Sendable {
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
