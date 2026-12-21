import Foundation
import Synchronization

/// Resolves ``DesignString`` keys from the module's String Catalog for a locale.
///
/// Why not `String(localized:bundle:)`: that API does not exist in Foundation on
/// Linux, and the text logic of this module is tested there too. This type does what
/// `String(localized:bundle: .module)` does, with the same catalog:
///
/// 1. When Xcode (or SwiftPM on macOS) has compiled the catalog, the bundle contains
///    an `.lproj` per language (`en`, `de`, `zh-Hans` …). The `.lproj` of the locale's
///    language (``catalogLanguage(for:)``) is used, so a SwiftUI `\.locale` override
///    (previews, snapshots) also switches the language.
/// 2. When the catalog was copied uncompiled (SwiftPM on Linux), the JSON is read
///    directly, with the same keys and values.
/// 3. Otherwise the bundle's own language choice applies (the app's language), and
///    a missing key falls back to the English text (``DesignString/defaultValue``).
///
/// Arguments are formatted with `locale`, so numbers follow the user's region.
///
/// A text is looked up in the bundle once per key and language and then remembered
/// (issue #414): every task row asks for several texts each time its `body` runs, and the
/// lookup finds the language's `.lproj` on disk and opens it as a bundle each time. The
/// bundle's texts and the app's own language cannot change while the app runs, so a
/// remembered text never goes stale.
struct Localizer: Sendable {
    var locale: Locale

    func callAsFunction(_ key: DesignString, _ arguments: any CVarArg...) -> String {
        let format = Self.format(for: key, language: Self.catalogLanguage(for: locale))
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: locale, arguments: arguments)
    }

    /// The catalog language (`.lproj` name) for `locale`: its language code, except for
    /// Chinese, whose catalog languages carry the script (`zh-Hans`, issue #80). A locale
    /// without a script, such as `zh_TW`, gets the script its region writes.
    static func catalogLanguage(for locale: Locale) -> String? {
        guard let code = locale.language.languageCode?.identifier else { return nil }
        guard code == "zh" else { return code }
        if let script = locale.language.script?.identifier { return "zh-\(script)" }
        switch locale.region?.identifier {
        case "TW", "HK", "MO": return "zh-Hant"
        default: return "zh-Hans"
        }
    }

    /// The unformatted text of `key` in `language` (a language code such as `de`).
    static func format(for key: DesignString, language: String?) -> String {
        let cacheKey = FormatKey(key: key, language: language)
        if let cached = formats.withLock({ $0[cacheKey] }) { return cached }
        // Outside the lock: two threads may both look it up, and both find the same text.
        let format = lookUp(key, language: language)
        formats.withLock { $0[cacheKey] = format }
        return format
    }

    /// How many texts are remembered (tests).
    static var rememberedFormatCount: Int { formats.withLock { $0.count } }

    private struct FormatKey: Hashable {
        let key: DesignString
        let language: String?
    }

    /// At most one entry per key and language the app showed.
    private static let formats = Mutex<[FormatKey: String]>([:])

    /// ``format(for:language:)`` from the bundle, not remembered.
    static func lookUp(_ key: DesignString, language: String?) -> String {
        let bundle = Bundle.module
        if let language {
            if let path = bundle.path(forResource: language, ofType: "lproj"),
               let localized = Bundle(path: path)
            {
                let value = localized.localizedString(forKey: key.rawValue, value: missing, table: nil)
                if value != missing { return value }
            }
            if let value = SourceCatalog.shared?.value(for: key.rawValue, language: language) {
                return value
            }
        }
        return bundle.localizedString(forKey: key.rawValue, value: key.defaultValue, table: nil)
    }

    private static let missing = "\u{1}missing\u{1}"
}

/// The String Catalog as JSON, for platforms where SwiftPM copies it uncompiled.
struct SourceCatalog: Sendable {
    /// `key → language → value`.
    let values: [String: [String: String]]

    static let shared: SourceCatalog? = {
        guard let url = Bundle.module.url(forResource: "Localizable", withExtension: "xcstrings"),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return try? SourceCatalog(json: data)
    }()

    init(json data: Data) throws {
        let file = try JSONDecoder().decode(File.self, from: data)
        values = file.strings.mapValues { entry in
            (entry.localizations ?? [:]).compactMapValues { $0.stringUnit?.value }
        }
    }

    func value(for key: String, language: String) -> String? {
        values[key]?[language]
    }

    struct File: Decodable {
        var sourceLanguage: String
        var strings: [String: Entry]
    }

    struct Entry: Decodable {
        var localizations: [String: Localization]?
    }

    struct Localization: Decodable {
        var stringUnit: StringUnit?
    }

    struct StringUnit: Decodable {
        var state: String
        var value: String
    }
}
