import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// The synced per-account preferences the app may read (entity `user_prefs`, ID `me`).
///
/// They arrive as ordinary ops and the engine keeps them as registers like every other
/// field (docs/sync.md v1.15.0, "Date and time preferences": "Every client writes it with
/// the `entityId` `"me"` … The row has no REST collection"). Applying them writes
/// nothing: "The day start `day_start` … is read on each device as a rule for which
/// calendar day is "today" … applying it writes nothing, so devices converge as before".
public enum UserPreferences {
    /// The `user_prefs` row of the signed-in account.
    public static let entity = EntityRef(kind: "user_prefs", id: "me")

    /// When a new day begins, as minutes after midnight (0…360).
    ///
    /// "`day_start` string: `"HH:MM"` from `"00:00"` to `"06:00"` … (empty, malformed or
    /// out of range reads as `"00:00"`, midnight, and is kept as stored)" (docs/sync.md,
    /// "Schema (v1)"). Returns 0 when no value was synced.
    public static func dayStartMinutes(in store: any LocalStore) async throws -> Int {
        let register = try await store.read { tx in try tx.fieldRegister(entity, field: "day_start") }
        guard let register, let text = try? JSONDecoder().decode(String.self, from: register.value) else {
            return 0
        }
        return dayStartMinutes(text)
    }

    /// The account's first day of the week (`week_start`): "`week_start` string:
    /// `"system"`, `"mon"`, `"sun"` or `"sat"`" (docs/sync.md, "Schema (v1)").
    /// ``WeekStart/system`` when no value was synced or the value is not a string; unknown
    /// strings read as ``WeekStart/system`` too (``WeekStart/init(wireValue:)``).
    public static func weekStart(in store: any LocalStore) async throws -> WeekStart {
        let register = try await store.read { tx in try tx.fieldRegister(entity, field: "week_start") }
        guard let register, let text = try? JSONDecoder().decode(String.self, from: register.value) else {
            return .system
        }
        return WeekStart(wireValue: text)
    }

    /// Parses a `day_start` value; anything malformed or out of range is midnight (0).
    public static func dayStartMinutes(_ text: String) -> Int {
        DayStart.parseMinutes(text)
    }

    /// The account's day order (issue #390): `today_sort_by`, `today_sort_dir`,
    /// `today_manual_order` and Upcoming's `upcoming_sort_by` and `upcoming_sort_dir`
    /// (``DayOrderSettings``). A change made on this device and not
    /// confirmed yet wins over the stored register, so a move shows at once, offline
    /// too; a refused change does not count. A missing value, or one of another type,
    /// reads as its default (an empty string, an empty list); list entries that are not
    /// strings are left out, as the web app reads the list.
    package static func dayOrder(in tx: any LocalStoreTransaction) throws -> DayOrderSettings {
        let pending = try tx.pendingOps(.entity(entity), limit: nil).filter { !$0.status.isRejected }
        func value(_ field: String) throws -> Data? {
            let unconfirmed = pending.filter { $0.field == field }.max { $0.sequence < $1.sequence }
            return try unconfirmed?.value ?? tx.fieldRegister(entity, field: field)?.value
        }
        func string(_ field: String) throws -> String {
            guard let data = try value(field) else { return "" }
            return (try? JSONDecoder().decode(String.self, from: data)) ?? ""
        }
        var order: [String] = []
        if let data = try value("today_manual_order"),
            let list = try? JSONSerialization.jsonObject(with: data) as? [Any]
        {
            order = list.compactMap { $0 as? String }
        }
        return DayOrderSettings(
            sortBy: try string(DayOrderPage.today.sortByField),
            sortDirection: try string(DayOrderPage.today.sortDirectionField), order: order,
            upcomingSortBy: try string(DayOrderPage.upcoming.sortByField),
            upcomingSortDirection: try string(DayOrderPage.upcoming.sortDirectionField))
    }

    /// ``dayOrder(in:)-(LocalStoreTransaction)`` in a transaction of its own.
    public static func dayOrder(in store: any LocalStore) async throws -> DayOrderSettings {
        try await store.read { tx in try dayOrder(in: tx) }
    }
}
