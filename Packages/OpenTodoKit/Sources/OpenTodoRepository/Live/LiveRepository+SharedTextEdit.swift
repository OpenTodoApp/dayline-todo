#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Asks before a direct change in a shared project of an encrypted session is queued: a
    /// new task or subtask, an update of a task's own fields, its completion, its deletion,
    /// its order or section in the project, or a comment of the user's own (issue #81). Any
    /// other command, or one with unsupported content, returns `nil`: it has no approval, so
    /// writing it is refused (``EncryptedWriteGuard``).
    ///
    /// Every command asks for itself: deleting a task with subtasks is one command, and one
    /// question, per task. The undo of a confirmed deletion, and its redo, only stand for the
    /// task as that deletion left it (``SharedTextApproval/isUnchanged(_:since:)``).
    ///
    /// A command carries no evidence of where its editor opened. Never infer consent from
    /// the task's current project alone. In particular, a draft may predate a share.
    ///
    /// - Parameter resolving: `true` for a command that is performed, which the write path
    ///   resolves against the stored task (``Command/resolved(current:)``); `false` for the
    ///   inverse of an undo, which is written as it is.
    /// - Parameter protection: of a change that is tried again (``performUnlessKeptAway(_:since:on:)``).
    func confirmSharedTextEdit(
        _ command: Command, resolving: Bool = true, retrying protection: UndoProtection? = nil,
        reversing: DefaultReminder.Undo? = nil, now: Date
    ) async throws -> SharedTextApproval? {
        guard let gate = disclosureGate, SharedTextApproval.isCandidate(command) else { return nil }
        let calendar = calendar
        let request = try await store.read { tx -> SharedDisclosureRequest? in
            guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil else { return nil }
            // Another owner's project can have the ID by now. The question would name it.
            try protection?.check(in: tx)
            let current = try WriteSafety.current(command.taskID, in: tx)
            let project: ProjectID?
            if case let .create(_, task) = command, resolving {
                guard current == nil else { return nil }
                project = task.projectID
            } else {
                // The undo of a deletion too: without a row the server purged the task, and
                // writing it anew would publish all of it again.
                project = current?.projectID
            }
            guard let project, try TeamDirectory.read(tx).contains(where: { $0.projectID == project }) else {
                return nil
            }
            // Nobody is asked about a time whose facts changed since it was picked. The write checks again.
            try WriteSafety.checkScheduleReview(of: command, current: current, in: tx)
            let resolved = resolving ? command.resolved(current: current) : command
            let comment = try resolved.commentID.flatMap { try tx.comment($0) }
            guard SharedTextApproval.isSupported(resolved, previous: current, comment: comment, user: gate.user),
                try SharedTextApproval.canReadRule(for: resolved, previous: current, in: tx)
            else { return nil }
            if case let .create(_, task) = resolved, current == nil {
                // The write refuses these with their own reasons, so nobody is asked first.
                guard try tx.projectDeletedAt(project) == nil, try tx.project(project)?.isArchived != true,
                    try SharedTextApproval.hasSharedParents(task, in: project, tx: tx)
                else { return nil }
            }
            if !resolving, case let .delete(_, restored) = resolved {
                // A redo deletes what the undo brought back, never what somebody changed since.
                guard let current, SharedTextApproval.isUnchanged(current, since: restored) else { return nil }
            }
            // Nobody is asked about a change that is then refused: one the task or the user's
            // role rules out, or one with an op an encrypted account cannot send.
            let plan = try Self.plan(
                resolved, now: now, calendar: calendar, carry: resolving ? .derive : .restore([]),
                user: resolving || resolved.kind == .create ? self.userID : nil, reversing: reversing, in: tx)
            try SharedTextApproval.refuseCarried(plan.carried, of: resolved)
            let change = SharedTextApproval.Change(
                command: resolved, previous: current, updated: plan.updated, previousComment: comment,
                updatedComment: plan.comments.first, ops: plan.ops)
            if SharedTextApproval.isPlacement(resolved) {
                guard try SharedTextApproval.placement(of: change, in: project, tx: tx) != nil else { return nil }
                // Only an undo or redo puts a task under a parent again. No list, menu or
                // Shortcut gives an existing task another parent, so no command here should.
                if resolving, let parent = plan.updated.parentID, parent != current?.parentID { return nil }
            }
            try EncryptedWriteGuard.check(resolved, ops: plan.ops, approved: [change.entity], in: tx)
            return try SharedTextApproval.request(change, gate: gate, in: tx)
        }
        guard let request else { return nil }
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        return SharedTextApproval(gate: gate, confirmed: request)
    }
}

/// Short-lived approval only for the exact fields and values shown, of one task or one
/// comment in one shared project. Other commands, moves, copies and undo never inherit it. The
/// sync engine independently checks current access.
///
/// A new order or section is bound to the task's stored place and to every task above it, too
/// (``placement(of:in:tx:)``).
///
/// A deletion and the undo of one write only `deleted_at`, which says nothing about the task.
/// They are bound to all of it (``SharedDisclosureRequest/contents``), so a task that anybody
/// changes while the user is asked is neither deleted nor brought back.
struct SharedTextApproval: Sendable {
    let gate: SharedDisclosureGate
    let confirmed: SharedDisclosureRequest

    /// A change as it was planned in one transaction: the rows before it, the rows it
    /// leaves, and its ops. Make it before the change is applied.
    struct Change {
        var command: Command
        /// The task before the change; `nil` when the command creates it.
        var previous: TaskItem?
        var updated: TaskItem
        /// The comment of a comment command before the change; `nil` for a new one.
        var previousComment: TaskComment?
        var updatedComment: TaskComment?
        var ops: [LocalOp]

        /// The one entity an approval covers: the comment of a comment command, else the task.
        var entity: EntityRef { SharedTextApproval.entity(of: command) }

        /// The ops the user is asked about.
        var covered: [LocalOp] { ops.filter { $0.entity == entity } }

        /// Whether the change writes nothing but ``entity`` and reminders. A new date moves the
        /// user's own reminders of the task (``WriteSafety``). They belong to the account and
        /// are never sent to the project, so they are neither shown nor recorded.
        var staysOnEntity: Bool { ops.allSatisfy { $0.entity == entity || $0.entity.kind == .reminder } }
    }

    /// Fields a new shared task may write. Each must carry the task's own value or the
    /// schema default checked in ``isSupported(_:previous:comment:user:)``.
    private static let creationFields: Set<TaskField> = [
        .title, .description, .due, .priority, .labels, .projectID, .sectionID, .parentID, .position, .createdAt,
        .completedAt, .deletedAt, .workspaceID, .assigneeID, .deadline, .start, .evening, .dayPart, .sector, .location,
        .estimateMinutes,
    ]
    /// Fields an update may write. A new order is an update of its own (``orderFields``).
    private static let updateFields: Set<TaskField> = [
        .title, .description, .priority, .due, .labels, .deadline, .start, .evening, .dayPart, .sector, .location,
        .assigneeID, .estimateMinutes,
    ]
    /// The only field a new order writes.
    private static let orderFields: Set<TaskField> = [.position]
    /// Fields a move within the project may write. The project is written unchanged.
    private static let moveFields: Set<TaskField> = [.projectID, .sectionID, .parentID, .position]
    /// A server fact, not a modelled field (``CommandOps``).
    private static let recurrence = TaskFactField.recurrence.rawValue
    private static let completedBy = "completed_by"
    private static let body = "body"
    private static let mentions = "mentions"
    /// The fields of a new comment (``CommandOps/commentOps(for:restoring:updated:)``).
    private static let commentFields: Set<String> = [
        "task_id", "author_id", body, "parent_id", mentions, "created_at", "edited_at", TaskField.deletedAt.rawValue,
    ]
    /// Stands for the time of a deletion, which is known only when it is written.
    private static let deletionTime = FieldValue.bool(true)

    /// Whether `command` is of a kind that may ask at all.
    static func isCandidate(_ command: Command) -> Bool {
        switch command {
        case .create, .delete, .update, .move, .complete, .uncomplete, .addComment, .deleteComment: true
        default: false
        }
    }

    /// The entity an approval of `command` covers.
    static func entity(of command: Command) -> EntityRef {
        command.commentID.map(EntityRef.comment) ?? .task(command.taskID)
    }

    /// Whether `command`, resolved against `previous` and `comment`, is a direct change this
    /// approval can cover. Anything else stays unrecorded.
    ///
    /// - Parameters:
    ///   - comment: the stored comment of a comment command, possibly a tombstone.
    ///   - user: the server user who is asked, the only author of a comment here.
    static func isSupported(
        _ command: Command, previous: TaskItem?, comment: TaskComment? = nil, user: String
    ) -> Bool {
        switch command {
        case let .create(_, task):
            // Over a tombstone: the undo of a deletion, for exactly the task it deleted.
            if let previous {
                return previous.isDeleted && canShowWhole(previous) && isUnchanged(previous, since: task)
            }
            return task.location?.sealed == nil && task.completedAt == nil && task.deletedAt == nil
                && !task.isOccurrence && canShowSeries(task)
                && CommandOps.fields(of: command).allSatisfy(creationFields.contains)
        case .delete:
            // The payload may be a list row without all its fields; the stored task counts.
            guard let previous else { return false }
            return !previous.isDeleted && canShowWhole(previous)
        case let .complete(_, _, _, occurrence):
            guard let previous, occurrence == nil else { return false }
            return !previous.isRecurring && !previous.isOccurrence && previous.completedAt == nil
        case .uncomplete:
            guard let previous else { return false }
            return !previous.isRecurring && !previous.isOccurrence && previous.completedAt != nil
        case let .move(_, _, from, to):
            guard let previous else { return false }
            return isMoveWithinProject(from: from, to: to, of: previous)
                && CommandOps.fields(of: command).allSatisfy(moveFields.contains)
        case let .update(_, _, changes):
            if changes.scheduleReview != nil {
                guard let previous else { return false }
                return isPlannedTime(changes, of: previous)
            }
            if let previous, changes.position != nil {
                return isReorder(changes, of: previous) && CommandOps.fields(of: command) == [.position]
            }
            // Equal only when nothing else changes: no order, and no review, which has its own rule above.
            guard let previous, !changes.isEmpty,
                changes
                    == TaskChanges(
                        title: changes.title, notes: changes.notes, due: changes.due, priority: changes.priority,
                        labelIDs: changes.labelIDs, deadline: changes.deadline, start: changes.start,
                        evening: changes.evening, location: changes.location, dayPart: changes.dayPart,
                        sector: changes.sector, recurrence: changes.recurrence, assignee: changes.assignee,
                        estimateMinutes: changes.estimateMinutes)
            else { return false }
            if changes.recurrence != nil || (changes.due != nil && (previous.isRecurring || previous.isOccurrence)) {
                // An occurrence stands for one date of its series, and a completed series has
                // no next one.
                var updated = previous
                changes.apply(to: &updated)
                guard previous.canEditRepeat, canShow(previous.serverFacts.recurrence), canShowSeries(updated) else {
                    return false
                }
            }
            // What cannot be read cannot be shown.
            if let location = changes.location?.new, location.sealed != nil { return false }
            return CommandOps.fields(of: command).allSatisfy(updateFields.contains)
        case let .addComment(_, new):
            guard let previous, new.taskID == previous.id, new.authorID == user, new.guestName == nil else {
                return false
            }
            if let comment {
                // Only the user's own deleted comment comes back, as it is stored.
                return comment.isDeleted && comment.taskID == previous.id && comment.authorID == user
                    && comment.guestName == nil && !comment.isBodyEncrypted
            }
            return new.parentID == nil && new.editedAt == nil && !new.isBodyEncrypted
                && CommentText.body(from: new.body) == new.body
        case .deleteComment:
            guard let previous, let comment else { return false }
            return comment.taskID == previous.id && comment.canBeDeleted(by: user) && !comment.isBodyEncrypted
        default:
            return false
        }
    }

    /// Whether `changes` give `task` a time and do nothing else, as Plan Today does: the new due date,
    /// and what one clears with it (``Command/resolved(current:)``, This Evening on an overdue task).
    ///
    /// The review must be of a row of this task and name no reminder. Move to Tomorrow in a
    /// notification names the one it came from, and has no approval. Whether the facts of the review
    /// still hold is checked before the question and in the write
    /// (``WriteSafety/checkScheduleReview(of:current:in:)``).
    private static func isPlannedTime(_ changes: TaskChanges, of task: TaskItem) -> Bool {
        guard let review = changes.scheduleReview, review.isOfRow(task.id), let due = changes.due,
            due.old == task.due, due.new?.time != nil, !task.isRecurring, !task.isOccurrence, !task.isTitleEncrypted
        else { return false }
        var planned = TaskChanges(due: due)
        planned.scheduleReview = review
        if task.start == .someday { planned.start = FieldChange(old: .someday, new: nil) }
        if let sector = task.sector { planned.sector = FieldChange(old: sector, new: nil) }
        if task.evening { planned.setPartOfDay(nil, current: task) }
        return changes == planned
    }

    /// Whether the sheet can show `rule`: in words, or as it is stored when this client cannot
    /// read it (as the Repeat row does).
    static func canShow(_ rule: String?) -> Bool {
        guard let rule else { return true }
        if RepeatRule.parse(rule) != nil { return true }
        return rule.count <= RepeatRule.maximumLength && !rule.allSatisfy(\.isWhitespace)
            && !EncryptedValue.isEncrypted(rule)
    }

    /// Whether the rule `task` has, if any, can be shown and has the due date it needs.
    private static func canShowSeries(_ task: TaskItem) -> Bool {
        canShow(task.serverFacts.recurrence) && (!task.isRecurring || task.due != nil)
    }

    /// Whether the user can be told what a deletion takes away or a restore brings back: a
    /// task in plaintext, with a rule the sheet can show. An occurrence stands for one date of
    /// its series, and neither deleting nor restoring it is a change of a task alone.
    static func canShowWhole(_ task: TaskItem) -> Bool {
        !task.isOccurrence && !task.isTitleEncrypted && !task.areNotesEncrypted && task.location?.sealed == nil
            && canShow(task.serverFacts.recurrence)
    }

    /// Whether `task`, as stored now, is the one a deletion or the undo of one left: every
    /// modelled field and server fact, and while it is deleted the very same deletion.
    static func isUnchanged(_ task: TaskItem, since logged: TaskItem) -> Bool {
        task.serverFacts == logged.serverFacts
            && TaskField.allCases.allSatisfy { field in
                (field == .deletedAt && !task.isDeleted) || field.value(of: task) == field.value(of: logged)
            }
    }

    /// `false` for a change of a series' date or rule, its deletion or its return, whose stored
    /// rule is not a text: this client knows only that there is one, so it can neither show it
    /// nor write it back.
    static func canReadRule(
        for command: Command, previous: TaskItem?, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard let previous, previous.isRecurring else { return true }
        switch command {
        case let .update(_, _, changes) where changes.due != nil || changes.recurrence != nil: break
        case .create, .delete: break
        default: return true
        }
        return try WriteSafety.hasReadableRule(previous.id, rule: previous.serverFacts.recurrence, in: tx)
    }

    /// Refuses a new time or zone of a series that also goes to its open occurrences
    /// (``WriteSafety/carriedDues(for:current:in:)``): they are tasks of their own, which an
    /// approval of the series does not cover.
    static func refuseCarried(_ carried: [Command], of command: Command) throws {
        guard carried.isEmpty else {
            throw CommandError.unsupported(command.taskID, .recurringSeriesWithOpenOccurrences)
        }
    }

    /// Whether `task` stands at the top level or under live tasks of `project` alone. A task
    /// that one link places in another project, or that only inherits its project, never
    /// counts: it belongs to more than the audience the user is asked about.
    ///
    /// - Parameter allowingDeleted: `true` for a deletion and its way back. A subtree is
    ///   deleted from the parent down and brought back from the subtasks up, one command per
    ///   task, so a parent can be in the Trash. It still has to be known here: every parent is
    ///   part of the scope that ``EncryptedScopeResolver`` proves before anything is sent.
    static func hasSharedParents(
        _ task: TaskItem, in project: ProjectID, allowingDeleted: Bool = false, tx: any LocalStoreTransaction
    ) throws -> Bool {
        try sharedParents(of: task, in: project, allowingDeleted: allowingDeleted, tx: tx) != nil
    }

    /// Every task above `task`, from its parent up, or `nil` when one of them doesn't count
    /// (``hasSharedParents(_:in:allowingDeleted:tx:)``) or `task` would be under itself.
    static func sharedParents(
        of task: TaskItem, in project: ProjectID, allowingDeleted: Bool = false, tx: any LocalStoreTransaction
    ) throws -> [TaskID]? {
        var parents: [TaskID] = []
        var seen: Set<TaskID> = [task.id]
        var next = task.parentID
        while let id = next {
            guard seen.insert(id).inserted, let parent = try tx.task(id), allowingDeleted || !parent.isDeleted,
                parent.projectID == project, !parent.isTitleEncrypted
            else { return nil }
            parents.append(id)
            next = parent.parentID
        }
        return parents
    }

    static func request(
        _ change: Change, gate: SharedDisclosureGate, in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest {
        let command = change.command
        let id = command.taskID
        let updated = change.updated
        guard
            isSupported(command, previous: change.previous, comment: change.previousComment, user: gate.user),
            try canReadRule(for: command, previous: change.previous, in: tx),
            updated.id == id, let project = updated.projectID,
            change.previous == nil || change.previous?.projectID == project,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID, !owner.rawValue.isEmpty,
            let name = try tx.project(project)?.name, !name.isEmpty,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8)
        else { throw SharedDisclosureError.changed }
        let operation: SharedDisclosureRequest.Operation
        var contents: [SharedDisclosureRequest.Contents] = []
        switch command {
        case .create:
            if let previous = change.previous {
                guard try canComeBack(previous, to: project, in: tx) else { throw SharedDisclosureError.changed }
                contents = [.init(previous)]
            }
            if let section = updated.sectionID {
                guard let row = try tx.section(section), row.deletedAt == nil, row.projectID == project else {
                    throw SharedDisclosureError.changed
                }
            }
            guard try hasSharedParents(updated, in: project, allowingDeleted: change.previous != nil, tx: tx)
            else { throw SharedDisclosureError.changed }
            operation = .createSharedTask(notes: updated.notes)
        case .delete:
            guard let previous = change.previous,
                try hasSharedParents(previous, in: project, allowingDeleted: true, tx: tx)
            else { throw SharedDisclosureError.changed }
            contents = [.init(previous)]
            operation = .deleteTask(notes: previous.notes)
        case let .update(_, _, changes):
            // The editor's old values must still be the stored ones.
            guard let previous = change.previous, startsFrom(previous, changes) else {
                throw SharedDisclosureError.changed
            }
            if isPlacement(command) {
                guard let place = try placement(of: change, in: project, tx: tx) else {
                    throw SharedDisclosureError.changed
                }
                operation = .placeTask(place)
            } else {
                operation = .editTaskText(notes: changes.notes?.new)
            }
        case .move:
            guard let previous = change.previous, startsFrom(previous, command),
                let place = try placement(of: change, in: project, tx: tx)
            else { throw SharedDisclosureError.changed }
            operation = .placeTask(place)
        case .complete, .uncomplete:
            operation = .editTaskText(notes: nil)
        case .addComment:
            guard let comment = change.updatedComment else { throw SharedDisclosureError.changed }
            // A comment the server never had is written whole again, also over a tombstone.
            let isWhole = change.covered.contains { $0.field == body }
            operation = isWhole ? .addComment(body: comment.body) : .restoreComment(body: comment.body)
        case .deleteComment:
            guard let comment = change.previousComment else { throw SharedDisclosureError.changed }
            operation = .deleteComment(body: comment.body)
        default:
            throw SharedDisclosureError.changed
        }
        guard let names = try Self.names(of: change, in: membership, user: gate.user, tx: tx) else {
            throw SharedDisclosureError.changed
        }
        return SharedDisclosureRequest(
            operation: operation, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: command.id, taskID: id, sourceProjectID: project, destinationProjectID: project,
            ownerID: owner.rawValue, title: updated.title, taskCount: 1, destinationName: name,
            contentRevision: try writes(of: change), names: names, keptRule: keptRule(of: change),
            contents: contents)
    }

    /// Whether a deleted task may be written to `project` again: a live project that is not
    /// archived, and no change of the task that failed or was refused, after which the server
    /// may hold another state than the one the user is shown.
    static func canComeBack(
        _ task: TaskItem, to project: ProjectID, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard try tx.projectDeletedAt(project) == nil, let row = try tx.project(project), !row.isArchived else {
            return false
        }
        return try tx.pendingOps(.entity(.task(task.id)), limit: nil).allSatisfy {
            !$0.status.isFailed && !$0.status.isRejected
        }
    }

    /// The rule of a series whose date moves without it, or that is deleted or comes back with
    /// it: it decides every date that follows, so the sheet shows it and the answer is bound
    /// to it.
    private static func keptRule(of change: Change) -> String? {
        let fields = Set(change.covered.map(\.field))
        guard !fields.contains(recurrence) else { return nil }
        switch change.command.kind {
        case .update where fields.contains(TaskField.due.rawValue), .create, .delete:
            return change.previous?.serverFacts.recurrence
        default:
            return nil
        }
    }

    /// Whether the old values of `changes` are the stored ones, byte for byte.
    private static func startsFrom(_ previous: TaskItem, _ changes: TaskChanges) -> Bool {
        var before = previous
        changes.inverse.apply(to: &before)
        return hasSameContent(before, previous)
    }

    /// Whether every modelled field and the repeat rule of `a` and `b` hold the same bytes.
    static func hasSameContent(_ a: TaskItem, _ b: TaskItem) -> Bool {
        TaskField.allCases.allSatisfy { $0.value(of: a) == $0.value(of: b) } && ruleValue(of: a) == ruleValue(of: b)
    }

    /// The repeat rule of `task` as an op writes it.
    static func ruleValue(of task: TaskItem) -> Data {
        JSONCoding.encode(task.serverFacts.recurrence)
    }

    /// The value `field` has in `task` before a change writes it; `nil` for a field a change
    /// of a task's own content does not write.
    static func value(of field: String, in task: TaskItem) -> Data? {
        field == recurrence ? ruleValue(of: task) : TaskField(rawValue: field)?.value(of: task)
    }

    /// The writes the user confirms: every op of the covered entity, each field once, and
    /// only the fields a change of this kind writes.
    private static func writes(of change: Change) throws -> [FieldWrite] {
        let covered = change.covered
        let isDeletion = change.command.kind == .deleteComment || change.command.kind == .delete
        let allowed: Set<String> =
            switch change.command {
            case .create: Set(creationFields.map(\.rawValue)).union([recurrence])
            case .update where isPlacement(change.command): Set(orderFields.map(\.rawValue))
            case .update: Set(updateFields.map(\.rawValue)).union([recurrence])
            case .move: Set(moveFields.map(\.rawValue))
            case .complete, .uncomplete: [TaskField.completedAt.rawValue, completedBy]
            case .addComment: commentFields
            case .delete, .deleteComment: [TaskField.deletedAt.rawValue]
            default: []
            }
        guard change.staysOnEntity, !covered.isEmpty, Set(covered.map(\.field)).count == covered.count,
            covered.allSatisfy({ allowed.contains($0.field) }),
            // A completion also clears the server's attribution, and never sets another one.
            covered.allSatisfy({ $0.field != completedBy || $0.value == Data("null".utf8) })
        else { throw SharedDisclosureError.changed }
        return covered.map { op in
            guard change.command.commentID == nil else {
                let previous: FieldValue? =
                    op.field == TaskField.deletedAt.rawValue
                    ? change.previousComment.map {
                        .json(JSONCoding.encode($0.deletedAt.map(JSONCoding.milliseconds)))
                    } : nil
                return FieldWrite(
                    .comment, op.entity.id, op.field, isDeletion ? deletionTime : .json(op.value), previous: previous)
            }
            return FieldWrite(
                .task, op.entity.id, op.field, isDeletion ? deletionTime : .json(op.value),
                previous: change.previous.flatMap { value(of: op.field, in: $0) }.map(FieldValue.json))
        }
    }

    /// What the IDs `change` writes are called, or `nil` when one cannot be shown to the user:
    /// a label that is newly added but unknown, deleted or unreadable, or an assignee or a
    /// mentioned account that is not a current member of the project.
    static func names(
        of change: Change, in membership: ProjectMembership, user: String, tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest.Names? {
        var names = SharedDisclosureRequest.Names()
        let fields = Set(change.covered.map(\.field))
        if [.create, .delete].contains(change.command.kind) || isPlacement(change.command),
            let parent = change.updated.parentID
        {
            guard let title = try tx.task(parent)?.title else { return nil }
            names.parent = title
        }
        if isPlacement(change.command), let parent = change.previous?.parentID, parent != change.updated.parentID {
            guard let title = try tx.task(parent)?.title else { return nil }
            names.previousParent = title
        }
        guard change.command.commentID == nil else {
            guard let op = change.covered.first(where: { $0.field == mentions }) else { return names }
            guard let ids = try? JSONDecoder().decode([String].self, from: op.value) else { return nil }
            for id in ids {
                guard let member = membership.members.first(where: { $0.id.rawValue == id }) else { return nil }
                names.mentions.append(member.name)
            }
            return names
        }
        if fields.contains(TaskField.labels.rawValue) {
            let kept = Set(change.previous?.labelIDs ?? [])
            for id in change.updated.labelIDs {
                if let label = try tx.label(id), label.deletedAt == nil, !label.name.isEmpty,
                    !EncryptedValue.isEncrypted(label.name)
                {
                    names.labels.append(label.name)
                } else if !kept.contains(id) {
                    return nil
                }
            }
        }
        if fields.contains(TaskField.assigneeID.rawValue), let assignee = change.updated.assigneeID {
            let member = membership.members.first { $0.id == assignee }
            guard member != nil || assignee.rawValue == user else { return nil }
            names.assignee = member?.name
        }
        return names
    }

    /// Repeat the entire check inside the write transaction, before queuing anything.
    /// The pending operations participate in the lookup of the previous repeat rule.
    /// After enqueueing, that lookup would see our own change and reject the approval.
    func validate(_ change: Change, in tx: any LocalStoreTransaction) throws {
        guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            change.command.id == confirmed.commandID,
            try Self.request(change, gate: gate, in: tx) == confirmed
        else { throw SharedDisclosureError.changed }
    }

    /// The caller is still in the transaction that validated the change and enqueued its ops.
    /// Any disagreement rolls back both. Never authorize older operations for this entity.
    func record(
        _ change: Change, queued: [PendingOp], at date: Date, in tx: any LocalStoreTransaction
    ) throws {
        // A date change can also move a personal reminder. It belongs in the transaction and
        // the upload, never in the consent for the shared task.
        let covered = queued.filter { $0.entity.kind != .reminder }
        guard change.command.id == confirmed.commandID, covered.count == confirmed.contentRevision.count
        else { throw SharedDisclosureError.changed }
        var writes = Dictionary(confirmed.contentRevision.map { ($0.field, $0) }, uniquingKeysWith: { a, _ in a })
        guard writes.count == covered.count else { throw SharedDisclosureError.changed }
        for op in covered {
            guard op.commandID == change.command.id, op.entity == change.entity,
                let write = writes.removeValue(forKey: op.field), Self.covers(write, op.value)
            else { throw SharedDisclosureError.changed }
        }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            covered.map(\.id), in: confirmed.destinationProjectID.rawValue, origin: .shared,
            account: account, at: date, tx: tx,
            defaultReminder: DefaultReminder.id(user: UserID(gate.user), task: change.command.taskID))
    }

    /// Whether `value` is what the user confirmed as `write`.
    private static func covers(_ write: FieldWrite, _ value: Data) -> Bool {
        guard write.value == deletionTime else { return write.value == .json(value) }
        guard write.field == TaskField.deletedAt.rawValue,
            let time = try? JSONDecoder().decode(Int64.self, from: value)
        else { return false }
        return time > 0
    }
}

/// The one inverse an attempted confirmed shared creation, or a confirmed restore of it, may
/// queue without a new prompt (issue #81): a deletion timestamp on the same task, for the
/// same user, in the same shared project with the same owner. It discloses no content.
/// Restoring the task (a redo) is never covered here: every restore needs a fresh
/// confirmation (``SharedCreationRedo``).
enum SharedCreationUndo {
    /// Whether `original` and `inverse` are the creation and its deletion this covers.
    static func covers(_ original: Command, inverse: Command) -> Bool {
        guard case let .create(_, created) = original, case let .delete(_, deleted) = inverse else { return false }
        return created.id == deleted.id && inverse.taskID == original.taskID
    }

    /// Checks before the deletion is planned, in the transaction that writes it: the task
    /// still stands, unchanged in every modelled field, in the confirmed project and owner, and
    /// the store still belongs to the confirmed user. Only ops of `chain` (the creation and its
    /// deletions and restores, ``LiveRepository/LogEntry/creationChain``) or of `original`
    /// may wait for the task. Taking back a restore (`restores`) also needs an unambiguous
    /// state (``SharedCreationRedo/isUnambiguous(_:user:in:)``).
    static func check(
        _ original: Command, chain: Set<CommandID> = [], restores: Bool = false,
        destination: (project: ProjectID, owner: String), gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws {
        let allowed = chain.union([original.id])
        guard case let .create(_, created) = original,
            try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8),
            let current = try WriteSafety.current(original.taskID, in: tx),
            !current.isDeleted,
            current.projectID == destination.project, created.projectID == destination.project,
            current.serverFacts == created.serverFacts,
            TaskField.allCases.allSatisfy({ $0.value(of: current) == $0.value(of: created) }),
            try tx.pendingOps(.entity(.task(created.id)), limit: nil).allSatisfy({
                $0.commandID.map(allowed.contains) ?? false
            }),
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == destination.project }),
            membership.ownerID?.rawValue == destination.owner,
            try !restores || SharedCreationRedo.isUnambiguous(created.id, user: gate.user, in: tx)
        else { throw SharedDisclosureError.changed }
    }

    /// Records the queued deletion in the ledger after checking it is exactly one
    /// `deleted_at` op of the task; anything else rolls the whole undo back.
    static func record(
        _ inverse: Command, queued: [PendingOp], destination: (project: ProjectID, owner: String),
        gate: SharedDisclosureGate, at date: Date, in tx: any LocalStoreTransaction
    ) throws {
        guard queued.count == 1, let op = queued.first, op.commandID == inverse.id,
            op.entity == .task(inverse.taskID), op.field == TaskField.deletedAt.rawValue,
            let timestamp = try? JSONDecoder().decode(Int64.self, from: op.value), timestamp > 0,
            CommandOps.fields(of: inverse) == [.deletedAt]
        else { throw SharedDisclosureError.changed }
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        try SharedIntentLedger.record(
            [op.id], in: destination.project.rawValue, origin: .shared, account: account, at: date, tx: tx)
    }
}
#endif
