import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// The controls an encrypted session doesn't offer (``EncryptedSession``, issue #81): the
/// encrypted transport refuses their changes, and one in the queue pauses the whole sync.
/// Accounts without encryption keep them all. Invented data only.
@Suite("Controls in an encrypted session")
@MainActor
struct EncryptedSessionControlsTests {
    private nonisolated static let now = Date(timeIntervalSince1970: 1_772_000_000)
    private nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()
    private nonisolated static let today = CalendarDay(now, in: calendar)
    private nonisolated static let tomorrow = today.adding(days: 1)
    private nonisolated static let dayAfter = today.adding(days: 2)

    private nonisolated static let repeating = TaskItem(
        id: "repeating", title: "Water the plants", due: .allDay(today), createdAt: now,
        serverFacts: TaskServerFacts(recurrence: "every day"))
    private nonisolated static let single = TaskItem(
        id: "single", title: "Buy seeds", due: .allDay(today), createdAt: now)

    // MARK: - Which sessions

    @Test("An account without encryption is never an encrypted session", arguments: [nil, false])
    func ordinary(encryptionEnabled: Bool?) {
        for status in [nil, .verifying, .ordinary] as [EncryptedSessionStatus?] {
            #expect(!EncryptedSession.isOpen(encryptionEnabled: encryptionEnabled, status: status))
        }
        #expect(!EnvironmentValues().isEncryptedSession)
    }

    @Test(
        "The session's status counts also while the stored sign-in doesn't say so yet",
        arguments: [
            EncryptedSessionStatus.locked, .unlocked, .transferPaused(.unsupportedWrite), .blocked(.closed),
        ])
    func encryptedStatus(status: EncryptedSessionStatus) {
        for encryptionEnabled in [nil, false, true] as [Bool?] {
            #expect(EncryptedSession.isOpen(encryptionEnabled: encryptionEnabled, status: status))
        }
    }

    @Test("An encrypted sign-in counts before the session has a status")
    func encryptedSignIn() {
        #expect(EncryptedSession.isOpen(encryptionEnabled: true, status: nil))
        #expect(EncryptedSession.isOpen(encryptionEnabled: true, status: .verifying))
    }

    // MARK: - Task detail and rows

    @Test("The + chip leaves out Reminder, and Repeat outside shared projects")
    func addable() {
        let all = TaskDetailProperty.allCases
        for isShared in [false, true] {
            #expect(EncryptedSession.addable(all, isEncrypted: false, isShared: isShared) == all)
        }
        #expect(
            EncryptedSession.addable(all, isEncrypted: true, isShared: false)
                == all.filter { $0 != .repeat && $0 != .reminder })
        #expect(EncryptedSession.addable(all, isEncrypted: true, isShared: true) == all.filter { $0 != .reminder })
        #expect(EncryptedSession.addable([.deadline], isEncrypted: true, isShared: true) == [.deadline])
    }

    @Test("The + chip's hint names Repeat and Assignee only where they are offered, and never a reminder")
    func addHint() {
        func text(_ key: LocalizedStringKey) -> Text { Text(key, tableName: "AccountUnlock") }
        #expect(
            EncryptedSession.addHint(offersRepeat: false, offersAssignee: false)
                == text("Adds a date, deadline, priority, label or location"))
        #expect(
            EncryptedSession.addHint(offersRepeat: false, offersAssignee: true)
                == text("Adds a date, deadline, priority, label, location or assignee"))
        #expect(
            EncryptedSession.addHint(offersRepeat: true, offersAssignee: false)
                == text("Adds a date, deadline, repeat rule, priority, label or location"))
        #expect(
            EncryptedSession.addHint(offersRepeat: true, offersAssignee: true)
                == text("Adds a date, deadline, repeat rule, priority, label, location or assignee"))
    }

    @Test("A rule can be chosen everywhere without encryption, else only in shared projects")
    func repeatRule() {
        #expect(EncryptedSession.allowsRepeatRule(isEncrypted: false, isShared: false))
        #expect(EncryptedSession.allowsRepeatRule(isEncrypted: false, isShared: true))
        #expect(!EncryptedSession.allowsRepeatRule(isEncrypted: true, isShared: false))
        #expect(EncryptedSession.allowsRepeatRule(isEncrypted: true, isShared: true))
    }

    @Test("A row leaves out Skip only")
    func rowActions() {
        for task in [Self.repeating, Self.single] {
            let all = TaskRowAction.contextMenu
            let ordinary = all.filter { EncryptedSession.offers($0, for: task, isEncrypted: false) }
            #expect(ordinary == all.filter { $0.applies(to: task) })
            let encrypted = all.filter { EncryptedSession.offers($0, for: task, isEncrypted: true) }
            #expect(encrypted == ordinary.filter { $0 != .skip })
        }
        #expect(EncryptedSession.offers(.skip, for: Self.repeating, isEncrypted: false))
    }

    #if os(iOS)
    @Test("The iPad's Task menu dims Skip and keeps the other commands")
    func padTaskMenu() async throws {
        let repository = FixtureRepository(tasks: [Self.repeating], calendar: Self.calendar, now: { Self.now })
        let detail = TaskLists(repository: repository).detailModel(Self.repeating.id)
        let run = Task { await detail.run() }
        defer { run.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        let continuity = TaskDetailContinuity()
        continuity.opened(Self.repeating.id, model: detail)
        let actions = OpenTaskActions(continuity: continuity)

        var expected = try #require(actions.state)
        #expect(expected.canSkip)
        actions.isEncryptedSession = true
        expected.canSkip = false
        #expect(actions.state == expected)
    }
    #endif

    // MARK: - The order by hand of Today and Upcoming

    /// "w1" and "w2" tomorrow, "deadline" listed tomorrow for its deadline, "timed" the day
    /// after at 07:00.
    private func upcoming() async throws -> (FixtureRepository, TaskLists, Task<Void, Never>) {
        func task(_ id: TaskID, due: Due?, deadline: CalendarDay? = nil, at position: Double) -> TaskItem {
            TaskItem(
                id: id, title: id.rawValue, due: due, deadline: deadline, createdAt: Self.now, position: position)
        }
        let repository = FixtureRepository(
            tasks: [
                task("w1", due: .allDay(Self.tomorrow), at: 1), task("w2", due: .allDay(Self.tomorrow), at: 2),
                task("deadline", due: nil, deadline: Self.tomorrow, at: 3),
                task("timed", due: .floating(Self.dayAfter, hour: 7), at: 4),
            ], calendar: Self.calendar, now: { Self.now })
        await repository.setDayOrder(Self.order)
        let lists = TaskLists(repository: repository, now: { Self.now }, calendar: Self.calendar)
        let run = Task { await lists.run() }
        try #require(await eventually { lists.upcoming.hasLoaded && rows(in: lists).count == 3 })
        return (repository, lists, run)
    }

    private nonisolated static let order = DayOrderSettings(
        order: ["w2"], upcomingSortBy: "position", upcomingSortDirection: "asc")

    private func rows(in lists: TaskLists) -> [TaskItem] {
        lists.upcoming.days.first { $0.day == Self.tomorrow }?.tasks ?? []
    }

    @Test("A drop from another day sets the date, keeps the time and writes no order")
    func dropFromAnotherDay() async throws {
        let (repository, lists, run) = try await upcoming()
        defer { run.cancel() }
        let timed = try #require(await repository.task("timed"))

        #expect(await lists.dropWithoutOrder([timed], among: rows(in: lists), onDay: Self.tomorrow))

        #expect(await repository.task("timed")?.due == .floating(Self.tomorrow, hour: 7))
        #expect(await repository.dayOrderSnapshot() == Self.order)
    }

    @Test("A drop within the day changes nothing, also for a task listed for its deadline")
    func dropWithinDay() async throws {
        let (repository, lists, run) = try await upcoming()
        defer { run.cancel() }
        let listed = rows(in: lists)

        #expect(await lists.dropWithoutOrder(listed, among: listed, onDay: Self.tomorrow))

        for task in listed { #expect(await repository.task(task.id)?.due == task.due) }
        #expect(await repository.task("deadline")?.due == nil)
        #expect(await repository.dayOrderSnapshot() == Self.order)
        #expect(lists.undo.toast == nil)
    }

    #if os(macOS)
    @Test("The Mac's Move Up and Move Down stay in the Inbox and projects, not in Today and Upcoming")
    func macReorder() async throws {
        let (_, lists, run) = try await upcoming()
        defer { run.cancel() }
        let first = try #require(rows(in: lists).first)
        #expect(TaskReorderActions.mac(first, in: .upcoming, projectRows: [], lists: lists) != nil)
        for item in [SidebarItem.today, .upcoming] {
            #expect(TaskReorderActions.mac(first, in: item, projectRows: [], lists: lists, ordersDays: false) == nil)
        }
        let project = SidebarItem.project("garden")
        let siblings = [Self.repeating, Self.single]
        #expect(
            TaskReorderActions.mac(siblings[0], in: project, projectRows: siblings, lists: lists, ordersDays: false)
                == TaskReorderActions.mac(siblings[0], in: project, projectRows: siblings, lists: lists))
    }
    #endif

    private func eventually(_ predicate: () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }
}
