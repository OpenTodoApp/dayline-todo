#if os(iOS)
import Foundation

/// A plain `https://host[:port]` in the one spelling a browser would send as `Origin`, so two
/// of them are the same address exactly when their texts are equal. One trailing slash is
/// dropped. Everything else is refused: other schemes, capitals, a default port, user info,
/// a path, a query, a fragment, escapes and characters outside ASCII.
struct RelayOrigin: Sendable, Equatable {
    let value: String

    init?(_ raw: String) {
        let scheme = "https://"
        let text = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-_:[]".utf8)
        guard text.hasPrefix(scheme), text.utf8.dropFirst(scheme.utf8.count).allSatisfy(allowed.contains),
            let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty, parts.port != 443
        else { return nil }
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard text == scheme + name + (parts.port.map { ":\($0)" } ?? "") else { return nil }
        value = text
    }
}

/// The parts of an answer the relay client reads.
struct RelayReply: Sendable {
    var status: Int
    var retryAfter: String?
    var body = Data()

    /// The code in the server's `{"error": {"code", "message"}}`.
    var errorCode: String? {
        struct Envelope: Decodable {
            struct Detail: Decodable { let code: String }
            let error: Detail
        }
        return try? JSONDecoder().decode(Envelope.self, from: body).error.code
    }

    /// The error for a refusal that means the same on every route.
    var refusal: RelayClientError {
        switch (status, errorCode) {
        case (403, "relay-off"): .relayDisabled
        case (429, _): .rateLimited(retryAfter: retryAfter.flatMap { Int($0) }.map { min(max($0, 1), 86_400) })
        case (502, "relay-unreachable"): .relayUnreachable
        default: .http(status)
        }
    }
}

/// Sends one request and returns the answer as it arrived, a redirect included.
protocol RelayTransport: Sendable {
    func send(_ request: URLRequest) async throws -> RelayReply
}

/// Builds the requests to one server, each with exactly one credential.
struct RelayEndpoint: Sendable {
    enum Credential: Sendable {
        case session(String)
        case due(String)
    }

    let server: RelayOrigin
    let transport: any RelayTransport

    func send(
        _ method: String, _ path: String, as credential: Credential, body: Data? = nil
    ) async throws -> RelayReply {
        guard let url = URL(string: server.value + "/api/v1/" + path) else { throw RelayClientError.invalidServer }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        switch credential {
        case .session(let cookie):
            request.setValue("opentodo_session=" + cookie, forHTTPHeaderField: "Cookie")
            // The server refuses a write with a cookie from another origin.
            request.setValue(server.value, forHTTPHeaderField: "Origin")
        case .due(let token):
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        do {
            return try await transport.send(request)
        } catch let error as RelayClientError {
            throw error
        } catch {
            // A URLError names the address it failed for. Only its code goes on.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw RelayClientError.network((error as? URLError)?.code ?? .unknown)
        }
    }
}

/// `URLSession` without cookies, credentials, caches or redirects of its own.
final class DirectRelayTransport: RelayTransport {
    /// As for the app's other small answers (docs/architecture.md, "HTTP response body budgets").
    static let bodyLimit = 1_024 * 1_024

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // The server itself waits up to 10 seconds for the relay.
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return configuration
    }

    private let session = URLSession(configuration: configuration)

    deinit {
        session.invalidateAndCancel()
    }

    @concurrent
    func send(_ request: URLRequest) async throws -> RelayReply {
        let (bytes, response) = try await session.bytes(for: request, delegate: RelayRedirectRefusal())
        guard let http = response as? HTTPURLResponse, http.url == request.url,
            http.expectedContentLength <= Self.bodyLimit
        else {
            bytes.task.cancel()
            throw RelayClientError.invalidResponse
        }
        var body = Data()
        for try await byte in bytes {
            guard body.count < Self.bodyLimit else {
                bytes.task.cancel()
                throw RelayClientError.invalidResponse
            }
            body.append(byte)
        }
        return RelayReply(
            status: http.statusCode, retryAfter: http.value(forHTTPHeaderField: "Retry-After"), body: body)
    }
}

/// Answers every redirect with "no", so that the 3xx itself is the answer.
final class RelayRedirectRefusal: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
#endif
