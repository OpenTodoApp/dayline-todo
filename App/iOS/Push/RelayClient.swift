#if os(iOS)
import Foundation

/// What the server answers about this iPhone's registration with the push relay.
struct RelayRegistration: Codable, Sendable, Equatable {
    let id: String
    let deviceId: String
    /// When the relay's handle ends, in Unix milliseconds.
    let expiresAt: Int64
    /// Always `false` for Dayline: a wake never brings a title.
    let includeContent: Bool
}

/// Why a push relay request did not succeed. No case carries an address, a token or a cookie.
enum RelayClientError: Error, Equatable {
    /// The server's address is not a plain `https://host[:port]`.
    case invalidServer
    /// The relay's address is not a plain `https://host[:port]`.
    case invalidRelay
    /// An argument the server would refuse. Nothing was sent.
    case invalidInput
    /// There is no usable web session. An API token never replaces one.
    case sessionRequired
    /// The session belongs to another user than the expected one.
    case wrongAccount
    /// The owner's switch for iPhone push is off.
    case relayDisabled
    /// The server uses another relay than the expected one.
    case wrongRelay
    /// The server has no iPhone push routes.
    case relayUnsupported
    /// The server could not reach the relay.
    case relayUnreachable
    /// The server or its relay refused the device token or its environment.
    case deviceRefused
    /// The server has no such registration for this session (another sign-in, or Apple reported
    /// the device token as dead): register again with a new due token.
    case notRegistered
    /// Too many requests. The seconds to wait, when the server names them.
    case rateLimited(retryAfter: Int?)
    /// The answer is not what the route promises, or it is too large.
    case invalidResponse
    /// Any other status, a redirect included. Redirects are never followed.
    case http(Int)
    /// The request got no complete answer. The server may still have acted on it.
    case network(URLError.Code)
}

/// The network side of opt-in iPhone push: registers this device with the push relay through
/// one account's OpenTodo server, reports what is scheduled locally, and opts out.
///
/// It keeps no state and stores nothing. The caller owns the rest:
/// - Store a new due token **before** ``register(deviceID:token:environment:dueToken:)`` and
///   keep it until ``revoke(server:dueToken:)`` returns. A registration that fails here can
///   still have been stored by the server.
/// - Run register and revoke one after the other. A revocation that overtakes a registration
///   removes nothing, and the registration stays.
/// - Never use a due token for two accounts or devices: the server then drops the older one.
struct RelayClient: Sendable {
    private let endpoint: RelayEndpoint
    private let relay: RelayOrigin
    private let userID: String
    private let session: RelayEndpoint.Credential

    /// - Parameters:
    ///   - server: the account's server.
    ///   - relay: the only relay this device may be registered with.
    ///   - userID: the account's user on that server.
    ///   - sessionCookie: the value of that user's `opentodo_session` cookie.
    init(server: String, relay: String, userID: String, sessionCookie: String) throws {
        try self.init(
            server: server, relay: relay, userID: userID, sessionCookie: sessionCookie,
            transport: DirectRelayTransport())
    }

    init(
        server: String, relay: String, userID: String, sessionCookie: String, transport: any RelayTransport
    ) throws {
        guard let instance = RelayOrigin(server) else { throw RelayClientError.invalidServer }
        guard let target = RelayOrigin(relay) else { throw RelayClientError.invalidRelay }
        guard !userID.isEmpty else { throw RelayClientError.invalidInput }
        // The characters RFC 6265 allows in a cookie value. Others could add a second cookie.
        guard !sessionCookie.isEmpty,
            sessionCookie.utf8.allSatisfy({ (33...126).contains($0) && ![34, 44, 59, 92].contains($0) })
        else { throw RelayClientError.sessionRequired }
        endpoint = RelayEndpoint(server: instance, transport: transport)
        self.relay = target
        self.userID = userID
        session = .session(sessionCookie)
    }

    /// Checks that the session is the expected user's and that the server uses exactly the
    /// expected relay. Sends nothing about this device.
    func preflight() async throws {
        struct Account: Decodable {
            struct User: Decodable { let id: String }
            let user: User
        }
        struct Settings: Decodable {
            let enabled: Bool
            let url: String
        }
        let account: Account = try await answer("GET", "me")
        guard account.user.id == userID else { throw RelayClientError.wrongAccount }
        let settings: Settings = try await answer(
            "GET", "settings/push/apple-relay", missing: .relayUnsupported)
        guard settings.enabled else { throw RelayClientError.relayDisabled }
        guard RelayOrigin(settings.url) == relay else { throw RelayClientError.wrongRelay }
    }

    /// Registers this device, or renews its registration. Runs ``preflight()`` first, so the
    /// device token never goes to another account's server or relay.
    ///
    /// - Parameters:
    ///   - deviceID: this installation's sync device ID, exactly as `POST /api/v1/sync` sends it.
    ///   - environment: `production` or `development`, as in the signed entitlement.
    ///   - dueToken: 32 random bytes as base64url without padding for a first registration.
    ///     Repeating it after a failure is safe. `nil` renews with the token the server has,
    ///     only in the session that registered it (``RelayClientError/notRegistered``).
    func register(
        deviceID: String, token: Data, environment: String, dueToken: String?
    ) async throws -> RelayRegistration {
        guard Self.isDeviceID(deviceID), (32...100).contains(token.count),
            ["production", "development"].contains(environment), dueToken.map(Self.isDueToken) ?? true
        else { throw RelayClientError.invalidInput }
        struct Body: Encodable {
            let deviceId: String
            let token: String
            let environment: String
            let dueToken: String?
            let includeContent = false
        }
        struct Answer: Decodable { let registration: RelayRegistration }
        try await preflight()
        let body = Body(
            deviceId: deviceID, token: token.map { String(format: "%02x", $0) }.joined(),
            environment: environment, dueToken: dueToken)
        let answer: Answer = try await answer(
            "POST", "push/apple", body: JSONEncoder().encode(body), status: 201,
            invalid: .deviceRefused, missing: dueToken == nil ? .notRegistered : nil)
        let registration = answer.registration
        guard Self.isRegistrationID(registration.id), registration.deviceId == deviceID,
            registration.expiresAt > 0, !registration.includeContent
        else { throw RelayClientError.invalidResponse }
        return registration
    }

    /// Reports that this device's stored local schedule reflects the changes up to `cursor`
    /// and reaches `untilMilliseconds` (Unix time). `true` asks for a renewal.
    func reportScheduled(registrationID: String, cursor: Int64, untilMilliseconds: Int64) async throws -> Bool {
        guard Self.isRegistrationID(registrationID), cursor >= 0, untilMilliseconds >= 0 else {
            throw RelayClientError.invalidInput
        }
        struct Report: Encodable {
            let cursor: Int64
            let until: Int64
        }
        struct Answer: Decodable { let renew: Bool }
        let answer: Answer = try await answer(
            "PUT", "push/apple/\(registrationID)/schedule",
            body: JSONEncoder().encode(Report(cursor: cursor, until: untilMilliseconds)), missing: .notRegistered)
        return answer.renew
    }

    /// Opts out with the due token alone: it needs no session and works while the owner's
    /// switch is off. Returns once the server no longer accepts the token. After any error
    /// keep the token and try again.
    static func revoke(server: String, dueToken: String) async throws {
        try await revoke(server: server, dueToken: dueToken, transport: DirectRelayTransport())
    }

    static func revoke(server: String, dueToken: String, transport: any RelayTransport) async throws {
        guard let instance = RelayOrigin(server) else { throw RelayClientError.invalidServer }
        // The server answers 401 to a malformed token too, which would look like success.
        guard isDueToken(dueToken) else { throw RelayClientError.invalidInput }
        let reply = try await RelayEndpoint(server: instance, transport: transport)
            .send("DELETE", "push/apple/due", as: .due(dueToken))
        // Only OpenTodo's own 401 says that the token is unknown. A proxy's does not.
        guard reply.status == 204 || (reply.status == 401 && reply.errorCode == "unauthorized") else {
            throw reply.refusal
        }
    }

    /// Only for the new, isolated web session created by the opt-in sheet.
    func endSession() async {
        _ = try? await endpoint.send("POST", "auth/logout", as: session, body: Data("{}".utf8))
    }

    /// Sends one request with the session and decodes its answer.
    /// - Parameters:
    ///   - invalid: the error for the server's own 400 `invalid_input`.
    ///   - missing: the error for a 404.
    private func answer<Answer: Decodable>(
        _ method: String, _ path: String, body: Data? = nil, status: Int = 200,
        invalid: RelayClientError? = nil, missing: RelayClientError? = nil
    ) async throws -> Answer {
        let reply = try await endpoint.send(method, path, as: session, body: body)
        guard reply.status == status else {
            switch (reply.status, reply.errorCode) {
            case (400, "invalid_input"): throw invalid ?? reply.refusal
            case (401, _), (403, "session_required"), (403, "insufficient_scope"):
                throw RelayClientError.sessionRequired
            case (404, _): throw missing ?? reply.refusal
            default: throw reply.refusal
            }
        }
        do {
            return try JSONDecoder().decode(Answer.self, from: reply.body)
        } catch {
            throw RelayClientError.invalidResponse
        }
    }

    /// The server trims white space and refuses more than 200 bytes.
    private static func isDeviceID(_ text: String) -> Bool {
        (1...200).contains(text.utf8.count) && text.utf8.allSatisfy { (33...126).contains($0) }
    }

    /// 32 bytes as base64url without padding.
    private static func isDueToken(_ text: String) -> Bool {
        text.utf8.count == 43 && isPlain(text)
    }

    /// Safe as one segment of a path.
    private static func isRegistrationID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && isPlain(text)
    }

    private static func isPlain(_ text: String) -> Bool {
        text.utf8.allSatisfy { byte in
            switch UnicodeScalar(byte) {
            case "a"..."z", "A"..."Z", "0"..."9", "-", "_": true
            default: false
            }
        }
    }
}

/// `description`, `debugDescription`, interpolation and `dump` never show the session.
extension RelayClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "RelayClient(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }
}
#endif
