import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

// Issue #81: Complete Task in an encrypted account asks which task on screen, in every run.
// What it offers, how an answer names exactly one task, and that a task in a shared project is
// left alone. Invented data in memory only.

private let now = Fixtures.referenceDate

private func makeRepositoryWithSharedProject() -> FixtureRepository {
    let today = CalendarDay(now, in: Fixtures.referenceCalendar)
    var repeating = TaskItem(id: "repeating", title: "Water the herbs", due: .allDay(today), createdAt: now)
    repeating.serverFacts.recurrence = "every day"
    var done = TaskItem(id: "done", title: "Done", projectID: "home", createdAt: now)
    done.completedAt = now
    return FixtureRepository(
        projects: [
            Project(id: "home", name: "Home", position: 1),
            Project(id: "team", name: "Team", position: 2),
            Project(id: "team-part", name: "Part", position: 3, parentID: "team"),
            Project(id: "old", name: "Old", position: 4, isArchived: true),
        ],
        tasks: [
            TaskItem(id: "today", title: "Call", due: .allDay(today), projectID: "home", createdAt: now),
            repeating, done,
            TaskItem(id: "inbox", title: "Buy milk", createdAt: now),
            TaskItem(id: "undated", title: "Paint", projectID: "home", createdAt: now),
            TaskItem(id: "shared", title: "Report", due: .allDay(today), projectID: "team", createdAt: now),
            TaskItem(id: "shared-part", title: "Slides", projectID: "team-part", createdAt: now),
            TaskItem(id: "archived", title: "Attic", projectID: "old", createdAt: now),
        ],
        calendar: Fixtures.referenceCalendar, now: { now })
}

private let team = Team(me: "me", memberships: [ProjectMembership(projectID: "team", role: .owner)])

@Suite("Tasks Complete Task offers in an encrypted account (issue #81)")
struct CompletableTasksTests {
    @Test("Today, the Inbox, then the projects; nothing repeating, shared, archived or done, each once")
    func offered() async {
        let repository = makeRepositoryWithSharedProject()
        await repository.setTeam(team)
        let tasks = await TaskShortcutQuery.completableTasks(in: repository)
        #expect(tasks.map(\.id) == ["today", "inbox", "undated"])
        #expect(tasks.map(\.projectName) == ["Home", nil, "Home"])
    }

    @Test("Stops at the limit")
    func limit() async {
        let tasks = await TaskShortcutQuery.completableTasks(in: makeRepositoryWithSharedProject(), limit: 2)
        #expect(tasks.count == 2)
    }

    @Test("A project below a shared one is shared too, and a loop of parents ends")
    func sharedAncestors() {
        var projects = [
            Project(id: "team", name: "Team"), Project(id: "part", name: "Part", parentID: "team"),
            Project(id: "home", name: "Home"),
        ]
        #expect(team.sharesTasks(of: "team", in: projects))
        #expect(team.sharesTasks(of: "part", in: projects))
        #expect(!team.sharesTasks(of: "home", in: projects))
        #expect(!team.sharesTasks(of: nil, in: projects))
        projects = [Project(id: "a", name: "A", parentID: "b"), Project(id: "b", name: "B", parentID: "a")]
        #expect(!team.sharesTasks(of: "a", in: projects))
    }

    @Test("A task in a shared project is not completed where Dayline has to ask first")
    func sharedIsRefused() async {
        let repository = makeRepositoryWithSharedProject()
        await repository.setTeam(team)
        await repository.setOffline(true)
        let shared: [(id: TaskID, title: String)] = [("shared", "Report"), ("shared-part", "Slides")]
        for (id, title) in shared {
            let outcome = await CompleteTaskAction.complete(id, in: repository, at: now, refusesShared: true) {
                Issue.record("Asked without a write")
                return true
            }
            #expect(outcome == .asksInApp(title: title))
            #expect(CompletionReceipt(outcome) == nil, "Nothing to reopen")
        }
        #expect(await repository.pendingCommands().isEmpty)

        let own = await CompleteTaskAction.complete("undated", in: repository, at: now, refusesShared: true)
        #expect(CompletionReceipt(own)?.commands.count == 1)
        #expect(await repository.pendingCommands().count == 1)
        // Without encryption nothing is asked, as before.
        let ordinary = await CompleteTaskAction.complete("shared", in: repository, at: now)
        #expect(CompletionReceipt(ordinary) != nil)
    }
}

@Suite("The question which task to complete (issue #81)")
struct TaskChoicePageTests {
    private func summaries(_ titles: [String], project: String? = nil) -> [TaskSummary] {
        titles.enumerated().map { TaskSummary(id: TaskID("t\($0.offset)"), title: $0.element, projectName: project) }
    }

    @Test("A few tasks at a time, in order, with More while others follow")
    func pages() {
        let titles = (0..<17).map { "Task \($0)" }
        let pages = TaskChoicePage.pages(of: summaries(titles))
        #expect(pages.map(\.rows.count) == [8, 8, 1])
        #expect(pages.map(\.hasMore) == [true, true, false])
        #expect(pages.flatMap(\.rows).map(\.label) == titles)
        #expect(pages.flatMap(\.rows).map(\.id) == (0..<17).map { TaskID("t\($0)") })
        #expect(TaskChoicePage.pages(of: []).isEmpty)
    }

    @Test("Every text on offer is there once, on every page, also beside More and Cancel")
    func uniqueLabels() {
        let titles = ["Call", "Call", "Call (2)", "More", "Cancel"] + Array(repeating: "Call", count: 8)
        let pages = TaskChoicePage.pages(of: summaries(titles), avoiding: ["More", "Cancel"])
        let labels = pages.flatMap(\.rows).map(\.label)
        #expect(Set(labels).count == titles.count)
        #expect(!labels.contains("More") && !labels.contains("Cancel"))
        #expect(labels.first == "Call")
    }

    @Test("The project tells tasks with one title apart; a long or broken title fits one line")
    func labels() throws {
        let row = try #require(TaskChoicePage.pages(of: summaries(["Call"], project: "Home")).first?.rows.first)
        #expect(row.label == "Call · Home")
        let long = summaries([String(repeating: "x", count: 300), "One\ntwo"])
        let labels = TaskChoicePage.pages(of: long).flatMap(\.rows).map(\.label)
        #expect(labels == [String(repeating: "x", count: 100) + "…", "One two"])
    }

    @Test("Only a text that stands for one option is an answer; a task is never guessed")
    func answers() throws {
        let titles = (0..<9).map { "Task \($0)" }
        let pages = TaskChoicePage.pages(of: summaries(titles))
        let first = try #require(pages.first)
        let shown = first.rows.map(\.label) + ["More", "Cancel"]
        #expect(first.answer("Task 3", among: shown) == .task("t3"))
        #expect(first.answer("More", among: shown) == .more)
        #expect(first.answer("Cancel", among: shown) == nil)
        #expect(first.answer("Task 8", among: shown) == nil, "On the next page")
        #expect(first.answer("", among: shown) == nil)
        #expect(first.answer("Task 3", among: shown + ["Task 3"]) == nil)

        let last = try #require(pages.last)
        #expect(last.answer("Cancel", among: ["Task 8", "Cancel"]) == nil, "No More on the last page")
        #expect(last.answer("Task 8", among: ["Task 8", "Cancel"]) == .task("t8"))
    }
}
