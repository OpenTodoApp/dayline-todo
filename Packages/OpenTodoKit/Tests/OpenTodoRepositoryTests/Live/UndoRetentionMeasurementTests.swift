import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// What a long session keeps for undo (audit R8): large notes edited many times in two
/// windows of one account, each with an undo stack of its own, then undone and redone in
/// both, offline and after sync, and every command repeated once more.
///
/// A small run in the normal suite checks the undo stacks, the stored notes and the repeats.
/// `DAYLINE_UNDO_MEMORY=1` uses large notes and many edits and prints what the repository
/// keeps after each phase: its history entries, the text they hold (each string's storage
/// counted once) and the process's physical footprint (docs/performance-launch-undo.md).
/// The text bytes are the same on every device; the footprint is this host's. Every note is
/// synthetic, and the database is a file in a temporary folder.
@MainActor
@Suite("Undo retention: large notes edited in two windows", .serialized)
struct UndoRetentionMeasurementTests {
    private nonisolated static let measures = ProcessInfo.processInfo.environment["DAYLINE_UNDO_MEMORY"] == "1"

    private struct Workload {
        /// Tasks per window; the windows edit tasks of their own.
        var tasksPerWindow: Int
        /// The size of every note, in UTF-8 bytes. The largest note that syncs is 64 KB.
        var noteBytes: Int
        /// Note edits per window.
        var editsPerWindow: Int
        /// Steps each window undoes, and redoes again, after the edits.
        var undosPerWindow: Int
        var redosPerWindow: Int

        nonisolated static let current = measures ? large : small
        private nonisolated static let large = Workload(
            tasksPerWindow: 10, noteBytes: 48 * 1_024, editsPerWindow: 500, undosPerWindow: 100, redosPerWindow: 50)
        private nonisolated static let small = Workload(
            tasksPerWindow: 2, noteBytes: 2 * 1_024, editsPerWindow: 10, undosPerWindow: 4, redosPerWindow: 2)
    }

    /// A note edit as the test remembers it: the versions of ``note(task:edit:bytes:)`` it
    /// replaced and wrote, not the texts, so that only the repository holds them.
    private struct Edit {
        var id: CommandID
        var task: TaskID
        var old: Int
        var new: Int
    }

    /// A window: its undo coordinator and the undo stack the shell keeps
    /// (``NativeUndoRegistrar``), newest last. Like the shell's, a step keeps the command ID
    /// to revert, not the command; the test adds the edit it stands for.
    @MainActor
    private final class Window {
        let undo: UndoCoordinator
        let tasks: [TaskID]
        var undoStack: [(id: CommandID, edit: Edit)] = []
        var redoStack: [(id: CommandID, edit: Edit)] = []
        var performed: [Edit] = []

        init(_ repository: LiveRepository, tasks: [TaskID]) {
            undo = UndoCoordinator(repository: repository, toastDuration: .zero)
            self.tasks = tasks
        }
    }

    /// What one session measured: the history after each phase, and every note edit's time.
    private struct Session {
        var phases: [(name: String, retention: UndoRetention, footprint: UInt64?)] = []
        var commitTimes: [Duration] = []
    }

    @Test(.timeLimit(.minutes(10)))
    func noteEditsInTwoWindows() async throws {
        let workload = Workload.current
        let footprintAtStart = ProcessMemory.footprint()
        let session = try await session(workload)
        // The windows, the repository, its database and the fake server are gone now.
        let footprintAtEnd = ProcessMemory.footprint()

        guard Self.measures else { return }
        print(
            "PERF undo, workload: \(2 * workload.tasksPerWindow) tasks, notes of \(workload.noteBytes) bytes, "
                + "\(workload.editsPerWindow) edits, \(workload.undosPerWindow) undos and "
                + "\(workload.redosPerWindow) redos per window")
        print("PERF undo, note edit through the window's coordinator: \(Self.percentiles(session.commitTimes))")
        for phase in session.phases {
            print(
                "PERF undo, \(phase.name): \(phase.retention.entries) history entries, text "
                    + "\(phase.retention.textBytes) bytes, distinct text \(phase.retention.distinctTextBytes) bytes, "
                    + "footprint \(ProcessMemory.megabytes(phase.footprint, since: footprintAtStart)) MB above the start"
            )
        }
        let closed = ProcessMemory.megabytes(footprintAtEnd, since: footprintAtStart)
        print("PERF undo, closed: footprint \(closed) MB above the start")
    }

    private func session(_ workload: Workload) async throws -> Session {
        let h = try await Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dayline-undo-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try LiveRepository.openStore(at: folder.appendingPathComponent("store.sqlite"))

        // The notes as the server and the database have them at the start (version 0). The
        // test keeps each task's current version; every text is in the repository's history.
        let ids = (0..<(2 * workload.tasksPerWindow)).map { TaskID("note-task-\($0)") }
        func note(_ id: TaskID, _ version: Int) -> String {
            Self.note(task: ids.firstIndex(of: id) ?? 0, edit: version, bytes: workload.noteBytes)
        }
        var current: [TaskID: Int] = [:]
        do {
            let tasks = ids.map {
                TaskItem(
                    id: $0, title: "Synthetic note \($0.rawValue)", notes: note($0, 0),
                    createdAt: Fixtures.referenceDate)
            }
            for task in tasks {
                current[task.id] = 0
                h.server.seed(task)
            }
            try await store.write { tx in
                for task in tasks { try tx.upsertTask(task) }
            }
        }
        let repository = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        let windows = [
            Window(repository, tasks: Array(ids[..<workload.tasksPerWindow])),
            Window(repository, tasks: Array(ids[workload.tasksPerWindow...])),
        ]
        var session = Session()
        func record(_ phase: String) async {
            session.phases.append((phase, await repository.undoRetention(), ProcessMemory.footprint()))
        }
        func expectStoredNotes() async throws {
            for id in ids {
                let stored = try await store.task(id)?.notes
                #expect(stored.map { Array($0.utf8) } == Array(note(id, current[id] ?? -1).utf8))
            }
        }
        await record("start")

        // 1. Offline: the windows take turns, each editing its own tasks' notes. The old
        // note is the stored task as a detail shows it (read again), the new one a new text.
        for edit in 1...workload.editsPerWindow {
            for (number, window) in windows.enumerated() {
                let id = window.tasks[edit % window.tasks.count]
                let version = edit * 2 + number
                let shown = try #require(try await store.task(id))
                var edited = shown
                edited.notes = note(id, version)
                let command = try #require(Command.update(shown, to: edited))
                let start = ContinuousClock.now
                #expect(await window.undo.perform(command, action: .notesChanged))
                session.commitTimes.append(ContinuousClock.now - start)
                let step = Edit(id: command.id, task: id, old: current[id] ?? -1, new: version)
                window.undoStack.append((command.id, step))
                window.performed.append(step)
                current[id] = version
            }
        }
        try await expectStoredNotes()
        await record("after \(2 * workload.editsPerWindow) edits, offline")

        // 2. Synced.
        await repository.flush()
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        await record("after sync")

        // 3. Each window undoes its newest steps in turn (Edit › Undo), then redoes some.
        for _ in 0..<workload.undosPerWindow {
            for window in windows {
                let top = window.undoStack.popLast()
                let step = try #require(top)
                let inverse = try #require(await window.undo.revert(step.id, action: .notesChanged))
                window.redoStack.append((inverse, step.edit))
                current[step.edit.task] = step.edit.old
            }
        }
        try await expectStoredNotes()
        for _ in 0..<workload.redosPerWindow {
            for window in windows {
                let top = window.redoStack.popLast()
                let step = try #require(top)
                let redone = try #require(await window.undo.revert(step.id, action: .notesChanged, isRedo: true))
                window.undoStack.append((redone, step.edit))
                current[step.edit.task] = step.edit.new
            }
        }
        try await expectStoredNotes()
        await record("after undo and redo, offline")
        await repository.flush()
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        for id in ids {
            #expect(h.server.task(id)?["description"] == .string(note(id, current[id] ?? -1)))
        }
        await record("after undo and redo, synced")

        // 4. Every edit delivered again with its own copy of the notes (a repeat after
        // sync, the undone ones included): nothing is written again.
        let sentOps = h.server.appliedOpCount
        for window in windows {
            for edit in window.performed {
                let notes = FieldChange<String?>(old: note(edit.task, edit.old), new: note(edit.task, edit.new))
                let changes = TaskChanges(notes: notes)
                let command = Command.update(id: edit.id, taskID: edit.task, changes: changes)
                #expect(try await repository.perform(command) == edit.id)
            }
        }
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        try await expectStoredNotes()
        await repository.flush()
        #expect(h.server.appliedOpCount == sentOps)
        await record("after repeating every edit")

        let retained = await repository.undoRetention()
        #expect(retained.entries == 2 * (workload.editsPerWindow + workload.undosPerWindow + workload.redosPerWindow))
        #expect(retained.occurrenceSteps == 0 && retained.structureSteps == 0)
        return session
    }

    // MARK: - Helpers

    /// A synthetic note of `bytes` UTF-8 bytes, different for every task and edit.
    private static func note(task: Int, edit: Int, bytes: Int) -> String {
        let line = "Synthetic note \(task), version \(edit): the quick brown fox jumps over the lazy dog.\n"
        var text = String(repeating: line, count: bytes / line.utf8.count + 1)
        text.removeLast(text.utf8.count - bytes)
        return text
    }

    private static func percentiles(_ values: [Duration]) -> String {
        let sorted = values.map { Double($0.components.attoseconds) / 1e15 + Double($0.components.seconds) * 1e3 }
            .sorted()
        guard !sorted.isEmpty else { return "no values" }
        func rank(_ p: Double) -> Double { sorted[max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1)] }
        return String(
            format: "p50 %.3f ms, p95 %.3f ms, max %.3f ms over %d edits", rank(0.5), rank(0.95), sorted.last ?? 0,
            sorted.count)
    }
}

/// What a ``LiveRepository`` keeps of this session's commands for undo and for recognising
/// a repeated command.
struct UndoRetention: Hashable, Sendable {
    /// Entries of the command history (``LiveRepository/log``).
    var entries: Int
    var occurrenceSteps: Int
    var structureSteps: Int
    /// The UTF-8 bytes of the titles, notes and comments the history holds.
    var textBytes: Int
    /// The same, counting a string whose storage several entries share once.
    var distinctTextBytes: Int
}

extension LiveRepository {
    func undoRetention() -> UndoRetention {
        var strings: [String] = []
        func collect(_ command: Command) {
            switch command {
            case let .create(_, task), let .delete(_, task):
                strings.append(task.title)
                if let notes = task.notes { strings.append(notes) }
            case let .update(_, _, changes):
                if let title = changes.title { strings += [title.old, title.new] }
                if let notes = changes.notes { strings += [notes.old, notes.new].compactMap { $0 } }
            case let .addComment(_, comment), let .deleteComment(_, comment):
                strings.append(comment.body)
            case .complete, .uncomplete, .move, .addReminder, .updateReminder, .deleteReminder:
                break
            }
        }
        for entry in log.values {
            collect(entry.command)
            entry.carried.forEach(collect)
        }
        var seen: Set<UInt> = []
        var distinct = 0
        for string in strings {
            // A small string is stored inline; only a larger one has storage to share.
            let address =
                string.utf8.count > 15
                ? string.utf8.withContiguousStorageIfAvailable { UInt(bitPattern: $0.baseAddress) } : nil
            if let address, !seen.insert(address).inserted { continue }
            distinct += string.utf8.count
        }
        return UndoRetention(
            entries: log.count, occurrenceSteps: occurrenceSteps.count, structureSteps: structureSteps.count,
            textBytes: strings.reduce(0) { $0 + $1.utf8.count }, distinctTextBytes: distinct)
    }
}
