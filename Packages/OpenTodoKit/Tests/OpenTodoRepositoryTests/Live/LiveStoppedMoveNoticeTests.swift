import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoRepository

/// Issue #81 through the live repository on both stores: the notice about a stopped move between
/// shared projects outlives the app, stays in its account and goes only when it is dismissed.
/// Synthetic data only.
@Suite("LiveRepository: stopped moves between shared projects")
struct LiveStoppedMoveNoticeTests {
    /// What the sync does when it takes a move's queued deletions back.
    private func stopMove(_ h: Harness) async throws {
        try await h.store.write { tx in try StoppedMoves.record(in: tx) }
    }

    /// The notice as a list that just opened reads it.
    private func current(_ repository: LiveRepository) async -> StoppedMoveNotice? {
        guard let first = await firstValue(from: repository.stoppedMoveNotice()) else {
            Issue.record("The stream gave no value")
            return nil
        }
        return first
    }

    @Test("The notice survives a relaunch until it is dismissed, in its account only", arguments: StoreKind.allCases)
    func keptUntilDismissed(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let other = try await Harness(kind)
        #expect(await current(h.repository) == nil)

        try await stopMove(h)
        let notice = try #require(await current(h.repository))
        #expect(await current(other.repository) == nil)
        await other.repository.dismissStoppedMoveNotice(notice.id)

        let relaunched = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        #expect(await current(relaunched) == notice)
        await relaunched.refresh()
        #expect(await current(relaunched) == notice)
        await relaunched.dismissStoppedMoveNotice(notice.id)
        #expect(await current(relaunched) == nil)
        await relaunched.refresh()
        #expect(await current(relaunched) == nil)
    }

    @Test("Dismissing an old notice keeps the later one", arguments: StoreKind.allCases)
    func staleDismissal(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await stopMove(h)
        let first = try #require(await current(h.repository))
        try await stopMove(h)
        let second = try #require(await current(h.repository))
        #expect(second != first)

        await h.repository.dismissStoppedMoveNotice(first.id)
        #expect(await current(h.repository) == second)
    }

    @Test("An open stream shows the notice after the sync and yields nil once dismissed", arguments: StoreKind.allCases)
    func openStream(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        // The stream keeps only the latest value: take each step once the last one was seen.
        let stream = h.repository.stoppedMoveNotice()
        let values = Task { () async throws -> [StoppedMoveNotice?] in
            var seen: [StoppedMoveNotice?] = []
            for await value in stream {
                seen.append(value)
                if let value {
                    await h.repository.dismissStoppedMoveNotice(value.id)
                } else if seen.count == 1 {
                    try await stopMove(h)
                    await h.repository.refresh()
                } else {
                    break
                }
            }
            return seen
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(10))
            values.cancel()
        }
        let seen = try await values.value
        timeout.cancel()
        #expect(seen.map { $0 != nil } == [false, true, false])
    }
}
