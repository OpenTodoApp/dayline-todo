import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the user holds private tasks over a project while a server restore puts another owner's under
/// its ID, with the same values. The window already shows that one when the user lets go. The tasks must not
/// go there, neither at once nor as a change that waits, and a drag that begins after the restore must work.
/// Every drop runs as the app runs it (`TaskLists.performDrop` in TaskDragItem.swift). Synthetic data only.
@Suite("A drag that is held over a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreDragTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Course = LiveRestoreOpenDetailTests.Course
    typealias Lists = LiveRestoreListMoveTests
    typealias Start = LiveRestoreShownTargetTests.Start
    typealias Way = LiveRestoreListMoveTests.Way
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let moves = LiveRestoreListMoveTests()

    // MARK: - The drag

    /// What the user holds, as the dragged data carries it (`TaskDragItem`).
    struct Drag {
        var refs: [TaskRef]
        var starts: [DragStart]

        /// Begins now.
        @MainActor
        init(_ ids: [TaskID], from window: Window) throws {
            refs = ids.map { window.lists.ref($0) }
            starts = [try JSONDecoder().decode(DragStart.self, from: JSONEncoder().encode(window.lists.dragStart))]
        }

        /// The tasks that `way` drags.
        @MainActor
        init(_ way: Way, from window: Window) throws {
            let first = way == .dropMixed ? LiveRestoreDragTests.rows(in: window).prefix(1).map(\.id) : []
            try self.init(first + way.tasks, from: window)
        }
    }

    /// The rows of the project without a section, as the window shows them.
    private static func rows(in window: Window) -> [TaskItem] {
        window.reno.sections.first { $0.section == nil }?.tasks ?? []
    }

    /// The user lets go of `drag` over `project`, its heading or its rows, as the window shows them now.
    /// - Returns: Whether the lists moved it.
    @discardableResult
    private func release(
        _ drag: Drag, _ way: Way, in window: Window, over project: ProjectID = "reno"
    ) async -> Bool {
        let lists = window.lists
        let shown = lists.projects.shown(project)
        let heading = TaskListHeading.section(project, nil)
        let rows = project == "reno" ? Self.rows(in: window) : []
        return await lists.dropping(since: drag.starts) { () async -> Bool in
            // The iPhone and the iPad take the first task, the Mac all of them.
            if Way.single.contains(way) {
                guard let task = await lists.droppedTask(drag.refs) else { return false }
                switch way {
                case .dropOnProject: return await lists.drop(task, on: shown)
                case .dropOnHeading: return await lists.drop(task, onHeading: heading, list: rows)
                default: return await lists.drop(task, at: 1, in: rows, heading: heading)
                }
            }
            let tasks = await lists.droppedTasks(drag.refs)
            guard !tasks.isEmpty else { return false }
            switch way {
            case .dropAllOnProject: return await lists.drop(tasks, on: shown)
            case .dropAllOnHeading: return await lists.drop(tasks, onHeading: heading, list: rows)
            case .dropMixed: return await lists.drop(tasks, at: 0, in: rows, heading: heading)
            default: return await lists.drop(tasks, at: 1, in: rows, heading: heading)
            }
        }
    }

    /// The user drags the tasks once more, in a window that shows whose project it is now.
    private func expectMovesWhenDraggedAgain(
        _ h: Harness, _ way: Way, _ window: Window, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await window.showsStored()
        let drag = try Drag(way, from: window)
        #expect(await release(drag, way, in: window), note, sourceLocation: sourceLocation)
        try await moves.expectMoved(h, way, window, note, sourceLocation: sourceLocation)
    }

    // MARK: - Held over the restore

    @Test(
        "A drag from before the restore moves nothing into the next owner's project, one from after it does once",
        arguments: Way.drops, Start.allCases)
    func held(_ way: Way, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            try await start.takeOver(h)
            try await window.showsStored()
            #expect(window.lists.acceptsDrop(in: "reno"), "Nothing on screen tells the two projects apart")
            let before = try await Written(h)

            #expect(await !release(drag, way, in: window), note)

            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenDraggedAgain(h, way, window, note)
        }
    }

    /// The first answer after the restore has no project with the ID, and the window shows that.
    @Test(
        "The window seeing the project go and come back under another owner makes no difference",
        arguments: Way.drops, ["u-first", "u-me"])
    func heldOverGap(_ way: Way, owner: String) async throws {
        for kind in StoreKind.allCases {
            let h = try await Lists.makeAccount(kind, owner: owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            if owner == "u-me" {
                try await Account.restoreServer(h, .nothing)
            } else {
                try await Account.loseProject(h)
            }
            try await window.showsStored()
            #expect(!window.lists.acceptsDrop(in: "reno"))
            let gone = try await Written(h)
            // The row under the finger can be a moment older than the store.
            #expect(await !release(drag, way, in: window), "\(kind), gone")
            try await moves.expectNotMoved(h, since: gone, window, "\(kind), gone")

            try await Account.list(h, owner: "u-other")
            try await window.showsStored()
            let before = try await Written(h)
            #expect(await !release(drag, way, in: window), "\(kind)")
            try await moves.expectNotMoved(h, since: before, window, "\(kind)")
            try await expectMovesWhenDraggedAgain(h, way, window, "\(kind)")
        }
    }

    @Test("A window that hasn't heard of the restore moves nothing either", arguments: Way.drops, Start.allCases)
    func unheard(_ way: Way, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let drag = try Drag(way, from: window)
        await window.cover()
        try await start.takeOver(h)
        let before = try await Written(h)

        #expect(await !release(drag, way, in: window))

        try await moves.expectNotMoved(h, since: before, window)
        try await window.uncover()
        try await expectMovesWhenDraggedAgain(h, way, window)
    }

    /// The restore comes after the user has let go: each dragged task, and the projects they are in.
    @Test(
        "A drop isn't moved into the project that gets another owner while the dragged tasks are looked up",
        arguments: [Way.dropOnProject, .dropAllOnProject, .dropOnHeading, .dropAllAmongRows], Course.allCases)
    func whileLookingUp(_ way: Way, _ course: Course) async throws {
        for reads in 0...way.tasks.count {
            let note: Comment = "\(reads)"
            let h = try await Lists.makeAccount(.sqlite)
            let held = HeldStore(h.store)
            let window = try await Window(Lists.session(h, held))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            await held.reads.arm(skipping: reads)
            let dropping = Task { await release(drag, way, in: window) }
            try await held.reads.reached()
            try await Account.takeOver(h, course)
            try await window.showsStored()
            let before = try await Written(h)
            await held.reads.release()
            #expect(await !dropping.value, note)
            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenDraggedAgain(h, way, window, note)
        }
    }

    @Test("A task that joins the drag after the restore doesn't take the earlier one along", arguments: Start.allCases)
    func joined(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        var drag = try Drag(["milk"], from: window)
        try await start.takeOver(h)
        try await window.showsStored()
        let second = try Drag(["eggs"], from: window)
        #expect(second.starts != drag.starts)
        drag.refs += second.refs
        drag.starts += second.starts
        let before = try await Written(h)
        for way in [Way.dropOnProject, .dropAllOnProject] {
            #expect(await !release(drag, way, in: window), "\(way)")
            try await moves.expectNotMoved(h, since: before, window, "\(way)")
        }
    }

    #if canImport(CryptoKit)
    @Test(
        "An encrypted account isn't asked about the next owner's project for a drag from before the restore",
        arguments: Way.drops, Start.allCases)
    func encrypted(_ way: Way, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let drag = try Drag(way, from: window)
        try await start.takeOver(h, hearing: repository)
        try await window.showsStored()

        #expect(await !release(drag, way, in: window))

        #expect(await asked.count == 0)
        #expect(try await h.outbox().isEmpty)
        try await moves.expectPrivate(h)
        moves.expectNothingOffered(window, at: #_sourceLocation)

        // The next owner's project is asked about by itself.
        let again = try Drag(way, from: window)
        #expect(await release(again, way, in: window))
        #expect(await asked.count == way.tasks.count)
        #expect(window.undo.failure == nil)
        #expect(try await h.store.projectSnapshot("reno").map(\.title).contains("Milk"))
    }
    #endif

    // MARK: - Several windows and accounts

    /// The second window was opened after the restore, so it has only ever listed the next owner's project.
    /// The first one is still there, or gone: the user switched to another account and back.
    @Test(
        "A drag from before the restore moves nothing in another window, also when its own is gone",
        arguments: Way.drops, [false, true])
    func intoAnotherWindow(_ way: Way, isClosed: Bool) async throws {
        for start in Start.allCases {
            let note: Comment = "\(start)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let repository = Lists.session(h)
            let source = try await Window(repository)
            defer { source.close() }
            let drag = try Drag(way, from: source)
            if isClosed { source.close() }
            try await start.takeOver(h)
            let target = try await Window(repository)
            defer { target.close() }
            let before = try await Written(h)

            #expect(await !release(drag, way, in: target), note)
            try await moves.expectNotMoved(h, since: before, target, note)

            if !isClosed { try await source.showsStored() }
            let again = try Drag(way, from: isClosed ? target : source)
            #expect(await release(again, way, in: target), note)
            try await moves.expectMoved(h, way, target, note)
        }
    }

    /// The drag began after the restore, but what it is dropped on is what the window showed before.
    @Test(
        "A drag from a window that has heard of the restore moves nothing in one that hasn't",
        arguments: Way.drops, Start.allCases)
    func intoEarlierWindow(_ way: Way, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let repository = Lists.session(h)
        let (source, target) = (try await Window(repository), try await Window(repository))
        defer {
            source.close()
            target.close()
        }
        await target.cover()
        try await start.takeOver(h)
        try await source.showsStored()
        let drag = try Drag(way, from: source)
        let before = try await Written(h)

        #expect(await !release(drag, way, in: target))

        try await moves.expectNotMoved(h, since: before, target)
        try await target.uncover()
        #expect(await release(drag, way, in: target), "The window shows whose it is now")
        try await moves.expectMoved(h, way, target)
    }

    /// The window shows another account by the time of the drop, where the same IDs mean something else.
    @Test("A drag from another account moves nothing, with a restore and without", arguments: Way.drops, [false, true])
    func anotherAccount(_ way: Way, isRestored: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        var drag = try Drag(way, from: window)
        drag.refs = drag.refs.map { TaskRef($0.value, owner: .demo) }
        if isRestored { try await Account.takeOver(h, .firstAnswer) }
        try await window.showsStored()
        let before = try await Written(h)

        #expect(await !release(drag, way, in: window))

        #expect(window.lists.refusedDrop.isShown)
        try await moves.expectNotMoved(h, since: before, window)
    }

    // MARK: - The dragged task

    /// Where a task of the project is dropped.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case inbox, garden, day, rows
        var testDescription: String { rawValue }
    }

    private func release(_ drag: Drag, on place: Place, in window: Window) async -> Bool {
        let lists = window.lists
        let garden = lists.projects.shown("garden")
        let rows = Self.rows(in: window)
        return await lists.dropping(since: drag.starts) { () async -> Bool in
            guard let task = await lists.droppedTask(drag.refs) else { return false }
            switch place {
            case .inbox: return await lists.drop(task, on: nil)
            case .garden: return await lists.drop(task, on: garden)
            case .day: return await lists.drop(task, onDay: Account.today.adding(days: 1))
            case .rows: return await lists.drop(task, at: rows.count, in: rows, heading: .section("reno", nil))
            }
        }
    }

    @Test(
        "The next owner's task isn't changed by a drag of the earlier one that had its ID",
        arguments: Place.allCases, Start.allCases)
    func theirTask(_ place: Place, _ start: Start) async throws {
        for isHeard in [true, false] {
            let note: Comment = "heard: \(isHeard)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(["paint"], from: window)
            if !isHeard { await window.cover() }
            try await start.takeOver(h)
            if isHeard { try await window.showsStored() }
            #expect(try await h.task("paint")?.title == "Paint", note)
            let before = try await Written(h)

            #expect(await !release(drag, on: place, in: window), note)

            try await moves.expectNotMoved(h, since: before, window, note)
            // Dragged as the window shows it now, it is the next owner's that the user means.
            guard isHeard else { continue }
            let again = try Drag(["paint"], from: window)
            #expect(await release(again, on: place, in: window), note)
            #expect(window.undo.failure == nil, note)
        }
    }

    /// The task is there under its ID and isn't deleted, neither here nor on the server. A move to another project
    /// writes a copy and deletes the original, which keeps its project and its title.
    private func expectNotDeleted(
        _ id: TaskID, _ h: Harness, _ note: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let here = try await h.task(id)
        #expect(here?.id == id, note, sourceLocation: sourceLocation)
        #expect(here?.deletedAt == nil, note, sourceLocation: sourceLocation)
        #expect(h.server.taskIDs.contains(id.rawValue), note, sourceLocation: sourceLocation)
        #expect((h.server.task(id)?["deleted_at"] ?? .null) == .null, note, sourceLocation: sourceLocation)
    }

    @Test("Of several dragged tasks, only the account's own go on to another project", arguments: Start.allCases)
    func ownAmongTheirs(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let drag = try Drag(["paint", "milk"], from: window)
        try await start.takeOver(h)
        try await window.showsStored()
        try await expectNotDeleted("paint", h, "before the drop")

        #expect(await release(drag, .dropAllOnProject, in: window, over: "garden"))

        #expect(window.undo.failure == nil)
        try await Account.settle(h)
        #expect(try await h.task("milk")?.projectID == "garden")
        #expect(try await h.task("paint")?.projectID == "reno")
        #expect(Lists.titlesOnServer(h, in: "garden") == ["Milk"])
        #expect(Lists.titlesOnServer(h).contains("Paint"))
        try await expectNotDeleted("paint", h, "after the sync")
    }

    // MARK: - What still works

    @Test("Without a restore a drag moves the tasks, also over an ordinary sync", arguments: Way.drops, [false, true])
    func withoutRestore(_ way: Way, isSynced: Bool) async throws {
        for kind in StoreKind.allCases {
            let h = try await Lists.makeAccount(kind)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            if isSynced {
                h.server.write("project", "reno", "name", .string("Renovation"), ts: 3)
                h.server.seed(
                    TaskItem(id: "tiles", title: "Tiles", projectID: "reno", createdAt: Account.created), ts: 3)
                try await Account.settle(h)
                try await window.showsStored()
            }
            #expect(await release(drag, way, in: window), "\(kind)")
            try await moves.expectMoved(h, way, window, "\(kind)")
        }
    }

    @Test(
        "A drag from before the restore works when the owner is the same after it",
        arguments: Way.drops, Course.allCases)
    func sameOwner(_ way: Way, _ course: Course) async throws {
        // Of the first owner, or of the next one after the project was taken over.
        for (kind, owner) in [(StoreKind.inMemory, "u-first"), (.sqlite, "u-first"), (.sqlite, "u-other")] {
            let note: Comment = "\(kind), \(owner)"
            let h = try await Lists.makeAccount(kind)
            if owner != "u-first" { try await Account.takeOver(h, .afterGap, owner: owner) }
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            try await Account.takeOver(h, course, owner: owner, generation: 3)
            try await window.showsStored()
            #expect(await release(drag, way, in: window), note)
            try await moves.expectMoved(h, way, window, note)
        }
    }

    @Test("The account's own project takes the drag when it is back", arguments: Way.drops)
    func ownIsBack(_ way: Way) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let drag = try Drag(way, from: window)
        try await Start.ownAfterGap.takeOver(h)
        try await window.showsStored()
        try await Account.bringBack(h)
        try await window.showsStored()
        #expect(await release(drag, way, in: window))
        try await moves.expectMoved(h, way, window)
    }

    @Test(
        "Another project takes a drag from before the restore",
        arguments: [Way.dropOnProject, .dropAllOnProject, .dropOnHeading, .dropAllAmongRows], Start.allCases)
    func elsewhere(_ way: Way, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let drag = try Drag(way, from: window)
            try await start.takeOver(h)
            try await window.showsStored()
            #expect(await release(drag, way, in: window, over: "garden"), "\(kind)")
            try await moves.expectMoved(h, way, window, into: "garden", "\(kind)")
        }
    }

    @Test("A drag whose start nobody knows counts as older than every restore", arguments: Start.allCases)
    func unknownStart(_ start: Start) async throws {
        for (isRestored, project) in [(false, "reno"), (true, "reno"), (true, "garden")] as [(Bool, ProjectID)] {
            let note: Comment = "\(isRestored), \(project)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            if isRestored { try await start.takeOver(h) }
            try await window.showsStored()
            var drag = try Drag(["milk"], from: window)
            drag.starts = [DragStart()]
            let before = try await Written(h)
            let isMoved = await release(drag, .dropOnProject, in: window, over: project)
            #expect(isMoved == (!isRestored || project == "garden"), note)
            if isMoved {
                try await moves.expectMoved(h, .dropOnProject, window, into: project, note)
            } else {
                try await moves.expectNotMoved(h, since: before, window, note)
            }
        }
    }
}

extension LiveRestoreListMoveTests.Way {
    /// By drag and drop: on a project, on a heading and between rows, of one task and of several.
    fileprivate static let drops = allCases.filter { $0 != .list && $0 != .selection }
}
