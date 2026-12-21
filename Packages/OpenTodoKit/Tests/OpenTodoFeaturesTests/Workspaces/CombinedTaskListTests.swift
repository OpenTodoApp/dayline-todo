import Foundation
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")
private let me = UserID("me")

/// One server's data: a task due today, an Inbox task and an assigned task in each of two
/// workspaces, and a subtask without a project that follows its parent. Two servers made
/// from this share every ID: `prefix` tells their titles apart.
private func makeServer(_ prefix: String, workspaces: [Workspace] = [personal, work]) -> FixtureRepository {
    let now = Fixtures.referenceDate
    let today = Due.allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
    return FixtureRepository(
        projects: [
            Project(id: "home", name: "Home", position: 1),
            Project(id: "site", name: "Site", position: 2, workspaceID: "ws-work"),
        ],
        tasks: [
            TaskItem(id: "home-today", title: "\(prefix) home today", due: today, projectID: "home", createdAt: now),
            TaskItem(id: "site-today", title: "\(prefix) site today", due: today, projectID: "site", createdAt: now),
            TaskItem(id: "inbox-home", title: "\(prefix) inbox home", createdAt: now, position: 1),
            TaskItem(
                id: "inbox-work", title: "\(prefix) inbox work", workspaceID: "ws-work", createdAt: now, position: 2),
            TaskItem(
                id: "inbox-work-sub", title: "\(prefix) inbox work sub", parentID: "inbox-work", createdAt: now,
                position: 3),
            TaskItem(
                id: "assigned-site", title: "\(prefix) assigned site", projectID: "site", assigneeID: me,
                createdAt: now),
            TaskItem(
                id: "assigned-home", title: "\(prefix) assigned home", projectID: "home", assigneeID: me,
                createdAt: now),
        ],
        calendar: Fixtures.referenceCalendar,
        now: { now },
        workspaces: workspaces,
        team: Team(me: me)
    )
}

/// The first value of `stream` that satisfies `predicate`, or `nil` after a while.
private func value<Element: Sendable>(
    of stream: AsyncStream<Element>, where predicate: @escaping @Sendable (Element) -> Bool = { _ in true }
) async -> Element? {
    await withTaskGroup(of: Element?.self) { group in
        group.addTask {
            for await element in stream where predicate(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: .seconds(5))
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

private func ids(_ tasks: [TaskItem]?) -> Set<TaskID>? {
    tasks.map { Set($0.map(\.id)) }
}

@Suite("Combined task lists per source workspace (issue #58)")
struct CombinedTaskListTests {
    @Test("Each workspace lists its own tasks, whatever this device chose")
    func scopesByWorkspace() async {
        let server = makeServer("A")
        let rows = { (list: CombinedTaskList, workspace: WorkspaceID) in
            await value(of: CombinedTaskList.rows(list, repository: server, workspace: workspace))
        }
        #expect(ids(await rows(.today, "ws-personal")) == ["home-today"])
        #expect(ids(await rows(.today, "ws-work")) == ["site-today"])
        #expect(ids(await rows(.inbox, "ws-personal")) == ["inbox-home"])
        #expect(ids(await rows(.inbox, "ws-work")) == ["inbox-work", "inbox-work-sub"])
        #expect(ids(await rows(.assigned, "ws-work")) == ["assigned-site"])
        #expect(ids(await rows(.assigned, "ws-personal")) == ["assigned-home"])
        #expect(ids(await rows(.search("inbox"), "ws-work")) == ["inbox-work", "inbox-work-sub"])
    }

    @Test("Two servers with the same IDs never mix: each stream reads its own server")
    func collidingIDs() async {
        let a = makeServer("A")
        let b = makeServer("B")
        let fromA = await value(of: CombinedTaskList.rows(.inbox, repository: a, workspace: "ws-work"))
        let fromB = await value(of: CombinedTaskList.rows(.inbox, repository: b, workspace: "ws-work"))
        #expect(fromA?.map(\.title).sorted() == ["A inbox work", "A inbox work sub"])
        #expect(fromB?.map(\.title).sorted() == ["B inbox work", "B inbox work sub"])
    }

    @Test("A removed workspace lists nothing, never the default's tasks, and comes back", .timeLimit(.minutes(1)))
    func workspaceRemoval() async {
        let server = makeServer("A")
        let stream = CombinedTaskList.rows(.today, repository: server, workspace: "ws-work")
        var iterator = stream.makeAsyncIterator()
        #expect(ids(await iterator.next()) == ["site-today"])
        await server.setWorkspaces([personal])
        var latest = await iterator.next()
        while let rows = latest, !rows.isEmpty { latest = await iterator.next() }
        #expect(latest == [])
        await server.setWorkspaces([personal, work])
        latest = await iterator.next()
        while let rows = latest, rows.isEmpty { latest = await iterator.next() }
        #expect(ids(latest) == ["site-today"])
    }

    @Test("No workspace means the whole account only on a server without workspaces")
    func personalOnly() async {
        let plain = makeServer("A", workspaces: [])
        let all = await value(of: CombinedTaskList.rows(.today, repository: plain, workspace: nil))
        #expect(ids(all) == ["home-today", "site-today"])

        let partitioned = makeServer("A")
        let none = await value(of: CombinedTaskList.rows(.today, repository: partitioned, workspace: nil))
        #expect(none == [])
    }

    @Test("A server's only workspace lists everything; an unknown one lists nothing")
    func singleAndUnknown() async {
        let single = makeServer("A", workspaces: [personal])
        let all = await value(of: CombinedTaskList.rows(.inbox, repository: single, workspace: "ws-personal"))
        #expect(ids(all) == ["inbox-home", "inbox-work", "inbox-work-sub"])
        let gone = await value(of: CombinedTaskList.rows(.inbox, repository: single, workspace: "ws-work"))
        #expect(gone == [])
    }

    @Test("An empty or blank search lists nothing")
    func emptySearch() async {
        let server = makeServer("A")
        #expect(await value(of: CombinedTaskList.rows(.search(""), repository: server, workspace: "ws-work")) == [])
        #expect(await value(of: CombinedTaskList.rows(.search("  \n"), repository: server, workspace: "ws-work")) == [])
    }

    @Test("Upcoming lists a repeating task once, at its first day")
    func upcomingFirstOccurrence() {
        let now = Fixtures.referenceDate
        let day = CalendarDay(now, in: Fixtures.referenceCalendar)
        let task = TaskItem(id: "weekly", title: "Weekly", createdAt: now)
        let other = TaskItem(id: "once", title: "Once", createdAt: now)
        let days = [UpcomingDay(day: day, tasks: [task]), UpcomingDay(day: day, tasks: [other, task])]
        #expect(CombinedTaskList.firstOccurrences(days).map(\.id) == ["weekly", "once"])
    }

    @Test("A subscription follows live writes and stops when cancelled", .timeLimit(.minutes(1)))
    func cancellation() async throws {
        let server = makeServer("A")
        let stream = CombinedTaskList.rows(.inbox, repository: server, workspace: "ws-work")
        let (events, sink) = AsyncStream.makeStream(of: [TaskItem].self)
        let reader = Task {
            defer { sink.finish() }
            for await rows in stream { sink.yield(rows) }
        }
        defer { reader.cancel() }
        var values = events.makeAsyncIterator()
        let initial = try #require(await values.next())
        #expect(!initial.contains { $0.id == "new" })
        let task = TaskItem(id: "new", title: "Test", workspaceID: "ws-work", createdAt: Date())
        try await server.perform(.create(id: .generate(), task: task))
        var found = false
        while let rows = await values.next() {
            if rows.contains(where: { $0.id == "new" }) {
                found = true
                break
            }
        }
        #expect(found)
        reader.cancel()
        await reader.value
        // The relay may already contain duplicate snapshots from the project and
        // workspace observations. Check termination on the actual source stream.
        var afterCancel = stream.makeAsyncIterator()
        #expect(await afterCancel.next() == nil)
    }
}
