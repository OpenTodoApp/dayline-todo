import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import Testing

/// The row is for display only. Detail, undo and disclosure checks need the original task.
struct LiveRowPayloadTests {
    private static let label = TaskLabel(id: "red", name: "Errand", color: "#ef4444", position: 1)

    private static func task(_ id: TaskID, notes: String, workspace: WorkspaceID? = nil) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic task", notes: notes, sector: TimeSector(wireValue: "2026-04"),
            labelIDs: [label.id], location: TaskLocation(name: "Garage"), workspaceID: workspace,
            assigneeID: "me", createdAt: Fixtures.referenceDate)
    }

    private func screens(_ repository: any Repository) -> [AsyncStream<[TaskItem]>] {
        [repository.plannedRows(), repository.assignedRows(), repository.labelRows(Self.label.id)]
    }

    @Test("List previews keep their workspace, and opening them retrieves the complete task")
    func workspacePreviews() async throws {
        let local = Self.task("here", notes: String(repeating: "abc", count: 20_000))
        let remote = Self.task("there", notes: "Other workspace", workspace: "work")
        let h = try await Harness(.sqlite, tasks: [local, remote], labels: [Self.label], userID: "me")
        let directory = try JSONEncoder().encode([
            Workspace(id: "home", name: "Personal", isDefault: true),
            Workspace(id: "work", name: "Work"),
        ])
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        let choice = WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": "home"]))
        let repo = WorkspaceScopedRepository(base: h.repository, selection: choice)
        let streams = screens(repo)
        for stream in streams {
            let rows = try #require(await firstValue(from: stream))
            #expect(rows.map(\.id) == [local.id])
            let row = try #require(rows.first)
            #expect(row.notes == local.notes.map { String($0.prefix(SQLiteQueries.rowNotesLength)) })
            #expect(row.location == nil)
            let detail = try #require(try await repo.currentTask(row.id))
            #expect(detail.notes == local.notes)
            #expect(detail.location == local.location)
        }
        choice.choose("work")
        for stream in screens(repo) {
            let rows = try #require(await firstValue(from: stream))
            #expect(rows.map(\.id) == [remote.id])
            #expect(rows.first?.notes == remote.notes)
        }
    }

    @Test("Two windows follow edits after an empty first read and keep separate list filters")
    func livePreviews() async throws {
        let h = try await Harness(.sqlite, labels: [Self.label], userID: "me")
        let streams = screens(h.repository) + screens(h.repository)
        for stream in streams {
            #expect(await firstValue(from: stream) == [])
        }
        let task = Self.task("new", notes: String(repeating: "abc", count: 10_000))
        try await h.store.write { try $0.upsertTask(task) }
        for stream in streams {
            let rows = try #require(await firstValue(from: stream, where: { !$0.isEmpty }))
            #expect(rows.map(\.id) == [task.id])
            #expect(rows.first?.notes?.count == SQLiteQueries.rowNotesLength)
        }

        try await h.store.write { tx in
            var changed = task
            changed.assigneeID = "another"
            changed.labelIDs = []
            changed.notes = "Revised"
            try tx.upsertTask(changed)
        }
        for (index, stream) in streams.enumerated() {
            if index.isMultiple(of: 3) {
                let rows = try #require(await firstValue(from: stream, where: { $0.first?.notes == "Revised" }))
                #expect(rows.map(\.id) == [task.id])
            } else {
                #expect(await firstValue(from: stream, where: { $0.isEmpty }) == [])
            }
        }
    }

    @Test("An encrypted note never reaches a preview, but remains detectable on the full read")
    func encryptedNotes() async throws {
        let task = Self.task("sealed", notes: "enc:v2:YWJjZA")
        let h = try await Harness(.sqlite, tasks: [task], labels: [Self.label], userID: "me")
        for stream in screens(h.repository) {
            let rows = try #require(await firstValue(from: stream))
            #expect(rows.map(\.id) == [task.id])
            #expect(rows.first?.notes == nil)
        }
        let repo = h.repository
        for stream in [repo.planned(), repo.assignedToMe(), repo.labelTasks(Self.label.id)] {
            let rows = try #require(await firstValue(from: stream))
            #expect(rows.first?.areNotesEncrypted == true)
            #expect(rows.first?.location == task.location)
        }
    }

    @Test("Deleting a list preview and undoing a purge restores all data")
    func undoRestoresDetails() async throws {
        let task = Self.task("restore", notes: String(repeating: "Long note ", count: 1_000))
        let h = try await Harness(.sqlite, tasks: [task], labels: [Self.label], userID: "me")
        let rows = try #require(await firstValue(from: h.repository.labelRows(Self.label.id)))
        let row = try #require(rows.first)
        #expect(row.notes != task.notes)
        let deletion = try await h.repository.perform(.delete(row, at: Fixtures.referenceDate))
        try await h.store.applyServerChanges(ServerChanges(purged: [.task(task.id)], cursor: 1))
        try await h.repository.undo(deletion)
        let restored = try #require(try await h.task(task.id))
        #expect(restored.notes == task.notes)
        #expect(restored.location == task.location)
        #expect(restored.labelIDs == task.labelIDs)
    }
}

extension LiveRowPayloadTests {
    /// Run each path in a fresh test process to avoid reuse of the first measurement's heap.
    /// Both use the same schema and synthetic workload. Footprint is informational only.
    @Test("The assigned list carries a bounded preview per task")
    func assignedPayload() async throws {
        let mode = ProcessInfo.processInfo.environment["DAYLINE_LIST_MEMORY"]
        let full = mode == "full"
        let count = full || mode == "rows" ? 1_000 : 5
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LiveRepository.openStore(at: folder.appendingPathComponent("store.sqlite"))
        let note = String(repeating: "abcdefgh", count: 8_192)
        try await store.write { tx in
            for index in 0..<count {
                try tx.upsertTask(
                    TaskItem(
                        id: TaskID("assigned-\(index)"), title: "Synthetic \(index)", notes: note, assigneeID: "me",
                        createdAt: Fixtures.referenceDate))
            }
        }
        let h = try await Harness()
        let repo = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never, userID: "me")
        let start = ProcessMemory.footprint()
        let stream = full ? repo.assignedToMe() : repo.assignedRows()
        let tasks = try #require(await firstValue(from: stream, timeout: .seconds(60)))
        let bytes = tasks.reduce(0) { $0 + ($1.notes?.utf8.count ?? 0) }
        let delta = ProcessMemory.megabytes(ProcessMemory.footprint(), since: start)
        #expect(tasks.count == count)
        #expect(bytes == count * (full ? note.utf8.count : SQLiteQueries.rowNotesLength))
        if count == 1_000 {
            print("PERF assigned full=\(full) tasks=\(count) noteBytes=\(bytes) footprintDeltaMiB=\(delta)")
        }
    }
}
