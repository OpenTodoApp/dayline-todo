import Foundation
import OpenTodoModel

// Saved locations and reminders from the synced registers (WP-45, issue #92). Shared by
// the store's migration v7 (back-fill) and the sync engine's row materializer, so both
// derive the same rows.

/// The saved-location (`place`) fields this client reads. docs/sync.md v1.15.0 does not
/// list the entity; the names follow upstream openspec/specs/task-locations/spec.md
/// (v1.15.0): "a `place` entity with `name` …, `address` …, a coordinate pair stored as
/// one `geo` value, `position`, `created_at` and `deleted_at`". Never written here.
package enum PlaceField: String, CaseIterable, Hashable, Sendable {
    case name
    case address
    case geo
    case position
    case createdAt = "created_at"
    case deletedAt = "deleted_at"
}

/// The reminder fields (upstream docs/sync.md v1.15.0, "Schema (v1)", `reminder`).
package enum ReminderField: String, CaseIterable, Hashable, Sendable {
    /// "string (task id, required)"; fixed at creation.
    case taskID = "task_id"
    case kind
    case offsetMinutes = "offset_minutes"
    case fireAt = "fire_at"
    case radiusMeters = "radius_m"
    case deliveredAt = "delivered_at"
    case dismissedAt = "dismissed_at"
    case createdAt = "created_at"
    case deletedAt = "deleted_at"
}

/// Rows of the entities that only the sync engine fills: saved locations and reminders.
package enum SyncedRows {
    /// The winning value of every field that has a register or an unconfirmed op: the
    /// greater `(ts, device)` (docs/sync.md, "Winner rule"); refused ops are left out.
    package static func winners(registers: [FieldRegister], pending: [PendingOp]) -> [String: FieldRegister] {
        var winners: [String: FieldRegister] = [:]
        for register in registers { winners[register.field] = register }
        for op in pending where !op.status.isRejected {
            let candidate = op.register
            if let current = winners[op.field], !candidate.wins(over: current) { continue }
            winners[op.field] = candidate
        }
        return winners
    }

    /// The task's `location` from its wire value (raw JSON): `nil` for `null`; an
    /// encrypted or unreadable value is kept as it came (``TaskLocation``).
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` when the value is not JSON.
    package static func location(_ value: Data) throws -> TaskLocation? {
        try decode(TaskLocation?.self, value, field: "task.location")
    }

    /// The saved-location row, or `nil` when nothing modelled is known. `skipped` lists
    /// fields whose winning value did not decode; the row keeps its previous value of
    /// those. Without a usable `position`, the place sorts by its creation time, else by
    /// the oldest clock among its fields, as sections and labels do.
    package static func place(
        _ id: PlaceID, current: Place?, winners: [String: FieldRegister]
    ) -> (row: Place?, skipped: [String]) {
        let modelled = PlaceField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var row = current ?? Place(id: id, name: "")
        var skipped: [String] = []
        var positioned = false
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "place." + field.rawValue
            do {
                switch field {
                case .name: row.name = try decode(String?.self, value, field: name) ?? ""
                case .address:
                    let address = try decode(String?.self, value, field: name)
                    row.address = (address?.isEmpty ?? true) ? nil : address
                case .geo: row.geo = PlaceGeo(wire: try decode(RawJSON.self, value, field: name))
                case .position:
                    row.position = try decode(Double.self, value, field: name)
                    positioned = true
                case .createdAt: row.createdAt = try decodeDate(value, field: name)
                case .deletedAt: row.deletedAt = try decodeDate(value, field: name)
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        if !positioned, let position = defaultPosition(createdAt: row.createdAt, winners: winners) {
            row.position = position
        }
        return (row, skipped)
    }

    /// The reminder row, or `nil` when nothing modelled is known or its task is not known
    /// yet (`task_id` is required and fixed at creation, so a row never exists without
    /// it). Every kind is kept, a kind this client does not know as
    /// ``ReminderKind/other(_:)``.
    package static func reminder(
        _ id: ReminderID, current: Reminder?, winners: [String: FieldRegister]
    ) -> (row: Reminder?, skipped: [String]) {
        let modelled = ReminderField.allCases.filter { winners[$0.rawValue] != nil }
        guard current != nil || !modelled.isEmpty else { return (nil, []) }
        var row = current ?? Reminder(id: id, taskID: TaskID(""), kind: nil)
        var knownTask = current != nil
        var skipped: [String] = []
        for field in modelled {
            guard let value = winners[field.rawValue]?.value else { continue }
            let name = "reminder." + field.rawValue
            do {
                switch field {
                case .taskID:
                    row.taskID = TaskID(try decode(String.self, value, field: name))
                    knownTask = true
                case .kind: row.kind = try decode(String?.self, value, field: name).map(ReminderKind.init(rawValue:))
                case .offsetMinutes: row.offsetMinutes = try decodeInteger(value, field: name)
                case .fireAt: row.fireAt = try decodeDate(value, field: name)
                case .radiusMeters: row.radiusMeters = try decodeInteger(value, field: name)
                case .deliveredAt: row.deliveredAt = try decodeDate(value, field: name)
                case .dismissedAt: row.dismissedAt = try decodeDate(value, field: name)
                case .createdAt: row.createdAt = try decodeDate(value, field: name)
                case .deletedAt: row.deletedAt = try decodeDate(value, field: name)
                }
            } catch {
                skipped.append(field.rawValue)
            }
        }
        guard knownTask else { return (nil, skipped) }
        return (row, skipped)
    }

    /// `created_at` in milliseconds, else the oldest clock among the entity's fields.
    private static func defaultPosition(createdAt: Date?, winners: [String: FieldRegister]) -> Double? {
        if let createdAt { return Double(createdAt.unixMilliseconds) }
        return winners.values.map(\.ts).min().map(Double.init)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data, field: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LocalStoreError.corruptValue(field)
        }
    }

    /// Unix milliseconds or `null`.
    private static func decodeDate(_ data: Data, field: String) throws -> Date? {
        guard let ms = try decode(Double?.self, data, field: field) else { return nil }
        let date = Date(timeIntervalSince1970: ms / 1_000)
        // Both stores round the materialized date back to signed Unix milliseconds.
        guard Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded()) != nil else {
            throw LocalStoreError.corruptValue(field)
        }
        return date
    }

    /// A whole number or `null`; a fraction or a value out of `Int` range does not decode.
    private static func decodeInteger(_ data: Data, field: String) throws -> Int? {
        guard let number = try decode(Double?.self, data, field: field) else { return nil }
        guard number.rounded() == number, abs(number) < 1e15 else { throw LocalStoreError.corruptValue(field) }
        return Int(number)
    }
}

// MARK: - Storage

extension TaskLocation {
    /// The `tasks.location` column: the wire value as JSON text.
    var storageText: String {
        String(decoding: (try? JSONEncoder().encode(wire)) ?? Data("null".utf8), as: UTF8.self)
    }

    /// A location from its `tasks.location` column.
    static func fromStorage(_ text: String?, taskID: String) throws -> TaskLocation? {
        guard let text else { return nil }
        do {
            return try JSONDecoder().decode(TaskLocation?.self, from: Data(text.utf8))
        } catch {
            throw LocalStoreError.corruptValue("tasks.location of \(taskID)")
        }
    }
}

extension PlaceGeo {
    /// The `places.geo` column: the wire value as JSON text.
    var storageText: String {
        String(decoding: (try? JSONEncoder().encode(wire)) ?? Data("null".utf8), as: UTF8.self)
    }
}

extension Place {
    /// The place as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: Place {
        var place = self
        place.createdAt = createdAt?.millisecondPrecision
        place.deletedAt = deletedAt?.millisecondPrecision
        return place
    }
}

extension Reminder {
    /// The reminder as every store keeps it: dates at millisecond precision.
    var normalizedForStorage: Reminder {
        var reminder = self
        reminder.fireAt = fireAt?.millisecondPrecision
        reminder.deliveredAt = deliveredAt?.millisecondPrecision
        reminder.dismissedAt = dismissedAt?.millisecondPrecision
        reminder.createdAt = createdAt?.millisecondPrecision
        reminder.deletedAt = deletedAt?.millisecondPrecision
        return reminder
    }
}
