import Foundation
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// The help inside the built app: the articles are in its bundle, and their inline Markdown
/// becomes text the views can show. What the articles say is checked by `HelpGuideTests`.
@MainActor
@Suite("Help in the app")
struct HelpTests {
    @Test(
        "Every language is bundled, and others read English",
        arguments: [
            ("en_GB", "first-steps"), ("de_DE", "first-steps"), ("zh_CN", "first-steps"), ("zh_TW", "first-steps"),
            ("ja_JP", "first-steps"), ("ko_KR", "first-steps"), ("ru_RU", "first-steps"), ("pt_BR", "first-steps"),
            ("it_IT", "first-steps"), ("fr_FR", "first-steps"), ("es_MX", "first-steps"), ("zh_HK", "first-steps"),
            ("ar_SA", "first-steps"), ("hi_IN", "first-steps"), ("tr_TR", "first-steps"),
            ("nl_NL", "first-steps"), ("pl_PL", "first-steps"), ("sv_SE", "first-steps"),
        ])
    func bundled(_ identifier: String, _ first: String) throws {
        let locale = Locale(identifier: identifier)
        let library = try #require(AppHelp.library(for: locale))
        #expect(library.articles.first?.id == first)
        let expected = try HelpLibrary.bundled(HelpLanguage(locale: locale))
        #expect(library.articles.map(\.title) == expected.articles.map(\.title))
    }

    @Test("Markdown becomes styled text, and links are underlined and keep their target")
    func inlineMarkdown() {
        let text = HelpText.attributed("Choose **New Task** (`⌘N`), see [Sections](sections.md).")
        #expect(String(text.characters) == "Choose New Task (⌘N), see Sections.")
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #expect(text.runs.contains { $0.inlinePresentationIntent == .code })
        let links = text.runs.filter { $0.link != nil }
        #expect(links.map(\.link) == [URL(string: "sections.md")])
        #expect(links.allSatisfy { $0.underlineStyle == .single })
    }

    @Test("No article shows raw Markdown", arguments: HelpLanguage.allCases)
    func noRawMarkdown(_ language: HelpLanguage) throws {
        for article in try HelpLibrary.bundled(language).articles {
            for source in [article.summary] + article.blocks.flatMap(\.texts) {
                let shown = String(HelpText.attributed(source).characters)
                #expect(!shown.contains("**") && !shown.contains("`") && !shown.contains("]("), "\(article.id)")
            }
        }
    }
}
