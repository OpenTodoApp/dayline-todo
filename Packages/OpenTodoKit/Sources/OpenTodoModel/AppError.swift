import Foundation

/// Every failure the app reports, classified into exactly one case.
///
/// These are exactly the cases of the error taxonomy in docs/architecture.md. The API
/// layer (WP-20) does the classification using the signals in docs/cloudflare.md;
/// WP-05 verifies those signals against the real test server. Every screen maps each
/// case to the messages in docs/design.md.
///
/// Associated values never contain credentials, hostnames, task content or other
/// personal data. A `cf-ray` ID alone may be kept for diagnostics (docs/cloudflare.md).
public enum AppError: Error, Hashable, Sendable, Codable {
    /// No network: URLError not-connected, or the network path is unsatisfied.
    case offline
    /// No secure connection: the server's certificate is expired, untrusted or for another
    /// host, or the TLS handshake failed. Somebody who hosts their own server can fix the
    /// certificate; behind a captive portal or an intercepting proxy it goes away by itself,
    /// so it is transient like ``offline``.
    case certificate
    /// The tunnel or the origin behind it is down: HTTP 530 / Cloudflare error 1033,
    /// or 502/503/504 with a Cloudflare error page.
    case tunnelUnavailable(cfRay: String? = nil)
    /// HTTP 524 from Cloudflare's edge, or a client timeout.
    case timeout(cfRay: String? = nil)
    /// Cloudflare Access wants a login: a redirect to the Access login, or an Access
    /// login page where JSON was expected.
    case accessGate
    /// `accessGate` after the Access credential previously worked.
    case accessExpired
    /// 403 from Cloudflare Access (Cloudflare HTML, not an OpenTodo JSON error).
    case accessDenied(cfRay: String? = nil)
    /// A Cloudflare browser challenge (`cf-mitigated: challenge` or a challenge page).
    /// The server owner must add a WAF skip rule for the API paths.
    case challenge(cfRay: String? = nil)
    /// OpenTodo rejected a token that was never accepted: 401 with the OpenTodo JSON
    /// error envelope (`{"error":{"code":"unauthorized",…}}`). A `cf-ray` header alone
    /// does not make a response a Cloudflare one (server-contract.md, "401 and 403").
    case unauthorized
    /// OpenTodo rejected a token that previously worked (401 or 403).
    case expired
    /// The token is valid but may not sync: OpenTodo answered 403 `insufficient_scope`
    /// (a `read` or `agent` token) or `token_restricted` (a token limited to
    /// workspaces). The remedy is a Full token for all workspaces (server-contract.md,
    /// "Scopes"; issue #51, a contract change).
    case insufficientScope
    /// HTTP 429. `retryAfter` is the delay from the Retry-After header in seconds,
    /// if the server sent one.
    case rateLimited(retryAfter: TimeInterval? = nil)
    /// A 5xx response from OpenTodo itself (not a Cloudflare error page).
    case server(statusCode: Int)
    /// The response did not decode, or the server version is below the supported
    /// minimum. Both versions are shown to the user when they are known.
    case contract(serverVersion: String? = nil, minimumVersion: String? = nil)

    /// The Cloudflare `cf-ray` ID, if one was captured. Safe for diagnostics.
    public var cfRay: String? {
        switch self {
        case let .tunnelUnavailable(ray), let .timeout(ray),
             let .accessDenied(ray), let .challenge(ray):
            ray
        default:
            nil
        }
    }

    /// `true` when the user has to sign in again (OpenTodo or Cloudflare Access)
    /// before syncing can continue. Background work pauses instead of retrying.
    public var requiresSignIn: Bool {
        switch self {
        case .accessGate, .accessExpired, .unauthorized, .expired, .insufficientScope: true
        default: false
        }
    }

    /// `true` when the error is a verdict on the OpenTodo API token. Before the sign-in asks
    /// for one there is no token to judge, so the sign-in words it as the server's refusal.
    public var concernsAPIToken: Bool {
        switch self {
        case .unauthorized, .expired, .insufficientScope: true
        default: false
        }
    }

    /// `true` when retrying later, without user action, may succeed.
    public var isTransient: Bool {
        switch self {
        case .offline, .certificate, .tunnelUnavailable, .timeout, .rateLimited, .server: true
        default: false
        }
    }
}
