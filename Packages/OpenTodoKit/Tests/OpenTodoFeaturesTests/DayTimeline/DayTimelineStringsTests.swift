import Foundation
import OpenTodoFeatures
import Testing

/// The timeline's String Catalog (App/Shared/DayTimeline/Timeline.xcstrings, issue #68):
/// English and German text for every key.
@Suite("Day timeline strings")
struct DayTimelineStringsTests {
    /// `key → language → value` of the catalog, from the repository root.
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/DayTimeline/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("App/Shared/DayTimeline/\(DayTimelineStrings.table).xcstrings")
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }()

    @Test("Every string has English and German text, with the key's placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/DayTimeline/Timeline.xcstrings is readable")
        #expect(!catalog.isEmpty)
        func placeholders(_ text: String) -> [Int] {
            ["%@", "%lld"].map { text.components(separatedBy: $0).count - 1 }
        }
        for (key, values) in catalog {
            #expect(values["en"] == key, "\(key) has its English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            #expect(placeholders(values["de"] ?? "") == placeholders(key), "\(key) in German")
        }
    }
}
