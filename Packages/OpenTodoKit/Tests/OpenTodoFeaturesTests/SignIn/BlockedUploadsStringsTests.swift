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
}
