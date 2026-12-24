import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Changes to projects, sections and labels that the server refused for good (issue #26).
///
/// Their ops leave the outbox with the answer that refuses them and the rows go back to
/// the server's values (``ExchangeApplier``), so nothing forbidden is sent twice. What
/// the user entered would be lost with the ops; it is kept here instead, in `sync_meta`
/// of the account's own store, written in the same transaction, until the user discards
/// it. It is listed only while the item is still in the account (``changes(in:)``) and
/// is never part of a diagnostic.
///
/// Which items a command was refused for outlives that notice, as IDs only: Undo of a
/// partly refused change (an archive the server took for some of the sub-projects) must
/// still tell the refused items from the accepted ones once the notice is gone.
package enum RefusedStructureChanges {
    /// The `sync_meta` key.
    static let key = "refused_structure_changes"
    /// How many refusals are kept, newest last.
    static let limit = 20
    static let kinds: Set<EntityKind> = [.project, .section, .label]
    /// The `sync_meta` key of the refused items by command (``RefusedItems``).
    static let itemsKey = "refused_structure_items"
    /// How many commands' refused items are kept, newest last: more than a window offers
    /// to undo.
    static let itemsLimit = 200

    /// The items the server refused ops of one command for, without anything entered.
    struct RefusedItems: Codable, Hashable, Sendable {
        var command: String
        var items: [EntityRef]
    }

    /// One refused command.
    struct Record: Codable, Hashable, Sendable {
        var command: String
        /// The item the notice is about: the one whose name or colour was refused, else
        /// the one that was to be deleted, else the first one refused.
        var kind: String
        var entity: String
        var reason: String
        /// That item's refused fields with the user's values, as wire JSON.
        var values: [String: String]
        /// Every project, section and label the command's refused ops were about.
        var refused: [EntityRef]
    }

    static func read(_ tx: any LocalStoreTransaction) throws -> [Record] {
        guard let data = try tx.syncMetadata(key) else { return [] }
        return (try? JSONDecoder().decode([Record].self, from: data)) ?? []
    }

    static func write(_ records: [Record], in tx: any LocalStoreTransaction) throws {
        let data: Data? = try records.isEmpty ? nil : JSONEncoder().encode(records)
        try tx.setSyncMetadata(data, for: key)
    }

    /// Keeps what the user entered in `refusals`, the ops the server refused for good,
    /// before they leave the outbox. Only ops of a command count (ops re-emitted after a
    /// server restore are not the user's), and only those of projects, sections and
    /// labels: a task's refused ops stay in the outbox and show on the task.
    static func record(_ refusals: [(op: PendingOp, reason: String)], in tx: any LocalStoreTransaction) throws {
        var order: [CommandID] = []
        var byCommand: [CommandID: [(op: PendingOp, reason: String)]] = [:]
        for refusal in refusals where kinds.contains(refusal.op.entity.kind) {
            guard let command = refusal.op.commandID else { continue }
            if byCommand[command] == nil { order.append(command) }
            byCommand[command, default: []].append(refusal)
        }
        guard !order.isEmpty else { return }
        try recordItems(order.map { ($0, (byCommand[$0] ?? []).map(\.op.entity)) }, in: tx)
        var records = try read(tx)
        for command in order {
            let ops = (byCommand[command] ?? []).sorted { $0.op.sequence < $1.op.sequence }
            guard let first = ops.first else { continue }
            let named = ops.first(where: { $0.op.field == "name" || $0.op.field == "color" })
            let deleted = ops.first(where: { $0.op.field == "deleted_at" })
            let subject = (named ?? deleted ?? first).op.entity
            let previous = records.first { $0.command == command.rawValue }
            var values: [String: String] = [:]
            if let previous, previous.kind == subject.kind.rawValue, previous.entity == subject.id {
                values = previous.values
            }
            var reason = first.reason
            for refusal in ops where refusal.op.entity == subject {
                switch refusal.op.field {
                case "name", "color", "archived":
                    values[refusal.op.field] = String(decoding: refusal.op.value, as: UTF8.self)
                case "created_at": values["created_at"] = "true"
                default: break
                }
                reason = refusal.reason
            }
            // A command refused over two answers stays one record.
            var refused = previous?.refused ?? []
            for refusal in ops where !refused.contains(refusal.op.entity) { refused.append(refusal.op.entity) }
            records.removeAll { $0.command == command.rawValue }
            // One notice per item: the latest refusal replaces an earlier one.
            records.removeAll { $0.kind == subject.kind.rawValue && $0.entity == subject.id }
            records.append(
                Record(
                    command: command.rawValue, kind: subject.kind.rawValue, entity: subject.id, reason: reason,
                    values: values, refused: refused))
        }
        if records.count > limit { records.removeFirst(records.count - limit) }
        try write(records, in: tx)
    }

    /// The refused changes to show, oldest first. A record whose item is no longer in the
    /// account (deleted, purged, or its shared project left the account) is removed for
    /// good, so what the user entered there is never shown again.
    @discardableResult
    package static func changes(in tx: any LocalStoreTransaction) throws -> [RefusedStructureChange] {
        let records = try read(tx)
        guard !records.isEmpty else { return [] }
        var kept: [Record] = []
        var changes: [RefusedStructureChange] = []
        for record in records {
            guard let kind = RefusedStructureChange.Kind(rawValue: record.kind),
                let item = try storedItem(of: record, in: tx)
            else { continue }
            kept.append(record)
            let isNew = record.values["created_at"] != nil
            // Creating a project writes `archived` too; that is not an archive or a restore.
            let archived = isNew ? nil : record.values["archived"].flatMap { Bool($0) }
            changes.append(
                RefusedStructureChange(
                    id: CommandID(record.command), kind: kind, entityID: record.entity, currentName: item.name,
                    projectID: item.projectID, reason: record.reason, name: string(record.values["name"]),
                    color: string(record.values["color"]), isNew: isNew, archived: archived,
                    otherNames: archived == nil ? [] : try otherNames(of: record, in: tx)))
        }
        if kept != records { try write(kept, in: tx) }
        return changes
    }

    /// Discard the entered values. Undo still knows the refused items (``refusedEntities(of:in:)``).
    package static func dismiss(_ command: CommandID, in tx: any LocalStoreTransaction) throws {
        let records = try read(tx)
        let remaining = records.filter { $0.command != command.rawValue }
        if remaining.count != records.count { try write(remaining, in: tx) }
    }

    /// The projects, sections and labels for which the server refused ops of `command`.
    static func refusedEntities(of command: CommandID, in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        Set(try readItems(tx).filter { $0.command == command.rawValue }.flatMap(\.items))
    }

    private static func readItems(_ tx: any LocalStoreTransaction) throws -> [RefusedItems] {
        guard let data = try tx.syncMetadata(itemsKey) else { return [] }
        return (try? JSONDecoder().decode([RefusedItems].self, from: data)) ?? []
    }

    /// Adds the refused items of each command; a command can be refused over two answers.
    private static func recordItems(
        _ refusals: [(command: CommandID, items: [EntityRef])], in tx: any LocalStoreTransaction
    ) throws {
        var all = try readItems(tx)
        for (command, items) in refusals {
            let known = all.first { $0.command == command.rawValue }?.items ?? []
            all.removeAll { $0.command == command.rawValue }
            all.append(RefusedItems(command: command.rawValue, items: Set(known + items).sorted()))
        }
        if all.count > itemsLimit { all.removeFirst(all.count - itemsLimit) }
        try tx.setSyncMetadata(JSONEncoder().encode(all), for: itemsKey)
    }

    /// The names of the other projects `record`'s command was refused for, as stored.
    private static func otherNames(of record: Record, in tx: any LocalStoreTransaction) throws -> [String] {
        try record.refused.filter { $0.kind == .project && $0.id != record.entity }.compactMap { entity in
            let id = ProjectID(entity.id)
            guard try tx.projectDeletedAt(id) == nil else { return nil }
            return try tx.project(id)?.name
        }
    }

    /// The record's item as stored, with the project whose role decides about it; `nil`
    /// when it is not in the account any more.
    private static func storedItem(
        of record: Record, in tx: any LocalStoreTransaction
    ) throws -> (name: String, projectID: ProjectID?)? {
        switch EntityKind(rawValue: record.kind) {
        case .project:
            let id = ProjectID(record.entity)
            guard let project = try tx.project(id), try tx.projectDeletedAt(id) == nil else { return nil }
            return (project.name, id)
        case .section:
            guard let section = try tx.section(SectionID(record.entity)), section.deletedAt == nil,
                try tx.project(section.projectID) != nil, try tx.projectDeletedAt(section.projectID) == nil
            else { return nil }
            return (section.name, section.projectID)
        case .label:
            guard let label = try tx.label(LabelID(record.entity)), label.deletedAt == nil else { return nil }
            return (label.name, nil)
        default:
            return nil
        }
    }

    private static func string(_ json: String?) -> String? {
        guard let json else { return nil }
        return try? JSONDecoder().decode(String.self, from: Data(json.utf8))
    }
}
