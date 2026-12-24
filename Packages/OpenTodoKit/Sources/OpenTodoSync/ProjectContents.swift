import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// What belongs to some projects in the store (issue #81), found by the links that registers and
/// waiting ops name: tasks, sections, notes, custom fields, rules and forms by their project,
/// subtasks and records of a series by their task, comments, attachments, time entries, habit
/// tallies and reminders by what they are on.
///
/// The server's last confirmed place of an item counts. An item that only this device knows is
/// where its waiting ops put it.
///
/// What a restore took out of the store has neither, so the check before an upload names it
/// (``ExchangePlan/closedEntities(in:)``). A sub-project is a project of its own and never part of
/// another one.
struct ProjectContents {
    /// The projects themselves and everything in them.
    private(set) var entities: Set<EntityRef> = []
    /// Waiting ops of items that are somewhere else: they would move an item into one of the
    /// projects, or delete the original of a copy that so far exists only there.
    private(set) var strays: [PendingOp] = []
    /// The entities with changes that must wait while it is not known whether the projects still
    /// belong to the account: those in ``entities`` that have any, and those of ``strays``.
    private(set) var affected: Set<EntityRef> = []

    private static let projectField = TaskField.projectID.rawValue
    private static let deletedField = TaskField.deletedAt.rawValue
    private static let links: [(kind: EntityKind, field: String)] = [
        (.task, projectField), (.section, projectField), ("note", projectField), ("field", projectField),
        ("rule", projectField), ("form", projectField),
        (.task, "parent_id"), (.task, "series_id"),
        (.comment, "task_id"), (.comment, "note_id"),
        ("attachment", "task_id"), ("attachment", "note_id"), ("attachment", "comment_id"),
        ("time_entry", "task_id"), ("habit_tally", "series_id"), (.reminder, "task_id"),
    ]

    /// - Parameters:
    ///   - known: projects and items that belong here whatever the store says about them
    ///     (``RestoreProtection``). Their projects count like `projects`.
    ///   - departed: items of the projects that have left the store (``RestoreAccessGuard``). What
    ///     waits in the outbox for one of them belongs here. What the server confirmed below one
    ///     does not: it came afterwards, and nobody knows whether it is about the same project.
    ///   - placements: the winners of the answer about to be applied
    ///     (``RestoreAccessGuard/placements(accepted:received:)``).
    init(
        of projects: Set<String>, including known: Set<EntityRef> = [], departed: Set<EntityRef> = [],
        placements: [EntityRef: FieldRegister] = [:], in tx: any LocalStoreTransaction
    ) throws {
        let projects = projects.union(known.filter { $0.kind == .project }.map(\.id))
        guard !projects.isEmpty || !known.isEmpty || !departed.isEmpty else { return }
        var children: [String: Set<EntityRef>] = [:]
        // A subtask can name its project and its parent. The project decides.
        var elsewhere: Set<EntityRef> = []
        for link in Self.links {
            var values = Dictionary(
                try tx.fieldRegisters(kind: link.kind, field: link.field).map { ($0.entity, $0) },
                uniquingKeysWith: { first, _ in first })
            if link.field == Self.projectField {
                for (entity, register) in placements where entity.kind == link.kind {
                    if let stored = values[entity], !register.wins(over: stored) { continue }
                    values[entity] = register
                }
            }
            for (entity, register) in values {
                guard let parent = RestoreAccessGuard.string(register.value), !parent.isEmpty else { continue }
                children[parent, default: []].insert(entity)
                if link.field == Self.projectField, !projects.contains(parent) { elsewhere.insert(entity) }
            }
        }
        entities = known.union(projects.map { EntityRef(kind: .project, id: $0) })
        Self.follow(children, from: Set(entities.map(\.id)), into: &entities, except: elsewhere)
        entities.formUnion(departed)

        let pending = try tx.pendingOps(.all, limit: nil)
        // The last waiting op of a link is where an item that only this device knows is.
        var links: [EntityRef: [String: String]] = [:]
        var isStored: [EntityRef: Bool] = [:]
        for op in pending where op.entity.kind != .project && op.field.hasSuffix("_id") && !entities.contains(op.entity)
        {
            let isKnown =
                try isStored[op.entity] ?? (placements[op.entity] != nil || !tx.fieldRegisters(of: op.entity).isEmpty)
            isStored[op.entity] = isKnown
            if !isKnown { links[op.entity, default: [:]][op.field] = RestoreAccessGuard.string(op.value) ?? "" }
        }
        var onlyHere: [String: Set<EntityRef>] = [:]
        for (entity, parents) in links {
            for parent in parents.values where !parent.isEmpty { onlyHere[parent, default: []].insert(entity) }
        }
        let confirmed = entities
        Self.follow(onlyHere, from: Set(confirmed.map(\.id)), into: &entities, except: [])

        // A move between a shared project and another one copies: the copy is new, and the same
        // command deletes the original.
        let created = entities.subtracting(confirmed)
        let copies = Set(pending.filter { created.contains($0.entity) }.compactMap(\.commandID))
        // Undo and Redo of such a move bring back an item that was there before. Only a deletion
        // goes with that: other items of the same command can be on their own.
        let earlier = known.union(departed)
        let returning = Set(pending.filter { earlier.contains($0.entity) && !Self.deletes($0) }.compactMap(\.commandID))
        let ids = Set(entities.map(\.id))
        strays = pending.filter { op in
            guard !entities.contains(op.entity), !op.status.isRejected, op.entity.kind != .project else { return false }
            if op.field == Self.deletedField {
                guard let command = op.commandID else { return false }
                return copies.contains(command) || (returning.contains(command) && Self.deletes(op))
            }
            guard op.field.hasSuffix("_id") else { return false }
            return RestoreAccessGuard.string(op.value).map(ids.contains) == true
        }
        affected = entities.intersection(pending.map(\.entity)).union(strays.map(\.entity))
    }

    private static func deletes(_ op: PendingOp) -> Bool {
        op.field == deletedField && (try? JSONCoding.decodeDate(op.value, field: op.field)) != nil
    }

    private static func follow(
        _ children: [String: Set<EntityRef>], from parents: Set<String>, into found: inout Set<EntityRef>,
        except elsewhere: Set<EntityRef>
    ) {
        var open = Array(parents)
        while let parent = open.popLast() {
            for child in children[parent] ?? [] where !elsewhere.contains(child) && found.insert(child).inserted {
                open.append(child.id)
            }
        }
    }
}
