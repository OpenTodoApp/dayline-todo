import Foundation
import Testing
@testable import OpenTodoFeatures

/// How help files are read and searched.
@Suite("Help library")
struct HelpLibraryTests {
    @Test("Every supported block is read")
    func blocks() throws {
        let document = try HelpMarkdown.parse(
            """
            <!-- keywords: one, two words -->

            # A title

            The summary
            on two lines.

            ## A heading

            - First
              goes on
            - Second

            1. One
            2. Two

            | Action | Keys |
            | --- | --- |
            | **New Task** | `⌘N` |

            > [!TIP]
            > Read
            > this.

            `Code` starts this one.
            """)
        #expect(document.title == "A title")
        #expect(document.summary == "The summary on two lines.")
        #expect(document.keywords == ["one", "two words"])
        #expect(
            document.blocks == [
                .heading("A heading"), .bullets(["First goes on", "Second"]), .steps(["One", "Two"]),
                .shortcuts([.init(action: "**New Task**", keys: "`⌘N`")]), .callout(.tip, "Read this."),
                .paragraph("`Code` starts this one."),
            ])
    }

    @Test(
        "What the app can't show is refused",
        arguments: [
            "### Deep", "<b>HTML</b>", "![Image](a.png)", "```\ncode\n```", "> Plain quote", "> [!WARNING]\n> No",
            "| One |\n| --- |\n| a |", "| A | B |\n| a | b |\n| c | d |", "- Dash\n1. Number",
        ])
    func unsupported(_ markdown: String) {
        #expect(throws: HelpFormatError.self) { try HelpMarkdown.parse("# Title\n\nSummary.\n\n\(markdown)") }
    }

    @Test("A title and a summary are required")
    func required() {
        #expect(throws: HelpFormatError.missingTitle) { try HelpMarkdown.parse("Only text.") }
        #expect(throws: HelpFormatError.missingSummary) { try HelpMarkdown.parse("# Title\n\n## Heading") }
    }

    @Test(
        "The interface language decides, with its script; anything else is English",
        arguments: [
            ("de_AT", HelpLanguage.german), ("en_GB", .english), ("de", .german),
            ("zh_CN", .simplifiedChinese), ("zh-Hans", .simplifiedChinese), ("zh-Hans-SG", .simplifiedChinese),
            ("zh", .simplifiedChinese), ("zh_SG", .simplifiedChinese), ("sv_SE", .english),
            ("es_MX", .spanish),
            ("es-419", .spanish),
            ("es_ES", .spanish),
            ("fr_FR", .french),
            ("fr_CA", .french),
            ("fr-BE", .french),
            ("it_IT", .italian),
            ("it_CH", .italian),
            ("pt_BR", .brazilianPortuguese),
            ("pt_PT", .brazilianPortuguese),
            ("ja_JP", .japanese),
            ("ja", .japanese),
            ("ko_KR", .korean),
            ("ko", .korean),
            ("zh_TW", .traditionalChinese),
            ("zh-Hant", .traditionalChinese),
            ("zh-Hant-HK", .traditionalChinese),
            ("zh_HK", .traditionalChinese),
            ("zh_MO", .traditionalChinese),
            ("ar_SA", .arabic),
            ("ar_EG", .arabic),
            ("ar", .arabic),
            ("hi_IN", .hindi),
            ("hi", .hindi),
            ("ru_RU", .russian),
            ("ru_UA", .russian),
            ("ru", .russian),
            ("tr_TR", .turkish),
            ("tr_CY", .turkish),
            ("tr", .turkish),
            ("nl_NL", .dutch),
            ("nl_BE", .dutch),
            ("nl", .dutch),
            ("pl_PL", .polish),
            ("pl", .polish),
        ])
    func language(_ identifier: String, _ expected: HelpLanguage) {
        #expect(HelpLanguage(locale: Locale(identifier: identifier)) == expected)
    }

    @Test(
        "What people look for comes first",
        arguments: [
            (HelpLanguage.english, "sections", "sections"), (.english, "QUICK entry", "quick-entry"),
            (.english, "api token", "connect-server"), (.english, "recurring", "repeating-tasks"),
            (.english, "offline", "sync-and-offline"),
            (.german, "abschnitt", "sections"), (.german, "uberfallig", "plan-dates"),
            (.german, "grosse schrift", "accessibility"), (.german, "papierkorb", "complete-and-undo"),
            (.german, "tastatur", "mac-shortcuts"),
            (.simplifiedChinese, "分区", "sections"), (.simplifiedChinese, "离线", "sync-and-offline"),
            (.simplifiedChinese, "令牌", "connect-server"), (.simplifiedChinese, "快速输入", "quick-entry"),
            (.simplifiedChinese, "废纸篓", "complete-and-undo"), (.simplifiedChinese, "spotlight", "search"),
            (.spanish, "seccion", "sections"),
            (.spanish, "sin conexion", "sync-and-offline"),
            (.spanish, "token", "connect-server"),
            (.spanish, "entrada rapida", "quick-entry"),
            (.spanish, "papelera", "complete-and-undo"),
            (.spanish, "recurrente", "repeating-tasks"),
            (.french, "section", "sections"),
            (.french, "hors ligne", "sync-and-offline"),
            (.french, "jeton", "connect-server"),
            (.french, "saisie rapide", "quick-entry"),
            (.french, "corbeille", "complete-and-undo"),
            (.french, "recurrent", "repeating-tasks"),
            (.italian, "sezion", "sections"),
            (.italian, "offline", "sync-and-offline"),
            (.italian, "token", "connect-server"),
            (.italian, "inserimento rapido", "quick-entry"),
            (.italian, "cestino", "complete-and-undo"),
            (.italian, "ricorrente", "repeating-tasks"),
            (.brazilianPortuguese, "secoes", "sections"),
            (.brazilianPortuguese, "offline", "sync-and-offline"),
            (.brazilianPortuguese, "token", "connect-server"),
            (.brazilianPortuguese, "entrada rapida", "quick-entry"),
            (.brazilianPortuguese, "lixeira", "complete-and-undo"),
            (.brazilianPortuguese, "recorrente", "repeating-tasks"),
            (.japanese, "セクション", "sections"),
            (.japanese, "オフライン", "sync-and-offline"),
            (.japanese, "トークン", "connect-server"),
            (.japanese, "クイック入力", "quick-entry"),
            (.japanese, "ゴミ箱", "complete-and-undo"),
            (.japanese, "繰り返", "repeating-tasks"),
            (.korean, "섹션", "sections"),
            (.korean, "오프라인", "sync-and-offline"),
            (.korean, "토큰", "connect-server"),
            (.korean, "빠른 입력", "quick-entry"),
            (.korean, "휴지통", "complete-and-undo"),
            (.korean, "반복", "repeating-tasks"),
            (.traditionalChinese, "區段", "sections"),
            (.traditionalChinese, "離線", "sync-and-offline"),
            (.traditionalChinese, "權杖", "connect-server"),
            (.traditionalChinese, "快速輸入", "quick-entry"),
            (.traditionalChinese, "垃圾桶", "complete-and-undo"),
            (.traditionalChinese, "spotlight", "search"),
            (.arabic, "الأقسام", "sections"),
            (.arabic, "دون اتصال", "sync-and-offline"),
            (.arabic, "رمز", "connect-server"),
            (.arabic, "الإدخال السريع", "quick-entry"),
            (.arabic, "سلة المهملات", "complete-and-undo"),
            (.arabic, "متكرر", "repeating-tasks"),
            (.hindi, "सेक्शन", "sections"),
            (.hindi, "ऑफ़लाइन", "sync-and-offline"),
            (.hindi, "टोकन", "connect-server"),
            (.hindi, "क्विक एंट्री", "quick-entry"),
            (.hindi, "ट्रैश", "complete-and-undo"),
            (.hindi, "दोहराव", "repeating-tasks"),
            (.russian, "раздел", "sections"),
            (.russian, "офлайн", "sync-and-offline"),
            (.russian, "токен", "connect-server"),
            (.russian, "быстрый ввод", "quick-entry"),
            (.russian, "корзина", "complete-and-undo"),
            (.russian, "повтор", "repeating-tasks"),
            (.turkish, "bölüm", "sections"),
            (.turkish, "cevrimdışı", "sync-and-offline"),
            (.turkish, "belirteç", "connect-server"),
            (.turkish, "hızlı giriş", "quick-entry"),
            (.turkish, "çöp kutusu", "complete-and-undo"),
            (.turkish, "yinelenen", "repeating-tasks"),
            (.dutch, "sectie", "sections"),
            (.dutch, "offline", "sync-and-offline"),
            (.dutch, "token", "connect-server"),
            (.dutch, "snelle invoer", "quick-entry"),
            (.dutch, "prullenmand", "complete-and-undo"),
            (.dutch, "terugkerend", "repeating-tasks"),
            (.polish, "sekcj", "sections"),
            (.polish, "offline", "sync-and-offline"),
            (.polish, "token", "connect-server"),
            (.polish, "szybki wpis", "quick-entry"),
            (.polish, "kosz", "complete-and-undo"),
            (.polish, "cykliczne", "repeating-tasks"),
        ])
    func search(_ language: HelpLanguage, _ query: String, _ expected: String) throws {
        let results = try HelpLibrary.bundled(language).search(query)
        #expect(results.first?.id == expected, "\(query): \(results.map(\.id))")
    }

    @Test(
        "The passphrase leads to privacy and sign-in help",
        arguments: [
            (HelpLanguage.english, "passphrase"), (.german, "passphrase"), (.simplifiedChinese, "密码短语"),
            (.spanish, "frase de contraseña"), (.french, "phrase secrète"), (.italian, "passphrase"),
            (.brazilianPortuguese, "frase-senha"), (.japanese, "パスフレーズ"), (.korean, "암호 문구"),
            (.traditionalChinese, "密語"), (.arabic, "عبارة المرور"), (.hindi, "पासफ़्रेज़"),
            (.russian, "парольная фраза"), (.turkish, "parola ifadesi"), (.dutch, "wachtwoordzin"),
            (.polish, "fraza hasła"),
        ])
    func passphrase(_ language: HelpLanguage, _ query: String) throws {
        let results = try HelpLibrary.bundled(language).search(query)
        #expect(Set(results.prefix(2).map(\.id)) == ["privacy", "fix-sign-in"], "\(results.map(\.id))")
    }

    @Test("Every word must match; a blank or unknown query finds nothing")
    func searchEdges() throws {
        let library = try HelpLibrary.bundled(.english)
        #expect(library.search("  ").isEmpty)
        #expect(library.search("sections zzzz").isEmpty)
        #expect(library.search("sections").map(\.id) == library.search(" SECTIONS ").map(\.id))
    }

    @Test("An excerpt is the text that matched, without Markdown")
    func excerpt() throws {
        let results = try HelpLibrary.bundled(.english).search("geofence")
        #expect(results.map(\.id) == ["reminders"])
        let folding = try #require(
            try HelpLibrary.bundled(.english).search("never synced").first { $0.id == "sections" })
        #expect(folding.excerpt.contains("never synced"))
        #expect(!folding.excerpt.contains("*") && !folding.excerpt.contains("]("))
    }

    @Test("The next article follows the reading order across sections")
    func next() throws {
        let library = try HelpLibrary.bundled(.english)
        #expect(library.next(after: "first-steps")?.id == "connect-server")
        #expect(library.next(after: "find-your-way")?.id == "quick-add")
        #expect(library.next(after: library.articles.last?.id ?? "") == nil)
    }

    @Test("Only links to articles open in the help")
    func links() throws {
        let library = try HelpLibrary.bundled(.english)
        func target(_ link: String) -> String? { URL(string: link).flatMap(library.article(linkedBy:))?.id }
        #expect(target("sections.md") == "sections")
        #expect(target("missing.md") == nil)
        #expect(target("https://dayline-todo.app/sections.md") == nil)
    }

    @Test("VoiceOver hears the names of keys")
    func keys() {
        #expect(HelpKeys.spoken("`⇧⌘N`", in: .english) == "Shift Command N")
        #expect(HelpKeys.spoken("`⌘↩` oder `Leertaste`", in: .german) == "Befehl Zeilenschalter oder Leertaste")
        #expect(HelpKeys.spoken("On the Mac, press `⌘,`.", in: .english) == "On the Mac, press Command Comma.")
        #expect(HelpKeys.spoken("Type `p1`.", in: .english) == nil)
        #expect(HelpKeys.spoken("按下 `⌥⌘↑`。", in: .simplifiedChinese) == "按下 Option Command 上箭头。")
        #expect(HelpKeys.spoken("`⌥⌘↓` を押します。", in: .japanese) == "Option Command 下矢印 を押します。")
        #expect(HelpKeys.spoken("`⌥⌘↑`를 누릅니다.", in: .korean) == "Option Command 위쪽 화살표를 누릅니다.")
        #expect(HelpKeys.spoken("按下 `⌥⌘↓`。", in: .traditionalChinese) == "按下 Option Command 向下鍵。")
        #expect(HelpKeys.spoken("اضغط على `⌥⌘↑`.", in: .arabic) == "اضغط على Option Command سهم لأعلى.")
        #expect(HelpKeys.spoken("`⌥⌘↓` दबाएँ।", in: .hindi) == "Option Command नीचे तीर दबाएँ।")
        #expect(HelpKeys.spoken("Нажмите `⌥⌘↑`.", in: .russian) == "Нажмите Option Command Стрелка вверх.")
        #expect(HelpKeys.spoken("`⌥⌘↓` tuşlarına basın.", in: .turkish) == "Option Command Aşağı Ok tuşlarına basın.")
        #expect(HelpKeys.spoken("Druk op `⌥⌘↑`.", in: .dutch) == "Druk op Option Command Pijl omhoog.")
        #expect(HelpKeys.spoken("Naciśnij `⌥⌘↓`.", in: .polish) == "Naciśnij Option Command Strzałka w dół.")
    }

    @Test("Every language names every key, each differently", arguments: HelpLanguage.allCases)
    func keyNames(_ language: HelpLanguage) {
        let names = HelpKeys.names(in: language)
        #expect(names.count == HelpKeys.symbols.count)
        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { !$0.isEmpty && !$0.contains("  ") })
    }

    @Test("Every language reads its articles and section titles", arguments: HelpLanguage.allCases)
    func everyLanguage(_ language: HelpLanguage) throws {
        let library = try HelpLibrary.bundled(language)
        let english = try HelpLibrary.bundled(.english)
        #expect(library.articles.count == english.articles.count)
        #expect(library.sections.allSatisfy { !$0.title.isEmpty && $0.title != $0.id })
        if language != .english {
            #expect(zip(library.sections, english.sections).allSatisfy { $0.title != $1.title })
        }
    }
}
