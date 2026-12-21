import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing

@testable import OpenTodoRepository

/// Issue #159: the account's team (its ID and the memberships of the last exchange),
/// Assigned to me, assigning, and the writes a viewer or a cross-scope move would make
/// refused before any op exists.
@Suite("LiveRepository: teams")
struct LiveTeamTests {
    private static let me: UserID = "u-me"
    private static let projects = [
        Project(id: "renovation", name: "Renovation", position: 1),
        Project(id: "calendar", name: "Family calendar", position: 2),
        Project(id: "garden", name: "Garden", position: 3),
    ]
    private static let memberships: [JSONValue] = [
        .object([
            "projectId": .string("renovation"), "role": .string("editor"), "ownerId": .string("u-alex"),
            "members": .array([
                .object([
                    "userId": .string("u-alex"), "name": .string("Alex"), "email": .string("alex@example.com"),
                    "role": .string("owner"),
                ]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]),
            ]),
        ]),
        .object(["projectId": .string("calendar"), "role": .string("viewer"), "ownerId": .string("u-alex")]),
    ]

    private func task(_ id: TaskID, project: ProjectID?, assignee: UserID? = nil) -> TaskItem {
        TaskItem(id: id, title: "Task \(id)", projectID: project, assigneeID: assignee, createdAt: Fixtures.referenceDate)
    }

    /// A harness after one pull of `tasks` with the memberships above.
    private func pulled(_ kind: StoreKind, _ tasks: [TaskItem], userID: UserID? = me) async throws -> Harness {
        let h = try await Harness(kind, projects: Self.projects, userID: userID)
        h.server.update { $0.memberships = Self.memberships }
        for task in tasks {
            h.server.seed(task)
            if let assignee = task.assigneeID { h.server.write(task.id, "assignee_id", .string(assignee.rawValue), ts: 1) }
        }
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    @Test("The stored encryption marker protects shared subtasks even without CryptoKit", arguments: StoreKind.allCases)
    func sharedSubtaskMarker(kind: StoreKind) async throws {
        let parent = task("parent", project: "renovation")
        let child = TaskItem(id: "child", title: "Sand", parentID: parent.id, createdAt: Fixtures.referenceDate)
        let marked = try await pulled(kind, [parent])
        try await marked.store.write { try $0.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
        await #expect(throws: CommandError.unsupported(child.id, .readOnlyProject)) {
            try await marked.repository.perform(.create(id: .generate(), task: child))
        }
        #expect(try await marked.task(child.id) == nil)
        #expect(try await marked.outbox().isEmpty)

        let ordinary = try await pulled(kind, [parent])
        try await ordinary.repository.perform(.create(id: .generate(), task: child))
        #expect(try await ordinary.task(child.id)?.parentID == parent.id)
        #expect(try await !ordinary.outbox().isEmpty)
    }

    @Test("team() carries the account ID and the stored memberships", arguments: StoreKind.allCases)
    func team(kind: StoreKind) async throws {
        let h = try await pulled(kind, [])
        let team = await firstValue(from: h.repository.team()) { !$0.memberships.isEmpty }
        #expect(team?.me == Self.me)
        #expect(team?.memberships.map(\.projectID) == ["renovation", "calendar"])
        #expect(team?.membership(of: "renovation")?.members.map(\.name) == ["Alex", "Robin"])
        #expect(team?.isReadOnly("calendar") == true)
        #expect(await h.repository.currentTeam().isShared("renovation"))
    }

    @Test("Assigned to me lists the open tasks assigned to the account", arguments: StoreKind.allCases)
    func assignedToMe(kind: StoreKind) async throws {
        let h = try await pulled(
            kind,
            [
                task("mine", project: "renovation", assignee: Self.me),
                task("inbox", project: nil, assignee: Self.me),
                task("theirs", project: "renovation", assignee: "u-alex"),
                task("open", project: "renovation"),
            ])
        let assigned = await firstValue(from: h.repository.assignedToMe()) { $0.count == 2 }
        #expect(Set(assigned?.map(\.id) ?? []) == ["mine", "inbox"])

        let unknown = try await Harness(kind, userID: nil)
        #expect(await firstValue(from: unknown.repository.assignedToMe()) == [])
    }

    @Test("Assigning sends assignee_id, and not_a_member shows the refusal with the server's value",
        arguments: StoreKind.allCases)
    func assign(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t", project: "renovation")])
        let stored = try #require(try await h.task("t"))
        try await h.repository.perform(try #require(Command.assign(stored, to: "u-alex")))
        #expect(try await h.task("t")?.assigneeID == "u-alex")
        await h.repository.flush()
        #expect(h.server.task("t")?["assignee_id"] == .string("u-alex"))

        h.server.update { $0.refuse = { $0.field == "assignee_id" ? "not_a_member" : nil } }
        let assigned = try #require(try await h.task("t"))
        try await h.repository.perform(try #require(Command.assign(assigned, to: "u-stranger")))
        await h.repository.flush()
        let refused = try #require(try await h.task("t"))
        #expect(refused.assigneeID == "u-alex")
        #expect(refused.syncState == .rejected(reason: "not_a_member"))
    }

    @Test("A viewer's writes are refused before any op",
        arguments: StoreKind.allCases)
    func refusals(kind: StoreKind) async throws {
        let h = try await pulled(
            kind,
            [task("viewed", project: "calendar"), task("shared", project: "renovation"), task("own", project: "garden")])
        let viewed = try #require(try await h.task("viewed"))
        let shared = try #require(try await h.task("shared"))
        let own = try #require(try await h.task("own"))

        func expectRefused(
            _ command: Command, _ reason: UnsupportedWrite, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            await #expect(throws: CommandError.unsupported(command.taskID, reason), sourceLocation: sourceLocation) {
                try await h.repository.perform(command)
            }
            #expect(try await h.outbox().isEmpty, "no op is produced", sourceLocation: sourceLocation)
        }
        try await expectRefused(.complete(viewed, at: h.clock.now), .readOnlyProject)
        try await expectRefused(
            .update(id: .generate(), taskID: viewed.id, changes: TaskChanges(title: .init(old: viewed.title, new: "x"))),
            .readOnlyProject)
        try await expectRefused(.delete(id: .generate(), task: viewed), .readOnlyProject)
        try await expectRefused(
            .create(id: .generate(), task: task("new", project: "calendar")), .readOnlyProject)
        // Into or out of a project the user may only view (issue #334).
        try await expectRefused(
            .move(id: .generate(), taskID: own.id, from: own.placement, to: TaskPlacement(projectID: "calendar")),
            .readOnlyProject)
        try await expectRefused(
            .move(id: .generate(), taskID: viewed.id, from: viewed.placement, to: TaskPlacement(projectID: nil)),
            .readOnlyProject)
        _ = shared

        // A reminder stays the user's own, also on a task they may only view.
        try await h.repository.perform(
            Command.addLocationReminder(to: viewed, kind: .arrive, reminderID: "r", at: h.clock.now))
        // Moves inside one scope stay possible.
        try await h.repository.perform(
            .move(id: .generate(), taskID: own.id, from: own.placement, to: TaskPlacement(projectID: nil)))
        #expect(try await h.task("own")?.projectID == nil)
    }

    @Test("A move into or out of a shared project is a copy plus tombstones, undone as one step (issue #334)",
        arguments: StoreKind.allCases)
    func moveAcrossScopes(kind: StoreKind) async throws {
        let h = try await pulled(
            kind,
            [
                task("own", project: "garden", assignee: Self.me), task("sub", project: "garden", assignee: "u-sam"),
                task("theirs", project: "renovation", assignee: "u-alex"),
            ])
        h.server.write("sub", "parent_id", .string("own"), ts: 2)
        await h.repository.refresh()
        let own = try #require(try await h.task("own"))

        let move = Command.move(
            id: .generate(), taskID: own.id, from: own.placement, to: TaskPlacement(projectID: "renovation"))
        try await h.repository.perform(move)
        let ops = try await h.outbox()
        #expect(ops.allSatisfy { $0.commandID == move.id })
        let copies = ops.filter { $0.field == "project_id" }.map(\.entity.id)
        try #require(
            copies.count == 2 && !copies.contains("own") && !copies.contains("sub"),
            "\(ops.map { "\($0.entity.id) \($0.field)" })")
        func value(_ id: String, _ field: String) -> String? {
            ops.first { $0.entity.id == id && $0.field == field }.map { String(decoding: $0.value, as: UTF8.self) }
        }
        let rootCopy = copies[0]
        let subCopy = copies[1]
        #expect(value(rootCopy, "project_id") == "\"renovation\"")
        #expect(value(rootCopy, "assignee_id") == "\"u-me\"", "a member of the destination stays assigned")
        #expect(value(subCopy, "assignee_id") == "null", "Sam is not a member of the destination")
        #expect(value(subCopy, "parent_id") == "\"\(rootCopy)\"")
        #expect(ops.suffix(2).map { "\($0.entity.id) \($0.field)" } == ["own deleted_at", "sub deleted_at"])
        #expect(try await h.task("own")?.isDeleted == true)
        let moved = await firstValue(from: h.repository.project("renovation")) {
            $0.contains { $0.id.rawValue == rootCopy }
        }
        #expect(moved?.first { $0.id.rawValue == rootCopy }?.title == own.title)
        // The task detail follows the copy (issue #334).
        #expect(await h.repository.replacement(of: "own") == TaskID(rootCopy))
        #expect(await h.repository.replacement(of: "sub") == TaskID(subCopy))

        await h.repository.flush()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        #expect(h.server.task(TaskID(rootCopy))?["project_id"] == .string("renovation"))

        // Undo: the original is back where it was, the copies go to the trash.
        _ = try await h.repository.undo(move.id)
        #expect(try await h.task("own")?.isDeleted == false)
        #expect(try await h.task("own")?.projectID == "garden")
        #expect(try await h.task(TaskID(rootCopy))?.isDeleted == true)
        #expect(await h.repository.replacement(of: TaskID(rootCopy)) == "own")
        #expect(await h.repository.replacement(of: "own") == nil)

        // Out of a shared project into the Inbox: only the user may be assigned there.
        let theirs = try #require(try await h.task("theirs"))
        let out = Command.move(
            id: .generate(), taskID: theirs.id, from: theirs.placement, to: TaskPlacement(projectID: nil))
        try await h.repository.perform(out)
        let outOps = try await h.outbox().filter { $0.commandID == out.id }
        let inboxCopy = try #require(outOps.first?.entity.id)
        #expect(outOps.first { $0.entity.id == inboxCopy && $0.field == "assignee_id" }?.value == Data("null".utf8))
        #expect(outOps.last.map { "\($0.entity.id) \($0.field)" } == "theirs deleted_at")
    }
}
