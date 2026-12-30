import Foundation

/// The app language augments the English/German grammar. Work on the user's string
/// throughout, so a chip still identifies exactly the words the user can dismiss.
struct QuickAddVocabulary: Sendable {
    typealias Grammar = LocalQuickAddGrammar
    typealias Phrase<T> = Grammar.Phrase<T>

    struct Reading {
        var days: [Phrase<CalendarDay>] = []
        var deadlines: [Phrase<CalendarDay>] = []
        var times: [Phrase<WallTime>] = []
        var rules: [Phrase<Grammar.Repetition>] = []

        var ranges: [Range<String.Index>] {
            days.map(\.range) + deadlines.map(\.range) + times.map(\.range) + rules.map(\.range)
        }
    }

    private let expression: NSRegularExpression
    private let months: [String: Int]
    private let locale: Locale

    /// Weekdays are in ISO order. A slot can include inflected forms for "by"
    /// and "every". The templates place the day before or after its modifier.
    private init(
        _ code: String, days: [String], weekdays: [String], deadline: String, every: String,
        daily: String, weekly: String, monthly: String, clock: String, after: String,
        monthDate: String = "D M", compact: Bool = false
    ) {
        let locale = Locale(identifier: code)
        self.locale = locale
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        var names: [String: Int] = [:]
        for (index, name) in formatter.monthSymbols.enumerated() {
            names[name.lowercased(with: locale)] = index + 1
            // Chinese long month symbols can be 一月 rather than 1月.
            if code == "zh" { names["\(index + 1)月"] = index + 1 }
        }
        months = names
        let month = names.keys.sorted().map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let fields = monthDate.replacingOccurrences(of: "D", with: #"(?<number>\d{1,2})"#)
            .replacingOccurrences(of: "M", with: "(?<month>\(month))")
        let weekday = weekdays.enumerated().map { "(?<w\($0)>\($1))" }.joined(separator: "|")
        let relative = days.enumerated().reversed().map { "(?<d\($0)>\($1))" }.joined(separator: "|")
        let count = after.replacingOccurrences(of: "N", with: #"(?<count>\d{1,4})"#)
        let day = "(?:\(relative)|\(weekday)|\(count)|\(fields))"
        // Use the same named groups just once. The modifier is optional on its
        // side of the day. A weekly recurrence requires a weekday.
        let limit = deadline.components(separatedBy: "%")
        let repeatDay = every.components(separatedBy: "%")
        func modifier(_ left: String, _ right: String, suffix: String) -> String {
            var choices: [String] = []
            if !left.isEmpty { choices.append("(?<limit\(suffix)>\(left))") }
            if !right.isEmpty { choices.append("(?<every\(suffix)>\(right))") }
            return choices.isEmpty ? "" : "(?:\(choices.joined(separator: "|")))?"
        }
        let prefix = modifier(limit[0], repeatDay[0], suffix: "Before")
        let suffix = modifier(limit[1], "", suffix: "After")
        let particle = repeatDay[1].isEmpty ? "" : "(?:\(repeatDay[1]))?"
        let time = clock.replacingOccurrences(of: "T", with: #"(?<hour>\d{1,2})(?::(?<minute>\d{2}))?(?![:\d])"#)
        let words = [
            "(?<weekly>\(weekly))", "\(prefix)\(day)\(suffix)\(particle)",
            "(?<daily>\(daily))", "(?<monthly>\(monthly))", time,
        ].joined(separator: "|").replacingOccurrences(of: " ", with: #"\h+"#)
        let bounded = compact ? "(?:\(words))" : #"(?<![\p{L}\p{M}\p{N}_])(?:\#(words))(?![\p{L}\p{M}\p{N}_])"#
        // All patterns above are constants or escaped calendar symbols.
        expression = Grammar.pattern(bounded)
    }

    static func read(
        _ grammar: Grammar, language: Locale.Language, excluding literal: [Range<String.Index>]
    ) -> Reading {
        // English and German have no vocabulary here: the shared grammar reads them.
        guard let code = language.languageCode?.identifier, let vocabulary = vocabulary(for: code) else {
            return Reading()
        }
        var result = Reading()
        let line = grammar.line
        let today = grammar.today
        for match in vocabulary.expression.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
            guard let range = Range(match.range, in: line), !literal.contains(where: { $0.overlaps(range) }) else {
                continue
            }
            func word(_ key: String) -> String? {
                Range(match.range(withName: key), in: line).map { String(line[$0]) }
            }
            func number(_ key: String) -> Int? {
                guard let text = word(key) else { return nil }
                return Int(text.compactMap(\.wholeNumberValue).map(String.init).joined())
            }
            func repeatDay(_ pattern: RepeatRule.Pattern) {
                result.rules.append(Phrase(value: .init(rule: RepeatRule(pattern), span: nil), range: range))
            }
            if word("daily") != nil { repeatDay(.interval(1, .day)); continue }
            if word("weekly") != nil { repeatDay(.interval(1, .week)); continue }
            if word("monthly") != nil { repeatDay(.interval(1, .month)); continue }
            if var hour = number("hour") {
                if word("pm") != nil || word("am") != nil {
                    guard (1...12).contains(hour) else { continue }
                    hour = hour % 12 + (word("pm") != nil ? 12 : 0)
                }
                let minutes = number("minute") ?? number("minutes") ?? 0
                guard hour < 24, minutes < 60 else { continue }
                result.times.append(Phrase(value: WallTime(hour: hour, minute: minutes), range: range))
                continue
            }
            let weekday = (0..<7).first { word("w\($0)") != nil }.map { $0 + 1 }
            let deadline = word("limitBefore") != nil || word("limitAfter") != nil
            if word("everyBefore") != nil {
                if let weekday, !deadline { repeatDay(.weekdays([weekday], weeks: 1)) }
                continue
            }
            let date: CalendarDay
            if let weekday {
                date = today.adding(days: (weekday + 6 - today.isoWeekday) % 7 + 1)
            } else if let offset = (0..<3).first(where: { word("d\($0)") != nil }) {
                date = today.adding(days: offset)
            } else if let count = number("count"), count > 0 {
                date = today.adding(days: count)
            } else if let name = word("month")?.lowercased(with: vocabulary.locale),
                let month = vocabulary.months[name], let day = number("number"),
                let found = grammar.explicitDate(month: month, day: day, year: nil)
            {
                date = found
            } else {
                continue
            }
            guard date.year <= 9999 else { continue }
            let phrase = Phrase(value: date, range: range)
            if deadline { result.deadlines.append(phrase) } else { result.days.append(phrase) }
        }
        return result
    }

    /// Building one language compiles its expression and loads its month names. A static
    /// property does that on first use, once and safely from any thread, so only the
    /// languages that are read cost anything. A dictionary of them would build all 13.
    private static func vocabulary(for code: String) -> Self? {
        switch code {
        case "es": spanish
        case "fr": french
        case "it": italian
        case "nl": dutch
        case "pt": portuguese
        case "pl": polish
        case "ru": russian
        case "tr": turkish
        case "ar": arabic
        case "hi": hindi
        case "ja": japanese
        case "ko": korean
        case "zh": chinese
        default: nil
        }
    }

    private static let spanish = Self(
        "es", days: ["hoy", "mañana", "pasado mañana"],
        weekdays: ["lunes", "martes", "miércoles", "jueves", "viernes", "sábados?", "domingos?"],
        deadline: "(?:para|hasta|a más tardar)(?: el)? %", every: "(?:cada|todos los|los) %",
        daily: "cada día|todos los días|diariamente", weekly: "cada semana|semanalmente",
        monthly: "cada mes|mensualmente",
        clock: "a las? T(?: de la (?:(?<pm>tarde|noche)|(?<am>mañana)))?", after: "(?:dentro de|en) N días?",
        monthDate: "D de M")

    private static let french = Self(
        "fr", days: ["aujourd['’]hui", "demain", "après-demain"],
        weekdays: ["lundis?", "mardis?", "mercredis?", "jeudis?", "vendredis?", "samedis?", "dimanches?"],
        deadline: "(?:d['’]ici|avant|pour|jusqu['’]à)(?: le)? %", every: "(?:chaque|tous les) %",
        daily: "chaque jour|tous les jours|quotidiennement", weekly: "chaque semaine|toutes les semaines",
        monthly: "chaque mois|tous les mois", clock: #"à T(?:\h*h(?<minutes>[0-5]\d)?)?"#, after: "dans N jours?")

    private static let italian = Self(
        "it", days: ["oggi", "domani", "dopodomani"],
        weekdays: ["lunedì", "martedì", "mercoledì", "giovedì", "venerdì", "sabato", "domenica"],
        deadline: "entro(?: il)? %", every: "(?:ogni|tutti i) %", daily: "ogni giorno|tutti i giorni",
        weekly: "ogni settimana", monthly: "ogni mese", clock: "alle T", after: "(?:tra|fra) N giorni?")

    private static let dutch = Self(
        "nl", days: ["vandaag", "morgen", "overmorgen"],
        weekdays: ["maandag", "dinsdag", "woensdag", "donderdag", "vrijdag", "zaterdag", "zondag"],
        deadline: "(?:uiterlijk|voor|vóór|tegen) %", every: "(?:elke|iedere) %",
        daily: "elke dag|iedere dag|dagelijks",
        weekly: "elke week|wekelijks", monthly: "elke maand|maandelijks", clock: "om T(?: uur)?",
        after: "over N dag(?:en)?")

    private static let portuguese = Self(
        "pt_BR", days: ["hoje", "amanhã", "depois de amanhã"],
        weekdays: [
            "segunda(?:-feira)?", "terça(?:-feira)?", "quarta(?:-feira)?", "quinta(?:-feira)?",
            "sexta(?:-feira)?", "sábado", "domingo",
        ],
        deadline: "até(?: a| o)? %", every: "(?:cada|tod[ao]) %", daily: "todos os dias|todo dia|diariamente",
        weekly: "toda semana|semanalmente", monthly: "todo mês|mensalmente",
        clock: #"às? T(?:h(?<minutes>[0-5]\d)?)?"#, after: "(?:daqui a|em) N dias?", monthDate: "D de M")

    private static let polish = Self(
        "pl", days: ["dziś|dzisiaj", "jutro", "pojutrze"],
        weekdays: [
            "poniedziałek|poniedziałku", "wtorek|wtorku", "środ[ayę]", "czwartek|czwartku",
            "piątek|piątku", "sobot[ayę]", "niedziel[aię]",
        ],
        deadline: "do %", every: "(?:co|w każd[yą]) %", daily: "codziennie|co dzień", weekly: "co tydzień",
        monthly: "co miesiąc", clock: "o T", after: "za N (?:dzień|dni)")

    private static let russian = Self(
        "ru", days: ["сегодня", "завтра", "послезавтра"],
        weekdays: [
            "понедельник[ау]?", "вторник[ау]?", "сред[аыуе]", "четверг[ау]?", "пятниц[аыуе]", "суббот[аыуе]",
            "воскресень[еяю]",
        ],
        deadline: "(?:до|к) %", every: "кажд(?:ый|ую|ое) %", daily: "ежедневно|каждый день",
        weekly: "еженедельно|каждую неделю", monthly: "ежемесячно|каждый месяц",
        clock: "в T", after: "через N (?:день|дня|дней)")

    private static let turkish = Self(
        "tr", days: ["bugün", "yarın", "öbür gün"],
        weekdays: ["pazartesi", "salı", "çarşamba", "perşembe", "cuma", "cumartesi", "pazar"],
        deadline: "%(?:['’]?[yn]?[ae]| gününe) kadar", every: "her %", daily: "her gün|günlük", weekly: "her hafta",
        monthly: "her ay", clock: "saat T(?:['’][td][ae])?", after: "N gün sonra")

    private static let arabic = Self(
        "ar", days: ["اليوم", "غدًا|غداً|غدا|غد", "بعد غد(?:ًا|اً|ا)?"],
        weekdays: ["(?:ال)?[اإ]ثنين", "الثلاثاء", "الأربعاء", "الخميس", "الجمعة", "السبت", "الأحد"],
        deadline: "(?:بحلول|حتى|قبل)(?: يوم)? %", every: "كل(?: يوم)? %", daily: "كل يوم|يوميًا|يومياً|يوميا",
        weekly: "كل أسبوع", monthly: "كل شهر",
        clock: "(?:في )?الساعة T(?: (?:(?<pm>مساءً?|مساءا)|(?<am>صباحًا|صباحا)))?", after: "(?:بعد|خلال) N أيام")

    private static let hindi = Self(
        "hi", days: ["आज", "कल", "परसों"],
        weekdays: ["सोमवार", "मंगलवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार", "रविवार"],
        deadline: "% तक", every: "हर %(?: को)?", daily: "हर दिन|रोज़|रोज|प्रतिदिन", weekly: "हर सप्ताह|हर हफ्ते",
        monthly: "हर महीने", clock: "(?:(?:(?<pm>दोपहर|शाम|रात)|(?<am>सुबह)) )?T बजे", after: "N दिन बाद")

    private static let japanese = Self(
        "ja", days: ["今日", "明日|あした", "明後日|あさって"],
        weekdays: ["月曜(?:日)?", "火曜(?:日)?", "水曜(?:日)?", "木曜(?:日)?", "金曜(?:日)?", "土曜(?:日)?", "日曜(?:日)?"],
        deadline: #"%\h*まで(?:に)?"#, every: #"毎週\h*%(?:に)?"#, daily: "毎日", weekly: #"毎週(?!\h*[月火水木金土日]曜)"#,
        monthly: "毎月", clock: #"(?<!\d)(?:の?(?:(?<pm>午後)|(?<am>午前)))?T時(?:(?<minutes>[0-5]?\d)分)?(?:に)?"#,
        after: "N日後", monthDate: #"(?<!\d)MD日"#, compact: true)

    private static let korean = Self(
        "ko", days: ["오늘", "내일", "모레"],
        weekdays: ["월요일", "화요일", "수요일", "목요일", "금요일", "토요일", "일요일"],
        deadline: #"%\h*까지"#, every: #"매주\h*%(?:에)?"#, daily: "매일", weekly: #"매주(?!\h*[월화수목금토일]요일)"#,
        monthly: "매월|매달", clock: #"(?:(?:(?<pm>오후)|(?<am>오전))\h*)?T시(?:\h*(?<minutes>[0-5]?\d)분)?(?:에)?"#,
        after: #"N일\h*후"#, monthDate: #"M\h*D일"#)

    private static let chinese = Self(
        "zh", days: ["今天", "明天", "后天|後天"],
        weekdays: [
            "[周週]一|星期一", "[周週]二|星期二", "[周週]三|星期三", "[周週]四|星期四",
            "[周週]五|星期五", "[周週]六|星期六", "[周週][日天]|星期[日天]",
        ],
        deadline: #"最晚%\h*(?:以|之)?前"#, every: #"每[个個]?\h*%"#, daily: "每天|每日",
        weekly: #"每(?:[周週]|星期)一次|每(?:[周週]|星期)(?![一二三四五六日天])"#,
        monthly: "每月", clock: #"(?<!\d)(?:(?<pm>下午|晚上)|(?<am>上午|早上))?T[点點時时](?:(?<minutes>[0-5]?\d)分?)?"#,
        after: "N天[后後]", monthDate: #"(?<!\d)MD日"#, compact: true)
}
