import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension SharedDisclosureRequest {
    /// A change of one shared project itself (issue #81). ``title`` is its name after the change,
    /// ``destinationName`` the one it has now, ``taskID`` is empty and ``taskCount`` zero.
    /// ``contentRevision`` holds every value that is written, old and new, all of this project.
    package struct ProjectChange: Hashable, Sendable {
        package typealias Item = SectionChange.Item

        package enum Kind: Hashable, Sendable {
            /// Another name, another colour, or both; `nil` for the one that stays.
            case edit(name: FieldChange<String>?, color: FieldChange<String?>?)
            /// Another position in the list of every member.
            case reorder
            case archive
            case restore
        }

        package var kind: Kind
        /// The user's role, which allows the change, and everyone who sees the project. Another
        /// role, or a member who joins or leaves while the user is asked, changes the answer.
        package var role: ProjectRole
        package var members: Set<UserID>
        /// The projects this one is listed among on this device, itself included, in their order
        /// after a ``Kind/reorder``; else empty. Only shown: nothing of the others is written.
        package var order: [Item]

        package init(kind: Kind, role: ProjectRole, members: Set<UserID>, order: [Item] = []) {
            self.kind = kind
            self.role = role
            self.members = members
            self.order = order
        }
    }
}

#if canImport(CryptoKit)
/// A change of a shared project itself that was made in an encrypted session, or the undo of one
/// (issue #81).
struct SharedProjectStep: Sendable, Equatable {
    var account: SharedIntentAccount
    var projectID: ProjectID
    var ownerID: String
    /// Set when the step only dropped unsent writes on this device: those writes, which its
    /// undo asks about again.
    var dropped: [FieldWrite]?
    /// Set when the step is the undo or redo of a change that sync may have sent. It is never
    /// dropped on this device, so taking it back asks.
    var isInverse = false
}

/// The approval of exactly the writes on one shared project the user was shown, for one command
/// (issue #81): its name and colour, its position, or that it is archived or restored. Another
/// command, its undo and its redo never inherit it. The sync engine checks the current access
/// again before anything is sent.
///
/// The writes decide what can be approved, not the command (``kind(of:project:)``). A change that
/// also writes another project has no approval, so it stays refused as a whole: archiving a
/// project with sub-projects of its own, and a new position that renumbers its neighbours.
struct SharedProjectApproval: Sendable {
    typealias Change = SharedDisclosureRequest.ProjectChange

    let gate: SharedDisclosureGate
    let confirmed: SharedDisclosureRequest

    var writes: [FieldWrite] { confirmed.contentRevision }

    /// The roles that may change a project itself (``ProjectRights/canEditProject``), as the
    /// ledger allows them. Nobody is asked with a role this client doesn't know.
    private static let editingRoles: Set<ProjectRole> = [.owner, .admin]

    /// The project `intent` changes, for the changes that can be approved. Creating, deleting and
    /// sharing a project are not among them.
    static func projectID(of intent: StructureIntent) -> ProjectID? {
        switch intent {
        case let .editProject(id, _, _), let .moveProject(id, _), let .archiveProject(id), let .unarchiveProject(id):
            id
        default: nil
        }
    }

    // MARK: - Request

    /// What the user is asked before `writes` are queued as `commandID`, or `nil` when they have
    /// no approval, so that writing them is refused (``EncryptedWriteGuard``):
    /// - they are not one whole change of project `id` alone (``kind(of:project:)``),
    /// - the project is not a live shared one with a known owner, or the user's role in it is not
    ///   known to allow the change,
    /// - it is archived and not being restored,
    /// - they replace anything but what is stored now,
    /// - a name that has to be shown is encrypted or empty, or
    /// - the memberships or the project are not proven, or it lies under another project, whose
    ///   scope is another one (``EncryptedScopeResolver``).
    ///
    /// Built again in the write transaction. Any difference writes nothing.
    static func request(
        _ writes: [FieldWrite], project id: ProjectID, commandID: CommandID, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest? {
        guard try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil,
            let kind = Self.kind(of: writes, project: id),
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == id }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty,
            let role = membership.role, editingRoles.contains(role),
            try tx.projectDeletedAt(id) == nil, let project = try tx.project(id),
            project.isArchived == (kind == .restore), !EncryptedValue.isEncrypted(project.name),
            writes.allSatisfy({ $0.previous == stored($0.field, of: project) }),
            try SharedSectionApproval.isProven(writes, in: id, user: gate.user, tx: tx)
        else { return nil }
        var title = project.name
        if case .edit(let name?, _) = kind { title = name.new }
        guard isReadable(title) else { return nil }
        var change = Change(kind: kind, role: role, members: Set(membership.members.map(\.id)))
        if kind == .reorder {
            guard let order = try Self.order(after: writes, of: project, in: tx) else { return nil }
            change.order = order
        }
        return SharedDisclosureRequest(
            operation: .changeProject(change), accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: commandID, taskID: TaskID(""), sourceProjectID: id, destinationProjectID: id, ownerID: owner,
            title: title, taskCount: 0, destinationName: project.name, contentRevision: writes)
    }

    /// What `writes` do to project `id`, or `nil` for anything but one whole change of it alone:
    /// another entity, a mix, a field twice, any other field (its parent, workspace or deletion,
    /// for example) or a value of the wrong kind has no approval. Neither has taking the colour
    /// away: the sync schema only has text for it.
    static func kind(of writes: [FieldWrite], project id: ProjectID) -> Change.Kind? {
        guard !writes.isEmpty, writes.allSatisfy({ $0.entity == .project && $0.id == id.rawValue }),
            Set(writes.map(\.field)).count == writes.count
        else { return nil }
        var name: FieldChange<String>?
        var color: FieldChange<String?>?
        for write in writes {
            switch (write.field, write.previous, write.value) {
            case ("name", .string(let old)?, .string(let new)) where old != new:
                name = FieldChange(old: old, new: new)
            case ("color", .string(let old)?, .string(let new)) where old != new && isReadable(new):
                color = FieldChange(old: old, new: new)
            case ("color", .null?, .string(let new)) where isReadable(new):
                color = FieldChange(old: nil, new: new)
            case ("position", .number(let old)?, .number(let new))
            where writes.count == 1 && old != new && new.isFinite:
                return .reorder
            case ("archived", .bool(let old)?, .bool(let new)) where writes.count == 1 && old != new:
                return new ? .archive : .restore
            default: return nil
            }
        }
        return .edit(name: name, color: color)
    }

    /// The value a write of `field` replaces, as stored now.
    private static func stored(_ field: String, of project: Project) -> FieldValue? {
        switch field {
        case "name": return .string(project.name)
        case "color": return FieldValue.optional(project.color)
        case "position": return .number(project.position)
        case "archived": return .bool(project.isArchived)
        default: return nil
        }
    }

    /// The projects `project` is listed among in their order after `writes`; `nil` when one of
    /// them has no name to show.
    private static func order(
        after writes: [FieldWrite], of project: Project, in tx: any LocalStoreTransaction
    ) throws -> [Change.Item]? {
        guard case .number(let position)? = writes.first?.value else { return nil }
        let siblings = StructurePlanner.projectSiblings(of: project, in: try tx.liveProjects())
        guard siblings.allSatisfy({ isReadable($0.name) }) else { return nil }
        let names = Dictionary(siblings.map { ($0.id.rawValue, $0.name) }, uniquingKeysWith: { a, _ in a })
        let items = siblings.map {
            ManualOrder.Item(id: $0.id.rawValue, position: $0.id == project.id ? position : $0.position)
        }
        return ManualOrder.sorted(items).map { Change.Item(id: $0.id, name: names[$0.id] ?? "") }
    }

    private static func isReadable(_ text: String) -> Bool {
        !text.allSatisfy(\.isWhitespace) && !EncryptedValue.isEncrypted(text)
    }

    // MARK: - Writing

    /// Queues the confirmed writes and records the approval of each of their ops, and of no
    /// other, as for a section. The caller has compared the request in this same transaction.
    func write(at now: Date, in tx: any LocalStoreTransaction) throws {
        try SharedSectionApproval(gate: gate, confirmed: confirmed).write(at: now, in: tx)
    }
}

extension LiveRepository {
    // MARK: - A shared project itself (issue #81)

    /// Writes on a shared project that are planned again in the write transaction.
    private typealias ProjectPlan = @Sendable (any LocalStoreTransaction) throws -> [FieldWrite]

    /// A confirmed change of a shared project and how its writes are planned.
    struct ConfirmedProject: Sendable {
        var approval: SharedProjectApproval
        fileprivate var plan: @Sendable (any LocalStoreTransaction) throws -> [FieldWrite]
    }

    /// Asks before a shared project of an encrypted session gets another name, colour or
    /// position, or is archived or restored. `nil` for every change without an approval: one of a
    /// personal project or an ordinary account, one that changes nothing, and one that has no
    /// approval at all (``SharedProjectApproval/request(_:project:commandID:gate:in:)``). The
    /// caller writes it as usual, and ``EncryptedWriteGuard`` refuses the last.
    /// - Parameter protection: of what was entered for the project (``perform(_:enteredFor:at:)``).
    func confirmSharedProject(
        _ command: StructureCommand, checking protection: UndoProtection? = nil
    ) async throws -> ConfirmedProject? {
        guard let gate = disclosureGate, let id = SharedProjectApproval.projectID(of: command.intent) else {
            return nil
        }
        let me = identity.current
        // One time for the question and the write, so that both plan the same values.
        let planned = clock.now()
        // Runs before the question and again in the write.
        let plan: ProjectPlan = { tx in
            try protection?.check(in: tx)
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            return try StructurePlanner.plan(command.intent, in: snapshot, now: planned)
        }
        return try await confirmSharedProject(id, commandID: command.id, gate: gate, plan: plan)
    }

    /// - Parameter undoing: the step an undo takes back. Nobody is asked when the project has
    ///   another owner than the one the step was approved for.
    private func confirmSharedProject(
        _ id: ProjectID, commandID: CommandID, gate: SharedDisclosureGate, undoing: SharedProjectStep? = nil,
        plan: @escaping ProjectPlan
    ) async throws -> ConfirmedProject? {
        let asked = try await store.read { tx -> SharedDisclosureRequest? in
            guard try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil else { return nil }
            let writes = try plan(tx)
            guard
                let request = try SharedProjectApproval.request(
                    writes, project: id, commandID: commandID, gate: gate, in: tx)
            else { return nil }
            if let undoing, request.ownerID != undoing.ownerID { return nil }
            try SharedSectionApproval.refuseUnsendable(writes, in: tx)
            return request
        }
        guard let asked else { return nil }
        guard await gate.presenter.confirm(asked) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        return ConfirmedProject(approval: SharedProjectApproval(gate: gate, confirmed: asked), plan: plan)
    }

    /// Writes a confirmed change of a shared project and records its step. The request is built
    /// again in the write transaction: anything that changed while the user was asked, or a
    /// refusal of the ledger, writes nothing.
    ///
    /// - Parameter scope: of the step that an undo or redo takes back.
    func performSharedProject(
        _ confirmed: ConfirmedProject, isInverse: Bool = false, scope: UndoScope = UndoScope()
    ) async throws {
        let approval = confirmed.approval
        let asked = approval.confirmed
        let now = clock.now()
        try await store.write { tx in
            guard
                try SharedProjectApproval.request(
                    confirmed.plan(tx), project: asked.destinationProjectID, commandID: asked.commandID,
                    gate: approval.gate, in: tx) == asked
            else { throw SharedDisclosureError.changed }
            try approval.write(at: now, in: tx)
        }
        structureSteps[asked.commandID] = StructureStep(
            writes: approval.writes, scope: scope,
            sharedProject: SharedProjectStep(
                account: approval.gate.account, projectID: asked.destinationProjectID, ownerID: asked.ownerID,
                isInverse: isInverse))
        await syncEngine.trigger(.localChange)
    }

    /// Undo, or redo, of a change of a shared project itself.
    ///
    /// A change that sync has not touched is dropped on this device: the members never saw it, so
    /// there is nothing to ask. Its redo asks again. Otherwise the previous values are a new
    /// change of the shared project, with a question and an approval of its own. It is refused
    /// with ``SharedDisclosureError/changed`` when the account or the owner is another, when
    /// somebody changed one of the values since, or when the server refused the change. A sent
    /// first colour cannot be taken away again (``SharedDisclosureError/inverseUnsupported``).
    /// Nothing is written then, and the step stays available.
    func undoSharedProject(
        _ commandID: CommandID, step: StructureStep, _ shared: SharedProjectStep
    ) async throws -> CommandID {
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        guard let gate = disclosureGate, shared.account == gate.account else { throw SharedDisclosureError.changed }
        // Taken before the first suspension: a second undo is refused while the user is asked.
        structureSteps[commandID]?.isUndone = true
        do {
            if let inverseID = try await dropUnsentProject(commandID, step: step, shared) { return inverseID }
            let inverse = shared.dropped ?? StructurePlanner.inverse(of: step.writes, now: clock.now())
            guard SharedProjectApproval.kind(of: inverse, project: shared.projectID) != nil else {
                throw SharedDisclosureError.inverseUnsupported
            }
            let isDropped = shared.dropped != nil
            let protection = UndoProtection(step)
            // Runs before the question and again in the write.
            let plan: ProjectPlan = { tx in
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
                let confirmed = try await confirmSharedProject(
                    shared.projectID, commandID: inverseID, gate: gate, undoing: shared, plan: plan)
            else { throw SharedDisclosureError.changed }
            try await performSharedProject(confirmed, isInverse: !isDropped, scope: step.scope)
            return inverseID
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
    }

    /// Drops the unsent ops of a project step (``LocalStructure/cancelLocalProject(_:writes:in:)``)
    /// with their approvals.
    /// - Returns: the command that stands for it, or `nil` when the step has to be asked about.
    private func dropUnsentProject(
        _ commandID: CommandID, step: StructureStep, _ shared: SharedProjectStep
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
            guard try LocalStructure.cancelLocalProject(commandID, writes: step.writes, in: tx) else { return false }
            _ = try SharedIntentLedger.reconcile(account: shared.account, observation: nil, in: tx)
            try tx.applyLocalChange(LocalChange(commandID: inverseID, ops: [], now: now))
            return true
        }
        guard dropped else { return nil }
        var undone = shared
        undone.dropped = step.writes
        structureSteps[inverseID] = StructureStep(writes: [], scope: step.scope, sharedProject: undone)
        await syncEngine.trigger(.localChange)
        return inverseID
    }
}
#endif
