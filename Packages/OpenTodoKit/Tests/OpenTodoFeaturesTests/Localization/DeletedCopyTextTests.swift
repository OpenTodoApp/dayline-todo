import Foundation
import Testing

/// What Dayline says before signing out or switching accounts deletes the copy on this device.
/// That copy can be the last one of a project held back after a server restore (issue #81),
/// also with no unsent changes and after its message was dismissed. So every text says, in
/// every language, that projects on this device only are lost. Reads the views and the
/// String Catalogs from the repository.
@Suite("Texts before the copy on this device is deleted (issue #81)")
struct DeletedCopyTextTests {
    /// "projects that exist only on this device" in each language the app ships.
    static let onlyHere = [
        "ar": "أي مشاريع لا توجد إلا على هذا الجهاز",
        "de": "Projekte, die es nur auf diesem Gerät gibt",
        "en": "projects that exist only on this device",
        "es": "los proyectos que solo existan en este dispositivo",
        "fr": "les projets présents uniquement sur cet appareil",
        "hi": "केवल इस डिवाइस पर मौजूद प्रोजेक्ट",
        "it": "i progetti presenti solo su questo dispositivo",
        "ja": "このデバイスにしかないプロジェクト",
        "ko": "이 기기에만 있는 프로젝트",
        "nl": "projecten die alleen op dit apparaat staan",
        "pl": "projekty istniejące tylko na tym urządzeniu",
        "pt-BR": "projetos que existam apenas neste dispositivo",
        "ru": "проекты, которые есть только на этом устройстве",
        "tr": "yalnızca bu aygıtta bulunan projeler",
        "zh-Hans": "仅存在于此设备上的项目",
        "zh-Hant": "僅存在於此裝置上的專案",
    ]

    /// A view that explains the deletion, with the table and the number of its explanations.
    struct Source: Sendable, CustomTestStringConvertible {
        var view: String
        var catalog: String
        var texts: Int

        var testDescription: String { view }
    }

    static let sources = [
        // Changes unknown, some unsent, none unsent.
        Source(view: "SignIn/SignOutConfirmation.swift", catalog: "SignIn/SignIn.xcstrings", texts: 3),
        // The same three for another account and for one that couldn't be confirmed.
        Source(view: "SignIn/AccountSwitchConfirmation.swift", catalog: "SignIn/SignIn.xcstrings", texts: 6),
        // The footer below Sign Out….
        Source(view: "Workspaces/ServerSettings.swift", catalog: "Settings/Settings.xcstrings", texts: 1),
    ]

    @Test("Every explanation names projects on this device only, in every language and plural form", arguments: sources)
    func namesProjectsOnlyHere(_ source: Source) throws {
        let keys = try Self.explanations(in: source.view)
        #expect(keys.count == source.texts, "The explanations were found: \(keys)")
        let strings = try Self.strings(of: source.catalog)
        for key in keys {
            let localizations = try #require(
                strings[key]?["localizations"] as? [String: Any], "Not in the catalog: \(key)")
            #expect(Set(localizations.keys) == Set(Self.onlyHere.keys), "\(key)")
            for (language, phrase) in Self.onlyHere {
                let forms = Self.values(in: localizations[language])
                #expect(!forms.isEmpty, "\(language): \(key)")
                for form in forms {
                    #expect(form.contains(phrase), "\(language): \(form)")
                }
            }
        }
    }

    @Test("A sign-in that couldn't be confirmed is never called another OpenTodo account")
    func unconfirmedIdentity() throws {
        let strings = try Self.strings(of: "SignIn/SignIn.xcstrings")
        let keys = try Self.explanations(in: "SignIn/AccountSwitchConfirmation.swift")
        let unconfirmed = keys.filter { $0.contains("couldn't be confirmed") }
        #expect(unconfirmed.count == 3)
        // Every language keeps the product name in "another OpenTodo account".
        for key in keys {
            for form in Self.values(in: strings[key]?["localizations"]) {
                #expect(form.contains("OpenTodo") == !unconfirmed.contains(key), "\(form)")
            }
        }
    }

    // MARK: - Reading the repository

    /// App/Shared, six path components above Tests/OpenTodoFeaturesTests/Localization/.
    private static let shared: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("App/Shared")
    }()

    /// The catalog keys of the explanations in `view`: its string literals that tell what the
    /// deletion takes along.
    private static func explanations(in view: String) throws -> [String] {
        let source = try String(contentsOf: shared.appendingPathComponent(view), encoding: .utf8)
        return source.split(separator: "\n").compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("\""), line.hasSuffix("\","),
                ["Signing out deletes", "If you sign out now", "Switching "].contains(where: { line.contains($0) })
            else { return nil }
            return line.dropFirst().dropLast(2)
                .replacingOccurrences(of: "\\(request.unsentChangeCount)", with: "%lld")
        }
    }

    private static func strings(of catalog: String) throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: shared.appendingPathComponent(catalog))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(json["strings"] as? [String: [String: Any]])
    }

    /// Every text below `node`: the plain one, or all plural forms.
    private static func values(in node: Any?) -> [String] {
        guard let node = node as? [String: Any] else { return [] }
        return node.flatMap { key, child in
            if key == "value", let text = child as? String { return [text] }
            return values(in: child)
        }
    }
}
