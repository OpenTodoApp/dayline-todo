import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: tasks moved into a project from a list, several at once or by drag and drop. A server
/// restore can put another owner's project under the ID of the chosen one before the move is written.
/// The account's private tasks must not go there, and what the user chooses after that must.
/// Synthetic data only.
@Suite("A move from a list after a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreListMoveTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Course = LiveRestoreOpenDetailTests.Course
    typealias Written = LiveRestoreOpenDetailTests.Written

    // MARK: - The window

    /// A window as the iPhone, the iPad and the Mac have it: the lists of the chosen workspace, and
    /// the screen of `reno`.
    @MainActor
    final class Window {
        let lists: TaskLists
        let reno: ProjectSectionsModel
        private let repository: LiveRepository
        private var runs: [Task<Void, Never>] = []

        init(_ repository: LiveRepository) async throws {
            self.repository = repository
            lists = TaskLists(
                repository: WorkspaceScopedRepository(
                    base: repository,
                    selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore())),
                toastDuration: .seconds(60), now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
            reno = lists.projectSectionsModel("reno", calendar: Fixtures.referenceCalendar)
            try await uncover()
        }

        var undo: UndoCoordinator { lists.undo }

        /// The lists show what is stored now, and the window has heard of every restore.
        func showsStored() async throws {
            let mark = try await repository.restoreMark()
            let projects = Set(try await repository.currentProjects().map(\.id))
            let inbox = try await repository.store.inboxSnapshot().map(\.id)
            let tasks = try await repository.store.projectSnapshot("reno").map(\.id)
            let isShown = await LiveRestoreOpenDetailTests.eventually {
                self.undo.restoreMark == mark && self.lists.projects.mark == mark
                    && Set(self.lists.projects.projects.map(\.id)) == projects
                    && self.lists.inbox.tasks.map(\.id) == inbox && Set(self.reno.tasks.map(\.id)) == Set(tasks)
                    && !self.lists.team.isReadOnly("reno")
            }
            try #require(isShown)
        }

        /// The screens hear of nothing any more.
        func cover() async {
            for run in runs { run.cancel() }
            for run in runs { await run.value }
        }

        /// The screens follow the store, from what it has now: what came and went meanwhile, they never see.
        func uncover() async throws {
            runs = [Task { [lists] in await lists.run() }, Task { [reno] in await reno.run() }]
            try await showsStored()
        }

        func close() {
            for run in runs { run.cancel() }
        }
    }

    // MARK: - The ways

    /// How the lists move the private tasks of the Inbox into a project.
    enum Way: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Move to Project on a row.
        case list
        /// The same for a selection.
        case selection
        /// Drag and drop: on the project in the sidebar, on a heading of it and between its rows. The
        /// iPhone and the iPad drag one task, the Mac all selected ones.
        case dropOnProject, dropAllOnProject
        case dropOnHeading, dropAllOnHeading
        case dropAmongRows, dropAllAmongRows
        /// A task of the project is among the dragged ones.
        case dropMixed
        var testDescription: String { rawValue }

        /// Those that move one task.
        static let single: [Way] = [.list, .dropOnProject, .dropOnHeading, .dropAmongRows]
        /// Those that name the project alone.
        static let anywhere: [Way] = [.list, .selection, .dropOnProject, .dropAllOnProject]

        /// The private tasks it moves.
        var tasks: [TaskID] { Self.single.contains(self) || self == .dropMixed ? ["milk"] : ["milk", "eggs"] }

        /// How often it reads the store before it writes.
        var reads: Int {
            switch self {
            case .list, .dropMixed: self == .list ? 1 : 2
            case .selection: 2
            case .dropOnProject: 2
            case .dropAllOnProject: 3
            // The project is looked up again for a task of another one.
            case .dropOnHeading, .dropAmongRows: 3
            case .dropAllOnHeading, .dropAllAmongRows: 4
            }
        }

        /// Moves the tasks as the lists show them.
        @MainActor
        @discardableResult
        func perform(in window: Window, into project: ProjectID = "reno") async -> Bool {
            let lists = window.lists
            let chosen = lists.inbox.tasks.filter { tasks.contains($0.id) }
            guard chosen.count == tasks.count else {
                Issue.record("The Inbox shows \(lists.inbox.tasks.map(\.id))")
                return false
            }
            let rows = window.reno.sections.first { $0.section == nil }?.tasks ?? []
            let heading = TaskListHeading.section(project, nil)
            let shown = lists.projects.shown(project)
            return switch self {
            case .list: await lists.move(chosen[0], to: shown)
            case .selection: await lists.moveAll(chosen, to: shown).succeeded
            case .dropOnProject: await lists.drop(chosen[0], on: shown)
            case .dropAllOnProject: await lists.drop(chosen, on: shown)
            case .dropOnHeading: await lists.drop(chosen[0], onHeading: heading, list: rows)
            case .dropAllOnHeading: await lists.drop(chosen, onHeading: heading, list: rows)
            case .dropAmongRows: await lists.drop(chosen[0], at: 1, in: rows, heading: heading)
            case .dropAllAmongRows: await lists.drop(chosen, at: 1, in: rows, heading: heading)
            // The first row stays where it is.
            case .dropMixed: await lists.drop(rows.prefix(1) + chosen, at: 0, in: rows, heading: heading)
            }
        }
    }

    // MARK: - The account

    /// ``LiveRestoreOpenDetailTests/makeAccount(_:owner:)`` with another private task.
    /// - Parameter owner: whose `reno` is.
    static func makeAccount(_ kind: StoreKind, owner: String = "u-first") async throws -> Harness {
        let h = try await Account.makeAccount(kind, owner: owner)
        h.server.seed(TaskItem(id: "eggs", title: "Eggs", createdAt: Account.created.addingTimeInterval(60)), ts: 2)
        try await Account.settle(h)
        try #require(try await h.store.inboxSnapshot().map(\.id) == ["milk", "eggs"])
        return h
    }

    /// Another session of the account, on `held`. The lists show days, and the clock stands still.
    static func session(_ h: Harness, _ held: HeldStore? = nil) -> LiveRepository {
        LiveRepository(
            store: held ?? h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me")
    }

    /// Performs `way` in `window`, and `meanwhile` right before the write that comes after `decisions`
    /// others.
    private func perform(
        _ way: Way, in window: Window, on held: HeldStore, decisions: Int, into project: ProjectID = "reno",
        meanwhile: () async throws -> Void
    ) async throws {
        await held.hold.arm(skipping: decisions)
        let moving = Task { _ = await way.perform(in: window, into: project) }
        try await held.hold.reached()
        try await meanwhile()
        await held.hold.release()
        await moving.value
    }

    /// The titles of the tasks that the server has in `project`.
    static func titlesOnServer(_ h: Harness, in project: String = "reno") -> [String] {
        h.server.taskIDs.compactMap { id in
            let task = h.server.entity("task", id)
            guard task?["project_id"] == .string(project), case let .string(title)? = task?["title"] else { return nil }
            return title
        }.sorted()
    }

    func expectNothingOffered(_ window: Window, _ note: Comment? = nil, at location: SourceLocation) {
        #expect(window.undo.failure == nil, note, sourceLocation: location)
        #expect(window.undo.latestUndo == nil, note, sourceLocation: location)
    }

    /// Nothing changed since `before`, nothing is offered, and the server gets nothing.
    func expectNotMoved(
        _ h: Harness, since before: Written, _ window: Window, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        expectNothingOffered(window, note, at: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
        try await expectPrivate(h, note, sourceLocation: sourceLocation)
    }

    /// The private tasks are where they were, here and on the server.
    func expectPrivate(
        _ h: Harness, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(
            try await h.store.inboxSnapshot().map(\.title) == ["Milk", "Eggs"], note, sourceLocation: sourceLocation)
        let titles = Self.titlesOnServer(h)
        #expect(!titles.contains("Milk") && !titles.contains("Eggs"), note, sourceLocation: sourceLocation)
    }

    /// The user chooses the project once more, in a window that shows whose it is now.
    private func expectMovesWhenChosenAgain(
        _ h: Harness, _ way: Way, _ window: Window, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await window.showsStored()
        #expect(await way.perform(in: window), note, sourceLocation: sourceLocation)
        try await expectMoved(h, way, window, note, sourceLocation: sourceLocation)
    }

    /// The tasks are in the project once, here and on the server, and Undo is on offer.
    func expectMoved(
        _ h: Harness, _ way: Way, _ window: Window, into project: ProjectID = "reno", _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(window.undo.failure == nil, note, sourceLocation: sourceLocation)
        #expect(window.undo.latestUndo != nil, note, sourceLocation: sourceLocation)
        try await Account.settle(h)
        let titles = way.tasks.map { $0 == "milk" ? "Milk" : "Eggs" }.sorted()
        let here = try await h.store.projectSnapshot(project).map(\.title).filter(["Milk", "Eggs"].contains)
        #expect(here.sorted() == titles, note, sourceLocation: sourceLocation)
        let there = Self.titlesOnServer(h, in: project.rawValue).filter(["Milk", "Eggs"].contains)
        #expect(there == titles, note, sourceLocation: sourceLocation)
        #expect(
            try await h.store.inboxSnapshot().map(\.id) == ["milk", "eggs"].filter { !way.tasks.contains($0) }, note,
            sourceLocation: sourceLocation)
    }

    // MARK: - Another owner's by the time it is written

    @Test(
        "A task isn't moved into the chosen project that gets another owner right before the write",
        arguments: Way.allCases, Course.allCases)
    func beforeWrite(_ way: Way, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            // Before the repository looks whether the move crosses sharing scopes, and before it writes.
            for decisions in 0...1 {
                let note: Comment = "\(kind), \(decisions)"
                let h = try await Self.makeAccount(kind)
                let held = HeldStore(h.store)
                let window = try await Window(Self.session(h, held))
                defer { window.close() }
                var before = try await Written(h)
                try await perform(way, in: window, on: held, decisions: decisions) {
                    try await Account.takeOver(h, course)
                    before = try await Written(h)
                }
                try await expectNotMoved(h, since: before, window, note)
                try await expectMovesWhenChosenAgain(h, way, window, note)
            }
        }
    }

    /// The window has heard of the new owner by the time of the write, but the user chose before.
    @Test(
        "A task isn't moved into the chosen project that gets another owner while the move is prepared",
        arguments: Way.allCases, Course.allCases)
    func whileReading(_ way: Way, _ course: Course) async throws {
        for reads in 0..<way.reads {
            let note: Comment = "\(reads)"
            let h = try await Self.makeAccount(.sqlite)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            await held.reads.arm(skipping: reads)
            let moving = Task { _ = await way.perform(in: window) }
            try await held.reads.reached()
            try await Account.takeOver(h, course)
            try await window.showsStored()
            let before = try await Written(h)
            await held.reads.release()
            await moving.value
            try await expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenChosenAgain(h, way, window, note)
        }
    }

    @Test(
        "A window that hasn't heard of the next owner doesn't move its tasks there",
        arguments: Way.allCases, Course.allCases)
    func covered(_ way: Way, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            let covered = try await Window(Self.session(h))
            await covered.cover()
            try await Account.takeOver(h, course)
            let before = try await Written(h)
            await way.perform(in: covered)
            try await expectNotMoved(h, since: before, covered, "\(kind)")

            // As after a relaunch: what is chosen there is the next owner's.
            let window = try await Window(Self.session(h))
            defer { window.close() }
            try await expectMovesWhenChosenAgain(h, way, window, "\(kind)")
        }
    }

    /// As a drop in the app: the dragged tasks are looked up before the lists get them.
    @Test(
        "A dropped task isn't moved into the project that gets another owner while it is looked up",
        arguments: [Way.dropOnProject, .dropAllOnProject, .dropOnHeading, .dropAllOnHeading], Course.allCases)
    func whileLookingUp(_ way: Way, _ course: Course) async throws {
        // Each dragged task, and the projects that they are in.
        for reads in 0...way.tasks.count {
            let note: Comment = "\(reads)"
            let h = try await Self.makeAccount(.sqlite)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            let lists = window.lists
            let refs = way.tasks.map { lists.ref($0) }
            await held.reads.arm(skipping: reads)
            let dropping = Task {
                await window.undo.asChosenNow {
                    #expect(await lists.droppedTasks(refs).map(\.id) == way.tasks, note)
                    await way.perform(in: window)
                }
            }
            try await held.reads.reached()
            try await Account.takeOver(h, course)
            try await window.showsStored()
            let before = try await Written(h)
            await held.reads.release()
            await dropping.value
            try await expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenChosenAgain(h, way, window, note)
        }
    }

    @Test("The second of two tasks stays when the project gets another owner between them", arguments: Course.allCases)
    func betweenTwo(_ course: Course) async throws {
        for way in [Way.selection, .dropAllOnProject] {
            for decisions in 2...3 {
                let h = try await Self.makeAccount(.sqlite)
                let held = HeldStore(h.store)
                let window = try await Window(Self.session(h, held))
                defer { window.close() }
                try await perform(way, in: window, on: held, decisions: decisions) {
                    #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk"))
                    try await Account.takeOver(h, course)
                }
                await h.repository.flush()
                #expect(try await h.task("eggs")?.projectID == nil, "\(way), \(decisions)")
                #expect(!Self.titlesOnServer(h).contains("Eggs"), "\(way), \(decisions)")
                expectNothingOffered(window, "\(way), \(decisions)", at: #_sourceLocation)
            }
        }
    }

    @Test(
        "A task isn't moved into another owner's project under the ID of the account's own",
        arguments: Way.allCases, StoreKind.allCases)
    func ownTwin(_ way: Way, _ kind: StoreKind) async throws {
        for decisions in 0...1 {
            let h = try await Self.makeAccount(kind, owner: "u-me")
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            var before = try await Written(h)
            try await perform(way, in: window, on: held, decisions: decisions) {
                try await Account.restoreServer(h, .twin)
                before = try await Written(h)
            }
            try await expectNotMoved(h, since: before, window, "\(decisions)")
            // The account's own is still kept aside.
            try await expectMovesWhenChosenAgain(h, way, window, "\(decisions)")
        }
    }

    /// A section of the project is chosen there, for a task that is the other owner's by then too.
    @Test(
        "A task isn't dropped on a heading of the project that gets another owner before the write",
        arguments: Course.allCases, [false, true])
    func anotherHeading(_ course: Course, isSeveral: Bool) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            func writeSection() {
                h.server.write("section", "walls", "name", .string("Walls"), ts: 2)
                h.server.write("section", "walls", "project_id", .string("reno"), ts: 2)
            }
            writeSection()
            try await Account.settle(h)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            let heading = TaskListHeading.section("reno", "walls")
            func drop() async -> Bool {
                let chosen = window.reno.tasks.filter { ["paint", "bins"].contains($0.id) }
                return await window.lists.drop(isSeveral ? chosen : [chosen[0]], onHeading: heading, list: [])
            }
            await held.hold.arm()
            let dropping = Task { _ = await drop() }
            try await held.hold.reached()
            try await Account.takeOver(h, course)
            writeSection()
            try await Account.settle(h)
            let before = try await Written(h)
            await held.hold.release()
            await dropping.value
            try await expectNotMoved(h, since: before, window, "\(kind)")

            try await window.showsStored()
            #expect(await drop(), "\(kind)")
            #expect(window.undo.failure == nil, "\(kind)")
            #expect(try await h.store.projectSnapshot("reno").contains { $0.sectionID == "walls" }, "\(kind)")
        }
    }

    #if canImport(CryptoKit)
    @Test(
        "An answer given for the chosen project doesn't put a task of a list into its next owner's",
        arguments: Way.allCases, Course.allCases)
    func encrypted(_ way: Way, _ course: Course) async throws {
        let h = try await Self.makeAccount(.sqlite)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        await asked.duringNext { try await Account.takeOver(h, course, hearing: repository) }
        await way.perform(in: window)

        #expect(await asked.count == 1)
        #expect(try await h.outbox().isEmpty)
        try await expectPrivate(h)
        expectNothingOffered(window, at: #_sourceLocation)

        // The next owner's project is asked about by itself.
        try await window.showsStored()
        #expect(await way.perform(in: window))
        #expect(await asked.count == 1 + way.tasks.count)
        #expect(window.undo.failure == nil)
        #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk"))
    }
    #endif

    // MARK: - Retry

    @Test(
        "Retry doesn't move a task of a list into the project that has another owner since the choice",
        arguments: Way.single, Course.allCases)
    func retry(_ way: Way, _ course: Course) async throws {
        for (kind, isLate) in [(StoreKind.inMemory, true), (.sqlite, true), (.sqlite, false)] {
            let note: Comment = "\(kind), \(isLate)"
            let h = try await Self.makeAccount(kind)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            await held.hold.arm(skipping: 1)
            let moving = Task { _ = await way.perform(in: window) }
            try await held.hold.reached()
            await held.hold.release(failing: AppError.offline)
            await moving.value
            try #require(window.undo.failure?.canRetry == true)

            var before: Written
            if isLate {
                await held.hold.arm(skipping: 1)
                let retrying = Task { await window.undo.retry() }
                try await held.hold.reached()
                try await Account.takeOver(h, course)
                before = try await Written(h)
                await held.hold.release()
                await retrying.value
            } else {
                try await Account.takeOver(h, course)
                before = try await Written(h)
                await window.undo.retry()
            }
            try await expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenChosenAgain(h, way, window, note)
        }
    }

    /// The subtasks couldn't be read, so nothing was tried. The window heard of the next owner before.
    @Test(
        "Retry of a move that was never tried knows when the project was chosen",
        arguments: Way.allCases.filter { $0 != .dropMixed }, Course.allCases)
    func retryOfUnread(_ way: Way, _ course: Course) async throws {
        let h = try await Self.makeAccount(.sqlite)
        let held = HeldStore(h.store)
        let window = try await Window(Self.session(h, held))
        defer { window.close() }
        await held.reads.arm(skipping: way.reads - way.tasks.count)
        let moving = Task { _ = await way.perform(in: window) }
        try await held.reads.reached()
        try await Account.takeOver(h, course)
        try await window.showsStored()
        let before = try await Written(h)
        await held.reads.release(failing: AppError.offline)
        await moving.value
        await window.undo.retry()
        try await expectNotMoved(h, since: before, window)
        try await expectMovesWhenChosenAgain(h, way, window)
    }

    // MARK: - What still works

    @Test(
        "While the chosen project is gone nothing is moved, and the user is told as before",
        arguments: Way.allCases, ["u-first", "u-me"])
    func inTheGap(_ way: Way, owner: String) async throws {
        for decisions in 0...1 {
            let note: Comment = "\(decisions)"
            let h = try await Self.makeAccount(.sqlite, owner: owner)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            var gone = try await Written(h)
            try await perform(way, in: window, on: held, decisions: decisions) {
                if owner == "u-me" {
                    try await Account.restoreServer(h, .nothing)
                } else {
                    try await Account.loseProject(h)
                }
                gone = try await Written(h)
            }
            #expect(try await Written(h) == gone, note)
            #expect(window.undo.failure?.reason == .conflict, note)
            #expect(window.undo.failure?.canRetry == false, note)

            try await Account.list(h, owner: "u-other")
            let before = try await Written(h)
            await window.undo.retry()
            window.undo.dismissFailure()
            try await expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenChosenAgain(h, way, window, note)
        }
    }

    @Test(
        "A task is moved when the chosen project has the same owner after the restore",
        arguments: Way.allCases, Course.allCases)
    func sameOwner(_ way: Way, _ course: Course) async throws {
        // Of the first owner, or of the next one after the project was taken over.
        for (kind, owner) in [(StoreKind.inMemory, "u-first"), (.sqlite, "u-first"), (.sqlite, "u-other")] {
            let h = try await Self.makeAccount(kind)
            if owner != "u-first" { try await Account.takeOver(h, .afterGap, owner: owner) }
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            try await perform(way, in: window, on: held, decisions: 1) {
                try await Account.takeOver(h, course, owner: owner, generation: 3)
            }
            try await expectMoved(h, way, window, "\(kind), \(owner)")
        }
    }

    @Test(
        "A task is moved into another project while that one gets another owner",
        arguments: Way.anywhere, Course.allCases)
    func elsewhere(_ way: Way, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await Self.makeAccount(kind)
            let held = HeldStore(h.store)
            let window = try await Window(Self.session(h, held))
            defer { window.close() }
            // The Mac's sidebar offers it, and nothing of the restore is about it.
            try await perform(way, in: window, on: held, decisions: 1, into: "garden") {
                try await Account.takeOver(h, course)
            }
            try await expectMoved(h, way, window, into: "garden", "\(kind)")
        }
    }
}
