import Foundation
import Testing

/// App/Shared/SubtaskSuggestions/SubtaskSuggestions.xcstrings, read from the repository. The
/// languages and placeholders are checked by scripts/ci/localization_coverage.py.
@Suite("Subtask suggestions strings")
struct SubtaskSuggestionsStringsTests {
    @Test("The catalog holds exactly the texts of the sheet")
    func sameKeys() throws {
        // Tests/OpenTodoFeaturesTests/TaskDetail/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let folder = root.appendingPathComponent("App/Shared/SubtaskSuggestions")
        let data = try Data(contentsOf: folder.appendingPathComponent("SubtaskSuggestions.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = Set(try #require(json["strings"] as? [String: Any]).keys)

        let source = try String(
            contentsOf: folder.appendingPathComponent("SubtaskSuggestionsSheet.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(
            pattern: #"(?:Text\(\s*|localized:\s*|wording\(\s*)"([^"]+)",\s*(?:(?:tableName|table):|locale\))"#)
        let used = try pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).map { match in
            String(source[try #require(Range(match.range(at: 1), in: source))])
                .replacingOccurrences(of: #"\\\((proposal\.title|source\.text)\)"#, with: "%@", options: .regularExpression)
                .replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%lld", options: .regularExpression)
        }
        #expect(used.count > 40)
        #expect(Set(used).subtracting(keys).isEmpty, "Missing: \(Set(used).subtracting(keys))")
        #expect(keys.subtracting(used).isEmpty, "Unused: \(keys.subtracting(used))")
    }
}
