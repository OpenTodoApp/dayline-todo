import Foundation
import Testing

/// The product is Dayline. "OpenTodo" names the server, its web app, its accounts and its
/// tokens, never the app. Reads the String Catalogs and the project from the repository.
@Suite("Product name")
struct ProductNameTests {
    /// The repository root, six path components above Tests/OpenTodoFeaturesTests/Localization/.
    private static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url
    }()

    /// What may follow or surround "OpenTodo" in a text.
    private static let serverSide = [
        "OpenTodo server", "OpenTodo Server", "OpenTodo-Server", "OpenTodo web app", "OpenTodo-Web-App",
        "OpenTodo account", "OpenTodo-Konto", "OpenTodo API", "OpenTodo-API", "OpenTodo token", "OpenTodo-Token",
        // The OpenTodo project Dayline belongs to and adapts logic from (Settings › Licences).
        "OpenTodo organisation", "OpenTodo-Organisation", "adapted from OpenTodo", "aus OpenTodo übernommen",
        // The server's own pages and code.
        "open OpenTodo at in your browser", "du OpenTodo im Browser",
        "Full access in OpenTodo", "all workspaces in OpenTodo", "in OpenTodo ein Token",
        "API-Pfade von OpenTodo", "labels you create in OpenTodo", "Labels, die du in OpenTodo anlegst",
        "OpenTodo 服务器", "OpenTodo 网页版", "OpenTodo 账户", "OpenTodo 令牌", "OpenTodo 组织",
        "改编自 OpenTodo", "在浏览器中打开 OpenTodo", "在 OpenTodo 中创建",
        "servidor OpenTodo", "servidores OpenTodo", "app web de OpenTodo", "cuenta de OpenTodo",
        "token de OpenTodo", "API de OpenTodo", "organización OpenTodo", "adaptada de OpenTodo",
        "abres OpenTodo en tu navegador", "Full access en OpenTodo", "espacios de trabajo en OpenTodo",
        "etiquetas que crees en OpenTodo",
        "serveur OpenTodo", "serveurs OpenTodo", "app web OpenTodo", "compte OpenTodo",
        "jeton OpenTodo", "API OpenTodo", "organisation OpenTodo", "adaptée d’OpenTodo",
        "ouvrez OpenTodo dans votre navigateur", "Full access dans OpenTodo", "dans OpenTodo un jeton",
        "créez dans OpenTodo",
        "server OpenTodo", "app web di OpenTodo", "account OpenTodo", "token OpenTodo",
        "API di OpenTodo", "organizzazione OpenTodo", "adattata da OpenTodo",
        "apri OpenTodo nel browser", "Crea in OpenTodo un token", "etichette che crei in OpenTodo",
        "Servidor OpenTodo", "app web do OpenTodo",
        "conta OpenTodo", "token do OpenTodo", "organização OpenTodo", "adaptada do OpenTodo",
        "abre o OpenTodo no navegador", "API do OpenTodo", "Full access no OpenTodo",
        "espaços de trabalho no OpenTodo", "você criar no OpenTodo",
        "OpenTodo サーバ", "OpenTodo アカウント", "OpenTodo の Web アプリ", "OpenTodo のトークン",
        "OpenTodo Organization", "OpenTodo から採用", "ブラウザで OpenTodo を開く",
        "OpenTodo で Full access", "OpenTodo ですべてのワークスペース", "OpenTodo で作成したプロジェクト",
        "OpenTodo 서버", "OpenTodo 웹 앱", "OpenTodo 계정", "OpenTodo 토큰", "OpenTodo 조직",
        "OpenTodo에서 가져왔습니다", "브라우저에서 OpenTodo를 열", "OpenTodo에서 Full access",
        "OpenTodo에서 모든 작업 공간", "OpenTodo에서 만든 프로젝트",
        "OpenTodo 伺服器", "OpenTodo 網頁 App", "OpenTodo 帳號", "OpenTodo 權杖", "OpenTodo 組織",
        "改編自 OpenTodo", "在瀏覽器中打開 OpenTodo", "在 OpenTodo 中建立",
        "خادم OpenTodo", "خوادم OpenTodo", "حساب OpenTodo", "تطبيق الويب OpenTodo",
        "رمز OpenTodo", "رمز API لـ OpenTodo", "رمز API الخاص بـ OpenTodo", "مؤسسة OpenTodo",
        "مقتبس من OpenTodo", "تفتح به OpenTodo في متصفحك", "Full access في OpenTodo",
        "مساحات العمل في OpenTodo", "تنشئها في OpenTodo",
        "OpenTodo सर्वर", "OpenTodo वेब ऐप", "OpenTodo अकाउंट", "OpenTodo टोकन",
        "OpenTodo संगठन", "लॉजिक OpenTodo से लिया", "ब्राउज़र में OpenTodo खोलते",
        "OpenTodo में Full access", "OpenTodo में सभी वर्कस्पेस", "OpenTodo में जो प्रोजेक्ट",
        "сервер OpenTodo", "сервера OpenTodo", "серверу OpenTodo", "сервером OpenTodo", "сервере OpenTodo",
        "серверов OpenTodo", "токен OpenTodo", "веб-приложение OpenTodo", "веб-приложения OpenTodo",
        "веб-приложении OpenTodo", "учетной записи OpenTodo", "учетную запись OpenTodo",
        "организации OpenTodo", "заимствована из OpenTodo", "открываете OpenTodo в браузере",
        "Создайте в OpenTodo токен", "создаете в OpenTodo",
        "OpenTodo sunucu", "OpenTodo Sunucunuz", "OpenTodo web uygulama", "OpenTodo belirteci",
        "OpenTodo hesabı", "OpenTodo organizasyon", "OpenTodo’dan uyarlan", "OpenTodo’yu tarayıcı",
        "OpenTodo’da oluşturdu", "OpenTodo’da tüm çalışma", "OpenTodo’da Full access",
        "OpenTodo-server", "OpenTodo-webapp", "OpenTodo-account", "OpenTodo-token", "OpenTodo-organisatie",
        "overgenomen van OpenTodo", "API-paden van OpenTodo", "OpenTodo in je browser",
        "Maak in OpenTodo een token", "in OpenTodo maakt",
        "serwer OpenTodo", "serwera OpenTodo", "serwerem OpenTodo", "serwerze OpenTodo", "serwerów OpenTodo",
        "konta OpenTodo", "token OpenTodo", "aplikacji internetowej OpenTodo", "organizacji OpenTodo",
        "zaadaptowana z OpenTodo", "otwierasz OpenTodo w przeglądarce", "Utwórz w OpenTodo token",
        "utworzone w OpenTodo",
    ]

    private struct Entry {
        var place: String
        var text: String
    }

    /// Every translation in the app, the extensions, the Watch app and the packages.
    private static func texts() throws -> [Entry] {
        var entries: [Entry] = []
        for folder in ["App", "Extensions", "Watch", "Packages/OpenTodoKit/Sources"] {
            let files = FileManager.default.enumerator(
                at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "xcstrings" else { continue }
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
                for (key, entry) in json?["strings"] as? [String: [String: Any]] ?? [:] {
                    for text in values(in: entry["localizations"] as Any) {
                        entries.append(Entry(place: "\(file.lastPathComponent): \(key)", text: text))
                    }
                }
            }
        }
        return entries
    }

    private static func values(in json: Any) -> [String] {
        guard let object = json as? [String: Any] else { return [] }
        return object.flatMap { key, value in
            if key == "value", let text = value as? String { return [text] }
            return values(in: value)
        }
    }

    @Test("No text calls the app OpenTodo")
    func appName() throws {
        let entries = try Self.texts()
        #expect(entries.count > 1_000)
        for entry in entries where entry.text.contains("OpenTodo") {
            let rest = Self.serverSide.reduce(entry.text) { $0.replacingOccurrences(of: $1, with: "") }
            #expect(!rest.contains("OpenTodo"), "\(entry.place): \(entry.text)")
        }
    }

    @Test("Where the position stays is true on iPad too")
    func deviceWording() throws {
        for entry in try Self.texts() where entry.text.contains("iPhone") {
            for phrase in ["stays on this iPhone", "Only on this iPhone", "bleibt auf diesem iPhone", "Nur auf diesem iPhone"] {
                #expect(!entry.text.contains(phrase), "\(entry.place): \(entry.text)")
            }
        }
        let plist = try String(contentsOf: Self.root.appendingPathComponent("Config/OpenTodo-Info.plist"), encoding: .utf8)
        #expect(!plist.contains("on this iPhone"))
    }

    @Test("Location reminders name no iPhone system on iPad, where they are set up too")
    func locationSystemWording() throws {
        let location = try Self.texts().filter { $0.place.hasPrefix("LocationReminders.xcstrings:") }
        #expect(!location.isEmpty)
        for entry in location {
            #expect(!entry.text.contains("iOS"), "\(entry.place): \(entry.text)")
        }
    }

    @Test("Every shipping target is named Dayline")
    func displayNames() throws {
        let project = try String(contentsOf: Self.root.appendingPathComponent("project.yml"), encoding: .utf8)
        let names = project.split(separator: "\n").filter { $0.contains("INFOPLIST_KEY_CFBundleDisplayName:") }
            .compactMap { $0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) }
        // App, Watch app, widgets, Share extension and Watch complication; DesignLab never ships.
        #expect(names.filter { $0 == "Dayline" }.count == 5)
        #expect(names.filter { $0 != "Dayline" } == ["DesignLab"])
    }
}
