#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// A change of a section that was made in a shared project of an encrypted session, or the undo
/// of one (issue #81).
struct SharedSectionStep: Sendable, Equatable {
    var account: SharedIntentAccount
    var projectID: ProjectID
    var ownerID: String
    var sectionID: SectionID
    /// Set when the step only dropped unsent writes on this device: those writes, which its
    /// undo asks about again.
    var dropped: [FieldWrite]?
    /// Set when the step is the undo or redo of a change that sync may have sent. It is never
    /// dropped on this device, so taking it back asks, as for a shared task.
    var isInverse = false
}

/// The approval of exactly the section writes the user was shown, for one command in one shared
/// project (issue #81). Another command, its undo and its redo never inherit it. The sync engine
/// checks the current access again before anything is sent.
///
/// What can be approved is decided by the writes, not by the command: a new section, another
/// name, new positions, a deletion that takes the open tasks out, or a deleted section that
/// comes back with them (``kind(of:)``).
struct SharedSectionApproval: Sendable {
    typealias Change = SharedDisclosureRequest.SectionChange
    typealias Item = Change.Item

    let gate: SharedDisclosureGate
    let confirmed: SharedDisclosureRequest

    var writes: [FieldWrite] { confirmed.contentRevision }
    var account: SharedIntentAccount { gate.account }

    /// The roles that may change sections. The planner refuses a viewer; the server decides any
    /// role this client doesn't know, so nobody is asked with one.
    private static let editingRoles: Set<ProjectRole> = [.owner, .admin, .editor]

    /// The section `intent` changes; `nil` for any other intent.
    static func sectionID(of intent: StructureIntent) -> SectionID? {
        switch intent {
        case let .createSection(id, _, _), let .renameSection(id, _), let .deleteSection(id), let .moveSection(id, _):
            id
        default: nil
        }
    }

    // MARK: - Request

    /// What the user is asked before `writes` are queued as `commandID`, or `nil` when they have
    /// no approval, so that writing them is refused (``EncryptedWriteGuard``):
    /// - they are not a change of sections alone (``kind(of:)``), or not of one shared project
    ///   that is live, not archived and has a known owner,
    /// - the user's role in it is not known to allow it,
    /// - they replace anything but what is stored now,
    /// - a name that has to be shown is encrypted or empty,
    /// - a deletion does not take exactly the open tasks out of the section, or a task that has
    ///   to move is not a live task of the project, or
    /// - the memberships, the project or an entity is not proven to be the project's, and only
    ///   its (``EncryptedScopeResolver``).
    ///
    /// Built again in the write transaction. Any difference writes nothing.
    static func request(
        _ writes: [FieldWrite], section id: SectionID, commandID: CommandID, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest? {
        guard try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil, let kind = Self.kind(of: writes),
            let place = try Self.place(of: id, kind: kind, writes: writes, in: tx),
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == place.project }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty,
            let role = membership.role, editingRoles.contains(role),
            try tx.projectDeletedAt(place.project) == nil, let project = try tx.project(place.project),
            !project.isArchived, isReadable(project.name), isReadable(place.name),
            try writes.allSatisfy({ try $0.previous == stored($0, in: tx) }),
            try isProven(writes, in: place.project, user: gate.user, tx: tx)
        else { return nil }
        var change = Change(kind: kind, sectionID: id)
        switch kind {
        case .create: break
        // A section without a name can get one.
        case .rename(let name): guard !EncryptedValue.isEncrypted(name) else { return nil }
        case .reorder:
            guard let order = try Self.order(after: writes, in: place.project, tx: tx) else { return nil }
            change.order = order
        case .delete, .restore:
            guard let tasks = try Self.tasks(of: writes, section: id, in: place.project, tx: tx) else { return nil }
            change.tasks = tasks
        }
        return SharedDisclosureRequest(
            operation: .changeSection(change), accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: commandID, taskID: TaskID(""), sourceProjectID: place.project,
            destinationProjectID: place.project, ownerID: owner, title: place.name, taskCount: change.tasks.count,
            destinationName: project.name, contentRevision: writes)
    }

    /// What `writes` do, or `nil` for anything but one complete change of sections: a mix, a
    /// field twice, or a value of the wrong kind has no approval.
    static func kind(of writes: [FieldWrite]) -> Change.Kind? {
        let sections = writes.filter { $0.entity == .section }
        let tasks = writes.filter { $0.entity == .task }
        guard let first = sections.first, sections.count + tasks.count == writes.count,
            Set(tasks.map(\.id)).count == tasks.count
        else { return nil }
        if first.previous == nil {
            let fields = Dictionary(sections.map { ($0.field, $0.value) }, uniquingKeysWith: { a, _ in a })
            guard tasks.isEmpty, sections.allSatisfy({ $0.id == first.id && $0.previous == nil }),
                sections.count == fields.count,
                Set(fields.keys) == ["name", "project_id", "position", "created_at", "deleted_at"],
                case .string? = fields["name"], case .string? = fields["project_id"],
                case .number? = fields["position"], case .milliseconds? = fields["created_at"],
                fields["deleted_at"] == FieldValue.null
            else { return nil }
            return .create
        }
        if tasks.isEmpty, first.field == "position" {
            guard Set(sections.map(\.id)).count == sections.count,
                sections.allSatisfy({ write in
                    guard write.field == "position", case .number(let new) = write.value,
                        case .number? = write.previous
                    else { return false }
                    return new.isFinite
                })
            else { return nil }
            return .reorder
        }
        guard sections.count == 1 else { return nil }
        let section = FieldValue.string(first.id)
        switch (first.field, first.previous, first.value) {
        case ("name", .string(let old)?, .string(let new)) where tasks.isEmpty && old != new:
            return .rename(from: old)
        case ("deleted_at", .null?, .milliseconds):
            let leave = tasks.allSatisfy { $0.field == "section_id" && $0.value == .null && $0.previous == section }
            return leave ? .delete : nil
        case ("deleted_at", .milliseconds?, .null):
            let enter = tasks.allSatisfy { $0.field == "section_id" && $0.value == section && $0.previous == .null }
            return enter ? .restore : nil
        default: return nil
        }
    }

    /// The project of the section and its name after the change; `nil` when the section is not
    /// there as `kind` needs it. A new one must not be known here in any way.
    private static func place(
        of id: SectionID, kind: Change.Kind, writes: [FieldWrite],
        in tx: any LocalStoreTransaction
    ) throws -> (project: ProjectID, name: String)? {
        func written(_ field: String) -> String? {
            guard case .string(let text)? = writes.first(where: { $0.field == field })?.value else { return nil }
            return text
        }
        let row = try tx.section(id)
        switch kind {
        case .create:
            let section = EntityRef.section(id)
            guard writes.allSatisfy({ $0.id == id.rawValue }), row == nil, let project = written("project_id"),
                let name = written("name"), try tx.fieldRegisters(of: section).isEmpty,
                try tx.pendingOps(.entity(section), limit: 1).isEmpty
            else { return nil }
            return (ProjectID(project), name)
        case .rename:
            guard writes.allSatisfy({ $0.id == id.rawValue }), let row, row.deletedAt == nil,
                let name = written("name")
            else { return nil }
            return (row.projectID, name)
        case .reorder:
            guard let row, row.deletedAt == nil else { return nil }
            return (row.projectID, row.name)
        case .delete, .restore:
            guard writes.contains(where: { $0.entity == .section && $0.id == id.rawValue }), let row else {
                return nil
            }
            return (row.projectID, row.name)
        }
    }

    /// The value a write replaces, as stored now; `nil` for a section that is not there.
    private static func stored(_ write: FieldWrite, in tx: any LocalStoreTransaction) throws -> FieldValue? {
        if write.entity == .task {
            return try tx.task(TaskID(write.id)).map { FieldValue.optional($0.sectionID?.rawValue) }
        }
        guard let row = try tx.section(SectionID(write.id)) else { return nil }
        switch write.field {
        case "name": return .string(row.name)
        case "position": return .number(row.position)
        case "deleted_at": return row.deletedAt.map(FieldValue.date) ?? .null
        default: return nil
        }
    }

    /// Every live section of `project` in its order after `writes`; `nil` when one of them has
    /// no name to show, or when `writes` move a section that is not among them.
    private static func order(
        after writes: [FieldWrite], in project: ProjectID, tx: any LocalStoreTransaction
    ) throws -> [Item]? {
        let rows = try tx.allSections().filter { $0.projectID == project && $0.deletedAt == nil }
        var positions = Dictionary(rows.map { ($0.id.rawValue, $0.position) }, uniquingKeysWith: { a, _ in a })
        for write in writes {
            guard case .number(let position) = write.value, positions[write.id] != nil else { return nil }
            positions[write.id] = position
        }
        let names = Dictionary(rows.map { ($0.id.rawValue, $0.name) }, uniquingKeysWith: { a, _ in a })
        guard names.values.allSatisfy(isReadable) else { return nil }
        return ManualOrder.sorted(positions.map { ManualOrder.Item(id: $0.key, position: $0.value) })
            .map { Item(id: $0.id, name: names[$0.id] ?? "") }
    }

    /// The tasks `writes` take out of the section or put back, in their order; `nil` when one
    /// is not a live task of `project` with a readable title. A deletion must take out every
    /// open task, so one that was added since the writes were planned refuses it. Completed
    /// tasks keep the deleted section, as on every account.
    private static func tasks(
        of writes: [FieldWrite], section: SectionID, in project: ProjectID, tx: any LocalStoreTransaction
    ) throws -> [Item]? {
        let moved = writes.filter { $0.entity == .task }
        let isDeletion = writes.contains { $0.entity == .section && $0.value != .null }
        if isDeletion {
            let open = try tx.tasks(inSection: section).filter { !$0.isDeleted && !$0.isCompleted }
            guard Set(open.map(\.id.rawValue)) == Set(moved.map(\.id)) else { return nil }
        }
        var tasks: [Item] = []
        for write in moved {
            guard let task = try tx.task(TaskID(write.id)), !task.isDeleted, task.projectID == project,
                !task.isTitleEncrypted
            else { return nil }
            tasks.append(Item(id: write.id, name: task.title))
        }
        return tasks
    }

    /// Whether every write is proven to go to `project` and to no other audience, as the ledger
    /// and the transport check it later. Nobody is asked about a change that is then refused.
    /// Also asked for a change of the project itself (``SharedProjectApproval``).
    static func isProven(
        _ writes: [FieldWrite], in project: ProjectID, user: String, tx: any LocalStoreTransaction
    ) throws -> Bool {
        let ops = try writes.enumerated().map { index, write in
            SyncOp(
                id: "write-\(index)", entity: write.entity.rawValue, entityId: write.id, field: write.field,
                value: try JSONDecoder().decode(JSONValue.self, from: LocalStructure.value(write.value)), ts: 1,
                device: "")
        }
        let resolution = try EncryptedScopeResolver.resolve(ops, owner: user, in: tx)
        return resolution.isResolved
            && ops.allSatisfy { op in
                resolution.decision(for: op) == .shared
                    && resolution.sharedProjects(for: ScopeEntity(op)) == [project.rawValue]
            }
    }

    private static func isReadable(_ name: String) -> Bool {
        !name.allSatisfy(\.isWhitespace) && !EncryptedValue.isEncrypted(name)
    }

    // MARK: - Writing

    /// Refuses `writes` that could not be queued even with this approval.
    static func refuseUnsendable(_ writes: [FieldWrite], in tx: any LocalStoreTransaction) throws {
        let entities = writes.map { EntityRef(kind: EntityKind(rawValue: $0.entity.rawValue), id: $0.id) }
        try EncryptedWriteGuard.check(writes, approved: Set(entities), in: tx)
    }

    /// Queues the confirmed writes and records the approval of each of their ops, and of no
    /// other. The caller has compared the request in this same transaction.
    func write(at now: Date, in tx: any LocalStoreTransaction) throws {
        let writes = writes
        try Self.refuseUnsendable(writes, in: tx)
        try LocalStructure.apply(writes, commandID: confirmed.commandID, now: now, in: tx)
        let ops = try tx.pendingOps(.command(confirmed.commandID), limit: nil)
        guard ops.count == writes.count,
            zip(ops, writes).allSatisfy({ op, write in
                op.entity.kind.rawValue == write.entity.rawValue && op.entity.id == write.id
                    && op.field == write.field && op.value == LocalStructure.value(write.value)
            })
        else { throw SharedDisclosureError.changed }
        try SharedIntentLedger.record(
            ops.map(\.id), in: confirmed.destinationProjectID.rawValue, origin: .shared, account: account, at: now,
            tx: tx)
    }
}

extension LiveRepository {
    // MARK: - Sections of a shared project (issue #81)

    /// Section writes that are planned again in the write transaction.
    private typealias SectionPlan = @Sendable (any LocalStoreTransaction) throws -> [FieldWrite]

    /// A confirmed section change and how its writes are planned.
    struct ConfirmedSection: Sendable {
        var approval: SharedSectionApproval
        var sectionID: SectionID
        fileprivate var plan: @Sendable (any LocalStoreTransaction) throws -> [FieldWrite]
    }

    /// Asks before a section of a shared project of an encrypted session is created, renamed,
    /// moved or deleted. `nil` for every change without an approval: one of a personal project or
    /// an ordinary account, one that changes nothing, and one that has no approval at all
    /// (``SharedSectionApproval/request(_:section:commandID:gate:in:)``). The caller writes it as
    /// usual, and ``EncryptedWriteGuard`` refuses the last.
    /// - Parameter protection: of a name entered for the project (``perform(_:enteredFor:at:)``).
    func confirmSharedSection(
        _ command: StructureCommand, checking protection: UndoProtection? = nil
    ) async throws -> ConfirmedSection? {
        guard let gate = disclosureGate, let id = SharedSectionApproval.sectionID(of: command.intent) else {
            return nil
        }
        let me = identity.current
        // One time for the question and the write, so that both plan the same values.
        let planned = clock.now()
        // Runs before the question and again in the write.
        let plan: SectionPlan = { tx in
            try protection?.check(in: tx)
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            return try StructurePlanner.plan(command.intent, in: snapshot, now: planned)
        }
        return try await confirmSharedSection(id, commandID: command.id, gate: gate, plan: plan)
    }

    /// - Parameter undoing: the step an undo takes back. Nobody is asked when its project is no
    ///   longer the one the step was approved for, or has another owner.
    private func confirmSharedSection(
        _ id: SectionID, commandID: CommandID, gate: SharedDisclosureGate, undoing: SharedSectionStep? = nil,
        plan: @escaping SectionPlan
    ) async throws -> ConfirmedSection? {
        let asked = try await store.read { tx -> SharedDisclosureRequest? in
            guard try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil else { return nil }
            let writes = try plan(tx)
            guard
                let request = try SharedSectionApproval.request(
                    writes, section: id, commandID: commandID, gate: gate, in: tx)
            else { return nil }
            if let undoing {
                guard request.destinationProjectID == undoing.projectID, request.ownerID == undoing.ownerID else {
                    return nil
                }
            }
            try SharedSectionApproval.refuseUnsendable(writes, in: tx)
            return request
        }
        guard let asked else { return nil }
        guard await gate.presenter.confirm(asked) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        return ConfirmedSection(
            approval: SharedSectionApproval(gate: gate, confirmed: asked), sectionID: id, plan: plan)
    }

    /// Writes a confirmed section change and records its step. The request is built again in the
    /// write transaction: anything that changed while the user was asked, or a refusal of the
    /// ledger, writes nothing.
    ///
    /// - Parameter scope: of the step that an undo or redo takes back.
    func performSharedSection(
        _ confirmed: ConfirmedSection, isInverse: Bool = false, scope: UndoScope = UndoScope()
    ) async throws {
        let approval = confirmed.approval
        let asked = approval.confirmed
        let now = clock.now()
        try await store.write { tx in
            guard
                try SharedSectionApproval.request(
                    confirmed.plan(tx), section: confirmed.sectionID, commandID: asked.commandID,
                    gate: approval.gate, in: tx) == asked
            else { throw SharedDisclosureError.changed }
            try approval.write(at: now, in: tx)
        }
        structureSteps[asked.commandID] = StructureStep(
            writes: approval.writes, scope: scope,
            sharedSection: SharedSectionStep(
                account: approval.account, projectID: asked.destinationProjectID, ownerID: asked.ownerID,
                sectionID: confirmed.sectionID, isInverse: isInverse))
        await syncEngine.trigger(.localChange)
    }

    /// Undo, or redo, of a change of a shared project's section.
    ///
    /// A change that sync has not touched is dropped on this device: the project never saw it, so
    /// there is nothing to ask. Its redo asks again. Otherwise the previous values are a new
    /// change of the shared project, with a question and an approval of its own. It is refused
    /// with ``SharedDisclosureError/changed`` when the account, the owner or the project is
    /// another, when somebody changed one of the values since, or when the server refused part of
    /// the change. A later change is never written over. Nothing is written then, and the step
    /// stays available.
    func undoSharedSection(
        _ commandID: CommandID, step: StructureStep, _ shared: SharedSectionStep
    ) async throws -> CommandID {
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        guard let gate = disclosureGate, shared.account == gate.account else { throw SharedDisclosureError.changed }
        // Taken before the first suspension: a second undo is refused while the user is asked.
        structureSteps[commandID]?.isUndone = true
        do {
            if let inverseID = try await dropUnsentSection(commandID, step: step, shared) { return inverseID }
            let inverse = shared.dropped ?? StructurePlanner.inverse(of: step.writes, now: clock.now())
            let isDropped = shared.dropped != nil
            let protection = UndoProtection(step)
            // Runs before the question and again in the write.
            let plan: SectionPlan = { tx in
                try protection.check(applying: inverse, in: tx)
                if isDropped { return inverse }
                let allowed = try LocalStructure.withoutRefused(inverse, of: commandID, in: tx)
                // The server took the whole change back already: nothing is left to undo.
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                guard allowed == inverse else { throw SharedDisclosureError.changed }
                return inverse
            }
            let inverseID = CommandID.generate()
            guard
                let confirmed = try await confirmSharedSection(
                    shared.sectionID, commandID: inverseID, gate: gate, undoing: shared, plan: plan)
            else { throw SharedDisclosureError.changed }
            try await performSharedSection(confirmed, isInverse: !isDropped, scope: step.scope)
            return inverseID
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
    }

    /// Drops the unsent ops of a section step (``LocalStructure/cancelLocalSections(_:writes:in:)``)
    /// with their approvals.
    /// - Returns: the command that stands for it, or `nil` when the step has to be asked about.
    private func dropUnsentSection(
        _ commandID: CommandID, step: StructureStep, _ shared: SharedSectionStep
    ) async throws -> CommandID? {
        guard shared.dropped == nil, !shared.isInverse else { return nil }
        let inverseID = CommandID.generate()
        let protection = UndoProtection(step)
        let now = clock.now()
        let dropped = try await store.write { tx -> Bool in
            try protection.check(in: tx)
            guard try tx.syncMetadata(AccountIdentity.key) == Data(shared.account.user.utf8) else {
                throw SharedDisclosureError.changed
            }
            guard try LocalStructure.cancelLocalSections(commandID, writes: step.writes, in: tx) else { return false }
            _ = try SharedIntentLedger.reconcile(account: shared.account, observation: nil, in: tx)
            try tx.applyLocalChange(LocalChange(commandID: inverseID, ops: [], now: now))
            return true
        }
        guard dropped else { return nil }
        var undone = shared
        undone.dropped = step.writes
        structureSteps[inverseID] = StructureStep(writes: [], scope: step.scope, sharedSection: undone)
        await syncEngine.trigger(.localChange)
        return inverseID
    }
}

extension SharedDisclosureGate {
    /// The account an approval given here is recorded for.
    var account: SharedIntentAccount {
        SharedIntentAccount(accountID: accountID, server: server, user: user)
    }
}
#endif
