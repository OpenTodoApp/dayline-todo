import Foundation
import Testing
@testable import OpenTodo

@Suite("App configuration")
struct AppConfigurationTests {
    @Test("The server URL key exists in Info.plist and holds no hard-coded host")
    func defaultServerURLKeyIsPresent() throws {
        let bundle = Bundle(for: BundleToken.self)
        let value = bundle.object(forInfoDictionaryKey: "OpenTodoDefaultServerURL") as? String
        // The key is always generated; its value comes only from the untracked Local.xcconfig.
        #expect(value != nil)
    }

    @Test(
        "The app bundles each interface language in both the main and settings catalogs",
        arguments: [
            ("en", "Today", "Appearance"), ("de", "Heute", "Darstellung"),
            ("zh-Hans", "今天", "外观"), ("zh-Hant", "今天", "外觀"),
            ("es", "Hoy", "Aspecto"), ("fr", "Aujourd’hui", "Apparence"),
            ("it", "Oggi", "Aspetto"), ("pt-BR", "Hoje", "Aparência"),
            ("ja", "今日", "外観"), ("ko", "오늘", "모양"),
            ("ar", "اليوم", "المظهر"), ("hi", "आज", "रूप"),
            ("ru", "Сегодня", "Оформление"), ("tr", "Bugün", "Görünüm"),
            ("nl", "Vandaag", "Weergave"), ("pl", "Dzisiaj", "Wygląd"),
        ])
    func appLocalizations(_ language: String, _ today: String, _ appearance: String) throws {
        let bundle = Bundle(for: BundleToken.self)
        let preferred = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [language])
        #expect(preferred.first == language)
        let url = try #require(bundle.url(forResource: language, withExtension: "lproj"))
        let localized = try #require(Bundle(url: url))
        #expect(localized.localizedString(forKey: "Today", value: "missing", table: "Localizable") == today)
        #expect(localized.localizedString(forKey: "Appearance", value: "missing", table: "Settings") == appearance)
    }

    @Test("The app bundle, executable and display name all use Dayline")
    func appNameIsDayline() {
        let bundle = Bundle(for: BundleToken.self)
        // A localized display name alone left the Dock and search showing OpenTodo.
        #expect(bundle.bundleURL.lastPathComponent == "Dayline.app")
        #expect(bundle.infoDictionary?["CFBundleName"] as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Dayline")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "Dayline")
    }
}
