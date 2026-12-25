import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a menu, a sheet or the command palette shows the projects, or has one picked, and only then
/// a server restore puts another owner's under the same ID, with the same values. What the user picks
/// there still means the earlier one, also once the window has heard of the restore.
/// Synthetic data only.
@Suite("A move into a project that was shown before a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreShownTargetTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Course = LiveRestoreOpenDetailTests.Course
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let moves = LiveRestoreListMoveTests()

    // MARK: - What the window shows

    /// The project as a menu, a sheet or the palette lists it.
    private static func row(_ project: ProjectID = "reno", in window: Window) throws -> ProjectRow {
        try #require(window.lists.moveTargets.first { $0.id == project })
    }

    /// Where the projects are shown.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The menu and the sheets of one task.
        case one
        /// The same for a selection.
        case several
        /// The menu above an open task, and Move to Project… for it.
        case detail
        /// The sidebar, under a drag of one task or of several.
        case drop, dropSeveral
        var testDescription: String { rawValue }
        var tasks: [TaskID] { way == .selection ? ["milk", "eggs"] : ["milk"] }
        /// A way of the lists that moves the same tasks.
        var way: Lists.Way { self == .several || self == .dropSeveral ? .selection : .list }
        static let lists: [Place] = [.one, .several, .drop, .dropSeveral]
    }

    /// The tasks and the project as the window showed them, until the user picks it.
    private struct Shown {
        let place: Place
        let window: Window
        let tasks: [TaskItem]
        let row: ProjectRow
        let detail: TaskDetailModel?
        let run: Task<Void, Never>?

        @MainActor
        init(_ place: Place, in window: Window, _ project: ProjectID = "reno") async throws {
            self.place = place
            self.window = window
            tasks = window.lists.inbox.tasks.filter { place.tasks.contains($0.id) }
            try #require(tasks.count == place.tasks.count)
            row = try LiveRestoreShownTargetTests.row(project, in: window)
            detail = place == .detail ? window.lists.detailModel("milk") : nil
            run = detail.map { detail in Task { await detail.run() } }
            if let detail { try #require(await Account.eventually { detail.phase == .loaded }) }
        }

        @MainActor
        func pick() async {
            switch place {
            case .one: _ = await window.lists.move(tasks[0], to: row.shown)
            case .several: _ = await window.lists.moveAll(tasks, to: row.shown)
            case .detail: await detail?.move(to: row.shown)
            case .drop: _ = await window.lists.drop(tasks[0], on: row.shown)
            case .dropSeveral: _ = await window.lists.drop(tasks, on: row.shown)
            }
        }

        /// The open task knows of the restore as well.
        @MainActor
        func hearsOfRestore(_ h: Harness) async throws {
            guard let detail else { return }
            let mark = try await h.repository.restoreMark()
            try #require(await Account.eventually { detail.shownTask.mark == mark })
        }

        func close() { run?.cancel() }
    }

    // MARK: - Whose project it is

    /// How another owner's project gets the ID.
    enum Start: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case memberFirstAnswer, memberAfterGap, ownFirstAnswer, ownAfterGap
        var testDescription: String { rawValue }
        var owner: String { self == .memberFirstAnswer || self == .memberAfterGap ? "u-first" : "u-me" }

        @MainActor
        func takeOver(_ h: Harness, hearing repository: LiveRepository? = nil) async throws {
            let isLate = self == .memberAfterGap || self == .ownAfterGap
            try await Account.takeOver(h, isLate ? .afterGap : .firstAnswer, hearing: repository)
        }
    }

    /// The row looks the same as before.
    private func expectSameLook(
        _ shown: Shown, _ note: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let now = try Self.row(shown.row.id, in: shown.window)
        #expect(now.project == shown.row.project, note, sourceLocation: sourceLocation)
        #expect(now.depth == shown.row.depth, note, sourceLocation: sourceLocation)
    }

    /// The user picks the project where the window shows it now.
    private func expectMovesWhenPickedAgain(
        _ h: Harness, _ place: Place, _ window: Window, _ note: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        try await shown.hearsOfRestore(h)
        await shown.pick()
        try await moves.expectMoved(h, place.way, window, note, sourceLocation: sourceLocation)
    }

    // MARK: - Shown before, picked after

    @Test(
        "A project shown before the restore isn't the next owner's once the window has heard of it",
        arguments: Place.allCases, Start.allCases)
    func heard(_ place: Place, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            try await start.takeOver(h)
            try await window.showsStored()
            try await shown.hearsOfRestore(h)
            try expectSameLook(shown, note)
            let before = try await Written(h)

            await shown.pick()

            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenPickedAgain(h, place, window, note)
        }
    }

    /// Taken away and listed again within one update: no update of the window is without the project.
    @Test(
        "A project that came back as the next owner's within one update isn't the one shown before",
        arguments: Place.allCases, Start.allCases)
    func withinOneUpdate(_ place: Place, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            await window.cover()
            try await start.takeOver(h)
            try expectSameLook(shown, note)
            try await window.uncover()
            try await shown.hearsOfRestore(h)
            try expectSameLook(shown, note)
            let before = try await Written(h)

            await shown.pick()

            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenPickedAgain(h, place, window, note)
        }
    }

    /// The projects, the undo history and an open task each hear of a restore by themselves.
    @Test(
        "A project shown before the restore isn't the next owner's when only a part of the window has heard of it",
        arguments: Place.allCases, Start.allCases)
    func halfHeard(_ place: Place, _ start: Start) async throws {
        for hearsOfProjects in [true, false] {
            let note: Comment = "the projects: \(hearsOfProjects)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            await window.cover()
            // The open task hasn't heard of it either, or it is what has.
            if hearsOfProjects {
                shown.close()
                await shown.run?.value
            }
            try await start.takeOver(h)
            if !hearsOfProjects { try await shown.hearsOfRestore(h) }
            let mark = try await h.repository.restoreMark()
            let lists = window.lists
            let run = Task { if hearsOfProjects { await lists.projects.run() } else { await lists.undo.followReach() } }
            defer { run.cancel() }
            try #require(
                await Account.eventually { (hearsOfProjects ? lists.projects.mark : lists.undo.restoreMark) == mark })
            #expect((hearsOfProjects ? lists.undo.restoreMark : lists.projects.mark) != mark, note)
            let before = try await Written(h)

            await shown.pick()

            try await moves.expectNotMoved(h, since: before, window, note)
            // What the projects show now is the next owner's, whatever else has heard of it.
            guard hearsOfProjects, place != .detail else { continue }
            try await expectMovesWhenPickedAgain(h, place, window, note)
        }
    }

    /// The window no longer lists it when the user picks it, and the next owner's comes afterwards.
    @Test(
        "While the shown project is gone nothing is moved, the user is told, and Retry isn't offered",
        arguments: [Place.one, .several, .detail], ["u-first", "u-me"])
    func gone(_ place: Place, owner: String) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        if owner == "u-me" { try await Account.restoreServer(h, .nothing) } else { try await Account.loseProject(h) }
        try await window.showsStored()
        try await shown.hearsOfRestore(h)
        #expect(!window.lists.moveTargets.contains { $0.id == "reno" })
        let gone = try await Written(h)

        await shown.pick()

        #expect(try await Written(h) == gone)
        #expect(window.undo.failure?.reason == .conflict)
        #expect(window.undo.failure?.canRetry == false)

        try await Account.list(h, owner: "u-other")
        try await window.showsStored()
        try await shown.hearsOfRestore(h)
        let before = try await Written(h)
        await window.undo.retry()
        window.undo.dismissFailure()
        await shown.pick()
        try await moves.expectNotMoved(h, since: before, window)
        try await expectMovesWhenPickedAgain(h, place, window, "again")
    }

    // MARK: - The write

    /// Nobody has the project when the user picks it, and the next owner's comes before the move is written.
    @Test(
        "A project that was gone when it was picked isn't the next owner's that comes before the write",
        arguments: [Place.one, .several, .detail], ["u-first", "u-me"])
    func goneUntilWrite(_ place: Place, owner: String) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: owner)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        if owner == "u-me" { try await Account.restoreServer(h, .nothing) } else { try await Account.loseProject(h) }
        try await window.showsStored()
        try await shown.hearsOfRestore(h)
        await held.reads.arm()
        let moving = Task { await shown.pick() }
        try await held.reads.reached()
        try await Account.list(h, owner: "u-other")
        let before = try await Written(h)
        await held.reads.release()
        await moving.value

        // Somebody else's can also come back as it was, so only the write tells that it didn't.
        #expect(window.undo.failure?.reason == (owner == "u-me" ? .conflict : nil))
        #expect(window.undo.failure?.canRetry != true)
        window.undo.dismissFailure()
        try await moves.expectNotMoved(h, since: before, window)
    }

    @Test(
        "A project that the window still shows isn't the next owner's right before the write",
        arguments: Place.allCases, Start.allCases)
    func beforeWrite(_ place: Place, _ start: Start) async throws {
        for decisions in 0...1 {
            let note: Comment = "\(decisions)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            await held.hold.arm(skipping: decisions)
            let moving = Task { await shown.pick() }
            try await held.hold.reached()
            try await start.takeOver(h)
            let before = try await Written(h)
            await held.hold.release()
            await moving.value
            try await moves.expectNotMoved(h, since: before, window, note)
            try await window.showsStored()
            try await expectMovesWhenPickedAgain(h, place, window, note)
        }
    }

    #if canImport(CryptoKit)
    @Test(
        "An encrypted account isn't asked about the next owner of a project that was shown before the restore",
        arguments: Place.allCases, Start.allCases)
    func encrypted(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        try await start.takeOver(h, hearing: repository)
        try await window.showsStored()
        try await shown.hearsOfRestore(h)

        await shown.pick()

        #expect(await asked.count == 0)
        #expect(try await h.outbox().isEmpty)
        try await moves.expectPrivate(h)
        moves.expectNothingOffered(window, at: #_sourceLocation)

        // The next owner's project is asked about by itself.
        let again = try await Shown(place, in: window)
        defer { again.close() }
        try await again.hearsOfRestore(h)
        await again.pick()
        #expect(await asked.count == place.tasks.count)
        #expect(window.undo.failure == nil)
        #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk"))
    }

    @Test(
        "An answer given for the shown project doesn't put a task into its next owner's",
        arguments: Place.allCases, [Start.memberFirstAnswer, .memberAfterGap])
    func duringQuestion(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        await asked.duringNext { try await start.takeOver(h, hearing: repository) }

        await shown.pick()

        #expect(await asked.count == 1)
        #expect(try await h.outbox().isEmpty)
        try await moves.expectPrivate(h)
        moves.expectNothingOffered(window, at: #_sourceLocation)
    }
    #endif

    // MARK: - Retry

    @Test(
        "Retry doesn't move a task into the shown project once another owner has it",
        arguments: Place.allCases, Start.allCases)
    func retry(_ place: Place, _ start: Start) async throws {
        for isHeard in [true, false] {
            let note: Comment = "heard: \(isHeard)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            // Every task's write fails.
            await held.hold.arm(skipping: 1)
            let moving = Task { await shown.pick() }
            for index in place.tasks.indices {
                try await held.hold.reached()
                if index + 1 < place.tasks.count { await held.hold.arm(skipping: 1) }
                await held.hold.release(failing: AppError.offline)
            }
            await moving.value
            try #require(window.undo.failure?.canRetry == true)

            try await start.takeOver(h)
            if isHeard {
                try await window.showsStored()
                try await shown.hearsOfRestore(h)
            }
            let before = try await Written(h)
            await window.undo.retry()
            try await moves.expectNotMoved(h, since: before, window, note)
        }
    }

    // MARK: - What still works

    @Test(
        "A project shown before the restore takes the task when it has the same owner after it",
        arguments: Place.allCases, Course.allCases)
    func sameOwner(_ place: Place, _ course: Course) async throws {
        for (kind, owner) in [(StoreKind.inMemory, "u-first"), (.sqlite, "u-first"), (.sqlite, "u-other")] {
            let note: Comment = "\(kind), \(owner)"
            let h = try await Lists.makeAccount(kind)
            if owner != "u-first" { try await Account.takeOver(h, .afterGap, owner: owner) }
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let shown = try await Shown(place, in: window)
            defer { shown.close() }
            await window.cover()
            try await Account.takeOver(h, course, owner: owner, generation: 3)
            try await window.uncover()
            try await shown.hearsOfRestore(h)
            // Nothing of the restore is about it, so what was highlighted stays so.
            #expect(try Self.row(in: window) == shown.row, note)
            await shown.pick()
            try await moves.expectMoved(h, place.way, window, note)
        }
    }

    @Test("The account's own project takes the task when it is back", arguments: Place.allCases)
    func ownIsBack(_ place: Place) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let shown = try await Shown(place, in: window)
        defer { shown.close() }
        try await Start.ownAfterGap.takeOver(h)
        try await window.showsStored()
        #expect(try Self.row(in: window) != shown.row)
        try await Account.bringBack(h)
        try await window.showsStored()
        try await shown.hearsOfRestore(h)
        await shown.pick()
        try await moves.expectMoved(h, place.way, window)
    }

    @Test(
        "Another project shown before the restore takes the task, also by Retry",
        arguments: Place.allCases, Start.allCases)
    func elsewhere(_ place: Place, _ start: Start) async throws {
        for isRetried in [false, true] {
            let note: Comment = "retried: \(isRetried)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let shown = try await Shown(place, in: window, "garden")
            defer { shown.close() }
            try await start.takeOver(h)
            try await window.showsStored()
            try await shown.hearsOfRestore(h)
            #expect(try Self.row("garden", in: window) == shown.row, note)
            if isRetried {
                await held.hold.arm()
                let moving = Task { await shown.pick() }
                try await held.hold.reached()
                await held.hold.release(failing: AppError.offline)
                await moving.value
                try #require(window.undo.failure?.canRetry == true)
                await window.undo.retry()
            } else {
                await shown.pick()
            }
            // Of several tasks one was stored at once.
            if isRetried, place.tasks.count > 1 {
                #expect(window.undo.failure == nil, note)
                try await Account.settle(h)
                let titles = Lists.titlesOnServer(h, in: "garden").filter(["Milk", "Eggs"].contains)
                #expect(titles == ["Eggs", "Milk"], note)
            } else {
                try await moves.expectMoved(h, place.way, window, into: "garden", note)
            }
        }
    }
}
