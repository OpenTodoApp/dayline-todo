import Foundation

/// Picks the language of bundled content, such as Dayline Help or the onboarding demo, for
/// the interface language. Content exists in a few languages, named by identifiers such as
/// `de` or `zh-Hans`; anything else falls back to English.
public enum BundledLanguage {
    /// The first of `identifiers` that `language` reads, else `nil`.
    ///
    /// The language code has to match. An identifier with a script (`zh-Hans`) also needs that
    /// script, worked out from the region when the language names none: `zh-CN` reads
    /// `zh-Hans`, while `zh-TW`, `zh-HK` and `zh-Hant` don't. The region of an identifier
    /// is ignored, so all Portuguese locales use the Brazilian Portuguese content.
    public static func match(_ language: Locale.Language, in identifiers: some Sequence<String>) -> String? {
        guard let code = language.languageCode?.identifier.lowercased() else { return nil }
        let script = language.script?.identifier ?? Locale.Language(identifier: language.maximalIdentifier).script?
            .identifier
        return identifiers.first { identifier in
            let parts = identifier.split(separator: "-").map(String.init)
            guard parts.first?.lowercased() == code else { return false }
            guard let wanted = parts.dropFirst().first(where: { $0.count == 4 }) else { return true }
            return script?.caseInsensitiveCompare(wanted) == .orderedSame
        }
    }
}
