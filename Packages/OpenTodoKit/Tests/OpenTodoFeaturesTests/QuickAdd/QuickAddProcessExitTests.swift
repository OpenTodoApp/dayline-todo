#if os(macOS) || os(Linux)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Terminate between the SQLite commit and removal of the draft, with the same files
/// a subsequent launch will read. No server, Keychain or user directory is involved.
@MainActor
@Suite("Quick Add across a process exit", .timeLimit(.minutes(2)))
struct QuickAddProcessExitTests {
    private static func folder(_ key: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("QuickAddExit-\(key)", isDirectory: true)
    }

    private static func open(_ directory: URL, transport: ScriptedTransport) throws -> LiveRepository {
        let server = try #require(ServerConfiguration(baseURL: URL(string: "https://\(liveHost)")!))
        let client = OpenTodoClient(
            server: server, transport: transport, auth: OpenTodoTokenAuth(token: OpenTodoAPI.Secret(liveToken)),
            retryPolicy: RetryPolicy(maximumAttempts: 1), environment: testEnvironment)
        return try LiveRepository.open(
            databaseAt: directory.appendingPathComponent("db.sqlite"), client: client,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
    }

    private static func model(_ repository: LiveRepository, store: FileQuickAddDraftStore) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store)
    }

    private static func saveAndExit() async throws {
        ExitTestTurn.endProcess(after: 120)
        let key = UUID()
        let directory = folder(key)
        let repository = try open(directory, transport: ScriptedTransport())
        let draft = directory.appendingPathComponent("draft.json")
        var files = QuickAddDraftFiles()
        files.remove = { file in
            if file == draft, FileManager.default.fileExists(atPath: file.path) {
                FileHandle.standardOutput.write(Data("\nquick-exit-\(key)\n".utf8))
                _exit(42)
            }
            try FileManager.default.removeItem(at: file)
        }
        let entry = model(repository, store: FileQuickAddDraftStore(url: draft, files: files))
        entry.present(in: .inbox)
        entry.title = "Return the library books"
        await entry.save()
    }

    @Test("The first save survives. The next text has its own task and command")
    func interruptedSave() async throws {
        let result = try await ExitTestTurn.take {
            try await #require(processExitsWith: .exitCode(42), observing: [\.standardOutputContent]) {
                try await QuickAddProcessExitTests.saveAndExit()
            }
        }
        let prefix = "quick-exit-"
        let lines = String(decoding: result.standardOutputContent, as: UTF8.self).split(separator: "\n")
        let marker = try #require(lines.first { $0.hasPrefix(prefix) })
        let key = try #require(UUID(uuidString: String(marker.dropFirst(prefix.count))))
        let directory = Self.folder(key)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = ScriptedTransport()
        let repository = try Self.open(directory, transport: transport)
        let store = FileQuickAddDraftStore(url: directory.appendingPathComponent("draft.json"))
        let draft = try #require(store.load())
        #expect(try await repository.currentTask(draft.taskID)?.title == "Return the library books")
        #expect(try await repository.unsentChangeCount() == 1)

        let entry = Self.model(repository, store: store)
        entry.present(in: .inbox)
        await entry.waitUntilReady()
        #expect(entry.title.isEmpty)
        #expect(store.load() == nil)
        entry.title = "Collect the parcel"
        try #require(await entry.save())
        let second = try #require(entry.lastSaved?.task.id)
        #expect(second != draft.taskID)
        #expect(try await repository.currentTask(second)?.title == "Collect the parcel")
        #expect(try await repository.currentTask(draft.taskID)?.title == "Return the library books")
        #expect(try await repository.unsentChangeCount() == 2)
        #expect(transport.requests.isEmpty)
        try await repository.closeForUpgrade()
    }
}
#endif
