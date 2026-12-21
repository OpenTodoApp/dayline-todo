#if DEBUG && canImport(CryptoKit) && canImport(Darwin)
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

@Suite("Sealed local SQLite images")
struct SealedSQLiteTests {
    private struct Fixture {
        let url: URL
        var key: Data?

        init() throws { url = try TemporaryDatabase.makeURL() }

        func cleanUp() { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        mutating func open(_ id: String = "alice", host: String = "one") throws -> SQLiteLocalStore {
            let previous = key
            return try SQLiteLocalStore.sealed(
                at: url, accountID: id, server: URL(string: "https://\(host).example.invalid")!,
                loadKey: { previous }, saveKey: { key = $0 })
        }
    }

    @Test("The encrypted image survives page growth and two reopens with no plaintext or journal")
    func roundTrip() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = try fixture.open()
        let id = try await first.syncCheckpoint().deviceID
        let text = Data(String(repeating: "invented personal title", count: 5000).utf8)
        try await first.write { try $0.setSyncMetadata(text, for: "example") }
        let file = try Data(contentsOf: fixture.url)
        #expect(!file.starts(with: Data("SQLite format".utf8)))
        #expect(file.range(of: Data("invented personal title".utf8)) == nil)
        #expect(fixture.key?.count == 32)
        let second = try fixture.open()
        #expect(try await second.read { try $0.syncMetadata("example") } == text)
        try await second.write { try $0.setSyncMetadata(Data([7]), for: "example") }
        let third = try fixture.open()
        #expect(try await third.syncCheckpoint().deviceID == id)
        #expect(try await third.read { try $0.syncMetadata("example") } == Data([7]))
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.url.deletingLastPathComponent().path)
        #expect(files == ["store.sqlite"])
    }

    @Test("Missing or wrong keys, another account or server and modified bytes never replace the store")
    func mismatched() throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        _ = try fixture.open()
        var bytes = try Data(contentsOf: fixture.url)
        let failure = DatabaseUnavailable(.openFailed)
        #expect(throws: failure) { try fixture.open("bob") }
        #expect(throws: failure) { try fixture.open(host: "two") }
        let original = fixture.key
        fixture.key = nil
        #expect(throws: failure) { try fixture.open() }
        #expect(fixture.key == nil)
        fixture.key = Data(repeating: 3, count: 32)
        #expect(throws: failure) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.url) == bytes)
        fixture.key = original
        bytes[30] ^= 1
        try bytes.write(to: fixture.url)
        #expect(throws: failure) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.url) == bytes)
    }

    @Test("A stale writer rolls back in memory and leaves the newer file untouched")
    func conflict() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let old = try fixture.open()
        let current = try fixture.open()
        try await current.write { try $0.setSyncMetadata(Data([1]), for: "example") }
        let bytes = try Data(contentsOf: fixture.url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) {
            try await old.write { try $0.setSyncMetadata(Data([2]), for: "example") }
        }
        #expect(try await old.read { try $0.syncMetadata("example") } == nil)
        #expect(try Data(contentsOf: fixture.url) == bytes)
    }

    @Test("A write over the prototype limit rolls back and the next small write survives")
    func oversized() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = try fixture.open()
        let bytes = try Data(contentsOf: fixture.url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) {
            try await store.write { tx in
                try tx.setSyncMetadata(Data(repeating: 1, count: 32 * 1024 * 1024), for: "example")
            }
        }
        #expect(try await store.read { try $0.syncMetadata("example") == nil })
        #expect(try Data(contentsOf: fixture.url) == bytes)
        try await store.write { try $0.setSyncMetadata(Data([3]), for: "example") }
        let reopened = try fixture.open()
        #expect(try await reopened.read { try $0.syncMetadata("example") } == Data([3]))
    }

    @Test("Old databases and sidecars are left alone")
    func legacy() throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let legacy = Data("SQLite format 3 - synthetic legacy store".utf8)
        try legacy.write(to: fixture.url)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try fixture.open() }
        #expect(try Data(contentsOf: fixture.url) == legacy)
        #expect(fixture.key == nil)
        try FileManager.default.moveItem(at: fixture.url, to: URL(fileURLWithPath: fixture.url.path + "-wal"))
        #expect(throws: DatabaseUnavailable(.openFailed)) { try fixture.open() }
        #expect(fixture.key == nil)
    }
}
#endif
