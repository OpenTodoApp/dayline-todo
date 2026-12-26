import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81, with three accounts: `u-first` shares `reno` with this account and with `u-other`. The
/// restored server doesn't have the project. `u-other` sends its copy first and shares it with this
/// account, so the same IDs are another owner's project now. This account was only ever a member and
/// keeps nothing aside, so ``RestoredProjects`` says nothing about these tasks. What was made on the
/// first owner's task still must not reach the other one.
extension LiveRestoreDelayedActionTests {
    /// How the project comes to this device under its next owner.
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The first answer after the restore lists it already.
        case firstAnswer
        /// Answers without it come first.
        case afterGap
        case afterTwoRestores
        /// The first owner had ended the access before the restore.
        case accessEndedBefore
        var testDescription: String { rawValue }
    }

    /// A member of `reno`, with the Inbox task `milk` of its own.
    private func makeMember(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update { $0.memberships = [Self.membership(owner: "u-first")] }
        seedProject("Paint", on: h)
        h.server.seed(
            TaskItem(id: "milk", title: "Milk", due: .allDay(Self.today), createdAt: Fixtures.referenceDate), ts: 2)
        await h.repository.refresh()
        #expect(try await h.task("paint")?.title == "Paint")
        #expect(try await h.task("bins")?.isRecurring == true)
        return h
    }

    /// The server comes back without the project, and then lists it as `owner`'s, with the same IDs,
    /// text and dates.
    private func restore(
        _ h: Harness, _ course: Course, owner: String = "u-other", completed: Date? = nil, generation: Int = 2
    ) async throws {
        let list = {
            h.server.update { $0.memberships = [Self.membership(owner: owner)] }
            seedProject("Paint", completed: completed, on: h)
        }
        let lose = { (generation: Int) in
            h.server.restoreEmptyBackup(generation: "generation-\(generation)")
            h.server.update { $0.memberships = [] }
        }
        switch course {
        case .firstAnswer:
            lose(generation)
        case .afterGap:
            lose(generation)
            try await settleWithout(h)
        case .afterTwoRestores:
            lose(generation)
            try await settleWithout(h)
            lose(generation + 100)
            try await settleWithout(h)
        case .accessEndedBefore:
            h.server.update { $0.memberships = [] }
            try await settleWithout(h)
            lose(generation)
            try await settleWithout(h)
        }
        list()
        try await settle(h)
        #expect(try await h.task("paint")?.completedAt == completed)
        #expect(try await h.task("bins")?.due == .allDay(Self.today))
    }

    private func settleWithout(_ h: Harness) async throws {
        try await settle(h)
        #expect(try await h.task("paint") == nil)
    }

    // MARK: - Made on the first owner's task

    @Test(
        "Former member: a waiting action does not reach the next owner's task",
        .timeLimit(.minutes(5)), arguments: Way.allCases, Course.allCases)
    func formerMemberCompletion(way: Way, course: Course) async throws {
        for kind in StoreKind.allCases { try await expectRefused(Action(way: way), course, kind) }
    }

    @Test(
        "Former member: a waiting reopening does not reach the next owner's completed task",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .widget], Course.allCases)
    func formerMemberReopening(way: Way, course: Course) async throws {
        for kind in StoreKind.allCases { try await expectRefused(Action(way: way, change: .reopen), course, kind) }
    }

    @Test(
        "Former member: a waiting completion of a series sends no request about the next owner's series",
        .timeLimit(.minutes(5)), arguments: [true, nil], Course.allCases)
    func formerMemberOccurrence(isRepeating: Bool?, course: Course) async throws {
        for kind in StoreKind.allCases {
            try await expectRefused(Action(way: .watch, task: "bins", isRepeating: isRepeating), course, kind)
        }
    }

    @Test(
        "Former member: Complete Task with a fixed series sends no request about the next owner's series",
        .timeLimit(.minutes(5)), arguments: Course.allCases)
    func formerMemberShortcutOccurrence(course: Course) async throws {
        for kind in StoreKind.allCases {
            try await expectRefused(Action(way: .shortcut, task: "bins"), course, kind)
        }
    }

    /// Twice, the second time after a relaunch.
    private func expectRefused(_ action: Action, _ course: Course, _ kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        let completed = action.change == .reopen ? action.tappedAt.addingTimeInterval(-60) : nil
        try await restore(h, course, completed: completed)
        let before = try await everything(h)

        #expect(try await deliver(action, to: h.repository) == .refused, "\(kind)")
        #expect(try await everything(h) == before, "\(kind)")
        let restarted = relaunched(h)
        await restarted.refresh()
        #expect(try await deliver(action, to: restarted) == .refused, "\(kind), after a relaunch")
        await restarted.flush()
        await h.repository.flush()

        #expect(try await everything(h) == before, "\(kind)")
        try await expectForeignUntouched(h, completed: completed)
    }

    @Test(
        "Former member: an action taken in before the restore is known is not sent to the next owner",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func formerMemberTakenInBefore(way: Way, kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [Self.membership(owner: "u-other")] }
        seedProject("Paint", on: h)
        #expect(try await deliver(Action(way: way), to: h.repository) == .done, "It is stored on this device")
        #expect(try await deliver(Action(way: way, task: "milk", id: "other"), to: h.repository) == .done)
        try await settle(h)

        #expect(try await h.task("tape")?.title == "Tape")
        try await expectForeignUntouched(h)
        #expect(h.server.entity("task", "milk")?["completed_at"] != nil, "Unrelated changes are sent")
    }

    @Test(
        "Former member: a restore between two writes of an action stops the rest of it",
        .timeLimit(.minutes(5)), arguments: Way.allCases, [Course.firstAnswer, .afterGap])
    func formerMemberRestoreMeanwhile(way: Way, course: Course) async throws {
        try await expectStopped(
            Action(way: way), account: { try await makeMember(.inMemory) }, restore: { try await restore($0, course) })
    }

    @Test(
        "Former member: a restore while the completion of a series is prepared stops its request",
        .timeLimit(.minutes(5)), arguments: [Course.firstAnswer, .afterGap], StoreKind.allCases)
    func formerMemberRestoreMeanwhileOccurrence(course: Course, kind: StoreKind) async throws {
        for way in [Way.watch, .shortcut] {
            try await expectStopped(
                Action(way: way, task: "bins", isRepeating: true), account: { try await makeMember(kind) },
                restore: { try await restore($0, course) })
        }
    }

    // MARK: - Made on the next owner's task

    @Test(
        "Former member: an action made on the next owner's task reaches it, and a waiting one beside it does not",
        .timeLimit(.minutes(5)), arguments: Way.allCases, Course.allCases)
    func formerMemberFreshCompletion(way: Way, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            try await restore(h, course)
            let repository = relaunched(h)
            let fresh = try await made(Action(way: way, id: "fresh"), on: h, relaunched: repository)
            #expect(fresh.namesake != nil, "\(kind)")
            let sent = h.server.sentOps.count

            #expect(try await deliver(Action(way: way), to: repository) == .refused, "\(kind)")
            #expect(try await h.task("paint")?.isCompleted == false, "\(kind)")
            #expect(try await deliver(fresh, to: repository) == .done, "\(kind)")
            await repository.flush()

            #expect(try await h.task("paint")?.isCompleted == true, "\(kind)")
            #expect(try await h.outbox().isEmpty, "\(kind)")
            let fields = h.server.sentOps.dropFirst(sent).filter { $0.field == "completed_at" }
            #expect(Set(fields.map(\.entityId)) == ["paint", "tape"], "\(kind)")
        }
    }

    @Test(
        "Former member: a completion of the next owner's task can be taken back where it was made",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .widget], StoreKind.allCases)
    func formerMemberFreshReopening(way: Way, kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        try await restore(h, .afterGap)
        let fresh = try await made(Action(way: way, id: "fresh"), on: h)
        #expect(try await deliver(fresh, to: h.repository) == .done)
        var back = Action(way: way, change: .reopen, id: "back", tappedAt: fresh.tappedAt.addingTimeInterval(30))
        if way == .watch { back = try await made(back, on: h) } else { back.namesake = fresh.namesake }
        #expect(back.namesake == fresh.namesake)
        #expect(try await deliver(back, to: h.repository) == .done)
        #expect(try await h.task("paint")?.isCompleted == false)
    }

    @Test(
        "Former member: a completion made on the next owner's series sends one request",
        .timeLimit(.minutes(5)), arguments: Course.allCases, StoreKind.allCases)
    func formerMemberFreshOccurrence(course: Course, kind: StoreKind) async throws {
        for way in [Way.watch, .shortcut] {
            let h = try await makeMember(kind)
            try await restore(h, course)
            let fresh = try await made(Action(way: way, task: "bins", id: "fresh", isRepeating: true), on: h)
            #expect(fresh.namesake != nil, "\(way)")
            #expect(try await deliver(fresh, to: h.repository) == .done, "\(way)")
            #expect(completions(h) == 1, "\(way)")
            #expect(try await h.task("bins")?.due == .allDay(Self.today.adding(days: 7)), "\(way)")
        }
    }

    @Test(
        "Former member: a task of the first owner that is under a new one of the next owner is completed with it",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .widget, .shortcut], StoreKind.allCases)
    func formerMemberSubtask(way: Way, kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        try await restore(h, .afterGap)
        h.server.seed(
            TaskItem(
                id: "hall", title: "Hall", due: .allDay(Self.today), projectID: "reno",
                createdAt: Fixtures.referenceDate), ts: 4)
        h.server.write("paint", "parent_id", .string("hall"), ts: 4)
        try await settle(h)
        let fresh = try await made(Action(way: way, task: "hall", id: "fresh"), on: h)
        #expect(fresh.namesake == nil, "The device never had another task with this ID")
        #expect(try await deliver(fresh, to: h.repository) == .done)
        for id in ["hall", "paint", "tape"] as [TaskID] {
            #expect(try await h.task(id)?.isCompleted == true, "\(id)")
        }
    }

    // MARK: - Whose project it is after another restore

    /// Who has the project after the second restore.
    enum Next: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case sameOwner, third, first
        var testDescription: String { rawValue }
        var owner: String {
            switch self {
            case .sameOwner: "u-other"
            case .third: "u-third"
            case .first: "u-first"
            }
        }
    }

    @Test(
        "Former member: an action outlives a further restore only if the owner stays the same",
        .timeLimit(.minutes(5)), arguments: Way.allCases, Next.allCases)
    func formerMemberFurtherRestore(way: Way, next: Next) async throws {
        for course in [Course.firstAnswer, .afterGap] {
            let h = try await makeMember(.inMemory)
            try await restore(h, .afterGap)
            let fresh = try await made(Action(way: way, id: "fresh"), on: h)
            await h.repository.flush()
            try await restore(h, course, owner: next.owner, generation: 3)

            #expect(try await deliver(Action(way: way), to: h.repository) == .refused, "\(course)")
            let isSame = next == .sameOwner
            #expect(try await deliver(fresh, to: h.repository) == (isSame ? .done : .refused), "\(course)")
            #expect(try await h.task("paint")?.isCompleted == isSame, "\(course)")
            guard !isSame else { continue }
            // It can be made again on what is there now.
            let again = try await made(Action(way: way, id: "again"), on: h)
            #expect(try await deliver(again, to: h.repository) == .done, "\(course)")
        }
    }

    // MARK: - The same project

    @Test(
        "Member: a waiting action reaches the task when the owner is the same after the restore",
        .timeLimit(.minutes(5)), arguments: Way.allCases, Course.allCases)
    func sameOwnerAfterRestore(way: Way, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            try await restore(h, course, owner: "u-first")
            #expect(try await made(Action(way: way), on: h).namesake == nil, "\(kind)")
            #expect(try await deliver(Action(way: way), to: h.repository) == .done, "\(kind)")
            #expect(try await h.task("paint")?.isCompleted == true, "\(kind)")
        }
    }

    @Test(
        "Member: a project that changes its owner without a restore stays the same project",
        .timeLimit(.minutes(5)), arguments: Way.allCases, [false, true])
    func transferWithoutRestore(way: Way, endsAccess: Bool) async throws {
        let h = try await makeMember(.sqlite)
        if endsAccess {
            h.server.update { $0.memberships = [] }
            try await settleWithout(h)
            // The server sends a new member everything again.
            h.server.update { state in
                for var op in state.log {
                    op.seq = Int64(state.log.count + 1)
                    state.log.append(op)
                }
            }
        }
        h.server.update { $0.memberships = [Self.membership(owner: "u-other")] }
        try await settle(h)
        #expect(try await made(Action(way: way), on: h).namesake == nil)
        #expect(try await deliver(Action(way: way), to: h.repository) == .done)
        #expect(try await h.task("paint")?.isCompleted == true)
    }

    @Test(
        "Former member: private tasks, new ones of the next owner and other accounts are not stopped",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func formerMemberOtherTasks(way: Way, kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        try await restore(h, .afterGap)
        h.server.seed(
            TaskItem(
                id: "door", title: "Door", due: .allDay(Self.today), projectID: "reno",
                createdAt: Fixtures.referenceDate), ts: 4)
        try await settle(h)
        for id in ["milk", "door"] as [TaskID] {
            #expect(try await deliver(Action(way: way, task: id, id: CommandID("of-\(id)")), to: h.repository) == .done)
            #expect(try await h.task(id)?.isCompleted == true, "\(id)")
        }
        try await expectForeignUntouched(h)

        let other = try await makeMember(kind)
        #expect(try await made(Action(way: way), on: other).namesake == nil)
        #expect(try await deliver(Action(way: way), to: other.repository) == .done)
    }

    // MARK: - Move to Tomorrow

    @Test(
        "Former member: Move to Tomorrow does not reach the next owner's task that gets the ID before it is written",
        .timeLimit(.minutes(5)), arguments: Moment.allCases, [Course.firstAnswer, .afterGap])
    @MainActor
    func formerMemberMove(moment: Moment, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            try await seedReminder(on: h)
            let takeOver = {
                try await restore(h, course)
                try await seedReminder(on: h)
            }
            let store = HeldStore(h.store)
            let repository = relaunched(h, store: store)
            await repository.refresh()
            let window = Window(repository)
            let review = try await window.ask(try await window.notification())
            var before: Everything?

            let outcome: ReminderMoveOutcome
            switch moment {
            case .asked:
                try await takeOver()
                before = try await everything(h)
                outcome = await window.confirm(review)
                #expect(outcome == .changed, "\(kind)")
            case .confirmed:
                outcome = await window.confirm(review) {
                    try await takeOver()
                    before = try await everything(h)
                }
            case .writing:
                outcome = await window.agree(to: review) { command in
                    await store.hold.arm()
                    let writing = Task { await window.undo.perform(command, action: .scheduled(.tomorrow)) }
                    do {
                        try await store.hold.reached()
                        try await takeOver()
                        before = try await everything(h)
                    } catch {
                        Issue.record(error)
                    }
                    await store.hold.release()
                    return await writing.value
                }
            }

            #expect(outcome != .moved, "\(kind)")
            #expect(window.undo.toast == nil && window.center.removed.isEmpty, "\(kind)")
            #expect(try await everything(h) == before, "\(kind)")
            await window.undo.retry()
            await repository.flush()
            await h.repository.flush()
            #expect(try await everything(h) == before, "\(kind)")
            #expect(try await h.task("paint")?.due == .allDay(Self.today), "\(kind)")
            try await expectForeignUntouched(h)
        }
    }

    @Test(
        "Former member: Move to Tomorrow from a new notification of the next owner's task moves it",
        .timeLimit(.minutes(5)), arguments: [false, true], StoreKind.allCases)
    @MainActor
    func formerMemberFreshMove(isSnoozed: Bool, kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        try await seedReminder(on: h)
        try await restore(h, .afterGap)
        try await seedReminder(on: h)
        let window = Window(relaunched(h))
        var notification = try await window.notification()
        if isSnoozed { notification = try await window.snoozed(notification) }
        #expect(try #require(ReminderNotificationRequest(userInfo: notification)).namesake != nil)
        let fireAt = try #require(try await ring(h)?.fireAt)

        #expect(await window.confirm(try await window.ask(notification)) == .moved)
        await window.repository.flush()

        #expect(try await h.task("paint")?.due == .allDay(Self.tomorrow))
        #expect(try #require(try await ring(h)?.fireAt) > fireAt)
        #expect(try await h.outbox().isEmpty)
    }
}
