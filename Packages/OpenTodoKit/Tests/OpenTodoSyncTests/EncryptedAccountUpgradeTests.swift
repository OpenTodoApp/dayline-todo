#if canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

@Suite("Upgrade an existing Dayline account to encrypted local storage")
struct EncryptedAccountUpgradeTests {
    private let server = URL(string: "https://example.test")!

    @Test("An ordinary store preserves the queue and opens cached envelopes only with the right key")
    func convert() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("account")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = folder.appendingPathComponent("store.sqlite")
        let cipher = try EncryptedContent(key: SymmetricKey(size: .bits256))
        let title = "Synthetic bluebird"
        let op = SyncOp(
            id: "op", entity: "task", entityId: "t", field: "title", value: .string(title), ts: 1_000, device: "d")
        let envelope = try cipher.seal(title, for: op, format: .v2)
        let edit = PendingOp(
            id: OpID("edit"), commandID: CommandID("command"), entity: .task("t"),
            field: "description", value: JSONCoding.encode("untransmitted"), ts: 2_000, device: "d", createdAt: Date())
        func seed() async throws {
            let store = try SQLiteLocalStore(fileURL: url)
            try await store.write { tx in
                try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "d", cursor: 9))
                try tx.upsertTask(TaskItem(id: TaskID("t"), title: envelope, createdAt: Date()))
                for (field, value) in [
                    ("title", JSONCoding.encode(envelope)), ("created_at", JSONCoding.encode(1_000)),
                    ("unknown", JSONCoding.encode("enc:future:protected")),
                ] {
                    try tx.writeFieldRegister(
                        FieldRegister(entity: .task("t"), field: field, value: value, ts: 1_000, device: "d"))
                }
                _ = try tx.insertPendingOp(edit)
            }
            try store.closeForUpgrade()
        }
        try await seed()
        let original = try Data(contentsOf: url)
        var key: Data?
        func open(_ name: String, upgrade: Bool) throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: url, accountID: name, server: server, expectedUser: "user", upgradeAccount: upgrade,
                loadKey: { key }, saveKey: { key = $0 })
        }
        #expect(throws: DatabaseUnavailable(.openFailed)) { try open("account", upgrade: false) }
        #expect(throws: DatabaseUnavailable(.openFailed)) { try open("another", upgrade: true) }
        #expect(key == nil)
        #expect(try Data(contentsOf: url) == original)
        let store = try open("account", upgrade: true)
        #expect(try Data(contentsOf: url).range(of: Data("untransmitted".utf8)) == nil)
        let outbox = EncryptedOutbox(accountID: "account", server: server, store: store)
        let wrong = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        await #expect(throws: EncryptedExchange.Failure.invalidResponse) {
            try await outbox.openPlaceholders(user: "user", exchange: wrong)
        }
        #expect(try await store.task(TaskID("t"))?.title == envelope)
        try await outbox.openPlaceholders(user: "user", exchange: EncryptedExchange(cipher: cipher))
        let currentResults = try await store.searchSnapshot("bluebird")
        #expect(currentResults.map(\.id) == [TaskID("t")])
        let reopened = try open("account", upgrade: false)
        #expect(try await reopened.task(TaskID("t"))?.title == title)
        #expect(try await reopened.task(TaskID("t"))?.notes == "untransmitted")
        let results = try await reopened.searchSnapshot("bluebird")
        #expect(results.map(\.id) == [TaskID("t")])
        #expect(try await reopened.syncCheckpoint().cursor == 9)
        #expect(try await reopened.pendingOps(.all, limit: nil).map(\.id) == [edit.id])
        let unknown = try await reopened.read { tx in try tx.fieldRegister(.task("t"), field: "unknown") }
        #expect(unknown?.value == JSONCoding.encode("enc:future:protected"))
        #expect(try Data(contentsOf: url).range(of: Data(title.utf8)) == nil)
    }
}
#endif
