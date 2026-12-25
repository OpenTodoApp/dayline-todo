import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81 through the live repository on both stores: shared projects that a server
/// restore took from the account give a warning that outlives the app, stays in its account
/// and goes when it is dismissed. Synthetic data only.
@Suite("LiveRepository: shared projects lost in a server restore")
struct LiveRestoreAccessTests {
    /// An account that has the shared project `reno`.
    private func makeAccount(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        h.server.update { $0.memberships = [.object(["projectId": .string("reno"), "role": .string("editor")])] }
        h.server.write("project", "reno", "name", .string("Renovation"), ts: 2)
        await h.repository.refresh()
        #expect(try await hasProject(h))
        return h
    }

    private func hasProject(_ h: Harness) async throws -> Bool {
        try await h.store.write { tx in try tx.project("reno") != nil }
    }

    /// The warning as a list that just opened reads it.
    private func current(_ repository: LiveRepository) async -> RestoreAccessNotice? {
        guard let first = await firstValue(from: repository.restoreAccessNotice()) else {
            Issue.record("The stream gave no value")
            return nil
        }
        return first
    }

    @Test("The warning survives a relaunch until it is dismissed, in its account only", arguments: StoreKind.allCases)
    func keptUntilDismissed(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let other = try await makeAccount(kind)
        #expect(await current(h.repository) == nil)

        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        await h.repository.refresh()
        #expect(try await hasProject(h) == false)
        let notice = try #require(await current(h.repository))

        // The other account loses its project too, without a restore.
        other.server.update { $0.memberships = [] }
        await other.repository.refresh()
        #expect(try await hasProject(other) == false)
        #expect(await current(other.repository) == nil)

        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        #expect(await current(relaunched) == notice)
        await relaunched.dismissRestoreAccessNotice(notice.id)
        #expect(await current(relaunched) == nil)
        await relaunched.refresh()
        #expect(await current(relaunched) == nil)
    }

    @Test("A stream that is open while the warning is dismissed yields nil", arguments: StoreKind.allCases)
    func openStream(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        await h.repository.refresh()

        // The stream keeps only the latest value: dismiss once the warning was seen.
        let stream = h.repository.restoreAccessNotice()
        let values = Task { () -> [RestoreAccessNotice?] in
            var seen: [RestoreAccessNotice?] = []
            for await value in stream {
                seen.append(value)
                guard let value else { break }
                await h.repository.dismissRestoreAccessNotice(value.id)
            }
            return seen
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            values.cancel()
        }
        let seen = await values.value
        timeout.cancel()
        #expect(seen.map { $0 != nil } == [true, false])
    }

    // MARK: - The account's own project

    /// The account owns the shared project `reno`, whose task has a title that was not sent yet.
    private func makeOwner(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind)
        h.server.update {
            $0.memberships = [
                .object([
                    "projectId": .string("reno"), "role": .string("owner"), "ownerId": .string("u-me"),
                    "members": .array([]),
                ])
            ]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        h.server.write("project", "reno", "name", .string("Renovation"), ts: 2)
        h.server.write("task", "paint", "title", .string("Buy paint"), ts: 2)
        h.server.write("task", "paint", "project_id", .string("reno"), ts: 2)
        await h.repository.refresh()
        #expect(try await hasProject(h))
        try await h.repository.perform(
            .update(
                id: .generate(), taskID: "paint",
                changes: TaskChanges(title: .init(old: "Buy paint", new: "Buy white paint"))))
        return h
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    private static let members = """
        {"projectId":"reno","role":"owner","ownerId":"u-me","members":[{"userId":"u-me","role":"owner"}]}
        """

    @Test("The client's own answers prove a project, and the repository goes on with it", arguments: StoreKind.allCases)
    func ownProject(kind: StoreKind) async throws {
        let h = try await makeOwner(kind)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectMembers["reno"] = Self.members
        }

        await h.repository.refresh()

        #expect(await current(h.repository) == nil)
        #expect(try await hasProject(h))
        #expect(try await h.task("paint")?.title == "Buy white paint")
        #expect(try await h.repository.withheldKeys(of: "paint").isEmpty)
        #expect(try await h.repository.unsentChangeCount() == 0)
        let routes = h.server.state.withLock { $0.requests }.filter { $0.contains("/projects/") }
        #expect(
            routes == [
                "GET /api/v1/projects/reno/history", "GET /api/v1/projects/reno/members",
                "GET /api/v1/projects/reno/history",
            ])
    }

    @Test(
        "Without a proof the notice says so, and the kept changes count as unsent, also once it is dismissed",
        arguments: StoreKind.allCases)
    func unconfirmedOwnership(kind: StoreKind) async throws {
        let h = try await makeOwner(kind)
        #expect(try await h.repository.unsentChangeCount() == 1)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectMembers["reno"] = Self.members
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }

        await h.repository.refresh()

        let notice = try #require(await current(h.repository))
        #expect(notice.hasUnconfirmedOwnership)
        #expect(!notice.hasRemovedProjects)
        #expect(try await hasProject(h) == false)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.repository.withheldKeys(of: "paint").count == 1)
        #expect(try await h.repository.withheldKeys(of: "somewhere-else").isEmpty)
        #expect(try await h.repository.unsentChangeCount() == 1)

        await h.repository.dismissRestoreAccessNotice(notice.id)
        await h.repository.refresh()
        #expect(await current(h.repository) == nil)
        #expect(try await h.repository.unsentChangeCount() == 1)
        #expect(h.server.state.withLock { $0.registers["task"]?["paint"] } == nil)
    }

    // MARK: - What still names a task elsewhere

    /// As the reminders ask for the open account and for every other one, by the same IDs.
    @Test(
        "The tasks of a withheld project are hidden in their account only, and only once the server decided",
        arguments: StoreKind.allCases)
    func hiddenTasks(kind: StoreKind) async throws {
        let h = try await makeOwner(kind)
        let other = try await makeOwner(kind)
        let asked: Set<TaskID> = ["paint", "never-seen"]
        let source = RepositoryReminderSource(repository: h.repository)
        #expect(await source.tasksHiddenByRestore(among: asked).isEmpty)

        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = nil
            $0.projectMembers["reno"] = Self.members
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }
        await h.repository.refresh()
        #expect(await source.tasksHiddenByRestore(among: asked).isEmpty)

        let revision = source.reminderRevision
        h.server.update { $0.memberships = [] }
        await h.repository.refresh()
        await other.repository.refresh()
        #expect(await source.tasksHiddenByRestore(among: asked) == ["paint"])
        #expect(source.reminderRevision != revision, "The reminders look again")
        #expect(await RepositoryReminderSource(repository: other.repository).tasksHiddenByRestore(among: asked).isEmpty)
    }
}
