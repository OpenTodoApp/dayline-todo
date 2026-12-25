import Foundation
import OpenTodoDesignSystem
import Testing
@testable import OpenTodoFeatures

/// The app's `Settings` String Catalog (App/Shared/Settings/Settings.xcstrings, WP-42),
/// read from the repository: every string has English and German text, and every key
/// the Settings model names is in it.
@Suite("Settings strings")
struct SettingsStringsTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Settings/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Settings/Settings.xcstrings")
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }()

    @Test("Every string has English and German text")
    func everyStringIsTranslated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Settings/Settings.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("Clear names an icon style and a separate action in Settings")
    func clearSidebarStyle() throws {
        let catalog = try #require(Self.catalog)
        let style = try #require(catalog["SidebarStyle.clear"])
        let action = try #require(catalog["Clear"])
        #expect(style["en"] == "Clear")
        #expect(action["en"] == "Clear")
        let languages = [
            "ar", "de", "es", "fr", "hi", "it", "ja", "ko", "nl", "pl", "pt-BR", "ru", "tr", "zh-Hans", "zh-Hant",
        ]
        for language in languages {
            let label = try #require(style[language])
            let verb = try #require(action[language])
            #expect(label != verb, "\(language) uses the clear action for the sidebar style")
        }
    }

    @Test("Every page title, accent name and shown reason is in the catalog")
    func modelKeysExist() throws {
        let catalog = try #require(Self.catalog)
        var keys = SettingsPage.allCases.map(\.titleKey) + AccentColorChoice.allCases.map(\.nameKey)
        keys += UnavailableSetting.allCases.map(\.titleKey)
        for platform in [SettingsPlatform.iPhone, .mac] {
            keys += UnavailableSetting.allCases.filter { $0.presentation(on: platform) == .disabled }.map(\.reasonKey)
        }
        for key in keys {
            #expect(catalog[key]?["en"] == key, "\(key) is in the catalog")
            #expect(catalog[key]?["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("Every reason a Quick Entry shortcut is refused is in the catalog (issue #309)")
    func quickEntryShortcutProblems() throws {
        let catalog = try #require(Self.catalog)
        for problem in GlobalShortcutProblem.all {
            #expect(catalog[problem.messageKey]?["en"] == problem.messageKey, "\(problem.messageKey) is in the catalog")
            #expect(catalog[problem.messageKey]?["de"]?.isEmpty == false, "\(problem.messageKey) has German text")
        }
        #expect(catalog["Keyboard shortcut: %@"]?["de"] == "Tastaturkurzbefehl: %@")
    }

    @Test("The switch for the Undo button and what still undoes without it (issue #135)")
    func undoButtonSwitch() throws {
        let catalog = try #require(Self.catalog)
        let switchTitle = "Show Undo button"
        let footers = [
            "When it's off, you can still undo by shaking your device or pressing ⌘Z on a keyboard.",
            "When it's off, you can still undo with ⌘Z or in the Edit menu.",
        ]
        #expect(catalog[switchTitle]?["de"] == "Taste „Widerrufen“ zeigen", "It names the button as it is labelled")
        for key in [switchTitle] + footers {
            let values = try #require(catalog[key], "\(key) is in the catalog")
            #expect(values["en"] == key)
            #expect(values.count == 16)
        }
        for footer in footers {
            for (language, text) in catalog[footer] ?? [:] {
                #expect(text.contains("⌘Z"), "\(language)")
            }
        }
    }

    @Test("German names of the accents and pages")
    func germanNames() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Iris"]?["de"] == "Iris")
        #expect(catalog["Appearance"]?["de"] == "Darstellung")
        #expect(catalog["Weekend"]?["de"] == "Wochenende")
        #expect(catalog["Settings"]?["de"] == "Einstellungen")
    }

    @Test("Complete subtasks with parent: the web app's English, and German that reads well")
    func completeSubtasksSwitch() throws {
        let catalog = try #require(Self.catalog)
        // English as upstream web/src/locales/en.json v1.15.0. The web app's German
        // "Unteraufgaben mit erledigen" reads awkwardly; the app says it the other way
        // round (design review S-4).
        #expect(catalog["Complete subtasks with parent"]?["en"] == "Complete subtasks with parent")
        #expect(catalog["Complete subtasks with parent"]?["de"] == "Mit Unteraufgaben erledigen")
        #expect(catalog["Tasks"]?["de"] == "Aufgaben")
    }

    @Test("Privacy: Open in Maps hands one place to Apple Maps, only on a tap, in English and German")
    func openInMapsPrivacy() throws {
        let catalog = try #require(Self.catalog)
        let sentence =
            "Only when you tap “Open in Maps” is that one place handed to Apple Maps. Address search still never uses Apple."
        #expect(catalog[sentence]?["en"] == sentence)
        #expect(catalog[sentence]?["de"]?.contains("„In Karten öffnen“") == true)
        #expect(catalog["Open in Maps"]?["de"] == "In Karten öffnen")
        #expect(catalog["Apple Maps"]?["de"] == "Apple Karten")
    }
}
