import Foundation
import OpenTodoModel

/// OpenTodo's unpadded base64url. Reject alternate spellings and nonzero trailing bits.
extension Data {
    package init?(openTodoBase64 text: String) {
        let padding = (4 - text.utf8.count % 4) % 4
        guard padding != 3 else { return nil }
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base64 + String(repeating: "=", count: padding))
        guard openTodoBase64 == text else { return nil }
    }

    package var openTodoBase64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// A server record wraps the same account key twice. Validation precedes all key derivation.
/// Its version increments on rewrap and is independent of the content envelope version.
package struct EncryptionRecord: Decodable, Sendable, CustomStringConvertible, CustomReflectable {
    package let version: Int
    package let salt: Data
    package let iterations: Int
    package let wrappedByPassphrase: Data
    package let wrappedByRecovery: Data

    package var description: String { "EncryptionRecord(<redacted>)" }
    package var customMirror: Mirror { Mirror(self, children: [:]) }

    private enum CodingKeys: CodingKey {
        case version, kdf, iterations, salt, wrappedByPassphrase, wrappedByRecovery
    }

    package init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        iterations = try fields.decode(Int.self, forKey: .iterations)
        guard version > 0, try fields.decode(Int.self, forKey: .kdf) == 1,
            (600_000...10_000_000).contains(iterations)
        else { throw AppError.contract() }

        func bytes(_ field: CodingKeys, count: Int) throws -> Data {
            let text = try fields.decode(String.self, forKey: field)
            guard text.utf8.count == (count * 8 + 5) / 6, let data = Data(openTodoBase64: text), data.count == count
            else { throw AppError.contract() }
            return data
        }
        salt = try bytes(.salt, count: 16)
        wrappedByPassphrase = try bytes(.wrappedByPassphrase, count: 40)
        wrappedByRecovery = try bytes(.wrappedByRecovery, count: 40)
    }
}

extension OpenTodoClient {
    /// Only read an existing record. A stale /me response or a missing key must never
    /// be interpreted as permission to resume plaintext uploads.
    package func encryptionRecord(expectedVersion: Int) async throws -> EncryptionRecord {
        try await send(
            Endpoint(method: .get, path: "/api/v1/encryption/keys") { response in
                struct Envelope: Decodable { let keys: EncryptionRecord }
                guard let record = try? JSONDecoder().decode(Envelope.self, from: response.body).keys,
                    record.version == expectedVersion
                else { throw AppError.contract() }
                return record
            })
    }
}
