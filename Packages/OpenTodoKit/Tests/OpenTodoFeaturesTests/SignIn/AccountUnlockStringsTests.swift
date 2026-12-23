import Foundation
import Testing

/// The String Catalog of the account unlock flow and of what an encrypted session doesn't
/// offer (App/Shared/SignIn/AccountUnlock.xcstrings): English and German text for every
/// string, and exactly the strings the app uses, also outside this folder (Siri and
/// Shortcuts, Quick Add, Settings).
@Suite("Account unlock strings")
struct AccountUnlockStringsTests {
    /// Tests/OpenTodoFeaturesTests/SignIn/ → the repository root, five levels up.
    private static let app: URL = {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App")
    }()

    @Test("The catalog holds exactly the strings in use, in English and German")
    func catalog() throws {
        let data = try Data(contentsOf: Self.app.appendingPathComponent("Shared/SignIn/AccountUnlock.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: [String: Any]])
        for (key, entry) in strings {
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            for language in ["en", "de"] {
                let text = (localizations[language]?["stringUnit"] as? [String: Any])?["value"] as? String
                #expect(text?.isEmpty == false, "\(key) has \(language) text")
            }
            let english = (localizations["en"]?["stringUnit"] as? [String: Any])?["value"] as? String
            let german = (localizations["de"]?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(english == key, "\(key): the English text is the key")
            #expect(german != key || key == "Passphrase", "\(key): translated into German")
        }

        let paths = try #require(FileManager.default.subpaths(atPath: Self.app.path))
        let source = try paths.filter { $0.hasSuffix(".swift") }.map {
            try String(contentsOf: Self.app.appendingPathComponent($0), encoding: .utf8)
        }.filter { $0.contains(#": "AccountUnlock""#) }.joined(separator: "\n")
        let literal = try NSRegularExpression(pattern: #""((?:[^"\\]|\\.)*)",\s*(?:table|tableName): "AccountUnlock""#)
        let keys = literal.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
            Range($0.range(at: 1), in: source).map { String(source[$0]) }
        }
        #expect(!keys.isEmpty)
        #expect(Set(keys) == Set(strings.keys))
    }
}
