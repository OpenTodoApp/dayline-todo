#if os(iOS)
import Foundation
import Testing
@testable import OpenTodo

/// The network side of opt-in iPhone push against scripted answers of OpenTodo 1.34.0. Nothing
/// here opens a connection.
@Suite("Push relay client")
struct RelayClientTests {
    private static let server = "https://todo.example.test:8443"
    private static let relay = "https://push.example.test"
    private static let device = "opentodo-apple:5f0c2a7e-1f0b-4c0e-8a55-2d1c6b7a9e01"
    private static let registrationID = "0b9d4d3e-7c61-4d6e-9a51-3f3f0f7c1a11"
    private static let dueToken = String(repeating: "aZ0-_", count: 8) + "abc"
    private static let deviceToken = Data(repeating: 0xab, count: 32)

    private let wire = Wire()

    private func client(relay: String = relay, cookie: String = "session") throws -> RelayClient {
        try RelayClient(server: Self.server, relay: relay, userID: "owner", sessionCookie: cookie, transport: wire)
    }

    private func register(_ client: RelayClient, dueToken: String? = dueToken) async throws -> RelayRegistration {
        try await client.register(
            deviceID: Self.device, token: Self.deviceToken, environment: "production", dueToken: dueToken)
    }

    private static func registration(
        id: String = registrationID, device: String = device, content: Bool = false,
        expires: String = "2000000000000"
    ) -> String {
        """
        {"registration":{"id":"\(id)","deviceId":"\(device)","includeContent":\(content),\
        "expiresAt":\(expires),"createdAt":1}}
        """
    }

    @Test("Registering checks the account and the relay first, then sends the device once")
    func registers() async throws {
        await wire.ready()
        await wire.add(201, Self.registration())
        let result = try await register(client())
        #expect(result.id == Self.registrationID && result.expiresAt == 2_000_000_000_000)

        let requests = await wire.requests
        try #require(requests.count == 3)
        #expect(requests.map(\.httpMethod) == ["GET", "GET", "POST"])
        #expect(
            requests.map { $0.url?.absoluteString } == [
                Self.server + "/api/v1/me", Self.server + "/api/v1/settings/push/apple-relay",
                Self.server + "/api/v1/push/apple",
            ])
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "Cookie") == "opentodo_session=session")
            #expect(request.value(forHTTPHeaderField: "Origin") == Self.server)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(!request.httpShouldHandleCookies)
        }
        let body = try #require(requests[2].httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(fields.keys) == ["deviceId", "token", "environment", "dueToken", "includeContent"])
        #expect(fields["deviceId"] as? String == Self.device)
        #expect(fields["token"] as? String == String(repeating: "ab", count: 32))
        #expect(fields["environment"] as? String == "production")
        #expect(fields["dueToken"] as? String == Self.dueToken)
        #expect(fields["includeContent"] as? Bool == false)
    }

    @Test("A renewal sends no due token, and an unknown one asks for a new registration")
    func renews() async throws {
        await wire.ready()
        await wire.add(201, Self.registration())
        _ = try await register(client(), dueToken: nil)
        let body = try #require(await wire.requests.last?.httpBody)
        let fields = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(fields["dueToken"] == nil)

        for body in [#"{"error":{"code":"not_found","message":"Synthetic"}}"#, ""] {
            await wire.ready()
            await wire.add(404, body)
            await #expect(throws: RelayClientError.notRegistered) { try await register(client(), dueToken: nil) }
        }
    }

    @Test("Another account, another relay or a closed switch never sees the device token")
    func preflightRefusals() async throws {
        await wire.add(200, #"{"user":{"id":"other"}}"#)
        await #expect(throws: RelayClientError.wrongAccount) { try await register(client()) }
        await wire.ready(enabled: false)
        await #expect(throws: RelayClientError.relayDisabled) { try await register(client()) }
        for url in [
            "https://push.open-todo.app", "https://push.example.test:8443", "https://push.example.test/v1",
            "https://push.example.test.evil.test", "https://Push.example.test", "http://push.example.test", "",
        ] {
            await wire.ready(url: url)
            await #expect(throws: RelayClientError.wrongRelay) { try await register(client()) }
        }
        await wire.add(200, #"{"user":{"id":"owner"}}"#)
        await wire.refuse(404, "not_found")
        await #expect(throws: RelayClientError.relayUnsupported) { try await register(client()) }
        await wire.add(401, "")
        await #expect(throws: RelayClientError.sessionRequired) { try await register(client()) }
        await wire.refuse(403, "insufficient_scope")
        await #expect(throws: RelayClientError.sessionRequired) { try await register(client()) }
        await wire.refuse(403, "session_required")
        await #expect(throws: RelayClientError.sessionRequired) { try await register(client()) }
        await wire.add(302, "")
        await #expect(throws: RelayClientError.http(302)) { try await register(client()) }
        await wire.add(200, "<html>Sign in</html>")
        await #expect(throws: RelayClientError.invalidResponse) { try await register(client()) }
        #expect(await wire.requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
    }

    @Test("An abandoned web login ends only that session at the original server")
    func endSession() async throws {
        await wire.add(204, "")
        try await client().endSession()
        let sent = try #require(await wire.requests.first)
        #expect(sent.url?.absoluteString == Self.server + "/api/v1/auth/logout")
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "Cookie") == "opentodo_session=session")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("One trailing slash on either side is the same relay")
    func trailingSlash() async throws {
        await wire.ready(url: Self.relay + "/")
        try await client().preflight()
        await wire.ready()
        try await client(relay: Self.relay + "/").preflight()
    }

    @Test("A registration the server refuses says why")
    func registrationRefusals() async throws {
        let refusals: [(Int, String, String?, RelayClientError)] = [
            (400, "invalid_input", nil, .deviceRefused),
            (403, "relay-off", nil, .relayDisabled),
            (403, "bad_origin", nil, .http(403)),
            (404, "not_found", nil, .http(404)),
            (429, "rate_limited", "120", .rateLimited(retryAfter: 120)),
            (429, "rate_limited", "999999999", .rateLimited(retryAfter: 86_400)),
            (429, "rate_limited", "soon", .rateLimited(retryAfter: nil)),
            (502, "relay-unreachable", nil, .relayUnreachable),
            (502, "proxy", nil, .http(502)),
        ]
        for (status, code, retryAfter, error) in refusals {
            await wire.ready()
            await wire.refuse(status, code, retryAfter: retryAfter)
            await #expect(throws: error) { try await register(client()) }
        }
    }

    @Test(
        "An answer for another device or with contents is not a registration",
        arguments: [
            "{}", registration(id: ""), registration(id: "../../me"), registration(device: "opentodo-apple:other"),
            registration(device: device.uppercased()),
            registration(content: true), registration(expires: "0"), registration(expires: "null"),
        ])
    func invalidRegistration(_ body: String) async throws {
        await wire.ready()
        await wire.add(201, body)
        await #expect(throws: RelayClientError.invalidResponse) { try await register(client()) }
    }

    @Test("What the server would refuse is never sent")
    func invalidInput() async throws {
        let client = try client()
        for (token, environment, due) in [
            (Data(count: 31), "production", Self.dueToken), (Data(count: 101), "production", Self.dueToken),
            (Self.deviceToken, "sandbox", Self.dueToken), (Self.deviceToken, "production", ""),
            (Self.deviceToken, "production", String(repeating: "=", count: 43)),
        ] {
            await #expect(throws: RelayClientError.invalidInput) {
                try await client.register(
                    deviceID: Self.device, token: token, environment: environment, dueToken: due)
            }
        }
        for device in ["", " ", Self.device + " ", String(repeating: "a", count: 201)] {
            await #expect(throws: RelayClientError.invalidInput) {
                try await client.register(
                    deviceID: device, token: Self.deviceToken, environment: "production", dueToken: nil)
            }
        }
        for (id, cursor, until) in [("a/b", 1, 1), ("..", 1, 1), ("", 1, 1), ("a", -1, 1), ("a", 1, -1)] {
            await #expect(throws: RelayClientError.invalidInput) {
                try await client.reportScheduled(
                    registrationID: id, cursor: Int64(cursor), untilMilliseconds: Int64(until))
            }
        }
        // The server would answer 401, which must not pass for a revocation.
        for token in ["", "short", Self.dueToken + "a", String(Self.dueToken.dropLast()) + "\n"] {
            await #expect(throws: RelayClientError.invalidInput) {
                try await RelayClient.revoke(server: Self.server, dueToken: token, transport: wire)
            }
        }
        #expect(await wire.requests.isEmpty)
    }

    @Test("A schedule report carries the cursor and the end, and returns the wish for a renewal")
    func reportsSchedule() async throws {
        await wire.add(200, #"{"renew":true}"#)
        await wire.add(200, #"{"renew":false}"#)
        let client = try client()
        for renew in [true, false] {
            let answer = try await client.reportScheduled(
                registrationID: Self.registrationID, cursor: 42, untilMilliseconds: 1_900_000_000_123)
            #expect(answer == renew)
        }
        let request = try #require(await wire.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(
            request.url?.absoluteString == Self.server + "/api/v1/push/apple/\(Self.registrationID)/schedule")
        let body = try JSONDecoder().decode([String: Int64].self, from: #require(request.httpBody))
        #expect(body == ["cursor": 42, "until": 1_900_000_000_123])

        await wire.refuse(404, "not_found")
        await #expect(throws: RelayClientError.notRegistered) {
            try await client.reportScheduled(registrationID: "gone", cursor: 0, untilMilliseconds: 0)
        }
    }

    @Test("Opting out needs only the due token, also when the server no longer knows it")
    func revokes() async throws {
        await wire.add(204, "")
        await wire.refuse(401, "unauthorized")
        for _ in 0..<2 {
            try await RelayClient.revoke(server: Self.server, dueToken: Self.dueToken, transport: wire)
        }
        for request in await wire.requests {
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.absoluteString == Self.server + "/api/v1/push/apple/due")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + Self.dueToken)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.httpBody == nil)
        }
    }

    @Test("Opting out is not done after any other answer")
    func revocationFailures() async throws {
        // A proxy's or Cloudflare Access's own 401 says nothing about the token.
        await wire.add(401, "<html>Sign in</html>")
        await wire.add(302, "")
        await wire.add(200, "")
        await wire.refuse(404, "not_found")
        await wire.refuse(429, "rate_limited")
        for error in [
            RelayClientError.http(401), .http(302), .http(200), .http(404), .rateLimited(retryAfter: nil),
        ] {
            await #expect(throws: error) {
                try await RelayClient.revoke(server: Self.server, dueToken: Self.dueToken, transport: wire)
            }
        }
    }

    @Test("A failed connection keeps its code but not the address, and a cancellation stays one")
    func transportFailures() async throws {
        await wire.fail(URLError(.notConnectedToInternet))
        await #expect(throws: RelayClientError.network(.notConnectedToInternet)) { try await client().preflight() }
        await wire.fail(CancellationError())
        await #expect(throws: CancellationError.self) { try await client().preflight() }
    }

    @Test(
        "Only a plain HTTPS address is a server or a relay",
        arguments: [
            "", "todo.example.test", "http://todo.example.test", "HTTPS://todo.example.test", "https://", "https://:1",
            "https://Todo.example.test", "https://todo.example.test:443", "https://todo.example.test:",
            "https://todo.example.test:0444", "https://a@todo.example.test", "https://todo.example.test/base",
            "https://todo.example.test//", "https://todo.example.test?a", "https://todo.example.test#a",
            "https://todo.example.test\\a", "https://todo%2eexample.test", "https://tödo.example.test",
            " https://todo.example.test", "https://todo.example.test\n",
        ])
    func refusedOrigins(_ address: String) async {
        #expect(RelayOrigin(address) == nil)
        #expect(throws: RelayClientError.invalidServer) {
            try RelayClient(server: address, relay: Self.relay, userID: "owner", sessionCookie: "session")
        }
        #expect(throws: RelayClientError.invalidRelay) {
            try RelayClient(server: Self.server, relay: address, userID: "owner", sessionCookie: "session")
        }
        await #expect(throws: RelayClientError.invalidServer) {
            try await RelayClient.revoke(server: address, dueToken: Self.dueToken, transport: wire)
        }
    }

    @Test("Host names, ports and IPv6 addresses are kept as written")
    func acceptedOrigins() {
        for address in ["https://todo.example.test", "https://todo.example.test:8443", "https://[2001:db8::1]:8443"] {
            #expect(RelayOrigin(address)?.value == address)
            #expect(RelayOrigin(address + "/")?.value == address)
        }
    }

    @Test("A missing or malformed session is no session, and it is never printed")
    func sessionValue() throws {
        for cookie in ["", "a;b=c", "a b", "a\r\nX: y", "a,b", "ä"] {
            #expect(throws: RelayClientError.sessionRequired) { try client(cookie: cookie) }
        }
        let client = try client(cookie: "secret-session")
        var dumped = ""
        dump(client, to: &dumped)
        for text in ["\(client)", String(reflecting: client), dumped] {
            #expect(!text.contains("secret-session"))
        }
    }

    @Test("The connection keeps nothing and follows no redirect")
    func connection() async throws {
        let configuration = DirectRelayTransport.configuration
        #expect(configuration.httpCookieStorage == nil && !configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil && configuration.urlCredentialStorage == nil)

        let url = try #require(URL(string: Self.server))
        let answer = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let followed = await withCheckedContinuation { continuation in
            RelayRedirectRefusal().urlSession(
                session, task: session.dataTask(with: url), willPerformHTTPRedirection: answer,
                newRequest: URLRequest(url: url)
            ) { continuation.resume(returning: $0) }
        }
        #expect(followed == nil)
    }
}

/// Answers in order and remembers what it was asked.
private actor Wire: RelayTransport {
    private(set) var requests: [URLRequest] = []
    private var replies: [Result<RelayReply, any Error>] = []

    func add(_ status: Int, _ body: String, retryAfter: String? = nil) {
        replies.append(.success(RelayReply(status: status, retryAfter: retryAfter, body: Data(body.utf8))))
    }

    func refuse(_ status: Int, _ code: String, retryAfter: String? = nil) {
        add(status, #"{"error":{"code":"\#(code)","message":"Synthetic"}}"#, retryAfter: retryAfter)
    }

    func fail(_ error: any Error) {
        replies.append(.failure(error))
    }

    func ready(enabled: Bool = true, url: String = "https://push.example.test") {
        add(200, #"{"user":{"id":"owner","role":"member"}}"#)
        add(200, #"{"enabled":\#(enabled),"url":"\#(url)","urlFixedBy":null}"#)
    }

    func send(_ request: URLRequest) throws -> RelayReply {
        requests.append(request)
        guard !replies.isEmpty else { throw URLError(.badServerResponse) }
        return try replies.removeFirst().get()
    }
}
#endif
