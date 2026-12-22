#if canImport(CryptoKit) && canImport(CommonCrypto)
import CommonCrypto
import CryptoKit
import Foundation

package enum UnlockSecret: Sendable, CustomStringConvertible, CustomReflectable {
    case passphrase(String)
    case recovery(String)

    package var description: String { "<redacted>" }
    package var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension EncryptionRecord {
    /// Only for an already-enabled account. No network request contains either secret.
    /// PBKDF2 must run off the main actor. The record decoder bounds the work factor.
    package func unlock(with secret: UnlockSecret) async throws -> SymmetricKey {
        try Task.checkCancellation()
        let wrappingKey: SymmetricKey
        let wrapped: Data
        switch secret {
        case .passphrase(let phrase):
            wrappingKey = try passphraseKey(phrase)
            wrapped = wrappedByPassphrase
        case .recovery(let text):
            wrappingKey = try Self.recoveryKey(text)
            wrapped = wrappedByRecovery
        }
        try Task.checkCancellation()
        guard let key = try? AES.KeyWrap.unwrap(wrapped, using: wrappingKey), key.bitCount == 256 else {
            throw EncryptedContentError.invalidSecret
        }
        return key
    }

    private func passphraseKey(_ phrase: String) throws -> SymmetricKey {
        var derived = [UInt8](repeating: 0, count: 32)
        defer { _ = derived.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let password = phrase.precomposedStringWithCanonicalMapping.utf8CString
        let result = password.withUnsafeBufferPointer { bytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2), bytes.baseAddress, bytes.count - 1,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, saltBytes.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, 32)
            }
        }
        guard result == kCCSuccess else { throw EncryptedContentError.invalidSecret }
        return SymmetricKey(data: derived)
    }

    /// The web app accepts grouped or ungrouped RFC 4648 base32 with a 20-bit checksum.
    private static func recoveryKey(_ text: String) throws -> SymmetricKey {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
        let symbols = text.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
            .replacingOccurrences(of: "0", with: "O").replacingOccurrences(of: "1", with: "I")
            .replacingOccurrences(of: "8", with: "B")
        guard symbols.utf8.count == 56 else { throw EncryptedContentError.invalidSecret }
        // 52 symbols encode 256 key bits and four zero padding bits. The remaining
        // four symbols hold the top 20 bits of SHA-256.
        var raw = Data()
        var bits = 0
        var pending: UInt16 = 0
        var checksum: UInt32 = 0
        for (index, symbol) in symbols.utf8.enumerated() {
            guard let digit = alphabet.firstIndex(of: symbol) else { throw EncryptedContentError.invalidSecret }
            if index >= 52 {
                checksum = (checksum << 5) | UInt32(digit)
                continue
            }
            pending = pending << 5 | UInt16(digit)
            bits += 5
            if bits >= 8 {
                bits -= 8
                raw.append(UInt8(truncatingIfNeeded: pending >> bits))
            }
        }
        let expected = CryptoKit.SHA256.hash(data: raw).prefix(3).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } >> 4
        guard raw.count == 32, pending & 15 == 0, checksum == expected else {
            throw EncryptedContentError.invalidSecret
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: raw), salt: Data(repeating: 0, count: 32),
            info: Data("opentodo/e2ee/recovery-kek/v1".utf8), outputByteCount: 32)
    }
}
#endif
