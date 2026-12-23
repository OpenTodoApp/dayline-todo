#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel

/// A wire copy of an exchange. The offline queue retains the original values and op IDs.
/// The repository must prove scope for every operation in a batch.
package struct EncryptedExchange: Sendable {
    package enum Scope: Sendable {
        case personal
        /// Only for a known shared destination with no personal source.
        case shared
        /// Includes unconfirmed moves across a sharing boundary.
        case unresolved
    }

    package enum Failure: Error, Equatable {
        case unresolvedScope
        case unsupportedWrite
        case invalidContent
        case invalidResponse
        case valueTooLarge
    }

    private enum Field {
        case text, object, custom, metadata, unsupported

        /// Limit writes to known fields. Unknown incoming registers stay opaque.
        init(_ op: SyncOp) {
            switch (op.entity, op.field) {
            case ("task", "origin"), ("task", "location"), ("task", "requester"), ("place", "geo"):
                self = .object
            case ("task", "title"), ("task", "description"), ("task", "notes_doc"), ("task", "ical_extra"),
                ("project", "name"), ("project", "description"), ("project", "notes_doc"), ("label", "name"),
                ("section", "name"), ("comment", "body"), ("comment", "guest_name"), ("comment", "anchor"),
                ("place", "name"), ("place", "address"), ("time_entry", "note"), ("view", "name"), ("view", "query"):
                self = .text
            case ("user_prefs", "priority_name_1"), ("user_prefs", "priority_name_2"),
                ("user_prefs", "priority_name_3"), ("user_prefs", "priority_name_4"):
                self = .text
            case ("task", let field) where field.hasPrefix("fields.") && field.count > 7:
                self = .custom
            case ("task", let field) where field.hasPrefix("appends.") && field.count > 8:
                self = .text
            case ("task", "due"), ("task", "priority"), ("task", "labels"), ("task", "section_id"),
                ("task", "deadline"), ("task", "start"), ("task", "evening"), ("task", "day_part"),
                ("task", "sector"), ("task", "assignee_id"), ("task", "completed_at"),
                ("project", "archived"), ("comment", "task_id"):
                self = .metadata
            case (_, "workspace_id"), (_, "created_at"), (_, "deleted_at"), (_, "position"), (_, "color"),
                (_, "project_id"), (_, "parent_id"):
                self =
                    ["task", "project", "label", "section", "comment"].contains(op.entity) ? .metadata : .unsupported
            default:
                self = .unsupported
            }
        }
    }

    private let cipher: EncryptedContent

    package init(cipher: EncryptedContent) {
        self.cipher = cipher
    }

    /// The resolver must consider both source and destination and reject the entire
    /// operation group on ambiguous ownership. Never guess from the selected workspace.
    package func sending(_ request: SyncRequest, scope: (SyncOp) -> Scope) throws -> SyncRequest {
        var copy = request
        copy.ops = try request.ops.map { op in
            let destination = scope(op)
            guard let text = try Self.outboundText(op, destination: destination) else { return op }
            guard destination == .personal else { return op }
            var wire = op
            let sealed = try cipher.seal(text, for: op, format: .v1)
            let limit =
                OutboxBatchPlanner.documentFields.contains(op.field)
                ? OutboxBatchPlanner.maximumDocumentValueBytes : OutboxBatchPlanner.maximumValueBytes
            // The planner budgets for growth across the batch. One value can still
            // outgrow its individual limit after sealing. Never submit it unsealed.
            guard SyncValueSize.fits(sealed, maximumBytes: limit) else { throw Failure.valueTooLarge }
            wire.value = .string(sealed)
            return wire
        }
        return copy
    }

    /// Also used before queueing an edit. Validate its shape without creating a key,
    /// sealing the text or changing any value. Only a real send checks the sealed size.
    /// A nil result means this field travels unchanged in either scope.
    package static func outboundText(_ op: SyncOp, destination: Scope) throws -> String? {
        let field = Field(op)
        guard destination != .unresolved else { throw Failure.unresolvedScope }
        if op.entity == "user_prefs" && (op.entityId != "me" || destination != .personal)
            || op.entity == "reminder" && destination != .personal
        { throw Failure.unresolvedScope }
        if field == .unsupported {
            guard isSupportedMetadata(op, shared: destination == .shared) else {
                throw Failure.unsupportedWrite
            }
            return nil
        }
        if field == .metadata || op.value == .null || op.value == .string("") { return nil }
        let text: String
        switch (field, op.value) {
        case (.object, .object):
            text = String(decoding: try JSONEncoder().encode(op.value), as: UTF8.self)
        case (.custom, .number), (.custom, .bool):
            return nil
        case (.text, .string(let value)), (.custom, .string(let value)):
            // Never rebind or disclose an envelope copied out of a different register.
            guard !value.hasPrefix("enc:") else { throw Failure.invalidContent }
            text = value
        default:
            throw Failure.invalidContent
        }
        return text
    }

    /// Scheduling and account metadata travel unsealed. Check each known value shape,
    /// including when replaying an older queue. Never pass an entire entity through.
    private static func isSupportedMetadata(_ op: SyncOp, shared: Bool) -> Bool {
        switch op.entity {
        case "user_prefs": return preference(op.field, op.value)
        case "reminder": return reminder(op.field, op.value)
        case "comment":
            switch (op.field, op.value) {
            case ("mentions", .array(let ids)): return ids.allSatisfy(identifier)
            case ("author_id", _): return identifier(op.value)
            case ("edited_at", .null), ("edited_at", .number): return true
            default: return false
            }
        case "task":
            switch (op.field, op.value) {
            case ("estimate_minutes", .number(let n)): return integer(n, in: 1...10080)
            case ("estimate_minutes", .null), ("span", .bool), ("recurrence", .null),
                ("series_id", .null), ("completed_by", .null), ("energy", .null):
                return true
            case ("recurrence", .string(let rule)):
                return !rule.hasPrefix("enc:") && (shared || RepeatRule.parse(rule) != nil)
            case ("series_id", _), ("completed_by", _): return identifier(op.value)
            case ("energy", .string(let value)):
                return ["", "low", "medium", "high"].contains(value)
            default: return false
            }
        default: return false
        }
    }

    private static func integer(_ value: Double, in range: ClosedRange<Int>) -> Bool {
        guard let n = Int(exactly: value) else { return false }
        return range.contains(n)
    }

    private static func identifier(_ value: JSONValue) -> Bool {
        guard case .string(let id) = value, !id.isEmpty, !id.hasPrefix("enc:") else { return false }
        return OutboxBatchPlanner.isWellFormedID(id)
    }

    private static func preference(_ field: String, _ value: JSONValue) -> Bool {
        switch (field, value) {
        case ("complete_subtasks", .string(let v)): return ["", "keep"].contains(v)
        case ("today_assignees", .string(let v)): return ["mine", "all"].contains(v)
        case ("today_sort_by", .string(let v)), ("upcoming_sort_by", .string(let v)):
            return ["", "position", "due", "priority", "created_at", "title"].contains(v)
        case ("today_sort_dir", .string(let v)), ("upcoming_sort_dir", .string(let v)):
            return ["", "asc", "desc"].contains(v)
        case ("today_manual_order", .array(let ids)): return ids.count <= 500 && ids.allSatisfy(identifier)
        case ("app_link_schemes", .array(let schemes)):
            return schemes.count <= 20 && schemes.allSatisfy { item in
                guard case .string(let s) = item, identifier(item) else { return false }
                return s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || [43, 45, 46, 58].contains($0) }
            }
        default: return false
        }
    }

    private static func reminder(_ field: String, _ value: JSONValue) -> Bool {
        switch (field, value) {
        case ("task_id", _): return identifier(value)
        case ("kind", .string(let v)): return ["relative", "absolute", "deadline", "arrive", "leave"].contains(v)
        case ("radius_m", .number(let n)): return integer(n, in: 100...5000)
        case ("offset_minutes", .number(let n)): return integer(n, in: -525600...525600)
        case ("repeat_minutes", .number(let n)): return integer(n, in: 15...1440)
        case ("created_at", .number), ("deleted_at", .number), ("fire_at", .number),
            ("dismissed_at", .number), ("delivered_at", .number):
            return true
        case ("radius_m", .null), ("offset_minutes", .null), ("repeat_minutes", .null), ("fire_at", .null),
            ("dismissed_at", .null), ("delivered_at", .null), ("deleted_at", .null):
            return true
        default: return false
        }
    }

    /// Fail before the store sees a partial page or advances its cursor. Unknown fields
    /// (including future encrypted content) survive in their original wire form.
    package func receiving(_ response: SyncResponse) throws -> SyncResponse {
        var copy = response
        copy.ops = try response.ops.map(openValue)
        return copy
    }

    /// The same authenticated decoding for a received op and a stored 1.0 placeholder.
    func openValue(_ op: SyncOp) throws -> SyncOp {
        guard case .string(let envelope) = op.value, envelope.hasPrefix("enc:") else { return op }
        let field = Field(op)
        guard field != .unsupported, field != .metadata else { return op }
        guard let text = try? cipher.open(envelope, for: op) else { throw Failure.invalidResponse }
        var local = op
        if field == .object {
            guard let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
                case .object = decoded
            else { throw Failure.invalidResponse }
            local.value = decoded
        } else {
            local.value = .string(text)
        }
        return local
    }
}
#endif
