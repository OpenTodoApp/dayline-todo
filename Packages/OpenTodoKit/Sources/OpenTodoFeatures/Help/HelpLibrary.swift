import Foundation

/// Dayline Help in one language: the Markdown files in `Help/Guide`, arranged by its
/// `contents.json`. Read from the app's own bundle, so it needs no connection.
public struct HelpLibrary: Sendable {
    public let sections: [HelpSection]

    public var articles: [HelpArticle] { sections.flatMap(\.articles) }

    public init(sections: [HelpSection]) {
        self.sections = sections
    }

    // MARK: - Reading

    /// The bundled help in `language`.
    public static func bundled(_ language: HelpLanguage) throws -> HelpLibrary {
        guard let folder = Bundle.module.url(forResource: "Guide", withExtension: nil) else {
            throw HelpFormatError.missingFile("Guide")
        }
        return try HelpLibrary(folder: folder, language: language)
    }

    init(folder: URL, language: HelpLanguage) throws {
        func read(_ path: String) throws -> Data {
            do {
                return try Data(contentsOf: folder.appendingPathComponent(path))
            } catch {
                throw HelpFormatError.missingFile(path)
            }
        }
        let contents = try JSONDecoder().decode(Contents.self, from: read("contents.json"))
        sections = try contents.sections.map { section in
            let articles = try section.articles.map { entry in
                let path = "\(language.rawValue)/\(entry.id).md"
                let document = try HelpMarkdown.parse(String(decoding: read(path), as: UTF8.self))
                return HelpArticle(
                    id: entry.id, symbol: entry.symbol, devices: entry.devices, title: document.title,
                    summary: document.summary, keywords: document.keywords, blocks: document.blocks)
            }
            return HelpSection(
                id: section.id, title: section.title[language.rawValue] ?? section.id, articles: articles)
        }
    }

    private struct Contents: Decodable {
        var sections: [Section]

        struct Section: Decodable {
            var id: String
            var title: [String: String]
            var articles: [Entry]
        }

        struct Entry: Decodable {
            var id: String
            var symbol: String
            var devices: [HelpDevice]
        }
    }

    // MARK: - Finding articles

    public func article(_ id: HelpArticle.ID) -> HelpArticle? {
        articles.first { $0.id == id }
    }

    /// The article after `id` in reading order.
    public func next(after id: HelpArticle.ID) -> HelpArticle? {
        let articles = articles
        guard let index = articles.firstIndex(where: { $0.id == id }), index + 1 < articles.count else { return nil }
        return articles[index + 1]
    }

    /// The article a link in a help text names (`sections.md`); `nil` for any other link.
    public func article(linkedBy url: URL) -> HelpArticle? {
        guard url.scheme == nil, url.pathExtension == "md" else { return nil }
        return article(url.deletingPathExtension().lastPathComponent)
    }

    public struct SearchResult: Identifiable, Hashable, Sendable {
        public let article: HelpArticle
        /// The text that matched, without Markdown; the summary when the title or a keyword did.
        public let excerpt: String
        public var id: HelpArticle.ID { article.id }
    }

    /// The articles that contain every word of `query`, also as parts of words and without
    /// regard to case, accents and "ß". Matches in the title come first, then keywords, the
    /// summary, headings and the text; equal matches stay in reading order.
    public func search(_ query: String) -> [SearchResult] {
        let words = Self.folded(query).split { $0.isWhitespace }.map(String.init)
        guard !words.isEmpty else { return [] }

        var found: [(score: Int, result: SearchResult)] = []
        for article in articles {
            let summary = HelpMarkdown.plain(article.summary)
            var fields: [(weight: Int, folded: String, excerpt: String)] = [
                (16, Self.folded(article.title), summary),
                (8, Self.folded(article.keywords.joined(separator: " ")), summary),
                (4, Self.folded(summary), summary),
            ]
            for block in article.blocks {
                var weight = 1
                if case .heading = block { weight = 2 }
                for text in block.texts.map(HelpMarkdown.plain) {
                    fields.append((weight, Self.folded(text), text))
                }
            }
            let matches = words.map { word in fields.filter { $0.folded.contains(word) } }
            guard matches.allSatisfy({ !$0.isEmpty }) else { continue }
            let score = matches.compactMap { $0.map(\.weight).max() }.reduce(0, +)
            // The field with the most of the words; the first of equal ones.
            var best = fields[0]
            var bestCount = 0
            for field in fields {
                let count = words.filter { field.folded.contains($0) }.count
                if count > bestCount { (best, bestCount) = (field, count) }
            }
            found.append((score, SearchResult(article: article, excerpt: best.excerpt)))
        }
        return found.enumerated()
            .sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }
            .map(\.element.result)
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
    }
}

/// Keys as VoiceOver should say them: "⇧⌘N" is "Shift Command N".
public enum HelpKeys {
    /// The keys, in the order of ``names``.
    static let symbols: [Character] = ["⌃", "⌥", "⇧", "⌘", "↩", "⌫", "↑", "↓", ",", "?"]

    /// The names of ``symbols`` as Apple's keyboards and VoiceOver call them in each language.
    static func names(in language: HelpLanguage) -> [String] {
        switch language {
        case .english:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "Up Arrow", "Down Arrow", "Comma",
             "Question Mark"]
        case .german:
            ["Control", "Option", "Umschalt", "Befehl", "Zeilenschalter", "Rückschritt", "Pfeil nach oben",
             "Pfeil nach unten", "Komma", "Fragezeichen"]
        case .simplifiedChinese:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "上箭头", "下箭头", "逗号", "问号"]
        case .spanish:
            ["Control", "Opción", "Mayúsculas", "Comando", "Retorno", "Eliminar", "Flecha arriba", "Flecha abajo",
             "Coma", "Signo de interrogación"]
        case .french:
            ["Contrôle", "Option", "Maj", "Commande", "Retour", "Supprimer", "Flèche vers le haut",
             "Flèche vers le bas", "Virgule", "Point d’interrogation"]
        case .italian:
            ["Control", "Opzione", "Maiuscole", "Comando", "A capo", "Elimina", "Freccia su", "Freccia giù",
             "Virgola", "Punto interrogativo"]
        case .brazilianPortuguese:
            ["Control", "Option", "Shift", "Command", "Return", "Apagar", "Seta para Cima", "Seta para Baixo",
             "Vírgula", "Ponto de Interrogação"]
        case .japanese:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "上矢印", "下矢印", "カンマ", "疑問符"]
        case .korean:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "위쪽 화살표", "아래쪽 화살표", "쉼표", "물음표"]
        case .traditionalChinese:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "向上鍵", "向下鍵", "逗號", "問號"]
        case .arabic:
            ["Control", "Option", "Shift", "Command", "Return", "Delete",
             "سهم لأعلى", "سهم لأسفل", "فاصلة", "علامة استفهام"]
        case .hindi:
            ["Control", "Option", "Shift", "Command", "Return", "Delete",
             "ऊपर तीर", "नीचे तीर", "अल्पविराम", "प्रश्नचिह्न"]
        case .russian:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "Стрелка вверх", "Стрелка вниз",
             "Запятая", "Вопросительный знак"]
        case .turkish:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "Yukarı Ok", "Aşağı Ok", "Virgül",
             "Soru İşareti"]
        case .dutch:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "Pijl omhoog", "Pijl omlaag", "Komma",
             "Vraagteken"]
        case .polish:
            ["Control", "Option", "Shift", "Command", "Return", "Delete", "Strzałka w górę", "Strzałka w dół",
             "Przecinek", "Znak zapytania"]
        }
    }

    /// `text` with the keys in its code spans spelled out and its Markdown removed; `nil` when
    /// it names no key that needs it.
    public static func spoken(_ text: String, in language: HelpLanguage) -> String? {
        let names = names(in: language)
        // Odd pieces are inside backticks.
        let pieces = text.split(separator: "`", omittingEmptySubsequences: false)
        var changed = false
        let spoken = pieces.enumerated().map { index, piece -> String in
            guard index % 2 == 1, piece.contains(where: { "⌃⌥⇧⌘↩⌫↑↓".contains($0) }) else { return String(piece) }
            changed = true
            return piece.map { character in
                guard let index = symbols.firstIndex(of: character) else { return String(character) }
                return " " + names[index] + " "
            }
            .joined().split(separator: " ").joined(separator: " ")
        }
        return changed ? HelpMarkdown.plain(spoken.joined()) : nil
    }
}
