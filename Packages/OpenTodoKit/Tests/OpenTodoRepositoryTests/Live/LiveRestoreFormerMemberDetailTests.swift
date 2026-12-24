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
/// account: the same IDs and values are another owner's project now, for good. This account was only
/// ever a member, so nothing is kept aside.
extension LiveRestoreOpenDetailTests {
    /// How the project comes to this device under its next owner.
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The first answer after the restore lists it already.
        case firstAnswer
        /// An answer without it comes first.
        case afterGap
        var testDescription: String { rawValue }
    }

    /// The account is a member of `u-first`'s project.
    private static func makeMember(_ kind: StoreKind) async throws -> Harness {
        try await makeAccount(kind, owner: "u-first")
    }

    /// The server comes back from a backup without `reno`.
    /// - Parameter repository: the one that syncs, for an encrypted session.
    private static func loseProject(
        _ h: Harness, generation: Int = 2, hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        h.server.update { $0.memberships = [] }
        try await settle(h, repository)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.task("milk") != nil)
    }

    /// The server lists `reno` as `owner`'s, with the values it had.
    private static func list(_ h: Harness, owner: String, hearing repository: LiveRepository? = nil) async throws {
        name(h, owner: owner)
        try await settle(h, repository)
        #expect(try await h.task("paint")?.title == "Paint")
    }

    /// ``list(_:owner:)`` without a sync.
    /// - Parameter owner: `nil` for a listing that doesn't name one.
    private static func name(_ h: Harness, owner: String?) {
        guard case var .object(entry) = membership(owner: owner ?? "") else { return }
        if owner == nil { entry["ownerId"] = nil }
        h.server.update { [entry] in $0.memberships = [.object(entry)] }
        writeReno(h)
    }

    private static func takeOver(
        _ h: Harness, _ course: Course, owner: String = "u-other", generation: Int = 2,
        hearing repository: LiveRepository? = nil
    ) async throws {
        if course == .afterGap {
            try await loseProject(h, generation: generation, hearing: repository)
        } else {
            h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        }
        try await list(h, owner: owner, hearing: repository)
    }

    /// Lets the write go on that `held` has stopped, and stops the next one.
    private static func passOneWrite(_ held: HeldStore) async throws {
        await held.hold.arm()
        await held.hold.release()
        try await held.hold.reached()
    }

    /// As after a relaunch of the app.
    private static func relaunched(_ h: Harness, _ store: (any LocalStore)? = nil) async -> LiveRepository {
        let repository = h.repository(store: store ?? h.store)
        await repository.refresh()
        return repository
    }

    /// Nobody got what was typed.
    private func expectNotSent(_ h: Harness, _ text: String?) {
        guard let text else { return }
        #expect(!h.server.sentOps.contains { String(describing: $0).contains(text) })
    }

    // MARK: - From the first owner's task into the next one's

    @Test(
        "Former member: a change is kept out of the next owner's task that gets the ID right before the write",
        arguments: Edit.allCases, Course.allCases)
    func memberBeforeWrite(_ edit: Edit, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held))
            defer { window.close() }
            var before = try await Written(h)

            try await perform(edit, in: window, on: held) {
                try await Self.takeOver(h, course)
                before = try await Written(h)
            }

            #expect(try await Written(h) == before, "\(kind)")
            expectNothingOffered(window)
            if edit == .suggestions { #expect(window.suggestions?.problem == .taskGone) }
            await h.repository.flush()
            #expect(h.server.sentOps.count == before.sent, "\(kind)")
            expectNotSent(h, edit.text)

            // The same screen goes on with the task that has the ID now.
            try await window.showsStored()
            await window.detail.setPriority(2)
            #expect(try await h.task("paint")?.priority == 2, "\(kind)")
        }
    }

    @Test(
        "Former member: a detail that has not heard of the restore changes nothing of the next owner's",
        arguments: Edit.allCases, Course.allCases)
    func memberCovered(_ edit: Edit, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let window = try await Window(h.repository)
            defer { window.close() }
            if edit == .suggestions { try await window.suggest() }
            await window.cover()
            try await Self.takeOver(h, course)
            let before = try await Written(h)

            await edit.perform(in: window)

            #expect(try await Written(h) == before, "\(kind)")
            expectNothingOffered(window)
            if let text = edit.text { #expect(window.isOnDevice(text), "\(kind)") }
            await h.repository.flush()
            expectNotSent(h, edit.text)
        }
    }

    @Test(
        "Former member: what is changed while the project is gone does not wait for the next owner",
        arguments: Edit.allCases)
    func memberInTheGap(_ edit: Edit) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let window = try await Window(h.repository)
            defer { window.close() }
            if edit == .suggestions { try await window.suggest() }
            await window.cover()
            try await Self.loseProject(h)
            let gone = try await Written(h)

            await edit.perform(in: window)
            #expect(try await Written(h) == gone, "\(kind)")

            try await Self.list(h, owner: "u-other")
            let before = try await Written(h)
            await window.undo.retry()
            #expect(try await Written(h) == before, "\(kind)")
            #expect(before.tasks.first { $0.id == "paint" }?.priority == TaskItem.defaultPriority)
            #expect(before.comments.map(\.id) == ["remark"], "\(kind)")
            expectNotSent(h, edit.text)
        }
    }

    @Test(
        "Former member: Retry of a change does not reach the next owner's task that gets the ID right before the write",
        arguments: [Edit.title, .notes, .priority, .subtask, .comment], Course.allCases)
    func memberRetry(_ edit: Edit, _ course: Course) async throws {
        for (kind, isLate) in [(StoreKind.inMemory, true), (.sqlite, true), (.sqlite, false)] {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held))
            defer { window.close() }
            await held.hold.arm()
            let editing = Task { await edit.perform(in: window) }
            try await held.hold.reached()
            await held.hold.release(failing: AppError.offline)
            await editing.value
            try #require(window.undo.failure?.canRetry == true)

            var before: Written
            if isLate {
                await held.hold.arm()
                let retrying = Task { await window.undo.retry() }
                try await held.hold.reached()
                try await Self.takeOver(h, course)
                before = try await Written(h)
                await held.hold.release()
                await retrying.value
            } else {
                try await Self.takeOver(h, course)
                before = try await Written(h)
                await window.undo.retry()
            }

            #expect(try await Written(h) == before, "\(kind), \(isLate)")
            expectNothingOffered(window)
            await h.repository.flush()
            expectNotSent(h, edit.text)
        }
    }

    @Test(
        "Former member: a skip is not sent for the next owner's series, and one made on it is",
        arguments: Course.allCases)
    func memberOccurrence(_ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let window = try await Window(h.repository, "bins")
            defer { window.close() }
            await window.cover()
            try await Self.takeOver(h, course)
            let before = try await Written(h)

            await window.detail.skipOccurrence()
            await window.detail.toggleCompletion()
            await h.repository.refresh()
            #expect(try await Written(h) == before, "\(kind)")
            expectNothingOffered(window)

            let second = try await Window(h.repository, "bins")
            defer { second.close() }
            await second.detail.skipOccurrence()
            #expect(second.undo.failure == nil, "\(kind)")
            #expect(try await h.task("bins")?.due == .allDay(Self.today.adding(days: 7)), "\(kind)")
        }
    }

    /// Retry asks the server first what became of the lost request. That sync brings the restore.
    @Test(
        "Former member: Retry of a lost skip or completion ends without a word at the next owner's series",
        arguments: [false, true], StoreKind.allCases)
    func memberOccurrenceRetry(_ isSkip: Bool, _ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        let window = try await Window(h.repository, "bins")
        defer { window.close() }
        await window.cover()
        h.server.update { $0.loseNextOccurrenceRequest = true }
        if isSkip { await window.detail.skipOccurrence() } else { await window.detail.toggleCompletion() }
        try #require(window.undo.failure?.canRetry == true)
        h.server.restoreEmptyBackup(generation: "generation-2")
        Self.name(h, owner: "u-other")
        h.server.update { $0.network = .up }
        let asked = h.server.requests.filter { $0.contains("/occurrences/") }.count

        await window.undo.retry()

        #expect(try await h.repository.withheldKeys(of: "bins").isEmpty == false, "The restore is here")
        expectNothingOffered(window)
        #expect(h.server.requests.filter { $0.contains("/occurrences/") }.count == asked)
        try await Self.settle(h)
        #expect(try await h.task("bins")?.due == .allDay(Self.today))
        #expect(try await h.task("bins")?.isCompleted == false)
    }

    // MARK: - The open screen

    @Test(
        "Former member: the open detail goes on with the next owner's task, without the text typed before",
        arguments: Course.allCases, StoreKind.allCases)
    func memberHears(_ course: Course, _ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        let window = try await Window(h.repository)
        defer { window.close() }
        window.detail.titleDraft = "Paint the hall"
        window.detail.notesDraft = "Three coats"
        window.detail.subtaskDraft = "Buy a brush"
        window.comments.draft = "Who has the key?"
        #expect(window.drafts.recordAll())

        try await Self.takeOver(h, course)
        try await window.showsStored()

        #expect(window.detail.withheldKeys?.isEmpty == false)
        #expect(window.detail.titleDraft == "Paint")
        #expect(window.detail.notesDraft == "Two coats")
        #expect(window.detail.noteConflict == nil)
        #expect(window.detail.subtaskDraft.isEmpty)
        #expect(window.comments.draft.isEmpty)
        #expect(await window.drafts.saveAll(addsSubtasks: true))
        #expect(try await h.outbox().isEmpty)

        // Text typed now is this task's, also after a relaunch and another sync.
        await window.detail.setPriority(2)
        window.comments.draft = "Hello"
        #expect(await window.comments.send())
        window.detail.subtaskDraft = "Ask for samples"
        #expect(window.drafts.recordAll())
        try await Self.settle(h)
        #expect(h.server.entity("task", "paint")?["priority"] == .number(2))
        #expect(try await h.store.commentsSnapshot(of: "paint").map(\.body).sorted() == ["Hello", "Use the old brush"])
        #expect(window.detail.subtaskDraft == "Ask for samples")
        #expect(await window.detail.commitSubtask())
        try await Self.settle(h)
        for text in Edit.allCases.compactMap(\.text) { expectNotSent(h, text) }
    }

    /// Nothing is removed then, and no value changes: only the marks say that it may be another project.
    /// The screen has already heard of the restore when they are written, and hears of them at once.
    @Test("Former member: the open detail also goes on when the listing names no owner", arguments: StoreKind.allCases)
    func memberUnknownOwner(_ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        let held = HeldStore(h.store)
        let repository = h.repository(store: held)
        let window = try await Window(repository)
        defer { window.close() }
        window.detail.titleDraft = "Paint the hall"
        window.comments.draft = "Who has the key?"
        #expect(window.drafts.recordAll())
        h.server.restoreEmptyBackup(generation: "generation-2")
        Self.name(h, owner: nil)
        await held.hold.arm()
        let syncing = Task { await repository.refresh() }
        try await held.hold.reached()
        while try await h.store.read({ try $0.syncCheckpoint().generation }) != "generation-2" {
            try await Self.passOneWrite(held)
        }
        #expect(await Self.eventually { window.detail.shownTask.generation == "generation-2" })
        #expect(window.detail.withheldKeys == [])
        while try await h.repository.withheldKeys(of: "paint").isEmpty { try await Self.passOneWrite(held) }
        // The write after the marks is held, so nothing else has changed.
        try await window.showsStored()
        await held.hold.release()
        await syncing.value
        try await window.showsStored()

        #expect(window.detail.withheldKeys?.isEmpty == false)
        #expect(window.detail.titleDraft == "Paint")
        #expect(window.comments.draft.isEmpty)
        // Nobody can tell that it is another task: the text is not deleted.
        for text in ["Paint the hall", "Who has the key?"] { #expect(window.isOnDevice(text)) }
        await window.detail.setPriority(2)
        #expect(try await h.task("paint")?.priority == 2)
        #expect(try await h.task("paint")?.title == "Paint")
    }

    // MARK: - On the next owner's task

    @Test(
        "Former member: every change made on the next owner's task is stored, also after a relaunch and by Retry",
        arguments: Edit.allCases, Course.allCases)
    func memberFresh(_ edit: Edit, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            try await Self.takeOver(h, course)
            let held = HeldStore(h.store)
            let window = try await Window(await Self.relaunched(h, held))
            defer { window.close() }
            let before = try await Written(h)
            if edit == .suggestions { try await window.suggest() }

            // These two are tried again where they were made.
            if edit != .suggestions, edit != .addToNote {
                await held.hold.arm(skipping: edit.decisions)
                let editing = Task { await edit.perform(in: window) }
                try await held.hold.reached()
                await held.hold.release(failing: AppError.offline)
                await editing.value
                try #require(window.undo.failure?.canRetry == true, "\(kind)")
                #expect(try await Written(h) == before, "\(kind)")
                await window.undo.retry()
            } else {
                await edit.perform(in: window)
            }

            #expect(window.undo.failure == nil, "\(kind)")
            #expect(try await Written(h) != before, "\(kind)")
            #expect((window.undo.latestUndo == nil) == (edit == .addToNote), "Only Add to Note has no Undo")
            let sent = h.server.sentOps.count
            await h.repository.flush()
            #expect(h.server.sentOps.count > sent, "\(kind)")
            #expect(try await h.outbox().isEmpty, "\(kind)")
            if edit == .subtask {
                let subtasks = try await h.store.subtasksSnapshot(of: "paint")
                #expect(subtasks.map(\.title).sorted() == ["Buy a brush", "Prime"])
                #expect(await Self.eventually { window.drafts.unsavedEditCount == 0 })
            }
        }
    }

    /// The device never had `hall` before, so it has no mark. The task below it has one.
    @Test(
        "Former member: a new task of the next owner is changed with an earlier one below it",
        arguments: StoreKind.allCases)
    func memberEarlierBelowNew(_ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        try await Self.takeOver(h, .afterGap)
        h.server.seed(TaskItem(id: "hall", title: "Hall", projectID: "reno", createdAt: Self.created), ts: 4)
        h.server.write("paint", "parent_id", .string("hall"), ts: 4)
        try await Self.settle(h)
        let window = try await Window(h.repository, "hall")
        defer { window.close() }
        #expect(window.detail.withheldKeys == [])
        let paint = try #require(window.detail.subtasks.first)
        await window.detail.toggleSubtask(paint)
        #expect(try await h.task("paint")?.isCompleted == true)
        #expect(window.undo.failure == nil)
        await window.detail.toggleSubtask(try #require(try await h.task("paint")))
        #expect(try await h.task("paint")?.isCompleted == false)
        await window.detail.toggleCompletion()
        for id in ["hall", "paint", "prime"] as [TaskID] {
            #expect(try await h.task(id)?.isCompleted == true, "\(id)")
        }
    }

    /// `milk` is the account's own, and stays the same task. Its subtask is moved into the shared project
    /// on another device, where it isn't one of `milk` any more, and gets the next owner there.
    @Test(
        "Former member: a subtask that went into the restored project is compared by itself",
        arguments: Course.allCases, StoreKind.allCases)
    func memberSubtaskElsewhere(_ course: Course, _ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        h.server.seed(TaskItem(id: "pack", title: "Pack", parentID: "milk", createdAt: Self.created), ts: 3)
        try await Self.settle(h)
        let window = try await Window(h.repository, "milk")
        defer { window.close() }
        try #require(window.detail.subtasks.map(\.id) == ["pack"])
        await window.cover()
        h.server.write("pack", "project_id", .string("reno"), ts: 4)
        try await Self.settle(h)
        #expect(try await h.task("pack")?.projectID == "reno")
        try await Self.takeOver(h, course)
        let theirs = TaskItem(id: "pack", title: "Pack", projectID: "reno", parentID: "milk", createdAt: Self.created)
        h.server.seed(theirs, ts: 3)
        try await Self.settle(h)
        try #require(try await h.task("pack")?.projectID == "reno")

        await Edit.completeSubtask.perform(in: window)
        #expect(try await h.task("pack")?.isCompleted == false)
        expectNothingOffered(window)
        // The task itself is not stopped.
        await window.detail.setPriority(1)
        #expect(try await h.task("milk")?.priority == 1)
    }

    // MARK: - Into the next owner's project

    /// Moves the open `milk` into `reno`, and does `meanwhile` right before the write that comes after
    /// `decisions` others.
    private func moveMilk(
        in window: Window, on held: HeldStore, decisions: Int, meanwhile: () async throws -> Void
    ) async throws {
        await held.hold.arm(skipping: decisions)
        let moving = Task { await window.detail.moveToProject("reno") }
        try await held.hold.reached()
        try await meanwhile()
        await held.hold.release()
        await moving.value
    }

    /// The same, with a write that fails. Retry is on offer then.
    private func failToMoveMilk(in window: Window, on held: HeldStore) async throws {
        await held.hold.arm(skipping: 1)
        let moving = Task { await window.detail.moveToProject("reno") }
        try await held.hold.reached()
        await held.hold.release(failing: AppError.offline)
        await moving.value
        try #require(window.undo.failure?.canRetry == true)
    }

    /// Nothing changed since `before`, nothing is offered and nothing goes to the server.
    private func expectNotMoved(
        _ h: Harness, since before: Written, _ window: Window, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(try await Written(h) == before, sourceLocation: sourceLocation)
        #expect(try await h.task("milk")?.projectID == nil, sourceLocation: sourceLocation)
        expectNothingOffered(window, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, sourceLocation: sourceLocation)
    }

    /// The user chooses `reno` once more, on a screen that knows whose it is now.
    private func expectMovesWhenChosenAgain(
        _ h: Harness, _ window: Window, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let now = try await h.repository.openedTask("milk").mark
        #expect(await Self.eventually { window.detail.shownTask.mark == now }, sourceLocation: sourceLocation)
        await window.detail.moveToProject("reno")
        #expect(window.undo.failure == nil, sourceLocation: sourceLocation)
        try await expectMoved(h, sourceLocation: sourceLocation)
    }

    /// One copy of `milk` is in `reno`, here and on the server.
    private func expectMoved(_ h: Harness, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await Self.settle(h)
        let copies = try await h.store.projectSnapshot("reno").filter { $0.title == "Milk" }
        #expect(copies.count == 1, sourceLocation: sourceLocation)
        let id = try #require(copies.first?.id, sourceLocation: sourceLocation)
        #expect(h.server.entity("task", id.rawValue)?["project_id"] == .string("reno"), sourceLocation: sourceLocation)
        #expect(try await h.task("milk")?.isDeleted != false, sourceLocation: sourceLocation)
    }

    @Test(
        "Former member: a task isn't moved into the chosen project that gets another owner right before the write",
        arguments: Course.allCases, StoreKind.allCases)
    func memberMoveInto(_ course: Course, _ kind: StoreKind) async throws {
        // Before the repository looks whether the move crosses sharing scopes, and before it writes.
        for decisions in 0...1 {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }
            var before = try await Written(h)
            try await moveMilk(in: window, on: held, decisions: decisions) {
                try await Self.takeOver(h, course)
                before = try await Written(h)
            }
            try await expectNotMoved(h, since: before, window)
            try await expectMovesWhenChosenAgain(h, window)
        }
    }

    @Test(
        "Former member: a move isn't written while the chosen project is gone, nor sent to its next owner",
        arguments: StoreKind.allCases)
    func memberMoveInTheGap(_ kind: StoreKind) async throws {
        for decisions in 0...1 {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }
            var gone = try await Written(h)
            try await moveMilk(in: window, on: held, decisions: decisions) {
                try await Self.loseProject(h)
                gone = try await Written(h)
            }
            #expect(try await Written(h) == gone, "\(decisions)")
            // The user is told, without Retry.
            #expect(window.undo.failure?.reason == .conflict, "\(decisions)")
            #expect(window.undo.failure?.canRetry == false, "\(decisions)")

            try await Self.list(h, owner: "u-other")
            let before = try await Written(h)
            await window.undo.retry()
            #expect(try await Written(h) == before, "\(decisions)")
            window.undo.dismissFailure()
            try await expectNotMoved(h, since: before, window)
            try await expectMovesWhenChosenAgain(h, window)
        }
    }

    @Test(
        "A move from a list isn't written either while its project is gone, somebody else's or the account's own",
        arguments: ["u-first", "u-me"], StoreKind.allCases)
    func listMoveInTheGap(owner: String, _ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind, owner: owner)
        func move() async throws {
            let milk = try #require(try await h.task("milk"))
            let move = try #require(Command.move(milk, toProject: "reno"))
            try await h.repository.perform(move)
        }
        if owner == "u-me" {
            try await Self.restoreServer(h, .nothing)
        } else {
            try await Self.loseProject(h)
        }
        let gone = try await Written(h)
        await #expect(throws: StructureError.cannotMoveTask) { try await move() }
        #expect(try await Written(h) == gone)

        try await Self.list(h, owner: "u-other")
        #expect(h.server.entity("task", "milk")?["project_id"] == .null)
        #expect(try await h.task("milk")?.projectID == nil)
        try await move()
        try await expectMoved(h)
    }

    @Test(
        "Former member: Retry doesn't move the task into the project that has another owner since the choice",
        arguments: Course.allCases, StoreKind.allCases)
    func memberMoveRetry(_ course: Course, _ kind: StoreKind) async throws {
        for isLate in [false, true] {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }
            try await failToMoveMilk(in: window, on: held)

            var before: Written
            if isLate {
                await held.hold.arm(skipping: 1)
                let retrying = Task { await window.undo.retry() }
                try await held.hold.reached()
                try await Self.takeOver(h, course)
                before = try await Written(h)
                await held.hold.release()
                await retrying.value
            } else {
                try await Self.takeOver(h, course)
                before = try await Written(h)
                await window.undo.retry()
            }
            try await expectNotMoved(h, since: before, window)
            try await expectMovesWhenChosenAgain(h, window)
        }
    }

    @Test(
        "Former member: a screen that hasn't heard of the next owner doesn't move its task there",
        arguments: Course.allCases, StoreKind.allCases)
    func memberMoveCovered(_ course: Course, _ kind: StoreKind) async throws {
        let h = try await Self.makeMember(kind)
        let covered = try await Window(h.repository, "milk")
        let window = try await Window(h.repository, "milk")
        defer {
            covered.close()
            window.close()
        }
        await covered.cover()
        try await Self.takeOver(h, course)
        let before = try await Written(h)
        await covered.detail.moveToProject("reno")
        try await expectNotMoved(h, since: before, covered)
        try await expectMovesWhenChosenAgain(h, window)
    }

    @Test(
        "Member: a task is moved, also by Retry, when the chosen project has the same owner after the restore",
        arguments: Course.allCases, [false, true])
    func memberMoveSameOwner(_ course: Course, isRetry: Bool) async throws {
        // Of the first owner, or of the next one after the project was taken over.
        for (kind, owner) in [(StoreKind.inMemory, "u-first"), (.sqlite, "u-first"), (.sqlite, "u-other")] {
            let h = try await Self.makeMember(kind)
            if owner != "u-first" { try await Self.takeOver(h, .afterGap, owner: owner) }
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }
            if isRetry {
                try await failToMoveMilk(in: window, on: held)
                try await Self.takeOver(h, course, owner: owner, generation: 3)
                await window.undo.retry()
            } else {
                try await moveMilk(in: window, on: held, decisions: 1) {
                    try await Self.takeOver(h, course, owner: owner, generation: 3)
                }
            }
            #expect(window.undo.failure == nil, "\(kind), \(owner)")
            #expect(window.undo.latestUndo != nil, "\(kind), \(owner)")
            try await expectMoved(h)
        }
    }

    #if canImport(CryptoKit)
    @Test(
        "Former member: an answer given for the chosen project doesn't put the task into its next owner's",
        arguments: Course.allCases)
    func memberMoveEncrypted(_ course: Course) async throws {
        let h = try await Self.makeMember(.sqlite)
        let asked = Asked()
        let repository = try await Self.encryptedSession(h, asked)
        let window = try await Window(repository, "milk")
        defer { window.close() }
        await asked.duringNext { try await Self.takeOver(h, course, hearing: repository) }
        await window.detail.moveToProject("reno")

        #expect(await asked.count == 1)
        #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk") == false)
        #expect(try await h.task("milk")?.isDeleted == false)
        #expect(try await h.outbox().isEmpty)
        expectNothingOffered(window)

        // The next owner's project is asked about by itself.
        let now = try await h.repository.openedTask("milk").mark
        #expect(await Self.eventually { window.detail.shownTask.mark == now })
        await window.detail.moveToProject("reno")
        #expect(await asked.count == 2)
        #expect(window.undo.failure == nil)
        #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk"))
    }
    #endif

    // MARK: - Whose task it is after that

    @Test(
        "Member: a change is made when the owner is the same after the restore",
        arguments: Edit.allCases, Course.allCases)
    func memberSameOwner(_ edit: Edit, _ course: Course) async throws {
        // Of the first owner, or of the next one after the project was taken over.
        for (kind, owner) in [(StoreKind.inMemory, "u-first"), (.sqlite, "u-first"), (.sqlite, "u-other")] {
            let h = try await Self.makeMember(kind)
            if owner != "u-first" { try await Self.takeOver(h, .afterGap, owner: owner) }
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held))
            defer { window.close() }
            let keys = window.detail.withheldKeys
            var before = try await Written(h)

            try await perform(edit, in: window, on: held) {
                try await Self.takeOver(h, course, owner: owner, generation: 3)
                before = try await Written(h)
            }

            #expect(try await Written(h) != before, "\(kind), \(owner)")
            #expect(window.undo.failure == nil, "\(kind), \(owner)")
            #expect(try await h.repository.withheldKeys(of: "paint") == keys, "\(kind), \(owner)")
        }
    }

    @Test(
        "Former member: a third owner's task is told from the second one's",
        arguments: [Edit.title, .priority, .subtask, .comment, .delete], Course.allCases)
    func memberThirdOwner(_ edit: Edit, _ course: Course) async throws {
        // Also when the account's own project is what is kept aside meanwhile.
        for (kind, isOwn) in [(StoreKind.inMemory, false), (.sqlite, false), (.inMemory, true), (.sqlite, true)] {
            let h = try await Self.makeAccount(kind, owner: isOwn ? "u-me" : "u-first")
            if isOwn { try await Self.restoreServer(h, .twin) } else { try await Self.takeOver(h, course) }
            let window = try await Window(h.repository)
            let covered = try await Window(h.repository)
            defer {
                window.close()
                covered.close()
            }
            await covered.cover()
            window.detail.subtaskDraft = "Buy a brush"
            window.comments.draft = "Who has the key?"
            let second = window.detail.withheldKeys

            try await Self.takeOver(h, course, owner: "u-third", generation: 3)
            try await window.showsStored()
            #expect(window.detail.withheldKeys != second, "\(kind), \(isOwn)")
            #expect(window.detail.subtaskDraft.isEmpty)
            #expect(window.comments.draft.isEmpty)
            let before = try await Written(h)
            await edit.perform(in: covered)
            #expect(try await Written(h) == before, "\(kind), \(isOwn)")
            expectNothingOffered(covered)
            await window.detail.setPriority(2)
            #expect(try await h.task("paint")?.priority == 2, "\(kind), \(isOwn)")

            // What the account's own project has aside comes back as before.
            guard isOwn else { continue }
            await h.repository.flush()
            h.server.restoreEmptyBackup(generation: "generation-4")
            h.server.update {
                $0.memberships = [Self.membership(owner: "u-me")]
                $0.projectHistory["reno"] = nil
            }
            Self.writeReno(h)
            try await Self.settle(h, isOpen: true)
            #expect(try await h.repository.withheldKeys(of: "paint").isEmpty, "\(kind)")
            #expect(try await h.task("paint")?.priority == TaskItem.defaultPriority, "\(kind)")
        }
    }

    @Test(
        "Former member: another task is changed in the middle of the restore",
        arguments: [Edit.title, .priority, .subtask, .comment, .delete], Course.allCases)
    func memberOtherTask(_ edit: Edit, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }
            try await perform(edit, in: window, on: held) { try await Self.takeOver(h, course) }
            #expect(try await !h.outbox().isEmpty, "\(kind)")
            #expect(window.undo.failure == nil, "\(kind)")
            #expect(window.undo.latestUndo != nil, "\(kind)")
        }
    }

    @Test(
        "Former member: Keep Server's Version leaves the next owner's refused change alone",
        arguments: Course.allCases)
    func memberKeepServerVersion(_ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeMember(kind)
            let window = try await Window(h.repository)
            defer { window.close() }
            await window.cover()
            try await Self.takeOver(h, course)
            h.server.update { $0.refuse = { $0.field == "priority" ? "forbidden" : nil } }
            let second = try await Window(h.repository)
            defer { second.close() }
            await second.detail.setPriority(1)
            await h.repository.flush()
            #expect(try await h.outbox().map(\.status.isRejected) == [true], "\(kind)")

            #expect(await !window.detail.keepServerVersion(), "\(kind)")
            #expect(try await h.outbox().map(\.status.isRejected) == [true], "\(kind)")
            #expect(await second.detail.keepServerVersion(), "\(kind)")
            #expect(try await h.outbox().isEmpty, "\(kind)")
        }
    }
}
