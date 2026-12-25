import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing

@testable import OpenTodoSync

/// Which tasks are kept aside with their project after a server restore (issue #81), for what the
/// app keeps about a task outside the store. Synthetic data only.
@Suite("Tasks of a project kept aside after a server restore (issue #81)")
struct WithheldTasksTests {
    /// Every task of ``OwnerSetup/contents``.
    static let tasks: [TaskID] = ["open", "child", "old", "new", "theirs"]

    private func keys(of task: TaskID, _ setup: OwnerSetup) async throws -> Set<String> {
        try await setup.device.store.read { tx in try WithheldTasks.keys(of: task, in: tx) }
    }

    /// The project is not in the backup, so there is no proof.
    private func withhold(_ setup: OwnerSetup, generation: String = "generation-2") async throws -> String {
        setup.server.restore(FakeSyncServer.State(), generation: generation)
        setup.server.update { $0.membershipObjects = [] }
        await setup.sync()
        let parts = try await setup.restored().withheld["reno"]?.parts ?? []
        #expect(parts.count == 1)
        return try #require(parts.first)
    }

    @Test("The project's own tasks have its key until the project is back; others have none", arguments: [false, true])
    func whileWithheld(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        for task in Self.tasks { #expect(try await keys(of: task, setup).isEmpty) }

        let key = try await withhold(setup)
        for _ in 0..<2 {
            for task in Self.tasks { #expect(try await keys(of: task, setup) == [key], "\(task)") }
            // Of another project, of nobody, and IDs in the part that are no tasks.
            for task in ["chore", "stranger", "reno", "phase", "remark"] as [TaskID] {
                #expect(try await keys(of: task, setup).isEmpty, "\(task)")
            }
            await setup.sync()
        }

        // A later backup has the project of before the sharing: now there is a proof.
        setup.restore("generation-3")
        await setup.sync()
        #expect(try await setup.present() == OwnerSetup.contents)
        for task in Self.tasks { #expect(try await keys(of: task, setup).isEmpty, "\(task)") }
    }

    @Test("A task that only an unsent change would move there stays where it is, and has no key")
    func unsentMove() async throws {
        let setup = try await OwnerSetup()
        try await setup.device.edit("chore", .projectID, JSONCoding.encode("reno"))
        let key = try await withhold(setup)

        let part = try #require(try await setup.metadata(key))
        #expect(part.range(of: Data(#""chore""#.utf8)) != nil)
        #expect(try await setup.device.store.task("chore")?.projectID == "home")
        #expect(try await keys(of: "chore", setup).isEmpty)
        #expect(try await keys(of: "open", setup) == [key])
    }

    @Test("Another owner's project with the same IDs is shown beside it: the key says that these are two")
    func sameIDs() async throws {
        let setup = try await OwnerSetup()
        let shared = setup.server.backup()
        let key = try await withhold(setup)
        setup.server.restore(shared, generation: "generation-3")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await setup.sync()
        await setup.sync()

        #expect(try await setup.device.store.task("theirs") != nil)
        #expect(try await keys(of: "theirs", setup) == [key])
    }

    /// ``WithheldTasks/isShown(_:writing:in:)`` for a change on the row `shown`.
    private func mayWrite(_ task: TaskID, _ shown: ShownTask, _ setup: OwnerSetup) async throws -> Bool {
        try await setup.device.store.read { tx in try WithheldTasks.isShown(shown, writing: task, in: tx) }
    }

    @Test("The other owner's tasks are told apart from those kept aside by a mark", arguments: [false, true])
    func namesakes(sqlite: Bool) async throws {
        let setup = try await OwnerSetup(sqlite: sqlite)
        let read = { try await setup.device.store.read { tx in try WithheldTasks.namesakes(in: tx) } }
        #expect(try await read().isEmpty)
        #expect(try await mayWrite("theirs", ShownTask("theirs"), setup))
        #expect(try await !mayWrite("theirs", ShownTask("theirs", namesake: "unknown"), setup))

        let shared = setup.server.backup()
        _ = try await withhold(setup)
        #expect(try await read().isEmpty, "Nothing in the store has the IDs yet")
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        var marks: Set<String> = []
        for generation in ["generation-3", "generation-4"] {
            setup.server.restore(shared, generation: generation)
            await setup.sync()
            await setup.sync()

            let namesakes = try await read()
            let found = try #require(namesakes["theirs"])
            #expect(try await setup.device.store.task("theirs") == found.task)
            #expect(namesakes["chore"] == nil)
            #expect(try await read() == namesakes, "The same as long as nothing changes")
            // Another mark after every restore: the ID can belong to a third project then.
            #expect(marks.insert(found.mark).inserted)

            let shown = ShownTask("theirs", namesake: found.mark)
            #expect(try await mayWrite("theirs", shown, setup))
            #expect(try await mayWrite("open", shown, setup), "A task that changes with it")
            #expect(try await !mayWrite("theirs", ShownTask("theirs"), setup), "Made before the restore")
            #expect(try await !mayWrite("theirs", ShownTask("chore"), setup))
            #expect(try await mayWrite("chore", ShownTask("chore"), setup))
            for older in marks where older != found.mark {
                #expect(try await !mayWrite("theirs", ShownTask("theirs", namesake: older), setup))
            }
        }
    }

    @Test("What a former member loses is not kept aside")
    func formerMember() async throws {
        let setup = try await OwnerSetup()
        setup.server.update { $0.membershipObjects = [OwnerSetup.membership(role: "editor", owner: "account-b")] }
        await setup.sync()
        setup.restore()
        await setup.sync()

        #expect(try await setup.present(["open", "theirs"]).isEmpty)
        for task in Self.tasks { #expect(try await keys(of: task, setup).isEmpty, "\(task)") }
    }

    @Test("A part that cannot be read is not the same as none")
    func damaged() async throws {
        let setup = try await OwnerSetup()
        let key = try await withhold(setup)
        let damaged = LocalStoreError.corruptValue("sync_meta.\(key)")

        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data(#"{"tasks":[{"id":"open""#.utf8), for: key)
        }
        await #expect(throws: damaged) { try await keys(of: "open", setup) }
        #expect(try await keys(of: "chore", setup).isEmpty)

        try await setup.device.store.write { tx in try tx.setSyncMetadata(nil, for: key) }
        await #expect(throws: damaged) { try await keys(of: "chore", setup) }
    }
}
