import Foundation

// Reminders (WP-45, issue #92): every reminder of a task as the sync engine holds it, and
// the location reminders (`arrive`, `leave`) this client can add, change, remove, dismiss
// and arm again.
//
// Upstream OpenTodo v1.15.0, docs/sync.md "Schema (v1)", entity `reminder`:
// - `task_id`: "string (task id, required)"
// - `kind`: "`"relative"`, `"absolute"`, `"deadline"` (fires at 09:00 local on the task's
//   deadline plus the offset), or `"arrive"` and `"leave"` (a location reminder, fired by a
//   phone, never a `fire_at` or an offset)"
// - `radius_m`: "integer 100…5000 (metres around the task's location, location kinds only)
//   or null. A batch whose result would give a location kind a `fire_at` or
//   `offset_minutes`, or another kind a `radius_m` (the batch's winning value of each of
//   the four fields, else the stored one), has those four fields' ops of that reminder
//   refused with reason `invalid_reminder`"
// - `offset_minutes`: "integer −525600…525600 … or null"
// - `fire_at`: "positive number (Unix ms, the resolved firing instant) or null"
// - `delivered_at`, `dismissed_at`: "number or null"; `created_at`: "number";
//   `deleted_at`: "number or null".
// docs/api.md, "Reminders and push": "Reminders are personal".
//
// Location reminders fire only on a phone; this module has no Core Location, geofencing
// or notification code (WP-46, issue #93). ``Reminder/isArmed(task:places:)`` is the pure
// rule a phone needs.

/// Phantom tag for ``ReminderID``.
public enum ReminderTag {}
/// Identifies a reminder (the sync entity `reminder`).
public typealias ReminderID = Identifier<ReminderTag>

/// A reminder's `kind`. Open-ended: a kind a newer server adds is kept as ``other(_:)``.
public enum ReminderKind: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
    /// Minutes from the task's due time.
    case relative
    /// A moment the user picked.
    case absolute
    /// Minutes from 09:00 on the task's deadline.
    case deadline
    /// "When I arrive" at the task's location (docs/location-reminders.md).
    case arrive
    /// "When I leave" the task's location.
    case leave
    /// A kind this client does not know.
    case other(String)

    public init(rawValue: String) {
        switch rawValue {
        case "relative": self = .relative
        case "absolute": self = .absolute
        case "deadline": self = .deadline
        case "arrive": self = .arrive
        case "leave": self = .leave
        default: self = .other(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .relative: "relative"
        case .absolute: "absolute"
        case .deadline: "deadline"
        case .arrive: "arrive"
        case .leave: "leave"
        case let .other(value): value
        }
    }

    public var description: String { rawValue }

    /// `arrive` or `leave`: "a location reminder, fired by a phone, never a `fire_at` or
    /// an offset" (docs/sync.md v1.15.0).
    public var isLocation: Bool { self == .arrive || self == .leave }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// One reminder of a task, as the synced registers hold it (WP-45).
///
/// Every kind is materialized, so the app can list a task's reminders; this client writes
/// only location reminders (``Command/addLocationReminder(to:kind:radiusMeters:reminderID:at:id:)``
/// and the builders next to it) and the `fire_at` of relative and deadline reminders when
/// their task's due date or deadline changes (#77, #99).
public struct Reminder: Identifiable, Hashable, Sendable, Codable {
    public var id: ReminderID
    /// `task_id`: the task the reminder belongs to; it never changes.
    public var taskID: TaskID
    /// `kind`, or `nil` when the server sent none.
    public var kind: ReminderKind?
    /// `offset_minutes`: relative and deadline reminders only.
    public var offsetMinutes: Int?
    /// `fire_at`: the resolved firing instant; never set on a location reminder.
    public var fireAt: Date?
    /// `radius_m`: "metres from 100 to 5000 around the task's location" (docs/api.md),
    /// location reminders only.
    public var radiusMeters: Int?
    /// `delivered_at`: "written by the server when it pushed the reminder" (docs/api.md).
    public var deliveredAt: Date?
    /// `dismissed_at`: "**Dismiss** … turns this reminder off on all your devices …
    /// **Arm again** in the reminder's menu turns a dismissed one back on"
    /// (docs/location-reminders.md).
    public var dismissedAt: Date?
    /// `created_at`.
    public var createdAt: Date?
    /// `deleted_at`: deletes are tombstones.
    public var deletedAt: Date?

    /// Whole minutes from the due date or deadline, as accepted by OpenTodo.
    package static let offsetRange = -525_600...525_600

    /// The radii a location reminder may have: "`radius_m` 100–5000" (docs/api.md:
    /// "a missing or out-of-range `radius_m` (100 to 5000) on a location kind" is refused).
    public static let radiusRange = 100...5_000
    /// The preset radius: "Pick the radius … 100, 150 (the default), 300, 500 m or 1 km"
    /// (docs/location-reminders.md).
    public static let defaultRadius = 150

    public init(
        id: ReminderID, taskID: TaskID, kind: ReminderKind?, offsetMinutes: Int? = nil, fireAt: Date? = nil,
        radiusMeters: Int? = nil, deliveredAt: Date? = nil, dismissedAt: Date? = nil, createdAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.kind = kind
        self.offsetMinutes = offsetMinutes
        self.fireAt = fireAt
        self.radiusMeters = radiusMeters
        self.deliveredAt = deliveredAt
        self.dismissedAt = dismissedAt
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var isDismissed: Bool { dismissedAt != nil }

    /// A dismissal applies to this firing only. A later firing of the same reminder is active again.
    package var isDismissedForCurrentFiring: Bool {
        guard let dismissedAt, let fireAt else { return false }
        return dismissedAt >= fireAt
    }

    /// An `arrive` or `leave` reminder.
    public var isLocationReminder: Bool { kind?.isLocation == true }

    /// A location reminder as upstream accepts it: a radius in 100…5000 and neither a
    /// firing time nor an offset (docs/sync.md v1.15.0, `radius_m`, quoted above).
    public var isValidLocationReminder: Bool {
        guard isLocationReminder, let radiusMeters, Self.radiusRange.contains(radiusMeters) else { return false }
        return fireAt == nil && offsetMinutes == nil
    }

    /// Whether a phone watches this reminder now: a valid location reminder that is
    /// neither deleted nor dismissed, on an open task that is not deleted, whose location
    /// (with a linked saved location's current values) has a point on the map.
    ///
    /// Upstream v1.15.0: "Give the task a location with a point on the map first … An
    /// address alone has no point"; "**Dismiss** … turns this reminder off on all your
    /// devices"; "With end-to-end encryption, the places reach the phone only while the
    /// account is unlocked there" (docs/location-reminders.md); "A reminder does not fire …
    /// while its task is deleted"; **Done** "completes the task … and its reminders stop
    /// firing" (docs/reminders.md). A location this client cannot read (encrypted) has no
    /// point here. Tasks of a deleted project are hidden by the stores already; archived
    /// projects are not modelled yet.
    public func isArmed(task: TaskItem, places: [PlaceID: Place]) -> Bool {
        guard isValidLocationReminder, !isDeleted, !isDismissed, task.id == taskID else { return false }
        guard !task.isCompleted, !task.isDeleted, let location = task.location else { return false }
        let resolved = location.resolved(with: places)
        return resolved.isReadable && resolved.coordinate != nil
    }
}

extension Array where Element == Reminder {
    /// A task's reminders in a stable order: by creation time (unknown first), then ID.
    public func sortedForList() -> [Reminder] {
        sorted { a, b in
            let (x, y) = (a.createdAt ?? .distantPast, b.createdAt ?? .distantPast)
            return x != y ? x < y : a.id < b.id
        }
    }
}

/// Field changes of an ``Command/updateReminder(id:taskID:reminderID:changes:)``: only
/// fields that change are set; the inverse swaps old and new.
public struct ReminderChanges: Hashable, Sendable, Codable {
    /// `kind`: between `arrive` and `leave` ("A `PATCH` that changes the kind clears what
    /// the new kind does not have", docs/api.md; between the two location kinds there is
    /// nothing to clear).
    public var kind: FieldChange<ReminderKind?>?
    /// `radius_m`.
    public var radiusMeters: FieldChange<Int?>?
    /// `dismissed_at`: dismiss (a time) or arm again (`nil`).
    public var dismissedAt: FieldChange<Date?>?

    public init(
        kind: FieldChange<ReminderKind?>? = nil, radiusMeters: FieldChange<Int?>? = nil,
        dismissedAt: FieldChange<Date?>? = nil
    ) {
        self.kind = kind
        self.radiusMeters = radiusMeters
        self.dismissedAt = dismissedAt
    }

    /// The changes that turn `old` into `new`.
    public init(from old: Reminder, to new: Reminder) {
        func change<V>(_ a: V, _ b: V) -> FieldChange<V>? { a == b ? nil : FieldChange(old: a, new: b) }
        self.init(
            kind: change(old.kind, new.kind), radiusMeters: change(old.radiusMeters, new.radiusMeters),
            dismissedAt: change(old.dismissedAt, new.dismissedAt))
    }

    public var isEmpty: Bool { kind == nil && radiusMeters == nil && dismissedAt == nil }

    public var inverse: ReminderChanges {
        ReminderChanges(kind: kind?.inverse, radiusMeters: radiusMeters?.inverse, dismissedAt: dismissedAt?.inverse)
    }

    /// Writes the new values into `reminder`.
    public func apply(to reminder: inout Reminder) {
        if let kind { reminder.kind = kind.new }
        if let radiusMeters { reminder.radiusMeters = radiusMeters.new }
        if let dismissedAt { reminder.dismissedAt = dismissedAt.new }
    }
}

extension Reminder {
    /// Why `command` cannot be performed on this reminder (its current state), or `nil`.
    ///
    /// This client writes location reminders only; everything else about reminders that
    /// upstream defines through the official apps (snooze, the other kinds' firing times,
    /// changing a kind to or from a time-based one) is refused here:
    /// - the reminder is not `arrive` or `leave` → ``UnsupportedWrite/notLocationReminder``;
    /// - the result would not be a valid location reminder (radius outside 100…5000, or
    ///   the stored reminder has a `fire_at` or an offset, which the server refuses with
    ///   `invalid_reminder` for the whole batch's four fields) →
    ///   ``UnsupportedWrite/invalidLocationReminder``.
    public func unsupportedWrite(for command: Command) -> UnsupportedWrite? {
        switch command {
        case let .addReminder(_, reminder):
            guard reminder.isLocationReminder else { return .notLocationReminder }
            return reminder.isValidLocationReminder ? nil : .invalidLocationReminder
        case let .updateReminder(_, _, _, changes):
            guard isLocationReminder else { return .notLocationReminder }
            var updated = self
            changes.apply(to: &updated)
            guard updated.isLocationReminder else { return .notLocationReminder }
            return isValidLocationReminder && updated.isValidLocationReminder ? nil : .invalidLocationReminder
        case .deleteReminder:
            return isLocationReminder ? nil : .notLocationReminder
        default:
            return nil
        }
    }
}

extension Command {
    // Location reminders (WP-45). Each builder takes the old values from the current
    // reminder, so the inverse is exact.

    /// Adds an `arrive` or `leave` reminder to `task` with `radiusMeters` (preset
    /// ``Reminder/defaultRadius``). Upstream: "`arrive` and `leave` are location reminders"
    /// with "a `radius_m` and never a `fire_at` or an offset" (docs/api.md). A kind that
    /// is not a location kind, or a radius outside 100…5000, is refused when performed.
    public static func addLocationReminder(
        to task: TaskItem, kind: ReminderKind, radiusMeters: Int = Reminder.defaultRadius,
        reminderID: ReminderID = .generate(), at now: Date, id: CommandID = .generate()
    ) -> Command {
        .addReminder(
            id: id,
            reminder: Reminder(id: reminderID, taskID: task.id, kind: kind, radiusMeters: radiusMeters, createdAt: now))
    }

    /// Changes a location reminder's direction (`arrive` or `leave`) and radius, or `nil`
    /// when nothing changes.
    public static func changeLocationReminder(
        _ reminder: Reminder, kind: ReminderKind? = nil, radiusMeters: Int? = nil, id: CommandID = .generate()
    ) -> Command? {
        var edited = reminder
        if let kind { edited.kind = kind }
        if let radiusMeters { edited.radiusMeters = radiusMeters }
        return updateReminder(reminder, to: edited, id: id)
    }

    /// Dismisses a reminder at `date` ("**Dismiss**, which turns this reminder off on all
    /// your devices", docs/location-reminders.md), or `nil` when it is dismissed already.
    public static func dismissReminder(_ reminder: Reminder, at date: Date, id: CommandID = .generate()) -> Command? {
        guard !reminder.isDismissed else { return nil }
        var edited = reminder
        edited.dismissedAt = date
        return updateReminder(reminder, to: edited, id: id)
    }

    /// Arms a dismissed reminder again ("**Arm again** in the reminder's menu turns a
    /// dismissed one back on", docs/location-reminders.md): `dismissed_at: null`; `nil`
    /// when it is not dismissed.
    public static func rearmReminder(_ reminder: Reminder, id: CommandID = .generate()) -> Command? {
        guard reminder.isDismissed else { return nil }
        var edited = reminder
        edited.dismissedAt = nil
        return updateReminder(reminder, to: edited, id: id)
    }

    /// Removes a reminder (sets its tombstone).
    public static func removeReminder(_ reminder: Reminder, id: CommandID = .generate()) -> Command {
        .deleteReminder(id: id, reminder: reminder)
    }

    private static func updateReminder(_ reminder: Reminder, to edited: Reminder, id: CommandID) -> Command? {
        let changes = ReminderChanges(from: reminder, to: edited)
        guard !changes.isEmpty else { return nil }
        return .updateReminder(id: id, taskID: reminder.taskID, reminderID: reminder.id, changes: changes)
    }

    /// The reminder this command changes, or `nil` for a task command.
    public var reminderID: ReminderID? {
        switch self {
        case let .addReminder(_, reminder), let .deleteReminder(_, reminder): reminder.id
        case let .updateReminder(_, _, reminderID, _): reminderID
        default: nil
        }
    }

    /// Applies a reminder command to the current local state of its reminder.
    ///
    /// - Parameters:
    ///   - current: the reminder as stored now (possibly a tombstone), or `nil`.
    ///   - now: the time recorded as `deletedAt` by a removal.
    /// - Returns: the new state of the reminder; `nil` for a task command.
    /// - Throws: ``CommandError/reminderNotFound(_:)``,
    ///   ``CommandError/reminderAlreadyExists(_:)`` or ``CommandError/unsupported(_:_:)``.
    public func applyToReminder(_ current: Reminder?, at now: Date) throws(CommandError) -> Reminder? {
        switch self {
        case let .addReminder(_, reminder):
            if let refusal = (current ?? reminder).unsupportedWrite(for: self) ?? reminder.unsupportedWrite(for: self) {
                throw .unsupported(reminder.taskID, refusal)
            }
            if let current {
                guard current.isDeleted else { throw .reminderAlreadyExists(reminder.id) }
                // Restore: the stored values (pulled changes) stay; only the tombstone goes.
                var restored = current
                restored.deletedAt = nil
                return restored
            }
            var created = reminder
            created.deletedAt = nil
            return created
        case let .updateReminder(_, taskID, reminderID, changes):
            guard var reminder = current, !reminder.isDeleted, reminder.taskID == taskID else {
                throw .reminderNotFound(reminderID)
            }
            if let refusal = reminder.unsupportedWrite(for: self) { throw .unsupported(taskID, refusal) }
            changes.apply(to: &reminder)
            return reminder
        case let .deleteReminder(_, removed):
            guard var reminder = current, !reminder.isDeleted, reminder.taskID == removed.taskID else {
                throw .reminderNotFound(removed.id)
            }
            if let refusal = reminder.unsupportedWrite(for: self) { throw .unsupported(removed.taskID, refusal) }
            reminder.deletedAt = now
            return reminder
        default:
            return nil
        }
    }
}
