import Foundation
import OpenTodoAPI

/// The base address of an OpenTodo server, as entered at sign-in and normalised.
///
/// HTTP is accepted only for an explicitly local server. Normalising means:
/// surrounding whitespace is removed, `https://` is added when no scheme was typed,
/// the host is lowercased, the default port, a query, a fragment and trailing slashes
/// are dropped, and a pasted API path (`/api/v1`) is cut off, so the same server is
/// always stored the same way.
public struct ServerAddress: Hashable, Sendable, Codable, CustomStringConvertible {
    /// The normalised URL, for example `https://opentodo.example.com`.
    public let url: URL

    /// Why a typed address was not accepted.
    public enum Problem: Error, Hashable, Sendable {
        /// Nothing was typed.
        case empty
        /// The address cannot use HTTP under the local-network policy.
        case notHTTPS
        /// Not an address the app can use (no host, another scheme, user info, spaces).
        case invalid
    }

    /// Parses and normalises what the user typed.
    public init(parsing input: String) throws(Problem) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw .empty }
        let http = trimmed.prefix(7).lowercased() == "http://"
        if http && !LocalHTTP.allows(trimmed) { throw .notHTTPS }
        guard !trimmed.contains(where: \.isWhitespace) else { throw http ? .notHTTPS : .invalid }

        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard var components = URLComponents(string: withScheme) else { throw http ? .notHTTPS : .invalid }
        guard http || components.scheme?.lowercased() == "https" else { throw .invalid }
        guard let host = components.host, !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix(".") else {
            throw .invalid
        }
        guard components.user == nil, components.password == nil else { throw .invalid }

        components.scheme = http ? "http" : "https"
        // An IPv6 zone identifies a case-sensitive interface.
        if !host.contains("%") { components.host = host.lowercased() }
        if components.port == (http ? 80 : 443) { components.port = nil }
        components.query = nil
        components.fragment = nil
        components.path = Self.normalisedPath(components.path)

        guard let url = components.url else { throw http ? .notHTTPS : .invalid }
        if http && !LocalHTTP.allows(url.absoluteString) { throw .notHTTPS }
        self.url = url
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        // JSON stores URL as a string. Inspect that spelling before URL decodes the host.
        if let text = try? values.decode(String.self, forKey: .url),
            text.prefix(7).lowercased() == "http://", !LocalHTTP.allows(text)
        { throw Problem.notHTTPS }
        let url = try values.decode(URL.self, forKey: .url)
        guard ServerConfiguration(baseURL: url) != nil else { throw Problem.invalid }
        self.url = url
    }

    public var usesHTTP: Bool { url.scheme?.lowercased() == "http" }

    /// Keep the address parseable when the field is submitted again. Hide only the
    /// default HTTPS scheme, keeping IPv6 brackets and any explicit HTTP scheme.
    public var signInText: String {
        usesHTTP ? url.absoluteString : String(url.absoluteString.dropFirst("https://".count))
    }

    /// The address for display, without the scheme.
    public var displayName: String {
        var text = url.host() ?? url.absoluteString
        if let port = url.port { text += ":\(port)" }
        let path = url.path()
        if !path.isEmpty, path != "/" { text += path }
        return text
    }

    public var description: String { url.absoluteString }

    private static func normalisedPath(_ path: String) -> String {
        var path = path
        while path.hasSuffix("/") { path.removeLast() }
        let apiPath = "/api/v1"
        if path.lowercased().hasSuffix(apiPath) {
            path.removeLast(apiPath.count)
            while path.hasSuffix("/") { path.removeLast() }
        }
        return path
    }
}
