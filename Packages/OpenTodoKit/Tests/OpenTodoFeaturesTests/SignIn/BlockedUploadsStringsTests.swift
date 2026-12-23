import Foundation
import Testing

/// The String Catalog of the review of unsynced changes
/// (App/Shared/SignIn/BlockedUploads.xcstrings): English and German text for every string, and
/// exactly the strings `BlockedGroupReviewView` uses.
@Suite("Blocked uploads strings")
struct BlockedUploadsStringsTests {
    /// Tests/OpenTodoFeaturesTests/SignIn/ → the repository root, five levels up.
    private static let folder: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/Shared/SignIn")
    }()

    @Test("The catalog holds exactly the strings in use, in English and German")
    func catalog() throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("BlockedUploads.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            func text(_ language: String) -> String? {
                (localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String
            }
            #expect(text("en") == key, "\(key): the English text is the key")
            let german = try #require(text("de"), "\(key) has German text")
            #expect(!german.isEmpty)
            #expect(german != key || key == "Position", "\(key): translated into German")
            for placeholder in ["%@", "%lld"] {
                #expect(german.contains(placeholder) == key.contains(placeholder), "\(key) keeps \(placeholder)")
            }
        }

        let source = try String(
            contentsOf: Self.folder.appendingPathComponent("BlockedGroupReviewView.swift"), encoding: .utf8)
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)",\s*(?:table|tableName): "BlockedUploads""#)
        let keys = literal.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        }.map {
            $0.replacingOccurrences(of: #"\(edit.id)"#, with: "%lld")
                .replacingOccurrences(of: #"\(shown)"#, with: "%@")
        }
        #expect(!keys.isEmpty)
        #expect(Set(keys) == Set(strings.keys))
    }

    /// An upload can arrive although its answer is lost, so the review must not say that an
    /// item exists only on this device.
    @Test("The text about a discarded item mentions the server in all 16 languages")
    func discardedItem() throws {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent("BlockedUploads.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        #expect(!strings.keys.contains { $0.localizedCaseInsensitiveContains("only on this device") })
        let key = "Discarding removes this item from this device. If the server already received it, it stays there."
        let texts = try #require(strings[key]?["localizations"] as? [String: [String: Any]])
        let server = [
            "ar": "الخادم", "de": "Server", "en": "server", "es": "servidor", "fr": "serveur", "hi": "सर्वर",
            "it": "server", "ja": "サーバ", "ko": "서버", "nl": "server", "pl": "serwer", "pt-BR": "servidor",
            "ru": "сервер", "tr": "Sunucu", "zh-Hans": "服务器", "zh-Hant": "伺服器",
        ]
        #expect(Set(texts.keys) == Set(server.keys))
        for (language, word) in server {
            let text = (texts[language]?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(text?.contains(word) == true, "\(language)")
        }
    }
}
