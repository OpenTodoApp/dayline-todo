import Foundation
import Testing

/// App/Shared/Ramble/Ramble.xcstrings, read from the repository. The languages and placeholders
/// are checked by scripts/ci/localization_coverage.py.
@Suite("Ramble strings")
struct RambleStringsTests {
    @Test("The catalog holds exactly the texts of Ramble")
    func sameKeys() throws {
        // Tests/OpenTodoFeaturesTests/Ramble/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("App/Shared/Ramble/Ramble.xcstrings"))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let keys = Set(try #require(json["strings"] as? [String: Any]).keys)

        // The last three hold the Quick Add chip's hint and the undo step's names.
        let files = [
            "App/Shared/Ramble/RambleSheet.swift", "App/Shared/Ramble/RambleReview.swift",
            "App/Shared/Ramble/RambleWording.swift", "App/Shared/QuickAdd/QuickAddView.swift",
            "App/iOS/StatusViews.swift", "App/macOS/MacUndo.swift",
        ]
        let string = #""((?:[^"\\]|\\.)*)""#
        let patterns = try [
            NSRegularExpression(pattern: string + #"\s*,\s*table(?:Name)?:\s*"Ramble""#),
            NSRegularExpression(pattern: #"wording\(\s*"# + string),
        ]
        var used: Set<String> = []
        for file in files {
            let source = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for match in patterns.flatMap({ $0.matches(in: source, range: NSRange(source.startIndex..., in: source)) }) {
                let key = String(source[try #require(Range(match.range(at: 1), in: source))])
                used.insert(
                    key.replacingOccurrences(
                        of: #"\\\((?:count|model\.leftOutCount|RambleProposals\.\w+)\)"#, with: "%lld",
                        options: .regularExpression
                    ).replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression))
            }
        }
        #expect(used.count > 60)
        #expect(used.subtracting(keys).isEmpty, "Missing: \(used.subtracting(keys))")
        #expect(keys.subtracting(used).isEmpty, "Unused: \(keys.subtracting(used))")
    }
}
