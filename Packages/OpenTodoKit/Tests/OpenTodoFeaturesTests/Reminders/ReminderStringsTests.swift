import Foundation
import Testing

/// The String Catalog of the reminder notifications and their settings
/// (App/Shared/Notifications/Reminders.xcstrings), read from the repository: every string
/// has English and German text with the same placeholders, and every string the app code
/// puts in the `Reminders` table is in the catalog (the follow-ups of issue #239 among them).
@Suite("Reminder strings")
struct ReminderStringsTests {
    /// Tests/OpenTodoFeaturesTests/Reminders/ → the repository root, five levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    private static let catalogPath = "App/Shared/Notifications/Reminders.xcstrings"
    private static let sources = [
        "App/Shared/Notifications/UserNotificationReminderCenter.swift",
        "App/Shared/Notifications/CoreLocationReminders.swift",
        "App/Shared/Notifications/ReminderMoveAlert.swift",
        "App/Shared/Notifications/ReminderSettingsSection.swift",
        "App/Shared/Notifications/AppBadgeSettingsSection.swift",
    ]

    /// `key → language → value`.
    private static func catalog() -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(catalogPath)),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }

    /// The string literals `source` passes with `marker` after them on the same call
    /// (`"…", table: "Reminders"`), interpolations written as `%@`.
    private static func keys(in source: String, marker: String) -> Set<String> {
        var result: Set<String> = []
        let pattern = #""((?:[^"\\]|\\.)*)",\s*"# + NSRegularExpression.escapedPattern(for: marker)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(source.startIndex..., in: source)
        for match in regex.matches(in: source, range: range) {
            guard let literal = Range(match.range(at: 1), in: source) else { continue }
            result.insert(
                String(source[literal]).replacingOccurrences(
                    of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression))
        }
        return result
    }

    @Test("Every reminder string has English and German text with the same placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog())
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(
                values["de"]?.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count,
                "\(key) keeps its placeholders in German")
        }
    }

    @Test("Every string the app code puts in the Reminders table is in the catalog")
    func keysExist() throws {
        let catalog = try #require(Self.catalog())
        var keys: Set<String> = []
        for path in Self.sources {
            let source = (try? String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)) ?? ""
            #expect(!source.isEmpty, "\(path) is readable")
            keys.formUnion(Self.keys(in: source, marker: #"table: "Reminders""#))
            keys.formUnion(Self.keys(in: source, marker: #"tableName: "Reminders""#))
        }
        // The follow-ups (issue #239): with the task's title, generic, and one text per reason.
        #expect(keys.contains("Couldn't complete “%@”"))
        #expect(keys.contains("Couldn't complete the task"))
        #expect(keys.contains { $0.hasPrefix("Completing a repeating task needs a connection") })
        #expect(keys.contains { $0.hasPrefix("The occurrence this reminder was for") })
        #expect(keys.contains { $0.hasPrefix("Unlock your account in Dayline") })
        // The snooze buttons (issue #336).
        #expect(keys.isSuperset(of: ["Snooze 10 Min", "Snooze 1 Hour", "Tomorrow Morning"]))
        // Move to Tomorrow and its question (issue #44).
        #expect(
            keys.isSuperset(of: ["Move to Tomorrow", "Move “%@” to tomorrow?", "Move this task to tomorrow?"]))
        // The words of the notification's second line (issue #416).
        #expect(keys.isSuperset(of: ["Today", "Tomorrow", "Inbox"]))
        // Time Sensitive (issue #44), by the name the system has for it.
        #expect(keys.contains("Time Sensitive Notifications"))
        #expect(catalog["Time Sensitive Notifications"]?["de"] == "Dringliche Mitteilungen")
        #expect(catalog["Today"]?["de"] == "Heute")
        #expect(catalog["Tomorrow"]?["de"] == "Morgen")
        #expect(catalog["Inbox"]?["de"] == "Eingang")
        for key in keys {
            #expect(catalog[key] != nil, "\(key) is in Reminders.xcstrings")
        }
    }
}
