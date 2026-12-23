import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// A structure change performed in this session (issue #320), for undo.
struct StructureStep: Sendable {
    /// The field writes it queued; empty while it is being performed.
    var writes: [FieldWrite]
    var isUndone = false
    #if canImport(CryptoKit)
    /// Set when the step put tasks of an encrypted session into a shared project or took
    /// them back (issue #81): its undo then goes through
    /// ``LiveRepository/undoDisclosure(_:step:_:)``.
    var disclosure: StructureDisclosure?
    /// Set when the step moved a task out of a shared project in an encrypted session, or
    /// took that move back locally (issue #81): ``LiveRepository/undoWithdrawal(_:step:_:)``.
    var withdrawal: StructureWithdrawal?
    /// Set when the step changed a section of a shared project in an encrypted session, or took
    /// such a change back (issue #81): ``LiveRepository/undoSharedSection(_:step:_:)``.
    var sharedSection: SharedSectionStep?
    /// The same for a change of a shared project itself:
    /// ``LiveRepository/undoSharedProject(_:step:_:)``.
    var sharedProject: SharedProjectStep?
    /// Set when the step moved a task between two shared projects in an encrypted session, or
    /// took that back (issue #81): ``LiveRepository/undoSharedMove(_:_:)``.
    var sharedMove: SharedMove?
    #endif

    /// The task that took `id`'s place in one of `steps` (issue #334): its copy while the
    /// step stands, its original once the step is undone.
    static func replacement(of id: TaskID, in steps: [(writes: [FieldWrite], isUndone: Bool)]) -> TaskID? {
        for step in steps {
            let copies = StructurePlanner.taskCopies(in: step.writes)
            if !step.isUndone, let copy = copies[id.rawValue] { return TaskID(copy) }
            if step.isUndone, let original = copies.first(where: { $0.value == id.rawValue })?.key {
                return TaskID(original)
            }
        }
        return nil
    }
}

extension LiveRepository {
    // MARK: - Projects, sections and labels (issue #320)

    /// A call with the ID of a structure change being performed waits for its result
    /// (``performOnce(_:start:)``).
    @discardableResult
    public func perform(_ command: StructureCommand) async throws -> CommandID {
        try await performOnce(command.id) { { repository in try await repository.performStructureNow(command) } }
    }

    /// The run of ``perform(_:)-(StructureCommand)`` and of a move across sharing scopes
    /// (``perform(_:)-(Command)``), whose ID is reserved: the step is recorded once written.
    func performStructureNow(_ command: StructureCommand) async throws -> Bool {
        #if canImport(CryptoKit)
        // Issue #81: an encrypted session discloses a task to a shared project only with
        // the user's confirmation of exactly this move, recorded with its ops.
        if case .moveTaskAcrossScopes = command.intent, let disclosureGate {
            // Between two shared projects the originals wait until the copies were accepted.
            if let session = await disclosureGate.sessionID?(),
                try await store.read({ tx in try Self.isMoveBetweenSharedProjects(command, in: tx) })
            {
                return try await performSharedMove(command, gate: disclosureGate, session: session)
            }
            return try await performDisclosingMove(command, gate: disclosureGate)
        }
        // The same for a section of a shared project. Without an approval the write below
        // refuses it (``EncryptedWriteGuard``).
        if let approval = try await confirmSharedSection(command) {
            try await performSharedSection(approval)
            return true
        }
        // And for the shared project itself.
        if let approval = try await confirmSharedProject(command) {
            try await performSharedProject(approval)
            return true
        }
        #endif
        return try await performStructureWrite(command)
    }

    /// Writes `command` as planned on the store and records its step.
    func performStructureWrite(_ command: StructureCommand) async throws -> Bool {
        let now = clock.now()
        let me = identity.current
        let writes = try await store.write { tx in
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            let writes = try StructurePlanner.plan(command.intent, in: snapshot, now: now)
            try EncryptedWriteGuard.check(writes, of: command.intent, in: tx)
            if !writes.isEmpty { try LocalStructure.apply(writes, commandID: command.id, now: now, in: tx) }
            return writes
        }
        structureSteps[command.id] = StructureStep(writes: writes)
        if writes.isEmpty { return false }
        await syncEngine.trigger(.localChange)
        return true
    }

    /// The copy that took the place of `id` in a move across scopes made here, or the
    /// original again once that move is undone (``Repository/replacement(of:)``).
    public func replacement(of id: TaskID) async -> TaskID? {
        StructureStep.replacement(of: id, in: structureSteps.values.map { ($0.writes, $0.isUndone) })
    }

    /// Writes the previous values of a structure change back as a new change (an entity
    /// it created goes to the trash). Generally queued even for an unsent change, since
    /// dropping a create's ops would leave its row behind. The encrypted session can
    /// instead remove a complete, unattempted disclosure and its local copies. Writes on a
    /// project, section or label for which the server refused the change are left out
    /// (issue #26): the refused write is not sent again. A name that sync brought end-to-end
    /// encrypted since is never written over (issue #32): the undo, or redo, is refused whole
    /// in its write transaction (``LocalStructure/apply(_:commandID:now:in:)``) and stays
    /// available. A step that disclosed tasks to a shared project in an encrypted session,
    /// or took them back, or that changed such a project or one of its sections, is undone with
    /// the disclosure checks (issue #81).
    func undoStructure(_ commandID: CommandID) async throws -> CommandID {
        guard let step = structureSteps[commandID] else { throw CommandError.unknownCommand(commandID) }
        #if canImport(CryptoKit)
        if let disclosure = step.disclosure { return try await undoDisclosure(commandID, step: step, disclosure) }
        if let withdrawal = step.withdrawal { return try await undoWithdrawal(commandID, step: step, withdrawal) }
        if let shared = step.sharedSection { return try await undoSharedSection(commandID, step: step, shared) }
        if let shared = step.sharedProject { return try await undoSharedProject(commandID, step: step, shared) }
        if let sharedMove = step.sharedMove { return try await undoSharedMove(commandID, sharedMove) }
        #endif
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        let inverse = StructurePlanner.inverse(of: step.writes, now: clock.now())
        guard !inverse.isEmpty else { throw StructureError.nothingToUndo }
        structureSteps[commandID]?.isUndone = true
        let inverseID = CommandID.generate()
        let now = clock.now()
        let allowed: [FieldWrite]
        do {
            allowed = try await store.write { tx in
                let allowed = try LocalStructure.withoutRefused(inverse, of: commandID, in: tx)
                // The server took the whole change back already: nothing is left to undo.
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                try EncryptedWriteGuard.check(allowed, in: tx)
                try LocalStructure.apply(allowed, commandID: inverseID, now: now, in: tx)
                return allowed
            }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        structureSteps[inverseID] = StructureStep(writes: allowed)
        await syncEngine.trigger(.localChange)
        return inverseID
    }

    // MARK: - Note appends (issue #321)

    /// Re-read now, after every change of the outbox (an append queued here) and after
    /// every sync activity (one pulled or folded elsewhere), without repeats.
    public nonisolated func noteAppends(of taskID: TaskID) -> AsyncStream<[NoteAppend]> {
        observeSyncedValue(default: []) { store in
            try await store.read { tx in try LocalStructure.noteAppends(of: taskID, in: tx) }
        }
    }

    /// Queues `appends.<appendID>` on the task (upstream docs/sync.md v1.15.0, "Mergeable
    /// documents", rule 5): the same op the append route writes, sent through sync like
    /// every change, so it works offline. The server checks the receipt rules
    /// (`append_taken`, `too_many_appends`, `too_large`, `forbidden`); a refusal keeps the op
    /// as a refused change, as for any other field. Not undoable.
    public func appendToNote(_ taskID: TaskID, text: String, appendID: String) async throws {
        let text = try NoteAppend.validated(text)
        guard NoteAppend.isValidID(appendID) else { throw NoteAppendError.notAllowed }
        let now = clock.now()
        try await store.write { tx in
            guard let task = try tx.task(taskID), !task.isDeleted else { throw NoteAppendError.notFound }
            if task.areNotesEncrypted || task.isTitleEncrypted { throw NoteAppendError.encrypted }
            if try !Team(me: nil, memberships: TeamDirectory.read(tx)).canWriteTasks(in: task.projectID) {
                throw NoteAppendError.notAllowed
            }
            let op = LocalStructure.appendOp(text, appendID: appendID, to: taskID)
            guard try tx.pendingOps(.entity(op.entity), limit: nil).allSatisfy({ $0.field != op.field }) else { return }
            guard try EncryptedWriteGuard.refusal(of: [op], in: tx) == nil else { throw NoteAppendError.notAllowed }
            try tx.applyLocalChange(LocalChange(commandID: CommandID(appendID), ops: [op], now: now))
        }
        await syncEngine.trigger(.localChange)
    }
}
