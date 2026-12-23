import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

/// A task's notes formatted for reading (issue #391).
@Suite("NotesMarkdown")
struct NotesMarkdownTests {
    typealias Block = NotesMarkdown.Block
    typealias Inline = NotesMarkdown.Inline
    typealias ListItem = NotesMarkdown.ListItem

    private func blocks(_ notes: String) -> [Block] { NotesMarkdown(notes).blocks }

    /// The runs of notes that are one paragraph.
    private func runs(_ notes: String) -> [Inline] {
        guard case .paragraph(let runs)? = blocks(notes).first, blocks(notes).count == 1 else { return [] }
        return runs
    }

    private let example = URL(string: "https://example.com/list")!

    // MARK: Blocks

    @Test("Empty notes and blank lines have no blocks")
    func empty() {
        #expect(NotesMarkdown("").isEmpty)
        #expect(NotesMarkdown(" \n\t\n").isEmpty)
    }

    @Test("Headings of every level, with and without closing marks")
    func headings() {
        #expect(blocks("# Shopping") == [.heading(level: 1, text: [Inline("Shopping")])])
        #expect(blocks("### Later ###") == [.heading(level: 3, text: [Inline("Later")])])
        #expect(blocks("###### Six") == [.heading(level: 6, text: [Inline("Six")])])
        #expect(blocks("## A **bold** word") == [
            .heading(level: 2, text: [Inline("A "), Inline("bold", style: .bold), Inline(" word")])
        ])
        // No space, or more than six marks: the user's own text.
        #expect(blocks("#hashtag") == [.paragraph([Inline("#hashtag")])])
        #expect(blocks("####### Seven") == [.paragraph([Inline("####### Seven")])])
        // C# stays C#.
        #expect(blocks("# Notes on C#") == [.heading(level: 1, text: [Inline("Notes on C#")])])
    }

    @Test("A paragraph keeps its line breaks; a blank line starts a new one")
    func paragraphs() {
        #expect(blocks("Picnic by the lake\nVisit the flea market\r\n\r\nBake bread") == [
            .paragraph([Inline("Picnic by the lake\nVisit the flea market")]),
            .paragraph([Inline("Bake bread")]),
        ])
        // Markdown's own line-break marks (two spaces, a backslash) are not shown.
        #expect(blocks("one  \ntwo\\\nthree") == [.paragraph([Inline("one\ntwo\nthree")])])
    }

    @Test("Bullet lists with each marker, nested by indentation")
    func bullets() {
        #expect(blocks("- milk\n* bread\n+ eggs") == [
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("milk")])),
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("bread")])),
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("eggs")])),
        ])
        #expect(blocks("- fruit\n  - apples\n    - red\n\t- tab") == [
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("fruit")])),
            .listItem(ListItem(marker: .bullet, depth: 1, text: [Inline("apples")])),
            .listItem(ListItem(marker: .bullet, depth: 2, text: [Inline("red")])),
            .listItem(ListItem(marker: .bullet, depth: 2, text: [Inline("tab")])),
        ])
        // An item's further lines belong to it.
        #expect(blocks("- first line\n  second line\n- next") == [
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("first line\nsecond line")])),
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("next")])),
        ])
        // Not lists: no space after the mark, a negative number, emphasis at a line's start.
        #expect(blocks("-5 degrees") == [.paragraph([Inline("-5 degrees")])])
        #expect(blocks("*really* good") == [.paragraph([Inline("really", style: .italic), Inline(" good")])])
    }

    @Test("Numbered lists keep their numbers")
    func numbers() {
        #expect(blocks("1. one\n2) two\n10. ten\n   1. nested") == [
            .listItem(ListItem(marker: .number(1), depth: 0, text: [Inline("one")])),
            .listItem(ListItem(marker: .number(2), depth: 0, text: [Inline("two")])),
            .listItem(ListItem(marker: .number(10), depth: 0, text: [Inline("ten")])),
            .listItem(ListItem(marker: .number(1), depth: 1, text: [Inline("nested")])),
        ])
        #expect(blocks("1.5 litres") == [.paragraph([Inline("1.5 litres")])])
        #expect(blocks("2026. A year") == [
            .listItem(ListItem(marker: .number(2026), depth: 0, text: [Inline("A year")]))
        ])
    }

    @Test("Checklists show an empty or a checked box")
    func checklists() {
        #expect(blocks("- [ ] open\n- [x] done\n* [X] also done\n- [] no box") == [
            .listItem(ListItem(marker: .checkbox(isChecked: false), depth: 0, text: [Inline("open")])),
            .listItem(ListItem(marker: .checkbox(isChecked: true), depth: 0, text: [Inline("done")])),
            .listItem(ListItem(marker: .checkbox(isChecked: true), depth: 0, text: [Inline("also done")])),
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("[] no box")])),
        ])
    }

    @Test("Quotes hold blocks, and quotes again")
    func quotes() {
        #expect(blocks("> said\n> again\n\nafter") == [
            .quote([.paragraph([Inline("said\nagain")])]),
            .paragraph([Inline("after")]),
        ])
        #expect(blocks("> # Title\n> - item\n>> deeper") == [
            .quote([
                .heading(level: 1, text: [Inline("Title")]),
                .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("item")])),
                .quote([.paragraph([Inline("deeper")])]),
            ])
        ])
    }

    @Test("Code blocks keep their text as written, marks and all")
    func codeBlocks() {
        #expect(blocks("```swift\nlet a = **1**\n  indented\n```\nafter") == [
            .code("let a = **1**\n  indented"),
            .paragraph([Inline("after")]),
        ])
        #expect(blocks("~~~\n# not a heading\n~~~") == [.code("# not a heading")])
        // A block the user never closed runs to the end.
        #expect(blocks("```\nopen") == [.code("open")])
    }

    @Test("Rules")
    func rules() {
        #expect(blocks("above\n\n---\n***\n_ _ _\nbelow") == [
            .paragraph([Inline("above")]), .rule, .rule, .rule, .paragraph([Inline("below")]),
        ])
        #expect(blocks("--") == [.paragraph([Inline("--")])])
    }

    // MARK: Inline

    @Test("Bold, italic, both, strikethrough and code")
    func emphasis() {
        #expect(runs("a **bold** b") == [Inline("a "), Inline("bold", style: .bold), Inline(" b")])
        #expect(runs("a __bold__ b") == [Inline("a "), Inline("bold", style: .bold), Inline(" b")])
        #expect(runs("an *italic* and _italic_") == [
            Inline("an "), Inline("italic", style: .italic), Inline(" and "), Inline("italic", style: .italic),
        ])
        #expect(runs("***both***") == [Inline("both", style: [.bold, .italic])])
        #expect(runs("**bold with *italic* inside**") == [
            Inline("bold with ", style: .bold), Inline("italic", style: [.bold, .italic]),
            Inline(" inside", style: .bold),
        ])
        #expect(runs("~~gone~~ kept") == [Inline("gone", style: .strikethrough), Inline(" kept")])
        #expect(runs("run `swift test` now") == [Inline("run "), Inline("swift test", style: .code), Inline(" now")])
        #expect(runs("``a ` b``") == [Inline("a ` b", style: .code)])
        // Marks inside code are text.
        #expect(runs("`**not bold**`") == [Inline("**not bold**", style: .code)])
    }

    @Test("Marks that are the user's own characters stay")
    func literalMarks() {
        #expect(runs("2 * 3 * 4") == [Inline("2 * 3 * 4")])
        #expect(runs("snake_case_name") == [Inline("snake_case_name")])
        #expect(runs("an *open mark") == [Inline("an *open mark")])
        #expect(runs("\\*not italic\\*") == [Inline("*not italic*")])
        #expect(runs("~ 5 min") == [Inline("~ 5 min")])
        #expect(runs("a ` lone tick") == [Inline("a ` lone tick")])
        #expect(runs("[brackets] stay") == [Inline("[brackets] stay")])
        #expect(runs("a < b and b > a") == [Inline("a < b and b > a")])
    }

    @Test("Links show their text and lead to their address")
    func links() {
        #expect(runs("see [the list](https://example.com/list) now") == [
            Inline("see "), Inline("the list", link: example), Inline(" now"),
        ])
        #expect(runs("[**bold** link](https://example.com/list \"Title\")") == [
            Inline("bold", style: .bold, link: example), Inline(" link", link: example),
        ])
        #expect(runs("<https://example.com/list>") == [Inline("https://example.com/list", link: example)])
        #expect(runs("write to [us](mailto:team@example.com)") == [
            Inline("write to "), Inline("us", link: URL(string: "mailto:team@example.com")!),
        ])
        // An image shows its description.
        #expect(runs("![a chart](https://example.com/list)") == [Inline("a chart", link: example)])
    }

    @Test("A mail address in angle brackets shows the recipient, not the scheme")
    func mailAutolink() {
        let mail = URL(string: "mailto:team@example.com")!
        #expect(runs("Write to <mailto:team@example.com>") == [
            Inline("Write to "), Inline("team@example.com", link: mail),
        ])
        // The scheme in capitals, and a subject: the recipient is shown, the whole address opens.
        let subject = URL(string: "MAILTO:team@example.com?subject=Trip")!
        #expect(runs("<MAILTO:team@example.com?subject=Trip>") == [Inline("team@example.com", link: subject)])
        // A link with a text of its own keeps that text.
        #expect(runs("[mailto:team@example.com](mailto:team@example.com)") == [
            Inline("mailto:team@example.com", link: mail)
        ])
    }

    @Test("The text of a link without one")
    func linkText() {
        #expect(NotesMarkdown.linkText("https://example.com/list") == "https://example.com/list")
        #expect(NotesMarkdown.linkText("mailto:team@example.com") == "team@example.com")
        #expect(NotesMarkdown.linkText(" mailto:team@example.com?subject=Hi&body=x ") == "team@example.com")
        // No recipient: the address as written.
        #expect(NotesMarkdown.linkText("mailto:?subject=Hi") == "mailto:?subject=Hi")
        #expect(NotesMarkdown.linkText("mailto:") == "mailto:")
    }

    @Test("A bare web address is a link, without the sentence's punctuation")
    func bareLinks() {
        #expect(runs("Read https://example.com/list.") == [
            Inline("Read "), Inline("https://example.com/list", link: example), Inline("."),
        ])
        #expect(runs("(see https://example.com/list)") == [
            Inline("(see "), Inline("https://example.com/list", link: example), Inline(")"),
        ])
        let wiki = URL(string: "https://example.com/wiki/Swift_(language)")!
        #expect(runs("https://example.com/wiki/Swift_(language)") == [
            Inline("https://example.com/wiki/Swift_(language)", link: wiki)
        ])
        // Inside a word it is not an address.
        #expect(runs("xhttps://example.com") == [Inline("xhttps://example.com")])
    }

    @Test(
        "Only http, https and mailto addresses become links",
        arguments: [
            "javascript:alert(1)", "file:///etc/passwd", "tel:+10000000000", "sms:+10000000000",
            "dayline://task/1", "x-apple-reminderkit://x", "data:text/html,hello", "ftp://example.com/file",
            "/relative/path", "example.com", "https://", "http:///path", "mailto:", "",
        ])
    func refusedLinks(target: String) {
        #expect(NotesMarkdown.linkURL(target) == nil)
        // The link's text stays, as plain text.
        let runs = runs("open [this](\(target)) please")
        #expect(NotesMarkdown.plainText(runs) == "open this please")
        #expect(runs.allSatisfy { $0.link == nil })
        let auto = self.runs("<\(target)>")
        #expect(auto.allSatisfy { $0.link == nil })
    }

    @Test("A link to another app is kept apart from the links that open")
    func appLinks() throws {
        let zotero = try #require(AppLink("zotero://select/items/ABC"))
        #expect(runs("see [the **paper**](zotero://select/items/ABC) now") == [
            Inline("see "), Inline("the ", appLink: zotero), Inline("paper", style: .bold, appLink: zotero),
            Inline(" now"),
        ])
        #expect(runs("![scan](zotero://select/items/ABC)") == [Inline("scan", appLink: zotero)])
        // Only a link someone wrote as one: an address on its own stays text.
        #expect(runs("zotero://select/items/ABC") == [Inline("zotero://select/items/ABC")])
        #expect(runs("<zotero://select/items/ABC>").allSatisfy { $0.appLink == nil })
        for address in ["javascript:alert(1)", "opentodo-app-link:x", "zotero://a\u{202e}b", "file:///tmp/x"] {
            #expect(runs("[this](\(address))").allSatisfy { $0.appLink == nil && $0.link == nil }, "\(address)")
        }
    }

    @Test("An address with a space is no address, and such a link stays as written")
    func addressWithSpace() {
        #expect(NotesMarkdown.linkURL("https://exa mple.com") == nil)
        #expect(NotesMarkdown.plainText(runs("[this](not a link)")) == "[this](not a link)")
        #expect(runs("[this](not a link)").allSatisfy { $0.link == nil })
    }

    @Test("Allowed addresses, whatever the case of the scheme")
    func allowedLinks() {
        #expect(NotesMarkdown.linkURL("https://example.com") != nil)
        #expect(NotesMarkdown.linkURL("HTTP://example.com/a?b=c#d") != nil)
        #expect(NotesMarkdown.linkURL("  https://example.com  ") != nil)
        #expect(NotesMarkdown.linkURL("mailto:team@example.com") != nil)
        #expect(NotesMarkdown.linkSchemes == ["http", "https", "mailto"])
    }

    // MARK: Whole notes

    @Test("A note with a heading, a list, a link and bold text")
    func wholeNote() {
        let notes = """
            # Trip

            Pack **today**:

            - passport
            - [ ] charger
            1. book [the hotel](https://example.com/list)

            > Don't forget the keys

            ```
            code
            ```
            """
        #expect(blocks(notes) == [
            .heading(level: 1, text: [Inline("Trip")]),
            .paragraph([Inline("Pack "), Inline("today", style: .bold), Inline(":")]),
            .listItem(ListItem(marker: .bullet, depth: 0, text: [Inline("passport")])),
            .listItem(ListItem(marker: .checkbox(isChecked: false), depth: 0, text: [Inline("charger")])),
            .listItem(
                ListItem(marker: .number(1), depth: 0, text: [Inline("book "), Inline("the hotel", link: example)])),
            .quote([.paragraph([Inline("Don't forget the keys")])]),
            .code("code"),
        ])
    }

    @Test("What it doesn't know stays as written")
    func unknownSyntax() {
        let table = "| a | b |\n|---|---|\n| 1 | 2 |"
        #expect(blocks(table) == [.paragraph([Inline(table)])])
        #expect(runs("a <br> b") == [Inline("a <br> b")])
        #expect(runs("[text][ref]") == [Inline("[text][ref]")])
    }

    @Test("Reading keeps every word of plain notes")
    func plainNotesKeepTheirWords() {
        let notes = "Call Robin about the keys\nBring: charger, cable (2 m), 3 * AA\nmail@example.com"
        #expect(blocks(notes) == [.paragraph([Inline(notes)])])
    }

    @Test("Deeply nested and very long notes are read without trouble")
    func limits() {
        let deep = String(repeating: ">", count: 200) + " deep"
        #expect(!NotesMarkdown(deep).isEmpty)
        let marks = String(repeating: "*a ", count: 5_000) + String(repeating: "[", count: 5_000)
        #expect(!NotesMarkdown(marks).isEmpty)
        let long = String(repeating: "**bold** and [link](https://example.com) \n", count: 1_500)
        #expect(NotesMarkdown(long).blocks.count == 1)
        // 64 KB of marks that open and never close: read once, not once per mark.
        for mark in ["*a ", "` ", "[", "<", "-h", "_a ", "~~a ", "![", "[a](", "**a *b "] {
            let notes = String(repeating: mark, count: 64_000 / mark.count)
            let clock = ContinuousClock()
            let elapsed = clock.measure { #expect(!NotesMarkdown(notes).isEmpty) }
            #expect(elapsed < .seconds(30), "\(mark): \(elapsed)")
        }
    }

    // MARK: Attributed text

    #if canImport(SwiftUI)
    @Test("The attributed text carries the words, the emphasis and only allowed links")
    func attributedText() {
        let runs = runs("a **bold** [link](https://example.com/list) and [bad](javascript:alert(1)) `code`")
        let text = NotesMarkdown.attributedText(runs)
        #expect(String(text.characters) == "a bold link and bad code")
        var links: [URL] = []
        var bold = ""
        var code = ""
        for run in text.runs {
            if let link = run.link { links.append(link) }
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true {
                bold += String(text[run.range].characters)
            }
            if run.inlinePresentationIntent?.contains(.code) == true { code += String(text[run.range].characters) }
        }
        #expect(links == [example])
        #expect(bold == "bold")
        #expect(code == "code")
    }

    @Test("A link to another app is text until its app is allowed, and never carries its address")
    func attributedAppLinks() throws {
        let runs = runs("[paper](zotero://select/items/ABC) and [note](obsidian://new?name=x)")
        #expect(NotesMarkdown.attributedText(runs).runs.allSatisfy { $0.link == nil })

        let settings = AppLinkSettings(entries: ["zotero", "obsidian:open"].compactMap(AppLinkEntry.init))
        let text = NotesMarkdown.attributedText(runs, appLinks: settings)
        #expect(String(text.characters) == "paper and note")
        let links = text.runs.compactMap { $0.link }
        #expect(links.count == 1)
        let link = try #require(links.first)
        #expect(link.scheme != "zotero")
        #expect(AppLink(inAppURL: link) == AppLink("zotero://select/items/ABC"))
    }

    @Test("Activating a link opens web pages directly, allowed apps through the app, and nothing else")
    func targets() throws {
        let settings = AppLinkSettings(entries: ["zotero"].compactMap(AppLinkEntry.init))
        let actions = AppLinkActions(settings: settings) { _ in }
        let zotero = try #require(AppLink("zotero://select/items/ABC"))
        let bear = try #require(AppLink("bear://x"))
        #expect(actions.target(of: example) == .system(example))
        #expect(actions.target(of: zotero.inAppURL) == .app(zotero))
        // Neither an app that is not on the list, nor any link that carries its real address.
        for url in [bear.inAppURL, zotero.url, URL(string: "tel:+10000000000")!, URL(string: "file:///tmp/x")!] {
            #expect(actions.target(of: url) == .nothing, "\(url)")
        }
        #expect(AppLinkActions.none.target(of: zotero.inAppURL) == .nothing, "Nothing is allowed by default")
    }
    #endif

    @Test("The placeholders of encrypted values, in English and German")
    func encryptedPlaceholders() {
        #expect(EncryptedValuePlaceholder.notes.text(locale: Locale(identifier: "en")) == "Encrypted note")
        #expect(EncryptedValuePlaceholder.title.text(locale: Locale(identifier: "en")) == "Encrypted title")
        #expect(EncryptedValuePlaceholder.notes.text(locale: Locale(identifier: "de")) == "Verschlüsselte Notiz")
        #expect(EncryptedValuePlaceholder.title.text(locale: Locale(identifier: "de")) == "Verschlüsselter Titel")
    }

    @Test("An encrypted title's placeholder has a title's colour, a note's the notes' colour")
    func encryptedPlaceholderProminence() {
        // As a task row shows "Encrypted title": in the label colour (issue #428).
        #expect(EncryptedValuePlaceholder.title.isProminent)
        #expect(!EncryptedValuePlaceholder.notes.isProminent)
    }
}
