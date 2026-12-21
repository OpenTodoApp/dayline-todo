import Foundation
import Testing
@testable import OpenTodoFeatures

/// The privacy policy's address and the notices of the code that ships in the app.
@Suite("Legal information")
struct LegalInformationTests {
    /// Packages/OpenTodoKit, four levels up from Tests/OpenTodoFeaturesTests/Settings/.
    private static let package: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url
    }()

    @Test("The privacy policy is the website's page")
    func privacyPolicy() {
        #expect(PrivacyPolicy.url?.absoluteString == "https://dayline-todo.app/privacy")
        let page = Self.package.appendingPathComponent("../../website/privacy.html").standardizedFileURL
        #expect(FileManager.default.fileExists(atPath: page.path))
    }

    @Test("Every package that ships has its notice")
    func everyDependency() throws {
        let expression = try NSRegularExpression(pattern: #"\.package\(\s*(?:url|path): "[^"]*/([^"/]+)""#)
        let names = try ["Package.swift", "Vendor/GRDB.swift/Package.swift"].flatMap { path in
            let manifest = try String(contentsOf: Self.package.appendingPathComponent(path), encoding: .utf8)
            return expression.matches(in: manifest, range: NSRange(manifest.startIndex..., in: manifest)).compactMap {
                Range($0.range(at: 1), in: manifest).map {
                    String(manifest[$0]).replacingOccurrences(of: ".git", with: "")
                }
            }
        }
        #expect(names.contains("swift-snapshot-testing"), "The manifest is read: \(names)")
        // Only the tests use it; it is in no app.
        #expect(Set(names).subtracting(["swift-snapshot-testing"]) == Set(ThirdPartyNotice.all.map(\.name)))
    }

    @Test("The notice has its copyright, permission and warranty parts")
    func grdb() throws {
        let notice = ThirdPartyNotice.grdb
        #expect(notice.licence == "MIT")
        #expect(notice.text.hasPrefix("Copyright (C) 2015-2025 Gwendal Roué\n\nPermission is hereby granted, free of charge"))
        #expect(notice.text.contains("The above copyright notice and this permission notice shall be included"))
        #expect(notice.text.contains("WITHOUT WARRANTY OF ANY KIND"))
        let file = Self.package.appendingPathComponent("Vendor/GRDB.swift/LICENSE")
        let original = try String(contentsOf: file, encoding: .utf8)
        #expect(notice.text == original.trimmingCharacters(in: .newlines))
    }

    @Test("The app and the embedded library carry both notices")
    func sqlCipher() throws {
        let notice = ThirdPartyNotice.sqlCipher
        let file = Self.package.appendingPathComponent("Vendor/GRDB.swift/GRDB/ThirdPartyNotices.txt")
        let bundled = try String(contentsOf: file, encoding: .utf8)
        #expect(bundled.contains(ThirdPartyNotice.grdb.text))
        #expect(bundled.contains(notice.text))
        #expect(notice.text.hasPrefix("Copyright (c) 2025, ZETETIC LLC"))
        #expect(notice.text.contains("Redistributions in binary form"))
        #expect(notice.text.hasSuffix("EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE."))
        let checkout = Self.package.appendingPathComponent(".build/checkouts/SQLCipher.swift/LICENSE.md")
        if let original = try? String(contentsOf: checkout, encoding: .utf8) {
            #expect(original.contains(notice.text))
        }
    }
}
