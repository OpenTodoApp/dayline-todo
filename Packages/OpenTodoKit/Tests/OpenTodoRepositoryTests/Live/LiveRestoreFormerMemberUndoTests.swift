import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81, with three accounts: `u-first` shares `reno` with this account and with `u-other`. The
/// restored server doesn't have the project. `u-other` sends its copy first and shares it with this
/// account, so the same IDs are another owner's project now. This account keeps nothing aside. The
/// undo history still holds what was done in the first owner's project, and must not write that into
/// the other one.
extension LiveRestoreUndoTests {
    /// How the project comes to this device under its next owner.
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The first answer after the restore lists it already.
        case firstAnswer
        /// Answers without it come first.
        case afterGap
        /// The first owner had ended the access before the restore.
        case accessEndedBefore
        var testDescription: String { rawValue }
    }

    /// Only an owner deletes the project.
    static let memberSteps = Step.allCases.filter { $0 != .deleteProject }

    private func makeMember(_ kind: StoreKind) async throws -> Harness {
        try await makeAccount(kind, owner: "u-first")
    }

    /// The server comes back without `reno`, and then lists it as `owner`'s.
    private func takeOver(
        _ h: Harness, _ course: Course, _ copy: Copy = .same, owner: String = "u-other", isAnother: Bool = true,
        generation: Int = 2
    ) async throws {
        if course == .accessEndedBefore {
            h.server.update { $0.memberships = [] }
            try await settle(h)
        }
        h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        h.server.update { $0.memberships = [] }
        if course != .firstAnswer {
            try await settle(h)
            #expect(try await h.store.read { try $0.project("reno") } == nil)
        }
        try await listAsForeign(copy, on: h, owner: owner, isAnother: isAnother)
    }

    // MARK: - Made in the first owner's project

    @Test(
        "Former member: an older undo or redo writes nothing into the next owner's project",
        .timeLimit(.minutes(5)), arguments: memberSteps, Copy.allCases)
    func formerMemberOldStep(_ step: Step, _ copy: Copy) async throws {
        for course in Course.allCases {
            for direction in Direction.allCases {
                let h = try await makeMember(copy == .same ? .sqlite : .inMemory)
                let id = try await perform(step, direction, in: .shared, on: h)
                try await takeOver(h, course, copy)
                try await expectRefused(id, on: h)
            }
        }
    }

    @Test(
        "Former member: a restore between the undo's start and its write keeps it out of the next owner's project",
        .timeLimit(.minutes(5)),
        arguments: [Step.renameProject, .renameSection, .moveWithin, .editTask, .completeTask, .deleteTask],
        Course.allCases)
    func formerMemberUndoBeforeWrite(_ step: Step, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            let held = HeldStore(h.store)
            let window = h.repository(store: held)
            let paint = try #require(try await h.task("paint"))
            let inside = TaskPlacement(projectID: "reno", sectionID: "walls")
            let id =
                switch step {
                case .renameProject:
                    try await window.perform(StructureCommand(.editProject("reno", name: "New name", color: nil)))
                case .renameSection:
                    try await window.perform(StructureCommand(.renameSection("walls", name: "New name")))
                case .moveWithin:
                    try await window.perform(
                        .move(
                            id: .generate(), taskID: "paint", from: inside,
                            to: TaskPlacement(projectID: "reno", sectionID: "floor")))
                case .completeTask: try await window.perform(.complete(paint, at: h.clock.now))
                case .deleteTask: try await window.perform(.delete(id: .generate(), task: paint))
                default:
                    try await window.perform(
                        .update(
                            id: .generate(), taskID: "paint",
                            changes: TaskChanges(title: .init(old: paint.title, new: "New title"))))
                }
            try await settle(h)
            await held.hold.arm()
            let undoing = Task { try await window.undo(id) }
            try await held.hold.reached()
            try await takeOver(h, course)
            let before = try await Everything(h)
            await held.hold.release()

            await #expect(throws: CommandError.alreadyUndone(id), "\(kind)") { try await undoing.value }
            #expect(try await Everything(h) == before, "\(kind)")
            await window.flush()
            #expect(h.server.sentOps.count == before.sent, "\(kind)")
        }
    }

    // MARK: - Made in the next owner's project

    @Test(
        "Former member: a step made in the next owner's project is undone and repeated, and an older one is not",
        .timeLimit(.minutes(5)),
        arguments: [
            Step.renameProject, .renameSection, .moveSection, .deleteSection, .deleteLabel, .moveWithin, .editTask,
            .completeTask, .deleteTask, .completeOccurrence, .skipOccurrence, .dayOrder,
        ], Course.allCases)
    func formerMemberNewStep(_ step: Step, _ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let old = try await Step.editTask.perform(in: .shared, on: h)
        try await takeOver(h, course)
        let before = try await rows(of: .shared, on: h)
        let id = try await step.perform(in: .shared, on: h)
        let after = try await rows(of: .shared, on: h)

        let undone = try await h.repository.undo(id)
        try await settle(h)
        #expect(try await rows(of: .shared, on: h) == before)
        _ = try await h.repository.undo(undone)
        try await settle(h)
        if step != .deleteTask, step != .deleteSection, step != .deleteLabel {
            #expect(try await rows(of: .shared, on: h) == after)
        }
        try await expectRefused(old, on: h)
    }

    /// What `step` changes.
    private func value(of step: Step, on h: Harness) async throws -> String? {
        switch step {
        case .renameProject: try await h.store.read { try $0.project("reno") }?.name
        case .renameSection: try await h.store.read { try $0.section("walls") }?.name
        case .moveWithin: try await h.task("paint")?.sectionID?.rawValue
        case .editTask: try await h.task("paint")?.title
        case .completeTask: String(try await h.task("paint")?.isCompleted == true)
        case .deleteTask: String(try await h.task("paint")?.isDeleted != false)
        default: nil
        }
    }

    /// Undoes `step` of the project that is still the same, back to `earlier`.
    private func expectUndone(_ id: CommandID, _ step: Step, to earlier: String?, on h: Harness) async throws {
        #expect(earlier != nil)
        let sent = h.server.sentOps.count
        do {
            _ = try await h.repository.undo(id)
            try await settle(h)
            #expect(h.server.sentOps.count > sent, "\(step)")
        } catch CommandError.taskAlreadyExists where step == .deleteTask {
            // The backup is from before the deletion.
        }
        #expect(try await value(of: step, on: h) == earlier, "\(step)")
    }

    /// Who has the project after a further restore.
    enum Later: String, CaseIterable, Sendable, CustomTestStringConvertible {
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
        "Former member: a step in the next owner's project outlives a further restore only if the owner stays",
        .timeLimit(.minutes(5)), arguments: [Step.renameSection, .editTask, .completeTask, .deleteTask],
        Later.allCases)
    func formerMemberFurtherRestore(_ step: Step, _ later: Later) async throws {
        for course in [Course.firstAnswer, .afterGap] {
            let h = try await makeMember(.sqlite)
            try await takeOver(h, .afterGap)
            let earlier = try await value(of: step, on: h)
            let id = try await step.perform(in: .shared, on: h)
            try await takeOver(h, course, owner: later.owner, isAnother: later != .sameOwner, generation: 3)
            if later == .sameOwner {
                try await expectUndone(id, step, to: earlier, on: h)
            } else {
                try await expectRefused(id, on: h)
            }
        }
    }

    // MARK: - The same project

    @Test(
        "Member: under the same owner, or given away without a restore, a step is undone as ever",
        .timeLimit(.minutes(5)),
        arguments: [Step.renameProject, .renameSection, .moveWithin, .editTask, .completeTask, .deleteTask],
        [Course.firstAnswer, .afterGap, nil])
    func sameProject(_ step: Step, _ restored: Course?) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            let earlier = try await value(of: step, on: h)
            let id = try await step.perform(in: .shared, on: h)
            if let restored {
                try await takeOver(h, restored, owner: "u-first", isAnother: false)
            } else {
                h.server.update { $0.memberships = [Self.membership(owner: "u-other")] }
                try await settle(h)
            }
            try await expectUndone(id, step, to: earlier, on: h)
        }
    }

    @Test(
        "Former member: steps about private items and in another account are undone as ever",
        .timeLimit(.minutes(5)), arguments: Step.allCases, [Course.firstAnswer, .afterGap])
    func formerMemberIndependentSteps(_ step: Step, _ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let refused = try await Step.editTask.perform(in: .shared, on: h)
        let before = try await rows(of: .own, on: h)
        let id = try await step.perform(in: .own, on: h)
        let other = try await makeMember(.sqlite)
        let others = try await Step.editTask.perform(in: .shared, on: other)
        try await takeOver(h, course)

        try await expectRefused(refused, on: h)
        _ = try await h.repository.undo(id)
        try await settle(h)
        #expect(try await rows(of: .own, on: h) == before)
        _ = try await other.repository.undo(others)
        #expect(try await other.task("paint")?.title == "Task paint")
    }
}

// MARK: - Names and Retry

/// The same three accounts: what the windows take off Undo and Redo, and a change that was never
/// stored and is tried again.
extension LiveUndoReachTests {
    /// How the project comes to this device under its next owner.
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case firstAnswer, afterGap
        var testDescription: String { rawValue }
    }

    /// The server comes back without `reno`, and then lists it as `owner`'s with the same IDs.
    private func takeOver(
        _ h: Harness, _ course: Course, owner: String = "u-other", isAnother: Bool = true, generation: Int = 2
    ) async throws {
        h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        h.server.update { $0.memberships = [] }
        if course == .afterGap {
            try await settle(h)
            #expect(try await h.task("paint") == nil)
        }
        try await shareTheirs(h, owner: owner, isAnother: isAnother)
    }

    @Test(
        "Former member: only the steps made in the next owner's project are in reach",
        arguments: StoreKind.allCases, Course.allCases)
    func formerMemberReach(kind: StoreKind, course: Course) async throws {
        let h = try await makeAccount(kind, owner: "u-first")
        let steps = try await makeSteps(on: h)
        #expect(try await h.repository.undosOutOfReach(among: steps.all) == [])
        try await takeOver(h, course)

        let new = try await rename("paint", from: "Their paint", to: "Our paint", on: h)
        #expect(try await h.repository.undosOutOfReach(among: steps.all.union([new])) == steps.shared)

        try await takeOver(h, course, isAnother: false, generation: 3)
        #expect(try await h.repository.undosOutOfReach(among: steps.all.union([new])) == steps.shared)
        try await takeOver(h, course, owner: "u-third", generation: 4)
        #expect(try await h.repository.undosOutOfReach(among: steps.all.union([new])) == steps.shared.union([new]))
    }

    /// What the next owner has, and nothing of the change.
    private func expectUntouched(_ h: Harness, _ theirs: [TaskItem], _ undo: UndoCoordinator) async throws {
        #expect(theirs.map(\.title) == ["Their paint"])
        #expect(try await h.store.projectSnapshot("reno") == theirs)
        #expect(try await h.task("milk")?.isDeleted == false)
        #expect(try await h.outbox().isEmpty, "Nothing is sent to the other project")
        #expect(await undo.failure == nil)
        #expect(await undo.latestUndo == nil)
    }

    @MainActor
    @Test(
        "Former member: a restore between Retry's question and its write keeps the change out",
        arguments: Change.allCases, Course.allCases)
    func formerMemberRestoreDuringRetry(change: Change, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind, owner: "u-first")
            let command = try await change.command(on: h)
            var theirs: [TaskItem] = []
            let undo = try await retry(command, decisions: change.decisions, on: h) {
                try await takeOver(h, course)
                theirs = try await h.store.projectSnapshot("reno")
            }
            try await expectUntouched(h, theirs, undo)
        }
    }

    /// A window whose write of `command` failed.
    @MainActor
    private func failing(
        _ command: Command, decisions: Int, on store: HeldStore, _ h: Harness
    ) async throws -> UndoCoordinator {
        let undo = UndoCoordinator(repository: h.repository(store: store), toastDuration: .seconds(60))
        await fail(command, decisions: decisions, on: store, in: undo)
        return undo
    }

    @MainActor
    private func fail(_ command: Command, decisions: Int, on store: HeldStore, in undo: UndoCoordinator) async {
        await store.hold.arm(skipping: decisions)
        let first = Task { await undo.perform(command, action: .retitled) }
        do { try await store.hold.reached() } catch { Issue.record(error) }
        await store.hold.release(failing: AppError.offline)
        #expect(await !first.value)
        #expect(undo.failure?.canRetry == true)
    }

    @MainActor
    @Test(
        "Former member: Retry of a change from before the restore writes nothing to the next owner's project",
        arguments: Change.allCases, Course.allCases)
    func formerMemberRetryAfterwards(change: Change, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind, owner: "u-first")
            let undo = try await failing(
                try await change.command(on: h), decisions: change.decisions, on: HeldStore(h.store), h)
            try await takeOver(h, course)
            let theirs = try await h.store.projectSnapshot("reno")
            await undo.retry()
            try await expectUntouched(h, theirs, undo)
        }
    }

    /// Waits until the window heard of the restore.
    @MainActor
    private func follow(_ undo: UndoCoordinator, on h: Harness) async throws {
        let now = try await h.repository.restoreMark()
        while undo.restoreMark != now { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Taps Retry, whose write fails like the first one.
    @MainActor
    private func failAgain(
        _ undo: UndoCoordinator, decisions: Int, on store: HeldStore, meanwhile: () async throws -> Void = {}
    ) async throws {
        await store.hold.arm(skipping: decisions)
        let retry = Task { await undo.retry() }
        try await store.hold.reached()
        try await meanwhile()
        await store.hold.release(failing: AppError.offline)
        await retry.value
    }

    @MainActor
    @Test(
        "Former member: Retry of a change made in the next owner's project is stored, also after it failed again",
        .timeLimit(.minutes(2)), arguments: Change.allCases, Course.allCases)
    func formerMemberNewRetry(change: Change, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind, owner: "u-first")
            let store = HeldStore(h.store)
            let undo = UndoCoordinator(repository: h.repository(store: store), toastDuration: .seconds(60))
            let following = Task { await undo.followReach() }
            defer { following.cancel() }
            try await takeOver(h, course)
            try await follow(undo, on: h)

            await fail(try await change.command(on: h), decisions: change.decisions, on: store, in: undo)
            // With an older one Retry would drop the change before its write.
            let now = try await h.repository.restoreMark()
            try #require(undo.failure?.mark == now)
            try await failAgain(undo, decisions: change.decisions, on: store)
            #expect(undo.failure?.canRetry == true)
            #expect(try await h.outbox().isEmpty)
            await undo.retry()
            #expect(undo.failure == nil)
            #expect(undo.latestUndo?.action == .retitled)
            #expect(try await !h.outbox().isEmpty)
        }
    }

    @MainActor
    @Test(
        "Former member: a change that fails once more after the restore is still the earlier one",
        .timeLimit(.minutes(2)), arguments: Change.allCases, Course.allCases)
    func formerMemberFailedAgain(change: Change, course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind, owner: "u-first")
            let store = HeldStore(h.store)
            let undo = UndoCoordinator(repository: h.repository(store: store), toastDuration: .seconds(60))
            let following = Task { await undo.followReach() }
            defer { following.cancel() }
            try await follow(undo, on: h)
            await fail(try await change.command(on: h), decisions: change.decisions, on: store, in: undo)
            var theirs: [TaskItem] = []
            try await failAgain(undo, decisions: change.decisions, on: store) {
                try await takeOver(h, course)
                try await follow(undo, on: h)
                theirs = try await h.store.projectSnapshot("reno")
            }
            await undo.retry()
            try await expectUntouched(h, theirs, undo)
        }
    }

    @Test(
        "Former member: an occurrence tried again is not sent for the next owner's series",
        arguments: Course.allCases)
    func formerMemberOccurrence(course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind, owner: "u-first")
            let today = CalendarDay(year: 2026, month: 3, day: 11)
            func seedSeries() {
                h.server.seedSeries(
                    TaskItem(
                        id: "bins", title: "Series", due: .allDay(today), projectID: "reno",
                        createdAt: Fixtures.referenceDate),
                    next: [today.adding(days: 7), today.adding(days: 14)], ts: 2)
            }
            seedSeries()
            try await settle(h)
            let old = try await h.repository.restoreMark()
            let shown = try #require(try await h.task("bins"))
            let bins = try #require(OccurrenceAction.skip(shown, at: h.clock.now))
            h.server.restoreEmptyBackup(generation: "generation-2")
            h.server.update { $0.memberships = [] }
            if course == .afterGap { try await settle(h) }
            seedSeries()
            try await shareTheirs(h, owner: "u-other")

            #expect(try await h.repository.actOnOccurrenceUnlessKeptAway(bins, since: old) == nil, "\(kind)")
            await h.repository.refresh()
            #expect(try await h.task("bins")?.due?.date == today, "\(kind)")
            // One made in the next owner's project goes on.
            let new = try await h.repository.restoreMark()
            let theirs = try #require(try await h.task("bins"))
            let next = try #require(OccurrenceAction.skip(theirs, at: h.clock.now))
            #expect(try await h.repository.actOnOccurrenceUnlessKeptAway(next, since: new) == next.id, "\(kind)")
        }
    }
}
