import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A note edited here while another app turned the note into a document (issues #81, #49).
/// OpenTodo 1.25.1 writes `notes_doc` and the unchanged text as a newer `description` when a
/// task is opened, also when only its title is edited. The server's value stays the winner;
/// the text entered here is kept beside it.
@Suite("SyncEngine: note edits that lose to a new document")
struct ConcurrentNoteEditsTests {
    /// A synced task `t` with a plain note, on the in-memory or the SQLite store.
    private func synced(sqlite: Bool = false, projectID: String? = nil) async throws -> (FakeSyncServer, Device) {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Title"), ts: 1)
        server.write("task", "t", "description", .string("Old note"), ts: 1)
        if let projectID {
            server.update { $0.memberships = [projectID] }
            server.write("project", projectID, "name", .string("Shared"), ts: 1)
            server.write("task", "t", "project_id", .string(projectID), ts: 1)
        }
        let device = try sqlite ? Device(sqlite: "sqlite") : Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        return (server, device)
    }

    /// Edits the note here and returns its op.
    private func edit(_ text: String, on device: Device) async throws -> PendingOp {
        try await device.edit("t", .description, JSONCoding.encode(text))
        return try #require(try await device.store.pendingOps(.all, limit: nil).last)
    }

    /// The web app opens the task and changes its title only.
    private func openElsewhere(_ server: FakeSyncServer, ts: Int64, text: String = "Old note") {
        server.write("task", "t", "title", .string("Renamed elsewhere"), ts: ts)
        server.write("task", "t", "notes_doc", .string("ydoc:v1:AQID"), ts: ts)
        server.write("task", "t", "description", .string(text), ts: ts)
    }

    private func recovered(_ device: Device) async throws -> RecoveredNote? {
        try await device.store.read { try $0.recoveredNote(for: "t") }
    }

    /// Whether any text is still stored for `t`: recovered, or waiting to be judged.
    private func keepsText(_ device: Device) async throws -> Bool {
        try await device.store.read { tx in
            let kept = [try tx.syncMetadata("recovered_note.t"), try tx.syncMetadata(ConcurrentNoteEdits.key)]
            return kept.contains { $0 != nil }
        }
    }

    @Test("The text is kept; the server's value stays the winner and nothing is sent again", arguments: [false, true])
    func kept(sqlite: Bool) async throws {
        let (server, device) = try await synced(sqlite: sqlite)
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
        let task = try #require(try await device.store.task("t"))
        #expect(task.title == "Renamed elsewhere")
        #expect(task.notes == "Old note")
        #expect(task.serverFacts.hasNoteDocument)
        #expect(task.syncState == .synced)
        #expect(try await device.registerValues() == serverRegisterValues(server))
        #expect(server.values("task", "t")["description"] == .string("Old note"))

        await device.engine(server).sync()
        #expect(server.requests.flatMap(\.ops).map(\.id) == [mine.id.rawValue])
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)

        try await device.store.write { try $0.discardRecoveredNote(for: "t", id: mine.id.rawValue) }
        await device.engine(server).sync()
        #expect(try await recovered(device) == nil)
        #expect(try await keepsText(device) == false)
    }

    @Test("The document may arrive on later pages, over several runs", arguments: [false, true])
    func laterPages(sqlite: Bool) async throws {
        let (server, device) = try await synced(sqlite: sqlite)
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)
        server.update { $0.pageSize = 1 }
        var configuration = SyncEngineConfiguration.tests
        configuration.maximumExchangesPerRun = 1

        var yielded = 0
        while yielded < 20 {
            // A new engine each time, as after a restart.
            let report = await device.engine(server, configuration: configuration).sync()
            guard report.outcome == .yielded else {
                #expect(report.outcome == .completed)
                break
            }
            yielded += 1
            #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty, "acknowledged by the first page")
            #expect(try await recovered(device) == nil)
        }

        #expect(yielded > 1)
        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
    }

    @Test("An answer that was lost, or not stored, keeps the text once when the edit is sent again")
    func lostAnswer() async throws {
        let (server, device) = try await synced(sqlite: true)
        let mine = try await edit("Written offline", on: device)
        server.update { $0.faults = [.lostResponse] }
        await device.engine(server).sync()
        openElsewhere(server, ts: mine.ts + 1_000)

        device.crash(at: .serverCursorAdvanced)
        #expect(await device.engine(server).sync().outcome == .localStoreFailure)
        #expect(try await keepsText(device) == false)

        await device.engine(server).sync()

        #expect(server.requests.flatMap(\.ops).map(\.id) == Array(repeating: mine.id.rawValue, count: 3))
        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
        try await device.store.write { try $0.discardRecoveredNote(for: "t", id: mine.id.rawValue) }
        #expect(try await keepsText(device) == false)
    }

    @Test("The document was pulled while the edit was held for a blocked request")
    func heldEdit() async throws {
        let (server, device) = try await synced()
        let mine = try await edit("Written offline", on: device)
        server.update { $0.faults = [.failure(.challenge(cfRay: nil))] }
        await device.engine(server).sync()
        #expect(try await device.store.pendingOps(.all, limit: nil).first?.status.isFailed == true)
        openElsewhere(server, ts: mine.ts + 1_000)

        await device.engine(server).sync()

        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
    }

    @Test("A server restore: the text is judged after the pull from zero")
    func generationChange() async throws {
        let (server, device) = try await synced()
        let mine = try await edit("Written offline", on: device)
        server.restore(server.backup(), generation: "generation-2")
        openElsewhere(server, ts: mine.ts + 1_000)

        let report = await device.engine(server).sync()

        #expect(report.outcome == .completed)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
    }

    // MARK: Several edits here

    @Test("An edit made while the one before it was being sent takes its place")
    func editDuringExchange() async throws {
        let (server, device) = try await synced()
        let first = try await edit("First", on: device)
        openElsewhere(server, ts: first.ts + 1_000)
        let transport = HookedTransport(server) { exchange in
            if exchange == 0 { try await device.edit("t", .description, JSONCoding.encode("First and second")) }
        }

        await device.engine(transport).sync()

        let note = try #require(try await recovered(device))
        #expect(note.text == "First and second")
        try await device.store.write { try $0.discardRecoveredNote(for: "t", id: note.id) }
        #expect(try await keepsText(device) == false)
    }

    @Test("A newer queued edit decides: it wins, or the text comes back once it is undone", arguments: [false, true])
    func newerEditQueued(undone: Bool) async throws {
        let (server, device) = try await synced()
        let first = try await edit("First", on: device)
        device.clock.advance(by: 10)
        let second = try await edit("Second", on: device)
        try await device.store.markOpsFailed([second.id], error: .contract())
        openElsewhere(server, ts: first.ts + 1_000)
        await device.engine(server).sync()
        #expect(try await device.store.pendingOps(.all, limit: nil).map(\.id) == [second.id])
        #expect(try await recovered(device) == nil)

        if undone {
            try await device.store.removePendingOps([second.id])
        } else {
            try await device.store.retryFailedOps()
        }
        await device.engine(server).sync()

        if undone {
            #expect(try await recovered(device) == RecoveredNote(id: first.id.rawValue, text: "First"))
        } else {
            #expect(server.values("task", "t")["description"] == .string("Second"))
            #expect(try await keepsText(device) == false)
        }
    }

    @Test("An older failed edit that Retry sends later never takes the place of the newer text")
    func olderEditRetried() async throws {
        let (server, device) = try await synced()
        let first = try await edit("First", on: device)
        try await device.store.markOpsFailed([first.id], error: .contract())
        let second = try await edit("Second", on: device)
        openElsewhere(server, ts: second.ts + 1_000)
        await device.engine(server).sync()
        #expect(try await recovered(device) == RecoveredNote(id: second.id.rawValue, text: "Second"))

        try await device.store.retryFailedOps()
        await device.engine(server).sync()

        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await recovered(device) == RecoveredNote(id: second.id.rawValue, text: "Second"))
        try await device.store.write { try $0.discardRecoveredNote(for: "t", id: second.id.rawValue) }
        #expect(try await keepsText(device) == false)
    }

    // MARK: What stays with the winner rule

    enum Ordinary: CaseIterable, Sendable {
        case plainNoteElsewhere, titleOnlyHere, newerHere, clearedHere, sameText, refused
    }

    @Test("Other concurrent changes keep nothing", arguments: Ordinary.allCases)
    func ordinary(_ change: Ordinary) async throws {
        let (server, device) = try await synced()
        switch change {
        case .plainNoteElsewhere:
            let mine = try await edit("Mine", on: device)
            server.write("task", "t", "description", .string("Theirs"), ts: mine.ts + 1_000)
        case .titleOnlyHere:
            try await device.edit("t", .title, JSONCoding.encode("Mine"))
            openElsewhere(server, ts: JSONCoding.milliseconds(device.clock.now) + 1_000)
        case .newerHere:
            let mine = try await edit("Mine", on: device)
            openElsewhere(server, ts: mine.ts - 1_000)
        case .clearedHere:
            let mine = try await edit("", on: device)
            openElsewhere(server, ts: mine.ts + 1_000)
        case .sameText:
            let mine = try await edit("Mine", on: device)
            openElsewhere(server, ts: mine.ts + 1_000, text: "Mine\n")
        case .refused:
            // Shown as a refused change of the task, with the text (issue #299).
            let mine = try await edit("Mine", on: device)
            openElsewhere(server, ts: mine.ts + 1_000)
            server.update { state in state.refuse = { $0.field == "description" ? "forbidden" : nil } }
        }

        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(try await recovered(device) == nil)
        #expect(try await keepsText(device) == false)
        let refused = try await device.store.pendingOps(.all, limit: nil).filter(\.status.isRejected)
        #expect(refused.count == (change == .refused ? 1 : 0))
    }

    @Test("The note a task was created with reached the other app before it was replaced there")
    func createdHere() async throws {
        let (server, device) = try await synced()
        let now = device.clock.now
        let task = TaskItem(id: "new", title: "New", notes: "From here", createdAt: now)
        let fields: [TaskField] = [.title, .description, .createdAt]
        let ops = fields.map { LocalOp(entity: .task("new"), field: $0.rawValue, value: $0.value(of: task)) }
        try await device.store.applyLocalChange(
            LocalChange(commandID: .generate(), tasks: [task], ops: ops, now: now))
        server.update { $0.faults = [.lostResponse] }
        await device.engine(server).sync()
        let ts = JSONCoding.milliseconds(now) + 1_000
        server.write("task", "new", "notes_doc", .string("ydoc:v1:AQID"), ts: ts)
        server.write("task", "new", "description", .string("Rewritten there"), ts: ts)

        await device.engine(server).sync()

        #expect(try await device.store.task("new")?.notes == "Rewritten there")
        #expect(try await device.store.read { try $0.recoveredNote(for: "new") } == nil)
        #expect(try await keepsText(device) == false)
    }

    // MARK: Deleted tasks and lost access

    @Test("A purge in the same pull keeps no text, on one page or several", arguments: [1_000, 1])
    func purged(pageSize: Int) async throws {
        let (server, device) = try await synced(sqlite: true)
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)
        server.purge("task", "t")
        server.update { $0.pageSize = pageSize }

        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(try await device.store.task("t") == nil)
        #expect(try await recovered(device) == nil)
        #expect(try await keepsText(device) == false)
    }

    @Test("Losing access to the shared project removes the recovered text", arguments: [false, true])
    func accessLost(sqlite: Bool) async throws {
        let (server, device) = try await synced(sqlite: sqlite, projectID: "shared")
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)
        await device.engine(server).sync()
        #expect(try await recovered(device)?.text == "Written offline")

        server.update { $0.memberships = [] }
        await device.engine(server).sync()

        #expect(try await device.store.task("t") == nil)
        #expect(try await keepsText(device) == false)
    }

    @Test("A task deleted elsewhere hides the text until it is restored")
    func trashed() async throws {
        let (server, device) = try await synced()
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)
        server.write("task", "t", "deleted_at", .number(Double(mine.ts)), ts: mine.ts + 2_000)
        await device.engine(server).sync()
        #expect(try await device.store.task("t")?.isDeleted == true)
        #expect(try await recovered(device) == nil)

        server.write("task", "t", "deleted_at", .null, ts: mine.ts + 3_000)
        await device.engine(server).sync()

        #expect(try await recovered(device) == RecoveredNote(id: mine.id.rawValue, text: "Written offline"))
    }

    @Test("Another account's store never holds the text")
    func otherAccount() async throws {
        let (server, device) = try await synced(sqlite: true)
        let (otherServer, other) = try await synced(sqlite: true)
        let mine = try await edit("Written offline", on: device)
        openElsewhere(server, ts: mine.ts + 1_000)
        openElsewhere(otherServer, ts: mine.ts + 1_000)

        await device.engine(server).sync()
        await other.engine(otherServer).sync()

        #expect(try await recovered(device) != nil)
        #expect(try await recovered(other) == nil)
        #expect(try await keepsText(other) == false)
    }
}
