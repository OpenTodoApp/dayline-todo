import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What the user is asked to confirm before disclosing task content in plaintext to the
/// members of a shared project (issue #81, encrypted sessions only).
///
/// Every field binds the answer: the repository rebuilds the request in the write
/// transaction that commits the move and refuses the move when anything differs (another
/// account, owner, destination, source, or content). A confirmation is never inferred from
/// the destination alone.
package struct SharedDisclosureRequest: Hashable, Sendable {
    /// The operation being confirmed. Edits show only the notes being sent.
    package enum Operation: Hashable, Sendable {
        case moveTaskAcrossScopes
        case redoMoveTaskAcrossScopes
        /// A task of one shared project is copied to another one. Once the server has the
        /// copies, the originals are deleted for all members of `from`. Also the undo of such a
        /// move, in the other direction. The answer covers both projects.
        case moveTaskBetweenSharedProjects(from: SharedProject)
        case editTaskText(notes: String?)
        case createSharedTask(notes: String?)
        /// A task of the shared project that goes to the Trash for all its members, with its
        /// notes. A task that comes back is ``createSharedTask(notes:)`` with only its
        /// `deleted_at` written.
        case deleteTask(notes: String?)
        /// The user's own comment on a shared task, with its text: a new one, one they
        /// delete, and a deleted one that comes back.
        case addComment(body: String)
        case deleteComment(body: String)
        case restoreComment(body: String)
        /// One date of a repeating task is completed or skipped, or that is taken back.
        case occurrence(Occurrence)
        /// A task gets another place in the shared project it is in: another position, or
        /// another section or parent.
        case placeTask(Placement)
        /// A section of the shared project is new, renamed, reordered, deleted or brought back.
        case changeSection(SectionChange)
        /// The shared project itself gets another name, colour or position, or is archived or
        /// restored.
        case changeProject(ProjectChange)
    }

    /// A change of the sections of one shared project. ``title`` is the section's name after the
    /// change, ``taskID`` is empty and ``taskCount`` counts ``tasks``. ``contentRevision`` holds
    /// every value that is written, old and new.
    package struct SectionChange: Hashable, Sendable {
        package enum Kind: Hashable, Sendable {
            case create
            case rename(from: String)
            /// The sections get new positions. A move can also renumber its neighbours.
            case reorder
            /// The section goes for every member, and its open tasks go to no section.
            case delete
            /// A deleted section comes back, with the tasks that its deletion took out of it.
            case restore
        }

        /// A section or task as this device calls it. The dialog shows the name, so it binds the
        /// answer.
        package struct Item: Hashable, Sendable {
            package var id: String
            package var name: String

            package init(id: String, name: String) {
                self.id = id
                self.name = name
            }
        }

        package var kind: Kind
        package var sectionID: SectionID
        /// Every section of the project in its order after a ``Kind/reorder``; else empty.
        package var order: [Item]
        /// The tasks that leave the section with a ``Kind/delete`` or go back into it with a
        /// ``Kind/restore``, by title; else empty.
        package var tasks: [Item]

        package init(kind: Kind, sectionID: SectionID, order: [Item] = [], tasks: [Item] = []) {
            self.kind = kind
            self.sectionID = sectionID
            self.order = order
            self.tasks = tasks
        }
    }

    /// The shared project a task leaves for another one, with the owner its cached memberships
    /// name. The dialog shows the name, so it binds the answer.
    package struct SharedProject: Hashable, Sendable {
        package var projectID: ProjectID
        package var ownerID: String
        package var name: String

        package init(projectID: ProjectID, ownerID: String, name: String) {
            self.projectID = projectID
            self.ownerID = ownerID
            self.name = name
        }
    }

    /// Where a task stands in its shared project after the change, and the tasks above it before
    /// and after. ``contentRevision`` holds the exact values, old and new. The dialog shows the
    /// section, so its name binds the answer.
    package struct Placement: Hashable, Sendable {
        /// Only the position changes. The section and parent then say where the task stands
        /// while the user is asked, which the answer is bound to as well.
        package var isReorder: Bool
        package var sectionID: SectionID?
        /// The section's name; `nil` for no section.
        package var section: String?
        /// Every task above it after the change, from its parent up; empty at the top level.
        /// One that gets another place while the user is asked changes the answer, too.
        package var parents: [TaskID]
        /// The same before the change.
        package var previousParents: [TaskID]
        /// Whether the task gets another parent, leaves its parent or goes back under it.
        package var changesParent: Bool { parents.first != previousParents.first }

        package init(
            isReorder: Bool, sectionID: SectionID? = nil, section: String? = nil, parents: [TaskID] = [],
            previousParents: [TaskID] = []
        ) {
            self.isReorder = isReorder
            self.sectionID = sectionID
            self.section = section
            self.parents = parents
            self.previousParents = previousParents
        }
    }

    /// One date of a repeating task in a shared project (``SharedOccurrenceApproval``). The
    /// server writes the result of a completion or skip, so ``contentRevision`` is empty then:
    /// the answer is bound to what is asked of the server and to every value it plans from. For
    /// an undo ``contentRevision`` holds the task's fields being put back.
    package struct Occurrence: Hashable, Sendable {
        package enum Kind: Hashable, Sendable {
            case complete, skip, undo
        }

        package var kind: Kind
        /// The date acted on, or the one the task goes back to.
        package var due: Due
        /// The completion time that is sent, or when the undo was asked for.
        package var at: Date
        /// The task's notes, which the record of the date gets, too.
        package var notes: String?
        /// Members take turns with the task: the server can assign it to the next one.
        package var passesOn: Bool
        /// The series' raw values the server plans from or copies, by field.
        package var planned: [String: Data]

        package init(
            kind: Kind, due: Due, at: Date, notes: String? = nil, passesOn: Bool = false,
            planned: [String: Data] = [:]
        ) {
            self.kind = kind
            self.due = due
            self.at = at
            self.notes = notes
            self.passesOn = passesOn
            self.planned = planned
        }
    }

    /// What the IDs in ``contentRevision`` are called on this device. The dialog shows these
    /// names, so they bind the answer too: a label or member renamed while the user is
    /// asked is not what they confirmed.
    package struct Names: Hashable, Sendable {
        /// The title of the task above a subtask that is new, deleted, restored or placed.
        package var parent: String?
        /// The title of the task a placed subtask leaves; `nil` when it keeps its parent or had
        /// none.
        package var previousParent: String?
        /// The labels the task has after the change, when the change writes them.
        package var labels: [String] = []
        /// The member the task is assigned to; `nil` for nobody, or for the user when the
        /// memberships don't list them.
        package var assignee: String?
        /// The members a comment mentions, in its order.
        package var mentions: [String] = []

        package init(
            parent: String? = nil, previousParent: String? = nil, labels: [String] = [], assignee: String? = nil,
            mentions: [String] = []
        ) {
            self.parent = parent
            self.previousParent = previousParent
            self.labels = labels
            self.assignee = assignee
            self.mentions = mentions
        }
    }

    /// A task as it is stored while the user is asked: every modelled field and server fact.
    package struct Contents: Hashable, Sendable {
        private let fields: [Data]
        private let facts: TaskServerFacts

        package init(_ task: TaskItem) {
            fields = TaskField.allCases.map { $0.value(of: task) }
            facts = task.serverFacts
        }
    }

    package var operation: Operation
    /// The local account, its server and the server user its own sign-in proved.
    package var accountID: String
    package var server: URL
    package var user: String
    /// The command the move (or its redo) is performed as.
    package var commandID: CommandID
    /// Empty for a change of a section (``SectionChange/sectionID``) or of the project itself.
    package var taskID: TaskID
    /// The task's project before the move; `nil` for the Inbox.
    package var sourceProjectID: ProjectID?
    package var destinationProjectID: ProjectID
    /// The owner the cached memberships name for the destination; empty when unknown (the
    /// move is then refused at commit time).
    package var ownerID: String
    /// The task's title, for the dialog. Part of the content the revision covers. For a
    /// redo, the title of the copy that comes back.
    package var title: String
    /// How many tasks the move copies (the task and its subtasks).
    package var taskCount: Int
    package var destinationName: String
    /// Keep the typed plan in memory for the lifetime of the prompt. No text serialization
    /// or logging of field values. Generated IDs and times are fixed for both plans.
    package var contentRevision: [FieldWrite]
    package var names = Names()
    /// The rule kept when moving, deleting or restoring a series or acting on one date.
    /// A rule the change writes is in ``contentRevision``.
    package var keptRule: String?
    /// The tasks a deletion takes away or a restore brings back, which ``contentRevision``
    /// doesn't show: it only holds their `deleted_at`. Binds the answer like everything else
    /// here, is never shown in full and lives no longer than the request.
    package var contents: [Contents] = []
}

/// Shows ``SharedDisclosureRequest`` to the user and returns `true` only for an explicit
/// confirmation of that request. Dismissal, cancellation or any doubt returns `false`.
package protocol SharedDisclosureConfirming: Sendable {
    func confirm(_ request: SharedDisclosureRequest) async -> Bool
}

/// Why a move to a shared project of an encrypted session was not written. Nothing was
/// queued, except for ``incompleteMove``.
package enum SharedDisclosureError: Error, Hashable, Sendable {
    /// The user did not confirm.
    case declined
    /// The account, destination, owner or content changed after the user confirmed, or an
    /// undo or redo of a confirmed move no longer matches what was disclosed.
    case changed
    /// The undo or redo cannot be done safely: for a move out of a shared project after
    /// sync may have sent it, a move without the state of its whole tree recorded at move
    /// time (the tree is restored only after a fresh confirmation). Nothing was written and
    /// the step stays available.
    case inverseUnsupported
    /// A move between two shared projects needs a complete sync before it starts, and that
    /// failed. Nothing was changed, so the same move can be tried again.
    case unreachable(AppError)
    /// An existing encrypted upload needs attention before the move can start.
    case transferPaused
    /// An original has extra text that the copy would not include.
    case unmergedNote
    /// A move between two shared projects, or its undo, stopped halfway: new or restored tasks
    /// may have reached the server, but it was not proven that all of them did. Nothing was
    /// deleted, so the task can be in both projects. Trying again could add another copy.
    case incompleteMove
}

/// The confirmation an encrypted session uses, with the account it confirms for.
/// Only ``LiveRepository/accountBound(store:accountID:client:userID:avatarFolder:options:clock:confirmDisclosure:transport:)``
/// makes one, from the account its transport proved.
package struct SharedDisclosureGate: Sendable {
    let accountID: String
    let server: URL
    let user: String
    let presenter: any SharedDisclosureConfirming
    /// The transport's current session, which changes with every lock and unlock. An answer
    /// about an occurrence counts only in the session it was given in; without this, no
    /// occurrence of a shared task is acted on and no task moves between two shared projects.
    var sessionID: (@Sendable () async -> UUID)?
}

#if canImport(CryptoKit)
extension LiveRepository {
    /// Performs a move across sharing scopes in an encrypted session. A move into a
    /// shared project is written only after the user confirms it, and only when the
    /// request built again in the write transaction equals the confirmed one. Its copy
    /// ops are recorded in ``SharedIntentLedger`` with a ``DisclosureConsent`` in the same
    /// transaction: all of it or nothing is written. A move to a personal destination
    /// discloses nothing. When it takes a task out of a shared project, only the
    /// originals' tombstones are recorded, as ``SharingOrigin/removedFromShared`` under the
    /// source project and the owner read before the write; the copies stay personal.
    ///
    /// - Parameter protection: of the step that a redo repeats.
    func performDisclosingMove(
        _ command: StructureCommand, gate: SharedDisclosureGate, replaying: StructureDisclosure? = nil,
        rewithdrawing: StructureWithdrawal? = nil, protection: UndoProtection? = nil
    ) async throws -> Bool {
        let me = identity.current
        let (asked, withdrawing) = try await store.read { tx in
            try protection?.check(in: tx)
            return (
                try Self.disclosureRequest(command, gate: gate, me: me, in: tx),
                try Self.withdrawalSource(command, in: tx)
            )
        }
        if let replaying {
            guard let asked, asked.ownerID == replaying.ownerID, asked.destinationProjectID == replaying.projectID
            else { throw SharedDisclosureError.changed }
        }
        if let rewithdrawing {
            // A redo of a move out never discloses: the destination must still be personal.
            guard asked == nil, let withdrawing, withdrawing.projectID == rewithdrawing.projectID,
                withdrawing.ownerID == rewithdrawing.ownerID
            else { throw SharedDisclosureError.changed }
        }
        if let asked {
            // Nobody is asked about a move that is then refused.
            let planned = clock.now()
            try await store.read { tx in
                let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
                try Self.refuseUnsendable(
                    StructurePlanner.plan(command.intent, in: snapshot, now: planned), discloses: true,
                    withdraws: false, in: tx)
            }
            guard await gate.presenter.confirm(asked) else { throw SharedDisclosureError.declined }
        }
        try Task.checkCancellation()
        let now = clock.now()
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        let (writes, consent, restorable) = try await store.write {
            tx -> ([FieldWrite], DisclosureConsent?, WithdrawalSnapshot?) in
            try protection?.check(in: tx)
            guard try Self.disclosureRequest(command, gate: gate, me: me, in: tx) == asked,
                try Self.withdrawalSource(command, in: tx) == withdrawing
            else { throw SharedDisclosureError.changed }
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            let writes = try StructurePlanner.plan(command.intent, in: snapshot, now: now)
            guard !writes.isEmpty else { throw SharedDisclosureError.changed }
            try Self.refuseUnsendable(writes, discloses: asked != nil, withdraws: withdrawing != nil, in: tx)
            // The shared originals (the task and every subtask the move copies) as they stood
            // before the move: a restore after sync is bound to them (``WithdrawalSnapshot``).
            var before: [WithdrawalSnapshot.Original]?
            if asked == nil, withdrawing != nil, case .moveTaskAcrossScopes(let taskID, _) = command.intent {
                let planned = StructurePlanner.taskCopies(in: writes)
                if planned[taskID.rawValue] != nil {
                    let order = [taskID] + planned.keys.filter { $0 != taskID.rawValue }.sorted().map { TaskID($0) }
                    before = try order.map { try WithdrawalSnapshot.Original($0, in: tx) }
                }
            }
            try LocalStructure.apply(writes, commandID: command.id, now: now, in: tx)
            if asked == nil, let withdrawing {
                try Self.recordTombstones(
                    of: writes, command: command.id, from: withdrawing, account: account, at: now, in: tx)
                let restorable = try before.flatMap { originals in
                    try WithdrawalSnapshot(originals, copies: StructurePlanner.taskCopies(in: writes), in: tx)
                }
                return (writes, nil, restorable)
            }
            guard let asked else { return (writes, nil, nil) }
            // The copies' ops; the originals' tombstones stay personal and unrecorded.
            let created = Set(writes.filter { $0.previous == nil }.map(\.id))
            let ops = try tx.pendingOps(.command(command.id), limit: nil)
                .filter { created.contains($0.entity.id) }.map(\.id)
            guard !ops.isEmpty else { throw SharedDisclosureError.changed }
            let consent = DisclosureConsent(
                user: account.user, projectID: asked.destinationProjectID.rawValue,
                source: ScopeEntity(kind: EntityKind.task.rawValue, id: asked.taskID.rawValue), grantedAt: now)
            try SharedIntentLedger.record(
                ops, in: asked.destinationProjectID.rawValue, origin: .disclosedPersonal(consent),
                account: account, at: now, tx: tx)
            return (writes, consent, nil)
        }
        var step = StructureStep(writes: writes, scope: protection?.scope ?? UndoScope())
        if let asked, let consent, case .moveTaskAcrossScopes(_, let placement) = command.intent {
            step.disclosure = StructureDisclosure(
                account: account, projectID: asked.destinationProjectID, ownerID: asked.ownerID,
                taskID: asked.taskID, copies: StructurePlanner.taskCopies(in: writes), consent: consent,
                discloses: true, placement: placement)
        }
        if asked == nil, let withdrawing, case .moveTaskAcrossScopes(let taskID, let placement) = command.intent {
            step.withdrawal = StructureWithdrawal(
                account: account, projectID: withdrawing.projectID, ownerID: withdrawing.ownerID, taskID: taskID,
                copies: StructurePlanner.taskCopies(in: writes), placement: placement, snapshot: restorable)
        }
        structureSteps[command.id] = step
        await syncEngine.trigger(.localChange)
        return true
    }

    /// Refuses a move across scopes that an encrypted account could not send
    /// (``EncryptedWriteGuard``). A move records the copies when it discloses them and the
    /// originals' tombstones when it takes them out of a shared project, never both: a move
    /// between two shared projects is refused here (``performSharedMove(_:gate:session:redoing:)``
    /// makes it in two steps), and so is one whose personal copies would carry a repeat rule or
    /// another value the transport does not write for them.
    static func refuseUnsendable(
        _ writes: [FieldWrite], discloses: Bool, withdraws: Bool, in tx: any LocalStoreTransaction
    ) throws {
        let recorded = writes.filter { $0.previous == nil ? discloses : withdraws && !discloses }
        try EncryptedWriteGuard.check(
            writes, approved: Set(recorded.map { EntityRef.task(TaskID($0.id)) }), otherwise: .cannotMoveTask, in: tx)
    }

    /// The request a move across scopes asks the user to confirm; `nil` when its
    /// destination is not a shared project (the Inbox or a personal project).
    static func disclosureRequest(
        _ command: StructureCommand, gate: SharedDisclosureGate, me: UserID?, in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest? {
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent,
            let destination = placement.projectID,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == destination })
        else { return nil }
        let current = try WriteSafety.current(taskID, in: tx)
        let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
        // Planned with fixed IDs and time: the same content gives the same revision.
        var counter = 0
        let writes = try StructurePlanner.plan(
            command.intent, in: snapshot, now: Date(timeIntervalSince1970: 0),
            newID: {
                counter += 1
                return "copy-\(counter)"
            })
        guard let destinationName = snapshot.projects.first(where: { $0.id == destination })?.name,
            !destinationName.isEmpty, membership.ownerID != nil
        else { throw SharedDisclosureError.changed }
        return SharedDisclosureRequest(
            operation: .moveTaskAcrossScopes, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: command.id, taskID: taskID, sourceProjectID: current?.projectID,
            destinationProjectID: destination, ownerID: membership.ownerID?.rawValue ?? "",
            title: current?.title ?? "", taskCount: StructurePlanner.taskCopies(in: writes).count,
            destinationName: destinationName, contentRevision: writes)
    }
}

/// The shared project, and its owner as the cached memberships name it, that a move out of
/// it to a personal destination takes a task from (issue #81).
struct WithdrawalSource: Sendable, Equatable {
    var projectID: ProjectID
    var ownerID: String
}

/// A move of an encrypted session that took a task out of a shared project into a personal
/// destination (issue #81). Its tombstones were recorded as
/// ``SharingOrigin/removedFromShared``. While the move is unsent, undo is local only: it
/// removes the personal copies and their ops and restores the originals without sending
/// anything. Once sync may have sent the move, undo restores the shared originals (the
/// task and its subtasks, all unchanged) only after a fresh confirmation, as recorded
/// writes to the shared project (``LiveRepository/restoreWithdrawn(_:step:_:gate:)``);
/// a move without its move-time snapshot is refused
/// (``SharedDisclosureError/inverseUnsupported``). Redo after either undo moves out
/// afresh, only while the destination is still personal and the source still shared under
/// the same owner.
struct StructureWithdrawal: Sendable, Equatable {
    var account: SharedIntentAccount
    var projectID: ProjectID
    var ownerID: String
    /// The shared task moved out (the root of the copied subtree).
    var taskID: TaskID
    /// The personal copies, by shared original.
    var copies: [String: String]
    var placement: TaskPlacement
    /// The shared originals (whole tree) and their copies as they stood at the move; `nil`
    /// for an undo step. Only a move with it is restored after sync.
    var snapshot: WithdrawalSnapshot?
    /// Set on the undo step that removed the unsent copies locally.
    var cancelledLocally = false
    /// Set on the undo step that restored the shared originals after a confirmation and
    /// trashed the personal copies (``LiveRepository/restoreWithdrawn(_:step:_:gate:)``).
    var restoredShared = false
}

/// The shared originals of a move out of a shared project (the task and every subtask it
/// copied), read in the move's write transaction before the move, and their personal copies
/// right after (issue #81). A restore after sync requires the stored state to equal it:
/// anything pulled, edited, attached, added to the tree or queued since refuses the restore.
struct WithdrawalSnapshot: Sendable, Equatable {
    struct Original: Sendable, Equatable {
        var id: TaskID
        /// ``fields(of:)`` of the original before the move.
        var fields: [Data]
        var serverFacts: TaskServerFacts
        /// The confirmed registers (values and timestamps), `deleted_at` left out.
        var registers: [FieldRegister]
        var reminders: [Reminder]
        var comments: [TaskComment]

        init(_ id: TaskID, in tx: any LocalStoreTransaction) throws {
            guard let row = try WriteSafety.current(id, in: tx) else { throw SharedDisclosureError.changed }
            self.id = id
            fields = Self.fields(of: row)
            serverFacts = row.serverFacts
            registers = try Self.registers(of: id, in: tx)
            reminders = try tx.reminders(ofTask: id)
            comments = try tx.comments(ofTask: id)
        }

        /// Every task field but `deleted_at`, in ``TaskField`` order.
        static func fields(of row: TaskItem) -> [Data] {
            TaskField.allCases.filter { $0 != .deletedAt }.map { $0.value(of: row) }
        }

        static func registers(of id: TaskID, in tx: any LocalStoreTransaction) throws -> [FieldRegister] {
            try tx.fieldRegisters(of: .task(id)).filter { $0.field != TaskField.deletedAt.rawValue }
        }
    }

    /// One original of the tree and its copy.
    struct Entry: Sendable, Equatable {
        var original: Original
        /// The original's `deleted_at` as the move wrote it.
        var tombstone: Data
        var copyID: TaskID
        /// ``Original/fields(of:)`` of the copy right after the move.
        var copyFields: [Data]
        var copyReminders: [Reminder]
        var copyComments: [TaskComment]
    }

    /// The root (the task moved out) first, then its subtasks ordered by ID. Never empty.
    let entries: [Entry]

    var root: Entry { entries[0] }

    /// The personal copies, by shared original, as the move made them.
    var copies: [String: String] {
        Dictionary(entries.map { ($0.original.id.rawValue, $0.copyID.rawValue) }, uniquingKeysWith: { a, _ in a })
    }

    /// `nil` unless the move copied exactly `originals` (root first), each to its own new,
    /// live copy, and tombstoned every original.
    init?(_ originals: [Original], copies: [String: String], in tx: any LocalStoreTransaction) throws {
        let ids = originals.map(\.id.rawValue)
        guard !originals.isEmpty, Set(ids).count == ids.count, Set(ids) == Set(copies.keys),
            Set(copies.values).count == copies.count, Set(copies.keys).isDisjoint(with: copies.values)
        else { return nil }
        var entries: [Entry] = []
        for original in originals {
            guard let copy = copies[original.id.rawValue],
                let moved = try WriteSafety.current(original.id, in: tx), moved.isDeleted,
                let copied = try WriteSafety.current(TaskID(copy), in: tx), !copied.isDeleted
            else { return nil }
            entries.append(
                Entry(
                    original: original, tombstone: TaskField.deletedAt.value(of: moved), copyID: TaskID(copy),
                    copyFields: Original.fields(of: copied), copyReminders: try tx.reminders(ofTask: TaskID(copy)),
                    copyComments: try tx.comments(ofTask: TaskID(copy))))
        }
        self.entries = entries
    }
}

extension LiveRepository {
    /// The shared source of a move across scopes to a personal destination; `nil` for any
    /// other move. Throws ``SharedDisclosureError/changed`` when the cached memberships list
    /// the source without an owner.
    static func withdrawalSource(_ command: StructureCommand, in tx: any LocalStoreTransaction) throws
        -> WithdrawalSource?
    {
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent else { return nil }
        let directory = try TeamDirectory.read(tx)
        if let destination = placement.projectID, directory.contains(where: { $0.projectID == destination }) {
            return nil
        }
        guard let source = try WriteSafety.current(taskID, in: tx)?.projectID,
            let membership = directory.first(where: { $0.projectID == source })
        else { return nil }
        guard let owner = membership.ownerID?.rawValue, !owner.isEmpty else { throw SharedDisclosureError.changed }
        return WithdrawalSource(projectID: source, ownerID: owner)
    }

    /// Records the originals' tombstones of a move out of `source` in the ledger. The
    /// command's ops on the originals must be exactly one `deleted_at` each; the copies'
    /// ops stay personal and unrecorded.
    static func recordTombstones(
        of writes: [FieldWrite], command: CommandID, from source: WithdrawalSource, account: SharedIntentAccount,
        at now: Date, in tx: any LocalStoreTransaction
    ) throws {
        let originals = writes.filter { $0.previous != nil }
        let originalIDs = Set(originals.map(\.id))
        guard !originals.isEmpty, originalIDs.count == originals.count,
            originals.allSatisfy({ $0.entity == .task && $0.field == "deleted_at" })
        else { throw SharedDisclosureError.changed }
        let ops = try tx.pendingOps(.command(command), limit: nil).filter { originalIDs.contains($0.entity.id) }
        guard ops.count == originalIDs.count, Set(ops.map(\.entity.id)) == originalIDs,
            ops.allSatisfy({ $0.entity.kind == .task && $0.field == "deleted_at" })
        else { throw SharedDisclosureError.changed }
        try SharedIntentLedger.record(
            ops.map(\.id), in: source.projectID.rawValue, origin: .removedFromShared, account: account, at: now,
            tx: tx)
    }

    /// Undo or redo of a move out of a shared project (``StructureWithdrawal``).
    func undoWithdrawal(_ commandID: CommandID, step: StructureStep, _ withdrawal: StructureWithdrawal)
        async throws -> CommandID
    {
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        guard let gate = disclosureGate,
            withdrawal.account
                == SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        else { throw SharedDisclosureError.changed }
        structureSteps[commandID]?.isUndone = true
        if withdrawal.cancelledLocally || withdrawal.restoredShared {
            let redo = StructureCommand(.moveTaskAcrossScopes(withdrawal.taskID, to: withdrawal.placement))
            do {
                _ = try await performDisclosingMove(
                    redo, gate: gate, rewithdrawing: withdrawal, protection: UndoProtection(step))
                return redo.id
            } catch {
                structureSteps[commandID]?.isUndone = false
                throw error
            }
        }
        let inverseID = CommandID.generate()
        let protection = UndoProtection(step)
        let now = clock.now()
        do {
            let cancelled = try await store.write { tx -> Bool in
                try protection.check(in: tx)
                guard try tx.syncMetadata(AccountIdentity.key) == Data(withdrawal.account.user.utf8) else {
                    throw SharedDisclosureError.changed
                }
                // An unsent move is taken back locally. Once sync may have sent it, nothing
                // is written here: un-trashing the originals writes to the shared project
                // and needs a fresh confirmation (below).
                guard
                    try LocalStructure.cancelLocalCopy(
                        commandID, writes: step.writes, copies: withdrawal.copies, in: tx)
                else { return false }
                _ = try SharedIntentLedger.reconcile(account: withdrawal.account, observation: nil, in: tx)
                try tx.applyLocalChange(LocalChange(commandID: inverseID, ops: [], now: now))
                return true
            }
            if !cancelled { return try await restoreWithdrawn(commandID, step: step, withdrawal, gate: gate) }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        var undone = withdrawal
        undone.cancelledLocally = true
        structureSteps[inverseID] = StructureStep(writes: [], scope: step.scope, withdrawal: undone)
        await syncEngine.trigger(.localChange)
        return inverseID
    }
}

extension LiveRepository {
    /// Undo of a move out of a shared project that sync may have sent (issue #81): the
    /// shared originals (the task and its subtasks) come back and the personal copies go to
    /// the trash, all in one transaction.
    ///
    /// Restoring the originals writes to the shared project, so the user is asked first
    /// with ``SharedDisclosureRequest/Operation/createSharedTask(notes:)`` whose content is
    /// only the originals' `deleted_at` restores (the prompt shows it as a restoration of
    /// `taskCount` tasks; no personal copy data, only the root original's title and notes).
    /// The request and the state it is bound to (``WithdrawalRestore``) are built before the
    /// prompt and again in the write transaction; any difference writes nothing. Only the
    /// originals' restore ops are recorded in ``SharedIntentLedger``
    /// (``SharingOrigin/shared``), in the same transaction. The copies' trash is queued as a
    /// separate, personal command so that the recorded command holds nothing personal. A
    /// move without its move-time snapshot of the whole tree is refused
    /// (``SharedDisclosureError/inverseUnsupported``). The caller has marked the step undone
    /// and resets it when this throws.
    func restoreWithdrawn(
        _ commandID: CommandID, step: StructureStep, _ withdrawal: StructureWithdrawal, gate: SharedDisclosureGate
    ) async throws -> CommandID {
        guard let snapshot = withdrawal.snapshot, !snapshot.entries.isEmpty,
            snapshot.root.original.id == withdrawal.taskID, withdrawal.copies == snapshot.copies
        else { throw SharedDisclosureError.inverseUnsupported }
        let binding = WithdrawalRestore(
            move: commandID, withdrawal: withdrawal, snapshot: snapshot,
            inverse: StructurePlanner.inverse(of: step.writes, now: clock.now()), restoreID: .generate(),
            trashID: .generate(), gate: gate)
        let protection = UndoProtection(step)
        let asked = try await store.read { tx in
            try protection.check(in: tx)
            return try binding.state(in: tx)
        }
        guard await gate.presenter.confirm(asked.request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        let now = clock.now()
        try await store.write { tx in
            try protection.check(applying: binding.restore + binding.trash, in: tx)
            guard try binding.state(in: tx) == asked else { throw SharedDisclosureError.changed }
            try EncryptedWriteGuard.check(
                binding.restore + binding.trash, approved: Set(binding.restore.map { EntityRef.task(TaskID($0.id)) }),
                otherwise: .cannotMoveTask, in: tx)
            try LocalStructure.apply(binding.restore, commandID: binding.restoreID, now: now, in: tx)
            try LocalStructure.apply(binding.trash, commandID: binding.trashID, now: now, in: tx)
            try binding.record(at: now, in: tx)
        }
        var restored = withdrawal
        restored.snapshot = nil
        restored.restoredShared = true
        structureSteps[binding.restoreID] = StructureStep(
            writes: binding.restore + binding.trash, scope: step.scope, withdrawal: restored)
        await syncEngine.trigger(.localChange)
        return binding.restoreID
    }
}

/// Everything the restore of shared originals after a sent move out is bound to (issue
/// #81): the move and what it recorded, the writes that take it back, the commands the
/// restore and the copies' trash are queued as, and the account.
struct WithdrawalRestore: Sendable {
    let move: CommandID
    let withdrawal: StructureWithdrawal
    let snapshot: WithdrawalSnapshot
    /// The whole inverse of the move, as planned once before the prompt.
    let inverse: [FieldWrite]
    /// The originals' `deleted_at` back to `null`: the only writes to the shared project.
    let restore: [FieldWrite]
    /// The personal copies' `deleted_at`.
    let trash: [FieldWrite]
    let restoreID: CommandID
    let trashID: CommandID
    let gate: SharedDisclosureGate

    init(
        move: CommandID, withdrawal: StructureWithdrawal, snapshot: WithdrawalSnapshot, inverse: [FieldWrite],
        restoreID: CommandID, trashID: CommandID, gate: SharedDisclosureGate
    ) {
        self.move = move
        self.withdrawal = withdrawal
        self.snapshot = snapshot
        self.inverse = inverse
        let originals = Set(snapshot.entries.map(\.original.id.rawValue))
        let copies = Set(snapshot.entries.map(\.copyID.rawValue))
        restore = inverse.filter { originals.contains($0.id) }
        trash = inverse.filter { copies.contains($0.id) }
        self.restoreID = restoreID
        self.trashID = trashID
        self.gate = gate
    }

    /// The request to confirm and the stored state it was built from. Any change of the
    /// state between the prompt and the write refuses the restore.
    struct State: Equatable, Sendable {
        var request: SharedDisclosureRequest
        /// ``WithdrawalSnapshot/Original/fields(of:)`` of every original and copy, in
        /// ``WithdrawalSnapshot/entries`` order.
        var originals: [[Data]]
        var copies: [[Data]]
        /// The queued ops on the originals and the copies, all the move's.
        var queued: [OpID]
    }

    /// Throws ``SharedDisclosureError/changed`` unless the account, every original and copy,
    /// the tree (no task added to or taken from it), the source project, its owner and the
    /// user's role, and the outbox are as the move left them, and the writes are exactly
    /// the originals' restores and the copies' trash.
    func state(in tx: any LocalStoreTransaction) throws -> State {
        let deletedAt = TaskField.deletedAt.rawValue
        let entries = snapshot.entries
        let project = withdrawal.projectID
        let originalIDs = Set(entries.map(\.original.id))
        let copyIDs = Set(entries.map(\.copyID))
        let copyOf = snapshot.copies
        // The exact tree and mapping the move recorded, one restore per original and one
        // trash per copy, nothing else and nothing refused.
        guard !entries.isEmpty, entries.count == originalIDs.count, entries.count == copyIDs.count,
            originalIDs.isDisjoint(with: copyIDs), snapshot.root.original.id == withdrawal.taskID,
            withdrawal.copies == copyOf,
            restore.count == entries.count, trash.count == entries.count, inverse.count == 2 * entries.count,
            Set(restore.map(\.id)) == Set(originalIDs.map(\.rawValue)),
            Set(trash.map(\.id)) == Set(copyIDs.map(\.rawValue)),
            restore.allSatisfy({
                $0.entity == .task && $0.field == deletedAt && $0.value == .null && $0.previous != nil
            }),
            trash.allSatisfy({ $0.entity == .task && $0.field == deletedAt && $0.value != .null }),
            try LocalStructure.withoutRefused(inverse, of: move, in: tx) == inverse
        else { throw SharedDisclosureError.changed }
        // The account and server the move was made in, still proven by the store.
        guard
            withdrawal.account == SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user),
            try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8)
        else { throw SharedDisclosureError.changed }
        var originals: [[Data]] = []
        var copies: [[Data]] = []
        var rootRow: TaskItem?
        var rootCopy: TaskItem?
        for (index, entry) in entries.enumerated() {
            let original = entry.original.id
            let copy = entry.copyID
            // The original: the shared task the move deleted, unchanged since, with its
            // timestamps, reminders and comments; the root top-level, a subtask under an
            // original.
            guard let row = try WriteSafety.current(original, in: tx), row.isDeleted,
                TaskField.deletedAt.value(of: row) == entry.tombstone, row.projectID == project,
                index == 0 ? row.parentID == nil : row.parentID.map({ originalIDs.contains($0) }) == true,
                !row.isTitleEncrypted, !row.areNotesEncrypted,
                WithdrawalSnapshot.Original.fields(of: row) == entry.original.fields,
                row.serverFacts == entry.original.serverFacts,
                try WithdrawalSnapshot.Original.registers(of: original, in: tx) == entry.original.registers,
                try tx.reminders(ofTask: original) == entry.original.reminders,
                try tx.comments(ofTask: original) == entry.original.comments
            else { throw SharedDisclosureError.changed }
            // The copy: live, unedited, with what it had at the move, under its original's
            // parent's copy.
            guard let copied = try WriteSafety.current(copy, in: tx), !copied.isDeleted,
                WithdrawalSnapshot.Original.fields(of: copied) == entry.copyFields,
                copied.projectID == withdrawal.placement.projectID,
                index == 0 || copied.parentID?.rawValue == row.parentID.flatMap({ copyOf[$0.rawValue] }),
                try tx.reminders(ofTask: copy) == entry.copyReminders,
                try tx.comments(ofTask: copy) == entry.copyComments
            else { throw SharedDisclosureError.changed }
            if let section = row.sectionID {
                guard let placed = try tx.section(section), placed.deletedAt == nil, placed.projectID == project
                else { throw SharedDisclosureError.changed }
            }
            if index == 0 {
                rootRow = row
                rootCopy = copied
            }
            originals.append(WithdrawalSnapshot.Original.fields(of: row))
            copies.append(WithdrawalSnapshot.Original.fields(of: copied))
        }
        guard let row = rootRow, let copied = rootCopy else { throw SharedDisclosureError.changed }
        // The complete tree: every task (live or deleted) under an original is an original,
        // every task under a copy a copy.
        for task in try tx.trashTasks(includingLiveChildren: true) {
            guard let parent = task.parentID else { continue }
            if originalIDs.contains(parent), !originalIDs.contains(task.id) { throw SharedDisclosureError.changed }
            if copyIDs.contains(parent), !copyIDs.contains(task.id) { throw SharedDisclosureError.changed }
        }
        // The source still shared under the same owner, writable for the user, live and
        // named in plaintext; the copies' destination still personal.
        let directory = try TeamDirectory.read(tx)
        guard let membership = directory.first(where: { $0.projectID == project }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty, owner == withdrawal.ownerID,
            Team(me: nil, memberships: directory).canWriteTasks(in: project),
            try tx.projectDeletedAt(project) == nil,
            let source = try tx.project(project), !source.isArchived, !source.name.isEmpty,
            !EncryptedValue.isEncrypted(source.name),
            copied.projectID.map({ id in !directory.contains { $0.projectID == id } }) ?? true
        else { throw SharedDisclosureError.changed }
        // Nothing but the move queued for an original or a copy, nothing of it refused,
        // and nothing queued that attaches to either.
        let bound = Set(originalIDs.map(\.rawValue)).union(copyIDs.map(\.rawValue))
        var queued: [OpID] = []
        for op in try tx.pendingOps(.all, limit: nil) {
            if op.commandID == move, op.status.isRejected || op.status.isFailed {
                throw SharedDisclosureError.changed
            }
            if op.entity.kind == .task, bound.contains(op.entity.id) {
                guard op.commandID == move else { throw SharedDisclosureError.changed }
                queued.append(op.id)
            } else if ["parent_id", "task_id"].contains(op.field),
                let target = try? JSONDecoder().decode(String.self, from: op.value), bound.contains(target)
            {
                throw SharedDisclosureError.changed
            }
        }
        let request = SharedDisclosureRequest(
            operation: .createSharedTask(notes: row.notes), accountID: gate.accountID, server: gate.server,
            user: gate.user, commandID: restoreID, taskID: row.id, sourceProjectID: copied.projectID,
            destinationProjectID: project, ownerID: owner, title: row.title, taskCount: entries.count,
            destinationName: source.name, contentRevision: restore)
        return State(request: request, originals: originals, copies: copies, queued: queued)
    }

    /// Checks the queued restores and trash against the planned writes and records only the
    /// originals' restore ops in the ledger; anything else rolls the whole restore back.
    func record(at date: Date, in tx: any LocalStoreTransaction) throws {
        let deletedAt = TaskField.deletedAt.rawValue
        let restored = try tx.pendingOps(.command(restoreID), limit: nil)
        let trashed = try tx.pendingOps(.command(trashID), limit: nil)
        let back = Dictionary(restore.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let away = Dictionary(trash.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard !restore.isEmpty, back.count == restore.count, away.count == trash.count,
            restored.count == restore.count, Set(restored.map(\.entity.id)) == Set(back.keys),
            restored.allSatisfy({ op in
                guard let write = back[op.entity.id] else { return false }
                return op.entity.kind == .task && op.field == deletedAt && write.field == deletedAt
                    && write.value == .null && op.value == LocalStructure.value(write.value)
                    && !op.status.isRejected
            }),
            trashed.count == trash.count, Set(trashed.map(\.entity.id)) == Set(away.keys),
            trashed.allSatisfy({ op in
                guard let write = away[op.entity.id] else { return false }
                return op.entity.kind == .task && op.field == deletedAt
                    && op.value == LocalStructure.value(write.value)
            })
        else { throw SharedDisclosureError.changed }
        try SharedIntentLedger.record(
            restored.map(\.id), in: withdrawal.projectID.rawValue, origin: .shared, account: withdrawal.account,
            at: date, tx: tx)
    }
}

/// What a structure step of an encrypted session disclosed to a shared project, or took
/// back from it (issue #81). Kept with the step so that its undo, and the redo after that,
/// go through the same checks as the confirmed move: the inverse is recorded in the
/// sharing-intent ledger in its write transaction, and a redo that brings the copies back
/// asks the user again.
struct StructureDisclosure: Sendable, Equatable {
    /// The account the move was confirmed for.
    var account: SharedIntentAccount
    var projectID: ProjectID
    /// The owner the cached memberships named when the user confirmed.
    var ownerID: String
    /// The personal task the user confirmed (the root of the copied subtree).
    var taskID: TaskID
    /// The copies in the shared project, by personal original.
    var copies: [String: String]
    /// The consent the step's copy ops were recorded with.
    var consent: DisclosureConsent
    /// `true` while the step leaves the copies live in the project (the move or a redo);
    /// `false` for an undo that put them in the trash and restored the originals.
    var discloses: Bool
    var placement: TaskPlacement
    var cancelledLocally = false

    /// `true` when `writes` touch only the copies and originals of this disclosure, each
    /// once and only its `deleted_at`: the copies go to the trash and the originals come
    /// back when `copiesLive` is `false`, and the other way round when it is `true`.
    /// Anything else, a write on another entity or field included, is not covered.
    func covers(_ writes: [FieldWrite], copiesLive: Bool) -> Bool {
        let copyIDs = Set(copies.values)
        let originalIDs = Set(copies.keys)
        guard !copies.isEmpty, copyIDs.count == copies.count, copyIDs.isDisjoint(with: originalIDs),
            writes.count == copies.count * 2, Set(writes.map(\.id)) == copyIDs.union(originalIDs)
        else { return false }
        return writes.allSatisfy { write in
            guard write.entity == .task, write.field == "deleted_at" else { return false }
            let trashed = write.value != .null
            return copyIDs.contains(write.id) ? trashed != copiesLive : trashed == copiesLive
        }
    }
}

extension LiveRepository {
    /// Undo or redo of a step that disclosed tasks to a shared project, or took them back.
    func undoDisclosure(_ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure) async throws
        -> CommandID
    {
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        // Only the session the move was confirmed in may undo it: never another account.
        guard let gate = disclosureGate,
            disclosure.account == SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        else { throw SharedDisclosureError.changed }
        if disclosure.cancelledLocally {
            // The copies never left this device and were removed. Build a fresh move
            // from the originals and ask again, including any edits made since undo.
            structureSteps[commandID]?.isUndone = true
            let redo = StructureCommand(.moveTaskAcrossScopes(disclosure.taskID, to: disclosure.placement))
            do {
                _ = try await performDisclosingMove(
                    redo, gate: gate, replaying: disclosure, protection: UndoProtection(step))
                return redo.id
            } catch {
                structureSteps[commandID]?.isUndone = false
                throw error
            }
        }
        return disclosure.discloses
            ? try await withdrawDisclosure(commandID, step: step, disclosure)
            : try await redisclose(commandID, step: step, disclosure, gate: gate)
    }

    /// Takes a confirmed move back: the copies go to the trash, the originals come back.
    ///
    /// The copies' `deleted_at` ops reach the shared project in plaintext like any of its
    /// ops, so they are recorded in ``SharedIntentLedger`` in the same transaction, under the
    /// consent of the move they take back. They carry no personal content: only the moment
    /// the copies, which the user agreed to disclose, were trashed. The originals' ops stay
    /// personal and unrecorded. A write the disclosure does not cover, a changed owner or
    /// a ledger refusal (the project no longer shared, the copies moved elsewhere) writes
    /// nothing, and the step stays available for undo.
    private func withdrawDisclosure(_ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure)
        async throws -> CommandID
    {
        let inverse = StructurePlanner.inverse(of: step.writes, now: clock.now())
        guard !inverse.isEmpty else { throw StructureError.nothingToUndo }
        structureSteps[commandID]?.isUndone = true
        let inverseID = CommandID.generate()
        let protection = UndoProtection(step)
        let now = clock.now()
        let allowed: [FieldWrite]
        let cancelled: Bool
        do {
            (allowed, cancelled) = try await store.write { tx in
                let allowed = try LocalStructure.withoutRefused(inverse, of: commandID, in: tx)
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                try protection.check(applying: allowed, in: tx)
                guard disclosure.covers(allowed, copiesLive: false) else { throw SharedDisclosureError.changed }
                guard try tx.syncMetadata(AccountIdentity.key) == Data(disclosure.account.user.utf8) else {
                    throw SharedDisclosureError.changed
                }
                if try LocalStructure.cancelLocalCopy(
                    commandID, writes: step.writes, copies: disclosure.copies, in: tx)
                {
                    _ = try SharedIntentLedger.reconcile(account: disclosure.account, observation: nil, in: tx)
                    try tx.applyLocalChange(LocalChange(commandID: inverseID, ops: [], now: now))
                    return (allowed, true)
                }
                try Self.requireDestination(of: disclosure, in: tx)
                try EncryptedWriteGuard.check(
                    allowed, approved: Set(disclosure.copies.values.map { EntityRef.task(TaskID($0)) }),
                    otherwise: .cannotMoveTask, in: tx)
                try LocalStructure.apply(allowed, commandID: inverseID, now: now, in: tx)
                try Self.recordCopies(
                    of: disclosure, command: inverseID, consent: disclosure.consent, at: now, in: tx)
                return (allowed, false)
            }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        var withdrawn = disclosure
        withdrawn.discloses = false
        withdrawn.cancelledLocally = cancelled
        structureSteps[inverseID] = StructureStep(writes: allowed, scope: step.scope, disclosure: withdrawn)
        await syncEngine.trigger(.localChange)
        return inverseID
    }

    /// Redo of a confirmed move after its undo: brings the copies back into the shared
    /// project and trashes the originals again. That discloses the copies anew, so the user
    /// is asked again, and the request built again in the write transaction (account,
    /// owner, destination, the rows of copies and originals, the writes) must equal the one
    /// they confirmed. The copies' ops are recorded with that new consent in the same
    /// transaction. A refusal, a change or a ledger failure writes nothing and the undo
    /// stays available for redo.
    private func redisclose(
        _ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure, gate: SharedDisclosureGate
    ) async throws -> CommandID {
        let redo = StructurePlanner.inverse(of: step.writes, now: clock.now())
        guard !redo.isEmpty else { throw StructureError.nothingToUndo }
        guard disclosure.covers(redo, copiesLive: true) else { throw SharedDisclosureError.changed }
        // Taken before the first suspension: a second redo of the same step is refused
        // while the user is asked.
        structureSteps[commandID]?.isUndone = true
        let redoID = CommandID.generate()
        let protection = UndoProtection(step)
        let written: (writes: [FieldWrite], consent: DisclosureConsent)
        do {
            let asked = try await store.read { tx in
                try protection.check(applying: redo, in: tx)
                return try Self.redisclosure(of: disclosure, writes: redo, commandID: redoID, gate: gate, in: tx)
            }
            guard await gate.presenter.confirm(asked.request) else { throw SharedDisclosureError.declined }
            try Task.checkCancellation()
            let now = clock.now()
            written = try await store.write { tx -> (writes: [FieldWrite], consent: DisclosureConsent) in
                try protection.check(applying: redo, in: tx)
                let current = try Self.redisclosure(
                    of: disclosure, writes: redo, commandID: redoID, gate: gate, in: tx)
                guard current == asked else { throw SharedDisclosureError.changed }
                let allowed = try LocalStructure.withoutRefused(redo, of: commandID, in: tx)
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                // All of the redo or nothing: never the copies without the originals' trash.
                guard allowed == redo else { throw SharedDisclosureError.changed }
                try EncryptedWriteGuard.check(
                    allowed, approved: Set(disclosure.copies.values.map { EntityRef.task(TaskID($0)) }),
                    otherwise: .cannotMoveTask, in: tx)
                try LocalStructure.apply(allowed, commandID: redoID, now: now, in: tx)
                let consent = DisclosureConsent(
                    user: disclosure.account.user, projectID: disclosure.projectID.rawValue,
                    source: ScopeEntity(kind: EntityKind.task.rawValue, id: disclosure.taskID.rawValue),
                    grantedAt: now)
                try Self.recordCopies(of: disclosure, command: redoID, consent: consent, at: now, in: tx)
                return (allowed, consent)
            }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        var disclosed = disclosure
        disclosed.consent = written.consent
        disclosed.discloses = true
        structureSteps[redoID] = StructureStep(writes: written.writes, scope: step.scope, disclosure: disclosed)
        await syncEngine.trigger(.localChange)
        return redoID
    }

    /// The request a redo asks the user to confirm, with the rows it was built from.
    struct Redisclosure: Equatable, Sendable {
        var request: SharedDisclosureRequest
        /// The originals and their copies as stored, in a fixed order: any change of them
        /// while the user is asked refuses the redo.
        var rows: [TaskItem?]
    }

    static func redisclosure(
        of disclosure: StructureDisclosure, writes: [FieldWrite], commandID: CommandID, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> Redisclosure {
        try requireDestination(of: disclosure, in: tx)
        guard let project = try tx.project(disclosure.projectID), !project.name.isEmpty,
            !EncryptedValue.isEncrypted(project.name)
        else { throw SharedDisclosureError.changed }
        let shared = Set(try TeamDirectory.read(tx).map(\.projectID))
        let originals = disclosure.copies.keys.sorted()
        var rows: [TaskItem?] = []
        for original in originals {
            guard let copy = disclosure.copies[original],
                let originalRow = try WriteSafety.current(TaskID(original), in: tx),
                let copyRow = try WriteSafety.current(TaskID(copy), in: tx),
                // The copies are still in the project, the originals still personal.
                copyRow.projectID == disclosure.projectID,
                originalRow.projectID.map({ !shared.contains($0) }) ?? true
            else { throw SharedDisclosureError.changed }
            rows += [originalRow, copyRow]
        }
        guard let rootCopy = disclosure.copies[disclosure.taskID.rawValue],
            let root = try WriteSafety.current(TaskID(rootCopy), in: tx),
            let original = try WriteSafety.current(disclosure.taskID, in: tx)
        else { throw SharedDisclosureError.changed }
        let request = SharedDisclosureRequest(
            operation: .redoMoveTaskAcrossScopes, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: commandID, taskID: disclosure.taskID, sourceProjectID: original.projectID,
            destinationProjectID: disclosure.projectID, ownerID: disclosure.ownerID, title: root.title,
            taskCount: disclosure.copies.count, destinationName: project.name, contentRevision: writes)
        return Redisclosure(request: request, rows: rows)
    }

    /// Throws ``SharedDisclosureError/changed`` unless the cached memberships still list the
    /// project with the owner named when the user confirmed.
    static func requireDestination(of disclosure: StructureDisclosure, in tx: any LocalStoreTransaction) throws {
        guard let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == disclosure.projectID }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty, owner == disclosure.ownerID
        else { throw SharedDisclosureError.changed }
    }

    /// Records the ops of `command` on the copies of `disclosure` in the ledger. The
    /// command must consist of exactly the copies' and the originals' `deleted_at` ops, one
    /// each: nothing else it queued is ever authorized for the project.
    static func recordCopies(
        of disclosure: StructureDisclosure, command: CommandID, consent: DisclosureConsent, at now: Date,
        in tx: any LocalStoreTransaction
    ) throws {
        let copyIDs = Set(disclosure.copies.values)
        let originalIDs = Set(disclosure.copies.keys)
        let ops = try tx.pendingOps(.command(command), limit: nil)
        guard ops.count == disclosure.copies.count * 2,
            ops.allSatisfy({ $0.entity.kind == .task && $0.field == "deleted_at" }),
            Set(ops.map(\.entity.id)) == copyIDs.union(originalIDs)
        else { throw SharedDisclosureError.changed }
        let copyOps = ops.filter { copyIDs.contains($0.entity.id) }.map(\.id)
        try SharedIntentLedger.record(
            copyOps, in: disclosure.projectID.rawValue, origin: .disclosedPersonal(consent),
            account: disclosure.account, at: now, tx: tx)
    }
}
#endif
