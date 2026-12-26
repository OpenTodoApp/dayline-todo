import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What a step of the undo history remembers of the moment it was written (issue #81).
///
/// The history lives as long as the process, with the values of every change. Meanwhile a server
/// restore, or the end of an access, can take items out of the store.
struct UndoScope: Sendable {
    /// What was kept away then. The default is older than every restore.
    var mark = RestoreProtection.Mark()
    /// The projects, sections, tasks and notes that the step's items were in or that it names, as
    /// far as the store had them. One of these that is missing now is gone. Any other can be one
    /// this device never knew, which stops no undo.
    var places: Set<EntityRef> = []

    init() {}

    init(mark: RestoreMark) { self.mark = mark.value }

    /// Read it in the transaction that writes the change, after its rows are written.
    init(items: Set<EntityRef>, places named: Set<EntityRef>, in tx: any LocalStoreTransaction) throws {
        mark = try RestoreProtection.mark(in: tx)
        var open = named
        for item in items { open.formUnion(try UndoProtection.containers(of: item, in: tx) ?? []) }
        while let place = open.popFirst() {
            guard !places.contains(place), let above = try UndoProtection.containers(of: place, in: tx) else {
                continue
            }
            places.insert(place)
            open.formUnion(above)
        }
    }

    init(of command: Command, in tx: any LocalStoreTransaction) throws {
        try self.init(items: command.items, places: command.namedPlaces, in: tx)
    }

    /// A project that is written itself counts as a place: without it there is nothing to take
    /// back. A copy the change makes does not: the server can refuse it, and the undo of such a
    /// move still has to bring the original back.
    init(of writes: [FieldWrite], in tx: any LocalStoreTransaction) throws {
        let projects = writes.items.filter { $0.kind == .project }
        try self.init(items: writes.items, places: writes.namedPlaces.union(projects), in: tx)
        places.subtract(writes.filter { $0.previous == nil && $0.entity == .task }.items)
    }
}

/// Keeps an undo, and a redo, away from what this account must not reach (issue #81).
///
/// The history can still hold changes of a project whose content is out of the store:
/// - one of the account's own that a restore left without a confirmed owner. It is kept aside:
///   nothing of it may be sent, shown or deleted (``RestoreProtection``);
/// - one the account has no access to any more, after a restore or because its membership ended.
///   Another owner's project can have the same IDs since the restore.
///
/// Taking such a change back would write from memory: field values of items nobody listed, or a
/// deleted task with its title and notes. The server would put them into this account. So a step
/// is refused as a whole when anything it is about, or would put back, is in such a project. A
/// label's deletion that took it off tasks inside and outside is not taken back in part.
///
/// ``check(applying:beforeRequest:in:)`` runs in the transaction that writes, before anything is
/// written, and once more before the user is asked or a request is sent. After a refusal the step
/// stays in the history: it can be undone once the project is back. Steps about other items are
/// not affected.
struct UndoProtection: Sendable {
    /// Why nothing was written. ``LiveRepository/undo(_:)`` reports it as
    /// ``CommandError/alreadyUndone(_:)``: for the user there is nothing to take back.
    struct Refusal: Error {}

    var scope: UndoScope
    /// Everything the step changed or changes now.
    var items: Set<EntityRef> = []
    /// Where the undo puts something.
    var targets: Set<EntityRef> = []
    /// Where the step had its items, for one the store no longer has.
    var origins: Set<EntityRef> = []
    /// Items the undo makes no sense without.
    var required: Set<EntityRef> = []
    /// The task that a new one goes under, which has to be there still.
    var parent: TaskID?
    /// Of a change made on the screen that has this task open, at once or by Retry, and not of an undo
    /// (``Repository/perform(_:on:)``).
    var opened: OpenedTask?
    /// Of a change that was never stored and is tried again, and not of an undo.
    private var isRetry = false
    /// Of a change made outside the app, and not of an undo: the row it was made on.
    private var shown: ShownTask?
    /// Of a move from a list or of a change of a project or section, and not of an undo.
    private var isChoice = false

    /// Of the undo `inverse` of a command that carried the updates `carried`.
    init(_ inverse: Command, carried: [Command] = [], scope: UndoScope) {
        self.scope = scope
        items = carried.reduce(into: inverse.items) { $0.formUnion($1.items) }
        if case .move(_, _, _, let placement) = inverse { targets = placement.places }
        // A task that is gone is created again where it was.
        if case .create = inverse { origins = inverse.namedPlaces }
    }

    /// Of the undo of a structure step. Pass what it writes to
    /// ``check(applying:beforeRequest:in:)``.
    init(_ step: StructureStep) {
        scope = step.scope
        var writes = step.writes
        #if canImport(CryptoKit)
        writes += step.sharedSection?.dropped ?? []
        writes += step.sharedProject?.dropped ?? []
        if let shared = step.sharedSection {
            items.formUnion([.section(shared.sectionID), .project(shared.projectID)])
        }
        if let shared = step.sharedProject { items.insert(.project(shared.projectID)) }
        if let moved = step.disclosure {
            addMove(of: moved.taskID, copies: moved.copies, to: moved.placement)
            targets.insert(.project(moved.projectID))
        }
        if let moved = step.withdrawal {
            addMove(of: moved.taskID, copies: moved.copies, to: moved.placement)
            targets.insert(.project(moved.projectID))
        }
        if let moved = step.sharedMove {
            addMove(of: moved.taskID, copies: [:], to: moved.placement)
            items.formUnion((moved.originals + moved.copies).map { .task($0.id) })
            targets.formUnion([.project(moved.source.projectID), .project(moved.destination.projectID)])
        }
        #endif
        items.formUnion(writes.items)
        origins = writes.namedPlaces
    }

    /// Of an occurrence action's undo or redo.
    init(series: TaskID, record: TaskID? = nil, scope: UndoScope) {
        self.scope = scope
        items = [.task(series)]
        if let record { items.insert(.task(record)) }
        required = [.task(series)]
    }

    /// Of `command`, which was never stored and is tried again. Every ID kept aside counts, whatever
    /// has it now, and every one that another owner has since `mark`
    /// (``LiveRepository/isKeptAway(_:since:in:)``). Only what the command names counts: other tasks
    /// of a project that has such an ID stay in reach. One made outside the app also has to be about
    /// the task that has its ID now.
    init(retrying command: Command, since mark: RestoreMark) {
        self.init(command, scope: UndoScope(mark: mark))
        isRetry = true
        shown = command.reviewedRow
    }

    /// The same for an occurrence action on `series`.
    init(retrying series: TaskID, since mark: RestoreMark) {
        self.init(series: series, scope: UndoScope(mark: mark))
        isRetry = true
    }

    /// Of `command`, made on the row `shown` outside the app: the Watch, a widget or a notification.
    /// It can have waited there while the server was restored (``WithheldTasks/isShown(_:writing:in:)``).
    init(_ command: Command, for shown: ShownTask) {
        self.init(command, scope: UndoScope())
        self.shown = shown
    }

    /// The same for an occurrence action on `series`.
    init(series: TaskID, for shown: ShownTask) {
        self.init(series: series, scope: UndoScope())
        self.shown = shown
    }

    /// Of `command`, a move into the project that the user chose at `mark`
    /// (``Repository/perform(_:chosenAt:)``). Only whose project that is counts.
    init(choosing command: Command, at mark: RestoreMark) {
        self.init(command, scope: UndoScope(mark: mark))
        isChoice = true
    }

    /// Of a change of `project`, of `section` in it or of a sub-project in it that the user began at `mark`
    /// (``Repository/perform(_:enteredFor:at:)``). Only whose projects it writes counts, and that the
    /// section is still in that project.
    init(enteredFor project: ProjectID, section: SectionID? = nil, at mark: RestoreMark) {
        scope = UndoScope(mark: mark)
        targets = [.project(project)]
        if let section { items = [.section(section)] }
        isChoice = true
    }

    private mutating func addMove(of task: TaskID, copies: [String: String], to placement: TaskPlacement) {
        items.insert(.task(task))
        for (original, copy) in copies { items.formUnion([.task(TaskID(original)), .task(TaskID(copy))]) }
        targets.formUnion(placement.places)
    }

    // MARK: - Checking

    /// Throws ``Refusal`` when the undo is about something out of this account's reach.
    ///
    /// - Parameters:
    ///   - writes: what is written now, for a structure step.
    ///   - beforeRequest: a request to the server follows, so a project whose access is still
    ///     open after a restore counts too. A local change of it waits in the outbox instead.
    ///   - known: what ``RestoreProtection/protectedEntities(since:in:)`` says for ``scope`` in this
    ///     transaction, when it was read already.
    func check(
        applying writes: [FieldWrite] = [], beforeRequest: Bool = false, knowing known: Set<EntityRef>? = nil,
        in tx: any LocalStoreTransaction
    ) throws {
        if let shown {
            for item in items where item.kind == .task {
                guard try WithheldTasks.isShown(shown, writing: TaskID(item.id), in: tx) else { throw Refusal() }
            }
            if !isRetry { return }
        }
        if isChoice { return try checkChosenProject(applying: writes, in: tx) }
        if isRetry {
            let named = items.union(targets).union(origins)
            guard try !LiveRepository.isKeptAway(named, since: scope.mark, in: tx) else { throw Refusal() }
            if let opened { try check(on: opened, in: tx) }
            return try checkParent(in: tx)
        }
        if let opened {
            try check(on: opened, in: tx)
            return try checkParent(in: tx)
        }
        var protected = try known ?? RestoreProtection.protectedEntities(since: scope.mark, in: tx)
        if beforeRequest { protected.formUnion(try RestoreProtection.undecidedProjects(in: tx)) }
        guard !protected.isEmpty || !scope.places.isEmpty || !required.isEmpty else { return }
        // A section or note never leaves its project. One that is elsewhere now is another owner's.
        if items.contains(where: { $0.kind == .section || $0.kind == Self.note }),
            !protected.isDisjoint(with: scope.places)
        {
            throw Refusal()
        }

        // The day order names tasks without changing them. One set since names only what the
        // user saw, or what the server has in it anyway.
        if !protected.isDisjoint(with: writes.orderedTasks), try RestoreProtection.mark(in: tx) != scope.mark {
            throw Refusal()
        }
        var isOriginOpen = false
        var open = items.union(writes.items).union(targets).union(writes.writtenPlaces)
        var seen: Set<EntityRef> = []
        while let ref = open.popFirst() {
            guard seen.insert(ref).inserted else { continue }
            guard !protected.contains(ref) else { throw Refusal() }
            if let above = try Self.containers(of: ref, in: tx) {
                open.formUnion(above)
                continue
            }
            guard !scope.places.contains(ref), !required.contains(ref) else { throw Refusal() }
            // Where it was is all that is left to judge it by.
            if !isOriginOpen {
                isOriginOpen = true
                open.formUnion(origins.union(scope.places))
            }
        }
    }

    /// Throws ``Refusal`` when another project has the ID of the chosen one, or of one that `writes` change
    /// as well, such as a sub-project that is archived with it. While nobody has it, the write itself fails
    /// and the user is told.
    private func checkChosenProject(applying writes: [FieldWrite], in tx: any LocalStoreTransaction) throws {
        let mark = try RestoreProtection.mark(in: tx)
        let projects = targets.union(writes.items).filter { $0.kind == .project }
        let replaced = projects.filter { mark.keepsAside($0.id, since: scope.mark) }
        guard try replaced.isSubset(of: RestoreProtection.protectedEntities(in: tx)) else { throw Refusal() }
        // A section never leaves its project. One that is elsewhere now is another one with its ID.
        for section in items where section.kind == .section {
            let place = try Self.containers(of: section, in: tx) ?? []
            guard place.isSubset(of: targets) else { throw Refusal() }
        }
    }

    /// What `ref` is in, as far as access follows from it: a section or note is in its project, a
    /// comment or reminder on its task. A task's own project decides, then the task it is under,
    /// then its series. Projects and labels are in nothing: a sub-project has its own members.
    /// - Returns: `nil` when the store has nothing of `ref`.
    static func containers(of ref: EntityRef, in tx: any LocalStoreTransaction) throws -> Set<EntityRef>? {
        var isStored = false
        do {
            switch ref.kind {
            case .project:
                if try tx.project(ProjectID(ref.id)) != nil { return [] }
            case .section:
                if let row = try tx.section(SectionID(ref.id)) { return [.project(row.projectID)] }
            case .task:
                if let row = try tx.task(TaskID(ref.id)) {
                    if let project = row.projectID { return [.project(project)] }
                    if let parent = row.parentID { return [.task(parent)] }
                }
            case .comment:
                if let row = try tx.comment(CommentID(ref.id)) { return [.task(row.taskID)] }
            case .reminder:
                if let row = try tx.reminder(ReminderID(ref.id)) { return [.task(row.taskID)] }
            case .label:
                if try tx.label(LabelID(ref.id)) != nil { return [] }
            default: break
            }
            if ref.kind == .task { isStored = try tx.task(TaskID(ref.id)) != nil }
        } catch LocalStoreError.corruptValue {
            // The row is damaged but there. Its fields can still say where it is.
            isStored = true
        }
        let registers = try tx.fieldRegisters(of: ref)
        let pending = try tx.pendingOps(.entity(ref), limit: nil).filter { !$0.status.isRejected }
        guard isStored || !registers.isEmpty || !pending.isEmpty else { return nil }
        let winners = RowMaterializer.winners(registers: registers, pending: pending)
        for (field, kind) in Self.links(of: ref.kind) {
            guard let value = winners[field]?.value, let id = try? JSONDecoder().decode(String.self, from: value),
                !id.isEmpty
            else { continue }
            return [EntityRef(kind: kind, id: id)]
        }
        return []
    }

    private static func links(of kind: EntityKind) -> [(field: String, kind: EntityKind)] {
        switch kind {
        case .task: [("project_id", .project), ("parent_id", .task), ("series_id", .task)]
        case .section, note: [("project_id", .project)]
        case .comment: [("task_id", .task), ("note_id", note)]
        case .reminder: [("task_id", .task)]
        default: []
        }
    }

    fileprivate static let note: EntityKind = "note"
}

// MARK: - What a change is about

extension TaskPlacement {
    fileprivate var places: Set<EntityRef> {
        var places: Set<EntityRef> = []
        if let projectID { places.insert(.project(projectID)) }
        if let sectionID { places.insert(.section(sectionID)) }
        if let parentID { places.insert(.task(parentID)) }
        return places
    }
}

extension Command {
    /// The task the command is about, with its reminder or comment.
    fileprivate var items: Set<EntityRef> {
        var items: Set<EntityRef> = [.task(taskID)]
        if let reminderID { items.insert(.reminder(reminderID)) }
        if let commentID { items.insert(.comment(commentID)) }
        return items
    }

    /// The places it carries: both ends of a move, and where the task it creates or deletes is.
    fileprivate var namedPlaces: Set<EntityRef> {
        switch self {
        case .create(_, let task), .delete(_, let task):
            var places = task.placement.places
            if let series = task.serverFacts.seriesID { places.insert(.task(series)) }
            return places
        case .move(_, _, let from, let to): return from.places.union(to.places)
        default: return []
        }
    }
}

extension [FieldWrite] {
    /// What they write. The account's preferences are no item of a project.
    fileprivate var items: Set<EntityRef> { Set(compactMap(\.item)) }

    /// The places they put an item into.
    fileprivate var writtenPlaces: Set<EntityRef> { Set(compactMap { $0.place($0.value) }) }

    /// The places they put an item into or take it out of.
    fileprivate var namedPlaces: Set<EntityRef> {
        writtenPlaces.union(compactMap { write in write.previous.flatMap { write.place($0) } })
    }

    /// The tasks in a day order they write.
    fileprivate var orderedTasks: Set<EntityRef> {
        var tasks: Set<EntityRef> = []
        for write in self where write.entity == .userPreferences {
            switch write.value {
            case .strings(let ids): for id in ids { tasks.insert(EntityRef(kind: .task, id: id)) }
            case .json(let data):
                for id in (try? JSONDecoder().decode([String].self, from: data)) ?? [] {
                    tasks.insert(EntityRef(kind: .task, id: id))
                }
            default: break
            }
        }
        return tasks
    }
}

extension FieldWrite {
    fileprivate var item: EntityRef? {
        let kind: EntityKind
        switch entity {
        case .project: kind = .project
        case .section: kind = .section
        case .label: kind = .label
        case .task: kind = .task
        case .note: kind = UndoProtection.note
        case .comment: kind = .comment
        case .userPreferences: return nil
        }
        return EntityRef(kind: kind, id: id)
    }

    /// The place `value` names when it is a value of the write's field.
    fileprivate func place(_ value: FieldValue) -> EntityRef? {
        let kind: EntityKind
        switch (entity, field) {
        case (.project, "parent_id"), (.section, "project_id"), (.task, "project_id"), (.note, "project_id"):
            kind = .project
        case (.task, "section_id"): kind = .section
        case (.task, "parent_id"), (.task, "series_id"), (.comment, "task_id"): kind = .task
        case (.comment, "note_id"): kind = UndoProtection.note
        default: return nil
        }
        let id: String?
        switch value {
        case .string(let string): id = string
        case .json(let data): id = try? JSONDecoder().decode(String.self, from: data)
        default: id = nil
        }
        return id.flatMap { $0.isEmpty ? nil : EntityRef(kind: kind, id: $0) }
    }
}
