import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// What the iPhone app hands the Watch bridge next to Today (issue #97): one workspace, up to
/// three favorites, nothing the lists hide. Synthetic data.
@Suite("Watch lists feed", .timeLimit(.minutes(1)))
struct WatchListsFeedTests {
    private static let workspaces = [
        Workspace(id: "home", name: "Personal", isDefault: true), Workspace(id: "work", name: "Synthetic Work"),
    ]
    private static let projects = [
        Project(id: "p1", name: "One", position: 1), Project(id: "p2", name: "Two", position: 2),
        Project(id: "p3", name: "Three", position: 3), Project(id: "p4", name: "Four", position: 4),
        Project(id: "secret", name: "enc:v1:synthetic", position: 5),
        Project(id: "w1", name: "Work one", position: 6, workspaceID: "work"),
    ]

    private static func task(
        _ id: String, project: ProjectID? = nil, due: Due? = nil, workspace: WorkspaceID? = nil, assignee: String? = nil
    ) -> TaskItem {
        var task = TaskItem(
            id: TaskID(id), title: "Synthetic \(id)", due: due, projectID: project, createdAt: Fixtures.referenceDate)
        task.workspaceID = workspace
        task.assigneeID = assignee.map { .init($0) }
        return task
    }

    private static func repository() -> FixtureRepository {
        let tomorrow = Due.allDay(CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar).adding(days: 1))
        return FixtureRepository(
            projects: projects,
            tasks: [
                task("home-in"), task("work-in", workspace: "work"), task("p1-a", project: "p1", due: tomorrow),
                task("w1-a", project: "w1", due: tomorrow), task("others", project: "p1", assignee: "someone"),
            ],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, workspaces: workspaces,
            team: Team(me: "me"))
    }

    private static func stream<Value: Sendable>(_ values: Value...) -> (
        AsyncStream<Value>, AsyncStream<Value>.Continuation
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        for value in values { continuation.yield(value) }
        return (stream, continuation)
    }

    private static func first(
        _ iterator: inout AsyncStream<WatchListsFeed.Content>.Iterator,
        where matches: (WatchListsFeed.Content) -> Bool
    ) async -> WatchListsFeed.Content? {
        while let content = await iterator.next() {
            if matches(content) { return content }
        }
        return nil
    }

    @Test("The first three usable favorites, without tasks assigned to others")
    func favorites() async throws {
        let repository = Self.repository()
        await repository.setArchived(true, of: "p2")
        let (workspace, _) = Self.stream(WorkspaceID?.none)
        let (favorites, change) = Self.stream(
            [ProjectID](
                "w1 gone secret p2 p1 p1 p4 p3".split(separator: " ").map {
                    ProjectID(String($0))
                }))
        var contents = WatchListsFeed.updates(of: repository, workspace: workspace, favorites: favorites)
            .makeAsyncIterator()
        let content = try #require(await contents.next())
        #expect(content.workspace?.id == "home")
        #expect(content.projects.map(\.project.id) == ["p1", "p4", "p3"])
        #expect(content.projects.first?.tasks.map(\.id) == ["p1-a"])
        #expect(content.inbox.map(\.id) == ["home-in"])
        #expect(content.upcoming.flatMap(\.tasks).map(\.id) == ["p1-a"])

        change.yield(["p3"])
        let changed = await Self.first(&contents) { $0.projects.map(\.project.id) == ["p3"] }
        #expect(changed != nil)
    }

    @Test("A switch of the workspace never mixes two workspaces")
    func workspaceSwitch() async throws {
        let (workspace, choose) = Self.stream(WorkspaceID?.none)
        let (favorites, _) = Self.stream([ProjectID("p1"), ProjectID("w1")])
        var contents = WatchListsFeed.updates(of: Self.repository(), workspace: workspace, favorites: favorites)
            .makeAsyncIterator()
        _ = try #require(await contents.next())
        choose.yield("work")
        let next = try #require(await Self.first(&contents) { $0.workspace?.id == "work" })
        #expect(next.inbox.map(\.id) == ["work-in"])
        #expect(next.upcoming.flatMap(\.tasks).map(\.id) == ["w1-a"])
        #expect(next.projects.map(\.project.id) == ["w1"])
    }

    @Test("A completed task leaves its lists, and a deleted favorite its place")
    func liveChanges() async throws {
        let repository = Self.repository()
        let (workspace, _) = Self.stream(WorkspaceID?.none)
        let (favorites, _) = Self.stream([ProjectID("p1"), ProjectID("p3")])
        var contents = WatchListsFeed.updates(of: repository, workspace: workspace, favorites: favorites)
            .makeAsyncIterator()
        _ = try #require(await contents.next())
        _ = try await repository.perform(
            .complete(id: .generate(), taskID: "p1-a", completedAt: Fixtures.referenceDate))
        let completed = await Self.first(&contents) { $0.upcoming.isEmpty && $0.projects.first?.tasks.isEmpty == true }
        #expect(completed != nil)
        await repository.setArchived(true, of: "p1")
        let archived = await Self.first(&contents) { $0.projects.map(\.project.id) == ["p3"] }
        #expect(archived != nil)
    }
}
