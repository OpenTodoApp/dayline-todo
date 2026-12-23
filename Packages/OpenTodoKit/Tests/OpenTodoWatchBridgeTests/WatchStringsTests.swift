import Foundation
import Testing

/// The Watch app's String Catalog (Watch/Localizable.xcstrings), read from the repository:
/// every string has English and German text, plural forms included.
@Suite("Watch strings")
struct WatchStringsTests {
    /// `key → language → texts` (one text, or one per plural form).
    private static let catalog: [String: [String: [String]]]? = {
        // Tests/OpenTodoWatchBridgeTests/ → the repository root, four levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("Watch/Localizable.xcstrings")
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.mapValues { localization in
                if let unit = localization["stringUnit"] as? [String: Any] {
                    return [unit["value"] as? String ?? ""]
                }
                let plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]]
                return (plural ?? [:]).values.map { form in
                    (form["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
                }
            }
        }
    }()

    @Test("Every string has English and German text")
    func everyStringIsTranslated() throws {
        let catalog = try #require(Self.catalog, "Watch/Localizable.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            for language in ["en", "de"] {
                let texts = values[language] ?? []
                #expect(!texts.isEmpty && texts.allSatisfy { !$0.isEmpty }, "\(key) has \(language) text")
            }
        }
    }

    @Test("The states of issue #149 are in the catalog")
    func accountStates() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Signed out on iPhone"]?["de"] == ["Auf dem iPhone abgemeldet"])
        #expect(catalog["Sign in to OpenTodo on your iPhone to see Today here."] != nil)
        #expect(
            Set(catalog["%lld changes not sent"]?["de"] ?? []) == [
                "%lld Änderung nicht gesendet", "%lld Änderungen nicht gesendet",
            ])
        #expect(catalog["For an account that's no longer signed in on your iPhone."]?["de"]?.isEmpty == false)
    }

    @Test("A dictated task the Watch could not save says so, with what the user can do (audit 3)")
    func captureNotSaved() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Not saved"]?["de"] == ["Nicht gesichert"])
        #expect(catalog["Try Again"]?["de"] == ["Erneut versuchen"])
        #expect(catalog["Edit task"]?["de"] == ["Aufgabe bearbeiten"])
        #expect(catalog["Cancel"]?["de"] == ["Abbrechen"])
        let explanation =
            "Try again or edit this draft. Closing may lose it."
        #expect(catalog[explanation]?["en"] == [explanation])
        #expect(catalog[explanation]?["de"]?.first?.contains("Entwurf") == true)
    }

    @Test("A queued change waits to sync; only a failed one is not synced (design review E-2)")
    func pendingIsNotAFailure() throws {
        let catalog = try #require(Self.catalog)
        #expect(catalog["Waiting to sync"]?["de"] == ["Wartet auf Abgleich"])
        #expect(catalog["Not synced"]?["de"] == ["Nicht synchron"])
    }

    /// The languages Dayline ships (docs/localization.md).
    private static let languages: Set<String> = [
        "en", "de", "zh-Hans", "es", "fr", "it", "pt-BR", "ja", "ko", "zh-Hant", "ar", "hi", "ru", "tr", "nl", "pl",
    ]

    @Test("The lists next to Today and encrypted accounts have their own catalogs, in every language (#97, #81)")
    func lists() throws {
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 { root.deleteLastPathComponent() }
        for path in [
            "Watch/Lists/WatchLists.xcstrings", "App/iOS/WatchLink/WatchProjects.xcstrings",
            "Watch/Protected/WatchProtected.xcstrings",
        ] {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try #require(json["strings"] as? [String: [String: Any]])
            #expect(!strings.isEmpty)
            for (key, entry) in strings {
                let localizations = try #require(entry["localizations"] as? [String: Any])
                #expect(Set(localizations.keys) == Self.languages, "\(key) in \(path)")
            }
        }
    }
}
