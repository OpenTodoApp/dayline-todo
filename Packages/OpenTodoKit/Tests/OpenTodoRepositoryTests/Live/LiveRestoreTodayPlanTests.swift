import Foundation
import Observation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: Plan Today stays open, with its question on the screen, while the server is restored.
/// The account's own shared project can be kept aside then, or have been somebody else's all along.
/// When another owner's project has its IDs, the answer must not set a time for that owner's task,
/// however much the two look alike. An encrypted account is asked before a time goes to a shared
/// project, and the restore can come during that question, too. Synthetic data only.
@Suite("Plan Today over a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreTodayPlanTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    // MARK: - The account

    /// Whose the shared project was before the restore.
    enum Former: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The account's. It is kept aside.
        case own
        /// Somebody else's (`u-first`): nothing is kept aside, and answers without it come first.
        case others
        /// The same, but the first answer after the restore lists the next owner already.
        case othersAtOnce
        var testDescription: String { rawValue }
        var owner: String { self == .own ? "u-me" : "u-first" }
    }

    /// The shared project `reno` with the task `paint`, due today.
    private func makeAccount(_ kind: StoreKind, _ former: Former = .own) async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        Self.list(h, owner: former.owner, creation: "created-first")
        await h.repository.refresh()
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
        return h
    }

    /// The server lists `reno` as `owner`'s, always with the same IDs, text and dates.
    private static func list(_ h: Harness, owner: String, creation: String) {
        h.server.update {
            $0.memberships = [
                .object([
                    "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "editor"),
                    "ownerId": .string(owner), "members": .array([]),
                ])
            ]
            $0.projectHistory["reno"] = history(creation: creation)
        }
        h.server.write("project", "reno", "name", .string("Reno"), ts: 2)
        h.server.write("project", "reno", "position", .number(1_000), ts: 2)
        h.server.seed(
            TaskItem(
                id: "paint", title: "Paint", due: .allDay(today), projectID: "reno",
                createdAt: Fixtures.referenceDate), ts: 2)
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    /// Whose task has the ID after a restore: that of the owner from before, or another one's.
    private enum Owner { case own, theirs }

    /// The server comes back from a backup without `reno`, and nothing proves whose it was. Then it
    /// lists the project again, for the owner from before or for somebody else.
    private func restore(
        _ h: Harness, _ former: Former = .own, as owner: Owner, generation: String = "generation-2", in window: Window
    ) async throws {
        h.server.restoreEmptyBackup(generation: generation)
        h.server.update {
            $0.memberships = []
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }
        if former != .othersAtOnce {
            try await settle(h, window)
            #expect(try await h.task("paint") == nil)
            #expect(try await keys(h).aside.isEmpty == (former != .own))
        }
        switch owner {
        case .own: Self.list(h, owner: former.owner, creation: "created-first")
        case .theirs: Self.list(h, owner: "u-other", creation: "created-again")
        }
        try await settle(h, window)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
        let keys = try await keys(h)
        #expect(keys.aside.isEmpty == (owner == .own || former != .own))
        if owner == .theirs { #expect(keys.owner.isEmpty == (former == .own)) }
    }

    /// The keys of the ID: of what is kept aside under it, and of the next owner of somebody else's.
    private func keys(_ h: Harness) async throws -> (aside: Set<String>, owner: Set<String>) {
        let keys = try await h.repository.withheldKeys(of: "paint")
        return (keys.filter { !WithheldTasks.isOwner($0) }, keys.filter(WithheldTasks.isOwner))
    }

    /// The app syncs until nothing waits, a moment later than the last change.
    private func settle(_ h: Harness, _ window: Window) async throws {
        await window.repository.refresh()
        await window.repository.flush()
        await window.repository.refresh()
        #expect(try await h.outbox().isEmpty)
        h.clock.advance(by: 5)
    }

    /// What a plan could write, and what the server got.
    private struct Written: Equatable {
        var registers: Set<FieldRegister>
        var outbox: [PendingOp]
        var sent: Int
        var server: [String: JSONValue]?
    }

    private func written(_ h: Harness) async throws -> Written {
        Written(
            registers: Set(try await h.store.fieldRegisters()), outbox: try await h.outbox(),
            sent: h.server.sentOps.count, server: h.server.entity("task", "paint"))
    }

    // MARK: - The window

    /// A window of the account with Plan Today open over it.
    @MainActor
    private final class Window {
        let repository: LiveRepository
        let lists: TaskLists
        let model: TodayPlanModel
        private let runs: [Task<Void, Never>]

        var undo: UndoCoordinator { lists.undo }

        convenience init(_ h: Harness, store: (any LocalStore)? = nil) async {
            await self.init(
                LiveRepository(
                    store: store ?? h.store, client: h.client, clock: h.clock.clock,
                    calendar: Fixtures.referenceCalendar, options: .init(autoSync: false, jitter: { 0.5 }),
                    dayChanges: .never, userID: "u-me"))
        }

        init(_ repository: LiveRepository) async {
            await repository.refresh()
            // As the windows see the account.
            let lists = TaskLists(
                repository: WorkspaceScopedRepository(
                    base: repository,
                    selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore())),
                now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
            let calendarEvents = CalendarEventsModel(
                store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)),
                source: FixtureCalendarEventSource(
                    calendars: [DeviceCalendar(id: "work", title: "Work", sourceTitle: "Device")], events: []),
                now: { Fixtures.referenceDate })
            let model = TodayPlanModel(
                lists: lists, calendarEvents: calendarEvents, store: .transient(),
                calendars: .fixed(Fixtures.referenceCalendar))
            self.repository = repository
            self.lists = lists
            self.model = model
            // As the shell and the sheet do.
            runs = [Task { await lists.run() }, Task { await model.run() }]
            await model.refresh()
        }

        isolated deinit { for run in runs { run.cancel() } }

        /// Picks `paint` in the plan, up to the question.
        /// - Parameter isTheirs: once the plan shows the other owner's task.
        func ask(isTheirs: Bool = false) async throws -> TodayPlanModel.Proposal {
            for await isReady in Observations({ @MainActor [lists, model] in
                lists.today.buckets.all.contains { $0.id == "paint" } && (model.namesakes["paint"] != nil) == isTheirs
            }) where isReady { break }
            let plan = model.plan(at: Fixtures.referenceDate)
            let choice = try #require(plan.choices.first { $0.id == "paint" })
            return try #require(model.proposal(for: choice, in: plan))
        }

        /// The user agrees, and the app checks and writes it like this (`PlanTodayHost`).
        func confirm(_ proposal: TodayPlanModel.Proposal) async -> Bool {
            guard let command = await model.command(for: proposal) else { return false }
            return await model.schedule(command)
        }
    }

    // MARK: - Asked before the restore

    /// When the restore comes.
    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// While the question is open.
        case asked
        /// The answer was checked, and the sheet closes.
        case checked
        /// The write waits for the database.
        case writing
        var testDescription: String { rawValue }
    }

    @Test(
        "A time chosen before the restore is not set for another owner's task",
        arguments: Moment.allCases, Former.allCases)
    func restoredBeforeTheWrite(moment: Moment, former: Former) async throws {
        for kind in StoreKind.allCases { try await expectNotSet(moment, former, kind) }
    }

    private func expectNotSet(_ moment: Moment, _ former: Former, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind, former)
        let store = HeldStore(h.store)
        let window = await Window(h, store: store)
        let proposal = try await window.ask()
        let before: Written

        switch moment {
        case .asked:
            try await restore(h, former, as: .theirs, in: window)
            before = try await written(h)
            #expect(await window.model.command(for: proposal) == nil)
            #expect(window.model.skipped == .taskChanged)
        case .checked:
            let command = try #require(await window.model.command(for: proposal))
            try await restore(h, former, as: .theirs, in: window)
            before = try await written(h)
            #expect(await window.model.schedule(command) == false)
        case .writing:
            let command = try #require(await window.model.command(for: proposal))
            await store.hold.arm()
            let writing = Task { await window.model.schedule(command) }
            try await store.hold.reached()
            try await restore(h, former, as: .theirs, in: window)
            before = try await written(h)
            await store.hold.release()
            #expect(await writing.value == false)
        }

        // Nothing says that it was scheduled, and Retry doesn't write it either.
        #expect(window.undo.toast == nil && window.undo.latestUndo == nil)
        await window.undo.retry()
        await window.repository.flush()
        #expect(try await written(h) == before)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }

    @Test(
        "A time that could not be stored is not set later for the other task with the ID",
        arguments: [true, false], Former.allCases)
    func retried(isTheirsFirst: Bool, former: Former) async throws {
        for kind in StoreKind.allCases { try await expectNotRetried(isTheirsFirst: isTheirsFirst, former, kind) }
    }

    private func expectNotRetried(isTheirsFirst: Bool, _ former: Former, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind, former)
        let store = HeldStore(h.store)
        let window = await Window(h, store: store)
        if isTheirsFirst { try await restore(h, former, as: .theirs, in: window) }
        let proposal = try await window.ask(isTheirs: isTheirsFirst)
        let command = try #require(await window.model.command(for: proposal))
        await store.hold.arm()
        let writing = Task { await window.model.schedule(command) }
        try await store.hold.reached()
        await store.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
        #expect(await writing.value == false)
        #expect(window.undo.failure?.canRetry == true)

        try await restore(h, former, as: isTheirsFirst ? .own : .theirs, generation: "generation-3", in: window)
        let before = try await written(h)
        await window.undo.retry()
        await window.repository.flush()

        #expect(window.undo.toast == nil)
        #expect(try await written(h) == before)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }

    // MARK: - What still works

    /// Whose task is planned.
    enum Planned: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case own
        /// Asked before a restore after which the project has the same owner.
        case ownRestored
        /// Asked after the restore, about the other owner's task.
        case theirs
        var testDescription: String { rawValue }
    }

    @Test(
        "A time chosen for the task that has the ID is set, also offline, and Undo takes it back",
        arguments: Planned.allCases, Former.allCases)
    func scheduled(planned: Planned, former: Former) async throws {
        for (kind, isOffline) in [(StoreKind.inMemory, false), (.sqlite, false), (.sqlite, true)] {
            let h = try await makeAccount(kind, former)
            let window = await Window(h)
            if planned == .theirs { try await restore(h, former, as: .theirs, in: window) }
            let proposal = try await window.ask(isTheirs: planned == .theirs)
            if planned == .ownRestored { try await restore(h, former, as: .own, in: window) }
            if isOffline { h.server.update { $0.network = .offline } }
            let aside = try await h.repository.withheldKeys(of: "paint")
            let sent = h.server.sentOps.count

            #expect(await window.confirm(proposal))
            #expect(window.model.skipped == nil && window.undo.failure == nil)
            #expect(window.undo.toast?.action == .scheduled(.today))
            await window.repository.flush()
            let due = try #require(try await h.task("paint")?.due)
            #expect(due.local(in: Fixtures.referenceCalendar).time != nil)
            #expect(h.server.sentOps.dropFirst(sent).contains { $0.field == "due" } == !isOffline)
            #expect(try await h.outbox().isEmpty == !isOffline)

            await window.undo.undo()
            #expect(try await h.task("paint")?.due == .allDay(Self.today))
            #expect(try await h.repository.withheldKeys(of: "paint") == aside)
        }
    }

    @Test("A time that could not be stored is set by Retry for the task it was chosen for", arguments: Former.allCases)
    func retriedForTheSame(former: Former) async throws {
        for isTheirs in [false, true] {
            let h = try await makeAccount(.sqlite, former)
            let store = HeldStore(h.store)
            let window = await Window(h, store: store)
            if isTheirs { try await restore(h, former, as: .theirs, in: window) }
            let command = try #require(await window.model.command(for: try await window.ask(isTheirs: isTheirs)))
            await store.hold.arm()
            let writing = Task { await window.model.schedule(command) }
            try await store.hold.reached()
            await store.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
            #expect(await writing.value == false)
            #expect(window.undo.failure?.canRetry == true)

            await window.undo.retry()
            // Retry writes nothing about an ID that is kept aside, whatever has it now.
            let isSet = !isTheirs || former != .own
            #expect((try await h.task("paint")?.due != .allDay(Self.today)) == isSet)
        }
    }

    @Test("A project given away without a restore keeps its open plan", arguments: StoreKind.allCases)
    func transferred(kind: StoreKind) async throws {
        let h = try await makeAccount(kind, .others)
        let window = await Window(h)
        let proposal = try await window.ask()
        Self.list(h, owner: "u-other", creation: "created-first")
        try await settle(h, window)
        #expect(await window.confirm(proposal))
        #expect(try await h.task("paint")?.due != .allDay(Self.today))
    }

    @Test(
        "A restore in one account leaves the open plan of another with the same IDs alone",
        arguments: Former.allCases)
    func otherAccount(former: Former) async throws {
        let h = try await makeAccount(.sqlite, former)
        let other = try await makeAccount(.sqlite, former)
        let window = await Window(other)
        let proposal = try await window.ask()
        try await restore(h, former, as: .theirs, in: await Window(h))

        #expect(await window.confirm(proposal))
        #expect(try await other.task("paint")?.due != .allDay(Self.today))
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }

    // MARK: - An encrypted account

    #if canImport(CryptoKit)
    /// Agrees to every question, after an event, unless told otherwise.
    private actor Asked: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []
        private var next: (answer: Bool, event: @Sendable () async throws -> Void)?

        func duringNext(answering answer: Bool = true, _ event: @escaping @Sendable () async throws -> Void = {}) {
            next = (answer, event)
        }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            guard let next else { return true }
            self.next = nil
            do { try await next.event() } catch { Issue.record(error) }
            return next.answer
        }
    }

    /// What was stored at a point within a test.
    @MainActor
    private final class Noted {
        var written: Written?
    }

    /// An unlocked session of an encrypted account on the store of `h`.
    private static func encryptedSession(
        _ h: Harness, _ presenter: any SharedDisclosureConfirming, store: (any LocalStore)? = nil
    ) async throws -> LiveRepository {
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
            try tx.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key)
        }
        let session = UUID()
        return LiveRepository(
            store: store ?? h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me",
            disclosureGate: SharedDisclosureGate(
                accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me",
                presenter: presenter, sessionID: { session }))
    }

    /// The ops that may go to the shared project.
    private func recorded(_ h: Harness) async throws -> [String] {
        let account = SharedIntentAccount(
            accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me")
        return try await h.store.read { try SharedIntentLedger.intents(for: account, in: $0).map(\.opID) }
    }

    @Test(
        "An encrypted account is asked once, the time is sent once, and Undo asks again",
        arguments: Planned.allCases, Former.allCases)
    func encryptedScheduled(planned: Planned, former: Former) async throws {
        let h = try await makeAccount(.sqlite, former)
        let asked = Asked()
        let window = await Window(try await Self.encryptedSession(h, asked))
        if planned == .theirs { try await restore(h, former, as: .theirs, in: window) }
        let proposal = try await window.ask(isTheirs: planned == .theirs)
        if planned == .ownRestored { try await restore(h, former, as: .own, in: window) }
        let (before, noted) = (try await written(h), Noted())
        await asked.duringNext { try await self.note(h, in: noted) }

        #expect(await window.confirm(proposal))
        #expect(noted.written == before, "Nothing is written before the answer")
        #expect(await asked.requests.count == 1)
        let request = try #require(await asked.requests.first)
        #expect(request.taskID == "paint" && request.title == "Paint" && request.destinationName == "Reno")
        #expect(request.ownerID == (planned == .theirs ? "u-other" : former.owner))
        #expect(request.contentRevision.map(\.field) == ["due"])
        #expect(window.undo.failure == nil && window.undo.toast?.action == .scheduled(.today))
        let due = try #require(try await h.task("paint")?.due)
        #expect(due.local(in: Fixtures.referenceCalendar).time != nil)
        let queued = try await h.outbox().map(\.id.rawValue)
        #expect(queued.count == 1)
        #expect(try await recorded(h) == queued)

        await window.repository.flush()
        await window.repository.flush()
        #expect(h.server.sentOps.dropFirst(before.sent).map(\.id) == queued)
        #expect(try await h.outbox().isEmpty)

        await window.undo.undo()
        #expect(await asked.requests.count == 2)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))
    }

    private func note(_ h: Harness, in noted: Noted) async throws { noted.written = try await written(h) }

    /// When the restore comes in an encrypted account.
    enum EncryptedMoment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// While Plan Today asks.
        case asked
        /// The answer was checked, and the sheet closes.
        case checked
        /// While the app asks whether the time may go to the project.
        case sharing
        var testDescription: String { rawValue }
    }

    @Test(
        "An encrypted account's answer from before the restore sets no time for another owner's task",
        arguments: EncryptedMoment.allCases, Former.allCases)
    func encryptedRestored(moment: EncryptedMoment, former: Former) async throws {
        let h = try await makeAccount(.sqlite, former)
        let asked = Asked()
        let window = await Window(try await Self.encryptedSession(h, asked))
        let proposal = try await window.ask()
        let noted = Noted()
        let takeOver: @Sendable () async throws -> Void = {
            try await self.restore(h, former, as: .theirs, in: window)
            try await self.note(h, in: noted)
        }
        switch moment {
        case .asked:
            try await takeOver()
            #expect(await window.model.command(for: proposal) == nil)
            #expect(window.model.skipped == .taskChanged)
        case .checked:
            let command = try #require(await window.model.command(for: proposal))
            try await takeOver()
            #expect(await window.model.schedule(command) == false)
        case .sharing:
            await asked.duringNext(takeOver)
            #expect(await window.confirm(proposal) == false)
        }
        // The sheet is gone after the check, so the window says why.
        if moment != .asked { #expect(window.undo.failure?.canRetry == false) }
        let questions = moment == .sharing ? 1 : 0
        #expect(await asked.requests.count == questions)
        #expect(window.undo.toast == nil && window.undo.latestUndo == nil)
        await window.undo.retry()
        await window.repository.flush()
        #expect(await asked.requests.count == questions)
        let before = try #require(noted.written)
        #expect(try await written(h) == before)
        #expect(try await recorded(h).isEmpty)
        #expect(try await h.task("paint")?.due == .allDay(Self.today))

        // The other owner's task is asked about by itself.
        #expect(await window.confirm(try await window.ask(isTheirs: true)))
        #expect(await asked.requests.count == questions + 1)
        #expect(await asked.requests.last?.ownerID == "u-other")
        #expect(try await h.task("paint")?.due != .allDay(Self.today))
    }

    /// What comes between a write that failed and Retry's.
    enum BeforeRetry: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case nothing
        /// Another owner's project, before Retry or while it asks.
        case restored, restoredWhileAsked
        var testDescription: String { rawValue }
    }

    @Test(
        "Retry asks an encrypted account again, and sets no time for another owner's task",
        arguments: BeforeRetry.allCases, Former.allCases)
    func encryptedRetry(_ event: BeforeRetry, former: Former) async throws {
        let h = try await makeAccount(.sqlite, former)
        let (asked, store) = (Asked(), HeldStore(h.store))
        let window = await Window(try await Self.encryptedSession(h, asked, store: store))
        let command = try #require(await window.model.command(for: try await window.ask()))
        await store.hold.arm()
        let writing = Task {
            let isSet = await window.model.schedule(command)
            await store.hold.skip()
            return isSet
        }
        // The question was answered, and the write waits for the database.
        try await store.hold.reached()
        #expect(await asked.requests.count == 1)
        await store.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
        #expect(await writing.value == false)
        #expect(window.undo.failure?.canRetry == true)
        #expect(try await h.outbox().isEmpty)

        let noted = Noted()
        let takeOver: @Sendable () async throws -> Void = {
            try await self.restore(h, former, as: .theirs, in: window)
            try await self.note(h, in: noted)
        }
        switch event {
        case .nothing: break
        case .restored: try await takeOver()
        case .restoredWhileAsked: await asked.duringNext(takeOver)
        }
        await window.undo.retry()

        #expect(await asked.requests.count == (event == .restored ? 1 : 2))
        if event == .nothing {
            #expect(try await h.outbox().map(\.field) == ["due"])
            #expect(try await recorded(h).count == 1)
            #expect(try await h.task("paint")?.due != .allDay(Self.today))
        } else {
            await window.repository.flush()
            let before = try #require(noted.written)
            #expect(try await written(h) == before)
            #expect(try await recorded(h).isEmpty)
            #expect(window.undo.toast == nil)
        }
    }

    @Test("Declining in an encrypted account sets nothing and reports no failure", arguments: Former.allCases)
    func encryptedDeclined(former: Former) async throws {
        let h = try await makeAccount(.sqlite, former)
        let asked = Asked()
        let window = await Window(try await Self.encryptedSession(h, asked))
        let before = try await written(h)
        await asked.duringNext(answering: false)

        #expect(await window.confirm(try await window.ask()) == false)
        #expect(window.undo.failure == nil && window.undo.toast == nil)
        await window.repository.flush()
        #expect(try await written(h) == before)

        #expect(await window.confirm(try await window.ask()))
        #expect(await asked.requests.count == 2)
        #expect(try await h.task("paint")?.due != .allDay(Self.today))
    }

    @Test("The question shows the time, and is refused when the account closes before the answer")
    func encryptedClosed() async throws {
        let h = try await makeAccount(.sqlite, .others)
        let (prompt, screen) = (SharedDisclosurePrompt(), UUID())
        prompt.attach(screen)
        let window = await Window(try await Self.encryptedSession(h, prompt))
        let proposal = try await window.ask()
        let before = try await written(h)
        let writing = Task { await window.confirm(proposal) }
        var shown: SharedDisclosurePrompt.Presentation?
        // A refusal without a question ends the wait, too.
        for await (presentation, isRefused) in Observations({ @MainActor in
            (prompt.presentation(in: screen), window.undo.failure != nil)
        }) {
            shown = presentation
            if presentation != nil || isRefused { break }
        }
        let question = try #require(shown)
        #expect(question.title == "Paint" && question.project == "Reno" && question.changesDate)
        #expect(question.due?.time != nil && question.isTextEdit)
        #expect(try await written(h) == before)

        // Locking, signing out and switching the account close the prompt.
        prompt.close()
        prompt.answer(question, confirmed: true)
        #expect(await writing.value == false)
        #expect(window.undo.failure == nil && window.undo.toast == nil)
        await window.repository.flush()
        #expect(try await written(h) == before)
    }
    #endif
}
