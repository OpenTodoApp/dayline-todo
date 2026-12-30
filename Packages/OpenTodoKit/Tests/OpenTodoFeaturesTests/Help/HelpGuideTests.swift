import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The help articles themselves (Help/Guide, docs/help/README.md): every language is
/// complete and shaped like English, links lead somewhere, and the labels and examples are the
/// app's own.
@Suite("Help guide")
struct HelpGuideTests {
    /// The repository root, from Tests/OpenTodoFeaturesTests/Help/ six levels up.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url
    }()

    private static let guide = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Help/Guide"

    @Test("Every listed article is bundled, and every file is listed", arguments: HelpLanguage.allCases)
    func complete(_ language: HelpLanguage) throws {
        let library = try HelpLibrary.bundled(language)
        let ids = library.articles.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(library.sections.allSatisfy { !$0.articles.isEmpty && $0.title != $0.id })
        #expect(library.articles.allSatisfy { !$0.devices.isEmpty && !$0.keywords.isEmpty })
        #expect(Set(library.articles.map(\.title)).count == ids.count)
        let files = try FileManager.default.contentsOfDirectory(
            atPath: Self.root.appendingPathComponent("\(Self.guide)/\(language.rawValue)").path)
        #expect(Set(files) == Set(ids.map { "\($0).md" }))
    }

    @Test("Every language has the structure, links and devices of English", arguments: HelpLanguage.allCases)
    func parallel(_ language: HelpLanguage) throws {
        let (english, other) = (try HelpLibrary.bundled(.english), try HelpLibrary.bundled(language))
        #expect(english.sections.map(\.id) == other.sections.map(\.id))
        #expect(english.articles.map(\.id) == other.articles.map(\.id))
        for (left, right) in zip(english.articles, other.articles) {
            let context = "\(language.rawValue)/\(left.id)"
            #expect(left.blocks.map(Self.shape) == right.blocks.map(Self.shape), "\(context)")
            #expect(Self.links(in: left).sorted() == Self.links(in: right).sorted(), "\(context)")
            #expect(left.symbol == right.symbol && left.devices == right.devices, "\(context)")
        }
    }

    @Test("Every language but English is translated, keys and shortcuts kept", arguments: HelpLanguage.allCases)
    func translated(_ language: HelpLanguage) throws {
        guard language != .english else { return }
        let (english, other) = (try HelpLibrary.bundled(.english), try HelpLibrary.bundled(language))
        for (left, right) in zip(english.articles, other.articles) {
            #expect(left.title != right.title, "\(language.rawValue)/\(left.id)")
            #expect(left.summary != right.summary, "\(language.rawValue)/\(left.id)")
            // The same key combinations, whatever a language calls a key such as Space.
            let modifiers = { (article: HelpArticle) in
                article.blocks.flatMap(\.texts).flatMap { Self.matches(#"`([⌃⌥⇧⌘]+)[^`]*`"#, in: $0) }.sorted()
            }
            #expect(modifiers(left) == modifiers(right), "\(language.rawValue)/\(left.id)")
        }
    }

    @Test("Links lead to an article or a known site", arguments: HelpLanguage.allCases)
    func links(_ language: HelpLanguage) throws {
        let library = try HelpLibrary.bundled(language)
        for article in library.articles {
            for link in Self.links(in: article) {
                let url = try #require(URL(string: link), "\(article.id): \(link)")
                if url.scheme == nil {
                    let target = library.article(linkedBy: url)
                    #expect(target != nil && target?.id != article.id, "\(article.id): \(link)")
                } else {
                    #expect(url.scheme == "https", "\(article.id): \(link)")
                    #expect(["dayline-todo.app", "open-todo.app"].contains(url.host ?? ""), "\(article.id): \(link)")
                }
            }
        }
    }

    @Test("docs/help/README.md links every article with its title")
    func index() throws {
        let readme = try String(contentsOf: Self.root.appendingPathComponent("docs/help/README.md"), encoding: .utf8)
        let (english, german) = (try HelpLibrary.bundled(.english), try HelpLibrary.bundled(.german))
        var position = readme.startIndex
        for (left, right) in zip(english.articles, german.articles) {
            let row = "| [\(left.title)](../../\(Self.guide)/en/\(left.id).md)"
                + " | [\(right.title)](../../\(Self.guide)/de/\(right.id).md) |"
            let range = readme.range(of: row, range: position..<readme.endIndex)
            #expect(range != nil, "Missing or out of order: \(row)")
            position = range?.upperBound ?? position
        }
        #expect(readme.components(separatedBy: "\(Self.guide)/en/").count - 1 == english.articles.count)
        #expect(readme.components(separatedBy: "\(Self.guide)/de/").count - 1 == german.articles.count)
    }

    @Test("Bold text is a label the app really shows", arguments: HelpLanguage.allCases)
    func labels(_ language: HelpLanguage) throws {
        let shown = try Self.catalogTexts(language)
        #expect(shown.count > 500)
        for article in try HelpLibrary.bundled(language).articles {
            for text in [article.summary] + article.blocks.flatMap(\.texts) {
                let unknown = Self.matches(#"\*\*([^*]+)\*\*"#, in: text)
                    .filter { !shown.contains(Self.normalized($0)) }
                #expect(unknown.isEmpty, "\(language.rawValue)/\(article.id)")
            }
        }
    }

    @Test("Emphasis and code are closed", arguments: HelpLanguage.allCases)
    func balanced(_ language: HelpLanguage) throws {
        for article in try HelpLibrary.bundled(language).articles {
            for text in [article.title, article.summary] + article.blocks.flatMap(\.texts) {
                #expect(text.count { $0 == "*" } % 2 == 0, "\(article.id): \(text)")
                #expect(text.count { $0 == "`" } % 2 == 0, "\(article.id): \(text)")
            }
        }
    }

    @Test("Articles describe the installed app, not Dayline 1.0 or 1.1", arguments: HelpLanguage.allCases)
    func installedVersion(_ language: HelpLanguage) throws {
        for article in try HelpLibrary.bundled(language).articles {
            for text in [article.title, article.summary] + article.blocks.flatMap(\.texts) {
                let versions = Self.matches(#"(?<![0-9.])(1\.[01])(?![0-9]|\.[0-9])"#, in: text)
                #expect(versions.isEmpty, "\(language.rawValue)/\(article.id): \(text)")
            }
        }
    }

    @Test("The Quick Add examples are recognised as the article says", arguments: HelpLanguage.allCases)
    func quickAddExamples(_ language: HelpLanguage) async throws {
        let names = Self.quickAddProjects[language] ?? []
        #expect(names.count == 3, "\(language.rawValue) needs project names for its Quick Add examples")
        let projects = [
            Project(id: "home", name: names[0]), Project(id: "garden", name: names[1], parentID: "home"),
            Project(id: "other", name: names[2]),
        ]
        let parser = LocalQuickAddParser(projects: { projects })
        let article = try #require(try HelpLibrary.bundled(language).article("quick-add"))
        let table = try #require(
            article.blocks.lazy.compactMap { if case let .shortcuts(rows) = $0 { rows } else { nil } }.first)
        let kinds = ["due", "time", "priority", "project", "project", "recurrence"]
        #expect(table.count == kinds.count)
        for (row, kind) in zip(table, kinds) {
            let typed = row.keys.trimmingCharacters(in: ["`"])
            let tokens = try await parser.parse("Test \(typed)")?.tokens ?? []
            let found = tokens.contains { token in
                switch token.value {
                case let .due(due): kind == "due" || kind == "time" && due.time != nil
                case .deadline: kind == "deadline"
                case .priority: kind == "priority"
                case .project: kind == "project"
                case .recurrence: kind == "recurrence"
                case .label: kind == "label"
                }
            }
            #expect(found, "\(language.rawValue): \(typed)")
        }
    }

    /// The projects the Quick Add table of each language names: home, a garden inside it, and
    /// another one.
    private static let quickAddProjects: [HelpLanguage: [String]] = [
        .english: ["Home", "Garden", "Garden Club"], .german: ["Zuhause", "Garten", "Balkon"],
        .simplifiedChinese: ["家", "花园", "园艺俱乐部"],
        .spanish: ["Casa", "Jardín", "Club de jardinería"],
        .french: ["Maison", "Jardin", "Club de jardinage"],
        .italian: ["Casa", "Giardino", "Club di giardinaggio"],
        .brazilianPortuguese: ["Casa", "Jardim", "Clube de jardinagem"],
        .japanese: ["自宅", "庭", "ガーデニングクラブ"],
        .korean: ["집", "정원", "원예 클럽"],
        .traditionalChinese: ["家", "花園", "園藝俱樂部"],
        .arabic: ["المنزل", "الحديقة", "نادي البستنة"],
        .hindi: ["घर", "बगीचा", "बागवानी क्लब"],
        .russian: ["Дом", "Сад", "Садовый клуб"],
        .turkish: ["Ev", "Bahçe", "Bahçe Kulübü"],
        .dutch: ["Thuis", "Tuin", "Tuinclub"],
        .polish: ["Dom", "Ogród", "Klub ogrodniczy"],
    ]

    @Test("The other examples of phrases to type are recognised")
    func otherExamples() async throws {
        let parser = LocalQuickAddParser()
        // Quick Add reads English and German only, so the other languages show English phrases.
        let examples: [(HelpLanguage, String, [String])] = [
            (HelpLanguage.english, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.german, "repeating-tasks", ["jeden Werktag", "alle 2 Wochen am Montag"]),
            (.english, "first-steps", ["Call the plumber tomorrow at 9"]),
            (.german, "first-steps", ["Klempner anrufen morgen um 9"]),
            (.english, "quick-add", ["morgen um 9", "Water the plants every monday p3 #Garden"]),
            (.german, "quick-add", ["tomorrow at 9", "Blumen gießen jeden Montag p3 #Balkon"]),
            (.simplifiedChinese, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.simplifiedChinese, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.simplifiedChinese, "quick-add", ["morgen um 9", "浇花 every monday p3 #花园"]),
            (.spanish, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.spanish, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.spanish, "quick-add", ["morgen um 9", "Regar las plantas every monday p3 #Jardín"]),
            (.french, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.french, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.french, "quick-add", ["morgen um 9", "Arroser les plantes every monday p3 #Jardin"]),
            (.italian, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.italian, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.italian, "quick-add", ["morgen um 9", "Annaffiare le piante every monday p3 #Giardino"]),
            (.brazilianPortuguese, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.brazilianPortuguese, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.brazilianPortuguese, "quick-add", ["morgen um 9", "Regar as plantas every monday p3 #Jardim"]),
            (.japanese, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.japanese, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.japanese, "quick-add", ["morgen um 9", "植物に水をやる every monday p3 #庭"]),
            (.korean, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.korean, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.korean, "quick-add", ["morgen um 9", "화분에 물 주기 every monday p3 #정원"]),
            (.traditionalChinese, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.traditionalChinese, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.traditionalChinese, "quick-add", ["morgen um 9", "澆花 every monday p3 #花園"]),
            (.arabic, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.arabic, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.arabic, "quick-add", ["morgen um 9", "سقي النباتات every monday p3 #الحديقة"]),
            (.hindi, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.hindi, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.hindi, "quick-add", ["morgen um 9", "पौधों को पानी देना every monday p3 #बगीचा"]),
            (.russian, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.russian, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.russian, "quick-add", ["morgen um 9", "Полить цветы every monday p3 #Сад"]),
            (.turkish, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.turkish, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.turkish, "quick-add", ["morgen um 9", "Bitkileri sula every monday p3 #Bahçe"]),
            (.dutch, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.dutch, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.dutch, "quick-add", ["morgen um 9", "Planten water geven every monday p3 #Tuin"]),
            (.polish, "repeating-tasks", ["every weekday", "every 2 weeks on monday"]),
            (.polish, "first-steps", ["Call the plumber tomorrow at 9", "tomorrow at 9"]),
            (.polish, "quick-add", ["morgen um 9", "Podlać kwiaty every monday p3 #Ogród"]),
        ]
        #expect(Set(examples.map(\.0)) == Set(HelpLanguage.allCases))
        for (language, id, examples) in examples {
            let article = try #require(try HelpLibrary.bundled(language).article(id))
            let texts = article.blocks.flatMap(\.texts).joined(separator: "\n")
            for example in examples {
                #expect(texts.contains("`\(example)`"), "\(language.rawValue)/\(id): \(example)")
                #expect(try await parser.parse("Test \(example)")?.tokens.isEmpty == false, "\(example)")
            }
        }
    }

    @Test("The app's help strings are complete")
    func interfaceStrings() throws {
        let file = Self.root.appendingPathComponent("App/Shared/Help/Help.xcstrings")
        let strings = try Self.strings(in: file)
        for (key, entry) in strings {
            for language in HelpLanguage.allCases {
                #expect(!Self.values(entry, language).isEmpty, "\(key) in \(language.rawValue)")
            }
        }
        // Every key the help views use, and no other.
        var used: Set<String> = []
        for folder in ["App/Shared/Help", "App/iOS/Help", "App/macOS/Help"] {
            let url = Self.root.appendingPathComponent(folder)
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) where name.hasSuffix(".swift") {
                let source = try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
                used.formUnion(Self.matches(#"Text\("([^"]+)", tableName: "Help"\)"#, in: source))
            }
        }
        #expect(used == Set(strings.keys))
    }

    // MARK: - Helpers

    private static func shape(_ block: HelpBlock) -> String {
        switch block {
        case .heading: "heading"
        case .paragraph: "paragraph"
        case let .bullets(items): "bullets \(items.count)"
        case let .steps(items): "steps \(items.count)"
        case let .shortcuts(rows): "table \(rows.count)"
        case let .callout(kind, _): "callout \(kind.rawValue)"
        }
    }

    private static func links(in article: HelpArticle) -> [String] {
        ([article.summary] + article.blocks.flatMap(\.texts)).flatMap { matches(#"\]\(([^)]*)\)"#, in: $0) }
    }

    /// The first group of every match of `pattern`.
    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// No-break spaces and typographic apostrophes count as plain ones.
    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "’", with: "'")
    }

    /// Every text in `language` of the app's, its extensions', the Watch's and the design
    /// system's String Catalogs.
    private static func catalogTexts(_ language: HelpLanguage) throws -> Set<String> {
        var texts: Set<String> = []
        for folder in ["App", "Extensions", "Watch", "Packages/OpenTodoKit/Sources"] {
            let files = FileManager.default.enumerator(
                at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "xcstrings" else { continue }
                for entry in try strings(in: file).values {
                    texts.formUnion(values(entry, language).map(normalized))
                }
            }
        }
        return texts
    }

    private static func strings(in file: URL) throws -> [String: [String: Any]] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        return try #require(json?["strings"] as? [String: [String: Any]], "\(file.path)")
    }

    private static func values(_ entry: [String: Any], _ language: HelpLanguage) -> [String] {
        let localizations = entry["localizations"] as? [String: [String: Any]]
        let unit = localizations?[language.rawValue]?["stringUnit"] as? [String: Any]
        return (unit?["value"] as? String).map { [$0] } ?? []
    }
}
