import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the detail of a task, its comments, its subtask suggestions and "Add to Note" that
/// were open before a server restore. The account's own project is kept aside then, and another
/// owner's can have its ID, with a task under the ID of the one on screen. Nothing made for one of
/// the two is written into the other, also when the restore comes right before the write.
/// Synthetic data only.
@Suite("An open task detail after a server restore", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct LiveRestoreOpenDetailTests {
    static let created = Fixtures.referenceDate
    static let today = CalendarDay(year: 2026, month: 3, day: 11)

    // MARK: - The account

    /// The account's own shared project `reno` with the task `paint`, its subtask `prime`, its
    /// comment `remark` and the series `bins`, its personal project `garden`, and `milk` in the Inbox.
    /// - Parameter owner: whose `reno` is, for one that somebody else shares with the account.
    static func makeAccount(_ kind: StoreKind, owner: String = "u-me") async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update {
            $0.memberships = [membership(owner: owner)]
            $0.projectHistory["reno"] = history(creation: "created-first")
        }
        writeReno(h)
        writeRest(h)
        await h.repository.refresh()
        #expect(try await h.task("prime")?.parentID == "paint")
        // Known at once, so a second repository doesn't store it in the background: a held store
        // stops the edit instead.
        try await h.store.write { try $0.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key) }
        return h
    }

    static func writeReno(_ h: Harness, title: String = "Paint", notes: String = "Two coats") {
        h.server.write("project", "reno", "name", .string("Reno"), ts: 2)
        h.server.write("project", "reno", "position", .number(1), ts: 2)
        h.server.seed(
            TaskItem(id: "paint", title: title, notes: notes, projectID: "reno", createdAt: created), ts: 2)
        h.server.seed(
            TaskItem(id: "prime", title: "Prime", projectID: "reno", parentID: "paint", createdAt: created), ts: 2)
        h.server.seedSeries(
            TaskItem(id: "bins", title: "Bins", due: .allDay(today), projectID: "reno", createdAt: created),
            next: [today.adding(days: 7), today.adding(days: 14)], ts: 2)
        let remark: [String: JSONValue] = [
            "task_id": .string("paint"), "author_id": .string("u-me"), "body": .string("Use the old brush"),
            "created_at": .number(10),
        ]
        for (field, value) in remark { h.server.write("comment", "remark", field, value, ts: 2) }
    }

    private static func writeRest(_ h: Harness) {
        h.server.write("project", "garden", "name", .string("Garden"), ts: 2)
        h.server.write("project", "garden", "position", .number(2), ts: 2)
        h.server.seed(TaskItem(id: "milk", title: "Milk", createdAt: created), ts: 2)
    }

    static func membership(owner: String) -> JSONValue {
        .object([
            "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "admin"),
            "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                .object(["userId": .string("u-other"), "name": .string("Alex"), "role": .string("admin")]),
            ]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    /// What has the ID of the task on screen after the restore.
    enum After: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Another owner's task with the same values: nothing on screen changes.
        case twin
        case theirs
        case nothing
        var testDescription: String { rawValue }
    }

    /// The server comes back from a backup without `reno`, and nothing proves whose it was. Then
    /// it can list another owner's project with the ID.
    static func restoreServer(
        _ h: Harness, _ after: After, hearing repository: LiveRepository? = nil
    ) async throws {
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectHistory["reno"] = history(creation: "created-again")
        }
        try await settle(h, repository)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.task("milk") != nil)
        guard after != .nothing else { return }
        h.server.update { $0.memberships = [membership(owner: "u-other")] }
        if after == .twin { writeReno(h) } else { writeReno(h, title: "Their paint", notes: "Their notes") }
        try await settle(h, repository)
        #expect(try await h.task("paint")?.title == (after == .twin ? "Paint" : "Their paint"))
        #expect(try await h.repository.withheldKeys(of: "paint").count == 1)
    }

    /// Another restore, of a backup that lists the project as the account's own again.
    /// - Parameter isOpen: a detail of the task is open and saves the text on the device at once.
    static func bringBack(_ h: Harness, isOpen: Bool = false) async throws {
        h.server.restoreEmptyBackup(generation: "generation-3")
        h.server.update {
            $0.memberships = [membership(owner: "u-me")]
            $0.projectHistory["reno"] = history(creation: "created-first")
        }
        writeReno(h)
        try await settle(h, isOpen: isOpen)
        if !isOpen { #expect(try await h.task("paint")?.title == "Paint") }
        #expect(try await h.repository.withheldKeys(of: "paint").isEmpty)
    }

    static func settle(
        _ h: Harness, _ repository: LiveRepository? = nil, isOpen: Bool = false
    ) async throws {
        let repository = repository ?? h.repository
        await repository.refresh()
        await repository.flush()
        await repository.refresh()
        if !isOpen { #expect(try await h.outbox().isEmpty) }
        h.clock.advance(by: 5)
    }

    /// Everything a change here could write: the tasks and comments, what waits to be sent and how
    /// much was sent.
    struct Written: Equatable {
        var tasks: [TaskItem]
        var comments: [TaskComment]
        var outbox: [PendingOp]
        var sent: Int

        init(_ h: Harness) async throws {
            var found: [TaskID: TaskItem] = [:]
            for id: TaskID in ["paint", "prime", "bins", "milk"] { found[id] = try await h.task(id) }
            var listed = try await h.store.inboxSnapshot()
            for project: ProjectID in ["reno", "garden"] { listed += try await h.store.projectSnapshot(project) }
            for task in ["paint", "milk"] as [TaskID] { listed += try await h.store.subtasksSnapshot(of: task) }
            for task in listed where found[task.id] == nil { found[task.id] = task }
            tasks = found.values.sorted { $0.id < $1.id }
            comments = try await h.store.commentsSnapshot(of: "paint")
            outbox = try await h.outbox()
            sent = h.server.sentOps.count
        }
    }

    // MARK: - The window

    /// A window with the detail of a task, its comments and "Add to Note".
    @MainActor
    final class Window {
        let lists: TaskLists
        let drafts: TaskEditDraftStore
        let detail: TaskDetailModel
        let comments: TaskCommentsModel
        let appends: NoteAppendsModel
        var suggestions: SubtaskSuggestionsModel?
        private let repository: any Repository
        private let id: TaskID
        private var runs: [Task<Void, Never>] = []
        private let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-detail-\(UUID().uuidString)", isDirectory: true)

        /// The task as stored now is on screen, and so is all that belongs to it.
        init(_ repository: any Repository, _ id: TaskID = "paint") async throws {
            self.repository = repository
            self.id = id
            drafts = TaskEditDraftStore(file: folder.appendingPathComponent("drafts.json"))
            lists = TaskLists(
                repository: repository, editDrafts: drafts, toastDuration: .seconds(60),
                now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
            detail = lists.detailModel(id)
            comments = lists.commentsModel(id, accountID: "u-me")
            appends = lists.noteAppendsModel(id)
            runs = [
                Task { [detail] in await detail.run() }, Task { [comments] in await comments.run() },
                Task { [appends] in await appends.run() },
            ]
            try await showsStored()
        }

        var undo: UndoCoordinator { lists.undo }

        /// Both editors show the task as it is stored now, and know which one it is.
        func showsStored() async throws {
            let keys = try await repository.withheldKeys(of: id)
            let task = try await repository.currentTask(id)
            let subtasks = try await repository.currentSubtasks(of: id)
            let isShown = await eventually {
                self.detail.withheldKeys == keys && self.comments.withheldKeys == keys
                    && self.detail.phase == .loaded && self.detail.task?.title == task?.title
                    && self.detail.subtasks.map(\.id) == subtasks.map(\.id)
                    && self.comments.task?.title == task?.title
                    && (self.id != "paint" || self.comments.comments.map(\.id) == ["remark"])
            }
            try #require(isShown)
        }

        func suggest() async throws {
            let model = lists.subtaskSuggestionsModel(
                for: detail, task: try #require(detail.task), generator: .linesOnly)
            await model.suggest()?.value
            try #require(model.canAdd)
            suggestions = model
        }

        /// The screens are covered: they hear of nothing any more.
        func cover() async {
            for run in runs { run.cancel() }
            for run in runs { await run.value }
        }

        func isOnDevice(_ text: String) -> Bool {
            let file = folder.appendingPathComponent("drafts.json")
            return (try? String(contentsOf: file, encoding: .utf8))?.contains(text) == true
        }

        func close() {
            drafts.close()
            for run in runs { run.cancel() }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func eventually(_ predicate: @MainActor () -> Bool) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !predicate() && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    // MARK: - The edits

    /// Everything the detail, its comments, its suggestions and "Add to Note" write.
    enum Edit: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, notes, priority, someday, complete, completeSubtask, subtask, suggestions, moveAway, delete
        case comment, deleteComment, addToNote
        var testDescription: String { rawValue }

        /// What the user typed, which must not get lost.
        var text: String? {
            switch self {
            case .title: "Paint the hall"
            case .notes: "Three coats"
            case .subtask: "Buy a brush"
            case .comment: "Who has the key?"
            default: nil
            }
        }

        /// The writes of the store that only decide which way the change goes.
        var decisions: Int { [.complete, .completeSubtask, .moveAway].contains(self) ? 1 : 0 }

        @MainActor
        func perform(in window: Window) async {
            let detail = window.detail
            switch self {
            case .title:
                detail.titleDraft = text ?? ""
                await detail.commitTitle()
            case .notes:
                detail.notesDraft = text ?? ""
                await detail.commitNotes()
            case .priority: await detail.setPriority(1)
            case .someday: await detail.applyWhen(.someday, calendar: Fixtures.referenceCalendar)
            case .complete: await detail.toggleCompletion()
            case .completeSubtask:
                if let subtask = detail.subtasks.first { await detail.toggleSubtask(subtask) }
            case .subtask:
                detail.subtaskDraft = text ?? ""
                await detail.commitSubtask()
            case .suggestions: _ = await window.suggestions?.add()
            case .moveAway: await detail.moveToProject("garden")
            case .delete: _ = await detail.delete()
            case .comment:
                window.comments.draft = text ?? ""
                await window.comments.send()
            case .deleteComment:
                if let comment = window.comments.comments.first { await window.comments.delete(comment) }
            case .addToNote: _ = await window.appends.add("Synthetic addition")
            }
        }
    }

    /// Performs `edit` in `window` on `held`, and `meanwhile` right before it is written.
    func perform(
        _ edit: Edit, in window: Window, on held: HeldStore, meanwhile: () async throws -> Void
    ) async throws {
        if edit == .suggestions { try await window.suggest() }
        await held.hold.arm(skipping: edit.decisions)
        let editing = Task { await edit.perform(in: window) }
        try await held.hold.reached()
        try await meanwhile()
        await held.hold.release()
        await editing.value
    }

    /// Nothing says that there was a change, or names what it was about.
    func expectNothingOffered(_ window: Window, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(window.undo.failure == nil, sourceLocation: sourceLocation)
        #expect(window.undo.latestUndo == nil, sourceLocation: sourceLocation)
    }

    // MARK: - From the account's own task into the other owner's

    @Test(
        "A restore right before the write keeps the change out of the other owner's task",
        arguments: Edit.allCases, StoreKind.allCases)
    func restoreBeforeWrite(_ edit: Edit, _ kind: StoreKind) async throws {
        for after in [After.twin, .theirs] {
            let h = try await Self.makeAccount(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held))
            defer { window.close() }
            var before = try await Written(h)

            try await perform(edit, in: window, on: held) {
                try await Self.restoreServer(h, after)
                before = try await Written(h)
            }

            #expect(try await Written(h) == before, "\(after)")
            expectNothingOffered(window)
            if let text = edit.text { #expect(await Self.eventually { window.isOnDevice(text) }, "\(after)") }
            if edit == .suggestions { #expect(window.suggestions?.problem == .taskGone) }
            await h.repository.flush()
            #expect(h.server.sentOps.count == before.sent)
        }
    }

    @Test(
        "While it can't be read what was kept aside, an open detail writes nothing into the other owner's task",
        arguments: Edit.allCases, StoreKind.allCases)
    func unreadableBeforeWrite(_ edit: Edit, _ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let held = HeldStore(h.store)
        let window = try await Window(h.repository(store: held))
        defer { window.close() }
        var before = try await Written(h)

        try await perform(edit, in: window, on: held) {
            try await Self.restoreServer(h, .twin)
            let keys = try await h.repository.withheldKeys(of: "paint")
            // Nothing in it names a task any more.
            try await h.store.write { tx in
                for key in keys { try tx.setSyncMetadata(Data("x".utf8), for: key) }
            }
            before = try await Written(h)
        }

        #expect(try await Written(h) == before)
        #expect(window.undo.latestUndo == nil)
        await window.undo.retry()
        #expect(try await Written(h) == before)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent)
    }

    @Test(
        "A detail that has not heard of the restore changes nothing under the ID",
        arguments: Edit.allCases, After.allCases)
    func covered(_ edit: Edit, _ after: After) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            let window = try await Window(h.repository)
            defer { window.close() }
            if edit == .suggestions { try await window.suggest() }
            await window.cover()
            try await Self.restoreServer(h, after)
            let before = try await Written(h)

            await edit.perform(in: window)

            #expect(try await Written(h) == before)
            expectNothingOffered(window)
            if let text = edit.text { #expect(window.isOnDevice(text)) }
        }
    }

    @Test(
        "The open detail hears of the restore, also when the other owner's task has the same values",
        arguments: StoreKind.allCases, [After.twin, .theirs])
    func hears(_ kind: StoreKind, _ after: After) async throws {
        let h = try await Self.makeAccount(kind)
        let window = try await Window(h.repository)
        defer { window.close() }
        window.detail.titleDraft = "Paint the hall"
        window.detail.notesDraft = "Three coats"
        window.detail.subtaskDraft = "Buy a brush"
        window.comments.draft = "Who has the key?"
        #expect(window.drafts.recordAll())

        try await Self.restoreServer(h, after)
        try await window.showsStored()

        #expect(window.detail.titleDraft == window.detail.task?.title)
        #expect(window.detail.notesDraft == window.detail.task?.notes)
        #expect(window.detail.noteConflict == nil)
        #expect(window.detail.subtaskDraft.isEmpty)
        #expect(window.comments.draft.isEmpty)
        #expect(await window.drafts.saveAll(addsSubtasks: true))
        #expect(try await h.outbox().isEmpty)

        // The other owner's task can be changed as ever.
        await window.detail.setPriority(2)
        window.comments.draft = "Hello"
        #expect(await window.comments.send())
        try await Self.settle(h)
        #expect(h.server.entity("task", "paint")?["priority"] == .number(2))
        #expect(try await h.store.commentsSnapshot(of: "paint").map(\.body).sorted() == ["Hello", "Use the old brush"])

        // Each text comes back with the task it was typed for.
        for text in Edit.allCases.compactMap(\.text) { #expect(window.isOnDevice(text), "\(text)") }
        try await Self.bringBack(h, isOpen: true)
        #expect(await Self.eventually { window.detail.task?.title == "Paint the hall" })
        #expect(await Self.eventually { window.detail.task?.notes == "Three coats" })
        #expect(await Self.eventually { window.detail.subtaskDraft == "Buy a brush" })
        #expect(await Self.eventually { window.comments.draft == "Who has the key?" })
        #expect(window.detail.noteConflict == nil)
        #expect(try await h.task("paint")?.priority == TaskItem.defaultPriority)
    }

    @Test("A skip is not sent for the other owner's series", arguments: [After.twin, .nothing])
    func occurrence(_ after: After) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            let window = try await Window(h.repository, "bins")
            defer { window.close() }
            await window.cover()
            try await Self.restoreServer(h, after)
            let before = try await Written(h)

            await window.detail.skipOccurrence()
            await window.detail.toggleCompletion()

            await h.repository.refresh()
            #expect(try await Written(h) == before)
            expectNothingOffered(window)
        }
    }

    @Test(
        "Keep Server's Version leaves a refused change of the other owner's task alone",
        arguments: StoreKind.allCases)
    func keepServerVersion(_ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let window = try await Window(h.repository)
        defer { window.close() }
        await window.cover()
        try await Self.restoreServer(h, .twin)
        h.server.update { $0.refuse = { $0.field == "priority" ? "forbidden" : nil } }
        let theirs = try #require(try await h.task("paint"))
        var urgent = theirs
        urgent.priority = 1
        _ = try await h.repository.perform(try #require(Command.update(theirs, to: urgent)))
        await h.repository.flush()
        #expect(try await h.outbox().map(\.status.isRejected) == [true])

        #expect(await !window.detail.keepServerVersion())
        #expect(try await h.outbox().map(\.status.isRejected) == [true])

        // The window that shows this task can.
        let second = try await Window(h.repository)
        defer { second.close() }
        #expect(await second.detail.keepServerVersion())
        #expect(try await h.outbox().isEmpty)
    }

    // MARK: - From the other owner's task into the account's own

    @Test(
        "The account's own task is back right before the write: a change of the other owner's is not made on it",
        arguments: Edit.allCases, StoreKind.allCases)
    func ownBackBeforeWrite(_ edit: Edit, _ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        try await Self.restoreServer(h, .twin)
        let held = HeldStore(h.store)
        let window = try await Window(h.repository(store: held))
        defer { window.close() }
        var before = try await Written(h)

        try await perform(edit, in: window, on: held) {
            try await Self.bringBack(h)
            before = try await Written(h)
        }

        #expect(try await Written(h) == before)
        expectNothingOffered(window)
    }

    @Test("Retry of a change of the other owner's task is not made on the account's own", arguments: StoreKind.allCases)
    func retryAfterReturn(_ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        try await Self.restoreServer(h, .twin)
        let held = HeldStore(h.store)
        let window = try await Window(h.repository(store: held))
        defer { window.close() }
        await held.hold.arm()
        let editing = Task { await window.detail.setPriority(1) }
        try await held.hold.reached()
        await held.hold.release(failing: AppError.offline)
        await editing.value
        try #require(window.undo.failure?.canRetry == true)

        try await Self.bringBack(h)
        let before = try await Written(h)
        await window.undo.retry()

        #expect(try await Written(h) == before)
        expectNothingOffered(window)
    }

    // MARK: - A parent that is gone

    @Test("No subtask is added under a task that was deleted meanwhile", arguments: StoreKind.allCases, [false, true])
    func deletedParent(_ kind: StoreKind, isRetry: Bool) async throws {
        let h = try await Self.makeAccount(kind)
        let held = HeldStore(h.store)
        let window = try await Window(h.repository(store: held))
        defer { window.close() }
        window.detail.subtaskDraft = "Buy a brush"
        if isRetry {
            await held.hold.arm()
            let adding = Task { await window.detail.commitSubtask() }
            try await held.hold.reached()
            await held.hold.release(failing: AppError.offline)
            #expect(await !adding.value)
        }
        await window.cover()
        h.server.write("task", "paint", "deleted_at", .number(20), ts: 9)
        await h.repository.refresh()
        #expect(try await h.task("paint")?.isDeleted != false)
        let before = try await Written(h)

        if isRetry { await window.undo.retry() } else { #expect(await !window.detail.commitSubtask()) }

        #expect(try await Written(h) == before)
        #expect(window.undo.failure?.reason == .conflict)
    }

    // MARK: - An encrypted session

    #if canImport(CryptoKit)
    /// Agrees to everything, after `event`.
    actor Asked: SharedDisclosureConfirming {
        private(set) var count = 0
        private var event: (@Sendable () async throws -> Void)?

        func duringNext(_ event: @escaping @Sendable () async throws -> Void) { self.event = event }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            count += 1
            if let event {
                self.event = nil
                do { try await event() } catch { Issue.record(error) }
            }
            return true
        }
    }

    /// An unlocked session of an encrypted account on `h`'s store, which asks `asked`.
    static func encryptedSession(_ h: Harness, _ asked: Asked) async throws -> LiveRepository {
        try await h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker) }
        let session = UUID()
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me",
            disclosureGate: SharedDisclosureGate(
                accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me",
                presenter: asked, sessionID: { session }))
        await repository.refresh()
        return repository
    }

    @Test(
        "An answer given for the account's own task is not used for the other owner's",
        arguments: [Edit.title, .subtask, .comment, .delete], [After.twin, .theirs])
    func encryptedSession(_ edit: Edit, _ after: After) async throws {
        let h = try await Self.makeAccount(.sqlite)
        let asked = Asked()
        let repository = try await Self.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        await asked.duringNext { try await Self.restoreServer(h, after, hearing: repository) }

        await edit.perform(in: window)

        #expect(await asked.count == 1)
        #expect(try await h.task("paint")?.title == (after == .twin ? "Paint" : "Their paint"))
        #expect(try await h.task("paint")?.isDeleted == false)
        #expect(try await h.store.subtasksSnapshot(of: "paint").map(\.id) == ["prime"])
        #expect(try await h.store.commentsSnapshot(of: "paint").map(\.id) == ["remark"])
        #expect(try await h.outbox().isEmpty)
        expectNothingOffered(window)

        // The other owner's is asked about by itself.
        try await window.showsStored()
        await window.detail.setPriority(1)
        #expect(await asked.count == 2)
        #expect(try await h.task("paint")?.priority == 1)
    }
    #endif

    // MARK: - Nothing else changes

    @Test(
        "The other owner's task can be changed in a detail opened on it",
        arguments: Edit.allCases, StoreKind.allCases)
    func openedAfterwards(_ edit: Edit, _ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        try await Self.restoreServer(h, .twin)
        let window = try await Window(h.repository)
        defer { window.close() }
        if edit == .suggestions { try await window.suggest() }

        await edit.perform(in: window)

        #expect(try await !h.outbox().isEmpty)
        #expect(window.undo.failure == nil)
        #expect((window.undo.latestUndo == nil) == (edit == .addToNote), "Only Add to Note has no Undo")
    }

    @Test(
        "Without a restore, in the middle of one about something else, offline and in another account every edit is stored",
        arguments: Edit.allCases)
    func unaffected(_ edit: Edit) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            let other = try await Self.makeAccount(kind)
            let window = try await Window(other.repository)
            defer { window.close() }
            if edit == .suggestions { try await window.suggest() }
            try await Self.restoreServer(h, .theirs)
            other.server.update { $0.network = .offline }
            await other.repository.refresh()

            await edit.perform(in: window)

            #expect(try await !other.outbox().isEmpty)
            #expect(window.undo.failure == nil)
        }
    }

    @Test("A task outside the restored project is changed in the middle of the restore", arguments: StoreKind.allCases)
    func otherTask(_ kind: StoreKind) async throws {
        for edit in [Edit.title, .priority, .subtask, .comment, .moveAway, .delete] {
            let h = try await Self.makeAccount(kind)
            let held = HeldStore(h.store)
            let window = try await Window(h.repository(store: held), "milk")
            defer { window.close() }

            try await perform(edit, in: window, on: held) { try await Self.restoreServer(h, .theirs) }

            #expect(try await !h.outbox().isEmpty, "\(edit)")
            #expect(window.undo.failure == nil)
            #expect(window.undo.latestUndo != nil)
        }
    }

    @Test("A move into the project that the other owner has by now is not made", arguments: StoreKind.allCases)
    func moveIntoRestored(_ kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let held = HeldStore(h.store)
        let window = try await Window(h.repository(store: held), "milk")
        defer { window.close() }
        var before = try await Written(h)
        await held.hold.arm(skipping: 1)
        let moving = Task { await window.detail.moveToProject("reno") }
        try await held.hold.reached()
        try await Self.restoreServer(h, .twin)
        before = try await Written(h)
        await held.hold.release()
        await moving.value
        #expect(try await Written(h) == before)
        expectNothingOffered(window)

        // Chosen again, it is the other owner's that the user means.
        let second = try await Window(h.repository, "milk")
        defer { second.close() }
        await second.detail.moveToProject("reno")
        #expect(second.undo.failure == nil)
        #expect(try await Written(h) != before)
    }
}
