import Foundation
import OpenTodoModel
import Testing

// Quick Add builds a language's vocabulary the first time a line is read in it. The numbers for
// one language need a process of their own, because later reads find it built:
//
//     DAYLINE_QUICK_ADD_BENCH=fr swift test --package-path Packages/OpenTodoKit -j 2 \
//         --filter "QuickAddLanguageTests/firstRead"
//
// SwiftPM Debug on a Mac: compare runs of the same machine.
@Suite("Quick Add: vocabulary of the app language")
struct QuickAddLanguageTests {
    /// Tomorrow at 15:00 in the app's 16 languages.
    private static let lines = [
        "ar": "الاتصال بأمي غدا الساعة 15:00", "de": "Mama anrufen morgen um 15 Uhr",
        "en": "Call Mom tomorrow at 3pm", "es": "Llamar a mamá mañana a las 15:00",
        "fr": "Appeler maman demain à 15h", "hi": "कल दोपहर 3 बजे माँ को फ़ोन करना",
        "it": "Chiamare la mamma domani alle 15", "ja": "明日15時に歯医者", "ko": "내일 오후 3시에 치과",
        "nl": "Morgen om 15 uur mama bellen", "pl": "Zadzwonić do mamy jutro o 15:00",
        "pt-BR": "Ligar para a mãe amanhã às 15h", "ru": "Позвонить маме завтра в 15:00",
        "tr": "Yarın saat 15:00'te annemi ara", "zh-Hans": "明天下午3点看牙医", "zh-Hant": "明天下午3點看牙醫",
    ]
    private static let today = CalendarDay(year: 2026, month: 12, day: 10)
    private static let benchmarkLanguage = ProcessInfo.processInfo.environment["DAYLINE_QUICK_ADD_BENCH"]

    private static func readsTomorrowAtThree(_ line: String, language: String) -> Bool {
        let phrases = LocalQuickAddGrammar(
            line: line, today: today, language: Locale.Language(identifier: language)
        ).phrases()
        return phrases.date?.value == today.adding(days: 1) && phrases.time?.value == WallTime(hour: 15)
    }

    @Test("Languages read at the same time and in turn keep to their own words")
    func mixedLanguages() async {
        #expect(Self.lines.count == 16)
        let failed = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<8 {
                for (language, line) in Self.lines.shuffled() {
                    group.addTask { Self.readsTomorrowAtThree(line, language: language) ? nil : language }
                }
            }
            return await group.reduce(into: Set<String>()) { failed, language in
                if let language { failed.insert(language) }
            }
        }
        #expect(failed.isEmpty)
        // Another language's vocabulary, built or not, does not read the line.
        #expect(!Self.readsTomorrowAtThree("明日15時に歯医者", language: "fr"))
        #expect(!Self.readsTomorrowAtThree("Appeler maman demain à 15h", language: "ja"))
    }

    @Test("First and later reads of one language", .enabled(if: benchmarkLanguage != nil))
    func firstRead() throws {
        let language = try #require(Self.benchmarkLanguage)
        let line = try #require(Self.lines[language])
        let clock = ContinuousClock()
        var reads: [Duration] = []
        for _ in 0...100 {
            var found = false
            reads.append(clock.measure { found = Self.readsTomorrowAtThree(line, language: language) })
            #expect(found)
        }
        print("Quick Add \(language): first read \(reads[0]), later reads \(reads.dropFirst().sorted()[50]) (median)")
    }
}
