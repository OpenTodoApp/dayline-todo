import Foundation
import OpenTodoCredentials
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
    let future = Due.allDay(CalendarDay(now, in: Fixtures.referenceCalendar).adding(days: 1))
    let today = Due.allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
    return FixtureRepository(
        projects: [
            Project(id: "home", name: "Home", position: 1),
            Project(id: "site", name: "Site", position: 2, workspaceID: "ws-work"),
        ],
        tasks: [
            TaskItem(id: "home-future", title: "Later", due: future, projectID: "home", createdAt: now),
            TaskItem(id: "site-future", title: "Later", due: future, projectID: "site", createdAt: now),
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
    @Test("An initial nil sync date is delivered, then only changes of date", .timeLimit(.minutes(1)))
    func statusProjection() async throws {
        let (statuses, sink) = AsyncStream.makeStream(of: RepositoryStatus.self)
        let dates = statuses.mapDistinct { $0.lastSyncedAt }
        var reader = dates.makeAsyncIterator()
        sink.yield(RepositoryStatus())
        let first = await reader.next()
        #expect(first == .some(nil))
        let date = Fixtures.referenceDate
        sink.yield(RepositoryStatus(pendingChangeCount: 2))
        sink.yield(RepositoryStatus(lastSyncedAt: date))
        let synced = await reader.next()
        #expect(synced == .some(date))
        sink.yield(RepositoryStatus(isOffline: true, lastSyncedAt: date))
        sink.finish()
        let end = await reader.next()
        #expect(end == nil)
    }

    @Test("Sync timestamps reuse validated sources and never revive blocked text")
    func timestampOnly() {
        let owner = RouteOwner.account(AccountID(rawValue: "a"))
        let now = Fixtures.referenceDate
        for title in ["Task", "enc:v1:blocked"] {
            let item = TaskItem(id: "row", title: title, createdAt: now)
            let group = WorkspaceGroup(workspace: personal, tasks: [item])
            let initial = CombinedServer(owner: owner, groups: [group], live: true)
            let refreshed = initial.synced(at: now)
            #expect(initial.lastSyncedAt == nil)
            #expect(refreshed.lastSyncedAt == now)
            #expect(refreshed.isLive)
            #expect(refreshed.isUnavailable == (title != "Task"))
            #expect(refreshed.sources.first?.tasks == initial.sources.first?.tasks)
        }
    }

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

    @Test("A device event occurs once per day across overlapping sources")
    func calendarRows() throws {
        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        let event = try #require(Fixtures.calendarEvents(calendar: Fixtures.referenceCalendar).first)
        let rows = [0, 1, 7, 8].map {
            CalendarEventOccurrence(event: event, day: today.adding(days: $0), span: .allDay)
        }
        let repeated = rows + rows
        #expect(CombinedTaskList.today.calendarRows(repeated, today: today) == [rows[0]])
        #expect(CombinedTaskList.upcoming.calendarRows(repeated, today: today) == [rows[1], rows[2]])
        for list in [CombinedTaskList.inbox, .assigned, .search("meeting")] {
            #expect(list.calendarRows(repeated, today: today).isEmpty)
        }
    }

    @Test("Saved membership picks two of three sources on every list, including colliding IDs")
    func savedMembership() async throws {
        let a = RouteOwner.account(AccountID(rawValue: "a"))
        let b = RouteOwner.account(AccountID(rawValue: "b"))
        let first = makeServer("A")
        let second = makeServer("B", workspaces: [work])
        var views = WorkspaceViews()
        let left = WorkspaceRef(work.id, owner: a)
        let right = WorkspaceRef(work.id, owner: b)
        views.save(name: "Work", sources: [left, right])
        let lists: [(CombinedTaskList, Set<TaskID>, Set<TaskID>)] = [
            (.inbox, ["inbox-work", "inbox-work-sub"], ["inbox-home"]),
            (.today, ["site-today"], ["home-today"]),
            (.assigned, ["assigned-site"], ["assigned-home"]),
            (.search("inbox"), ["inbox-work", "inbox-work-sub"], ["inbox-home"]),
            (.upcoming, ["site-future"], ["home-future"]),
        ]
        for (list, workIDs, otherIDs) in lists {
            let groupsA = await value(of: CombinedTaskList.groups(list, repository: first))
            let groupsB = await value(of: CombinedTaskList.groups(list, repository: second))
            let alpha = CombinedServer(owner: a, groups: try #require(groupsA))
            let beta = CombinedServer(owner: b, groups: try #require(groupsB))
            let shown = alpha.selected(in: views) + beta.selected(in: views)
            #expect(shown.map(\.id) == [left, right])
            #expect(shown.map { $0.tasks.count } == [workIDs.count, workIDs.count + otherIDs.count])
            #expect(ids(shown.first?.tasks) == workIDs)
            #expect(ids(shown.last?.tasks) == workIDs.union(otherIDs))
            #expect(alpha.selected(in: .unavailable).isEmpty)
        }

        let revoked = CombinedServer(owner: a, groups: [WorkspaceGroup(workspace: personal, tasks: [])])
        #expect(!revoked.isUnavailable)
        #expect(revoked.missing(in: views.selectedView) == [left])
        #expect(revoked.selected(in: views).isEmpty)
        let failed = CombinedServer(owner: a)
        #expect(failed.isUnavailable)
        #expect(failed.missing(in: views.selectedView).isEmpty)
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
        let next = day.adding(days: 1)
        let days = [UpcomingDay(day: day, tasks: [task]), UpcomingDay(day: next, tasks: [other, task])]
        let rows = ServerListRows(upcoming: days)
        #expect(rows.tasks.map(\.id) == ["weekly", "once"])
        #expect(rows.sections == ["weekly": .upcoming(day), "once": .upcoming(next)])
    }

    @Test("Each workspace starts its own day after filtering and retains the original section")
    func headings() {
        let now = Fixtures.referenceDate
        let day = CalendarDay(now, in: Fixtures.referenceCalendar)
        let office = TaskItem(id: "office", title: "Work", workspaceID: work.id, createdAt: now)
        let home = TaskItem(id: "home", title: "Home", createdAt: now)
        let next = TaskItem(id: "next", title: "Next", createdAt: now)
        let scope = WorkspaceScope(workspaces: [personal, work], projects: [], chosen: nil)
        let rows = ServerListRows(upcoming: [UpcomingDay(day: day, tasks: [office, home, next])])
        let groups = WorkspaceGroup.split(rows.tasks, scope: scope, parents: [:], sections: rows.sections)
        let server = CombinedServer(owner: .account(AccountID(rawValue: "a")), groups: groups)
        #expect(server.sources.first { $0.workspace == work }?.headings == ["office": .upcoming(day)])
        #expect(server.sources.first { $0.workspace == personal }?.headings == ["home": .upcoming(day)])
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
