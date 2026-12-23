// Markdown parsing is the comment row's (SwiftUI, not on Linux or the Watch).
#if canImport(SwiftUI) && !os(watchOS)
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// A comment row is one VoiceOver element, so the links in its text are named actions of
/// the row (audit H-12), and VoiceOver reads the Markdown as text, not its marks.
@Suite("Comment links for VoiceOver")
struct CommentLinkTests {
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    @Test("Each link of a comment is found once, with its text and address")
    func links() {
        let body = "See [the docs](https://example.com/docs) and [**the** board](https://example.com/board)."
        let links = CommentMarkdown.links(in: body)
        #expect(links.map(\.text) == ["the docs", "the board"])
        #expect(links.map(\.url.absoluteString) == ["https://example.com/docs", "https://example.com/board"])
        #expect(Set(links.map(\.id)).count == 2)
        // The same address twice is two links: each is where it stands in the text.
        #expect(CommentMarkdown.links(in: "[a](https://example.com) [b](https://example.com)").count == 2)
        #expect(CommentMarkdown.links(in: "No links, *just* text").isEmpty)
        // A bare address is a link on screen too, named by itself.
        #expect(CommentMarkdown.links(in: "see https://example.com now").map(\.text) == ["https://example.com"])
    }

    @Test("Only web and mail addresses open from a comment; other links are text")
    func refusedLinks() {
        let body = "[a](javascript:alert) [b](zotero://x) <bear://x> [c](tel:100) [d](/relative) [e](mailto:a@example.com)"
        #expect(CommentMarkdown.links(in: body).map(\.url.absoluteString) == ["mailto:a@example.com"])
        #expect(CommentMarkdown.spokenText("[a](zotero://x) b") == "a b")
    }

    @Test("A link to an allowed app opens through the app, never by its address")
    func appLinks() throws {
        let settings = AppLinkSettings(entries: ["zotero", "obsidian:open"].compactMap(AppLinkEntry.init))
        let body = "[paper](zotero://select/items/ABC) [new](obsidian://new) [docs](https://example.com) <zotero://x>"
        let links = CommentMarkdown.links(in: CommentMarkdown.text(body, appLinks: settings))
        #expect(links.map(\.text) == ["paper", "docs"])
        let app = try #require(links.first)
        #expect(app.url.scheme != "zotero")
        #expect(AppLink(inAppURL: app.url) == AppLink("zotero://select/items/ABC"))
        #expect(app.actionName(locale: Self.english) == "Open Link: paper")
        // The Markdown parser encodes a hidden character; the address as written decides.
        let hidden = CommentMarkdown.text("[paper](zotero://a\u{202e}b)", appLinks: settings)
        #expect(CommentMarkdown.links(in: hidden).isEmpty)
    }

    @Test("The action names the link in English and German")
    func actionName() throws {
        let link = try #require(CommentMarkdown.links(in: "[the docs](https://example.com/docs)").first)
        #expect(link.actionName(locale: Self.english) == "Open Link: the docs")
        #expect(link.actionName(locale: Self.german) == "Link öffnen: the docs")
    }

    @Test("VoiceOver reads the Markdown as text")
    func spokenText() {
        #expect(CommentMarkdown.spokenText("Looks **good**, see [the docs](https://example.com)")
            == "Looks good, see the docs")
        #expect(CommentMarkdown.spokenText("Plain") == "Plain")
    }

    @Test("The row's label has the spoken text in place of the Markdown")
    func label() {
        let comment = CommentPresentationTests.comment(body: "Looks **good**, see [the docs](https://example.com)")
        let presentation = CommentPresentationTests.present(comment, isReply: true)
        let spoken = presentation.accessibilityLabel(readingBodyAs: CommentMarkdown.spokenText(presentation.body))
        #expect(spoken.hasPrefix("Reply, Team member, Today, "))
        #expect(spoken.hasSuffix(", Looks good, see the docs"))
        #expect(!spoken.contains("**") && !spoken.contains("https://"))
    }
}
#endif
