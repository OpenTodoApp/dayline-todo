import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

#if canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
#endif

@Suite("OpenTodo encrypted accounts")
struct EncryptionTests {
    // Public, synthetic recovery fixture from OpenTodo. The upstream passphrase example
    // uses 1,000 rounds, below the production minimum. WebCrypto wrapped the same test key
    // here with NFC("Dayline café 🔏"), the fixture salt, PBKDF2-SHA256 and AES-KW.
    private let record = """
        {"version":2,"kdf":1,"iterations":600000,"salt":"EBESExQVFhcYGRobHB0eHw",
        "wrappedByPassphrase":"jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
        "wrappedByRecovery":"LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw"}
        """

    @Test("The current profile selects a specific key record by authenticated GET")
    func profile() async throws {
        let transport = StubTransport([
            Reply.json(200, #"{"encryption":{"enabled":true,"keyVersion":2}}"#),
            Reply.json(200, #"{"keys":\#(record)}"#),
        ])
        let client = makeClient(transport)
        let me = try await client.me()
        let version = try #require(me.encryptionKeyVersion)
        let result = try await client.encryptionRecord(expectedVersion: version)
        #expect(result.version == 2)
        let request = try #require(transport.requests.last)
        #expect(request.url.path == "/api/v1/encryption/keys")
        #expect(request.method == .get)
        #expect(request.body == nil)
        #expect(request.headers["Authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(String(reflecting: result) == "EncryptionRecord(<redacted>)")
    }

    @Test("A stale record cannot silently downgrade the profile")
    func staleRecord() async {
        let client = makeClient(StubTransport([Reply.json(200, #"{"keys":\#(record)}"#)]))
        #expect(await caught { _ = try await client.encryptionRecord(expectedVersion: 3) } as? AppError == .contract())
    }

    @Test(
        "Unknown or malformed key version never hides enabled encryption",
        arguments: ["0", "-1", "null", "\"1\"", "false"])
    func invalidVersion(_ version: String) throws {
        let body = #"{"encryption":{"enabled":true,"keyVersion":\#(version)}}"#
        let me = try JSONDecoder().decode(MeResponse.self, from: Data(body.utf8))
        #expect(me.encryptionEnabled == true)
        #expect(me.encryptionKeyVersion == nil)
    }

    @Test(
        "Reject invalid records before deriving a key",
        arguments: [
            ("600000", "1000"), ("600000", "599999"), ("600000", "10000001"), ("600000", "600000.1"),
            (#""kdf":1"#, #""kdf":2"#), (#""version":2"#, #""version":0"#), ("EBES", "EBE"),
            ("S2-wQDg", "S2-wQDh"), ("LCFi", "LCF!"), ("9C3", "9C3="),
        ])
    func invalidRecord(_ before: String, _ after: String) throws {
        let json = record.replacingOccurrences(of: before, with: after)
        try #require(json != record)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(EncryptionRecord.self, from: Data(json.utf8)) }
    }

    #if canImport(CryptoKit) && canImport(CommonCrypto)
    private let recovery = "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"

    @Test("Passphrase and recovery phrase unwrap the same public fixture key")
    func unlock() async throws {
        let keys = try JSONDecoder().decode(EncryptionRecord.self, from: Data(record.utf8))
        let expected = SymmetricKey(data: Data(64..<96))
        let passwordKey = try await keys.unlock(with: .passphrase("Dayline cafe\u{301} 🔏"))
        let text = recovery.lowercased().replacingOccurrences(of: "o", with: "0").replacingOccurrences(
            of: "-", with: " ")
        let recovered = try await keys.unlock(with: .recovery(text))
        #expect(recovered == expected)
        #expect(passwordKey == expected)
        await #expect(throws: EncryptedContentError.invalidSecret) {
            _ = try await keys.unlock(with: .passphrase("wrong"))
        }
        for bad in [
            recovery + "X", String(recovery.dropLast()) + "A", recovery.replacingOccurrences(of: "T2PQ", with: "T2PR"),
        ] {
            await #expect(throws: EncryptedContentError.invalidSecret) {
                _ = try await keys.unlock(with: .recovery(bad))
            }
        }
    }

    private struct Examples: Decodable {
        struct Item: Decodable {
            let entity: String
            let entityId: String
            let field: String
            let value: String
            let plaintext: String?
            let stamp: Int64?
            let ts: Int64?
            let reason: String?
            let name: String?

            var op: SyncOp {
                SyncOp(
                    id: "op", entity: entity, entityId: entityId, field: field, value: .string(value),
                    ts: stamp ?? ts ?? 1, device: "test")
            }
        }
        let content: [Item]
        let contentV2: [Item]
        let refusedV2: [Item]
    }

    @Test("Read both upstream formats and refuse every invalid or replayed envelope")
    func vectors() throws {
        let url = try #require(Bundle.module.url(forResource: "e2ee", withExtension: "json", subdirectory: "Fixtures"))
        let examples = try JSONDecoder().decode(Examples.self, from: Data(contentsOf: url))
        let cipher = try EncryptedContent(key: SymmetricKey(data: Data(0..<32)))
        #expect(examples.content.count == 4)
        #expect(examples.contentV2.count == 4)
        #expect(examples.refusedV2.count == 13)
        for item in examples.content + examples.contentV2 {
            let expected = try #require(item.plaintext)
            #expect(try cipher.open(item.value, for: item.op) == expected)
            let first = try cipher.seal(expected, for: item.op, format: .v2)
            let second = try cipher.seal(expected, for: item.op, format: .v2)
            #expect(first != second)
            #expect(first.hasPrefix("enc:v2:"))
            #expect(try cipher.open(first, for: item.op) == expected)
            let current = try cipher.seal(expected, for: item.op, format: .v1)
            #expect(current.hasPrefix("enc:v1:"))
            #expect(try cipher.open(current, for: item.op) == expected)
        }
        for item in examples.refusedV2 {
            let error = #expect(throws: EncryptedContentError.self, "\(item.name ?? "invalid")") {
                try cipher.open(item.value, for: item.op)
            }
            if item.reason == "mismatch" { #expect(error == .timestampMismatch) }
        }
    }

    /// What the share sheet checks before it seals a text for the app (issue #81): a longer one
    /// would hold back everything else the account has to send.
    @Test("A text within the limit before encryption fits the server's limit in both formats")
    func limitBeforeEncryption() throws {
        let cipher = try EncryptedContent(key: SymmetricKey(size: .bits256))
        let op = SyncOp(
            id: "a", entity: "task", entityId: "t", field: "description", value: .null, ts: 1, device: "d")
        let longest = String(repeating: "a", count: SyncValueSize.maximumBytesBeforeEncryption - 2)
        #expect(SyncValueSize.fits(longest, maximumBytes: SyncValueSize.maximumBytesBeforeEncryption))
        #expect(try SyncValueSize.fits(cipher.seal(longest, for: op, format: .v1)))
        #expect(try SyncValueSize.encodedBytes(of: cipher.seal(longest, for: op, format: .v2)) == 65_536)
        #expect(!SyncValueSize.fits(longest + "a", maximumBytes: SyncValueSize.maximumBytesBeforeEncryption))
        #expect(try !SyncValueSize.fits(cipher.seal(longest + "a", for: op, format: .v2)))
        // Characters that count twice as sent, and characters of several bytes.
        for unit in ["\n", "\"", "ä", "字", "🔏"] {
            let text = SyncValueSize.longestFittingPrefix(
                of: String(repeating: unit, count: 50_000),
                maximumBytes: SyncValueSize.maximumBytesBeforeEncryption)
            #expect(!text.isEmpty)
            #expect(try SyncValueSize.fits(cipher.seal(text, for: op, format: .v2)))
        }
    }

    @Test("Reject wrong keys, unknown versions and ambiguous bindings")
    func wrongAccount() throws {
        var op = SyncOp(id: "a", entity: "task", entityId: "t", field: "title", value: .null, ts: 1, device: "d")
        let first = try EncryptedContent(key: SymmetricKey(size: .bits256))
        let other = try EncryptedContent(key: SymmetricKey(size: .bits256))
        let wire = try first.seal("Task name", for: op, format: .v2)
        #expect(throws: EncryptedContentError.authenticationFailed) { try other.open(wire, for: op) }
        #expect(throws: EncryptedContentError.unsupportedVersion) { try first.open("enc:v3:new", for: op) }
        op.entityId = "t\0ab"
        #expect(throws: EncryptedContentError.invalidBinding) { try first.seal("test", for: op, format: .v2) }
    }
    #endif
}
