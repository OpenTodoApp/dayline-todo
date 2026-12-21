import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// The String Catalog is complete: every design-system string exists in English and
/// German, with matching placeholders, and the catalog has no leftovers.
@Suite("Localization")
struct LocalizationTests {
    /// The catalog as committed (read from the source tree, so this also works where
    /// the build compiles it into `.lproj` folders).
    static let catalog: SourceCatalog = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenTodoDesignSystemTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // OpenTodoKit
            .appendingPathComponent("Sources/OpenTodoDesignSystem/Resources/Localizable.xcstrings")
        return try! SourceCatalog(json: Data(contentsOf: url))
    }()

    @Test("Every key has an English and a German translation")
    func everyKeyTranslated() {
        for key in DesignString.allCases {
            let entry = Self.catalog.values[key.rawValue]
            #expect(entry?["en"] == key.defaultValue, "English for \(key)")
            let german = entry?["de"]
            #expect(german != nil && german?.isEmpty == false, "German for \(key)")
        }
    }

    @Test("The catalog has no keys the code doesn't use")
    func noStaleKeys() {
        let used = Set(DesignString.allCases.map(\.rawValue))
        #expect(Set(Self.catalog.values.keys).subtracting(used).isEmpty)
    }

    @Test("Every key contains a letter, so Xcode can derive a string symbol from it")
    func keysHaveLetters() {
        for key in DesignString.allCases {
            #expect(key.rawValue.contains { $0.isLetter }, "\(key)")
        }
    }

    @Test("English and German use the same placeholders")
    func placeholdersMatch() {
        for key in DesignString.allCases {
            let german = Self.catalog.values[key.rawValue]?["de"] ?? ""
            #expect(Self.placeholders(in: key.defaultValue) == Self.placeholders(in: german), "\(key)")
        }
    }

    @Test("Every translation is marked translated")
    func statesAreTranslated() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OpenTodoDesignSystem/Resources/Localizable.xcstrings")
        let file = try JSONDecoder().decode(SourceCatalog.File.self, from: Data(contentsOf: url))
        #expect(file.sourceLanguage == "en")
        for (key, entry) in file.strings {
            for language in ["en", "de"] {
                #expect(entry.localizations?[language]?.stringUnit?.state == "translated", "\(language): \(key)")
            }
        }
    }

    @Test("The localizer resolves German and English from the bundled catalog")
    func localizerResolvesBothLanguages() {
        let german = Localizer(locale: Locale(identifier: "de_DE"))
        let english = Localizer(locale: Locale(identifier: "en_US"))
        #expect(german(.complete) == "Erledigen")
        #expect(english(.complete) == "Complete")
        #expect(german(.overdueForDays, 3) == "Seit 3 Tagen überfällig")
        #expect(english(.overdueForDays, 3) == "Overdue for 3 days")
        for key in DesignString.allCases {
            #expect(Localizer.format(for: key, language: "de") == Self.catalog.values[key.rawValue]?["de"])
            #expect(Localizer.format(for: key, language: "en") == key.defaultValue)
        }
    }

    @Test("A remembered text is the bundle's text, for every key and language (issue #414)")
    func rememberedTextsMatchTheBundle() {
        for language in ["de", "en", "fr", nil] {
            for key in DesignString.allCases {
                let fresh = Localizer.lookUp(key, language: language)
                #expect(Localizer.format(for: key, language: language) == fresh, "\(language ?? "nil"): \(key)")
                #expect(Localizer.format(for: key, language: language) == fresh, "asked again")
            }
        }
        // One entry per key and language, however often a row asks.
        #expect(Localizer.rememberedFormatCount <= DesignString.allCases.count * 8)
    }

    @Test("Simplified Chinese resolves from its zh-Hans catalog language (issue #80)")
    func localizerResolvesSimplifiedChinese() {
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "zh-Hans_CN")) == "zh-Hans")
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "zh_CN")) == "zh-Hans")
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "zh-Hans_DE")) == "zh-Hans")
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "zh_TW")) == "zh-Hant")
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "de_DE")) == "de")
        let chinese = Localizer(locale: Locale(identifier: "zh-Hans_CN"))
        #expect(chinese(.complete) == "完成")
        #expect(chinese(.overdueForDays, 3) == "已逾期 3 天")
        for key in DesignString.allCases {
            let text = Self.catalog.values[key.rawValue]?["zh-Hans"]
            #expect(text?.isEmpty == false, "Simplified Chinese for \(key)")
            #expect(Localizer.format(for: key, language: "zh-Hans") == text)
            #expect(Self.placeholders(in: key.defaultValue) == Self.placeholders(in: text ?? ""), "\(key)")
        }
    }

    @Test("An unsupported language falls back to a supported one")
    func unsupportedLanguageFallsBack() {
        let french = Localizer(locale: Locale(identifier: "fr_FR"))(.complete)
        #expect(["Complete", "Erledigen"].contains(french))
    }

    /// The printf placeholders of a format string, in order of their position.
    static func placeholders(in format: String) -> [String] {
        var result: [String] = []
        var index = format.startIndex
        var sequential = 0
        while let percent = format[index...].firstIndex(of: "%") {
            var cursor = format.index(after: percent)
            var digits = ""
            while cursor < format.endIndex, format[cursor].isNumber {
                digits.append(format[cursor])
                cursor = format.index(after: cursor)
            }
            let position: Int
            if cursor < format.endIndex, format[cursor] == "$", let explicit = Int(digits) {
                position = explicit
                cursor = format.index(after: cursor)
            } else {
                sequential += 1
                position = sequential
            }
            var specifier = ""
            while cursor < format.endIndex {
                let character = format[cursor]
                specifier.append(character)
                cursor = format.index(after: cursor)
                if character.isLetter && character != "l" || character == "@" { break }
            }
            result.append("\(position):\(specifier)")
            index = cursor
        }
        return result.sorted()
    }
}
