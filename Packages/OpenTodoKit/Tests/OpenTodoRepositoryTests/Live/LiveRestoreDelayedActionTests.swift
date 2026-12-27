import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoRepository

/// Issue #81: a completion or a reopening from the Watch, a widget or a notification can wait while
/// the server is restored. It names only the task's ID. When the account's own shared project is kept
/// aside after the restore and another owner's project has its IDs, that action must not reach the
/// other project. The same goes for Complete Task in a shortcut that keeps its task. Synthetic data only.
@Suite("LiveRepository: waiting actions from outside the app after a server restore", .serialized)
struct LiveRestoreDelayedActionTests {
    // MARK: - The account

    static let account = "account-1"
    static let today = CalendarDay(year: 2026, month: 3, day: 11)
    /// The tasks of the shared project: a task with a subtask, and a weekly series.
    static let shared: [TaskID] = ["paint", "tape", "bins"]

    /// The account's own shared project `reno` and the Inbox task `milk`, pulled from the server.
    private func makeAccount(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update {
            $0.memberships = [Self.membership(owner: "u-me")]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        seedProject("Paint", on: h)
        h.server.seed(
            TaskItem(id: "milk", title: "Milk", due: .allDay(Self.today), createdAt: Fixtures.referenceDate), ts: 2)
        await h.repository.refresh()
        #expect(try await h.task("paint")?.title == "Paint")
        #expect(try await h.task("bins")?.isRecurring == true)
        return h
    }

    /// - Parameter completed: when the task was completed; its subtask stays open.
    func seedProject(_ title: String, completed: Date? = nil, on h: Harness) {
        h.server.write("project", "reno", "name", .string("Reno"), ts: 2)
        h.server.write("project", "reno", "position", .number(1_000), ts: 2)
        h.server.seed(
            TaskItem(
                id: "paint", title: title, due: .allDay(Self.today), completedAt: completed, projectID: "reno",
                createdAt: Fixtures.referenceDate), ts: 2)
        h.server.seed(
            TaskItem(
                id: "tape", title: "Tape", projectID: "reno", parentID: "paint", createdAt: Fixtures.referenceDate),
            ts: 2)
        h.server.seedSeries(
            TaskItem(
                id: "bins", title: "Bins", due: .allDay(Self.today), projectID: "reno",
                createdAt: Fixtures.referenceDate),
            next: [7, 14, 21].map { Self.today.adding(days: $0) }, ts: 2)
    }

    static func membership(owner: String) -> JSONValue {
        .object([
            "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "editor"),
            "ownerId": .string(owner), "members": .array([]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    /// The server comes back from a backup without the shared project, and nothing proves whose it was.
    private func restoreServer(_ h: Harness, generation: String = "generation-2") async throws {
        h.server.restoreEmptyBackup(generation: generation)
        h.server.update {
            $0.memberships = []
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }
        try await settle(h)
        #expect(try await h.task("paint") == nil)
        #expect(try await keptAside(h).isEmpty == false)
    }

    /// Now it lists the project as somebody else's, with the same IDs and the same text: that is
    /// what a former member's device sends.
    private func listAsForeign(completed: Date? = nil, on h: Harness) async throws {
        h.server.update { $0.memberships = [Self.membership(owner: "u-other")] }
        seedProject("Paint", completed: completed, on: h)
        try await settle(h)
        #expect(try await h.task("paint")?.completedAt == completed)
        #expect(try await h.task("bins")?.due == .allDay(Self.today))
    }

    /// Pulls and sends until nothing waits, a moment later than the last change.
    func settle(_ h: Harness) async throws {
        await h.repository.refresh()
        await h.repository.flush()
        await h.repository.refresh()
        #expect(try await h.outbox().isEmpty)
        h.clock.advance(by: 5)
    }

    /// What is kept aside, as stored.
    private func keptAside(_ h: Harness) async throws -> [String: Data] {
        let keys = try await h.repository.withheldKeys(of: "paint")
        return try await h.store.read { tx in
            var parts: [String: Data] = [:]
            for key in keys { parts[key] = try tx.syncMetadata(key) }
            return parts
        }
    }

    /// The app after a relaunch: another repository of the account on the same database.
    func relaunched(_ h: Harness, store: (any LocalStore)? = nil) -> LiveRepository {
        LiveRepository(
            store: store ?? h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me")
    }

    // MARK: - The actions

    enum Way: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case watch, widget, reminder, locationReminder
        /// Complete Task in a shortcut that keeps its task.
        case shortcut
        var testDescription: String { rawValue }
    }

    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case complete, reopen
        var testDescription: String { rawValue }
    }

    enum Outcome: Hashable, Sendable {
        /// Counted as done.
        case done
        /// Said to be refused, for good.
        case refused
        /// Still waiting.
        case waiting
    }

    /// An action as it waits, made before the restore. Without `namesake` it is stored as an earlier
    /// version stored it.
    struct Action: Sendable {
        var way: Way
        var change = Change.complete
        var task: TaskID = "paint"
        var id: CommandID = "waiting"
        var tappedAt = Fixtures.referenceDate
        /// For the Watch: the row it showed was a series'.
        var isRepeating: Bool?
        /// The mark of the row or notification it was made on.
        var namesake: String?
    }

    /// The app takes `action` in and says what became of it.
    func deliver(_ action: Action, to repository: LiveRepository) async throws -> Outcome {
        switch action.way {
        case .watch: try await deliverFromWatch(action, to: repository)
        case .widget: try await deliverFromWidget(action, to: repository)
        case .reminder: await deliverFromReminder(action, to: repository)
        case .locationReminder: await deliverFromLocationReminder(action, to: repository)
        case .shortcut: try await deliverFromShortcut(action, to: repository)
        }
    }

    private func deliverFromWatch(_ action: Action, to repository: LiveRepository) async throws -> Outcome {
        let shown = WatchCommand.Shown(due: Self.today, isRepeating: action.isRepeating)
        let command: WatchCommand =
            action.change == .complete
            ? .complete(
                action.task, id: action.id, issuedAt: action.tappedAt, accountKey: Self.account, shown: shown,
                namesake: action.namesake)
            : .uncomplete(
                action.task, id: action.id, issuedAt: action.tappedAt, accountKey: Self.account, shown: shown,
                namesake: action.namesake)
        let transport = AckRecorder()
        // As `PhoneWatchLink` connects it.
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(),
            port: .init(
                perform: { try await CompletionCascade.perform($0, for: $1, on: repository, fromWatch: true) },
                commandSyncState: { try await repository.commandSyncStateSnapshot($0) },
                isRepeating: { try await repository.currentTask($0)?.isRecurring ?? false }),
            accountKey: Self.account, calendar: Fixtures.referenceCalendar, timing: .immediate,
            now: { action.tappedAt })
        await bridge.receive(try .commands([command]))
        let stages = transport.stages(of: action.id)
        if stages.contains(.rejected) { return .refused }
        return stages.isEmpty ? .waiting : .done
    }

    private func deliverFromWidget(_ action: Action, to repository: LiveRepository) async throws -> Outcome {
        let container = SharedContainer(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("LiveRestoreDelayedActionTests-\(UUID().uuidString)", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: container.url) }
        let command = ExtensionCommand(
            id: action.id, accountID: Self.account,
            action: action.change == .complete ? .complete(action.task) : .reopen(action.task),
            issuedAt: action.tappedAt, source: .widget, namesake: action.namesake)
        try container.enqueue(command)
        let report = await ExtensionCommandIntake(
            container: container, accountID: Self.account, repository: repository, ledgerFile: nil,
            now: { action.tappedAt }
        ).takeIn()
        if report.dropped == [action.id] { return .refused }
        return report.stored.isEmpty && report.alreadyTakenIn.isEmpty ? .waiting : .done
    }

    @MainActor
    private func deliverFromReminder(_ action: Action, to repository: LiveRepository) async -> Outcome {
        let account = AccountID(rawValue: Self.account)
        let request = ReminderNotificationRequest(
            reminderID: "reminder", taskID: action.task, fireAt: action.tappedAt, title: nil, accountID: account,
            namesake: action.namesake)
        let handler = ReminderResponseHandler(center: NoNotifications(), now: { action.tappedAt })
        handler.follow(repository, account: account)
        let outcome = await handler.handle(
            ReminderNotificationResponse(
                identifier: request.identifier, action: .complete,
                request: ReminderNotificationRequest(userInfo: request.userInfo)))
        if case .ignored = outcome { return .refused }
        return .done
    }

    @MainActor
    private func deliverFromLocationReminder(_ action: Action, to repository: LiveRepository) async -> Outcome {
        let account = AccountID(rawValue: Self.account)
        let coordinator = LocationReminderCoordinator(
            settings: LocationReminderSettingsModel(
                store: InMemoryLocationReminderPreferencesStore(), authorizer: NoLocation(),
                notifications: NoNotifications()),
            monitor: NoLocation(), notifications: NoLocation(), position: NoLocation(), now: { action.tappedAt })
        coordinator.follow(LocationReminderAccount(repository: repository, dataFolder: nil, id: account))
        let outcome = await coordinator.perform(
            .done, reminderID: "reminder", taskID: action.task, accountID: account, namesake: action.namesake)
        await coordinator.waitUntilIdle()
        return outcome == .completed || outcome == .unchanged ? .done : .refused
    }

    /// One run of the shortcut, as the intent does it.
    private func deliverFromShortcut(_ action: Action, to repository: LiveRepository) async throws -> Outcome {
        let picked = try IntentRouting.task(identifier(of: action), for: .account(Self.owner)).get()
        switch await CompleteTaskAction.complete(picked, in: repository, at: action.tappedAt) {
        case .completed, .partiallyCompleted, .alreadyCompleted: return .done
        case .notFound: return .refused
        default: return .waiting
        }
    }

    /// What Shortcuts keeps of the task that `action` is about.
    private func identifier(of action: Action) -> String {
        Routed(ShownTask(action.task, namesake: action.namesake), owner: .account(Self.owner)).intentIdentifier
    }

    // MARK: - What a refusal leaves alone

    /// Everything an action could write to, and what the server has and got.
    struct Everything: Equatable {
        var registers: Set<FieldRegister>
        var tasks: [TaskItem]
        var outbox: [PendingOp]
        var keptAside: [String: Data]
        var sent: Int
        var completions: Int
        var server: [[String: JSONValue]?]
    }

    func everything(_ h: Harness) async throws -> Everything {
        let (registers, tasks, outbox) = try await h.store.read { tx in
            (
                Set(try tx.fieldRegisters()),
                try tx.trashTasks(includingLiveChildren: true).sorted { $0.id.rawValue < $1.id.rawValue },
                try tx.pendingOps(.all, limit: nil)
            )
        }
        return Everything(
            registers: registers, tasks: tasks, outbox: outbox, keptAside: try await keptAside(h),
            sent: h.server.sentOps.count,
            completions: completions(h), server: Self.shared.map { h.server.entity("task", $0.rawValue) })
    }

    /// How many completions of a series the server was asked for.
    func completions(_ h: Harness) -> Int {
        h.server.requests.count { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }
    }

    /// The other project on the server is as its owner left it.
    ///
    /// - Parameters:
    ///   - earlier: how many completions of a series the server was asked for before the restore.
    ///   - allowsRepeats: the device may have sent what the server has from that owner already, with
    ///     the same clocks. It does so after every restore, and an answer from before this one that
    ///     is stored after it looks like another.
    func expectForeignUntouched(
        _ h: Harness, completed: Date? = nil, earlier: Int = 0, allowsRepeats: Bool = false,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        var log: [SyncOp] = []
        h.server.update { log = $0.log }
        for id in Self.shared {
            let expected = id == "paint" ? completed : nil
            #expect(try await h.task(id)?.completedAt == expected, "\(id)", sourceLocation: sourceLocation)
            var fields = h.server.sentOps.filter { $0.entity == "task" && $0.entityId == id.rawValue }
            if allowsRepeats {
                fields.removeAll { op in
                    log.contains {
                        $0.id != op.id && $0.entity == op.entity && $0.entityId == op.entityId && $0.field == op.field
                            && $0.value == op.value && $0.ts == op.ts && $0.device == op.device
                    }
                }
            }
            #expect(fields.isEmpty, "\(id)", sourceLocation: sourceLocation)
        }
        #expect(completions(h) == earlier, sourceLocation: sourceLocation)
    }

    // MARK: - Made before the restore, taken in after it

    @Test(
        "A waiting action does not reach another owner's task that has the ID now",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func waitingCompletion(way: Way, kind: StoreKind) async throws {
        try await expectRefused(Action(way: way), kind: kind)
    }

    @Test(
        "A waiting reopening does not reach another owner's completed task",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .widget], StoreKind.allCases)
    func waitingReopening(way: Way, kind: StoreKind) async throws {
        try await expectRefused(Action(way: way, change: .reopen), kind: kind)
    }

    @Test(
        "A waiting completion of a series sends no request about another owner's series",
        .timeLimit(.minutes(5)), arguments: [true, nil], StoreKind.allCases)
    func waitingOccurrence(isRepeating: Bool?, kind: StoreKind) async throws {
        try await expectRefused(Action(way: .watch, task: "bins", isRepeating: isRepeating), kind: kind)
    }

    @Test(
        "Complete Task with a fixed series sends no request about another owner's series",
        .timeLimit(.minutes(5)), arguments: StoreKind.allCases)
    func shortcutOccurrence(kind: StoreKind) async throws {
        try await expectRefused(Action(way: .shortcut, task: "bins"), kind: kind)
    }

    @Test(
        "Shortcuts finds its task until another owner's has the ID, and hears nothing about that one",
        .timeLimit(.minutes(5)), arguments: [false, true], StoreKind.allCases)
    func shortcutLookup(isCompleted: Bool, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let saved = [identifier(of: Action(way: .shortcut))]
        #expect(await lookUp(saved, in: h.repository).map(\.title) == ["Paint"])
        try await restoreServer(h)
        #expect(await lookUp(saved, in: h.repository).isEmpty)
        try await listAsForeign(completed: isCompleted ? Fixtures.referenceDate : nil, on: h)
        let before = try await everything(h)

        #expect(await lookUp(saved, in: h.repository).isEmpty)
        // Not "already completed" either, and an encrypted account is not sent to the app for it: both name the task.
        let picked = try IntentRouting.task(try #require(saved.first), for: .account(Self.owner)).get()
        for isEncrypted in [false, true] {
            let outcome = await CompleteTaskAction.complete(picked, in: h.repository, refusesShared: isEncrypted)
            #expect(outcome == .notFound, "encrypted: \(isEncrypted)")
        }
        #expect(try await everything(h) == before)
    }

    @Test(
        "Shortcuts finds the other owner's task once that one was picked, and still not by the earlier pick",
        .timeLimit(.minutes(5)), arguments: StoreKind.allCases)
    func shortcutFreshLookup(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreUnderAnother(h)
        let earlier = Action(way: .shortcut)
        let picked = try await made(earlier, on: h)
        #expect(picked.namesake != nil)

        let found = await lookUp([identifier(of: earlier), identifier(of: picked)], in: relaunched(h))
        #expect(found.map(\.shown) == [ShownTask("paint", namesake: picked.namesake)])
        // Searching offers the same task as the suggestions do.
        let searched = await TaskShortcutQuery.openTasks(matching: "Paint", in: h.repository)
        #expect(searched.map(\.shown) == [ShownTask("paint", namesake: picked.namesake)])
    }

    /// Whose project has the IDs before the restore that comes while Shortcuts looks its task up, and
    /// whose after it.
    enum Turn: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case ownToTheirs, theirsToOwn
        var testDescription: String { rawValue }
    }

    @Test(
        "A restore while Shortcuts looks its task up puts nothing of the other owner's into the answer",
        .timeLimit(.minutes(5)), arguments: Turn.allCases, StoreKind.allCases)
    func shortcutLookupMeanwhile(turn: Turn, kind: StoreKind) async throws {
        let picked = ShownTask("paint")
        try await expectNoForeignText(turn, kind) { repository in
            let found = await TaskShortcutQuery.tasks(for: [picked], in: repository)
            return found.map(\.title) + found.compactMap(\.projectName)
        }
        try await expectNoForeignText(turn, kind) { repository in
            switch await CompleteTaskAction.complete(picked, in: repository) {
            case let .completed(title, _), let .alreadyCompleted(title): [title]
            case .notFound: []
            case let other: ["\(other)"]
            }
        }
    }

    @Test(
        "In an account that is reported as encrypted, a shortcut completes neither owner's task",
        .timeLimit(.minutes(5)), arguments: StoreKind.allCases)
    func shortcutWhileReported(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreUnderAnother(h)
        let picked = try await made(Action(way: .shortcut), on: h)
        let theirs = ShownTask(picked.task, namesake: picked.namesake)
        #expect(theirs.namesake != nil)
        let before = try await everything(h)

        let expectations: [(ShownTask, CompleteTaskOutcome)] = [(ShownTask("paint"), .notFound), (theirs, .refused)]
        for (shown, expected) in expectations {
            let outcome = await CompleteTaskAction.complete(shown, in: h.repository, mayWrite: Self.whileReported)
            #expect(outcome == expected)
        }
        #expect(try await everything(h) == before)
        try await expectForeignUntouched(h)

        // Once that is settled, the task that was picked is completed with its subtask.
        let outcome = await CompleteTaskAction.complete(theirs, in: h.repository)
        #expect(CompletionReceipt(outcome)?.title == "Paint")
        #expect(CompletionReceipt(outcome)?.commands.count == 2)
        #expect(try await h.task("paint")?.isCompleted == true)
    }

    @Test(
        "A report and a restore while Complete Task reads put nothing of the other owner's into the answer",
        .timeLimit(.minutes(5)), arguments: Turn.allCases, StoreKind.allCases)
    func shortcutReportedMeanwhile(turn: Turn, kind: StoreKind) async throws {
        try await expectNoForeignText(turn, kind) { repository in
            let outcome = await CompleteTaskAction.complete(
                ShownTask("paint"), in: repository, mayWrite: Self.whileReported)
            return switch outcome {
            case let .alreadyCompleted(title): [title]
            case .notFound, .refused: []
            case let other: ["\(other)"]
            }
        }
    }

    /// What the intent asks right before it writes, once the account was reported as encrypted.
    @MainActor
    private static func whileReported() -> Bool {
        !IntegrationPrivacy.reported(account).isReported(.account(owner))
    }

    /// Lets the restore come before and after each thing that `ask` reads, in turn.
    ///
    /// - Parameter ask: gives the texts that Shortcuts gets.
    private func expectNoForeignText(
        _ turn: Turn, _ kind: StoreKind, ask: @escaping @Sendable (LiveRepository) async -> [String]
    ) async throws {
        let own: Set<String> = ["Paint", "Reno"]
        for reads in 0..<20 {
            let h = try await makeAccount(kind)
            if turn == .theirsToOwn { try await restoreUnderAnotherNamed(h) }
            let store = HeldStore(h.store)
            let repository = relaunched(h, store: store)
            await repository.refresh()
            await store.around.arm(skipping: reads)
            let (events, event) = AsyncStream.makeStream(of: Bool.self)
            let asking = Task {
                defer { event.yield(false) }
                return await ask(repository)
            }
            let arrival = Task {
                try await store.around.reached()
                event.yield(true)
            }
            var iterator = events.makeAsyncIterator()
            let isHeld = await iterator.next() == true
            arrival.cancel()
            guard isHeld else {
                let texts = await asking.value
                #expect(own.isSuperset(of: texts), "Without a restore: \(texts)")
                return
            }
            switch turn {
            case .ownToTheirs: try await restoreUnderAnotherNamed(h)
            case .theirsToOwn:
                try await restoreAsOwn(h, generation: "generation-3")
                #expect(try await h.task("paint")?.title == "Paint")
            }
            await store.around.release()
            let texts = await asking.value
            #expect(own.isSuperset(of: texts), "At \(reads): \(texts)")
        }
        Issue.record("The lookup never came to its end")
    }

    /// The restore, and then another owner's project with the same IDs. Its texts are its own, and its
    /// task is completed.
    private func restoreUnderAnotherNamed(_ h: Harness) async throws {
        try await restoreServer(h)
        try await listAsForeign(completed: Fixtures.referenceDate, on: h)
        h.server.write("project", "reno", "name", .string("Their project"), ts: 3)
        h.server.write("task", "paint", "title", .string("Their task"), ts: 3)
        try await settle(h)
        #expect(try await h.task("paint")?.title == "Their task")
    }

    /// The tasks that Shortcuts gets for the identifiers it keeps.
    private func lookUp(_ identifiers: [String], in repository: LiveRepository) async -> [TaskSummary] {
        await TaskShortcutQuery.tasks(
            for: IntentRouting.tasks(identifiers, for: .account(Self.owner)), in: repository)
    }

    /// Twice, the second time after a relaunch: a refusal is not forgotten, and never counts as done.
    private func expectRefused(_ action: Action, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let completed = action.change == .reopen ? action.tappedAt.addingTimeInterval(-60) : nil
        try await restoreServer(h)
        try await listAsForeign(completed: completed, on: h)
        let before = try await everything(h)

        #expect(try await deliver(action, to: h.repository) == .refused)
        #expect(try await everything(h) == before)
        let restarted = relaunched(h)
        await restarted.refresh()
        #expect(try await deliver(action, to: restarted) == .refused)
        await restarted.flush()
        await h.repository.flush()

        #expect(try await everything(h) == before)
        try await expectForeignUntouched(h, completed: completed)
    }

    // MARK: - The restore comes while the action is being written

    @Test(
        "A restore between two writes of an action stops the rest of it",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func restoreMeanwhile(way: Way, kind: StoreKind) async throws {
        try await expectStopped(
            Action(way: way), account: { try await makeAccount(kind) }, restore: restoreUnderAnother)
    }

    @Test(
        "A restore while the completion of a series is prepared stops its request",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .shortcut], StoreKind.allCases)
    func restoreMeanwhileOccurrence(way: Way, kind: StoreKind) async throws {
        try await expectStopped(
            Action(way: way, task: "bins", isRepeating: true), account: { try await makeAccount(kind) },
            restore: restoreUnderAnother)
    }

    private func restoreUnderAnother(_ h: Harness) async throws {
        try await restoreServer(h)
        try await listAsForeign(on: h)
    }

    /// Lets the restore come before each write of `action` in turn.
    ///
    /// - Parameters:
    ///   - account: makes the account as it is before the restore.
    ///   - restore: lets the server come back, up to another owner's project with the same IDs.
    func expectStopped(
        _ action: Action, account: () async throws -> Harness, restore: (Harness) async throws -> Void
    ) async throws {
        for writes in 0..<40 {
            let h = try await account()
            let store = HeldStore(h.store)
            let repository = relaunched(h, store: store)
            await repository.refresh()
            await store.hold.arm(skipping: writes)
            let (events, event) = AsyncStream.makeStream(of: Bool.self)
            let delivery = Task {
                defer { event.yield(false) }
                return try await deliver(action, to: repository)
            }
            let arrival = Task {
                try await store.hold.reached()
                event.yield(true)
            }
            var iterator = events.makeAsyncIterator()
            let isHeld = await iterator.next() == true
            arrival.cancel()
            guard isHeld else {
                #expect(writes > 0, "The action writes")
                #expect(try await delivery.value == .done)
                return
            }
            let earlier = completions(h)
            try await restore(h)
            await store.hold.release()

            // What was stored before the restore was about the project that is gone, and never sent.
            _ = try await delivery.value
            await repository.flush()
            await repository.refresh()
            #expect(try await h.outbox().isEmpty, "Before write \(writes)")
            try await expectForeignUntouched(h, earlier: earlier, allowsRepeats: true)
        }
        Issue.record("The action never came to its end")
    }

    // MARK: - Made on the other owner's task

    /// What the Watch, the widget, notifications and Shortcuts get from the app now, and `action` as it
    /// is made on that.
    /// - Parameter relaunched: the app's repository, when it is another one than `h` made.
    func made(
        _ action: Action, on h: Harness, relaunched: LiveRepository? = nil
    ) async throws -> Action {
        let repository = relaunched ?? h.repository
        var action = action
        switch action.way {
        case .watch: action.namesake = try await namesakeOnWatch(action, from: repository)
        case .widget: action.namesake = try await namesakeInWidget(action, from: repository)
        case .reminder:
            let fireAt = action.tappedAt.addingTimeInterval(3_600)
            let fields: [String: JSONValue] = [
                "task_id": .string(action.task.rawValue), "kind": .string("absolute"),
                "fire_at": .number((fireAt.timeIntervalSince1970 * 1_000).rounded()),
            ]
            for (field, value) in fields { h.server.write("reminder", "ring", field, value, ts: 3) }
            await repository.refresh()
            let due = ReminderSelection.select(try await repository.reminderSnapshot(), now: action.tappedAt)
            let reminder = try #require(due.first { $0.taskID == action.task })
            let info = ReminderNotificationRequest(reminder, showsTitles: false).userInfo
            // The Watch shows the same notification.
            #expect(WatchReminderResponse.namesake(fromUserInfo: info) == reminder.namesake)
            action.namesake = try #require(ReminderNotificationRequest(userInfo: info)).namesake
        case .locationReminder:
            let task = try #require(try await repository.currentTask(action.task))
            try await repository.perform(
                .addLocationReminder(
                    to: task, kind: .arrive, reminderID: ReminderID("place-\(action.id)"), at: action.tappedAt))
            action.namesake = try await repository.reminderSnapshot().namesakes[action.task]
        case .shortcut:
            // What the task picker offers, and the shortcut keeps.
            let offered = await TaskShortcutQuery.suggestedTasks(in: repository)
            action.namesake = try #require(offered.first { $0.id == action.task }).namesake
        }
        return action
    }

    /// The change that the Watch sends for the row it shows.
    @MainActor
    private func namesakeOnWatch(_ action: Action, from repository: LiveRepository) async throws -> String? {
        let bridge = PhoneWatchBridge(
            transport: AckRecorder(), storage: InMemoryWatchBridgeStorage(),
            port: .init(perform: { command, _ in command.id }, commandSyncState: { _ in .unknown }),
            accountKey: Self.account, calendar: Fixtures.referenceCalendar, timing: .immediate,
            now: { action.tappedAt })
        let completed = try #require(await firstValue(from: repository.completedToday()))
        await bridge.completedTodayChanged(completed)
        await bridge.todayChanged(
            try #require(await firstValue(from: OthersTasksFilter.todayAhead(of: repository))))
        let snapshot = try #require(await bridge.lastPublished)
        let watch = WatchTodayStore.inMemory(
            snapshot: snapshot, calendar: Fixtures.referenceCalendar, now: { action.tappedAt })
        let isQueued = action.change == .complete ? watch.complete(action.task) : watch.uncomplete(action.task)
        #expect(isQueued)
        let delivery = try #require(watch.delivery(isPhoneReachable: true, force: true))
        let command = try #require(delivery.commands.first)
        #expect(command.taskID == action.task)
        return command.namesake
    }

    /// The change that the widget queues for the row it shows, or showed before the app took the
    /// completion in.
    private func namesakeInWidget(_ action: Action, from repository: LiveRepository) async throws -> String? {
        let ahead = try #require(await firstValue(from: OthersTasksFilter.todayAhead(of: repository)))
        let state = SharedTodayPublisher.state(
            account: SharedAccount(id: Self.account), ahead: ahead, now: action.tappedAt,
            calendar: Fixtures.referenceCalendar, dayStartMinutes: nil)
        let content = WidgetTodayContent.make(
            state: state, queued: [], now: action.tappedAt, calendar: Fixtures.referenceCalendar)
        let row = try #require(content.rows.first { $0.id == action.task })
        #expect(row.canComplete)
        let command = try WidgetCompletion.command(
            taskID: row.id.rawValue, namesake: row.namesake, drawnFor: Self.account, state: state, at: action.tappedAt
        ).get()
        return command.namesake
    }

    @Test(
        "An action made on the other owner's task reaches it, and a waiting one beside it does not",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func freshCompletion(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        try await listAsForeign(on: h)
        let aside = try await keptAside(h)
        // The app can have been closed since.
        let repository = relaunched(h)
        let fresh = try await made(Action(way: way, id: "fresh"), on: h, relaunched: repository)
        #expect(fresh.namesake != nil)

        let sent = h.server.sentOps.count

        #expect(try await deliver(Action(way: way), to: repository) == .refused)
        #expect(try await h.task("paint")?.isCompleted == false)
        #expect(try await deliver(fresh, to: repository) == .done)
        await repository.flush()

        #expect(try await h.task("paint")?.isCompleted == true)
        #expect(try await h.task("tape")?.isCompleted == true)
        #expect(try await h.outbox().isEmpty)
        let completed = h.server.sentOps.dropFirst(sent).filter { $0.entity == "task" && $0.field == "completed_at" }
        #expect(Set(completed.map(\.entityId)) == ["paint", "tape"])
        #expect(try await keptAside(h) == aside)
    }

    @Test(
        "A completion of the other owner's task can be taken back where it was made",
        .timeLimit(.minutes(5)), arguments: [Way.watch, .widget], StoreKind.allCases)
    func freshReopening(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        try await listAsForeign(on: h)
        let fresh = try await made(Action(way: way, id: "fresh"), on: h)
        #expect(try await deliver(fresh, to: h.repository) == .done)
        #expect(try await h.task("paint")?.isCompleted == true)

        var back = Action(way: way, change: .reopen, id: "back", tappedAt: fresh.tappedAt.addingTimeInterval(30))
        // The widget lists no completed task. Its button is still that of the completed row.
        if way == .watch { back = try await made(back, on: h) } else { back.namesake = fresh.namesake }
        #expect(back.namesake == fresh.namesake)
        #expect(try await deliver(back, to: h.repository) == .done)
        #expect(try await h.task("paint")?.isCompleted == false)
    }

    @Test(
        "A completion made on the other owner's series sends one request", .timeLimit(.minutes(5)),
        arguments: [Way.watch, .shortcut], StoreKind.allCases)
    func freshOccurrence(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        try await listAsForeign(on: h)
        let fresh = try await made(Action(way: way, task: "bins", id: "fresh", isRepeating: true), on: h)
        #expect(fresh.namesake != nil)
        #expect(try await deliver(fresh, to: h.repository) == .done)
        #expect(h.server.requests.count { $0.hasPrefix("POST") && $0.hasSuffix("/complete") } == 1)
        #expect(try await h.task("bins")?.due == .allDay(Self.today.adding(days: 7)))
    }

    @Test(
        "An action made on the other owner's task does not outlive a further restore",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func furtherRestore(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        try await listAsForeign(on: h)
        let fresh = try await made(Action(way: way, id: "fresh"), on: h)
        await h.repository.flush()
        try await restoreServer(h, generation: "generation-3")
        try await listAsForeign(on: h)

        let before = try await everything(h)
        #expect(try await deliver(fresh, to: h.repository) == .refused)
        await h.repository.flush()
        #expect(try await everything(h) == before)
    }

    // MARK: - What was kept aside can't be read

    /// What became of the data that is kept aside. In the last two nothing names a task any more.
    enum Damage: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case missing, cut, emptied, overwritten
        var testDescription: String { rawValue }

        func damaged(_ part: Data) -> Data? {
            switch self {
            case .missing: nil
            case .cut: part.dropLast()
            case .emptied: Data()
            case .overwritten: Data("x".utf8)
            }
        }
    }

    @Test(
        "While it can't be read what was kept aside, no waiting action reaches the other owner's task",
        .timeLimit(.minutes(5)), arguments: Way.allCases, Damage.allCases)
    func unreadable(way: Way, damage: Damage) async throws {
        for kind in StoreKind.allCases {
            var actions = [Action(way: way)]
            if way == .watch || way == .shortcut { actions.append(Action(way: way, task: "bins")) }
            if way == .watch || way == .widget { actions.append(Action(way: way, change: .reopen)) }
            for action in actions {
                let label: Comment = "\(kind), \(action.task), \(action.change)"
                let h = try await makeAccount(kind)
                let completed = action.change == .reopen ? action.tappedAt.addingTimeInterval(-60) : nil
                try await restoreServer(h)
                try await listAsForeign(completed: completed, on: h)
                let parts = try await keptAside(h)
                #expect(!parts.isEmpty)
                let before = try await everything(h)
                try await h.store.write { tx in
                    for (key, part) in parts { try tx.setSyncMetadata(damage.damaged(part), for: key) }
                }

                #expect(try await deliver(action, to: h.repository) != .done, label)
                let restarted = relaunched(h)
                await restarted.refresh()
                #expect(try await deliver(action, to: restarted) != .done, label)
                if way == .shortcut { await expectNoTitle(of: action, in: restarted) }
                await restarted.flush()

                // Readable again, only to compare.
                try await h.store.write { tx in
                    for (key, part) in parts { try tx.setSyncMetadata(part, for: key) }
                }
                #expect(try await everything(h) == before, label)
                try await expectForeignUntouched(h, completed: completed)
            }
        }
    }

    /// Shortcuts hears nothing about the task that has the ID, whoever's it is.
    private func expectNoTitle(of action: Action, in repository: LiveRepository) async {
        #expect(await lookUp([identifier(of: action)], in: repository).isEmpty)
        for isEncrypted in [false, true] {
            let outcome = await CompleteTaskAction.complete(
                ShownTask(action.task), in: repository, at: action.tappedAt, refusesShared: isEncrypted)
            #expect(outcome == .notStored, "encrypted: \(isEncrypted)")
        }
    }

    @Test(
        "Data that can't be read and names no task stops no action on a private one",
        .timeLimit(.minutes(5)), arguments: Way.allCases, [Damage.emptied, .overwritten])
    func unreadablePrivateTask(way: Way, damage: Damage) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            try await restoreUnderAnother(h)
            let parts = try await keptAside(h)
            try await h.store.write { tx in
                for (key, part) in parts { try tx.setSyncMetadata(damage.damaged(part), for: key) }
            }
            #expect(try await deliver(Action(way: way, task: "milk"), to: h.repository) == .done, "\(kind)")
            await h.repository.flush()
            #expect(try await h.task("milk")?.isCompleted == true, "\(kind)")
            try await expectForeignUntouched(h)
        }
    }

    // MARK: - The account's own tasks

    @Test(
        "A waiting action reaches the account's own task once the server confirms the project",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func ownProjectReturns(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        h.server.update {
            $0.memberships = [Self.membership(owner: "u-me")]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        seedProject("Paint", on: h)
        try await settle(h)
        #expect(try await h.task("paint")?.isCompleted == false)
        #expect(try await keptAside(h).isEmpty)

        // One made on another task with the ID meanwhile is not about this one.
        var other = Action(way: way, id: "other")
        other.namesake = "another"
        #expect(try await deliver(other, to: h.repository) == .refused)
        #expect(try await h.task("paint")?.isCompleted == false)
        #expect(try await deliver(Action(way: way), to: h.repository) == .done)
        #expect(try await h.task("paint")?.isCompleted == true)
    }

    @Test(
        "A waiting action on a private task is not stopped by the restore", .timeLimit(.minutes(5)),
        arguments: Way.allCases, StoreKind.allCases)
    func privateTask(way: Way, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        try await listAsForeign(on: h)
        #expect(try await deliver(Action(way: way, task: "milk"), to: h.repository) == .done)
        await h.repository.flush()
        #expect(try await h.task("milk")?.isCompleted == true)
        try await expectForeignUntouched(h)
    }

    @Test(
        "What one account keeps aside stops no action in another account with the same IDs",
        .timeLimit(.minutes(5)), arguments: Way.allCases, StoreKind.allCases)
    func otherAccount(way: Way, kind: StoreKind) async throws {
        let restored = try await makeAccount(kind)
        try await restoreServer(restored)
        try await listAsForeign(on: restored)
        let other = try await makeAccount(kind)
        #expect(try await made(Action(way: way), on: other).namesake == nil)
        #expect(try await deliver(Action(way: way), to: other.repository) == .done)
        #expect(try await other.task("paint")?.isCompleted == true)
        try await expectForeignUntouched(restored)
    }

    // MARK: - Move to Tomorrow

    private static let owner = AccountID(rawValue: account)
    static let tomorrow = today.adding(days: 1)

    /// The account's own reminder of `paint`, as any other client of the account sends it: before the
    /// restore, or back to the restored server.
    func seedReminder(on h: Harness) async throws {
        let fireAt = Fixtures.referenceDate.addingTimeInterval(1_800)
        let fields: [String: JSONValue] = [
            "task_id": .string("paint"), "kind": .string("relative"), "offset_minutes": .number(-15),
            "fire_at": .number((fireAt.timeIntervalSince1970 * 1_000).rounded()),
        ]
        for (field, value) in fields { h.server.write("reminder", "ring", field, value, ts: 3) }
        try await settle(h)
        #expect(try await ring(h)?.fireAt == fireAt)
    }

    func ring(_ h: Harness) async throws -> Reminder? {
        try await h.store.read { try $0.reminder("ring") }
    }

    /// The restore, and then another owner's project with the same IDs, text and reminder.
    private func restoreAsForeign(_ h: Harness, generation: String = "generation-2") async throws {
        try await restoreServer(h, generation: generation)
        try await listAsForeign(on: h)
        try await seedReminder(on: h)
    }

    /// The restore, with the account's own project confirmed.
    private func restoreAsOwn(_ h: Harness, generation: String) async throws {
        try await restoreServer(h, generation: generation)
        h.server.update {
            $0.memberships = [Self.membership(owner: "u-me")]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        seedProject("Paint", on: h)
        try await settle(h)
        try await seedReminder(on: h)
        #expect(try await keptAside(h).isEmpty)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }

    /// One window with the reminders of the account.
    @MainActor
    final class Window {
        let center = KeptNotifications()
        let undo: UndoCoordinator
        let repository: LiveRepository
        private let handler: ReminderResponseHandler

        init(_ repository: LiveRepository) {
            self.repository = repository
            // As the windows see the account. The handler has the account's own repository.
            undo = UndoCoordinator(
                repository: WorkspaceScopedRepository(
                    base: repository,
                    selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore())))
            handler = ReminderResponseHandler(
                center: center, now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
            handler.follow(repository, account: LiveRestoreDelayedActionTests.owner)
        }

        /// The notification that the app schedules for `paint` now, as the system keeps it.
        func notification() async throws -> [AnyHashable: Any] {
            let policy = ReminderMovePolicy(calendar: Fixtures.referenceCalendar)
            let due = ReminderSelection.select(
                try await repository.reminderSnapshot(), now: Fixtures.referenceDate, moves: policy)
            let reminder = try #require(due.first { $0.taskID == "paint" })
            #expect(reminder.canMoveToTomorrow)
            return ReminderNotificationRequest(
                reminder, showsTitles: false, account: LiveRestoreDelayedActionTests.owner
            ).userInfo
        }

        /// What the snoozed `notification` carries when it shows again.
        func snoozed(_ notification: [AnyHashable: Any]) async throws -> [AnyHashable: Any] {
            #expect(try await press(.snoozeTenMinutes, on: notification) != .ignored(.notStored))
            return try #require(center.snoozes.first).userInfo
        }

        func press(
            _ action: ReminderNotificationAction, on notification: [AnyHashable: Any]
        ) async throws -> ReminderResponseOutcome {
            let request = try #require(ReminderNotificationRequest(userInfo: notification))
            return await handler.handle(
                ReminderNotificationResponse(identifier: request.identifier, action: action, request: request))
        }

        /// Move to Tomorrow, up to the question.
        func ask(_ notification: [AnyHashable: Any]) async throws -> ReminderMoveReview {
            #expect(try await press(.moveToTomorrow, on: notification) == .reviewingMove("paint"))
            return try #require(handler.router.takeMove(for: .account(LiveRestoreDelayedActionTests.owner)))
        }

        /// The user agrees. The app stores the move like this (`ReminderMoveAlert`), after `event`.
        func confirm(
            _ review: ReminderMoveReview, after event: () async throws -> Void = {}
        ) async -> ReminderMoveOutcome {
            await agree(to: review) { command in
                do { try await event() } catch { Issue.record(error) }
                return await undo.perform(command, action: .scheduled(.tomorrow))
            }
        }

        /// The user agrees, and `store` stores the move.
        func agree(
            to review: ReminderMoveReview, store: @MainActor (Command) async -> Bool
        ) async -> ReminderMoveOutcome {
            await handler.confirmMove(
                review, in: .account(LiveRestoreDelayedActionTests.owner), perform: store)
        }
    }

    #if canImport(CryptoKit)
    /// Plan Today has an approval (LiveRestoreTodayPlanTests.swift). A move that a notification began has none.
    @Test(
        "In an encrypted account Move to Tomorrow asks nobody and writes nothing in a shared project",
        .timeLimit(.minutes(5)))
    @MainActor
    func encryptedMoveToTomorrow() async throws {
        let h = try await makeAccount(.sqlite)
        try await seedReminder(on: h)
        let asked = LiveRestoreOpenDetailTests.Asked()
        let window = Window(try await LiveRestoreOpenDetailTests.encryptedSession(h, asked))
        let review = try await window.ask(try await window.notification())
        let before = try await everything(h)

        #expect(await window.confirm(review) == .notStored)
        #expect(window.undo.failure?.reason == .unsupported(.readOnlyProject))
        #expect(window.undo.toast == nil && window.center.removed.isEmpty)
        await window.repository.flush()
        #expect(await asked.count == 0)
        #expect(try await everything(h) == before)
    }
    #endif

    /// When the restore comes.
    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// While the question is open.
        case asked
        /// The answer was checked, and the write has not begun.
        case confirmed
        /// The write waits for the database.
        case writing
        var testDescription: String { rawValue }
    }

    @Test(
        "Move to Tomorrow does not reach another owner's task that gets the ID before it is written",
        .timeLimit(.minutes(5)), arguments: Moment.allCases, StoreKind.allCases)
    @MainActor
    func moveToTomorrow(moment: Moment, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await seedReminder(on: h)
        let store = HeldStore(h.store)
        let repository = relaunched(h, store: store)
        await repository.refresh()
        let window = Window(repository)
        let review = try await window.ask(try await window.notification())
        var before: Everything?

        let outcome: ReminderMoveOutcome
        switch moment {
        case .asked:
            try await restoreAsForeign(h)
            before = try await everything(h)
            outcome = await window.confirm(review)
            #expect(outcome == .changed)
        case .confirmed:
            outcome = await window.confirm(review) {
                try await restoreAsForeign(h)
                before = try await everything(h)
            }
        case .writing:
            outcome = await window.agree(to: review) { command in
                await store.hold.arm()
                let writing = Task { await window.undo.perform(command, action: .scheduled(.tomorrow)) }
                do {
                    try await store.hold.reached()
                    try await restoreAsForeign(h)
                    before = try await everything(h)
                } catch {
                    Issue.record(error)
                }
                await store.hold.release()
                return await writing.value
            }
        }

        // Nothing says that it was moved.
        #expect(outcome != .moved)
        #expect(window.undo.toast == nil && window.undo.latestUndo == nil)
        #expect(window.center.removed.isEmpty)
        if moment != .asked {
            #expect(outcome == .notStored)
            #expect(window.undo.failure?.reason == .conflict)
        }
        // Not the due date, and not the reminder's time that follows it.
        #expect(try await everything(h) == before)
        await window.undo.retry()
        await repository.flush()
        await h.repository.flush()
        #expect(try await everything(h) == before)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
        try await expectForeignUntouched(h)
    }

    /// The task a new notification is about.
    enum Fresh: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case own, theirs, theirsSnoozed
        var testDescription: String { rawValue }
    }

    @Test(
        "Move to Tomorrow from a new notification moves the task and its reminder, and Undo takes it back",
        .timeLimit(.minutes(5)), arguments: Fresh.allCases, StoreKind.allCases)
    @MainActor
    func freshMove(_ fresh: Fresh, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await seedReminder(on: h)
        if fresh != .own { try await restoreAsForeign(h) }
        let aside = try await keptAside(h)
        let window = Window(relaunched(h))
        var notification = try await window.notification()
        if fresh == .theirsSnoozed { notification = try await window.snoozed(notification) }
        let namesake = try #require(ReminderNotificationRequest(userInfo: notification)).namesake
        #expect((namesake != nil) == (fresh != .own))
        let fireAt = try #require(try await ring(h)?.fireAt)
        let sent = h.server.sentOps.count

        #expect(await window.confirm(try await window.ask(notification)) == .moved)
        await window.repository.flush()

        #expect(window.undo.toast?.action == .scheduled(.tomorrow))
        #expect(window.undo.failure == nil)
        #expect(try await h.task("paint")?.due == .allDay(Self.tomorrow))
        #expect(try #require(try await ring(h)?.fireAt) > fireAt)
        let fields = h.server.sentOps.dropFirst(sent).map { "\($0.entity).\($0.entityId).\($0.field)" }
        #expect(fields.contains("task.paint.due") && fields.contains("reminder.ring.fire_at"))
        #expect(try await h.outbox().isEmpty)

        await window.undo.undo()
        await window.repository.flush()
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
        #expect(try await keptAside(h) == aside)
    }

    /// Whose task has the ID when a move is written, and whose when it is tried again.
    enum Repeat: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case ownThenTheirs, theirsThenOwn, theirsThenAThird
        var testDescription: String { rawValue }
    }

    @Test(
        "A move that failed is not repeated on another task that has the ID by then",
        .timeLimit(.minutes(5)), arguments: Repeat.allCases, StoreKind.allCases)
    @MainActor
    func repeatedMove(_ change: Repeat, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await seedReminder(on: h)
        if change != .ownThenTheirs { try await restoreAsForeign(h) }
        let store = HeldStore(h.store)
        let repository = relaunched(h, store: store)
        await repository.refresh()
        let window = Window(repository)
        let review = try await window.ask(try await window.notification())
        let outcome = await window.agree(to: review) { command in
            await store.hold.arm()
            let writing = Task { await window.undo.perform(command, action: .scheduled(.tomorrow)) }
            do { try await store.hold.reached() } catch { Issue.record(error) }
            await store.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
            return await writing.value
        }
        #expect(outcome == .notStored)
        #expect(window.undo.failure?.canRetry == true)

        switch change {
        case .ownThenTheirs: try await restoreAsForeign(h)
        case .theirsThenOwn: try await restoreAsOwn(h, generation: "generation-3")
        case .theirsThenAThird: try await restoreAsForeign(h, generation: "generation-3")
        }
        let before = try await everything(h)
        await window.undo.retry()
        await repository.flush()

        #expect(window.undo.toast == nil)
        #expect(try await everything(h) == before)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }
}

/// A notification center that keeps snoozes and what it was told to remove.
@MainActor
final class KeptNotifications: ReminderNotificationCenter {
    private(set) var snoozes: [SnoozedReminderRequest] = []
    private(set) var removed: [TaskRef] = []

    func pendingReminders() async -> [PendingReminderNotification] { [] }
    func add(_ requests: [ReminderNotificationRequest]) async {}
    func removePending(_ identifiers: [String]) async {}
    func removeAllReminders() async {}
    func removeDelivered(of task: TaskRef) async { removed.append(task) }
    func pendingSnoozes() async -> [SnoozedReminderRequest] { snoozes }
    func addSnooze(_ request: SnoozedReminderRequest) async { snoozes.append(request) }
    func authorization() async -> ReminderAuthorization { .authorized }
    func isTimeSensitiveTurnedOff() async -> Bool { false }
    func requestAuthorization() async -> Bool { true }
}

/// A notification center that shows nothing.
private struct NoNotifications: ReminderNotificationCenter {
    func pendingReminders() async -> [PendingReminderNotification] { [] }
    func add(_ requests: [ReminderNotificationRequest]) async {}
    func removePending(_ identifiers: [String]) async {}
    func removeAllReminders() async {}
    func removeDelivered(of task: TaskRef) async {}
    func pendingSnoozes() async -> [SnoozedReminderRequest] { [] }
    func addSnooze(_ request: SnoozedReminderRequest) async {}
    func authorization() async -> ReminderAuthorization { .denied }
    func isTimeSensitiveTurnedOff() async -> Bool { false }
    func requestAuthorization() async -> Bool { false }
}

/// A device that knows no place.
private struct NoLocation: LocationAuthorizer, LocationRegionMonitor, LocationNotificationPoster,
    LocationPositionSource
{
    func access() async -> LocationAccess { .denied }
    func requestWhenInUse() async -> LocationAccess { .denied }
    func requestAlways() async -> LocationAccess { .denied }
    func monitoredRegions() async -> [MonitoredRegion] { [] }
    func add(_ additions: [LocationRegionPlan.Addition]) async {}
    func remove(_ identifiers: [String]) async {}
    func post(_ request: LocationNotificationRequest) async {}
    func removeAll() async {}
    func lastKnownPosition() async -> Coordinate? { nil }
    func setFollowsSignificantChanges(_ follows: Bool) async {}
}
