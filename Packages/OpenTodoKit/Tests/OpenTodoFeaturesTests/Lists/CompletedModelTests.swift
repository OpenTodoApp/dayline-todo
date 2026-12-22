import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The Completed list and a project's "Show completed" (issue #89).
@Suite("Completed model")
@MainActor
struct CompletedModelTests {
    func makeModel(
        _ lists: TaskLists, _ repository: FixtureRepository, scope: CompletedScope = .all
    ) -> CompletedModel {
        CompletedModel(
            scope: scope, repository: repository, undo: lists.undo, status: lists.status, projects: lists.projects,
            now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
    }

    @Test("The list groups the fixture's completed tasks by day, newest first")
    func days() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        #expect(model.phase == .loading)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.phase == .content && lists.projects.hasLoaded })

        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        #expect(model.today == today)
        // Day -4 holds only the skipped .waterVegetables, which is not listed (issue #83).
        #expect(model.days.map(\.day) == [0, -1, -2, -3, -12].map { today.adding(days: $0) })
        let expected: [[T]] = [
            [.waterPlants], [.bookFlights], [.fixBikeLight], [.weeklyReview], [.cleanGutters],
        ]
        #expect(model.days.map { $0.tasks.map(\.id) } == expected.map { $0.map(\.en) })
        #expect(model.projectName(for: model.tasks[1]) == "Work")
    }

    @Test("Reopening with the circle drops the task, with the undo toast; Undo brings it back")
    func reopenAndUndo() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.phase == .content })
        let before = model.tasks.map(\.id)
        let bike = model.tasks.first { $0.id == T.fixBikeLight.en }!

        #expect(await model.reopen(bike))
        #expect(lists.undo.toast?.action == .reopened(title: bike.title))
        #expect(lists.undo.completionFeedbackCount == 0, "Reopening plays no completion haptic")
        #expect(await eventually { !model.tasks.contains { $0.id == bike.id } })
        #expect(await repository.task(bike.id)?.completedAt == nil)
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == bike.id } }, "It is open again")

        await lists.undo.undo()
        #expect(lists.undo.toast == nil)
        #expect(await eventually { model.tasks.map(\.id) == before }, "Back in its place, by its completion time")
    }

    @Test("A done occurrence record reopens with the undo toast and Undo brings it back; a skipped one is not listed")
    func occurrences() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.phase == .content })
        // The list never offers a write the repository would refuse: no row is refused.
        #expect(model.tasks.allSatisfy { lists.team.reopenDecision(for: $0).isAllowed })
        let before = model.tasks.map(\.id)

        // Issue #83 (owner, 2026-12-10): a skipped record is not a completion and is not
        // listed, as in the web app; so it has no circle here.
        #expect(await repository.task(T.waterVegetables.en)?.serverFacts.isSkipped == true)
        #expect(!model.tasks.contains { $0.id == T.waterVegetables.en })
        #expect(model.tasks.allSatisfy { !$0.serverFacts.isSkipped })

        // Issue #221: a done record becomes an open occurrence of its date.
        let done = model.tasks.first { $0.id == T.weeklyReview.en }!
        #expect(done.isOccurrence && !done.serverFacts.isSkipped)
        #expect(ReopenDecision(for: done, in: .none).isAllowed)
        #expect(await model.reopen(done))
        #expect(lists.undo.toast?.action == .reopened(title: done.title))
        #expect(lists.undo.failure == nil)
        #expect(await eventually { !model.tasks.contains { $0.id == done.id } })
        // The list's update keeps the toast: the accessory still says what Undo undoes.
        #expect(await staysTrue { lists.undo.toast?.action == .reopened(title: done.title) })
        #expect(await repository.task(done.id)?.completedAt == nil)

        await lists.undo.undo()
        #expect(await eventually { model.tasks.map(\.id) == before }, "Back in its place, by its completion time")
        #expect(await repository.task(done.id)?.completedAt == done.completedAt)
    }

    @Test("A repeating series that ended is not refused; an open task is not reopened")
    func refusals() async {
        let series = TaskItem(
            id: "series", title: "Every Monday", completedAt: Fixtures.referenceDate,
            createdAt: Fixtures.referenceDate, serverFacts: TaskServerFacts(recurrence: "every monday"))
        #expect(ReopenDecision(for: series, in: .none).isAllowed)
        let plain = TaskItem(id: "plain", title: "Plain", completedAt: Fixtures.referenceDate, createdAt: .now)
        #expect(ReopenDecision(for: plain, in: .none).isAllowed)

        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        let open = await repository.task(T.buyMilk.en)!
        #expect(await !model.reopen(open))
        #expect(await repository.task(open.id)?.isCompleted == false)
        #expect(lists.undo.toast == nil)
    }

    @Test("A project's completed tasks, for Show completed")
    func projectScope() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.completedModel(.project(P.home.en))
        #expect(model.scope == .project(P.home.en))
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.hasLoaded })
        #expect(model.tasks.map(\.id) == [T.waterPlants.en, T.cleanGutters.en], "Not the skipped record (issue #83)")

        let garden = lists.completedModel(.project(P.garden.en))
        let observeGarden = Task { await garden.run() }
        defer { observeGarden.cancel() }
        #expect(await eventually { garden.hasLoaded })
        #expect(garden.tasks.isEmpty)
    }

    @Test("Without completed tasks the list is empty once synced")
    func empty() async {
        let repository = makeRepository(empty: true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.completedModel()
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.phase == .empty })
        #expect(model.days.isEmpty)
    }

    @Test("Day headings: Today, Yesterday, the weekday within the week, then the date")
    func dayTitles() {
        let today = CalendarDay(year: 2026, month: 3, day: 11)
        #expect(CompletedSchedule.title(for: today, today: today) == .today)
        #expect(CompletedSchedule.title(for: today.adding(days: -1), today: today) == .yesterday)
        #expect(CompletedSchedule.title(for: today.adding(days: -2), today: today) == .weekday)
        #expect(CompletedSchedule.title(for: today.adding(days: -6), today: today) == .weekday)
        #expect(CompletedSchedule.title(for: today.adding(days: -7), today: today) == .date(showsYear: false))
        #expect(
            CompletedSchedule.title(for: CalendarDay(year: 2025, month: 12, day: 31), today: today)
                == .date(showsYear: true))
        // A completion time after now (another device's clock) is never "Tomorrow".
        #expect(CompletedSchedule.title(for: today.adding(days: 1), today: today) == .date(showsYear: false))
    }

    @Test("Show completed is kept per project on this device")
    func preferenceKey() {
        let home = CompletedPreferences.showsCompletedKey(for: P.home.en)
        #expect(home != CompletedPreferences.showsCompletedKey(for: P.work.en))
        #expect(home.contains(P.home.en.rawValue))
    }

    @Test("The Mac's switch reads and writes the key the iPhone uses, per project, off by default")
    func visibility() throws {
        let suite = "CompletedModelTests.visibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let visibility = CompletedVisibility(defaults: defaults)
        #expect(!visibility.showsCompleted(in: P.home.en))

        visibility.toggle(in: P.home.en)
        #expect(visibility.showsCompleted(in: P.home.en))
        #expect(!visibility.showsCompleted(in: P.work.en), "Each project has its own switch")
        #expect(defaults.bool(forKey: CompletedPreferences.showsCompletedKey(for: P.home.en)))

        visibility.setShowsCompleted(false, in: P.home.en)
        #expect(!visibility.showsCompleted(in: P.home.en))
        defaults.set(true, forKey: CompletedPreferences.showsCompletedKey(for: P.work.en))
        #expect(visibility.showsCompleted(in: P.work.en), "A switch set elsewhere on this device is read")
    }

    @Test("Show Completed follows the account across switches and relaunches with matching project IDs")
    func visibilityByOwner() throws {
        let suite = "CompletedModelTests.owners.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let project = P.home.en
        let a = try #require(RouteOwner(storageValue: "account:demo"))
        let b = try #require(RouteOwner(storageValue: "account:other"))
        let first = CompletedVisibility(owner: a, defaults: defaults)
        let second = CompletedVisibility(owner: b, defaults: defaults)
        defaults.set(true, forKey: "project.showsCompleted.\(project.rawValue)")
        #expect(!first.showsCompleted(in: project))
        #expect(!second.showsCompleted(in: project))

        first.toggle(in: project)
        #expect(defaults.bool(forKey: CompletedPreferences.showsCompletedKey(for: project, owner: a)))
        #expect(!second.showsCompleted(in: project))
        #expect(!CompletedVisibility(owner: .demo, defaults: defaults).showsCompleted(in: project))
        defaults.set(true, forKey: CompletedPreferences.showsCompletedKey(for: project, owner: b))
        first.toggle(in: project)
        #expect(!CompletedVisibility(owner: a, defaults: defaults).showsCompleted(in: project))
        #expect(CompletedVisibility(owner: b, defaults: defaults).showsCompleted(in: project))
    }

    /// A repository with `count` completed tasks, one a minute apart before the reference
    /// date (`done-000` the newest).
    func longHistory(_ count: Int) -> FixtureRepository {
        let tasks = (0..<count).map { index in
            TaskItem(
                id: TaskID(String(format: "done-%03d", index)), title: "Done \(index)",
                completedAt: Fixtures.referenceDate.addingTimeInterval(-60 * Double(index + 1)),
                createdAt: Date(timeIntervalSince1970: 0))
        }
        return FixtureRepository(tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    @Test("A long history shows one page; Show More adds a page at a time until all are shown (issue #168)")
    func paging() async {
        let repository = longHistory(CompletedList.pageSize * 2 + 7)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.hasLoaded })

        #expect(model.limit == CompletedList.pageSize)
        #expect(model.tasks.count == CompletedList.pageSize)
        #expect(model.tasks.first?.id == "done-000")
        #expect(model.totalCount == CompletedList.pageSize * 2 + 7)
        #expect(model.hasMore && !model.isLoadingMore)

        model.showMore()
        #expect(model.limit == CompletedList.pageSize * 2)
        #expect(await eventually { model.tasks.count == CompletedList.pageSize * 2 })
        #expect(!model.isLoadingMore && model.hasMore)
        #expect(model.tasks.map(\.id) == model.tasks.sorted { $0.id < $1.id }.map(\.id), "Newest first, unbroken")

        model.showMore()
        #expect(await eventually { model.tasks.count == CompletedList.pageSize * 2 + 7 })
        #expect(!model.hasMore)
        model.showMore()
        #expect(model.limit == CompletedList.pageSize * 3, "Nothing more to ask for")

        // A reopening keeps the page as long as it was.
        let newest = model.tasks[0]
        #expect(await model.reopen(newest))
        #expect(await eventually { model.totalCount == CompletedList.pageSize * 2 + 6 })
        #expect(model.tasks.count == CompletedList.pageSize * 2 + 6)
    }

    @Test("Showing more while the list is not observed takes effect once it is")
    func showMoreBeforeRun() async {
        let repository = longHistory(CompletedList.pageSize + 1)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = makeModel(lists, repository)
        model.showMore()
        #expect(model.limit == CompletedList.pageSize, "Nothing is known to be missing yet")
        let observe = Task { await model.run() }
        #expect(await eventually { model.hasMore })
        model.showMore()
        #expect(await eventually { !model.hasMore && model.tasks.count == CompletedList.pageSize + 1 })
        observe.cancel()

        // Observed again later (the screen came back), it keeps the longer page.
        let again = Task { await model.run() }
        defer { again.cancel() }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(model.tasks.count == CompletedList.pageSize + 1)
    }

    @Test("Completed is a route, a list and a sidebar item of its own")
    func navigation() {
        #expect(SidebarItem(rawValue: SidebarItem.completed.rawValue) == .completed)
        #expect(SidebarItem.completed.listKey == .completed)
        #expect(SidebarItem.completed.captureProjectID == nil)
        #expect(QuickAddContext(destination: .projects, path: [.completed]) == .inbox)
        let state = NavigationState(selection: .projects, paths: [.projects: [.completed, .task("t")]])
        #expect(NavigationState.decoded(from: state.encoded()) == state)
    }
}
