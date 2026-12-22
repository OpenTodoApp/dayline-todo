#if DEBUG && canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import GRDB
import OpenTodoModel
import SQLCipher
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
            return try SQLiteLocalStore.sealed(
                at: url, accountID: id, server: URL(string: "https://\(host).example.invalid")!,
                loadKey: { key }, saveKey: { key = $0 })
        }
    }

    @Test("The latest edit is searchable on disk immediately after each sealed transaction")
    func searchAcrossReopens() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        var store = try fixture.open()
        for title in ["cobalt", "orchid"] {
            try await store.write { tx in
                try tx.upsertTask(TaskItem(id: "sample", title: title, createdAt: Date()))
            }
            store = try fixture.open()
            let matches = try await store.searchSnapshot(title)
            #expect(matches.map(\.id) == ["sample"])
        }
        let obsolete = try await store.searchSnapshot("cobalt")
        #expect(obsolete.isEmpty)
    }

    #if os(macOS)
    /// Process-wide bytes charged by macOS, including WAL and journal traffic. A checkpoint
    /// or delayed write can fall outside the interval, so this is a diagnostic only.
    private static func bytesWritten() throws -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { throw CocoaError(.fileReadUnknown) }
        return info.ri_diskio_byteswritten
    }

    /// Run separately to keep the process high-water mark comparable across runs.
    @Test(
        "Measure small writes to a large ordinary or sealed store",
        .enabled(if: ["1", "ordinary"].contains(ProcessInfo.processInfo.environment["DAYLINE_SEALED_PROFILE"] ?? "")))
    func profileWrites() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let plain = ProcessInfo.processInfo.environment["DAYLINE_SEALED_PROFILE"] == "ordinary"
        let store = try plain ? SQLiteLocalStore(fileURL: fixture.url) : fixture.open()
        try await store.write { tx in
            try tx.setSyncMetadata(Data(repeating: 5, count: 24 * 1024 * 1024), for: "padding")
            try tx.setSyncMetadata(Data([0]), for: "small")
        }
        let clock = ContinuousClock()
        for changed in [false, true] {
            let before = try Self.bytesWritten()
            let start = clock.now
            for index in 1...8 {
                try await store.write { tx in
                    try tx.setSyncMetadata(Data([changed ? UInt8(index) : 0]), for: "small")
                    try tx.setSyncCheckpoint(tx.syncCheckpoint())
                }
            }
            let elapsed = start.duration(to: clock.now)
            let after = try Self.bytesWritten()
            try #require(after >= before)
            var usage = rusage()
            guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CocoaError(.fileReadUnknown) }
            print(
                "ordinary=\(plain) changed=\(changed) elapsed=\(elapsed)",
                "diskBytesWritten=\(after - before) maxRSS=\(usage.ru_maxrss)")
        }
        try store.closeForUpgrade()
        let reopened = try plain ? SQLiteLocalStore(fileURL: fixture.url) : fixture.open()
        #expect(try await reopened.read { try $0.syncMetadata("small") } == Data([8]))
    }
    #endif

    @Test("Unchanged sync metadata and checkpoints leave encrypted pages untouched")
    func unchangedSync() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = try fixture.open()
        let id = try await store.syncCheckpoint().deviceID
        let checkpoint = SyncCheckpoint(deviceID: id, cursor: 9, generation: "one", lastSyncedAt: Date())
        try await store.write { tx in
            try tx.setSyncMetadata(Data([1, 2]), for: "example")
            try tx.setSyncCheckpoint(checkpoint)
        }
        let original = try Data(contentsOf: fixture.url)
        try await store.write { tx in
            try tx.setSyncMetadata(Data([1, 2]), for: "example")
            try tx.setSyncCheckpoint(checkpoint)
            try tx.setSyncMetadata(nil, for: "absent")
        }
        #expect(try Data(contentsOf: fixture.url) == original)
        try await store.write { try $0.setSyncCheckpoint(SyncCheckpoint(deviceID: id, cursor: 9)) }
        let cleared = try Data(contentsOf: fixture.url)
        #expect(cleared != original)
        try await store.write { try $0.setSyncMetadata(Data([1, 3]), for: "example") }
        #expect(try Data(contentsOf: fixture.url) != cleared)
        let reopened = try fixture.open()
        #expect(try await reopened.syncCheckpoint() == SyncCheckpoint(deviceID: id, cursor: 9))
        #expect(try await reopened.read { try $0.syncMetadata("example") } == Data([1, 3]))
    }

    @Test("External changes to the last encrypted page block further writes")
    func changedTail() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = try fixture.open()
        try await store.write { try $0.setSyncMetadata(Data(count: 600_000), for: "padding") }
        var bytes = try Data(contentsOf: fixture.url)
        try #require(bytes.count > 512 * 1024)
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: fixture.url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) {
            try await store.write { try $0.setSyncMetadata(Data([1]), for: "small") }
        }
        #expect(try Data(contentsOf: fixture.url) == bytes)
        // The corrupted page must never be treated as valid data. Check the
        // untouched state after restoring the original byte in this fixture.
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: fixture.url)
        let reopened = try fixture.open()
        #expect(try await reopened.read { try $0.syncMetadata("small") } == nil)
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

    @Test("A stale writer leaves the newer commit untouched")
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
        // The rejected writer still sees the current committed value through SQLite.
        #expect(try await old.read { try $0.syncMetadata("example") } == Data([1]))
        #expect(try Data(contentsOf: fixture.url) == bytes)
    }

    @Test("A large rolled-back write leaves the same encrypted connection usable")
    func rollbackAfterPageSpill() async throws {
        struct Stop: Error {}
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = try fixture.open()
        try await store.write { try $0.setSyncMetadata(Data([1]), for: "example") }
        await #expect(throws: Stop.self) {
            try await store.write { tx in
                try tx.setSyncMetadata(Data([2]), for: "example")
                try tx.setSyncMetadata(Data(repeating: 3, count: 8 * 1024 * 1024), for: "large")
                throw Stop()
            }
        }
        #expect(try await store.read { try $0.syncMetadata("example") } == Data([1]))
        try await store.write { try $0.setSyncMetadata(Data([4]), for: "example") }
        let reopened = try fixture.open()
        #expect(try await reopened.read { try $0.syncMetadata("large") } == nil)
        #expect(try await reopened.read { try $0.syncMetadata("example") } == Data([4]))
    }

    @Test("A small edit changes only a few encrypted pages")
    func incrementalWrite() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = try fixture.open()
        try await store.write { tx in
            try tx.setSyncMetadata(Data(repeating: 1, count: 4 * 1024 * 1024), for: "large")
            try tx.setSyncMetadata(Data([2]), for: "example")
        }
        let before = try Data(contentsOf: fixture.url)
        try await store.write { try $0.setSyncMetadata(Data([3]), for: "example") }
        let after = try Data(contentsOf: fixture.url)
        try #require(before.count == after.count && before.count.isMultiple(of: 4096))
        let changed = stride(from: 0, to: before.count, by: 4096).filter { offset in
            let page = offset..<(offset + 4096)
            return before[page] != after[page]
        }
        #expect((1...12).contains(changed.count))
        let reopened = try fixture.open()
        #expect(try await reopened.read { try $0.syncMetadata("example") } == Data([3]))
    }

    @Test("The previous AES-GCM database upgrades with its key, cursor and pending edit")
    func upgradeSealedImage() async throws {
        var fixture = try Fixture()
        defer { fixture.cleanUp() }
        // The old writer sealed sqlite3_serialize output from an in-memory pager.
        let memory = try DatabaseQueue(configuration: SQLiteLocalStore.configuration(restricted: true))
        try await seedLegacy(memory)
        let plain = try await memory.read { db in
            var count: Int64 = 0
            let bytes = try #require(sqlite3_serialize(db.sqliteConnection, "main", &count, 0))
            defer { sqlite3_free(bytes) }
            return Data(bytes: bytes, count: Int(count))
        }
        try memory.close()
        let context = try JSONEncoder().encode(["dayline.sqlite.v1", "alice", "https://one.example.invalid"])
        let key = SymmetricKey(size: .bits256)
        fixture.key = key.withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(plain, using: key, authenticating: context)
        let old = try #require(box.combined)
        try old.write(to: fixture.url)
        #expect(throws: DatabaseUnavailable(.openFailed)) { try fixture.open("bob") }
        #expect(try Data(contentsOf: fixture.url) == old)
        let store = try fixture.open()
        #expect(try await store.syncCheckpoint() == SyncCheckpoint(deviceID: "device", cursor: 9))
        #expect(try await store.read { try $0.pendingOps(.all, limit: nil) }.map(\.id) == ["edit"])
        let file = try Data(contentsOf: fixture.url)
        #expect(file.count.isMultiple(of: 4096))
        #expect(file.range(of: Data("unsent test title".utf8)) == nil)
        #expect(try await fixture.open().syncCheckpoint().cursor == 9)
    }

    private func writeLegacy(_ url: URL) async throws {
        let queue = try DatabaseQueue(path: url.path, configuration: SQLiteLocalStore.configuration(restricted: true))
        try await seedLegacy(queue)
        try queue.close()
    }

    private func seedLegacy(_ queue: DatabaseQueue) async throws {
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("u".utf8), for: "account_user_id")
            try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: "device", cursor: 9))
            try tx.upsertTask(TaskItem(id: "t1", title: "unsent test title", createdAt: Date()))
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: "edit", entity: .task("t1"), field: "title", value: Data(#""unsent test title""#.utf8),
                    ts: 1, device: "device", createdAt: Date()))
        }
    }

    private func fingerprint(_ bytes: Data) -> String {
        CryptoKit.SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    @Test("Conversion resumes on either side of replacement and preserves pending edits", arguments: [1, 2])
    func interruptedConversion(_ interruption: Int) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await writeLegacy(fixture.url)
        let old = try Data(contentsOf: fixture.url)
        let digest = fingerprint(old)
        var item: Data?
        var writes = 0
        func open(_ optIn: String?, account: String = "alice") throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: fixture.url, accountID: account, server: URL(string: "https://one.example.invalid")!,
                legacySHA256: optIn, expectedUser: "u", loadKey: { item },
                saveKey: { bytes in
                    writes += 1
                    if writes == interruption {
                        if writes == 1 { item = bytes }
                        throw DatabaseUnavailable(.openFailed)
                    }
                    item = bytes
                })
        }
        let failure = DatabaseUnavailable(.openFailed)
        #expect(throws: failure) { try open(nil) }
        #expect(throws: failure) { try open(String(repeating: "0", count: 64)) }
        #expect(item == nil)
        #expect(throws: failure) { try open(digest) }
        #expect(writes == interruption)
        let interrupted = try Data(contentsOf: fixture.url)
        #expect((interrupted == old) == (interruption == 1))
        if interruption == 1 { #expect(throws: failure) { try open(nil) } }
        #expect(throws: failure) { try open(digest, account: "bob") }
        #expect(try Data(contentsOf: fixture.url) == interrupted)
        _ = try open(interruption == 1 ? digest : nil)
        #expect(item?.count == 32)
        let reopened = try open(nil)
        let checkpoint = try await reopened.syncCheckpoint()
        #expect(checkpoint.deviceID == "device" && checkpoint.cursor == 9)
        #expect(try await reopened.searchSnapshot("unsent").map(\.id) == ["t1"])
        let ops = try await reopened.read { try $0.pendingOps(.all, limit: nil) }
        #expect(ops.map(\.id) == ["edit"])
        #expect(ops.first?.value == Data(#""unsent test title""#.utf8))
        #expect(try Data(contentsOf: fixture.url).range(of: Data("unsent test title".utf8)) == nil)
        // Replacing an established store with its old plaintext cannot trigger another conversion.
        try old.write(to: fixture.url)
        #expect(throws: failure) { try open(digest) }
        #expect(try Data(contentsOf: fixture.url) == old)
    }

    @Test("Even an exact import request refuses SQLite sidecars", arguments: ["-wal", "-shm", "-journal"])
    func sidecar(_ suffix: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await writeLegacy(fixture.url)
        let old = try Data(contentsOf: fixture.url)
        let sidecar = URL(fileURLWithPath: fixture.url.path + suffix)
        let journal = Data("Synthetic uncheckpointed data".utf8)
        try journal.write(to: sidecar)
        #expect(throws: DatabaseUnavailable(.openFailed)) {
            try SQLiteLocalStore.sealed(
                at: fixture.url, accountID: "alice", server: URL(string: "https://one.example.invalid")!,
                legacySHA256: fingerprint(old), expectedUser: "u", loadKey: { nil },
                saveKey: { _ in Issue.record("Unexpected key write") })
        }
        #expect(try Data(contentsOf: fixture.url) == old)
        #expect(try Data(contentsOf: sidecar) == journal)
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
