import Foundation
import OpenTodoModel

/// A language Dayline Help is written in: a folder of `Help/Guide` and a title for each
/// section in its `contents.json`.
///
/// To add one, translate every article into a new folder named like the case, add the
/// section titles and the case. `HelpGuideTests` then checks it against English, and
/// ``HelpKeys`` needs the names of the keys in it.
public enum HelpLanguage: String, CaseIterable, Sendable {
    case english = "en"
    case german = "de"
    case simplifiedChinese = "zh-Hans"
    case spanish = "es"
    case french = "fr"
    case italian = "it"
    case brazilianPortuguese = "pt-BR"
    case japanese = "ja"
    case korean = "ko"
    case traditionalChinese = "zh-Hant"
    case arabic = "ar"
    case hindi = "hi"
    case russian = "ru"
    case turkish = "tr"
    case dutch = "nl"
    case polish = "pl"

    /// The language for an interface in `locale`, or English when Help isn't written in it.
    /// Chinese follows its script: zh-CN and zh-SG read Simplified, zh-TW, zh-HK and zh-MO
    /// Traditional Chinese.
    public init(locale: Locale) {
        let identifier = BundledLanguage.match(locale.language, in: Self.allCases.map(\.rawValue))
        self = identifier.flatMap { Self(rawValue: $0) } ?? .english
    }
}

/// A device an article is about.
public enum HelpDevice: String, Codable, CaseIterable, Sendable {
    case iPhone = "iphone"
    case mac
    case watch
}

/// One block of an article. Texts keep their inline Markdown: bold, italics, code and links.
public enum HelpBlock: Hashable, Sendable {
    case heading(String)
    case paragraph(String)
    case bullets([String])
    /// A numbered list, in order.
    case steps([String])
    /// A two-column table: what happens, and the keys or the gesture for it.
    case shortcuts([Shortcut])
    case callout(Callout, String)

    public struct Shortcut: Hashable, Sendable {
        public var action: String
        public var keys: String

        public init(action: String, keys: String) {
            self.action = action
            self.keys = keys
        }
    }

    /// GitHub's alerts: `> [!TIP]` and so on.
    public enum Callout: String, CaseIterable, Sendable {
        case tip = "TIP"
        case note = "NOTE"
        case important = "IMPORTANT"
    }

    /// The block's texts with their inline Markdown, in reading order.
    public var texts: [String] {
        switch self {
        case let .heading(text), let .paragraph(text), let .callout(_, text): [text]
        case let .bullets(items), let .steps(items): items
        case let .shortcuts(rows): rows.flatMap { [$0.action, $0.keys] }
        }
    }
}

/// One help article in one language.
public struct HelpArticle: Identifiable, Hashable, Sendable {
    /// The file name without its extension, the same in every language.
    public let id: String
    public let symbol: String
    public let devices: [HelpDevice]
    public let title: String
    /// The first paragraph.
    public let summary: String
    /// Words people search for that the text itself may not use.
    public let keywords: [String]
    /// What follows the summary.
    public let blocks: [HelpBlock]
}

/// Articles that belong together, in reading order.
public struct HelpSection: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let articles: [HelpArticle]
}
