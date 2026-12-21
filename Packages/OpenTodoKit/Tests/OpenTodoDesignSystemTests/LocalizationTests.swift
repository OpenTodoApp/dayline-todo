import Foundation
import Testing
@testable import OpenTodoDesignSystem

/// Every design-system string has matching translations in the source and bundled catalogs.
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

    static let languages = Set(catalog.values.values.flatMap { $0.keys })

    @Test("Every key is available in every catalog language")
    func everyKeyTranslated() {
        #expect(Self.languages.isSuperset(of: ["en", "de", "zh-Hans"]))
        for key in DesignString.allCases {
            let entry = Self.catalog.values[key.rawValue]
            #expect(entry?["en"] == key.defaultValue, "English for \(key)")
            for language in Self.languages {
                let text = entry?[language]
                #expect(text?.isEmpty == false, "\(language): \(key)")
                #expect(Localizer.format(for: key, language: language) == text, "\(language): \(key)")
            }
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

    @Test("Translations preserve each placeholder's position and type")
    func placeholdersMatch() {
        for key in DesignString.allCases {
            let expected = Self.placeholders(in: key.defaultValue)
            for (language, text) in Self.catalog.values[key.rawValue] ?? [:] {
                #expect(expected == Self.placeholders(in: text), "\(language): \(key)")
            }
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
            for language in Self.languages {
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
    }

    @Test("A remembered text is the bundle's text, for every key and language (issue #414)")
    func rememberedTextsMatchTheBundle() {
        let languages = Self.languages.map(Optional.some) + ["qaa", nil]
        for language in languages {
            for key in DesignString.allCases {
                let fresh = Localizer.lookUp(key, language: language)
                #expect(Localizer.format(for: key, language: language) == fresh, "\(language ?? "nil"): \(key)")
                #expect(Localizer.format(for: key, language: language) == fresh, "asked again")
            }
        }
        // One entry per key and language, however often a row asks.
        #expect(Localizer.rememberedFormatCount <= DesignString.allCases.count * languages.count)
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
    }

    @Test("Chinese script overrides the region, which otherwise selects the catalog")
    func chineseScripts() {
        for identifier in ["zh_TW", "zh_HK", "zh-Hant_CN"] {
            #expect(Localizer(locale: Locale(identifier: identifier))(.undoSkip) == "還原略過")
        }
        for identifier in ["zh_CN", "zh-Hans_TW"] {
            #expect(Localizer(locale: Locale(identifier: identifier))(.undoSkip) == "撤销跳过")
        }
    }

    @Test("Arabic and Hindi load localized task actions")
    func arabicAndHindiCatalogs() {
        #expect(Localizer(locale: Locale(identifier: "ar_EG"))(.complete) == "إكمال")
        #expect(Localizer(locale: Locale(identifier: "hi_IN"))(.complete) == "पूरा करें")
    }

    @Test("Brazilian Portuguese uses its regional catalog")
    func brazilianPortugueseCatalog() {
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "pt_BR")) == "pt-BR")
        #expect(Localizer.catalogLanguage(for: Locale(identifier: "pt_PT")) == "pt")
        #expect(Localizer(locale: Locale(identifier: "pt_BR"))(.complete) == "Concluir")
    }

    @Test("Japanese and Korean locales load the task action from the bundled catalog")
    func japaneseAndKoreanCatalogs() {
        #expect(Localizer(locale: Locale(identifier: "ja_JP"))(.complete) == "完了にする")
        #expect(Localizer(locale: Locale(identifier: "ko_KR"))(.complete) == "완료하기")
    }

    @Test("Regional locales load the task action from their language catalog")
    func regionalTaskActions() {
        #expect(Localizer(locale: Locale(identifier: "ru_RU"))(.complete) == "Выполнить")
        #expect(Localizer(locale: Locale(identifier: "tr_TR"))(.complete) == "Tamamla")
        #expect(Localizer(locale: Locale(identifier: "nl_BE"))(.complete) == "Voltooi")
        #expect(Localizer(locale: Locale(identifier: "pl_PL"))(.complete) == "Ukończ")
    }

    @Test("An unsupported language falls back to a supported one")
    func unsupportedLanguageFallsBack() {
        let fallback = Localizer(locale: Locale(identifier: "qaa"))(.complete)
        #expect(Self.catalog.values[DesignString.complete.rawValue]?.values.contains(fallback) == true)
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
