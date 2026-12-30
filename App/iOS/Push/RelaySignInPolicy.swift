#if os(iOS)
import Foundation

/// The one HTTPS origin the push sign-in (``RelaySignIn``) may show, and the only session
/// cookie it hands on. Anything that does not match exactly is refused.
struct RelaySignInPolicy: Equatable {
    /// The cookie of an OpenTodo web session (docs/server-contract.md).
    static let sessionCookie = "opentodo_session"

    /// The origin's root page, where the sign-in starts.
    let url: URL
    /// Host and explicit port, for display.
    let displayName: String
    private let host: String
    private let port: Int

    /// `nil` unless `origin` is a plain HTTPS origin: no user info, path, query or fragment.
    init?(origin: String) {
        guard !origin.contains(where: { $0.isWhitespace || $0 == "\\" || $0 == "%" }),
            let url = URL(string: origin), url.path().isEmpty || url.path() == "/",
            url.query() == nil, url.fragment() == nil, let (host, port) = Self.endpoint(of: url),
            let root = URL(string: "/", relativeTo: url)?.absoluteURL
        else { return nil }
        self.url = root
        self.host = host
        self.port = port
        displayName = port == 443 ? host : "\(host):\(port)"
    }

    /// Whether `url` is a page of exactly this origin.
    func contains(_ url: URL?) -> Bool {
        guard let url, let (host, port) = Self.endpoint(of: url) else { return false }
        return host == self.host && port == self.port
    }

    /// Whether the web view may go to `url`. A frame inside a page may also be empty.
    func allows(_ url: URL?, inMainFrame: Bool) -> Bool {
        if !inMainFrame, let text = url?.absoluteString, text == "about:blank" || text == "about:srcdoc" {
            return true
        }
        return contains(url)
    }

    /// What the cookie store holds of the session.
    enum Session: Equatable {
        /// Not signed in yet.
        case missing
        /// This host's session cookie must not be used, for example because it lacks `Secure`.
        case unusable
        case valid(String)
    }

    /// The web session among `cookies`: one unexpired cookie, set for this host alone (not its
    /// subdomains) and the whole site, sent over HTTPS only, whose value is safe in a header.
    /// Cookies of other hosts are ignored, a parent domain's too.
    func session(in cookies: [HTTPCookie], now: Date = Date()) -> Session {
        let own = cookies.filter { cookie in
            let domain = cookie.domain.lowercased()
            guard cookie.name == Self.sessionCookie, domain == host || domain == "." + host else { return false }
            return cookie.expiresDate.map { $0 > now } ?? true
        }
        guard let cookie = own.first else { return .missing }
        guard own.count == 1, cookie.domain.lowercased() == host, cookie.path == "/", cookie.isSecure,
            Self.isSafeValue(cookie.value)
        else { return .unusable }
        return .valid(cookie.value)
    }

    /// The characters of an unquoted cookie value (RFC 6265, 4.1.1).
    private static func isSafeValue(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { (0x21...0x7E).contains($0) && !#"",;\"#.utf8.contains($0) }
    }

    private static func endpoint(of url: URL) -> (host: String, port: Int)? {
        guard url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil,
            let host = url.host()?.lowercased(), !host.isEmpty
        else { return nil }
        return (host, url.port ?? 443)
    }
}
#endif
