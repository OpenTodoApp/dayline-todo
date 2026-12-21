#if canImport(CryptoKit)
import CryptoKit
import Foundation

/// Wire compatibility with OpenTodo's e2ee.vectors.json. This layer knows neither the
/// Keychain nor whether a project is shared. The caller must establish both ownership
/// and field policy before using it. It never falls back to plaintext on failure.
package enum EncryptedContentError: Error, Equatable {
    case invalidBinding
    case unsupportedVersion
    case malformed
    case authenticationFailed
    case timestampMismatch
    case invalidSecret
}

package struct EncryptedContent: Sendable, CustomStringConvertible, CustomReflectable {
    private let key: SymmetricKey
    package var description: String { "EncryptedContent(<redacted>)" }
    package var customMirror: Mirror { Mirror(self, children: [:]) }

    package init(key: SymmetricKey) throws {
        guard key.bitCount == 256 else { throw EncryptedContentError.invalidSecret }
        self.key = key
    }

    private func binding(_ op: SyncOp, stamp: Data?) throws -> Data {
        guard [op.entity, op.entityId, op.field].allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw EncryptedContentError.invalidBinding
        }
        let fields = "\(op.entity)\0\(op.entityId)\0\(op.field)"
        guard let stamp else { return Data(fields.utf8) }
        return Data("opentodo/e2ee/v2\0\(fields)\0".utf8) + stamp
    }

    private static let timestamps: ClosedRange<Int64> = 1...9_007_199_254_740_991

    package enum Format: Sendable { case v1, v2 }

    /// OpenTodo currently reads both formats but writes v1 until all clients understand v2.
    /// A fresh system nonce per write. A v2 value is valid only for this op timestamp.
    package func seal(_ plaintext: String, for op: SyncOp, format: Format) throws -> String {
        guard Self.timestamps.contains(op.ts) else { throw EncryptedContentError.invalidBinding }
        let stamp = format == .v2 ? withUnsafeBytes(of: op.ts.bigEndian) { Data($0) } : nil
        let box = try AES.GCM.seal(Data(plaintext.utf8), using: key, authenticating: binding(op, stamp: stamp))
        guard let combined = box.combined else { throw EncryptedContentError.malformed }
        if let stamp { return "enc:v2:" + (stamp + combined).openTodoBase64 }
        return "enc:v1:" + combined.openTodoBase64
    }

    package func open(_ envelope: String, for op: SyncOp) throws -> String {
        let v2 = envelope.hasPrefix("enc:v2:")
        guard v2 || envelope.hasPrefix("enc:v1:") else { throw EncryptedContentError.unsupportedVersion }
        guard let body = Data(openTodoBase64: String(envelope.dropFirst(7))), body.count >= (v2 ? 36 : 28) else {
            throw EncryptedContentError.malformed
        }
        let stamp = v2 ? Data(body.prefix(8)) : nil
        let aad = try binding(op, stamp: stamp)
        let combined = body.dropFirst(v2 ? 8 : 0)
        guard let box = try? AES.GCM.SealedBox(combined: combined),
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: aad)
        else { throw EncryptedContentError.authenticationFailed }
        if let stamp {
            let time = stamp.withUnsafeBytes { $0.loadUnaligned(as: Int64.self).bigEndian }
            guard Self.timestamps.contains(time), time == op.ts else { throw EncryptedContentError.timestampMismatch }
        }
        guard let value = String(data: plaintext, encoding: .utf8) else { throw EncryptedContentError.malformed }
        return value
    }
}
#endif
