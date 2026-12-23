import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence

/// The text of a note edit that lost to the note's new document (issues #81, #49): kept in
/// the account's store until the user discards it.
@Suite("LocalStore: recovered note texts")
struct RecoveredNoteStoreTests {
    private let first = RecoveredNote(id: "op-1", text: "First\n\nwith \"quotes\" and ü")
    private let second = RecoveredNote(id: "op-2", text: "Second")

    /// A store with the tasks `a` and `b`.
    private func seed(_ store: any LocalStore) async throws {
        try await store.write { tx in
            for id in ["a", "b"] {
                try tx.upsertTask(TaskItem(id: TaskID(id), title: id, createdAt: Fixtures.referenceDate))
            }
        }
    }

    private func save(_ note: RecoveredNote, for id: TaskID = "a", in store: any LocalStore) async throws {
        try await store.write { try $0.saveRecoveredNote(note, for: id) }
    }

    private func recovered(_ id: TaskID = "a", in store: any LocalStore) async throws -> RecoveredNote? {
        try await store.read { try $0.recoveredNote(for: id) }
    }

    @Test("Kept per task, once per ID, and never as a change to send", arguments: StoreKind.allCases)
    func saved(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store)
        #expect(try await recovered(in: store) == nil)

        try await save(first, in: store)
        try await save(first, in: store)

        #expect(try await recovered(in: store) == first)
        #expect(try await recovered("b", in: store) == nil)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await store.fieldRegisters().isEmpty)
        #expect(try await store.outboxSummary() == OutboxSummary())
        #expect(try await store.task("a")?.notes == nil)
        try await store.write { try $0.discardRecoveredNote(for: "a", id: first.id) }
        #expect(try await recovered(in: store) == nil)
    }

    @Test("A view that shows an earlier text never discards the newer one", arguments: StoreKind.allCases)
    func staleDiscard(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store)
        try await save(first, in: store)
        let shown = try #require(try await recovered(in: store))
        try await save(second, in: store)

        try await store.write { try $0.discardRecoveredNote(for: "a", id: shown.id) }

        #expect(try await recovered(in: store) == second)
        // Unknown IDs, another task's and a second discard change nothing.
        try await store.write { tx in
            try tx.discardRecoveredNote(for: "a", id: shown.id)
            try tx.discardRecoveredNote(for: "b", id: second.id)
        }
        #expect(try await recovered(in: store) == second)
    }

    @Test("A newer text never replaces one that was not discarded yet", arguments: StoreKind.allCases)
    func bothKept(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store)
        try await save(first, in: store)
        try await save(second, in: store)
        #expect(try await recovered(in: store) == second)

        try await store.write { try $0.discardRecoveredNote(for: "a", id: second.id) }

        #expect(try await recovered(in: store) == first)
    }

    @Test("Hidden while the task is in the Trash, removed when it is purged", arguments: StoreKind.allCases)
    func deletedTask(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store)
        try await save(first, in: store)
        try await save(second, for: "b", in: store)
        for deletedAt in [Fixtures.referenceDate, nil] {
            try await store.write { tx in
                var task = try #require(try tx.task("a"))
                task.deletedAt = deletedAt
                try tx.upsertTask(task)
            }
            #expect(try await recovered(in: store) == (deletedAt == nil ? first : nil))
        }

        try await store.applyServerChanges(ServerChanges(purged: [.task("a")], cursor: 1))

        #expect(try await recovered(in: store) == nil)
        #expect(try await store.read { try $0.syncMetadata("recovered_note.a") } == nil)
        // The same ID again, for example after a restore, starts without it.
        try await seed(store)
        #expect(try await recovered(in: store) == nil)
        #expect(try await recovered("b", in: store) == second)
    }

    @Test("A list that does not decode reads as none and is replaced", arguments: StoreKind.allCases)
    func damagedList(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store)
        try await store.write { try $0.setSyncMetadata(json("{"), for: "recovered_note.a") }
        #expect(try await recovered(in: store) == nil)

        try await save(first, in: store)

        #expect(try await recovered(in: store) == first)
    }

    @Test("Survives a restart")
    func reopened() async throws {
        let url = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = try SQLiteLocalStore(fileURL: url)
        try await seed(store)
        try await save(first, in: store)

        let reopened = try SQLiteLocalStore(fileURL: url)
        #expect(try await recovered(in: reopened) == first)
    }

    #if DEBUG && canImport(CryptoKit) && canImport(Darwin)
    @Test("An encrypted account keeps the text only inside its sealed store")
    func sealed() async throws {
        let url = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var key: Data?
        func open() throws -> SQLiteLocalStore {
            try SQLiteLocalStore.sealed(
                at: url, accountID: "alice", server: URL(string: "https://one.example.invalid")!,
                loadKey: { key }, saveKey: { key = $0 })
        }
        let note = RecoveredNote(id: "op-1", text: "invented private note")
        let store = try open()
        try await seed(store)
        try await save(note, in: store)

        let folder = url.deletingLastPathComponent()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data(note.text.utf8)) == nil)
        }
        let reopened = try open()
        #expect(try await recovered(in: reopened) == note)
        try await reopened.write { try $0.discardRecoveredNote(for: "a", id: note.id) }
        let discarded = try open()
        #expect(try await recovered(in: discarded) == nil)
    }
    #endif
}
