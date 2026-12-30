import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// Everyday lines in each language the app and its help are written in, as people type them:
/// Chinese and Japanese without spaces, and the small words that belong to a date ("à", "に",
/// "'te") read with it instead of left in the title.
@Suite("Quick Add: everyday phrases in every app language")
struct LocalizedQuickAddTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let language: String
        let line: String
        /// The part of `line` that is recognised. How many tokens it makes is up to the parser.
        let words: String
        /// What is left as the task's title.
        let title: String

        init(_ language: String, _ line: String, words: String, title: String) {
            self.language = language
            self.line = line
            self.words = words
            self.title = title
        }

        var testDescription: String { "\(language): \(line)" }

        /// The example with its straight quotes replaced by the two characters of `marks`.
        func quoted(with marks: String) -> Example {
            func replaced(_ text: String) -> String {
                let parts = text.components(separatedBy: "\"")
                guard parts.count == 3 else { return text }
                return "\(parts[0])\(marks.prefix(1))\(parts[1])\(marks.suffix(1))\(parts[2])"
            }
            return Example(language, replaced(line), words: words, title: replaced(title))
        }
    }

    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    /// Thursday 10 December 2026, 09:30.
    private static let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 30))!
    /// Tomorrow, and the Friday that the deadlines name.
    private static let friday = CalendarDay(year: 2026, month: 12, day: 11)
    private static let monday = CalendarDay(year: 2026, month: 12, day: 14)

    // MARK: - Tomorrow at 15:00

    static let schedules: [Example] = [
        Example(
            "ar", "موعد طبيب الأسنان غدًا الساعة 3 مساءً", words: "غدًا الساعة 3 مساءً",
            title: "موعد طبيب الأسنان"),
        Example("ar", "الاتصال بأمي غدا الساعة 15:00", words: "غدا الساعة 15:00", title: "الاتصال بأمي"),
        Example("de", "Mama anrufen morgen um 15 Uhr", words: "morgen um 15 Uhr", title: "Mama anrufen"),
        Example("en", "Call Mom tomorrow at 3pm", words: "tomorrow at 3pm", title: "Call Mom"),
        Example("es", "Llamar a mamá mañana a las 15:00", words: "mañana a las 15:00", title: "Llamar a mamá"),
        Example(
            "es", "Llamar a mamá mañana a las 3 de la tarde", words: "mañana a las 3 de la tarde",
            title: "Llamar a mamá"),
        Example("fr", "Appeler maman demain à 15h", words: "demain à 15h", title: "Appeler maman"),
        Example("fr", "Appeler maman demain à 15 h", words: "demain à 15 h", title: "Appeler maman"),
        Example("hi", "कल दोपहर 3 बजे माँ को फ़ोन करना", words: "कल दोपहर 3 बजे", title: "माँ को फ़ोन करना"),
        Example("it", "Chiamare la mamma domani alle 15", words: "domani alle 15", title: "Chiamare la mamma"),
        Example("ja", "明日15時に歯医者", words: "明日15時に", title: "歯医者"),
        Example("ja", "明日の午後3時に歯医者", words: "明日の午後3時に", title: "歯医者"),
        Example("ko", "내일 오후 3시에 치과", words: "내일 오후 3시에", title: "치과"),
        Example("nl", "Morgen om 15 uur mama bellen", words: "Morgen om 15 uur", title: "mama bellen"),
        Example("pl", "Zadzwonić do mamy jutro o 15:00", words: "jutro o 15:00", title: "Zadzwonić do mamy"),
        Example("pt-BR", "Ligar para a mãe amanhã às 15h", words: "amanhã às 15h", title: "Ligar para a mãe"),
        Example("ru", "Позвонить маме завтра в 15:00", words: "завтра в 15:00", title: "Позвонить маме"),
        Example("tr", "Yarın saat 15:00'te annemi ara", words: "Yarın saat 15:00'te", title: "annemi ara"),
        // The apostrophe as the iPhone keyboard writes it.
        Example("tr", "Yarın saat 15:00’te annemi ara", words: "Yarın saat 15:00’te", title: "annemi ara"),
        Example("zh-Hans", "明天下午3点看牙医", words: "明天下午3点", title: "看牙医"),
        Example("zh-Hant", "明天下午3點看牙醫", words: "明天下午3點", title: "看牙醫"),
    ]

    @Test("Tomorrow at 15:00 is the due date, and only its words leave the title", arguments: schedules)
    func schedule(_ example: Example) async throws {
        try await check(example, reads: .due(.floating(Self.friday, hour: 15)))
    }

    // MARK: - By Friday

    static let deadlines: [Example] = [
        Example("ar", "إرسال التقرير بحلول يوم الجمعة", words: "بحلول يوم الجمعة", title: "إرسال التقرير"),
        Example("de", "Bericht abschicken bis Freitag", words: "bis Freitag", title: "Bericht abschicken"),
        Example("en", "Send the report by Friday", words: "by Friday", title: "Send the report"),
        Example("es", "Enviar el informe para el viernes", words: "para el viernes", title: "Enviar el informe"),
        Example("fr", "Envoyer le rapport d'ici vendredi", words: "d'ici vendredi", title: "Envoyer le rapport"),
        Example("fr", "Envoyer le rapport d’ici vendredi", words: "d’ici vendredi", title: "Envoyer le rapport"),
        Example("hi", "शुक्रवार तक रिपोर्ट भेजना", words: "शुक्रवार तक", title: "रिपोर्ट भेजना"),
        Example("it", "Inviare la relazione entro venerdì", words: "entro venerdì", title: "Inviare la relazione"),
        Example("ja", "金曜日までに報告書を提出", words: "金曜日までに", title: "報告書を提出"),
        Example("ko", "금요일까지 보고서 제출", words: "금요일까지", title: "보고서 제출"),
        Example(
            "nl", "Uiterlijk vrijdag het rapport inleveren", words: "Uiterlijk vrijdag",
            title: "het rapport inleveren"),
        Example("pl", "Wysłać raport do piątku", words: "do piątku", title: "Wysłać raport"),
        Example("pt-BR", "Enviar o relatório até sexta-feira", words: "até sexta-feira", title: "Enviar o relatório"),
        Example("pt-BR", "Enviar o relatório até sexta", words: "até sexta", title: "Enviar o relatório"),
        Example("ru", "Отправить отчёт до пятницы", words: "до пятницы", title: "Отправить отчёт"),
        Example("ru", "Подготовить отчёт к пятнице", words: "к пятнице", title: "Подготовить отчёт"),
        Example("tr", "Cumaya kadar raporu gönder", words: "Cumaya kadar", title: "raporu gönder"),
        Example("zh-Hans", "周五前交报告", words: "周五前", title: "交报告"),
        Example("zh-Hans", "最晚周五交报告", words: "最晚周五", title: "交报告"),
        Example("zh-Hant", "週五前交報告", words: "週五前", title: "交報告"),
        Example("zh-Hant", "最晚週五交報告", words: "最晚週五", title: "交報告"),
    ]

    @Test("By Friday is a deadline and schedules nothing", arguments: deadlines)
    func deadline(_ example: Example) async throws {
        try await check(example, reads: .deadline(Self.friday))
    }

    // MARK: - Every Monday

    static let repeats: [Example] = [
        // "كل يوم" alone is every day.
        Example("ar", "سقي النباتات كل يوم اثنين", words: "كل يوم اثنين", title: "سقي النباتات"),
        Example("ar", "سقي النباتات كل اثنين", words: "كل اثنين", title: "سقي النباتات"),
        Example("de", "Jeden Montag Blumen gießen", words: "Jeden Montag", title: "Blumen gießen"),
        Example("en", "Water the plants every Monday", words: "every Monday", title: "Water the plants"),
        Example("es", "Regar las plantas todos los lunes", words: "todos los lunes", title: "Regar las plantas"),
        Example("es", "Regar las plantas cada lunes", words: "cada lunes", title: "Regar las plantas"),
        Example("fr", "Arroser les plantes chaque lundi", words: "chaque lundi", title: "Arroser les plantes"),
        Example("fr", "Arroser les plantes tous les lundis", words: "tous les lundis", title: "Arroser les plantes"),
        Example("hi", "हर सोमवार पौधों को पानी देना", words: "हर सोमवार", title: "पौधों को पानी देना"),
        Example("hi", "हर सोमवार को पौधों में पानी देना", words: "हर सोमवार को", title: "पौधों में पानी देना"),
        Example("it", "Annaffiare le piante ogni lunedì", words: "ogni lunedì", title: "Annaffiare le piante"),
        Example("it", "Annaffiare le piante tutti i lunedì", words: "tutti i lunedì", title: "Annaffiare le piante"),
        Example("ja", "毎週月曜日にゴミ出し", words: "毎週月曜日に", title: "ゴミ出し"),
        Example("ja", "毎週月曜にゴミ出し", words: "毎週月曜に", title: "ゴミ出し"),
        Example("ko", "매주 월요일 분리수거", words: "매주 월요일", title: "분리수거"),
        Example("ko", "매주 월요일에 분리수거", words: "매주 월요일에", title: "분리수거"),
        Example("nl", "Elke maandag de planten water geven", words: "Elke maandag", title: "de planten water geven"),
        Example(
            "nl", "Iedere maandag de planten water geven", words: "Iedere maandag",
            title: "de planten water geven"),
        Example("pl", "Podlewać kwiaty w każdy poniedziałek", words: "w każdy poniedziałek", title: "Podlewać kwiaty"),
        Example("pl", "Podlewać kwiaty co poniedziałek", words: "co poniedziałek", title: "Podlewać kwiaty"),
        Example("pt-BR", "Regar as plantas toda segunda-feira", words: "toda segunda-feira", title: "Regar as plantas"),
        Example("pt-BR", "Regar as plantas toda segunda", words: "toda segunda", title: "Regar as plantas"),
        Example("ru", "Поливать цветы каждый понедельник", words: "каждый понедельник", title: "Поливать цветы"),
        Example("tr", "Her pazartesi çiçekleri sula", words: "Her pazartesi", title: "çiçekleri sula"),
        Example("zh-Hans", "每周一倒垃圾", words: "每周一", title: "倒垃圾"),
        Example("zh-Hans", "每个星期一倒垃圾", words: "每个星期一", title: "倒垃圾"),
        Example("zh-Hant", "每週一倒垃圾", words: "每週一", title: "倒垃圾"),
        Example("zh-Hant", "每個星期一倒垃圾", words: "每個星期一", title: "倒垃圾"),
    ]

    @Test("Every Monday is the stored English rule and starts next Monday", arguments: repeats)
    func repeatRule(_ example: Example) async throws {
        try await check(example, reads: .recurrence("every monday", firstDue: .allDay(Self.monday)))
    }

    // MARK: - Protected words

    /// "Every Monday" in quotes, and "tomorrow" outside them. The word outside must be read, so
    /// a language the parser does not know cannot pass.
    static let quotes: [Example] = [
        Example("ar", #"قراءة "كل يوم اثنين" غدًا"#, words: "غدًا", title: #"قراءة "كل يوم اثنين""#),
        Example("de", #"Morgen "Jeden Montag" lesen"#, words: "Morgen", title: #""Jeden Montag" lesen"#),
        Example("en", #"Read "Every Monday" tomorrow"#, words: "tomorrow", title: #"Read "Every Monday""#),
        Example("es", #"Leer "Todos los lunes" mañana"#, words: "mañana", title: #"Leer "Todos los lunes""#),
        Example("fr", #"Lire "Chaque lundi" demain"#, words: "demain", title: #"Lire "Chaque lundi""#),
        Example("hi", #"कल "हर सोमवार" पढ़ना"#, words: "कल", title: #""हर सोमवार" पढ़ना"#),
        Example("it", #"Leggere "Ogni lunedì" domani"#, words: "domani", title: #"Leggere "Ogni lunedì""#),
        Example("ja", #"明日"毎週月曜日"を読む"#, words: "明日", title: #""毎週月曜日"を読む"#),
        Example("ko", #"내일 "매주 월요일" 읽기"#, words: "내일", title: #""매주 월요일" 읽기"#),
        Example("nl", #"Morgen "Elke maandag" lezen"#, words: "Morgen", title: #""Elke maandag" lezen"#),
        Example(
            "pl", #"Przeczytać "W każdy poniedziałek" jutro"#, words: "jutro",
            title: #"Przeczytać "W każdy poniedziałek""#),
        Example("pt-BR", #"Ler "Toda segunda-feira" amanhã"#, words: "amanhã", title: #"Ler "Toda segunda-feira""#),
        Example(
            "ru", #"Прочитать "Каждый понедельник" завтра"#, words: "завтра",
            title: #"Прочитать "Каждый понедельник""#),
        Example("tr", #"Yarın "Her pazartesi" kitabını oku"#, words: "Yarın", title: #""Her pazartesi" kitabını oku"#),
        Example("zh-Hans", #"明天看"每周一""#, words: "明天", title: #"看"每周一""#),
        Example("zh-Hant", #"明天看"每週一""#, words: "明天", title: #"看"每週一""#),
    ]

    /// The quotation marks each language's keyboard and typography use.
    private static let quotationMarks = [
        "ar": "«»", "de": "„“", "en": "“”", "es": "«»", "fr": "«»", "hi": "“”", "it": "«»", "ja": "「」",
        "ko": "“”", "nl": "‘’", "pl": "„”", "pt-BR": "“”", "ru": "«»", "tr": "“”", "zh-Hans": "“”", "zh-Hant": "「」",
    ]

    @Test("Words in straight quotes stay in the title", arguments: quotes)
    func straightQuotes(_ example: Example) async throws {
        try await check(example, reads: .due(.allDay(Self.friday)))
    }

    @Test("Words in the language's own quotation marks stay in the title", arguments: quotes)
    func ownQuotationMarks(_ example: Example) async throws {
        let marks = try #require(Self.quotationMarks[example.language])
        try await check(example.quoted(with: marks), reads: .due(.allDay(Self.friday)))
    }

    /// A project named like "tomorrow" and a label named like "Monday": neither exists.
    static let named: [Example] = [
        Example(
            "ar", "الاتصال بأمي غدًا الساعة 3 مساءً #غدًا @الاثنين", words: "غدًا الساعة 3 مساءً",
            title: "الاتصال بأمي #غدًا @الاثنين"),
        Example(
            "de", "Mama anrufen morgen um 15 Uhr #morgen @Montag", words: "morgen um 15 Uhr",
            title: "Mama anrufen #morgen @Montag"),
        Example(
            "en", "Call Mom tomorrow at 3pm #tomorrow @Monday", words: "tomorrow at 3pm",
            title: "Call Mom #tomorrow @Monday"),
        Example(
            "es", "Llamar a mamá mañana a las 15:00 #mañana @lunes", words: "mañana a las 15:00",
            title: "Llamar a mamá #mañana @lunes"),
        Example(
            "fr", "Appeler maman demain à 15h #demain @lundi", words: "demain à 15h",
            title: "Appeler maman #demain @lundi"),
        Example(
            "hi", "कल दोपहर 3 बजे माँ को फ़ोन करना #कल @सोमवार", words: "कल दोपहर 3 बजे",
            title: "माँ को फ़ोन करना #कल @सोमवार"),
        Example(
            "it", "Chiamare la mamma domani alle 15 #domani @lunedì", words: "domani alle 15",
            title: "Chiamare la mamma #domani @lunedì"),
        Example("ja", "明日15時に歯医者 #明日 @月曜日", words: "明日15時に", title: "歯医者 #明日 @月曜日"),
        Example("ko", "내일 오후 3시에 치과 #내일 @월요일", words: "내일 오후 3시에", title: "치과 #내일 @월요일"),
        Example(
            "nl", "Morgen om 15 uur mama bellen #morgen @maandag", words: "Morgen om 15 uur",
            title: "mama bellen #morgen @maandag"),
        Example(
            "pl", "Zadzwonić do mamy jutro o 15:00 #jutro @poniedziałek", words: "jutro o 15:00",
            title: "Zadzwonić do mamy #jutro @poniedziałek"),
        Example(
            "pt-BR", "Ligar para a mãe amanhã às 15h #amanhã @segunda-feira", words: "amanhã às 15h",
            title: "Ligar para a mãe #amanhã @segunda-feira"),
        Example(
            "ru", "Позвонить маме завтра в 15:00 #завтра @понедельник", words: "завтра в 15:00",
            title: "Позвонить маме #завтра @понедельник"),
        Example(
            "tr", "Yarın saat 15:00'te annemi ara #yarın @pazartesi", words: "Yarın saat 15:00'te",
            title: "annemi ara #yarın @pazartesi"),
        Example("zh-Hans", "明天下午3点看牙医 #明天 @周一", words: "明天下午3点", title: "看牙医 #明天 @周一"),
        Example("zh-Hant", "明天下午3點看牙醫 #明天 @週一", words: "明天下午3點", title: "看牙醫 #明天 @週一"),
    ]

    @Test("A #project or @label spelled like a day is no second date", arguments: named)
    func references(_ example: Example) async throws {
        let hints = try await check(example, reads: .due(.floating(Self.friday, hour: 15)))
        #expect(hints.map(\.reason) == [.noProject, .noLabel])
        let names = example.line.split(separator: " ").suffix(2).map { String($0) }
        #expect(hints.map(\.text) == names)
    }

    @Test(
        "A local deadline includes the whole date and its month",
        arguments: [
            Example("fr", "Rapport d’ici le 21 janvier", words: "d’ici le 21 janvier", title: "Rapport"),
            Example("es", "Informe hasta el 21 de enero", words: "hasta el 21 de enero", title: "Informe"),
            Example("ja", "1月21日までに提出", words: "1月21日までに", title: "提出"),
            Example("zh-Hans", "1月21日前提交", words: "1月21日前", title: "提交"),
        ])
    func namedMonth(_ example: Example) async throws {
        try await check(example, reads: .deadline(CalendarDay(year: 2027, month: 1, day: 21)))
    }

    @Test(
        "Local digits preserve the original token spelling",
        arguments: [
            Example("ja", "明日１５時に歯医者", words: "明日１５時に", title: "歯医者"),
            Example("hi", "कल दोपहर ३ बजे दूध", words: "कल दोपहर ३ बजे", title: "दूध"),
            Example("ar", "غدا الساعة ١٥:٠٠ حليب", words: "غدا الساعة ١٥:٠٠", title: "حليب"),
        ])
    func localDigits(_ example: Example) async throws {
        try await check(example, reads: .due(.floating(Self.friday, hour: 15)))
    }

    @Test(
        "Once a week is not every Monday",
        arguments: [
            Example("zh-Hans", "每周一次运动", words: "每周一次", title: "运动"),
            Example("zh-Hant", "每週一次運動", words: "每週一次", title: "運動"),
        ])
    func weekly(_ example: Example) async throws {
        let today = CalendarDay(year: 2026, month: 12, day: 10)
        try await check(example, reads: .recurrence("every week", firstDue: .allDay(today)))
    }

    // MARK: - Reading a line

    @Test(
        "The app language does not take words out of English or German phrases",
        arguments: Set(schedules.map(\.language)).sorted())
    func sharedGrammar(_ language: String) async throws {
        let parser = LocalQuickAddParser(
            calendar: Self.berlin, now: { Self.now }, language: Locale.Language(identifier: language))
        for words in ["alle 2 Wochen am Montag", "every monday", "jeden Montag"] {
            let result = try #require(try await parser.parse("Test " + words))
            #expect(result.tokens.map(\.option) == [.recurrence], "\(language) \(words)")
        }
        for words in ["by tomorrow", "bis morgen"] {
            let result = try #require(try await parser.parse("Test " + words))
            #expect(result.tokens.map(\.option) == [.deadline], "\(language) \(words)")
        }
    }

    /// Reads the example's line in its language and expects `value` from exactly its words.
    /// - Returns: The hints about the line's `#` and `@` names.
    @discardableResult
    private func check(
        _ example: Example, reads value: QuickAddToken.Value, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [QuickAddHint] {
        let parser = LocalQuickAddParser(
            calendar: Self.berlin, now: { Self.now }, language: Locale.Language(identifier: example.language))
        let line = example.line
        let parsed = try await parser.parse(line)
        let result = try #require(parsed, "Nothing was read", sourceLocation: sourceLocation)
        let tokens = result.tokens
        let texts = tokens.map(\.text)
        #expect(Set(tokens.map(\.value)) == [value], "\(texts)", sourceLocation: sourceLocation)

        // Each token carries the original words of its range, and together the ranges cover the
        // example's words, whether "demain à 15h" is one token or two.
        let original = tokens.compactMap { QuickAddToken(value: $0.value, range: $0.range, in: line) }
        try #require(original == tokens, sourceLocation: sourceLocation)
        let characters = Array(line)
        func written(_ range: Range<Int>) -> [Int] { range.filter { !characters[$0].isWhitespace } }
        let words = try #require(line.range(of: example.words), sourceLocation: sourceLocation)
        let start = line.distance(from: line.startIndex, to: words.lowerBound)
        let expected = written(start..<start + example.words.count)
        #expect(tokens.flatMap { written($0.range) } == expected, "\(texts)", sourceLocation: sourceLocation)

        let title = QuickAddLine.title(line, removing: tokens)
        #expect(title == example.title, sourceLocation: sourceLocation)
        return result.hints
    }
}
