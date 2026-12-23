import Foundation

/// A read-only projection of the task's whole-value origin register. The original
/// stays in sync storage, including fields this version does not understand.
public enum TaskOrigin: Equatable, Sendable {
    case absent
    case encrypted
    case source(Source)

    public enum Kind: String, Decodable, Sendable {
        case url, email, issue, `import`, obsidian, form, note
    }

    public struct Source: Equatable, Sendable {
        public let kind: Kind
        public let title: String?
        /// Issue reference, provider or app name, independent of the destination.
        public let reference: String?
        public let webURL: URL?
        /// The place in another app the task came from (docs/app-links.md). It opens only when
        /// the account's list allows it (``AppLinkSettings``), and stays text otherwise.
        public let appLink: AppLink?
    }

    private struct Wire: Decodable {
        let kind: Kind
        let title: String?
        let provider: String?
        let id: String?
        let url: String?
    }

    public init(register: Data) {
        let decoder = JSONDecoder()
        if let text = try? decoder.decode(String.self, from: register), EncryptedValue.isEncrypted(text) {
            self = .encrypted
            return
        }
        guard let value = try? decoder.decode(Wire.self, from: register) else {
            self = .absent
            return
        }
        if [value.title, value.provider, value.id, value.url].contains(where: {
            EncryptedValue.isEncrypted($0?.trimmingCharacters(in: .whitespacesAndNewlines))
        }) {
            self = .encrypted
            return
        }
        let url = value.url.flatMap(Self.webURL)
        let appLink = value.url.flatMap(AppLink.init)
        let provider = Self.label(value.provider, limit: 32)
        let reference: String?
        if value.kind == .issue, let id = Self.label(value.id, limit: 512) {
            reference = [provider, id].compactMap { $0 }.joined(separator: " ")
        } else if value.kind == .url, let appLink {
            // The app it opens in, whatever the provider says it is.
            reference = Self.label(value.id, limit: 512) ?? appLink.appName
        } else if value.kind == .url, url == nil, let raw = value.url,
            let scheme = URLComponents(string: raw)?.scheme?.lowercased(), scheme != "http", scheme != "https"
        {
            reference = provider ?? Self.label(scheme, limit: 32)
        } else {
            reference = provider
        }
        self = .source(
            Source(
                kind: value.kind, title: Self.label(value.title, limit: 500), reference: reference, webURL: url,
                appLink: appLink))
    }

    private static func label(_ value: String?, limit: Int) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty, text.unicodeScalars.count <= limit,
            !text.unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.properties.generalCategory == .control })
        else { return nil }
        return text
    }

    private static func hasInvisibleCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            $0.properties.isDefaultIgnorableCodePoint || CharacterSet.controlCharacters.contains($0)
        }
    }

    /// Origins can be supplied by another user in a shared project. Show the real
    /// host alongside the supplied title, and only hand validated web links to the OS.
    private static func webURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2_048, !raw.contains("\\"), !raw.contains(where: \.isWhitespace),
            !hasInvisibleCharacters(raw), let decoded = raw.removingPercentEncoding,
            !hasInvisibleCharacters(decoded),
            let parts = URLComponents(string: raw, encodingInvalidCharacters: false),
            let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
            parts.user == nil, parts.password == nil,
            let host = parts.percentEncodedHost, !host.isEmpty, !host.contains("%"),
            parts.port.map({ (1...65_535).contains($0) }) ?? true
        else { return nil }
        return parts.url
    }
}
