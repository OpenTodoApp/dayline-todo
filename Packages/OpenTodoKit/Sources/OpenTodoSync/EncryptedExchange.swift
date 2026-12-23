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
        if field == .unsupported {
            // Copies into the Inbox also contain scheduling defaults. Only typed
            // scalar metadata may pass here. Arbitrary strings stay unsupported.
            guard Self.isCopyMetadata(op, shared: destination == .shared) else {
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

    private static func isCopyMetadata(_ op: SyncOp, shared: Bool) -> Bool {
        guard op.entity == "task" else { return false }
        switch (op.field, op.value) {
        case ("estimate_minutes", .number), ("estimate_minutes", .null), ("span", .bool):
            return true
        case ("recurrence", .null), ("series_id", .null), ("completed_by", .null):
            return true
        case ("recurrence", .string(let text)), ("series_id", .string(let text)),
            ("completed_by", .string(let text)), ("energy", .string(let text)):
            return shared && !text.hasPrefix("enc:")
        default:
            return false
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
