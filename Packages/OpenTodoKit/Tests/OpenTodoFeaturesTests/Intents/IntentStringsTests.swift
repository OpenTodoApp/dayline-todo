import Foundation
import Testing

/// The String Catalogs of the App Intents (WP-50), read from the repository: the `Intents`
/// table (App/Shared/Intents/Intents.xcstrings) and the Siri phrases
/// (App/Shared/QuickAdd/Intents/AppShortcuts.xcstrings). Every string has English and
/// German text, every string the app code names is in its catalog, and every phrase
/// names the app in both languages.
@Suite("App Intents strings")
struct IntentStringsTests {
    @Test("The app connects Default for New Tasks to Add Task at launch")
    func captureDefaultIsConnected() throws {
        let app = Self.code(Self.source("App/Shared/OpenTodoApp.swift"))
        let connected = try #require(app.range(of: "accounts.connect()"))
        let followed = try #require(
            app.range(of: "QuickAddIntentBridge.shared.followCaptureDefault(of: session, views: accounts.serverViews)"))
        let body = try #require(app.range(of: "var body: some Scene"))
        #expect(connected.upperBound < followed.lowerBound && followed.upperBound < body.lowerBound)
    }

    /// Tests/OpenTodoFeaturesTests/Intents/ → the repository root, five levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()

    /// `key → language → value`.
    private static func catalog(_ path: String) -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(path)),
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

    private static func source(_ path: String) -> String {
        (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? ""
    }

    /// The string literals `source` passes with `marker` after them on the same call
    /// (`"…", table: "Intents"`), interpolations written as `%@`.
    private static func keys(in source: String, marker: String) -> Set<String> {
        var result: Set<String> = []
        let pattern = #""((?:[^"\\]|\\.)*)",\s*"# + NSRegularExpression.escapedPattern(for: marker)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(source.startIndex..., in: source)
        for match in regex.matches(in: source, range: range) {
            guard let literal = Range(match.range(at: 1), in: source) else { continue }
            result.insert(String(source[literal]).replacingOccurrences(
                of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression))
        }
        return result
    }

    @Test("Every Intents string has English and German text")
    func intentsTranslated() throws {
        let catalog = try #require(Self.catalog("App/Shared/Intents/Intents.xcstrings"))
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(
                values["de"]?.components(separatedBy: "%@").count == key.components(separatedBy: "%@").count,
                "\(key) keeps its placeholders in German")
        }
    }

    @Test("Every string the app code puts in the Intents table is in the catalog")
    func intentsKeysExist() throws {
        let catalog = try #require(Self.catalog("App/Shared/Intents/Intents.xcstrings"))
        var keys: Set<String> = []
        for path in [
            "App/Shared/Intents/TaskIntents.swift", "App/Shared/QuickAdd/Intents/QuickAddIntents.swift",
            "App/Shared/Settings/SettingsPageContent.swift",
        ] {
            let source = Self.source(path)
            #expect(!source.isEmpty, "\(path) is readable")
            keys.formUnion(Self.keys(in: source, marker: #"table: "Intents""#))
            keys.formUnion(Self.keys(in: source, marker: #"tableName: "Intents""#))
        }
        #expect(keys.contains("Complete Task"))
        #expect(keys.contains("Completed “%@”."))
        // Issue #420: the result's texts and its Reopen button.
        // Issue #81: the question in an encrypted account.
        for key in [
            "Task completed.", "Reopen", "Reopened “%@”.", "Task reopened.", "Reopen Task", "More",
            "No task was completed.",
        ] {
            #expect(keys.contains(key), "\(key) is used by the intents")
        }
        for key in keys {
            #expect(catalog[key] != nil, "\(key) is in Intents.xcstrings")
        }
    }

    /// Add Task's texts are in Quick Add's table. The placeholders of each language are checked
    /// in lint (`scripts/ci/localization_coverage.py`).
    @Test("Every string Add Task puts in the QuickAdd table is in the catalog, in every language")
    func addTaskKeysExist() throws {
        let catalog = try #require(Self.catalog("App/Shared/QuickAdd/QuickAdd.xcstrings"))
        let source = Self.source("App/Shared/QuickAdd/Intents/QuickAddIntents.swift")
        let keys = Self.keys(in: source, marker: #"table: "QuickAdd""#)
        // Issue #60: the answers that name the account.
        for key in [
            "Added “%@” to %@ in the “%@” account.", "Added “%@” to %@ in the “%@” account for %@.",
            "Added “%@” to the Inbox in the “%@” account.", "Added “%@” to the Inbox in the “%@” account for %@.",
            // Issue #81: an encrypted account's answer.
            "Task added.",
            // Issue #60: the question which Inbox is meant, and why nothing was added.
            "Which Inbox should the task go to?", "The account open in Dayline", "No task was added.",
            // Issue #60: the server could not confirm the Inbox yet.
            "The task is waiting on this device until Dayline can check the Inbox.",
            "The task needs a destination. Set Default for New Tasks in Combined Lists, or pick a project.",
        ] {
            #expect(keys.contains(key), "\(key) is used by the intent")
        }
        for key in keys {
            let values = try #require(catalog[key], "\(key) is in QuickAdd.xcstrings")
            #expect(values.count == 16, "\(key) is translated")
        }
    }

    /// The names come from the open session's accounts. The app connects them once, at launch,
    /// also when the system starts it only for an intent (issue #60).
    @Test("The app gives Add Task the names of the signed-in accounts")
    func accountNamesAreConnected() throws {
        let app = Self.code(Self.source("App/Shared/OpenTodoApp.swift"))
        let connected = try #require(app.range(of: "accounts.connect()"))
        let named = try #require(app.range(of: "QuickAddIntentBridge.shared.nameAccounts(of: session)"))
        let body = try #require(app.range(of: "var body: some Scene"))
        #expect(connected.upperBound < named.lowerBound && named.upperBound < body.lowerBound)
    }

    /// Issue #81: without it every intent refuses an encrypted account, also an unlocked one.
    @Test("The app connects the encrypted session to the intents at launch")
    func encryptedSessionIsConnected() throws {
        let app = Self.code(Self.source("App/Shared/OpenTodoApp.swift"))
        let connected = try #require(app.range(of: "accounts.connect()"))
        let followed = try #require(app.range(of: "QuickAddIntentBridge.shared.followEncryption(of: session)"))
        let body = try #require(app.range(of: "var body: some Scene"))
        #expect(connected.upperBound < followed.lowerBound && followed.upperBound < body.lowerBound)
    }

    /// Issues #60 and #81: account, project and task names never reach the log from the intents.
    @Test("The intents of Add Task and Complete Task log nothing")
    func intentsLogNothing() {
        for path in [
            "App/Shared/QuickAdd/Intents/QuickAddIntents.swift",
            "App/Shared/QuickAdd/Intents/QuickAddIntentBridge.swift",
            "App/Shared/Intents/TaskIntents.swift",
            "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Intents/EncryptedIntentSession.swift",
            "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Intents/TaskChoicePage.swift",
            "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Intents/IntentAccountName.swift",
            "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Intents/IntentCapture.swift",
            "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/AccountSession+IntentCapture.swift",
        ] {
            let code = Self.code(Self.source(path))
            #expect(!code.isEmpty, "\(path) is readable")
            for word in ["Logger", "os_log", "NSLog", "print(", "OSSignposter"] {
                #expect(!code.contains(word), "\(path) uses \(word)")
            }
        }
    }

    @Test("Every Siri phrase is translated and names the app, and the catalog holds exactly the provider's phrases")
    func phrases() throws {
        let catalog = try #require(Self.catalog("App/Shared/QuickAdd/Intents/AppShortcuts.xcstrings"))
        for (key, values) in catalog {
            for language in ["en", "de"] {
                let value = try #require(values[language], "\(key) has \(language) text")
                #expect(value.contains("${applicationName}"), "\(key) names the app in \(language)")
                #expect(value.contains("${task}") == key.contains("${task}"), "\(key) keeps ${task} in \(language)")
            }
        }
        // The phrases in the provider are the catalog's keys.
        let source = Self.source("App/Shared/QuickAdd/Intents/QuickAddIntents.swift")
        let regex = try NSRegularExpression(pattern: #""([^"]*\\\(\.applicationName\)[^"]*)""#)
        let phrases = regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        }
        #expect(phrases.count >= 8)
        for phrase in phrases {
            let key = phrase.replacingOccurrences(of: #"\(.applicationName)"#, with: "${applicationName}")
                .replacingOccurrences(of: #"\(\.$task)"#, with: "${task}")
            #expect(catalog[key] != nil, "\(key) is in AppShortcuts.xcstrings")
        }
        // And the catalog holds no phrase the provider no longer has.
        let keys = Set(phrases.map { $0.replacingOccurrences(of: #"\(.applicationName)"#, with: "${applicationName}") })
        for key in catalog.keys {
            #expect(keys.contains(key), "\(key) is a phrase of the provider")
        }
    }

    /// Siri and Shortcuts run intents on a locked device unless the intent says otherwise.
    @Test("Completing and reopening tasks needs an unlocked device; adding one says it does not")
    func authentication() throws {
        func policy(of intent: String, in path: String) throws -> Substring {
            let code = Self.code(Self.source(path))
            let start = try #require(code.range(of: "struct \(intent): "), "\(intent) is in \(path)")
            let body = code[start.upperBound...]
            let end = try #require(body.range(of: "func perform()"))
            return body[..<end.lowerBound]
        }
        for intent in ["CompleteTaskIntent", "ReopenTaskIntent"] {
            let declaration = try policy(of: intent, in: "App/Shared/Intents/TaskIntents.swift")
            #expect(declaration.contains("authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication"))
        }
        let add = try policy(of: "AddTaskIntent", in: "App/Shared/QuickAdd/Intents/QuickAddIntents.swift")
        #expect(add.contains("authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed"))
    }

    /// Issue #400 (owner decision 2026-12-12): a Spotlight result only ever opens its task.
    /// An App Shortcut is offered by the system in Spotlight and as a Siri suggestion, and a
    /// phrase with a task in it lists every task there as a result that runs the intent.
    /// So Complete Task is no App Shortcut, no phrase takes a task, and nothing donates.
    @Test("Complete Task is only a Shortcuts action: no App Shortcut, no task in a phrase, no donation (#400)")
    func completeTaskIsNotSuggested() throws {
        let provider = Self.source("App/Shared/QuickAdd/Intents/QuickAddIntents.swift")
        let providerCode = Self.code(provider)
        #expect(!providerCode.isEmpty)
        #expect(!providerCode.contains("CompleteTaskIntent"))
        #expect(!providerCode.contains("ReopenTaskIntent"))
        #expect(!providerCode.contains(#"\(\.$"#), "no phrase takes a parameter")
        let catalog = try #require(Self.catalog("App/Shared/QuickAdd/Intents/AppShortcuts.xcstrings"))
        for key in catalog.keys {
            #expect(!key.contains("${task}"), "\(key) names no task")
            #expect(!key.lowercased().contains("complete"), "\(key) completes nothing")
            #expect(!key.lowercased().contains("done"), "\(key) completes nothing")
        }
        // Nothing in the app or its extensions donates an intent, makes one predictable for
        // Siri suggestions, or indexes tasks as entities that run an intent.
        let forbidden = [
            "IntentDonationManager", "donate(", "INInteraction", "PredictableIntent", "RelevantIntent",
            "IndexedEntity", "updateAppShortcutParameters", "associateAppEntity",
        ]
        let files = Self.swiftFiles(in: ["App", "Extensions", "Watch"])
        #expect(files.count > 50)
        for file in files {
            let code = Self.code(Self.source(file))
            for word in forbidden {
                #expect(!code.contains(word), "\(file) uses \(word)")
            }
        }
        // The Reopen button's intent is not an action of its own in the Shortcuts app.
        let intents = Self.source("App/Shared/Intents/TaskIntents.swift")
        let reopen = try #require(intents.range(of: "struct ReopenTaskIntent"))
        let body = intents[reopen.upperBound...].prefix(600)
        #expect(body.contains("static let isDiscoverable = false"))
    }

    /// Issue #400: Spotlight holds a live account's tasks only. The app passes the
    /// repository to the Spotlight index only for a live session, and a Spotlight result
    /// only asks a window to open the task.
    @Test("Fixture data is never given to the Spotlight index, and a Spotlight result only opens (#400)")
    func spotlightOnlyOpensLiveTasks() {
        let accounts = Self.code(Self.source("App/Shared/SignIn/AppAccounts.swift"))
        #expect(accounts.contains("AppIntentBridge.shared.follow(mode.indexesSpotlight ? session?.repository : nil, owner: RouteOwner(self))"))
        #expect(accounts.components(separatedBy: "AppIntentBridge.shared.follow(").count == 2)
        let spotlight = Self.code(Self.source("App/Shared/Intents/TaskSpotlight.swift"))
        // For the owner the index recorded (issue #54), and taken only by a window of it.
        #expect(spotlight.contains("AppIntentBridge.shared.request(.task(ref.value), owner: ref.owner)"))
        #expect(spotlight.contains("AppIntentBridge.shared.takeOpenRequest(for: owner)"))
        #expect(!spotlight.contains("CompleteTask"))
        #expect(!spotlight.contains("perform("))
    }

    /// `source` without its `//` comments.
    private static func code(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            guard let comment = line.range(of: "//") else { return line }
            return line[..<comment.lowerBound]
        }.joined(separator: "\n")
    }

    /// The Swift files under `folders`, as paths from the repository root.
    private static func swiftFiles(in folders: [String]) -> [String] {
        var result: [String] = []
        for folder in folders {
            let base = root.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in files where url.pathExtension == "swift" {
                result.append(folder + String(url.path.dropFirst(base.path.count)))
            }
        }
        return result.sorted()
    }
}
