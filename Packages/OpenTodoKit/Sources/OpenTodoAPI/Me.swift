import Foundation
import OpenTodoModel

/// The parts of `GET /api/v1/me` the client uses: who is signed in and what the credential
/// may do, and whether the account uses end-to-end encryption (server-contract.md).
/// Every other field of the answer is ignored.
public struct MeResponse: Sendable, Hashable, Decodable {
    public struct User: Sendable, Hashable, Decodable {
        public var id: String?
        public var name: String?

        public init(id: String? = nil, name: String? = nil) {
            self.id = id
            self.name = name
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try? container.decodeIfPresent(String.self, forKey: .id)
            name = try? container.decodeIfPresent(String.self, forKey: .name)
        }

        private enum CodingKeys: String, CodingKey { case id, name }
    }

    /// The credential of the request. "It never contains the secret."
    public struct Auth: Sendable, Hashable, Decodable {
        /// `session` or `token`.
        public var method: String?
        /// `full`, `read`, `agent`, `admin` or `app` ("a session is full"); kept as sent, so
        /// a scope added later is not a decoding failure.
        public var scope: String?
        public var tokenID: String?
        public var tokenName: String?

        public init(method: String? = nil, scope: String? = nil, tokenID: String? = nil, tokenName: String? = nil) {
            self.method = method
            self.scope = scope
            self.tokenID = tokenID
            self.tokenName = tokenName
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            method = try? container.decodeIfPresent(String.self, forKey: .method)
            scope = try? container.decodeIfPresent(String.self, forKey: .scope)
            tokenID = try? container.decodeIfPresent(String.self, forKey: .tokenID)
            tokenName = try? container.decodeIfPresent(String.self, forKey: .tokenName)
        }

        private enum CodingKeys: String, CodingKey {
            case method, scope
            case tokenID = "token_id"
            case tokenName = "token_name"
        }
    }

    public var user: User?
    public var auth: Auth?
    /// Account-level hint only. Even on an encrypted account, shared projects use
    /// plaintext. A missing or malformed flag says nothing about an individual field.
    public var encryptionEnabled: Bool?
    package private(set) var encryptionKeyVersion: Int?

    public init(user: User? = nil, auth: Auth? = nil, encryptionEnabled: Bool? = nil) {
        self.user = user
        self.auth = auth
        self.encryptionEnabled = encryptionEnabled
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        user = try? container.decodeIfPresent(User.self, forKey: .user)
        auth = try? container.decodeIfPresent(Auth.self, forKey: .auth)
        let encryption = try? container.nestedContainer(keyedBy: Encryption.self, forKey: .encryption)
        encryptionEnabled = try? encryption?.decode(Bool.self, forKey: .enabled)
        if encryptionEnabled == true, let version = try? encryption?.decode(Int.self, forKey: .keyVersion),
            version > 0
        {
            encryptionKeyVersion = version
        }
    }

    private enum Encryption: CodingKey { case enabled, keyVersion }
    private enum CodingKeys: String, CodingKey { case user, auth, encryption }
}

extension OpenTodoClient {
    /// `GET /api/v1/me` with the token: the account and the token's scope. Sign-in uses it
    /// to check that a pasted token can sync (scope `full`, not limited to workspaces).
    /// A revoked token gets 401 (`unauthorized`/`expired`); a token limited to workspaces
    /// may get 403 `token_restricted` (an ``OpenTodoRefusal`` with `isScopeProblem`).
    public func me() async throws -> MeResponse {
        try await send(
            Endpoint(method: .get, path: "/api/v1/me") { response in
                do {
                    return try JSONDecoder().decode(MeResponse.self, from: response.body)
                } catch {
                    throw AppError.contract()
                }
            })
    }
}
