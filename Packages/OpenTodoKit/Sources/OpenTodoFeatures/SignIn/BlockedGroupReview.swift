#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoSync

/// Every change that can only leave the outbox together (issue #81,
/// docs/blocked-upload-recovery.md), prepared for one review by the user. Transient, like
/// ``BlockedEditReview``: it is read when the user asks for it, holds the complete content and
/// never enters the sync status, a log or a description.
public struct BlockedGroupReview: Identifiable, Sendable, CustomReflectable, CustomStringConvertible {
    public enum Reason: Sendable, Hashable, CaseIterable {
        case unsupported, tooLarge, sharingNotApproved
    }

    public enum Kind: Sendable, Hashable, CaseIterable {
        case task, project, section, label, place, reminder, comment, setting, other
    }

    public enum Field: Sendable, Hashable {
        case title, notes, name, text
        case date, deadline, start, evening, dayPart, sector
        case priority, labels, project, section, parent, location, workspace, assignee
        case completed, deleted, created, position, color, archived
        case reminderTime, minutesBefore
        /// Any other field, by its name in the sync protocol.
        case other(String)
    }

    public enum Value: Sendable, Hashable {
        case none
        /// Never shortened.
        case text(String)
        case priority(Int)
        case moment(Date)
        case flag(Bool)
        /// Content this device could not decrypt.
        case encrypted
    }

    public struct Change: Identifiable, Sendable {
        public let id: String
        public let field: Field
        public let value: Value
        /// What the field holds once the group is discarded.
        public let restored: Value
    }

    public struct Item: Identifiable, Sendable {
        public let id: String
        public let kind: Kind
        /// The item's current name; the task's for a reminder or comment. Bounded.
        public let name: String?
        /// Created by this group, so discarding removes the item.
        public let isRemoved: Bool
        public let changes: [Change]
        /// The unset and bookkeeping fields of ``changes``, kept apart so that they don't bury it.
        public let details: [Change]
    }

    /// What the user did in one step.
    public struct Edit: Identifiable, Sendable {
        /// Its position in the group, from 1.
        public let id: Int
        public let madeAt: Date
        public let items: [Item]
    }

    public let id: UUID
    public let reason: Reason
    public let isShared: Bool
    public let edits: [Edit]

    public var description: String { "BlockedGroupReview(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension BlockedGroupReview {
    init(id: UUID, group: BlockedUploadGroup, content: BlockedUploadContent) {
        let reason: Reason =
            switch group.reason {
            case .unsupported: .unsupported
            case .tooLarge: .tooLarge
            case .sharingNotApproved: .sharingNotApproved
            }
        self.init(id: id, reason: reason, isShared: group.isShared, edits: Self.edits(of: content))
    }

    static func edits(of content: BlockedUploadContent) -> [Edit] {
        content.edits.enumerated().map { index, edit in
            var order: [String] = []
            var changes: [String: [BlockedUploadContent.Change]] = [:]
            for change in edit.changes {
                let item = change.kind + ":" + change.itemID
                if changes[item] == nil { order.append(item) }
                changes[item, default: []].append(change)
            }
            return Edit(
                id: index + 1, madeAt: edit.createdAt,
                items: order.compactMap { id in changes[id].flatMap { item(id, $0) } })
        }
    }

    private static func item(_ id: String, _ all: [BlockedUploadContent.Change]) -> Item? {
        guard let first = all.first else { return nil }
        var changes: [Change] = []
        var details: [Change] = []
        for change in all {
            let field = field(change.field, of: change.kind)
            let shown = Change(
                id: change.id, field: field,
                value: value(change.value, names: change.names, field: change.field, queued: true),
                restored: value(change.restored ?? .null, names: change.restoredNames, field: change.field))
            if bookkeeping.contains(change.field) || (change.removesItem && shown.value == .none) {
                details.append(shown)
            } else {
                changes.append(shown)
            }
        }
        // Then they are the change.
        if changes.isEmpty { swap(&changes, &details) }
        return Item(
            id: id, kind: kind(first.kind), name: first.itemName.map { String($0.prefix(160)) },
            isRemoved: first.removesItem, changes: changes, details: details)
    }

    private static let bookkeeping: Set<String> = ["created_at", "position", "mentions", "author_id"]
    /// Unix milliseconds or `null`.
    private static let moments: Set<String> = [
        "completed_at", "deleted_at", "created_at", "edited_at", "fire_at", "delivered_at", "dismissed_at",
    ]

    private static func kind(_ kind: String) -> Kind {
        switch kind {
        case "task": .task
        case "project": .project
        case "section": .section
        case "label": .label
        case "place": .place
        case "reminder": .reminder
        case "comment": .comment
        case "user_prefs": .setting
        default: .other
        }
    }

    private static func field(_ name: String, of kind: String) -> Field {
        switch (kind, name) {
        case ("task", "title"): .title
        case ("task", "description"): .notes
        case ("task", "due"): .date
        case ("task", "deadline"): .deadline
        case ("task", "start"): .start
        case ("task", "evening"): .evening
        case ("task", "day_part"): .dayPart
        case ("task", "sector"): .sector
        case ("task", "priority"): .priority
        case ("task", "labels"): .labels
        case ("task", "location"): .location
        case ("task", "assignee_id"): .assignee
        case ("task", "completed_at"): .completed
        case ("task", "parent_id"): .parent
        case ("project", "name"), ("section", "name"), ("label", "name"), ("place", "name"): .name
        case ("project", "archived"): .archived
        case ("comment", "body"): .text
        case ("reminder", "fire_at"): .reminderTime
        case ("reminder", "offset_minutes"): .minutesBefore
        case (_, "project_id"): .project
        case (_, "section_id"): .section
        case (_, "workspace_id"): .workspace
        case (_, "color"): .color
        case (_, "position"): .position
        case (_, "created_at"): .created
        case (_, "deleted_at"): .deleted
        default: .other(name)
        }
    }

    private static func value(_ json: JSONValue, names: [String], field: String, queued: Bool = false) -> Value {
        switch json {
        case .null:
            return .none
        case .string(let text) where text.isEmpty:
            return .none
        case .array(let items) where items.isEmpty:
            return .none
        case .string(let text) where text.hasPrefix("enc:"):
            // An older client could queue literal text with the reserved prefix.
            // Show exactly what a discard removes, even if it looks like an envelope.
            return queued ? .text(text) : .encrypted
        case .string where !names.isEmpty, .array where !names.isEmpty:
            return .text(names.joined(separator: ", "))
        case .string(let text):
            return .text(text)
        case .bool(let flag):
            return .flag(flag)
        case .number(let number) where moments.contains(field):
            return .moment(Date(timeIntervalSince1970: number / 1_000))
        case .number(let number) where field == "priority" && (1...4).contains(number):
            return .priority(Int(number))
        case .object(let object) where field == "due":
            return .text(text(of: object, first: ["date", "time", "tz"]))
        case .object(let object) where field == "location":
            return .text(text(of: object, first: ["name", "address"]))
        case .number, .object, .array:
            return .text(plainText(json))
        }
    }

    /// The known keys in one line, then every other one, so that nothing is left out.
    private static func text(of object: [String: JSONValue], first keys: [String]) -> String {
        let known = keys.compactMap { object[$0] }.filter { $0 != .null }.map(plainText).joined(separator: " ")
        let others = object.filter { !keys.contains($0.key) }.sorted { $0.key < $1.key }
            .map { $0.key + ": " + plainText($0.value) }
        return ((known.isEmpty ? [] : [known]) + others).joined(separator: "\n")
    }

    private static func plainText(_ json: JSONValue) -> String {
        switch json {
        case .string(let text): text
        case .number(let number) where number == number.rounded() && abs(number) < 1e15: String(Int64(number))
        default:
            String(decoding: JSONCoding.encode(json), as: UTF8.self)
        }
    }
}
#endif
