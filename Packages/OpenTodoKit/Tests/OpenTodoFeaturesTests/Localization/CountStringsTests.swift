import Foundation
import Testing

/// Counts read right at 0, 1 and 2 in English and German (issue #413): every string of
/// the app's, the Watch's and the extensions' String Catalogs that takes a number either
/// has plural forms (`one` and `other` in both languages; both languages use `other` for
/// 0), or is listed here with the reason it needs none.
///
/// A new string with a number fails this test until it gets plural forms in its catalog
/// (Xcode: Vary by Plural) or, when it never shows a counted noun in the singular, a line
/// in ``notCounted`` or ``atLeastTwo``.
@Suite("Count strings")
struct CountStringsTests {
    /// Strings whose number is not a count of the noun beside it: a level, an ordinal, a
    /// week or quarter number, a status code, or a count with no noun that changes
    /// ("3 selected", "3 ausgewählt").
    static let notCounted: Set<String> = [
        // These are totals after fixed labels, including when a single step succeeded.
        "Subtasks added: %lld", "Added: %lld. Not added: %lld. The steps that are missing are still here.",
        "Tasks added: %lld", "Added: %lld. Not added: %lld. The tasks that are missing are still here.",
        "Left out because the note doesn’t say them: %lld",
        // The position of a change in the review, not the number of changes.
        "Edit %lld",
        "%@ · %lld open", "%lld Waiting", "%lld completed", "%lld in Inbox · %lld today", "%lld more",
        // A list's place in Customize Sidebar: "Reporting, 2 of 5".
        "%@, %lld of %lld",
        "%lld of %lld", "%lld of %lld done", "%lld selected", "%lld unread",
        "All day · Day %lld of %lld", "Completed, %lld",
        "Every month on day %lld", "From week %lld", "HTTP status %lld", "Other reminders: %lld", "P%lld",
        "Priority %lld", "Priority set to %lld", "Q%1$lld %2$@", "Week %1$lld, %2$@", "Week %lld",
        "Unread (%lld)", "labels.overflow",
    ]

    /// Strings the code uses only for 2 or more; 1 has a string of its own ("Every week",
    /// "Tomorrow", "Completed: Buy milk", "…, 1 time").
    static let atLeastTwo: Set<String> = [
        // Fixed upper bounds for estimates, allowed apps, proposals and note length.
        "From 1 to %lld minutes (7 days).", "The list holds at most %lld apps.",
        "Only the first %lld tasks are shown.", "The note is too long. Use up to %lld characters.",
        // Fixed limits on input, title length and the proposal list (SubtaskSteps).
        "The text is too long. Choose a passage of up to %lld characters.",
        "Too long. Use up to %lld characters.", "Only the first %lld steps are shown.",
        "%lld tasks with changes that weren't sent yet were deleted on the server.", "%lld tasks can't be shown",
        "Couldn't save %lld changes", "%@, %lld times", "%lld Tasks Selected", "%lld days ago",
        "%lld days overdue", "Completed %lld tasks", "Deadline in %lld days", "Deadline passed %lld days ago",
        "Deleted %lld tasks", "Every %lld days", "Every %lld months", "Every %lld weeks on %@",
        "Every %lld weeks", "Every %lld years", "In %lld days", "Marked %lld tasks as not done",
        "Move %lld tasks to", "Overdue for %lld days", "Passed %lld days ago", "Restored %lld tasks",
        // 20 of more than 20 places.
        "On. Watching the %lld nearest of %lld places; they are picked again when you travel.",
        // An unavailable database's unsent changes (issue #28); 1 has "1 change on this device …".
        "%lld changes on this device haven't been sent to your server yet. They're kept.",
    ]

    /// The catalogs of what ships: the app, the Watch, the extensions and the design
    /// system. (DesignLab is a development tool.)
    static let folders = ["App", "Watch", "Extensions", "Packages/OpenTodoKit/Sources"]

    @Test("A string with a number has plural forms in English and German, or is listed as needing none")
    func countsHavePluralForms() throws {
        let catalogs = try Self.catalogs()
        #expect(catalogs.count >= 30, "The catalogs were found: \(catalogs.count)")
        var checked = 0
        for (file, strings) in catalogs {
            for (key, entry) in strings {
                let english = Self.forms(of: entry, language: "en")
                let german = Self.forms(of: entry, language: "de")
                let texts = [key] + english.values + german.values
                guard texts.contains(where: Self.hasNumber) else { continue }
                checked += 1
                if Self.notCounted.contains(key) || Self.atLeastTwo.contains(key) {
                    continue
                }
                for (language, forms) in [("en", english), ("de", german)] {
                    #expect(
                        forms["one"] != nil && forms["other"] != nil,
                        "\(file): “\(key)” takes a number but has no plural forms in \(language)")
                    for (category, text) in forms where category != "" {
                        #expect(!text.isEmpty, "\(file): “\(key)” \(language) \(category) is empty")
                    }
                }
            }
        }
        #expect(checked >= 40, "Strings with numbers were found: \(checked)")
    }

    @Test("Plural forms at 0, 1 and 2: one form for 1, another for 0 and 2, where the noun changes")
    func pluralFormsDiffer() throws {
        // "1 task" and "2 tasks", "1 Aufgabe" and "2 Aufgaben".
        let catalogs = try Self.catalogs()
        let upcoming = try #require(catalogs.first { $0.file == "Upcoming.xcstrings" }?.strings)
        let entry = try #require(upcoming["%lld tasks"])
        #expect(Self.forms(of: entry, language: "en")["one"] == "%lld task")
        #expect(Self.forms(of: entry, language: "en")["other"] == "%lld tasks")
        #expect(Self.forms(of: entry, language: "de")["one"] == "%lld Aufgabe")
        #expect(Self.forms(of: entry, language: "de")["other"] == "%lld Aufgaben")
        // 0 has words of its own where the list says so.
        // A suffix match also picks WatchProjects.xcstrings when it is enumerated first.
        let projects = try #require(catalogs.first { $0.file == "Projects.xcstrings" }?.strings)
        let open = try #require(projects["%lld open tasks"])
        #expect(Self.forms(of: open, language: "en")["zero"] == "no open tasks")
        #expect(Self.forms(of: open, language: "de")["zero"] == "keine offenen Aufgaben")
    }

    // MARK: - Reading the catalogs

    /// `%lld`, `%d`, `%1$lld`, `%u`: a number argument.
    private static func hasNumber(_ text: String) -> Bool {
        text.range(of: #"%(\d+\$)?l{0,2}[du]"#, options: .regularExpression) != nil
    }

    /// The texts of `entry` in `language`: under `""` the plain text, under `one`, `other`
    /// and `zero` its plural forms (a substitution's forms included).
    private static func forms(of entry: [String: Any], language: String) -> [String: String] {
        guard let localizations = entry["localizations"] as? [String: Any],
            let localization = localizations[language] as? [String: Any]
        else { return [:] }
        var forms: [String: String] = [:]
        collect(localization, into: &forms)
        return forms
    }

    private static func collect(_ node: [String: Any], into forms: inout [String: String]) {
        if let unit = node["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
            forms[""] = value
        }
        if let variations = node["variations"] as? [String: Any],
            let plural = variations["plural"] as? [String: Any]
        {
            for (category, form) in plural {
                if let unit = (form as? [String: Any])?["stringUnit"] as? [String: Any],
                    let value = unit["value"] as? String
                {
                    forms[category] = value
                }
            }
        }
        if let substitutions = node["substitutions"] as? [String: Any] {
            for substitution in substitutions.values {
                if let substitution = substitution as? [String: Any] { collect(substitution, into: &forms) }
            }
        }
    }

    /// Every String Catalog under ``folders``, from the repository root.
    private static func catalogs() throws -> [(file: String, strings: [String: [String: Any]])] {
        // Tests/OpenTodoFeaturesTests/Localization/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        var catalogs: [(file: String, strings: [String: [String: Any]])] = []
        for folder in folders {
            let base = root.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let file as URL in files where file.pathExtension == "xcstrings" {
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                let strings = try #require(json?["strings"] as? [String: [String: Any]], "\(file.path)")
                catalogs.append((file.lastPathComponent, strings))
            }
        }
        return catalogs
    }
}
