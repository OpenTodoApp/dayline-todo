import Foundation
import OpenTodoAPI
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
}
