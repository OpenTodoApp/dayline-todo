import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoModel

/// The Repeat menu (issue #312): the web app's presets for a base day, which one a stored
/// rule is, and the localized wording of a rule from the `Repeat` String Catalog
/// (App/Shared/Repeat/Repeat.xcstrings), read from the repository.
@Suite("Repeat choices")
struct RepeatChoicesTests {
    /// `key → language → value`.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Repeat/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/Repeat/Repeat.xcstrings")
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

    /// Thursday 10 December 2026.
    let thursday = CalendarDay(year: 2026, month: 12, day: 10)

    private func words(_ rule: String, language: String, locale: String) throws -> String {
        let catalog = try #require(Self.catalog, "App/Shared/Repeat/Repeat.xcstrings is readable")
        let parsed = try #require(RepeatRule.parse(rule), "\(rule) is a rule")
        return RepeatWords(rule: parsed).text(locale: Locale(identifier: locale)) { key in
            catalog[key]?[language] ?? "missing: \(key)"
        }
    }

    @Test("The presets are the web app's, built from the base day")
    func presets() {
        let choices = RepeatChoices(stored: nil, base: thursday)
        #expect(choices.choices.map(\.preset) == RepeatPreset.allCases)
        #expect(choices.choices.map(\.rule.canonical) == [
            "every day", "every weekday", "every thursday", "every 10th", "every year",
        ])
        #expect(choices.current == nil)
        #expect(!choices.isCustom)
        #expect(choices.words == nil)
    }

    @Test("A stored rule marks its preset, or Custom… when no preset is it")
    func current() {
        #expect(RepeatChoices(stored: "every thursday", base: thursday).current == .weekly)
        #expect(RepeatChoices(stored: "Every  10th", base: thursday).current == .monthly)
        #expect(RepeatChoices(stored: "every weekday", base: thursday).current == .weekdays)
        let custom = RepeatChoices(stored: "every 2 weeks", base: thursday)
        #expect(custom.current == nil)
        #expect(custom.isCustom)
        // A rule this client cannot read is still a rule: Custom…, shown as stored.
        let unknown = RepeatChoices(stored: "every blue moon", base: thursday)
        #expect(unknown.isCustom)
        #expect(unknown.words == nil)
    }

    @Test(
        "Rules read in English",
        arguments: [
            ("every day", "Every day"),
            ("every 3 days", "Every 3 days"),
            ("every 6 months", "Every 6 months"),
            ("every weekday", "Every weekday"),
            ("every 2 weeks on saturday", "Every 2 weeks on Saturday"),
            ("every mon, wed, fri", "Every week on Monday, Wednesday and Friday"),
            ("every 15th", "Every month on day 15"),
            ("every last day", "Every month on the last day"),
            ("every 2nd weekday", "Every month on the second weekday"),
            ("every last friday", "Every month on the last Friday"),
            ("every 4th thursday of november", "Every year on the fourth Thursday of November"),
            ("every 3 days after completion", "Every 3 days after completion"),
            ("every week for 10 times", "Every week, 10 times"),
            ("every day for 1 time", "Every day, 1 time"),
        ])
    func english(rule: String, expected: String) throws {
        #expect(try words(rule, language: "en", locale: "en_US") == expected)
    }

    @Test(
        "Rules read in German",
        arguments: [
            ("every day", "Jeden Tag"),
            ("every 3 days", "Alle 3 Tage"),
            ("every weekday", "Jeden Werktag"),
            ("every 2 weeks on saturday", "Alle 2 Wochen am Samstag"),
            ("every mon, wed, fri", "Jede Woche am Montag, Mittwoch und Freitag"),
            ("every 15th", "Jeden Monat am 15."),
            ("every last weekday", "Jeden Monat am letzten Werktag"),
            ("every 2nd tuesday", "Jeden Monat am zweiten Dienstag"),
            ("every 4th thursday of november", "Jedes Jahr am vierten Donnerstag im November"),
            ("every 3 days after completion", "Alle 3 Tage nach Erledigung"),
            ("every week for 10 times", "Jede Woche, 10-mal"),
        ])
    func german(rule: String, expected: String) throws {
        #expect(try words(rule, language: "de", locale: "de_DE") == expected)
    }

    @Test("Annual rules put the ordinal weekday and month in local order")
    func ordinalWeekday() throws {
        let rule = "every 4th thursday of november"
        let portuguese = try words(rule, language: "pt-BR", locale: "pt_BR")
        #expect(portuguese == "Todo ano em novembro: quarta ocorrência de quinta-feira")
        #expect(try words(rule, language: "ja", locale: "ja_JP") == "毎年11月の第4木曜日")
        #expect(try words(rule, language: "ko", locale: "ko_KR") == "매년 11월 네 번째 목요일")
    }

    @Test("Monthly rules count occurrences of a weekday, including the last one")
    func monthlyOrdinalWeekday() throws {
        let rule = "every last friday"
        let portuguese = try words(rule, language: "pt-BR", locale: "pt_BR")
        #expect(portuguese == "Última ocorrência de sexta-feira de cada mês")
        #expect(try words(rule, language: "ja", locale: "ja_JP") == "毎月最終金曜日")
        #expect(try words(rule, language: "ko", locale: "ko_KR") == "매월 마지막 금요일")
    }

    @Test("An end date reads as a date in the language")
    func until() throws {
        let english = try words("every day until 2026-12-31", language: "en", locale: "en_US")
        let german = try words("every day until 2026-12-31", language: "de", locale: "de_DE")
        #expect(english.hasPrefix("Every day until "))
        #expect(english.contains("31") && english.contains("2026"))
        #expect(german.hasPrefix("Jeden Tag bis 31."))
        #expect(german.contains("2026"))
    }

    @Test("The presets' labels name the base day")
    func labels() throws {
        let catalog = try #require(Self.catalog)
        let labels = RepeatChoices(stored: nil, base: thursday).choices.map { choice in
            choice.words.text(locale: Locale(identifier: "en_US")) { catalog[$0]?["en"] ?? $0 }
        }
        #expect(labels.prefix(4) == ["Every day", "Every weekday", "Every week on Thursday", "Every month on day 10"])
        #expect(labels.last?.hasPrefix("Every year on ") == true)
        #expect(labels.last?.contains("10") == true)
    }

    // MARK: The catalog

    @Test("Every string has English and German text")
    func translated() throws {
        let catalog = try #require(Self.catalog)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
        }
    }

    @Test("The catalog holds exactly the keys the app uses")
    func sameKeys() throws {
        let catalog = try #require(Self.catalog)
        let keys = Set(RepeatStrings.localizationKeys)
        #expect(keys.count == RepeatStrings.localizationKeys.count, "No key is listed twice")
        #expect(Set(catalog.keys).subtracting(keys).isEmpty, "Unused: \(Set(catalog.keys).subtracting(keys))")
        #expect(keys.subtracting(catalog.keys).isEmpty, "Missing: \(keys.subtracting(catalog.keys))")
    }

    @Test("Placeholders match in both languages")
    func placeholders() throws {
        let catalog = try #require(Self.catalog)
        // `%@`, `%lld`, positional or not, in order of position.
        func placeholders(_ text: String) -> [String] {
            let pattern = try! NSRegularExpression(pattern: "%(?:([0-9])\\$)?(lld|@)")
            let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            return matches.enumerated().map { index, match -> (Int, String) in
                let position = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? index + 1
                return (position, Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? "")
            }
            .sorted { $0.0 < $1.0 }.map(\.1)
        }
        for (key, values) in catalog {
            #expect(placeholders(values["en"] ?? "") == placeholders(key), "\(key) in English")
            #expect(placeholders(values["de"] ?? "") == placeholders(key), "\(key) in German")
        }
    }
}
